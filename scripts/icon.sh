#!/bin/bash
# Makes Support/Assets.car, the app icon with its dark, clear and tinted looks, from Support/AppIcon.icon.
# Without Xcode, .github/workflows/icon.yml does the same on GitHub, with a picture of every look.
set -euo pipefail
cd "$(dirname "$0")/.."

if ! xcrun --find actool >/dev/null 2>&1; then
    echo "This takes Xcode. Without it, run Icon under Actions on GitHub and copy its Assets.car to Support." >&2
    exit 1
fi
rm -rf build/icon
mkdir -p build/icon
xcrun actool Support/AppIcon.icon --compile build/icon --app-icon AppIcon --platform macosx --target-device mac \
    --minimum-deployment-target 26.0 --output-partial-info-plist build/icon/partial.plist --errors --warnings
# actool can fail and still say that all went well.
[[ -s build/icon/Assets.car ]] || { echo "Xcode didn't make the icon." >&2; exit 1; }
cp build/icon/Assets.car Support/Assets.car
echo "Made Support/Assets.car"
