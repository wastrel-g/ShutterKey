#!/bin/zsh
set -euo pipefail

build=${1:A}
fixture=$(/usr/bin/mktemp -d "$build/.artifacts.XXXXXX")
trap '/bin/rm -rf -- "$fixture"' EXIT

function require_preflight_error() {
    local expected="$1"
    if "$build/sign-update" verify "$fixture" "$fixture/Info.plist" local > "$fixture/check.log" 2>&1; then
        print -u2 "Unexpected preflight success for $expected"
        exit 1
    fi
    /usr/bin/grep -Fq "$expected" "$fixture/check.log" || { /bin/cat "$fixture/check.log"; exit 1; }
    print "Preflight rejected $expected."
}

/bin/cp Resources/{Info.plist,ShutterKey-Camera.mobileconfig,ShutterKey-Camera-en.mobileconfig} "$fixture/"
/bin/cp "$build"/dist/ShutterKey.{zip,dmg} "$fixture/"
/usr/bin/plutil -replace CFBundleShortVersionString -string 999999.0.0 "$fixture/Info.plist"
require_preflight_error wrongBuild
/bin/cp Resources/Info.plist "$fixture/"
/usr/bin/plutil -replace CFBundleVersion -string 999999 "$fixture/Info.plist"
require_preflight_error wrongBuild
/bin/cp Resources/Info.plist "$fixture/"
print ' ' >> "$fixture/ShutterKey-Camera-en.mobileconfig"
require_preflight_error mismatchedProfiles
/bin/cp Resources/ShutterKey-Camera-en.mobileconfig "$fixture/"
/usr/bin/ditto -x -k "$fixture/ShutterKey.zip" "$fixture/disk"
/usr/bin/plutil -replace CFBundleVersion -string 999999 "$fixture/disk/ShutterKey.app/Contents/Info.plist"
/usr/bin/codesign --force --options runtime --timestamp=none --sign - "$fixture/disk/ShutterKey.app"
/usr/bin/hdiutil create -quiet -ov -srcfolder "$fixture/disk" -volname Test -format UDZO "$fixture/ShutterKey.dmg"
require_preflight_error mismatchedArchives
print 'Artifact preflight tests used no publisher credentials.'
