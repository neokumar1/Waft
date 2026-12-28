#!/bin/bash
# Makes both forms of the app icon.
#
#   Support/AppIcon.icns   drawn by scripts/make-icon.swift, for older tools
#   Support/Assets.car     with the dark, clear and tinted looks, from Support/AppIcon.icon
#
# With Xcode, Apple's own tool makes the second one. Without it, scripts/compile-icon.m does.
# .github/workflows/icon.yml makes it with Xcode on GitHub, with a picture of every look.
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p build
rm -rf build/AppIcon.iconset build/icon
mkdir build/AppIcon.iconset build/icon
scripts/swift.sh scripts/make-icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o Support/AppIcon.icns
echo "Made Support/AppIcon.icns"

if ! xcrun --find actool >/dev/null 2>&1; then
    xcrun clang -Wall -fobjc-arc -framework Foundation -framework CoreGraphics scripts/compile-icon.m -o build/icon/compile-icon
    build/icon/compile-icon Support/AppIcon.icon build/icon/Assets.car
    cp build/icon/Assets.car Support/Assets.car
    echo "Made Support/Assets.car without Xcode"
    exit 0
fi
xcrun actool Support/AppIcon.icon --compile build/icon --app-icon AppIcon --platform macosx --target-device mac \
    --minimum-deployment-target 26.0 --output-partial-info-plist build/icon/partial.plist --errors --warnings
# actool can fail and still say that all went well.
[[ -s build/icon/Assets.car ]] || { echo "Xcode didn't make the icon." >&2; exit 1; }
cp build/icon/Assets.car Support/Assets.car
echo "Made Support/Assets.car"
