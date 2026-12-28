#!/bin/bash
set -euo pipefail

osascript -e 'if application id "dev.waft.Waft" is running then tell application id "dev.waft.Waft" to quit' >/dev/null 2>&1 || true
if [[ -e /Library/LaunchDaemons/dev.waft.helper.plist || -e /Library/PrivilegedHelperTools/dev.waft.helper ]]; then
    echo "Removing the fan helper needs your administrator password."
    sudo sh -c 'launchctl bootout system/dev.waft.helper 2>/dev/null; rm -f /Library/LaunchDaemons/dev.waft.helper.plist /Library/PrivilegedHelperTools/dev.waft.helper /var/run/dev.waft.helper.active'
fi
rm -rf /Applications/Waft.app
rm -rf ~/Library/Caches/dev.waft.Waft
defaults delete dev.waft.Waft 2>/dev/null || true
echo "Waft is gone. Your fans are under macOS control."
