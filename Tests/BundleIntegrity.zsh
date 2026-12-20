#!/bin/zsh
set -euo pipefail

# Negative checks run on a disposable copy. The altered copy is never launched.
original=${1:A}
work=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/ShutterKey-check.XXXXXX")
trap '/bin/rm -rf -- "$work"' EXIT
copy="$work/ShutterKey.app"
/usr/bin/codesign --verify --strict --all-architectures "$original"
/usr/bin/ditto "$original" "$copy"
/usr/bin/codesign --verify --strict --all-architectures "$copy"

function require_invalid_seal() {
    if /usr/bin/codesign --verify --strict --all-architectures "$copy" >/dev/null 2>&1; then
        print -u2 "Unexpected success for $1"
        exit 1
    fi
}

for file in Contents/Resources/ShutterKey-Camera{,-en}.mobileconfig; do
    print ' ' >> "$copy/$file"
    require_invalid_seal 'modified profile'
    /bin/rm "$copy/$file"
    require_invalid_seal 'missing profile'
    /bin/cp "$original/$file" "$copy/$file"
    /usr/bin/codesign --verify --strict --all-architectures "$copy"
done
/usr/bin/plutil -replace CFBundleDisplayName -string TestCopy "$copy/Contents/Info.plist"
require_invalid_seal 'altered bundle metadata'
/usr/bin/codesign --verify --strict --all-architectures "$original"
print 'Signature checks rejected changed resources, missing resources and modified metadata.'
