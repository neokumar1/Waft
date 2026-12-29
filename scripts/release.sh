#!/bin/bash
# Makes everything a release needs in build/release: Waft.dmg, its checksum and the notes.
#
#   scripts/release.sh          to try it out
#   scripts/release.sh v1.0.0   also checks that the tag fits the version
#
# With a paid Apple developer account, set SIGN_IDENTITY, NOTARY_KEY (a file), NOTARY_KEY_ID and
# NOTARY_ISSUER, and macOS will open Waft without a warning. Nobody has been able to try that yet.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "$1" >&2; exit 1; }
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Support/Info.plist)
[[ $# -eq 0 || $1 == "v$version" ]] || fail "The tag is $1, but Support/Info.plist says $version."
address=$(sed -nE 's|.*owner = "([^"]+)", repository = "([^"]+)".*|https://github.com/\1/\2|p' Sources/Waft/Model/Project.swift)
[[ -n $address && $address != */OWNER/* ]] || fail "Set the owner in Sources/Waft/Model/Project.swift first. Reports and update checks go there."

out=build/release
rm -rf "$out"
mkdir -p "$out"
awk -v heading="## $version" 'index($0, "## ") == 1 { on = index($0, heading) == 1; next } on' CHANGELOG.md > "$out/notes.md"
grep -q '[^[:space:]]' "$out/notes.md" || fail "CHANGELOG.md says nothing about $version."
{
    printf '\nTo install it, follow [these steps](%s#install).' "$address"
    [[ -n ${NOTARY_KEY:-} ]] || printf ' macOS will warn you the first time, because Waft has no paid Apple signature.'
    echo
} >> "$out/notes.md"

scripts/bundle.sh
check=$(mktemp -d)
trap 'hdiutil detach -quiet -force "$check/disk" 2>/dev/null || true; rm -rf "$check"' EXIT
notarize() { xcrun notarytool submit "$1" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" --wait; }
# First Waft itself, so that it also opens without the internet, then the image around it.
if [[ -n ${NOTARY_KEY:-} ]]; then
    ditto -c -k --keepParent build/Waft.app "$check/Waft.zip"
    notarize "$check/Waft.zip"
    xcrun stapler staple build/Waft.app
fi
scripts/make-dmg.sh "$out/Waft.dmg"
if [[ -n ${NOTARY_KEY:-} ]]; then
    notarize "$out/Waft.dmg"
    xcrun stapler staple "$out/Waft.dmg"
fi
(cd "$out" && shasum -a 256 Waft.dmg > Waft.dmg.sha256)

# What people get has to be what was built.
mkdir "$check/disk"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$check/disk" "$out/Waft.dmg"
codesign --verify --strict --deep "$check/disk/Waft.app"
diff -r build/Waft.app "$check/disk/Waft.app"
[[ $(readlink "$check/disk/Applications") == /Applications && -s "$check/disk/.DS_Store" && -s "$check/disk/.background.tiff" ]] || fail "The installer's window isn't complete."
echo "Made $out/Waft.dmg, version $version"
