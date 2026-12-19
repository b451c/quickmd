#!/bin/bash
# open-recent-check.sh APP [SECONDS]
#
# Checks File > Open Recent of a SANDBOXED Debug build of QuickMD on the macOS
# it runs on (CI runs it on the versions the development Mac cannot: 13 to 26).
# Builds nothing. Starts APP in the background with `-QMDMenuDump SECONDS`
# (DEBUG only, `OpenRecentMenuDump` in QuickMDApp.swift): the app lists two
# files it creates on its own recent list, waits, does what opening the File
# menu does, writes the File menu to standard output and quits. Passes when
#   1. exactly one item in File is titled "Open Recent",
#   2. it sits directly after Open...,
#   3. its submenu's delegate is OpenRecentMenu (the app's own list),
#   4. its items are the two file names, a separator and "Clear Menu",
#   5. nothing of the system's recent menu is left anywhere in File.
# Exit 0 = pass, 1 = a check failed, 2 = no dump (the app did not answer).
set -u

APP="${1:?usage: open-recent-check.sh APP [SECONDS]}"
WAIT="${2:-6}"
LIMIT=$((WAIT + 60))
ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist") || exit 2
BIN="$APP/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/open-recent-check.XXXXXX") || exit 2
OUT="$WORK/stdout.txt"

# English titles whatever the runner's language; no restored windows; no
# activation (-g). `open -W` returns when the app quits; perl's alarm ends
# the wait if it never does.
perl -e 'alarm shift; exec @ARGV' "$LIMIT" \
    open -W -g -n --stdout "$OUT" --stderr "$WORK/stderr.txt" -a "$APP" \
    --args -ApplePersistenceIgnoreState YES -AppleLanguages '(en)' -QMDMenuDump "$WAIT"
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

echo "File menu of $ID on macOS $(sw_vers -productVersion) (path, title, action, separator, submenu, delegate):"
grep -v '^#' "$DUMP" | sed 's/^/  /'

# Lines: path <TAB> title <TAB> action <TAB> separator 0/1 <TAB> submenu 0/1 <TAB> delegate class.
# Paths: "3" = File's fourth item, "3/0" = the first item of its submenu.
grep -v '^#' "$DUMP" | awk -F'\t' '
    function fail(why) { print "FAIL: " why; failed = 1 }
    {
        path[NR] = $1; title[NR] = $2; action[NR] = $3; sep[NR] = $4; sub_[NR] = $5; delegate[NR] = $6
        if ($2 == "Open Recent") { recents++; recent = NR }
        if ($1 !~ /\// && $3 == "openDocument:") open = $1
        if ($3 == "clearRecentDocuments:" || $3 == "_openRecentDocument:") leftover++
    }
    END {
        if (recents != 1) fail("expected one \"Open Recent\" in File, found " recents + 0)
        if (recents >= 1) {
            if (path[recent] ~ /\//) fail("\"Open Recent\" is not a File menu item (" path[recent] ")")
            else if (open == "" || path[recent] != open + 1) fail("\"Open Recent\" (item " path[recent] ") is not directly after Open... (item " open ")")
            if (delegate[recent] != "OpenRecentMenu") fail("its submenu delegate is " delegate[recent] ", not OpenRecentMenu")
            n = 0
            for (i = 1; i <= NR; i++) if (index(path[i], path[recent] "/") == 1 && path[i] !~ ("^" path[recent] "/[0-9]+/")) { n++; item[n] = i }
            names = title[item[1]] "|" title[item[2]]
            if (n != 4) fail("its submenu has " n " items, expected 4 (two files, a separator, Clear Menu)")
            else {
                if (names != "open-recent-check-2.md|open-recent-check-1.md" && names != "open-recent-check-1.md|open-recent-check-2.md")
                    fail("its first two items are \"" title[item[1]] "\" and \"" title[item[2]] "\", not the two files")
                if (sep[item[3]] != 1) fail("its third item is not a separator")
                if (title[item[4]] != "Clear Menu") fail("its last item is \"" title[item[4]] "\", not Clear Menu")
            }
        }
        if (leftover > 0) fail(leftover " item(s) of the system recent menu are left in File")
        if (failed) exit 1
        print "PASS: one Open Recent, directly after Open..., OpenRecentMenu with the two files, a separator and Clear Menu; nothing of the system menu left"
    }'
result=$?
rm -rf "$WORK"
exit $result
