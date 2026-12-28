#!/bin/bash
# Builds build/Waft.app.
#   CONFIG=debug            faster builds while working on Waft
#   SIGN_IDENTITY="..."     sign with a Developer ID instead of ad-hoc
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $(uname -m) != arm64 ]]; then
    echo "Waft is for Apple silicon Macs." >&2
    exit 1
fi

identity=${SIGN_IDENTITY:--}
config=${CONFIG:-release}
scripts/swift.sh build -c "$config" --product Waft
scripts/swift.sh build -c "$config" --product WaftHelper
products=$(scripts/swift.sh build -c "$config" --show-bin-path)

app=build/Waft.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Library/Helpers" "$app/Contents/Resources"
cp Support/Info.plist "$app/Contents/Info.plist"
# A Waft you're working on keeps its own settings, apart from the one you use.
[[ $config != debug ]] || plutil -replace CFBundleIdentifier -string dev.waft.Waft.debug "$app/Contents/Info.plist"
cp Support/AppIcon.icns "$app/Contents/Resources/"
# The same icon with its dark, clear and tinted looks. See scripts/icon.sh.
[[ ! -f Support/Assets.car ]] || cp Support/Assets.car "$app/Contents/Resources/"
cp "$products/Waft" "$app/Contents/MacOS/Waft"
cp "$products/WaftHelper" "$app/Contents/Library/Helpers/WaftHelper"
cp -R "$products/Waft_WaftStage.bundle" "$app/Contents/Resources/"
cp LICENSE THIRD_PARTY.md "$app/Contents/Resources/"

# The hardened runtime matters here: it stops other software from loading code into
# Waft and borrowing its permission to talk to the fan helper.
timestamp=()
[[ $identity == - ]] || timestamp=(--timestamp)
codesign --force --options runtime ${timestamp[@]+"${timestamp[@]}"} --identifier dev.waft.helper --sign "$identity" "$app/Contents/Library/Helpers/WaftHelper"
codesign --force --options runtime ${timestamp[@]+"${timestamp[@]}"} --sign "$identity" "$app"
codesign --verify --strict --deep "$app"
echo "Built $app"
