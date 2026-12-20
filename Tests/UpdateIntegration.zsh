#!/bin/zsh
set -euo pipefail

fixture=${1:A}
work=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/ShutterKey-Update.XXXXXX")
work=${work:A}
trap '/bin/rm -rf -- "$work"' EXIT
app="$work/ShutterKey.app"
info="$app/Contents/Info.plist"
key=$(/usr/bin/plutil -extract ShutterKeyUpdatePublicKey raw Resources/Info.plist)
id="app.shutterkey.tests.$(/usr/bin/uuidgen)"

function sign_fixture() {
    /usr/bin/codesign --force --options runtime --timestamp=none --sign - "$app" 2>/dev/null
}

function make_update_fixture() {
    local identifier="$1" build="$2" version="$3"
    /bin/rm -rf -- "$app"
    /bin/mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    /bin/cp "$fixture" "$app/Contents/MacOS/ShutterKey"
    /bin/cp Resources/ShutterKey-Camera{,-en}.mobileconfig "$app/Contents/Resources/"
    cat > "$info" <<PLIST
<plist version="1.0"><dict>
    <key>CFBundleName</key><string>Update Fixture</string>
    <key>CFBundleIdentifier</key><string>$identifier</string>
    <key>CFBundleExecutable</key><string>ShutterKey</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>$build</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>ShutterKeyUpdatePublicKey</key><string>$key</string>
    <key>LSUIElement</key><true/>
</dict></plist>
PLIST
    sign_fixture
}

function save_update_fixture() {
    /usr/bin/ditto -c -k --norsrc --keepParent "$app" "$work/$1.zip"
}

make_update_fixture "$id.other" 2 1.1.0
save_update_fixture foreign
make_update_fixture "$id" 3 1.2.0
save_update_fixture newer
/bin/mv "$app" "$work/Newer.app"
for variant in good profile english malformed key invalid-key os-type os-missing os-new os-invalid architecture; do
    make_update_fixture "$id" 2 1.1.0
    case "$variant" in
        profile) /bin/rm "$app/Contents/Resources/ShutterKey-Camera.mobileconfig" ;;
        english) /bin/rm "$app/Contents/Resources/ShutterKey-Camera-en.mobileconfig" ;;
        malformed) /usr/bin/plutil -replace PayloadContent.0.allowCamera -bool YES "$app/Contents/Resources/ShutterKey-Camera.mobileconfig" ;;
        key) /usr/bin/plutil -remove ShutterKeyUpdatePublicKey "$info" ;;
        invalid-key) /usr/bin/plutil -replace ShutterKeyUpdatePublicKey -string invalid "$info" ;;
        os-type) /usr/bin/plutil -replace LSMinimumSystemVersion -integer 14 "$info" ;;
        os-missing) /usr/bin/plutil -remove LSMinimumSystemVersion "$info" ;;
        os-new) /usr/bin/plutil -replace LSMinimumSystemVersion -string "999.0" "$info" ;;
        os-invalid) /usr/bin/plutil -replace LSMinimumSystemVersion -string "14..0" "$info" ;;
        architecture)
            other=arm64
            [[ $(/usr/bin/uname -m) == arm64 ]] && other=x86_64
            print 'int main(void) { return 1; }' | /usr/bin/xcrun clang -target "$other-apple-macosx14.0" -x c - -o "$app/Contents/MacOS/ShutterKey"
            ;;
    esac
    sign_fixture
    save_update_fixture "$variant"
    if [[ $variant == good ]]; then
        print ' ' >> "$info"
        save_update_fixture changed
    fi
done

function run_original() {
    make_update_fixture "$id" 1 1.0.0
    /bin/rm -f "$work/started" "$work/accepted"
    "$app/Contents/MacOS/ShutterKey" "$1"
    /usr/bin/codesign --verify --strict "$app"
}

run_original failures
[[ $(/usr/bin/plutil -extract CFBundleVersion raw "$info") == 1 ]]
run_original interrupted
[[ $(/usr/bin/plutil -extract CFBundleVersion raw "$info") == 2 ]]
"$app/Contents/MacOS/ShutterKey" recover
[[ $(/usr/bin/plutil -extract CFBundleVersion raw "$info") == 1 ]]
"$app/Contents/MacOS/ShutterKey" confirm
for mode in manual automatic; do
    run_original "$mode"
    [[ $(/usr/bin/plutil -extract CFBundleVersion raw "$info") == 2 ]]
done
run_original external
[[ $(/usr/bin/plutil -extract CFBundleVersion raw "$info") == 3 ]]
print 'All temporary update workflows passed.'
