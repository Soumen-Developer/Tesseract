#!/usr/bin/env bash
# Installs (or uninstalls) Tesseract.
#
#   curl -fsSL https://raw.githubusercontent.com/Soumen-Developer/tesseract/main/scripts/install.sh | bash
#   scripts/install.sh [--from-source] [--no-launch] [--uninstall]
#
#   (default)       download the latest release (Tesseract.zip) and install it
#   --from-source   build from this repository with scripts/build.sh and install that
#   --no-launch     do not open Tesseract after installing
#   --uninstall     quit Tesseract, restore the original wallpapers, remove the app, and ask
#                   before moving the library (videos + settings) to the Trash
#
# Installs to /Applications if writable, otherwise ~/Applications. Replaces an existing copy.
# Also retires the old LiveWallpaper prototype: quits it, removes its login item and moves the app
# to the Trash. Its video folder is kept; Tesseract imports the video on first launch.
#
# TESSERACT_ZIP_URL overrides the download URL (any curl URL, including file://).
set -euo pipefail

APP_NAME="Tesseract"
BUNDLE_ID="io.github.soumen-developer.tesseract"
ZIP_URL="${TESSERACT_ZIP_URL:-https://github.com/Soumen-Developer/tesseract/releases/latest/download/Tesseract.zip}"
SUPPORT_DIR="$HOME/Library/Application Support/Tesseract"
LEGACY_NAME="LiveWallpaper"
LEGACY_APP="$HOME/Applications/LiveWallpaper.app"

FROM_SOURCE=0
LAUNCH=1
UNINSTALL=0
for arg in "$@"; do
    case "$arg" in
        --from-source) FROM_SOURCE=1 ;;
        --no-launch) LAUNCH=0 ;;
        --uninstall) UNINSTALL=1 ;;
        -h|--help)
            echo "usage: install.sh [--from-source] [--no-launch] [--uninstall]"
            exit 0 ;;
        *) echo "error: unknown argument: $arg" >&2; exit 2 ;;
    esac
done

[[ "$(uname -s)" == "Darwin" ]] || { echo "error: Tesseract is a macOS app." >&2; exit 1; }

say() { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }

WORK="$(mktemp -d)"
trap 'rc=$?; rm -rf "$WORK"; exit $rc' EXIT

# Runs a command for at most $1 seconds; returns its status, or 124 if it had to be killed.
with_timeout() {
    local limit="$1"; shift
    "$@" &
    local pid=$! waited=0
    while kill -0 "$pid" 2>/dev/null; do
        if (( waited >= limit * 10 )); then
            kill "$pid" 2>/dev/null || true
            wait "$pid" 2>/dev/null || true
            return 124
        fi
        sleep 0.1
        waited=$((waited + 1))
    done
    wait "$pid"
}

# Moves a file or folder to the Trash through Finder (so "Put Back" works), or with mv if Finder
# can't be scripted.
move_to_trash() {
    local path="$1"
    [[ -e "$path" ]] || return 0
    if with_timeout 30 osascript \
        -e 'on run argv' \
        -e 'tell application "Finder" to delete (POSIX file (item 1 of argv) as alias)' \
        -e 'end run' "$path" >/dev/null 2>&1 && [[ ! -e "$path" ]]; then
        return 0
    fi
    local base target stem ext
    base="$(basename "$path")"
    target="$HOME/.Trash/$base"
    if [[ -e "$target" ]]; then
        stem="$base"; ext=""
        if [[ "$base" == *.* ]]; then stem="${base%.*}"; ext=".${base##*.}"; fi
        target="$HOME/.Trash/$stem $(date +%H.%M.%S)$ext"
    fi
    mv "$path" "$target"
}

# True if an app with this bundle id is running (asking doesn't launch it).
app_running() {
    [[ "$(osascript -e "application id \"$1\" is running" 2>/dev/null)" == "true" ]]
}

# Quits the app with this bundle id; kills processes matching the pattern if it doesn't quit.
quit_app() {
    local bundle_id="$1" pattern="$2" i
    if app_running "$bundle_id"; then
        with_timeout 15 osascript -e "quit app id \"$bundle_id\"" >/dev/null 2>&1 || true
        for i in $(seq 1 50); do
            pgrep -f "$pattern" >/dev/null || break
            sleep 0.2
        done
    fi
    if pgrep -f "$pattern" >/dev/null; then
        pkill -f "$pattern" || true
        sleep 1
        pkill -9 -f "$pattern" 2>/dev/null || true
    fi
}

remove_login_item() {
    local name="$1"
    with_timeout 30 osascript \
        -e 'on run argv' \
        -e 'tell application "System Events"' \
        -e 'if exists login item (item 1 of argv) then delete login item (item 1 of argv)' \
        -e 'end tell' \
        -e 'end run' "$name" >/dev/null 2>&1 || warn "could not check login items for \"$name\""
}

installed_apps() {
    local dir
    for dir in /Applications "$HOME/Applications"; do
        [[ -d "$dir/$APP_NAME.app" ]] && echo "$dir/$APP_NAME.app"
    done
    return 0
}

ask_yes_no() {
    local prompt="$1" answer=""
    # Read from the terminal, not stdin, so this works with `curl ... | bash`.
    if { printf '%s [y/N] ' "$prompt" > /dev/tty; } 2>/dev/null; then
        { read -r answer < /dev/tty; } 2>/dev/null || answer=""
    else
        echo "$prompt [y/N] (no terminal; assuming no)"
    fi
    [[ "$answer" =~ ^[Yy]([Ee][Ss])?$ ]]
}

# Matches only the app's own process (its command line starts with the executable's full path),
# never a shell whose command text happens to mention that path.
TESSERACT_PATTERN="^/.*/$APP_NAME\\.app/Contents/MacOS/$APP_NAME( |\$)"

# MARK: - Uninstall

if (( UNINSTALL )); then
    say "Quitting $APP_NAME"
    quit_app "$BUNDLE_ID" "$TESSERACT_PATTERN"

    apps="$(installed_apps)"
    if [[ -n "$apps" ]]; then
        first="$(printf '%s\n' "$apps" | head -n 1)"
        say "Restoring the original wallpapers"
        if ! with_timeout 60 "$first/Contents/MacOS/$APP_NAME" --restore-wallpaper-and-quit >/dev/null 2>&1; then
            warn "restoring the wallpapers did not finish; set them in System Settings > Wallpaper."
        fi
    else
        warn "$APP_NAME.app not found in /Applications or ~/Applications."
    fi

    # The SMAppService login item goes away with the app; also clear any old-style one.
    remove_login_item "$APP_NAME"

    if [[ -n "$apps" ]]; then
        while IFS= read -r app; do
            say "Moving $app to the Trash"
            move_to_trash "$app"
        done <<< "$apps"
    fi

    if [[ -d "$SUPPORT_DIR" ]] || defaults read "$BUNDLE_ID" >/dev/null 2>&1; then
        if ask_yes_no "Also move your $APP_NAME library (imported videos) and settings to the Trash?"; then
            say "Moving $SUPPORT_DIR to the Trash"
            move_to_trash "$SUPPORT_DIR"
            defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
        else
            say "Kept $SUPPORT_DIR"
        fi
    fi
    say "$APP_NAME is uninstalled."
    exit 0
fi

# MARK: - Get the app

if (( FROM_SOURCE )); then
    REPO=""
    script="${BASH_SOURCE[0]:-}"
    if [[ -n "$script" && -f "$script" ]]; then
        candidate="$(cd "$(dirname "$script")/.." && pwd)"
        [[ -f "$candidate/Package.swift" && -x "$candidate/scripts/build.sh" ]] && REPO="$candidate"
    fi
    if [[ -z "$REPO" ]]; then
        candidate="$(git rev-parse --show-toplevel 2>/dev/null || true)"
        [[ -n "$candidate" && -f "$candidate/Package.swift" && -x "$candidate/scripts/build.sh" ]] && REPO="$candidate"
    fi
    [[ -n "$REPO" ]] || { echo "error: --from-source must run from a Tesseract checkout." >&2; exit 1; }
    command -v swift >/dev/null || { echo "error: --from-source needs Swift (xcode-select --install)." >&2; exit 1; }
    say "Building from $REPO"
    "$REPO/scripts/build.sh"
    SOURCE_APP="$REPO/dist/$APP_NAME.app"
else
    say "Downloading $ZIP_URL"
    curl -fL --progress-bar -o "$WORK/$APP_NAME.zip" "$ZIP_URL"
    mkdir -p "$WORK/unzipped"
    ditto -x -k "$WORK/$APP_NAME.zip" "$WORK/unzipped"
    SOURCE_APP="$WORK/unzipped/$APP_NAME.app"
fi
[[ -x "$SOURCE_APP/Contents/MacOS/$APP_NAME" ]] || { echo "error: no $APP_NAME.app in $SOURCE_APP" >&2; exit 1; }

# MARK: - Install

if [[ -w /Applications ]]; then
    DEST_DIR="/Applications"
else
    DEST_DIR="$HOME/Applications"
    mkdir -p "$DEST_DIR"
fi
DEST="$DEST_DIR/$APP_NAME.app"

say "Quitting a running $APP_NAME"
quit_app "$BUNDLE_ID" "$TESSERACT_PATTERN"

# Keep a single copy: an older one in the other Applications folder goes to the Trash.
while IFS= read -r app; do
    [[ -n "$app" && "$app" != "$DEST" ]] || continue
    say "Moving the other copy $app to the Trash"
    move_to_trash "$app"
done <<< "$(installed_apps)"

say "Installing to $DEST"
rm -rf "$DEST"
ditto "$SOURCE_APP" "$DEST"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

# MARK: - Retire the LiveWallpaper prototype

if pgrep -x "$LEGACY_NAME" >/dev/null || [[ -d "$LEGACY_APP" ]]; then
    say "Removing the old $LEGACY_NAME app (its video is kept and imported by $APP_NAME)"
    if pgrep -x "$LEGACY_NAME" >/dev/null; then
        with_timeout 15 osascript -e "quit app \"$LEGACY_NAME\"" >/dev/null 2>&1 || true
        for i in $(seq 1 50); do
            pgrep -x "$LEGACY_NAME" >/dev/null || break
            sleep 0.2
        done
        if pgrep -x "$LEGACY_NAME" >/dev/null; then
            pkill -x "$LEGACY_NAME" || true
            sleep 1
            pkill -9 -x "$LEGACY_NAME" 2>/dev/null || true
        fi
    fi
    remove_login_item "$LEGACY_NAME"
    move_to_trash "$LEGACY_APP"
fi

# MARK: - Launch

if (( LAUNCH )); then
    say "Opening $APP_NAME"
    open "$DEST"
fi
say "$APP_NAME is installed at $DEST"
