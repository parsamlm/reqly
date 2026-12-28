#!/bin/bash
# Makes the public keyring of a throwaway key, for packages that are never released: CI's, and
# those of linux-release.yml's runs by hand before Reqly's own key is committed.
#   linux/scripts/throwaway-keyring.sh <keyring>
# The key is shaped as Reqly's apt key will be once it has moved on to its next subkey: a main key
# that only certifies, a first signing subkey as if on 2020-01-01, a second a month later, and the
# first revoked a month after that, so the time package.sh writes beside the keyring is the
# revocation's, which CI checks. It's made as if in 2020, so it's older than any key of Reqly's:
# postinst copies a keyring only when it's at least as new as the one it copied before, so a
# package that carries this one, installed over a Reqly from apt, leaves that Reqly's key in place.
# Only the public keyring is kept: the key's folder, a temporary one, goes, and its agent, once the
# keyring is out, so nothing can sign for it. It uses gpg and gpg-agent.
set -euo pipefail

if [[ $# -ne 1 || -z $1 || $1 == -* ]]; then
    sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//' >&2
    exit 2
fi
out=$1
GNUPGHOME=$(mktemp -d "${TMPDIR:-/tmp}/reqly-throwaway.XXXXXX")
export GNUPGHOME
trap 'gpgconf --kill gpg-agent 2>/dev/null || true; rm -rf "$GNUPGHOME"' EXIT
chmod 0700 "$GNUPGHOME"
gpg=(gpg --batch --pinentry-mode loopback --passphrase '')
"${gpg[@]}" --faked-system-time '20200101T000000!' --quick-gen-key \
    'Reqly CI throwaway key <ci@reqly.invalid>' ed25519 cert never 2>/dev/null
main=$(gpg --batch --with-colons --list-keys 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
"${gpg[@]}" --faked-system-time '20200101T000000!' --quick-add-key "$main" ed25519 sign never 2>/dev/null
"${gpg[@]}" --faked-system-time '20200201T000000!' --quick-add-key "$main" ed25519 sign never 2>/dev/null
printf 'key 1\nrevkey\ny\n0\n\ny\nsave\n' |
    "${gpg[@]}" --faked-system-time '20200301T000000!' --command-fd 0 --edit-key "$main" >/dev/null 2>&1
subkeys=$(gpg --batch --with-colons --list-keys 2>/dev/null | awk -F: '$1 == "sub" { print $2 $6 }' | tr '\n' ' ')
if [[ $subkeys != "r$(date -u -d 2020-01-01 +%s) u$(date -u -d 2020-02-01 +%s) " ]]; then
    echo "throwaway-keyring.sh: the key's subkeys came out as $subkeys, not a first one revoked and a second." >&2
    exit 1
fi
mkdir -p "$(dirname "$out")"
gpg --batch --export >"$out"
echo "throwaway-keyring.sh: $out holds a throwaway key's public keyring, $main, whose secret half is gone."
