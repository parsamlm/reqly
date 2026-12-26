#!/bin/bash
# Checks linux/scripts/apt-repository.sh with stand-in packages of a few KB, made here, and keys
# made here and thrown away: which releases each suite takes, from a folder and from GitHub's list
# read from a file, with file: addresses, so nothing reaches the network; what it refuses; the
# subkey's dates; the by-hash files it carries forward, a generation and no more; and that apt
# reads what it builds, through check. Run it as root in a throwaway container of a system Reqly
# supports, as CI does, with apt-utils, gpg, gpg-agent, gpgv, xz-utils, curl and jq installed:
#   linux/scripts/check-apt-repository.sh [gpgv|sqv]
# The argument is what apt must check signatures with there: gpgv on Ubuntu, sqv on Debian 13.
set -euo pipefail

if [[ ${1:-} == -h || ${1:-} == --help || $# -gt 1 || ($# -eq 1 && $1 != gpgv && $1 != sqv) ]]; then
    sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//' >&2
    exit 2
fi
verifier=${1:-}
script=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/apt-repository.sh
[[ $(id -u) -eq 0 && (-f /.dockerenv || -f /run/.containerenv) ]] ||
    { echo "check-apt-repository.sh: run it as root, in a throwaway container." >&2; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/reqly-apt-check.XXXXXX")
trap 'rm -rf "$work"' EXIT
# apt reads the trees as _apt.
chmod 0755 "$work"
start=$(date +%s)
passed=0

ok() {
    echo "ok: $*"
    passed=$((passed + 1))
}
bad() {
    echo "check-apt-repository.sh: $*" >&2
    exit 1
}
# Runs a command that must fail, saying something with this text in it.
refuses() {
    local what=$1 text=$2 said
    shift 2
    if said=$("$@" 2>&1); then
        bad "$what: apt-repository.sh didn't refuse. It said: $said"
    fi
    grep -qF -- "$text" <<<"$said" || bad "$what: apt-repository.sh refused otherwise: $said"
    ok "$what"
}

# A GnuPG folder with a main key that only certifies, and a signing subkey for each end given, such
# as never or 200d. Prints the main key's fingerprint and the subkeys', a line each.
newKey() {
    local home=$1 name=$2 passphrase=$3 main end
    shift 3
    install -d -m 0700 "$home"
    local gpg=(gpg --homedir "$home" --batch --pinentry-mode loopback --passphrase "$passphrase")
    "${gpg[@]}" --quick-gen-key "$name" ed25519 cert never 2>/dev/null
    main=$(gpg --homedir "$home" --batch --with-colons --list-keys | awk -F: '$1 == "fpr" && !n++ { print $10 }')
    for end in "$@"; do
        "${gpg[@]}" --quick-add-key "$main" ed25519 sign "$end" 2>/dev/null
    done
    # So no passphrase stays in its agent.
    gpgconf --homedir "$home" --kill gpg-agent
    gpg --homedir "$home" --batch --with-colons --list-keys | awk -F: '$1 == "fpr" { print $10 }'
}

# A stand-in for Reqly's package: its control fields, and the keyring postinst would copy.
fakeDeb() {
    local version=$1 arch=$2 carried=$3 out=$4 extra=${5:-}
    local root=$work/deb-root
    rm -rf "$root"
    mkdir -p "$root/DEBIAN" "$root/usr/share/reqly"
    cp "$carried" "$root/usr/share/reqly/reqly-archive-keyring.pgp"
    [[ -z $extra ]] || printf '%s\n' "$extra" >"$root/usr/share/reqly/extra"
    printf 'Package: reqly\nVersion: %s\nArchitecture: %s\nMaintainer: Reqly CI <ci@reqly.invalid>\n' \
        "$version" "$arch" >"$root/DEBIAN/control"
    printf 'Description: A stand-in for Reqly\n Made by check-apt-repository.sh.\n' >>"$root/DEBIAN/control"
    dpkg-deb --root-owner-group -Zxz -b "$root" "$out" >/dev/null
}

# A release in a folder, as GitHub has it: reqly-<version>-<arch>.deb for both, and SHA256SUMS.
release() {
    local folder=$1 tag=$2 debian=$3 carried=$4 arch
    local dir=$folder/$tag version=${2#linux-v}
    mkdir -p "$dir"
    for arch in amd64 arm64; do
        fakeDeb "$debian" "$arch" "$carried" "$dir/reqly-$version-$arch.deb"
    done
    (cd "$dir" && sha256sum reqly-*.deb >SHA256SUMS)
}

# GitHub's answer for a folder's releases, newest pages first as GitHub gives them, in two pages,
# with file: addresses, a release of the Mac's and one of Windows', and a draft that mustn't count.
githubPages() {
    local folder=$1 dir tag file
    for dir in "$folder"/linux-v*; do
        tag=$(basename "$dir")
        for file in "$dir"/*; do
            jq -n --arg name "$(basename "$file")" --arg url "file://$file" '{name: $name, browser_download_url: $url}'
        done | jq -s --arg tag "$tag" --argjson pre "$([[ ${tag#linux-v} == *-* ]] && echo true || echo false)" \
            '{tag_name: $tag, draft: false, prerelease: $pre, assets: .}'
    done >"$work/linux.json"
    jq -n '{tag_name: "v1.0.1", draft: false, prerelease: false, assets: []}' >"$work/others.json"
    jq -n '{tag_name: "windows-v1.0.0-beta.2", draft: false, prerelease: true, assets: []}' >>"$work/others.json"
    jq -n '{tag_name: "linux-v9.9.9", draft: true, prerelease: false, assets: []}' >>"$work/others.json"
    jq -s '.[:2]' "$work/linux.json"
    jq -s '.[2:]' "$work/linux.json" "$work/others.json"
}

# --- Keys and releases ----------------------------------------------------------------------------

mapfile -t key < <(newKey "$work/gnupg" 'Reqly CI throwaway key <ci@reqly.invalid>' '' never)
mapfile -t other < <(newKey "$work/other" 'Someone else <else@reqly.invalid>' '' never)
gpg --homedir "$work/gnupg" --batch --export >"$work/keyring.pgp"
gpg --homedir "$work/other" --batch --export >"$work/other.pgp"
subkey=${key[1]}
build() { GNUPGHOME=$work/gnupg bash "$script" build --keyring "$work/keyring.pgp" --signing-key "$subkey" "$@"; }

# Seven releases: stable takes the newest 3 releases, and beta the newest 3 of all, where beta.10
# comes after beta.9, and every beta before its release.
A=$work/releases-a
release "$A" linux-v1.0.0-beta.1 1.0.0~beta.1-1 "$work/keyring.pgp"
release "$A" linux-v1.0.0-beta.2 1.0.0~beta.2-1 "$work/keyring.pgp"
release "$A" linux-v1.0.0 1.0.0-1 "$work/keyring.pgp"
release "$A" linux-v1.0.1 1.0.1-1 "$work/keyring.pgp"
release "$A" linux-v1.1.0 1.1.0-1 "$work/keyring.pgp"
release "$A" linux-v1.2.0-beta.9 1.2.0~beta.9-1 "$work/keyring.pgp"
release "$A" linux-v1.2.0-beta.10 1.2.0~beta.10-1 "$work/keyring.pgp"
chosen='linux-v1.2.0-beta.10 1.2.0~beta.10-1 beta
linux-v1.2.0-beta.9 1.2.0~beta.9-1 beta
linux-v1.1.0 1.1.0-1 stable beta
linux-v1.0.1 1.0.1-1 stable
linux-v1.0.0 1.0.0-1 stable'

# --- What it takes --------------------------------------------------------------------------------

said=$(bash "$script" list --folder "$A")
[[ $said == "$chosen" ]] || bad "list --folder took:"$'\n'"$said"
ok "list takes each suite's newest 3 from a folder"
githubPages "$A" >"$work/releases.json"
said=$(bash "$script" list --github-json "$work/releases.json")
[[ $said == "$chosen" ]] || bad "list --github-json took:"$'\n'"$said"
ok "list takes the same from GitHub's list, in two pages, past the Mac's, Windows' and a draft"

CI=$work/releases-ci
release "$CI" linux-v1.0.0-ci42 1.0.0~~ci42-1 "$work/keyring.pgp"
release "$CI" linux-v1.0.0-ci42.1 1.0.0~~ci42.1-1 "$work/keyring.pgp"
release "$CI" linux-v1.0.0-beta.1 1.0.0~beta.1-1 "$work/keyring.pgp"
said=$(bash "$script" list --folder "$CI")
[[ $said == 'linux-v1.0.0-beta.1 1.0.0~beta.1-1 beta
linux-v1.0.0-ci42.1 1.0.0~~ci42.1-1 beta
linux-v1.0.0-ci42 1.0.0~~ci42-1 beta' ]] || bad "list took CI's versions as:"$'\n'"$said"
ok "a folder's CI versions are betas, before every beta"

githubPages "$CI" >"$work/ci.json"
refuses "GitHub's list with a CI version" "isn't named by a Linux release's tag" \
    bash "$script" list --github-json "$work/ci.json"
jq '[.[] | if .tag_name == "linux-v1.1.0" then .prerelease = true else . end]' "$work/releases.json" >"$work/odd.json"
refuses "a release GitHub calls a prerelease" "but its tag isn't a beta's" \
    bash "$script" list --github-json "$work/odd.json"
jq '[.[] | if .tag_name == "linux-v1.2.0-beta.9" then .prerelease = false else . end]' "$work/releases.json" \
    >"$work/odd.json"
refuses "a beta GitHub doesn't call a prerelease" "doesn't call it a prerelease" \
    bash "$script" list --github-json "$work/odd.json"
jq '[.[], {tag_name: "linux-v1.0", draft: false, prerelease: false, assets: []}]' "$work/releases.json" \
    >"$work/odd.json"
refuses "a tag that isn't a release's" "isn't named by a Linux release's tag" \
    bash "$script" list --github-json "$work/odd.json"
jq '[.[], .[0]]' "$work/releases.json" >"$work/odd.json"
refuses "a release GitHub lists twice" "lists the release" bash "$script" list --github-json "$work/odd.json"
printf '{"message": "Not Found"}\n' >"$work/odd.json"
refuses "an answer that isn't a list" "isn't GitHub's list of releases" \
    bash "$script" list --github-json "$work/odd.json"

# --- What it builds -------------------------------------------------------------------------------

build --folder "$A" "$work/tree-a" >"$work/said" 2>&1 || bad "build --folder failed: $(cat "$work/said")"
packages() { sed -n 's/^Version: //p' "$1/dists/$2/main/binary-$3/Packages" | tr '\n' ' ' | sed 's/ $//'; }
for arch in amd64 arm64; do
    [[ $(packages "$work/tree-a" stable $arch) == '1.1.0-1 1.0.1-1 1.0.0-1' ]] ||
        bad "stable's $arch Packages has $(packages "$work/tree-a" stable $arch)"
    [[ $(packages "$work/tree-a" beta $arch) == '1.2.0~beta.10-1 1.2.0~beta.9-1 1.1.0-1' ]] ||
        bad "beta's $arch Packages has $(packages "$work/tree-a" beta $arch)"
done
pool=$(cd "$work/tree-a/pool/main/r/reqly" && LC_ALL=C ls | tr '\n' ' ')
[[ $pool == 'reqly_1.0.0-1_amd64.deb reqly_1.0.0-1_arm64.deb reqly_1.0.1-1_amd64.deb reqly_1.0.1-1_arm64.deb '\
'reqly_1.1.0-1_amd64.deb reqly_1.1.0-1_arm64.deb reqly_1.2.0~beta.10-1_amd64.deb reqly_1.2.0~beta.10-1_arm64.deb '\
'reqly_1.2.0~beta.9-1_amd64.deb reqly_1.2.0~beta.9-1_arm64.deb ' ]] || bad "The pool has $pool"
ok "build puts each suite's versions in its Packages, newest first, and names the pool by control fields"

for file in index.html reqly-archive-keyring.pgp reqly-archive-keyring.asc; do
    [[ -f $work/tree-a/$file ]] || bad "The tree has no $file."
done
cmp -s "$work/tree-a/reqly-archive-keyring.pgp" "$work/keyring.pgp" || bad "The tree's keyring isn't the one given."
[[ $(head -n 1 "$work/tree-a/reqly-archive-keyring.asc") == '-----BEGIN PGP PUBLIC KEY BLOCK-----' ]] ||
    bad "The armored keyring isn't labelled as a public key."
gpg --homedir "$work/gnupg" --batch --dearmor <"$work/tree-a/reqly-archive-keyring.asc" |
    cmp -s - "$work/keyring.pgp" ||
    bad "The armored keyring has other bytes."
grep -qF "$(sed 's/\(....\)/\1 /g; s/ $//' <<<"${key[0]}")" "$work/tree-a/index.html" ||
    bad "index.html doesn't give the main key's fingerprint."
grep -qF 'href="https://reqly.net/docs/install/"' "$work/tree-a/index.html" ||
    bad "index.html doesn't link the install page."
ok "the tree has the keyring as given and armored, and index.html with the fingerprint and the install page"

for suite in stable beta; do
    release=$work/tree-a/dists/$suite/Release
    [[ $(sed -n '/^[A-Z]/p' "$release" | grep -v '^Date:' | grep -v '^SHA256:') == "Acquire-By-Hash: yes
Architectures: amd64 arm64
Codename: $suite
Components: main
Description: Reqly for Linux
Label: Reqly
Origin: Reqly
Suite: $suite" ]] || bad "dists/$suite/Release's fields are:"$'\n'"$(cat "$release")"
    packets=$(gpg --homedir "$work/gnupg" --batch --list-packets "$work/tree-a/dists/$suite/Release.gpg" 2>/dev/null)
    grep -q "keyid ${subkey: -16}" <<<"$packets" || bad "dists/$suite/Release.gpg isn't signed by the subkey."
done
ok "Release's fields are the fixed ones, with no Valid-Until and SHA256 alone, signed by the subkey"

bash "$script" check "$work/tree-a" ${verifier:+--verifier "$verifier"} >"$work/said" 2>&1 ||
    bad "check failed: $(cat "$work/said")"
grep -q "apt checked the signatures with ${verifier:-}" "$work/said" || bad "check said: $(cat "$work/said")"
ok "apt reads it through a file: source, ${verifier:-and its verifier} accepts it, and every version downloads"

build --github-json "$work/releases.json" "$work/tree-github" >"$work/said" 2>&1 ||
    bad "build --github-json failed: $(cat "$work/said")"
for suite in stable beta; do
    for arch in amd64 arm64; do
        cmp -s "$work/tree-a/dists/$suite/main/binary-$arch/Packages" \
            "$work/tree-github/dists/$suite/main/binary-$arch/Packages" ||
            bad "From GitHub's list, $suite's $arch Packages differs."
    done
done
diff -r "$work/tree-a/pool" "$work/tree-github/pool" >/dev/null || bad "From GitHub's list, the pool differs."
ok "build from GitHub's list, with its files from their addresses, makes the same indexes and pool"

# --- What it refuses ------------------------------------------------------------------------------

copyOf() { rm -rf "$2" && cp -a "$1" "$2"; }
copyOf "$A" "$work/odd"
printf 'x' >>"$work/odd/linux-v1.0.1/reqly-1.0.1-arm64.deb"
refuses "a .deb that doesn't match SHA256SUMS" "doesn't match its SHA256SUMS" build --folder "$work/odd" "$work/out"
copyOf "$A" "$work/odd"
fakeDeb 1.0.2-1 amd64 "$work/keyring.pgp" "$work/odd/linux-v1.0.1/reqly-1.0.1-amd64.deb"
(cd "$work/odd/linux-v1.0.1" && sha256sum reqly-*.deb >SHA256SUMS)
refuses "a .deb whose Version isn't its tag's" "should be reqly 1.0.1-1 for amd64" \
    build --folder "$work/odd" "$work/out"
copyOf "$A" "$work/odd"
fakeDeb 1.0.1-1 arm64 "$work/keyring.pgp" "$work/odd/linux-v1.0.1/reqly-1.0.1-amd64.deb"
(cd "$work/odd/linux-v1.0.1" && sha256sum reqly-*.deb >SHA256SUMS)
refuses "a .deb whose Architecture isn't its name's" "should be reqly 1.0.1-1 for amd64" \
    build --folder "$work/odd" "$work/out"
copyOf "$A" "$work/odd"
mv "$work/odd/linux-v1.0.1/reqly-1.0.1-arm64.deb" "$work/odd/linux-v1.0.1/reqly_1.0.1-1_arm64.deb"
(cd "$work/odd/linux-v1.0.1" && sha256sum reqly-1.0.1-amd64.deb reqly_1.0.1-1_arm64.deb >SHA256SUMS)
refuses "SHA256SUMS naming a file that isn't a release's .deb" "not reqly-1.0.1-amd64.deb" \
    build --folder "$work/odd" "$work/out"
copyOf "$A" "$work/odd"
rm "$work/odd/linux-v1.0.1/SHA256SUMS"
refuses "a release with no SHA256SUMS" "has no SHA256SUMS" build --folder "$work/odd" "$work/out"
mkdir -p "$work/odd/linux-v2"
refuses "a folder that isn't named by a tag" "isn't named by a Linux release's tag" \
    bash "$script" list --folder "$work/odd"

# A release's .debs that carry another keyring: an older one is left out, a suite's newest stops it.
copyOf "$A" "$work/odd"
release "$work/odd" linux-v1.0.0 1.0.0-1 "$work/other.pgp"
build --folder "$work/odd" "$work/tree-odd" >"$work/said" 2>&1 || bad "build failed: $(cat "$work/said")"
grep -qF "Leaving reqly 1.0.0-1 for amd64 out of stable" "$work/said" || bad "build said: $(cat "$work/said")"
[[ $(packages "$work/tree-odd" stable arm64) == '1.1.0-1 1.0.1-1' ]] ||
    bad "stable has $(packages "$work/tree-odd" stable arm64)"
ok "an older .deb whose keyring hasn't the subkey is left out, with a warning"
release "$work/odd" linux-v1.1.0 1.1.0-1 "$work/other.pgp"
refuses "a suite's newest .deb whose keyring hasn't the subkey" "stable's newest, carries a keyring without" \
    build --folder "$work/odd" "$work/out"

mkdir -p "$work/full" && touch "$work/full/file"
refuses "an out-dir that isn't empty" "isn't empty" build --folder "$A" "$work/full"
refuses "no GNUPGHOME" "Set GNUPGHOME" env -u GNUPGHOME bash "$script" build --folder "$A" \
    --keyring "$work/keyring.pgp" --signing-key "$subkey" "$work/out"
gpg --homedir "$work/gnupg" --batch --armor --export >"$work/armored.asc"
refuses "an armored keyring" "isn't a binary OpenPGP keyring" env GNUPGHOME="$work/gnupg" bash "$script" build \
    --folder "$A" --keyring "$work/armored.asc" --signing-key "$subkey" "$work/out"
cat "$work/keyring.pgp" "$work/other.pgp" >"$work/two.pgp"
refuses "a keyring with two main keys" "has 2 main keys" env GNUPGHOME="$work/gnupg" bash "$script" build \
    --folder "$A" --keyring "$work/two.pgp" --signing-key "$subkey" "$work/out"
# A main key that can sign, and one that has expired, made as if it were 2020, each with a subkey
# that signs, as package.sh refuses them too.
oddKey() {
    local home=$1 name=$2 uses=$3 end=$4 main
    shift 4
    install -d -m 0700 "$home"
    local gpg=(gpg --homedir "$home" --batch --pinentry-mode loopback --passphrase '' "$@")
    "${gpg[@]}" --quick-gen-key "$name" ed25519 "$uses" "$end" 2>/dev/null
    main=$(gpg --homedir "$home" --batch --with-colons --list-keys | awk -F: '$1 == "fpr" && !n++ { print $10 }')
    "${gpg[@]}" --quick-add-key "$main" ed25519 sign never 2>/dev/null
    gpgconf --homedir "$home" --kill gpg-agent
    gpg --homedir "$home" --batch --export >"$home.pgp"
    gpg --homedir "$home" --batch --with-colons --list-keys | awk -F: '$1 == "fpr" { print $10 }' | tail -n 1
}
signer=$(oddKey "$work/signs" 'Main key signs <signs@reqly.invalid>' sign,cert never)
refuses "a keyring whose main key can sign" "main key can sign" env GNUPGHOME="$work/signs" bash "$script" build \
    --folder "$A" --keyring "$work/signs.pgp" --signing-key "$signer" "$work/out"
signer=$(oddKey "$work/gone" 'Expired main key <gone@reqly.invalid>' cert 2020-06-01 \
    --faked-system-time 20200101T000000)
refuses "a keyring whose main key has expired" "main key has expired" env GNUPGHOME="$work/gone" bash "$script" \
    build --folder "$A" --keyring "$work/gone.pgp" --signing-key "$signer" "$work/out"
refuses "the main key as the signing key" "is the subkey's fingerprint, not the main key's" env \
    GNUPGHOME="$work/gnupg" bash "$script" build --folder "$A" --keyring "$work/keyring.pgp" --signing-key "${key[0]}" \
    "$work/out"
refuses "a signing key that isn't in GNUPGHOME" "gpg can't sign with" env GNUPGHOME="$work/other" bash "$script" build \
    --folder "$A" --keyring "$work/keyring.pgp" --signing-key "$subkey" "$work/out"

# --- The subkey's dates, and its passphrase -------------------------------------------------------

empty=$work/releases-none
mkdir -p "$empty"
mapfile -t soon < <(newKey "$work/soon" 'Soon <soon@reqly.invalid>' '' 7d)
gpg --homedir "$work/soon" --batch --export >"$work/soon.pgp"
refuses "a subkey that ends within 14 days" "within 14 days" env GNUPGHOME="$work/soon" bash "$script" build \
    --folder "$empty" --keyring "$work/soon.pgp" --signing-key "${soon[1]}" "$work/out"
mapfile -t year < <(newKey "$work/year" 'Year <year@reqly.invalid>' '' 200d)
gpg --homedir "$work/year" --batch --export >"$work/year.pgp"
GNUPGHOME=$work/year bash "$script" build --folder "$empty" --keyring "$work/year.pgp" --signing-key "${year[1]}" \
    "$work/tree-year" >"$work/said" 2>&1 || bad "build with a subkey of 200 days failed: $(cat "$work/said")"
grep -qF "has no subkey that ends later" "$work/said" || bad "build didn't warn: $(cat "$work/said")"
ok "a subkey that ends within a year, with none after it, signs with a warning"
mapfile -t next < <(newKey "$work/next" 'Next <next@reqly.invalid>' '' 200d never)
gpg --homedir "$work/next" --batch --export >"$work/next.pgp"
GNUPGHOME=$work/next bash "$script" build --folder "$empty" --keyring "$work/next.pgp" --signing-key "${next[1]}" \
    "$work/tree-next" >"$work/said" 2>&1 || bad "build with a next subkey failed: $(cat "$work/said")"
! grep -qF "warning" "$work/said" || bad "build warned: $(cat "$work/said")"
ok "a subkey that ends within a year, with a next one in the keyring, signs without a warning"

mapfile -t locked < <(newKey "$work/locked" 'Locked <locked@reqly.invalid>' 'a passphrase of its own' never)
gpg --homedir "$work/locked" --batch --export >"$work/locked.pgp"
printf 'not it\n' >"$work/wrong"
printf 'a passphrase of its own\n' >"$work/right"
refuses "the wrong passphrase" "gpg can't sign with" env GNUPGHOME="$work/locked" bash "$script" build \
    --folder "$empty" --keyring "$work/locked.pgp" --signing-key "${locked[1]}" --passphrase-file "$work/wrong" \
    "$work/out"
GNUPGHOME=$work/locked bash "$script" build --folder "$empty" --keyring "$work/locked.pgp" \
    --signing-key "${locked[1]}" --passphrase-file "$work/right" "$work/tree-locked" >"$work/said" 2>&1 ||
    bad "build with a passphrase failed: $(cat "$work/said")"
ok "a subkey with a passphrase signs with --passphrase-file"

# An empty repository, the first one published, which apt reads too.
for arch in amd64 arm64; do
    [[ ! -s $work/tree-next/dists/stable/main/binary-$arch/Packages ]] || bad "The empty tree has packages."
done
bash "$script" check "$work/tree-next" ${verifier:+--verifier "$verifier"} >"$work/said" 2>&1 ||
    bad "check of the empty tree failed: $(cat "$work/said")"
ok "an empty repository, with no releases yet, builds and apt reads it"

# --- The previous tree ----------------------------------------------------------------------------

hashes() { awk '/^SHA256:/ { on = 1; next } /^[^ ]/ { on = 0 } on && NF == 3 { print $3 "/" $1 }' "$1"; }
B=$work/releases-b
copyOf "$A" "$B"
release "$B" linux-v1.3.0 1.3.0-1 "$work/keyring.pgp"
build --folder "$B" --previous "$work/tree-a" "$work/tree-b" >"$work/said" 2>&1 ||
    bad "build with --previous failed: $(cat "$work/said")"
for suite in stable beta; do
    while read -r entry; do
        [[ -f $work/tree-b/dists/$suite/$(dirname "${entry%/*}")/by-hash/SHA256/${entry##*/} ]] ||
            bad "$suite's ${entry%/*} from the previous tree wasn't carried forward by its hash."
    done < <(hashes "$work/tree-a/dists/$suite/Release")
done
ok "the previous tree's indexes are carried forward by hash"
bash "$script" check "$work/tree-b" ${verifier:+--verifier "$verifier"} >"$work/said" 2>&1 ||
    bad "check of the tree with carried files failed: $(cat "$work/said")"
build --folder "$B" --previous "$work/tree-b" "$work/tree-c" >"$work/said" 2>&1 ||
    bad "build with --previous failed: $(cat "$work/said")"
for suite in stable beta; do
    while read -r entry; do
        if ! grep -qxF "$entry" <(hashes "$work/tree-b/dists/$suite/Release") &&
            [[ -f $work/tree-c/dists/$suite/$(dirname "${entry%/*}")/by-hash/SHA256/${entry##*/} ]]; then
            bad "$suite's ${entry%/*} from two trees ago was carried forward too."
        fi
    done < <(hashes "$work/tree-a/dists/$suite/Release")
done
ok "only the previous tree's are carried, not the ones before it"

refuses "a suite's newest going back" "would go back from 1.3.0-1" build --folder "$A" --previous "$work/tree-b" \
    "$work/out"
copyOf "$A" "$work/odd"
fakeDeb 1.1.0-1 amd64 "$work/keyring.pgp" "$work/odd/linux-v1.1.0/reqly-1.1.0-amd64.deb" "other bytes"
(cd "$work/odd/linux-v1.1.0" && sha256sum reqly-*.deb >SHA256SUMS)
refuses "a release's .deb that changed since the previous tree" "has other bytes" build --folder "$work/odd" \
    --previous "$work/tree-a" "$work/out"

echo "apt-repository.sh passed all $passed checks, in $(($(date +%s) - start)) s."
