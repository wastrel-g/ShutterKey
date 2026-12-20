#!/bin/zsh
set -euo pipefail

build=${1:A}
signing_identity=$2
name=ShutterKey.dmg
stage=$(/usr/bin/mktemp -d "$build/.package.XXXXXX")
image="$stage/image"
app="$image/ShutterKey.app"
contents="$app/Contents"
volume="$stage/volume"
mounted=0

function cleanup_package_stage() {
    if (( mounted )); then
        /usr/bin/hdiutil detach -quiet "$volume" || return 1
    fi
    /bin/rm -rf -- "$stage"
}
trap cleanup_package_stage EXIT

function verify_app_copy() {
    /usr/bin/codesign --verify --strict --all-architectures "$1"
    /usr/bin/diff -rq "$app" "$1"
}

function finder_layout() {
    PYTHONPATH="$stage/modules" python3 -B -s Tools/InstallerLayout.py "$volume" "$stage/layout.json" "$@"
}

/bin/mkdir -p "$contents/MacOS" "$contents/Resources" "$volume" "$build/dist"
/bin/cp Resources/Info.plist "$contents/"
/bin/cp "$build/ShutterKey.icns" Resources/ShutterKey-Camera{,-en}.mobileconfig "$contents/Resources/"
/usr/bin/xcrun lipo -create "$build"/slices/{arm64,x86_64}/ShutterKey -output "$contents/MacOS/ShutterKey"
for arch in arm64 x86_64; do
    /usr/bin/xcrun lipo "$contents/MacOS/ShutterKey" -verify_arch "$arch"
done

if [[ "$signing_identity" == "-" ]]; then
    time_option="--timestamp=none"
    print "Local signing only. This disk image is not notarized."
else
    time_option="--timestamp"
fi
/usr/bin/codesign --force --options runtime "$time_option" --sign "$signing_identity" "$app"
/usr/bin/codesign --verify --strict --all-architectures "$app"
"$build/tests" "$app"
/usr/bin/ditto -c -k --norsrc --keepParent "$app" "$stage/ShutterKey.zip"
/usr/bin/ditto -x -k "$stage/ShutterKey.zip" "$stage/unpacked"
verify_app_copy "$stage/unpacked/ShutterKey.app"

python3 -m pip --disable-pip-version-check install -q --target "$stage/modules" \
    --only-binary=:all: --no-deps --no-compile --require-hashes -r Tools/installer-requirements.txt
"$build/installer/design" "$stage"
/usr/bin/hdiutil create -quiet -volname ShutterKey -fs HFS+ -size 40m "$stage/canvas.dmg"
/usr/bin/hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$volume" "$stage/canvas.dmg"
mounted=1
/usr/bin/ditto "$app" "$volume/ShutterKey.app"
/bin/ln -s /Applications "$volume/Applications"
/bin/mkdir "$volume/.background"
/usr/bin/tiffutil -cathidpicheck "$stage/Wave.tiff" "$stage/Wave@2x.tiff" -out "$volume/.background/Wave.tiff"
/bin/cp "$build/ShutterKey.icns" "$volume/.VolumeIcon.icns"
/usr/bin/SetFile -a C "$volume"
finder_layout
/usr/bin/hdiutil detach -quiet "$volume"
mounted=0
/usr/bin/hdiutil convert -quiet "$stage/canvas.dmg" -format UDZO -o "$stage/$name"
if [[ "$signing_identity" != "-" ]]; then
    /usr/bin/codesign --timestamp --sign "$signing_identity" "$stage/$name"
fi
/usr/bin/hdiutil verify -quiet "$stage/$name"
/usr/bin/hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$volume" "$stage/$name"
mounted=1
verify_app_copy "$volume/ShutterKey.app"
finder_layout --verify
[[ $(/usr/bin/readlink "$volume/Applications") == /Applications ]]
/usr/bin/hdiutil detach -quiet "$volume"
mounted=0

/bin/mv -f "$stage/$name" "$stage/ShutterKey.zip" "$build/dist/"
cd "$build/dist"
/bin/rm -f ShutterKey.update.json
/usr/bin/shasum -a 256 "$name" ShutterKey.zip > SHA256SUMS
/usr/bin/shasum -a 256 -c SHA256SUMS
print "$build/dist/$name"
