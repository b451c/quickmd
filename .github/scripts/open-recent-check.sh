#!/bin/bash
# open-recent-check.sh APP [SECONDS]
#
# Checks File > Open Recent and the Dock menu of a SANDBOXED Debug build of
# QuickMD on the macOS it runs on (CI runs it on the versions the development
# Mac cannot: 13 to 26). Builds nothing. Starts APP in the background with
# `-QMDMenuDump SECONDS -QMDMenuDumpClear YES` (DEBUG only, `OpenRecentMenuDump`
# in QuickMDApp.swift; without the second argument the app clears nothing):
# the app lists two files it creates on its own recent list, waits, does what
# opening the File menu does, asks the Dock menu as AppKit does (through
# NSApp.delegate), chooses Open Recent's Clear Menu, does both again, writes
# it all to standard output and quits. Passes when
#   1. exactly one item in File is titled "Open Recent",
#   2. it sits directly after Open...,
#   3. its submenu's delegate is OpenRecentMenu (the app's own list),
#   4. its items are the two file names, a separator and "Clear Menu",
#   5. nothing of the system's recent menu is left anywhere in File,
#   6. the application delegate answers applicationDockMenu: with the two
#      files, in Open Recent's order, and nothing else (no Clear Menu),
#   7. Clear Menu was chosen, and after it Open Recent is still the one item
#      after Open..., still OpenRecentMenu's, holding only a DISABLED
#      "Clear Menu", with nothing of the system's recent menu back in File,
#   8. after it the Dock gets no entries: no menu, or (measured on macOS 27:
#      SwiftUI's delegate wraps the app's nil) a menu without items.
# Exit 0 = pass, 1 = a check failed, 2 = no dump (the app did not answer) or
# refused: Clear Menu empties the app's recent lists, removed rows and reading
# places, and a Debug build carries the production bundle id, so outside CI
# (`CI` unset or empty; GitHub Actions sets CI=true) APP must have another
# bundle id, or the installed QuickMD's data would be wiped.
set -u

APP="${1:?usage: open-recent-check.sh APP [SECONDS]}"
# `open -a` takes a path only when it is absolute ("Unable to find application named" otherwise).
APP=$(cd "$APP" 2>/dev/null && pwd) || { echo "FAIL: no application at $1"; exit 2; }
WAIT="${2:-6}"
LIMIT=$((WAIT + 60))
ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist") || exit 2
if [ -z "${CI:-}" ] && [ "$ID" = "pl.falami.studio.QuickMD" ]; then
    echo "refused: $ID is the production bundle id and CI is not set; its Clear Menu would empty the installed QuickMD's recent lists and reading places (build the copy with another bundle id)"
    exit 2
fi
BIN="$APP/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/open-recent-check.XXXXXX") || exit 2
OUT="$WORK/stdout.txt"

# English titles whatever the runner's language; no restored windows; no
# activation (-g). `open -W` returns when the app quits; perl's alarm ends
# the wait if it never does.
perl -e 'alarm shift; exec @ARGV' "$LIMIT" \
    open -W -g -n --stdout "$OUT" --stderr "$WORK/stderr.txt" -a "$APP" \
    --args -ApplePersistenceIgnoreState YES -AppleLanguages '(en)' -QMDMenuDump "$WAIT" -QMDMenuDumpClear YES
status=$?
if pgrep -f "$BIN" >/dev/null 2>&1; then
    echo "the app did not quit by itself (open status $status): ending it"
    for pid in $(pgrep -f "$BIN"); do kill "$pid" 2>/dev/null; done
fi

DUMP="$OUT"
if ! grep -q '^# QMDMenuDump: end' "$DUMP" 2>/dev/null; then
    # The copy the app keeps in its temporary directory (sandboxed: its container's).
    for candidate in "$HOME/Library/Containers/$ID/Data/tmp/open-recent-dump.txt"; do
        grep -q '^# QMDMenuDump: end' "$candidate" 2>/dev/null && DUMP="$candidate" && break
    done
fi
if ! grep -q '^# QMDMenuDump: end' "$DUMP" 2>/dev/null; then
    echo "FAIL: no menu dump (is APP a Debug build?)"
    sed 's/^/  stderr: /' "$WORK/stderr.txt" 2>/dev/null | head -20
    exit 2
fi

echo "Dump of $ID on macOS $(sw_vers -productVersion) (path, title, action, separator, submenu, delegate, enabled):"
grep -v '^#' "$DUMP" | sed 's/^/  /'

# Lines: "@section<TAB>name" starts a section (file, dock, fileAfterClear, dockAfterClear);
# "@dock<TAB>responds<TAB>menu"; "@clear<TAB>title<TAB>action" or "@clear<TAB>none";
# menu lines: path <TAB> title <TAB> action <TAB> separator <TAB> submenu <TAB> delegate <TAB> enabled,
# paths "3" = the menu's fourth item, "3/0" = the first item of its submenu.
grep -v '^#' "$DUMP" | awk -F'\t' '
    function fail(why) { print "FAIL: " why; failed = 1 }
    # The File menu checks of one section; returns the Open Recent row (0 when none).
    function checkFile(s, label,    i, recents, recent, open, leftover) {
        recents = 0; recent = 0; open = ""; leftover = 0
        for (i = 1; i <= n[s]; i++) {
            if (title[s, i] == "Open Recent") { recents++; recent = i }
            if (path[s, i] !~ /\// && action[s, i] == "openDocument:") open = path[s, i]
            if (action[s, i] == "clearRecentDocuments:" || action[s, i] == "_openRecentDocument:") leftover++
        }
        if (n[s] == 0) fail(label ": no File menu dumped")
        if (recents != 1) fail(label ": expected one \"Open Recent\" in File, found " recents)
        if (leftover > 0) fail(label ": " leftover " item(s) of the system recent menu are in File")
        if (recents < 1) return 0
        if (path[s, recent] ~ /\//) { fail(label ": \"Open Recent\" is not a File menu item (" path[s, recent] ")"); return 0 }
        if (open == "" || path[s, recent] != open + 1) fail(label ": \"Open Recent\" (item " path[s, recent] ") is not directly after Open... (item " open ")")
        if (delegate[s, recent] != "OpenRecentMenu") fail(label ": its submenu delegate is " delegate[s, recent] ", not OpenRecentMenu")
        return recent
    }
    # The direct items of row r'"'"'s submenu in section s, into kids[1..k]; returns k.
    function children(s, r,    i, k) {
        k = 0
        for (i = 1; i <= n[s]; i++)
            if (index(path[s, i], path[s, r] "/") == 1 && path[s, i] !~ ("^" path[s, r] "/[0-9]+/")) kids[++k] = i
        return k
    }
    /^$/ { next }
    /^@section\t/ { s = $2; next }
    /^@dock\t/ { responds[s] = $2; hasMenu[s] = $3; next }
    /^@clear\t/ { clearTitle = $2; clearAction = $3; next }
    {
        n[s]++; i = n[s]
        path[s, i] = $1; title[s, i] = $2; action[s, i] = $3; sep[s, i] = $4; delegate[s, i] = $6; enabled[s, i] = $7
    }
    END {
        # 1-5: File at launch.
        r = checkFile("file", "File")
        if (r) {
            k = children("file", r)
            if (k != 4) fail("File: its submenu has " k " items, expected 4 (two files, a separator, Clear Menu)")
            else {
                first = title["file", kids[1]]; second = title["file", kids[2]]
                if (first "|" second != "open-recent-check-2.md|open-recent-check-1.md" && first "|" second != "open-recent-check-1.md|open-recent-check-2.md")
                    fail("File: its first two items are \"" first "\" and \"" second "\", not the two files")
                if (sep["file", kids[3]] != 1) fail("File: its third item is not a separator")
                if (title["file", kids[4]] != "Clear Menu") fail("File: its last item is \"" title["file", kids[4]] "\", not Clear Menu")
            }
        }
        # 6: the Dock, through the application delegate.
        if (responds["dock"] != 1) fail("Dock: NSApp.delegate does not respond to applicationDockMenu: (SwiftUI does not pass it on)")
        else if (hasMenu["dock"] != 1) fail("Dock: the delegate answered nil with two files listed")
        else {
            if (n["dock"] != 2) fail("Dock: " n["dock"] + 0 " items, expected the two files and nothing else")
            else {
                if (r && (title["dock", 1] != first || title["dock", 2] != second))
                    fail("Dock: items \"" title["dock", 1] "\", \"" title["dock", 2] "\" are not Open Recent'"'"'s, in its order")
                for (i = 1; i <= 2; i++) if (action["dock", i] != "openEntry:") fail("Dock: item " i " sends " action["dock", i] ", not openEntry:")
            }
            for (i = 1; i <= n["dock"]; i++) if (title["dock", i] == "Clear Menu" || sep["dock", i] == 1) fail("Dock: holds a separator or Clear Menu")
        }
        # 7: Clear Menu, then File again.
        if (clearTitle == "" || clearTitle == "none") fail("Clear Menu: none found in Open Recent to choose")
        else if (clearAction != "clearMenu:") fail("Clear Menu: the one chosen sends " clearAction ", not ours (clearMenu:)")
        r2 = checkFile("fileAfterClear", "File after Clear Menu")
        if (r2) {
            k = children("fileAfterClear", r2)
            if (k != 1 || title["fileAfterClear", kids[1]] != "Clear Menu" || enabled["fileAfterClear", kids[1]] != 0)
                fail("File after Clear Menu: Open Recent holds " k " item(s) (first \"" title["fileAfterClear", kids[1]] "\", enabled " enabled["fileAfterClear", kids[1]] "), expected only a disabled Clear Menu")
        }
        # 8: no Dock entries after it.
        if (hasMenu["dockAfterClear"] != 0 && n["dockAfterClear"] > 0) fail("Dock after Clear Menu: the delegate still answers " n["dockAfterClear"] " item(s)")
        dockAfter = hasMenu["dockAfterClear"] != 0 ? "an empty menu" : "no menu"
        if (failed) exit 1
        print "PASS: Open Recent is ours, directly after Open..., with the two files, a separator and Clear Menu; the Dock (through NSApp.delegate) lists the same two in the same order without Clear Menu; after Clear Menu, Open Recent is still ours with only a disabled Clear Menu, nothing of the system menu came back, and the Dock gets no entries (" dockAfter ")"
    }'
result=$?
rm -rf "$WORK"
exit $result
