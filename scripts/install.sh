#!/usr/bin/env bash
# Installs (or uninstalls) Tesseract.
#
#   curl -fsSL https://raw.githubusercontent.com/Soumen-Developer/Tesseract/main/scripts/install.sh | bash
#   curl -fsSL https://raw.githubusercontent.com/Soumen-Developer/Tesseract/main/scripts/install.sh | bash -s -- --uninstall
#   scripts/install.sh [--from-source] [--no-launch] [--uninstall]
#
#   (default)       download the latest release (Tesseract.zip) and install it
#   --from-source   build from this repository with scripts/build.sh and install that
#   --no-launch     do not open Tesseract after installing
#   --uninstall     quit Tesseract, restore the original wallpapers, turn off Open at login,
#                   move the app to the Trash, and ask before moving the library (videos) and a
#                   copy of the settings to the Trash
#
# Installs to /Applications if writable, otherwise ~/Applications. Replaces an existing copy, but
# only one whose bundle id is Tesseract's. The new copy is staged next to the destination and
# swapped in, so a failed copy never leaves you without the app.
# Also retires the old LiveWallpaper prototype: quits it, removes its login item and moves the app
# to the Trash. Its video folder is kept; Tesseract imports the video on first launch.
#
# TESSERACT_ZIP_URL overrides the download URL (any curl URL, including file://).
#
# Everything runs from main(), called on the last line, so a truncated download runs nothing.
set -euo pipefail

APP_NAME="Tesseract"
BUNDLE_ID="io.github.soumen-developer.tesseract"
ZIP_URL="${TESSERACT_ZIP_URL:-https://github.com/Soumen-Developer/Tesseract/releases/latest/download/Tesseract.zip}"
SUPPORT_DIR="$HOME/Library/Application Support/Tesseract"
LEGACY_NAME="LiveWallpaper"
LEGACY_APP="$HOME/Applications/LiveWallpaper.app"
LEGACY_SUPPORT_DIR="$HOME/Library/Application Support/LiveWallpaper"
# Matches only the app's own process (its command line starts with the executable's full path),
# never a shell whose command text happens to mention that path.
TESSERACT_PATTERN="^/.*/$APP_NAME\\.app/Contents/MacOS/$APP_NAME( |\$)"

# Temporary paths, removed on exit.
WORK=""
STAGE=""

say() { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

cleanup() {
    local rc=$?
    [[ -n "$STAGE" && -e "$STAGE" ]] && rm -rf "$STAGE"
    [[ -n "$WORK" && -e "$WORK" ]] && rm -rf "$WORK"
    exit "$rc"
}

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

bundle_id_of() {
    /usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$1/Contents/Info.plist" 2>/dev/null || true
}

# Stops the script unless the app at $1 is Tesseract (checked before replacing or trashing it).
# $2 is what to say when it isn't.
require_tesseract() {
    local app="$1" id
    local advice="${2:-Not touching it. Move or rename it yourself, then run this again.}"
    id="$(bundle_id_of "$app")"
    if [[ "$id" != "$BUNDLE_ID" ]]; then
        warn "$app is not Tesseract (bundle id \"${id:-unknown}\", expected \"$BUNDLE_ID\")."
        die "$advice"
    fi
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

# Saves the settings as a .plist in the Trash, then deletes them from the defaults database.
# If the copy can't be written, the settings are left alone.
remove_settings() {
    defaults read "$BUNDLE_ID" >/dev/null 2>&1 || return 0
    local copy="$HOME/.Trash/$APP_NAME-settings-$(date +%Y%m%d-%H%M%S).plist"
    if defaults export "$BUNDLE_ID" "$copy" >/dev/null 2>&1 && [[ -s "$copy" ]]; then
        say "Saved your settings to the Trash as $(basename "$copy")"
        defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
    else
        warn "could not save a copy of the settings, so they were kept (defaults domain $BUNDLE_ID)."
    fi
}

uninstall() {
    local apps app first
    apps="$(installed_apps)"
    if [[ -n "$apps" ]]; then
        while IFS= read -r app; do require_tesseract "$app"; done <<< "$apps"
    fi

    say "Quitting $APP_NAME"
    quit_app "$BUNDLE_ID" "$TESSERACT_PATTERN"

    if [[ -n "$apps" ]]; then
        first="$(printf '%s\n' "$apps" | head -n 1)"
        say "Restoring the original wallpapers"
        if ! with_timeout 60 "$first/Contents/MacOS/$APP_NAME" --restore-wallpaper-and-quit >/dev/null 2>&1; then
            warn "restoring the wallpapers did not finish; set them in System Settings > Wallpaper."
        fi
    else
        warn "$APP_NAME.app not found in /Applications or ~/Applications."
    fi

    # --restore-wallpaper-and-quit above also unregisters Tesseract's own login item (SMAppService).
    # Old-style login items only came from the LiveWallpaper prototype, so System Events (and its
    # Automation prompt) is only asked when that prototype left something behind.
    if [[ -d "$LEGACY_SUPPORT_DIR" || -d "$LEGACY_APP" ]]; then
        remove_login_item "$LEGACY_NAME"
        remove_login_item "$APP_NAME"
    fi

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
            remove_settings
        else
            say "Kept $SUPPORT_DIR"
        fi
    fi
    say "$APP_NAME is uninstalled."
}

# Prints the path of the app to install (built from source or downloaded into $WORK).
fetch_app() {
    local from_source="$1" repo="" candidate script code
    if (( from_source )); then
        script="${BASH_SOURCE[0]:-}"
        if [[ -n "$script" && -f "$script" ]]; then
            candidate="$(cd "$(dirname "$script")/.." && pwd)"
            [[ -f "$candidate/Package.swift" && -x "$candidate/scripts/build.sh" ]] && repo="$candidate"
        fi
        if [[ -z "$repo" ]]; then
            candidate="$(git rev-parse --show-toplevel 2>/dev/null || true)"
            [[ -n "$candidate" && -f "$candidate/Package.swift" && -x "$candidate/scripts/build.sh" ]] && repo="$candidate"
        fi
        [[ -n "$repo" ]] || die "--from-source must run from a Tesseract checkout."
        command -v swift >/dev/null || die "--from-source needs Swift (xcode-select --install)."
        say "Building from $repo" >&2
        "$repo/scripts/build.sh" >&2
        echo "$repo/dist/$APP_NAME.app"
    else
        say "Downloading $ZIP_URL" >&2
        if ! code="$(curl -fL --progress-bar -w '%{http_code}' -o "$WORK/$APP_NAME.zip" "$ZIP_URL")"; then
            if [[ "$code" == "404" ]]; then
                printf '\nNo release published yet; use --from-source (from a clone of the repository).\n' >&2
            else
                printf '\nerror: download failed (HTTP %s): %s\n' "${code:-?}" "$ZIP_URL" >&2
            fi
            exit 1
        fi
        mkdir -p "$WORK/unzipped"
        ditto -x -k "$WORK/$APP_NAME.zip" "$WORK/unzipped"
        echo "$WORK/unzipped/$APP_NAME.app"
    fi
}

retire_legacy() {
    local i
    pgrep -x "$LEGACY_NAME" >/dev/null || [[ -d "$LEGACY_APP" ]] || return 0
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
}

main() {
    local from_source=0 launch=1 do_uninstall=0 arg
    for arg in "$@"; do
        case "$arg" in
            --from-source) from_source=1 ;;
            --no-launch) launch=0 ;;
            --uninstall) do_uninstall=1 ;;
            -h|--help)
                echo "usage: install.sh [--from-source] [--no-launch] [--uninstall]"
                exit 0 ;;
            *) die "unknown argument: $arg" ;;
        esac
    done

    [[ "$(uname -s)" == "Darwin" ]] || die "Tesseract is a macOS app."

    if (( do_uninstall )); then
        uninstall
        exit 0
    fi

    WORK="$(mktemp -d)"
    trap cleanup EXIT

    local source_app dest_dir dest old app
    source_app="$(fetch_app "$from_source")"
    [[ -x "$source_app/Contents/MacOS/$APP_NAME" ]] || die "no $APP_NAME.app in $source_app"
    require_tesseract "$source_app" "The downloaded or built app is not Tesseract; not installing it."

    if [[ -w /Applications ]]; then
        dest_dir="/Applications"
    else
        dest_dir="$HOME/Applications"
        mkdir -p "$dest_dir"
    fi
    dest="$dest_dir/$APP_NAME.app"

    # Check every copy we would replace or trash before changing anything.
    while IFS= read -r app; do
        [[ -n "$app" ]] && require_tesseract "$app"
    done <<< "$(installed_apps)"

    # Stage the new copy next to the destination (same volume, so the swap is a rename).
    STAGE="$dest_dir/.$APP_NAME.app.installing.$$"
    rm -rf "$STAGE"
    say "Copying the new $APP_NAME.app"
    ditto "$source_app" "$STAGE"
    xattr -dr com.apple.quarantine "$STAGE" 2>/dev/null || true
    codesign --verify --strict "$STAGE" 2>/dev/null || die "the new $APP_NAME.app fails codesign --verify; not installing it."

    say "Quitting a running $APP_NAME"
    quit_app "$BUNDLE_ID" "$TESSERACT_PATTERN"

    say "Installing to $dest"
    if [[ -e "$dest" ]]; then
        old="$dest_dir/.$APP_NAME.app.old.$$"
        rm -rf "$old"
        mv "$dest" "$old"
        if ! mv "$STAGE" "$dest"; then
            mv "$old" "$dest"
            die "could not move the new copy into place; kept the old one."
        fi
        rm -rf "$old"
    else
        mv "$STAGE" "$dest"
    fi
    STAGE=""
    codesign --verify --strict "$dest" || die "$dest fails codesign --verify."

    # Keep a single copy: an older one in the other Applications folder goes to the Trash.
    while IFS= read -r app; do
        [[ -n "$app" && "$app" != "$dest" ]] || continue
        say "Moving the other copy $app to the Trash"
        move_to_trash "$app"
    done <<< "$(installed_apps)"

    retire_legacy

    if (( launch )); then
        say "Opening $APP_NAME"
        # --background: an update shouldn't pop up the Settings window.
        open -a "$dest" --args --background
    fi
    say "$APP_NAME is installed at $dest"
}

main "$@"
