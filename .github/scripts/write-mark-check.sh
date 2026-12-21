#!/bin/bash
# write-mark-check.sh [ENTITLEMENTS]
#
# Do the App Store build's entitlements keep com.apple.quarantine off a
# document that a sandboxed app WRITES (Source Edit's save), bookmarks
# read-write or notes on the system's recent list? With
# com.apple.security.files.user-selected.executable they do; without it
# macOS marks the file, and some programs then refuse to open it.
#
# Compiles a small windowless app, signs it ad hoc with ENTITLEMENTS (default:
# the project's own file), hands it three files as a double-click does (`open`:
# only a file the reader chose counts, a path exception does not) and reads
# the attribute. The control is the same app without that one entitlement: it
# must be marked, or this Mac's check proves nothing. No window, no keys.
# Exit 0 = pass, 1 = a file was marked, 2 = could not run or no control.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ENTITLEMENTS="${1:-$HERE/../../QuickMD/QuickMD/QuickMD.entitlements}"
KEY='com\.apple\.security\.files\.user-selected\.executable'
[ -f "$ENTITLEMENTS" ] || { echo "COULD NOT RUN: no entitlements at $ENTITLEMENTS"; exit 2; }
WORK="$(mktemp -d)" || exit 2
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/probe.swift" <<'SWIFT'
import AppKit

/// The file's name picks what is done with it, as QuickMD's sandboxed build does it.
final class Probe: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            switch url.deletingPathExtension().lastPathComponent {
            case "write":     // DocumentFileWriter.overwriteInPlace
                do {
                    let handle = try FileHandle(forWritingTo: url)
                    try handle.write(contentsOf: Data("# Saved\n".utf8))
                    try handle.truncate(atOffset: 8)
                    try handle.close()
                } catch { print("write: \(error)") }
            case "bookmark":  // a read-write bookmark, as the system makes for its lists
                if (try? url.bookmarkData(options: .withSecurityScope)) == nil { print("bookmark: not made") }
            case "recent":    // the system's recent list
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
            default: break
            }
        }
        FileManager.default.createFile(atPath: NSHomeDirectory() + "/done", contents: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { NSApp.terminate(nil) }
    }
}

let probe = Probe()
NSApplication.shared.delegate = probe
NSApp.setActivationPolicy(.prohibited)
DispatchQueue.main.asyncAfter(deadline: .now() + 30) { NSApp.terminate(nil) }
NSApp.run()
SWIFT
xcrun swiftc "$WORK/probe.swift" -o "$WORK/probe" || { echo "COULD NOT RUN: the probe does not compile"; exit 2; }

# run NAME ENTITLEMENTS : prints one line per file; sets `marked` to how many of the three are marked
run() {
    local name="$1" app="$WORK/$1.app" id="pl.falami.studio.QuickMD.writecheck.$1" docs="$WORK/docs-$1" f value i=0
    mkdir -p "$app/Contents/MacOS" "$docs"
    cp "$WORK/probe" "$app/Contents/MacOS/$name"
    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$id</string><key>CFBundleName</key><string>$name</string>
<key>CFBundleExecutable</key><string>$name</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string><key>LSUIElement</key><true/>
<key>CFBundleDocumentTypes</key><array><dict><key>CFBundleTypeRole</key><string>Editor</string>
<key>LSHandlerRank</key><string>None</string><key>LSItemContentTypes</key><array><string>public.data</string></array></dict></array>
</dict></plist>
PLIST
    codesign --force --options runtime -s - --entitlements "$2" "$app" 2>/dev/null || { echo "COULD NOT RUN: signing failed"; exit 2; }
    local done="$HOME/Library/Containers/$id/Data/done"
    rm -f "$done"
    for f in write bookmark recent; do printf '# A document\n' > "$docs/$f.md"; done
    open -g -n --stdout "$WORK/$name.log" -a "$app" "$docs/write.md" "$docs/bookmark.md" "$docs/recent.md"
    while [ ! -e "$done" ] && [ $i -lt 60 ]; do sleep 0.5; i=$((i + 1)); done
    [ -e "$done" ] || { echo "COULD NOT RUN: $name never got its files (or is not sandboxed)"; exit 2; }
    sleep 6  # the recent list's bookmark is made by the system, a moment later
    marked=0
    for f in write bookmark recent; do
        value=$(xattr -p com.apple.quarantine "$docs/$f.md" 2>/dev/null) && marked=$((marked + 1))
        printf '  %-10s %-10s %s\n' "$name" "$f" "${value:-none}"
        value=""
    done
    [ -s "$WORK/$name.log" ] && { echo "COULD NOT RUN: $name could not do its part:"; cat "$WORK/$name.log"; exit 2; }
    [ "$(cat "$docs/write.md")" = "# Saved" ] || { echo "COULD NOT RUN: $name did not write its file"; exit 2; }
}

echo "macOS $(sw_vers -productVersion), $ENTITLEMENTS"
cp "$ENTITLEMENTS" "$WORK/without.plist"
plutil -remove "$KEY" "$WORK/without.plist" >/dev/null 2>&1
run control "$WORK/without.plist"
[ "$marked" = 3 ] || { echo "NO CONTROL: without the entitlement $marked of 3 files are marked here; the check proves nothing"; exit 2; }
run project "$ENTITLEMENTS"
[ "$marked" = 0 ] && { echo "PASS: no file is marked with the project's entitlements"; exit 0; }
echo "FAIL: $marked of 3 files are marked with the project's entitlements"
exit 1
