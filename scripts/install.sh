#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

osascript -e 'if application id "dev.waft.Waft" is running then tell application id "dev.waft.Waft" to quit' >/dev/null 2>&1 || true
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -xq Waft || break; sleep 0.3; done
rm -rf /Applications/Waft.app
ditto build/Waft.app /Applications/Waft.app
open /Applications/Waft.app
echo "Installed. Waft is in your Applications folder and menu bar."
