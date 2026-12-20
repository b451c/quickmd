#!/bin/bash
# quarantine-check.sh APP [clean|marked]
#
# Does a SANDBOXED build of QuickMD leave the com.apple.quarantine attribute
# on the documents it shows? (1.18.0 did: macOS marks a file when a sandboxed
# app makes a read-write security-scoped bookmark of it, which the system
# recent list and AppKit's restorable window state both do. 1.18.1 keeps its
# own recent list and window state with read-only bookmarks.)
#
# Builds nothing. Opens three fresh files in APP in the background, holds
# them open for HOLD seconds (AppKit saves the window state 15 to 20 s after
# an open), quits, starts again, then repeats with "keep windows" on and two
# more launches. No keys, no mouse, no activation.
#   clean  (default)  passes when no file carries the attribute at any read;
#   marked            passes when a file DOES (the control: a build of 1.18.0
#                     must fail the clean check on the same machine, or the
#                     check proves nothing there).
# Exit 0 = pass, 1 = fail, 2 = could not run (not sandboxed, did not start).
set -u

APP="${1:?usage: quarantine-check.sh APP [clean|marked]}"
# `open -a` takes a path only when it is absolute ("Unable to find application named" otherwise).
APP=$(cd "$APP" 2>/dev/null && pwd) || { echo "FAIL: no application at $1"; exit 2; }
EXPECT="${2:-clean}"
HOLD="${HOLD:-30}"
ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist") || exit 2
BIN="$APP/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")"
if ! codesign -d --entitlements - "$APP" 2>/dev/null | grep -q 'com.apple.security.app-sandbox'; then
    echo "COULD NOT RUN: $APP is not sandboxed (the attribute only comes from the sandboxed build)"
    exit 2
fi
# In the home folder: a sandboxed app is handed a file by `open`, wherever it is, but /tmp paths differ by runner.
DOCS="$HOME/qmd-quarantine-check.$$"
mkdir -p "$DOCS" || exit 2
marked=0

mark() { xattr -p com.apple.quarantine "$1" 2>/dev/null || echo none; }
running() { pgrep -f "$BIN" >/dev/null 2>&1; }
say() {
    local line="" value
    for f in a b c; do
        value=$(mark "$DOCS/$f.md"); line="$line $f=$value"
        [ "$value" != none ] && marked=1
    done
    printf '  %-42s%s\n' "$1" "$line"
}
start() {  # start [FILE] : a new instance in the background, English, without or with restored windows
    open -g -n -a "$APP" "$@"
    local i=0
    while ! running && [ $i -lt 40 ]; do sleep 0.5; i=$((i + 1)); done
    running || { echo "COULD NOT RUN: the app did not start"; exit 2; }
}
quit_app() {
    running || return 0
    osascript -e "tell application id \"$ID\" to quit" >/dev/null 2>&1
    local i=0
    while running && [ $i -lt 40 ]; do sleep 0.5; i=$((i + 1)); done
    if running; then
        echo "  the app did not quit on request: ending it"
        for pid in $(pgrep -f "$BIN"); do kill "$pid" 2>/dev/null; done
        sleep 2
    fi
}

for f in a b c; do printf '# %s\n\nA paragraph.\n' "$f" > "$DOCS/$f.md"; done
echo "$ID on macOS $(sw_vers -productVersion), files held open $HOLD s, expecting: $EXPECT"
say "fresh files"

defaults write "$ID" NSQuitAlwaysKeepsWindows -bool false
start "$DOCS/a.md" --args -ApplePersistenceIgnoreState YES -AppleLanguages '(en)'
sleep 6
open -g -a "$APP" "$DOCS/b.md"
sleep "$HOLD"
say "a and b held open, windows not kept"
quit_app; say "after quit"
start --args -AppleLanguages '(en)'; sleep 8
say "started again without a file"
quit_app

defaults write "$ID" NSQuitAlwaysKeepsWindows -bool true
start "$DOCS/c.md" --args -AppleLanguages '(en)'
sleep 6
open -g -a "$APP" "$DOCS/a.md"
sleep "$HOLD"
say "c and a held open, windows kept"
quit_app; say "after quit"
start --args -AppleLanguages '(en)'; sleep "$HOLD"
say "started again, windows restored, held"
quit_app; say "after quit"
start --args -AppleLanguages '(en)'; sleep 10
say "third launch"
quit_app; say "after quit"
defaults delete "$ID" NSQuitAlwaysKeepsWindows 2>/dev/null

if [ -d "$HOME/Library/Containers/$ID" ]; then
    echo "  container: $HOME/Library/Containers/$ID (the app ran sandboxed)"
else
    echo "COULD NOT RUN: no container for $ID: the app did not run sandboxed"
    rm -rf "$DOCS"
    exit 2
fi
rm -rf "$DOCS"

if [ "$EXPECT" = marked ]; then
    [ "$marked" = 1 ] && { echo "PASS (control): this build marks the files it shows, so the check can see the attribute here"; exit 0; }
    echo "FAIL (control): no file was marked; on this machine the check cannot tell a fixed build from a broken one"
    exit 1
fi
[ "$marked" = 0 ] && { echo "PASS: no file carries com.apple.quarantine after being shown, kept and restored"; exit 0; }
echo "FAIL: a shown file carries com.apple.quarantine"
exit 1
