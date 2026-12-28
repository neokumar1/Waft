#!/bin/bash
# Makes both forms of the app icon.
#
#   Support/AppIcon.icns   drawn by scripts/make-icon.swift, for older tools
#   Support/Assets.car     with the dark, clear and tinted looks, from Support/AppIcon.icon
#
# Only Xcode can make the second one. Without it, change Support/AppIcon.icon anyway:
# .github/workflows/icon.yml makes the file and a picture of every look on GitHub.
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p build
rm -rf build/AppIcon.iconset build/icon
mkdir build/AppIcon.iconset build/icon
scripts/swift.sh scripts/make-icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o Support/AppIcon.icns
echo "Made Support/AppIcon.icns"

if ! xcrun --find actool >/dev/null 2>&1; then
    echo "Skipped Support/Assets.car, which needs Xcode."
    exit 0
fi
xcrun actool Support/AppIcon.icon --compile build/icon --app-icon AppIcon --platform macosx --target-device mac \
    --minimum-deployment-target 26.0 --output-partial-info-plist build/icon/partial.plist --errors --warnings
# actool can fail and still say that all went well.
[[ -s build/icon/Assets.car ]] || { echo "Xcode didn't make the icon." >&2; exit 1; }
cp build/icon/Assets.car Support/Assets.car
echo "Made Support/Assets.car"
