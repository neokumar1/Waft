#!/bin/bash
# Makes sure that an app is signed with the certificate whose fingerprint is in SECURITY.md.
#
#   scripts/check-certificate.sh build/Waft.app
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
codesign -d --extract-certificates="$work/certificate" "$1" 2>/dev/null || true
[[ -s $work/certificate0 ]] || { echo "$1 isn't signed with a certificate." >&2; exit 1; }
found=$(openssl x509 -inform der -in "$work/certificate0" -noout -fingerprint -sha1 | cut -d= -f2)
grep -qF "$found" SECURITY.md || { echo "$1 is signed with $found, which isn't the certificate in SECURITY.md." >&2; exit 1; }
echo "Signed with the certificate in SECURITY.md"
