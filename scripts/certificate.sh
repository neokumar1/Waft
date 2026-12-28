#!/bin/bash
# Makes the certificate Waft signs itself with, and puts it in your login keychain. Once is enough.
#
# It's free, and nobody vouches for it, so macOS still warns before the first start. But Waft's fan helper
# recognises the next version by it and doesn't need an administrator again. Whoever has its key can give
# every one of those helpers a new program that runs as root, so it must never leave your keychain, except
# for a backup or as a secret of the release workflow. See docs/releasing.md.
#
#   scripts/certificate.sh [keychain]
set -euo pipefail

keychain=${1:-login.keychain-db}
if security find-certificate -c Waft "$keychain" > /dev/null 2>&1; then
    echo "The keychain already has it."
    exit 0
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/settings" <<'END'
[req]
prompt = no
distinguished_name = name
x509_extensions = use
[name]
CN = Waft
[use]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
END
password=$(uuidgen)
/usr/bin/openssl req -x509 -newkey rsa:3072 -nodes -days 7300 -config "$work/settings" -keyout "$work/key" -out "$work/certificate" 2> /dev/null
/usr/bin/openssl pkcs12 -export -name Waft -inkey "$work/key" -in "$work/certificate" -out "$work/both.p12" -passout "pass:$password"
# Only codesign may use the key without asking.
security import "$work/both.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign > /dev/null
echo "Made it. Its fingerprint: $(/usr/bin/openssl x509 -in "$work/certificate" -noout -fingerprint -sha1 | cut -d= -f2)"
