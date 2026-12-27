#!/bin/bash
# Runs SwiftPM with settings that work with or without Xcode.
#
# The macOS 27 SDK turns SwiftUI's @State into a macro whose plugin only ships
# with Xcode, so with Command Line Tools alone Waft builds against the 26 SDK.
set -euo pipefail
cd "$(dirname "$0")/.."

developer=$(xcode-select -p)
flags=()
if [[ $developer == */CommandLineTools ]]; then
    sdk=$(ls -d "$developer"/SDKs/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1)
    if [[ -z $sdk ]]; then
        echo "Waft needs the macOS 26 SDK. Install Xcode, or update Command Line Tools in Software Update." >&2
        exit 1
    fi
    export SDKROOT=$sdk
    flags=(-Xswiftc -plugin-path -Xswiftc "$developer/usr/lib/swift/host/plugins/testing")
fi

command=$1
shift
# Plain scripts don't take build flags.
[[ $command == *.swift ]] && exec swift "$command" "$@"
exec swift "$command" ${flags[@]+"${flags[@]}"} "$@"
