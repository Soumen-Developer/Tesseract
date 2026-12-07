#!/usr/bin/env bash
# Creates the stable self-signed code-signing identity "Tesseract Self-Signed" in the login
# keychain, so every build is signed with the same certificate (macOS then keeps privacy grants
# and login-item approval across updates).
#
#   scripts/create-signing-cert.sh            create the identity (does nothing if it exists)
#   scripts/create-signing-cert.sh --export   re-export the existing identity with a new password
#
# Both write, for the release workflow's repo secrets:
#   $TMPDIR/tesseract-signing/cert.p12.b64   -> SIGNING_CERT_P12
#   $TMPDIR/tesseract-signing/password.txt   -> SIGNING_CERT_PASSWORD
# The password is generated here and never printed.
#
# --export reads the private key back out of the keychain, so macOS asks you to allow it (and may
# ask for your login password). Only the "Tesseract Self-Signed" identity ends up in the .p12.
#
# TESSERACT_SIGNING_KEYCHAIN overrides the keychain (default: the login keychain).
set -euo pipefail

NAME="Tesseract Self-Signed"
KEYCHAIN="${TESSERACT_SIGNING_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
OUT_DIR="${TMPDIR:-/tmp}"
OUT_DIR="${OUT_DIR%/}/tesseract-signing"

EXPORT=0
for arg in "$@"; do
    case "$arg" in
        --export) EXPORT=1 ;;
        -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
        *) echo "error: unknown argument: $arg" >&2; exit 2 ;;
    esac
done

# Captured before grepping: `security ... | grep -q` can die of SIGPIPE under pipefail.
IDENTITIES="$(security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null || true)"
HAVE_IDENTITY=0
if grep -qF "\"$NAME\"" <<< "$IDENTITIES"; then HAVE_IDENTITY=1; fi

if (( EXPORT == 0 && HAVE_IDENTITY )); then
    echo "Identity \"$NAME\" already exists in the keychain; nothing to do."
    echo "To write the repo-secret files again (new password), run: $0 --export"
    exit 0
fi
if (( EXPORT && ! HAVE_IDENTITY )); then
    echo "error: no \"$NAME\" identity in $KEYCHAIN; run $0 without --export first." >&2
    exit 1
fi

# The system LibreSSL writes a PKCS#12 that `security import` understands. OpenSSL 3 needs -legacy.
OPENSSL=/usr/bin/openssl
[[ -x "$OPENSSL" ]] || OPENSSL="$(command -v openssl)"
LEGACY=()
OPENSSL_VERSION="$("$OPENSSL" version)"
if [[ "$OPENSSL_VERSION" =~ ^OpenSSL\ ([3-9]|[1-9][0-9]) ]]; then
    LEGACY=(-legacy)
fi

umask 077
WORK="$(mktemp -d)"
trap 'rc=$?; rm -rf "$WORK"; exit $rc' EXIT

new_password() {
    # 32 alphanumeric characters, no trailing newline.
    "$OPENSSL" rand -base64 96 | LC_ALL=C tr -dc 'A-Za-z0-9' | awk '{ printf "%s", substr($0, 1, 32) }'
}

# Writes the base64 .p12 and its password where the release secrets are picked up from.
write_secrets() {
    local p12="$1" password_file="$2"
    mkdir -p "$OUT_DIR"
    chmod 700 "$OUT_DIR"
    base64 -i "$p12" | tr -d '\n' > "$OUT_DIR/cert.p12.b64"
    cp "$password_file" "$OUT_DIR/password.txt"
    chmod 600 "$OUT_DIR/cert.p12.b64" "$OUT_DIR/password.txt"
    echo "Repo secrets (do not commit these):"
    echo "  SIGNING_CERT_P12      <- $OUT_DIR/cert.p12.b64"
    echo "  SIGNING_CERT_PASSWORD <- $OUT_DIR/password.txt"
}

if (( EXPORT )); then
    # `security export` can only export every identity in the keychain, so export them all with a
    # throwaway password, then keep only our certificate and the private key that matches it.
    new_password > "$WORK/all-password.txt"
    security export -k "$KEYCHAIN" -t identities -f pkcs12 \
        -P "$(cat "$WORK/all-password.txt")" -o "$WORK/all.p12" >/dev/null 2>"$WORK/export.log" \
        || { cat "$WORK/export.log" >&2; echo "error: security export failed." >&2; exit 1; }
    "$OPENSSL" pkcs12 ${LEGACY[@]+"${LEGACY[@]}"} -in "$WORK/all.p12" \
        -passin "file:$WORK/all-password.txt" -nodes -out "$WORK/all.pem" 2>/dev/null
    rm -f "$WORK/all.p12"

    mkdir "$WORK/blocks"
    awk -v dir="$WORK/blocks" '
        /^-----BEGIN / { n++; file = sprintf("%s/%03d.pem", dir, n); writing = 1 }
        writing { print > file }
        /^-----END / { writing = 0; close(file) }
    ' "$WORK/all.pem"
    rm -f "$WORK/all.pem"

    cert="" cert_pub=""
    for block in "$WORK"/blocks/*.pem; do
        grep -q "BEGIN CERTIFICATE" "$block" || continue
        subject="$("$OPENSSL" x509 -in "$block" -noout -subject 2>/dev/null || true)"
        if [[ "$subject" == *"CN=$NAME"* || "$subject" == *"CN = $NAME"* ]]; then
            cert="$block"
            cert_pub="$("$OPENSSL" x509 -in "$block" -noout -pubkey)"
            break
        fi
    done
    [[ -n "$cert" ]] || { echo "error: \"$NAME\" certificate not found in the export." >&2; exit 1; }

    key=""
    for block in "$WORK"/blocks/*.pem; do
        grep -q "PRIVATE KEY" "$block" || continue
        if [[ "$("$OPENSSL" pkey -in "$block" -pubout 2>/dev/null || true)" == "$cert_pub" ]]; then
            key="$block"
            break
        fi
    done
    [[ -n "$key" ]] || { echo "error: the private key for \"$NAME\" was not in the export." >&2; exit 1; }

    new_password > "$WORK/password.txt"
    "$OPENSSL" pkcs12 -export ${LEGACY[@]+"${LEGACY[@]}"} -name "$NAME" \
        -inkey "$key" -in "$cert" \
        -passout "file:$WORK/password.txt" -out "$WORK/cert.p12"
    echo "Exported \"$NAME\" with a new password."
    write_secrets "$WORK/cert.p12" "$WORK/password.txt"
    exit 0
fi

cat > "$WORK/cert.cnf" <<EOF
[ req ]
distinguished_name = dn
prompt = no
x509_extensions = ext

[ dn ]
CN = $NAME

[ ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
    -config "$WORK/cert.cnf" -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null

# Random 32-character password, kept in a file; only `security import` gets it as an argument.
new_password > "$WORK/password.txt"

"$OPENSSL" pkcs12 -export ${LEGACY[@]+"${LEGACY[@]}"} -name "$NAME" \
    -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
    -passout "file:$WORK/password.txt" -out "$WORK/cert.p12"

security import "$WORK/cert.p12" -k "$KEYCHAIN" -f pkcs12 \
    -T /usr/bin/codesign -P "$(cat "$WORK/password.txt")" >/dev/null

echo "Imported \"$NAME\" into $KEYCHAIN."
write_secrets "$WORK/cert.p12" "$WORK/password.txt"
