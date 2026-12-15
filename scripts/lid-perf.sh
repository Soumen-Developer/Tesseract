#!/usr/bin/env bash
# Measures how smoothly the lid effect runs, with the installed Tesseract and --lid-perf.
#
#   scripts/lid-perf.sh                         real lid: move it while it records
#   scripts/lid-perf.sh --demo ghost            the built-in demo sweep instead of the lid
#   scripts/lid-perf.sh --demo duo --desktop    the demo in Whole-desktop mode
#
#   --seconds N     how long to record (default 10; with --demo, the demo's length, 1...20)
#   --demo EFFECT   play the demo sweep with EFFECT (duo, ghost, warp, matrixRain, …)
#   --desktop       with --demo: Whole-desktop mode (needs Screen Recording already granted)
#
# 1. Quits Tesseract and relaunches it with --background --lid-perf (plus the demo flags).
# 2. Real lid: counts down, then records while you move the lid slowly through the effect
#    (from your normal angle down to about 20 degrees and back). Lid effects must be on.
# 3. Prints every "perf" line (one per second of a session, and a "perf session" summary when a
#    session ends), saves them to $OUT (default: a temporary file), then quits Tesseract and,
#    if it was running before, relaunches it normally with --background.
#
# Targets (Task 8 acceptance): velCV < 0.15, stalls <= 1 % of frames, mainBlockedPct < 5,
# GPU p95 <= 4 ms. Wallpaper-only mode draws nothing while windows cover the desktop.
set -euo pipefail

BUNDLE_ID="io.github.soumen-developer.tesseract"
SUBSYSTEM="io.github.soumen-developer.tesseract"
APP="/Applications/Tesseract.app"
[[ -d "$APP" ]] || APP="$HOME/Applications/Tesseract.app"

seconds=10
demo=""
desktop=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --seconds) seconds="${2:?--seconds needs a number}"; shift ;;
        --demo) demo="${2:?--demo needs an effect name}"; shift ;;
        --desktop) desktop=1 ;;
        *) echo "usage: lid-perf.sh [--seconds N] [--demo EFFECT [--desktop]]" >&2; exit 2 ;;
    esac
    shift
done
[[ "$seconds" =~ ^[0-9]+$ ]] && (( seconds >= 1 && seconds <= 20 )) || { echo "--seconds: 1...20" >&2; exit 2; }
[[ -d "$APP" ]] || { echo "Tesseract.app is not installed (scripts/install.sh --from-source)." >&2; exit 1; }
OUT="${OUT:-$(mktemp -t tesseract-lid-perf)}"

running() { [[ "$(osascript -e "application id \"$BUNDLE_ID\" is running" 2>/dev/null)" == "true" ]]; }
quit_app() {
    osascript -e "quit app id \"$BUNDLE_ID\"" >/dev/null 2>&1 || true
    for _ in $(seq 1 50); do running || return 0; sleep 0.2; done
    echo "Tesseract did not quit." >&2
    exit 1
}
# Afterwards: back to a normal --background launch if Tesseract was running before, else quit.
was_running=0
relaunch_normally() {
    quit_app
    if (( was_running )); then open -a "$APP" --args --background; fi
}

args=(--background --lid-perf)
if [[ -n "$demo" ]]; then
    args+=(--lid-demo "$demo" --lid-demo-duration "$seconds")
    (( desktop )) && args+=(--lid-demo-mode desktop)
fi

echo "==> Relaunching Tesseract with ${args[*]}"
if running; then was_running=1; fi
quit_app
START="$(date "+%Y-%m-%d %H:%M:%S")"
trap relaunch_normally EXIT
open -a "$APP" --args "${args[@]}"

if [[ -n "$demo" ]]; then
    echo "==> Playing the $demo demo for ${seconds} s"
    # Launch, the sweep, the 0.6 s ease-out and the session's last line.
    sleep $(( seconds + 6 ))
else
    sleep 3
    for i in 3 2 1; do echo "   Move the lid in $i..."; sleep 1; done
    echo "==> RECORDING ${seconds} s: move the lid slowly through the effect now"
    sleep "$seconds"
    echo "==> Done recording"
    sleep 2
fi

/usr/bin/log show --start "$START" --style compact --info \
    --predicate "subsystem == \"$SUBSYSTEM\" AND category == \"perf\"" > "$OUT"
grep -o 'perf .*' "$OUT" || echo "(no perf lines: no lid session ran)"
echo "==> Log: $OUT"
