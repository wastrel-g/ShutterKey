#!/bin/zsh
set -euo pipefail

fixture=$1
work=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/ShutterKey-Update.XXXXXX")
work=${work:A}
trap '/bin/rm -rf -- "$work"' EXIT
app="$work/ShutterKey.app"

function make_update_fixture() {
    local identifier="$1" build="$2" version="$3"
    /bin/rm -rf -- "$app"
    /bin/mkdir -p "$app/Contents/MacOS"
    /bin/cp "$fixture" "$app/Contents/MacOS/ShutterKey"
    cat > "$app/Contents/Info.plist" <<PLIST
<plist version="1.0"><dict>
    <key>CFBundleName</key><string>Update Fixture</string>
    <key>CFBundleIdentifier</key><string>$identifier</string>
    <key>CFBundleExecutable</key><string>ShutterKey</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>$build</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>LSUIElement</key><true/>
</dict></plist>
PLIST
    /usr/bin/codesign --force --options runtime --timestamp=none --sign - "$app" 2>/dev/null
}

function save_update_fixture() {
    /usr/bin/ditto -c -k --norsrc --keepParent "$app" "$work/$1.zip"
}

for mode in manual automatic; do
    id="app.shutterkey.tests.$(/usr/bin/uuidgen)"
    make_update_fixture "$id.other" 2 1.1.0
    save_update_fixture foreign
    make_update_fixture "$id" 2 1.1.0
    save_update_fixture good
    print ' ' >> "$app/Contents/Info.plist"
    save_update_fixture changed
    make_update_fixture "$id" 1 1.0.0
    /bin/rm -f "$work/started"
    "$app/Contents/MacOS/ShutterKey" "$mode"
    /usr/bin/codesign --verify --strict "$app"
    [[ $(/usr/bin/plutil -extract CFBundleVersion raw "$app/Contents/Info.plist") == 2 ]]
done
