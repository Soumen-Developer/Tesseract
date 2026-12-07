#!/usr/bin/env bash
# Creates the stable self-signed code-signing identity "Tesseract Self-Signed" in the login
# keychain, so every build is signed with the same certificate (macOS then keeps privacy grants
# and login-item approval across updates).
#
# Also writes, for the release workflow's repo secrets:
#   $TMPDIR/tesseract-signing/cert.p12.b64   -> SIGNING_CERT_P12
#   $TMPDIR/tesseract-signing/password.txt   -> SIGNING_CERT_PASSWORD
# The password is generated here and never printed.
#
# Idempotent: does nothing if the identity already exists.
set -euo pipefail

NAME="Tesseract Self-Signed"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
OUT_DIR="${TMPDIR:-/tmp}"
OUT_DIR="${OUT_DIR%/}/tesseract-signing"

if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "\"$NAME\""; then
    echo "Identity \"$NAME\" already exists in the login keychain; nothing to do."
    exit 0
fi

# The system LibreSSL writes a PKCS#12 that `security import` understands. OpenSSL 3 needs -legacy.
OPENSSL=/usr/bin/openssl
LEGACY=()
if [[ ! -x "$OPENSSL" ]]; then
    OPENSSL="$(command -v openssl)"
fi
if "$OPENSSL" version | grep -q "^OpenSSL 3\|^OpenSSL [4-9]"; then
    LEGACY=(-legacy)
fi

WORK="$(mktemp -d)"
trap 'rc=$?; rm -rf "$WORK"; exit $rc' EXIT
chmod 700 "$WORK"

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

# Random 32-character password, kept in a file (never on the command line of anything but
# `security import`/`openssl` reading it from a file or fd).
PASSWORD="$("$OPENSSL" rand -base64 96 | LC_ALL=C tr -dc 'A-Za-z0-9' | cut -c1-32)"
umask 077
printf '%s' "$PASSWORD" > "$WORK/password.txt"

"$OPENSSL" pkcs12 -export ${LEGACY[@]+"${LEGACY[@]}"} -name "$NAME" \
    -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
    -passout "file:$WORK/password.txt" -out "$WORK/cert.p12"

security import "$WORK/cert.p12" -k "$KEYCHAIN" -f pkcs12 \
    -T /usr/bin/codesign -P "$PASSWORD" >/dev/null

mkdir -p "$OUT_DIR"
chmod 700 "$OUT_DIR"
base64 -i "$WORK/cert.p12" | tr -d '\n' > "$OUT_DIR/cert.p12.b64"
cp "$WORK/password.txt" "$OUT_DIR/password.txt"
chmod 600 "$OUT_DIR/cert.p12.b64" "$OUT_DIR/password.txt"

echo "Imported \"$NAME\" into the login keychain."
echo "Repo secrets (do not commit these):"
echo "  SIGNING_CERT_P12      <- $OUT_DIR/cert.p12.b64"
echo "  SIGNING_CERT_PASSWORD <- $OUT_DIR/password.txt"
