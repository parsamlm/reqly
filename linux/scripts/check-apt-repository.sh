#!/bin/bash
# Checks linux/scripts/apt-repository.sh with stand-in packages of a few KB, made here, and keys
# made here and thrown away: which releases each suite takes, from a folder, from GitHub's list read
# from a file, with file: addresses, and from GitHub's pages and files through a stand-in for curl,
# with a stand-in for gh's attestations and the commits tags name, so nothing reaches the network,
# with a tag that has moved since its release was built; that build --github stops
# before it downloads anything with a gh like Ubuntu's and Debian's own, which has no gh
# attestation; what it refuses; the keyrings the packages carry, with a subkey revoked, and that a
# .deb left out for its keyring isn't in the pool either; the time and sum beside them, two keyrings
# with other bytes but the same time, as from a clock behind, with one carried only by a release
# outside both suites, each release that carries the newer one named, and the run going on once
# they're drafts, and a keyring older than a lower version's, as with a subkey deleted, or carried
# by a beta outside both suites that sorts above a release served; the subkey's and the main key's
# dates, a subkey that has ended, served by releases that have it ended too, and that no agent signs
# once it's done; the by-hash files it carries forward, and for how long; that apt reads what it
# builds, through check; that a suite's newest never goes back from the tree before, unless
# --allow-older says it may; and that check, and apt, refuse a tree that's been changed. Run it as
# root in a throwaway container of a system Reqly supports, as CI does, with apt-utils, gpg,
# gpg-agent, gpgv, xz-utils, curl and jq installed:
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

# A copy of a folder, with its files' modes.
copyOf() { rm -rf "$2" && cp -a "$1" "$2"; }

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

# A keyring's time and sum, as package.sh writes them beside the keyring it carries: the newest
# time on any key, subkey or signature in it, on the line gpg gives after each one's packet.
stampOf() {
    local newest
    newest=$(gpg --homedir "$work/read" --batch --list-packets "$1" 2>/dev/null | awk '
        /^:(public (sub )?key|signature) packet:/ {
            getline; if (match($0, /created [0-9]+/)) print substr($0, RSTART + 8, RLENGTH - 8) }' |
        sort -n | tail -n 1)
    echo "$newest $(sha256sum <"$1" | cut -d ' ' -f 1)"
}
install -d -m 0700 "$work/read"

# A stand-in for Reqly's package: its control fields, the keyring postinst would copy, and beside
# it, the keyring's time and sum, or the line given, or none.
fakeDeb() {
    local version=$1 arch=$2 carried=$3 out=$4 extra=${5:-} time=${6:-}
    local root=$work/deb-root
    rm -rf "$root"
    mkdir -p "$root/DEBIAN" "$root/usr/share/reqly"
    cp "$carried" "$root/usr/share/reqly/reqly-archive-keyring.pgp"
    [[ -n $time ]] || time=$(stampOf "$carried")
    [[ $time == none ]] || printf '%s\n' "$time" >"$root/usr/share/reqly/reqly-archive-keyring.time"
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

# Someone else's key, then Reqly's a second later, so the two keyrings, which some cases carry side
# by side, have other times, and a release with Reqly's is newer than an older one with the other.
mapfile -t other < <(newKey "$work/other" 'Someone else <else@reqly.invalid>' '' never)
sleep 1
mapfile -t key < <(newKey "$work/gnupg" 'Reqly CI throwaway key <ci@reqly.invalid>' '' never)
gpg --homedir "$work/gnupg" --batch --export >"$work/keyring.pgp"
gpg --homedir "$work/other" --batch --export >"$work/other.pgp"
subkey=${key[1]}
build() { GNUPGHOME=$work/gnupg bash "$script" build --keyring "$work/keyring.pgp" --signing-key "$subkey" "$@"; }
# And Reqly's with a user ID a second later, newer than a keyring with both keys.
sleep 1
gpg --homedir "$work/gnupg" --batch --pinentry-mode loopback --passphrase '' \
    --quick-add-uid "${key[0]}" 'Reqly CI throwaway key, later <ci-later@reqly.invalid>' 2>/dev/null
gpgconf --homedir "$work/gnupg" --kill gpg-agent
gpg --homedir "$work/gnupg" --batch --export >"$work/keyring-later.pgp"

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

# GitHub's pages, from a stand-in for curl first on PATH, which answers page N of the releases with
# $PAGES/N.json, and an empty list past the last, and reads the headers it's given; and a release's
# files, from $ASSETS/<tag>/<name>. It writes each address it's asked for in $CURL_LOG, when that's
# set.
mkdir -p "$work/bin" "$work/pages"
cat >"$work/bin/curl" <<'EOF'
#!/bin/bash
out= url= config=
while (($#)); do
    case $1 in
        -o | -K | --proto | --proto-redir | --retry)
            [[ $1 != -o ]] || out=$2
            [[ $1 != -K ]] || config=$2
            shift 2
            ;;
        -*) shift ;;
        *) url=$1; shift ;;
    esac
done
[[ -z ${CURL_LOG:-} ]] || printf '%s\n' "$url" >>"$CURL_LOG"
[[ $config != - ]] || cat >/dev/null
if [[ -n $out && $url =~ ^https://github\.com/owner/reqly/releases/download/([^/]+)/([^/]+)$ ]]; then
    cp "$ASSETS/${BASH_REMATCH[1]}/${BASH_REMATCH[2]}" "$out" || exit 22
    exit 0
fi
[[ -n $out && $url =~ ^https://api\.github\.com/repos/[^/]+/[^/]+/releases\?per_page=100\&page=([0-9]+)$ ]] || exit 22
page=$PAGES/${BASH_REMATCH[1]}.json
if [[ -f $page ]]; then cp "$page" "$out"; else echo '[]' >"$out"; fi
EOF
chmod 0755 "$work/bin/curl"
fromPages() { env PATH="$work/bin:$PATH" PAGES="$work/pages" bash "$script" list --github owner/reqly; }
jq -c '.' "$work/releases.json" | sed -n 1p >"$work/pages/1.json"
jq -c '.' "$work/releases.json" | sed -n 2p >"$work/pages/2.json"
said=$(fromPages)
[[ $said == "$chosen" ]] || bad "list --github took:"$'\n'"$said"
ok "list takes the same from GitHub's pages, read until an empty one"
printf '<html>Unicorn</html>\n' >"$work/pages/2.json"
refuses "a page of GitHub's that isn't JSON" "answer for page 2 of owner/reqly's releases isn't a list" fromPages
printf 'null\n' >"$work/pages/2.json"
refuses "a page of GitHub's that's null" "answer for page 2 of owner/reqly's releases isn't a list" fromPages

# gh attestation verify, as a stand-in, which takes a file as attested when its sum is in $ATTESTED
# with the tag's ref and the commit it was built from, and the attestation was asked for as build
# asks for it. Its help lists the flags build gives it, as GitHub's own gh does. And gh api for the
# commit a tag names, which is commitOf's for the tag, unless $MOVED says the tag names another.
cat >"$work/bin/gh" <<'EOF'
#!/bin/bash
if [[ $1 == --version ]]; then
    echo "gh version 0.0.0 (check-apt-repository.sh's stand-in)"
    exit 0
fi
if [[ $1 == attestation && $2 == verify && $3 == --help ]]; then
    cat <<'HELP'
Verify the integrity and provenance of an artifact using its associated
cryptographically signed attestations.

USAGE
  gh attestation verify [<file-path> | oci://<image-uri>] [--owner | --repo] [flags]

FLAGS
      --deny-self-hosted-runners[=true|false]   Fail verification for attestations generated on self-hosted runners
  -R, --repo string                       Repository name in the format <owner>/<repo>
      --signer-workflow string            Enforce that the workflow that signed the attestation matches
      --source-digest string              Enforce that the digest associated with the source repository matches
      --source-ref string                 Enforce that the git ref associated with the source matches
HELP
    exit 0
fi
printf '%s\n' "$*" >>"$GH_LOG"
if [[ $1 == api && $2 =~ ^repos/owner/reqly/commits/refs/tags/(linux-v[^/]+)$ && $3 == --jq && $4 == .sha ]]; then
    tag=${BASH_REMATCH[1]}
    commit=$(awk -v tag="$tag" '$1 == tag { print $2 }' "${MOVED:-/dev/null}")
    [[ -n $commit ]] || commit=$(printf '%s' "$tag" | sha1sum | cut -d' ' -f1)
    echo "$commit"
    exit 0
fi
[[ $1 == attestation && $2 == verify ]] || exit 2
file=$3 repo= workflow= ref= digest= hosted=
shift 3
while (($#)); do
    case $1 in
        --repo) repo=$2; shift 2 ;;
        --signer-workflow) workflow=$2; shift 2 ;;
        --source-ref) ref=$2; shift 2 ;;
        --source-digest) digest=$2; shift 2 ;;
        --deny-self-hosted-runners) hosted=denied; shift ;;
        *) echo "unknown flag: $1"; exit 2 ;;
    esac
done
sum=$(sha256sum "$file" | cut -d' ' -f1)
if [[ $repo == owner/reqly && $workflow == owner/reqly/.github/workflows/linux-release.yml && $hosted == denied ]] &&
    grep -qxF "$sum $ref $digest" "$ATTESTED"; then
    echo "Loaded 1 attestation from GitHub API"
    exit 0
fi
echo "Error: no attestations found for $file"
exit 1
EOF
chmod 0755 "$work/bin/gh"
# GitHub's pages for a folder's releases, with GitHub's addresses for their files.
httpsPages() {
    mkdir -p "$2"
    githubPages "$1" | jq -c '[.[] | .assets |= map(.browser_download_url |= sub("^file://.*/(?<t>[^/]+)/(?<n>[^/]+)$";
        "https://github.com/owner/reqly/releases/download/\(.t)/\(.n)"))]' >"$2/all.json"
    sed -n 1p "$2/all.json" >"$2/1.json"
    sed -n 2p "$2/all.json" >"$2/2.json"
}
# The commit a tag names, as the stand-in for gh says it, which its release was built from.
commitOf() { printf '%s' "$1" | sha1sum | cut -d' ' -f1; }
attest() {
    local dir deb tag
    for dir in "$1"/linux-v*; do
        tag=$(basename "$dir")
        for deb in "$dir"/*.deb; do
            echo "$(sha256sum "$deb" | cut -d' ' -f1) refs/tags/$tag $(commitOf "$tag")"
        done
    done
}
fromGitHub() {
    : >"$work/gh.log"
    env PATH="${GH_FOLDER:-$work/bin}:$work/bin:$PATH" PAGES="$2" ASSETS="$1" ATTESTED="$3" GH_LOG="$work/gh.log" \
        GNUPGHOME="$work/gnupg" \
        MOVED="${MOVED:-}" bash "$script" build --github owner/reqly --keyring "$work/keyring.pgp" \
        --signing-key "$subkey" "$4"
}
# Only the 10 .debs it serves: it reads the two betas outside both suites for their keyrings alone.
httpsPages "$A" "$work/pages-https"
attest "$A" >"$work/attested"
fromGitHub "$A" "$work/pages-https" "$work/attested" "$work/tree-attested" >"$work/said" 2>&1 ||
    bad "build --github failed: $(cat "$work/said")"
[[ $(grep -c '^attestation verify ' "$work/gh.log") == 10 ]] ||
    bad "build asked gh for attestations: $(cat "$work/gh.log")"
asked="--repo owner/reqly --signer-workflow owner/reqly/.github/workflows/linux-release.yml"
asked+=" --source-ref refs/tags/linux-v1.1.0 --source-digest $(commitOf linux-v1.1.0) --deny-self-hosted-runners"
grep -q -- "/reqly-1.1.0-arm64.deb $asked\$" "$work/gh.log" || bad "build asked gh otherwise: $(cat "$work/gh.log")"
grep -qx 'api repos/owner/reqly/commits/refs/tags/linux-v1.1.0 --jq .sha' "$work/gh.log" ||
    bad "build didn't ask gh for the commit linux-v1.1.0 names: $(cat "$work/gh.log")"
ok "build --github has gh check each .deb's attestation from linux-release.yml, for its own tag and the commit it" \
    "names"
# gh 2.106 and 2.108 write a flag that's true or false as the stand-in does, and older gh wrote it
# without [=true|false]: build takes both.
mkdir -p "$work/plain-gh"
sed 's/^      --deny-self-hosted-runners\[=true|false\]   /      --deny-self-hosted-runners          /' \
    "$work/bin/gh" >"$work/plain-gh/gh"
! cmp -s "$work/bin/gh" "$work/plain-gh/gh" || bad "The stand-in gh with older help still has [=true|false]."
chmod 0755 "$work/plain-gh/gh"
GH_FOLDER=$work/plain-gh fromGitHub "$A" "$work/pages-https" "$work/attested" "$work/tree-plain" >"$work/said" 2>&1 ||
    bad "build --github with an older gh's help failed: $(cat "$work/said")"
ok "build --github reads gh attestation verify's help as gh 2.106 and 2.108 write it, with" \
    "--deny-self-hosted-runners[=true|false], and as older gh wrote it, without"
# A release published by something else, which no attestation covers, and a .deb attested for
# another tag.
copyOf "$A" "$work/assets-extra"
release "$work/assets-extra" linux-v9.9.9 9.9.9-1 "$work/keyring.pgp"
httpsPages "$work/assets-extra" "$work/pages-extra"
refuses "a release no attestation covers" "The release linux-v9.9.9's reqly-9.9.9-amd64.deb has no attestation" \
    fromGitHub "$work/assets-extra" "$work/pages-extra" "$work/attested" "$work/out"
sum=$(sha256sum "$A/linux-v1.0.1/reqly-1.0.1-arm64.deb" | cut -d' ' -f1)
sed "s|^$sum refs/tags/linux-v1.0.1 |$sum refs/heads/main |" "$work/attested" >"$work/attested-elsewhere"
! cmp -s "$work/attested" "$work/attested-elsewhere" || bad "The attestation's ref didn't change."
refuses "a .deb attested for another ref" "The release linux-v1.0.1's reqly-1.0.1-arm64.deb has no attestation" \
    fromGitHub "$A" "$work/pages-https" "$work/attested-elsewhere" "$work/out"
# A tag moved since its release was built, as when a run for the tag's old commit drafted it: its
# .debs were built from another commit than the one it names now.
printf 'linux-v1.0.1 %s\n' "$(commitOf moved)" >"$work/moved"
text="for linux-v1.0.1, from $(commitOf moved), the commit its tag names now, so nothing says it's Reqly's own"
text+=" build. If the tag has moved since the release was built, make the release a draft"
MOVED=$work/moved refuses "a release whose tag has moved since it was built" "$text" \
    fromGitHub "$A" "$work/pages-https" "$work/attested" "$work/out"
# gh as Ubuntu 24.04, Ubuntu 26.04 and Debian 13 have it, 2.45 or 2.46, with no gh attestation, and
# a gh whose gh attestation verify lacks one of build's flags: build says what gh it found, and
# what to install, before it downloads anything.
mkdir -p "$work/debian-gh" "$work/older-gh" "$work/no-digest-gh" "$work/no-hosted-gh" "$work/longer-gh"
cat >"$work/debian-gh/gh" <<'EOF'
#!/bin/bash
if [[ $1 == --version ]]; then
    printf 'gh version 2.46.0 (2025-01-13 Debian 2.46.0-3)\nhttps://github.com/cli/cli/releases/tag/v2.46.0\n'
    exit 0
fi
printf 'unknown command "%s" for "gh"\n\nUsage:  gh <command> <subcommand> [flags]\n' "$1" >&2
exit 1
EOF
sed '/^      --source-ref string /d' "$work/bin/gh" >"$work/older-gh/gh"
! cmp -s "$work/bin/gh" "$work/older-gh/gh" || bad "The stand-in gh without --source-ref still has it."
sed '/^      --source-digest string /d' "$work/bin/gh" >"$work/no-digest-gh/gh"
! cmp -s "$work/bin/gh" "$work/no-digest-gh/gh" || bad "The stand-in gh without --source-digest still has it."
sed '/^      --deny-self-hosted-runners\[/d' "$work/bin/gh" >"$work/no-hosted-gh/gh"
! cmp -s "$work/bin/gh" "$work/no-hosted-gh/gh" ||
    bad "The stand-in gh without --deny-self-hosted-runners still has it."
sed 's/^      --deny-self-hosted-runners\[=true|false\]/      --deny-self-hosted-runners-only[=true|false]/' \
    "$work/bin/gh" >"$work/longer-gh/gh"
! cmp -s "$work/bin/gh" "$work/longer-gh/gh" || bad "The stand-in gh with a longer flag still has the short one."
chmod 0755 "$work/debian-gh/gh" "$work/older-gh/gh" "$work/no-digest-gh/gh" "$work/no-hosted-gh/gh" \
    "$work/longer-gh/gh"
tooOld() {
    local what=$1 folder=$2 version=$3 text
    text="this is $version, which hasn't them. Ubuntu's and Debian's own gh is too old: install GitHub's own"
    : >"$work/curl.log"
    refuses "$what" "$text" env PATH="$folder:$work/bin:$PATH" PAGES="$work/pages-https" ASSETS="$A" \
        CURL_LOG="$work/curl.log" GNUPGHOME="$work/gnupg" bash "$script" build --github owner/reqly \
        --keyring "$work/keyring.pgp" --signing-key "$subkey" "$work/out"
    [[ ! -s $work/curl.log ]] || bad "$what: build downloaded $(cat "$work/curl.log")"
}
tooOld "build --github with Ubuntu's and Debian's own gh, which has no gh attestation" "$work/debian-gh" \
    'gh version 2.46.0 (2025-01-13 Debian 2.46.0-3)'
tooOld "build --github with a gh whose gh attestation verify has no --source-ref" "$work/older-gh" \
    "gh version 0.0.0 (check-apt-repository.sh's stand-in)"
tooOld "build --github with a gh whose gh attestation verify has no --source-digest" "$work/no-digest-gh" \
    "gh version 0.0.0 (check-apt-repository.sh's stand-in)"
tooOld "build --github with a gh whose gh attestation verify has no --deny-self-hosted-runners" "$work/no-hosted-gh" \
    "gh version 0.0.0 (check-apt-repository.sh's stand-in)"
tooOld "build --github with a gh whose only flag like --deny-self-hosted-runners is a longer one" "$work/longer-gh" \
    "gh version 0.0.0 (check-apt-repository.sh's stand-in)"

# --- What it builds -------------------------------------------------------------------------------

build --folder "$A" "$work/tree-a" >"$work/said" 2>&1 || bad "build --folder failed: $(cat "$work/said")"
packages() { sed -n 's/^Version: //p' "$1/dists/$2/main/binary-$3/Packages" | tr '\n' ' ' | sed 's/ $//'; }
poolOf() { (cd "$1/pool/main/r/reqly" && LC_ALL=C ls | tr '\n' ' ' | sed 's/ $//'); }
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

bash "$script" check "$work/tree-a" --keyring "$work/keyring.pgp" ${verifier:+--verifier "$verifier"} \
    >"$work/said" 2>&1 || bad "check failed: $(cat "$work/said")"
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

# --- What check refuses ---------------------------------------------------------------------------

check() { bash "$script" check "$@" ${verifier:+--verifier "$verifier"}; }
refuses "check without --keyring" "check needs --keyring" check "$work/tree-a"
copyOf "$work/tree-a" "$work/changed"
cp "$work/other.pgp" "$work/changed/reqly-archive-keyring.pgp"
refuses "a tree that serves another key" "serves another key" check "$work/changed" --keyring "$work/keyring.pgp"
copyOf "$work/tree-a" "$work/changed"
gpg --homedir "$work/other" --batch --enarmor <"$work/other.pgp" |
    sed 's/PGP ARMORED FILE/PGP PUBLIC KEY BLOCK/; /^Comment: /d' >"$work/changed/reqly-archive-keyring.asc"
refuses "a tree that serves another armored key" "serves another key" check "$work/changed" \
    --keyring "$work/keyring.pgp"
# Signed again by someone else, with Reqly's key still in it.
copyOf "$work/tree-a" "$work/changed"
for suite in stable beta; do
    (
        cd "$work/changed/dists/$suite"
        sign=(gpg --homedir "$work/other" --batch --yes --pinentry-mode loopback --passphrase ''
            --local-user "${other[1]}!" --digest-algo SHA512)
        "${sign[@]}" --clearsign --output InRelease Release 2>/dev/null
        "${sign[@]}" --armor --detach-sign --output Release.gpg Release 2>/dev/null
    )
done
gpgconf --homedir "$work/other" --kill gpg-agent
refuses "a tree signed by another key" "doesn't accept dists/stable/InRelease" check "$work/changed" \
    --keyring "$work/keyring.pgp"
refuses "a tree checked with another key" "serves another key" check "$work/tree-a" --keyring "$work/other.pgp"
redate() { sed -i 's/^Date: .*/Date: Thu, 01 Jan 2026 00:00:00 UTC/' "$@"; }
copyOf "$work/tree-a" "$work/changed"
redate "$work/changed/dists/stable/InRelease" "$work/changed/dists/stable/Release"
refuses "a tree whose InRelease and Release changed after signing" "doesn't accept dists/stable/InRelease" \
    check "$work/changed" --keyring "$work/keyring.pgp"
copyOf "$work/tree-a" "$work/changed"
redate "$work/changed/dists/stable/Release"
refuses "a tree whose Release changed after signing" "doesn't accept dists/stable/Release.gpg" \
    check "$work/changed" --keyring "$work/keyring.pgp"
copyOf "$work/tree-a" "$work/changed"
printf 'x' >>"$work/changed/pool/main/r/reqly/reqly_1.1.0-1_amd64.deb"
refuses "a tree whose pool has a changed .deb" "reqly_1.1.0-1_amd64.deb doesn't match dists/stable/main/binary-amd64" \
    check "$work/changed" --keyring "$work/keyring.pgp"

# apt itself, without check's own checks, through a file: source signed by Reqly's key: it reads the
# tree as built, and refuses it once InRelease has changed.
aptReads() {
    local apt=$work/apt-alone
    rm -rf "$apt"
    mkdir -p "$apt/sources" "$apt/lists" "$apt/cache"
    install -m 0644 "$work/keyring.pgp" "$apt/keyring.pgp"
    printf 'Types: deb\nURIs: file:%s\nSuites: stable beta\nComponents: main\nSigned-By: %s\n' "$1" \
        "$apt/keyring.pgp" >"$apt/sources/alone.sources"
    chmod -R a+rX "$apt"
    apt-get -o Dir::Etc::SourceList=/dev/null -o Dir::Etc::SourceParts="$apt/sources" \
        -o Dir::State::Lists="$apt/lists" -o Dir::Cache="$apt/cache" update --error-on=any >"$work/apt.log" 2>&1
}
aptReads "$work/tree-a" || bad "apt didn't read the tree: $(cat "$work/apt.log")"
copyOf "$work/tree-a" "$work/changed"
redate "$work/changed/dists/stable/InRelease"
if aptReads "$work/changed"; then
    bad "apt read a tree whose InRelease changed after signing: $(cat "$work/apt.log")"
fi
ok "apt reads the tree through a file: source, and refuses it once its InRelease has changed"
rm -rf "$work/changed"

# --- What it refuses ------------------------------------------------------------------------------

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
copyOf "$A" "$work/odd"
rm "$work/odd/linux-v1.1.0/reqly-1.1.0-arm64.deb"
(cd "$work/odd/linux-v1.1.0" && sha256sum reqly-*.deb >SHA256SUMS)
refuses "a release with one architecture" "doesn't name reqly-1.1.0-arm64.deb" build --folder "$work/odd" "$work/out"

copyOf "$A" "$work/odd"
sums=$(cat "$work/odd/linux-v1.1.0/SHA256SUMS")
printf '%s' "$sums" >"$work/odd/linux-v1.1.0/SHA256SUMS"
build --folder "$work/odd" "$work/tree-odd" >"$work/said" 2>&1 || bad "build failed: $(cat "$work/said")"
for arch in amd64 arm64; do
    [[ $(packages "$work/tree-odd" stable $arch) == '1.1.0-1 1.0.1-1 1.0.0-1' ]] ||
        bad "Without SHA256SUMS's last newline, stable's $arch has $(packages "$work/tree-odd" stable $arch)"
done
rm -rf "$work/tree-odd"
ok "a SHA256SUMS whose last line has no newline still gives both architectures"

# CI's versions may have one architecture. One without amd64 doesn't make the next one older.
N=$work/releases-arch
release "$N" linux-v1.0.0-ci1 1.0.0~~ci1-1 "$work/other.pgp"
release "$N" linux-v1.0.0-ci2 1.0.0~~ci2-1 "$work/other.pgp"
mkdir -p "$N/linux-v1.0.0-ci3"
fakeDeb 1.0.0~~ci3-1 arm64 "$work/keyring.pgp" "$N/linux-v1.0.0-ci3/reqly-1.0.0-ci3-arm64.deb"
(cd "$N/linux-v1.0.0-ci3" && sha256sum reqly-*.deb >SHA256SUMS)
refuses "a suite's newest .deb for an architecture, after a newer version without it" \
    "reqly 1.0.0~~ci2-1 for amd64, beta's newest, carries a keyring that won't do" build --folder "$N" "$work/out"
mkdir -p "$work/odd/linux-v2"
refuses "a folder that isn't named by a tag" "isn't named by a Linux release's tag" \
    bash "$script" list --folder "$work/odd"

# A release's .debs that carry another keyring, older than Reqly's: an older one is left out, a
# suite's newest stops it. No version before it carries Reqly's, which would be newer.
copyOf "$A" "$work/odd"
rm -r "$work/odd"/linux-v1.0.0-beta.*
release "$work/odd" linux-v1.0.0 1.0.0-1 "$work/other.pgp"
build --folder "$work/odd" "$work/tree-odd" >"$work/said" 2>&1 || bad "build failed: $(cat "$work/said")"
grep -qF "Leaving reqly 1.0.0-1 for amd64 out of stable: its keyring hasn't the signing subkey" "$work/said" ||
    bad "build said: $(cat "$work/said")"
[[ $(packages "$work/tree-odd" stable arm64) == '1.1.0-1 1.0.1-1' ]] ||
    bad "stable has $(packages "$work/tree-odd" stable arm64)"
[[ $(poolOf "$work/tree-odd") != *reqly_1.0.0-1_* ]] || bad "The pool has $(poolOf "$work/tree-odd")"
rm -rf "$work/tree-odd"
ok "an older .deb whose keyring hasn't the subkey is left out of Packages and the pool, with a warning"
release "$work/odd" linux-v1.0.1 1.0.1-1 "$work/other.pgp"
release "$work/odd" linux-v1.1.0 1.1.0-1 "$work/other.pgp"
refuses "a suite's newest .deb whose keyring hasn't the subkey" "stable's newest, carries a keyring that won't do" \
    build --folder "$work/odd" "$work/out"
# One that carries Reqly's key and another, which apt would trust as much, then Reqly's newer keyring.
cat "$work/keyring.pgp" "$work/other.pgp" >"$work/both.pgp"
M=$work/releases-both
release "$M" linux-v1.0.0 1.0.0-1 "$work/both.pgp"
release "$M" linux-v1.0.1 1.0.1-1 "$work/keyring-later.pgp"
later() { GNUPGHOME=$work/gnupg bash "$script" build --keyring "$work/keyring-later.pgp" --signing-key "$subkey" "$@"; }
later --folder "$M" "$work/tree-odd" >"$work/said" 2>&1 || bad "build failed: $(cat "$work/said")"
grep -qF "Leaving reqly 1.0.0-1 for arm64 out of stable: its keyring has 2 main keys, not 1." "$work/said" ||
    bad "build said: $(cat "$work/said")"
[[ $(poolOf "$work/tree-odd") != *reqly_1.0.0-1_* ]] || bad "The pool has $(poolOf "$work/tree-odd")"
rm -rf "$work/tree-odd"
ok "an older .deb whose keyring has another main key is left out of Packages and the pool, with a warning"
release "$M" linux-v1.0.1 1.0.1-1 "$work/both.pgp"
refuses "a suite's newest .deb whose keyring has another main key" "its keyring has 2 main keys" \
    later --folder "$M" "$work/out"

# A subkey revoked, as after a leak, with the next one signing: a .deb whose keyring still trusts
# the first is left out, and stops the run as a suite's newest.
mapfile -t leak < <(newKey "$work/leak" 'Leak <leak@reqly.invalid>' '' never never)
gpg --homedir "$work/leak" --batch --export >"$work/leak-before.pgp"
# A second later, so the revocation makes the revoking keyring newer, as it must be.
sleep 1
printf 'key 1\nrevkey\ny\n0\n\ny\nsave\n' | gpg --homedir "$work/leak" --batch --pinentry-mode loopback \
    --passphrase '' --command-fd 0 --edit-key "${leak[0]}" >/dev/null 2>&1
gpgconf --homedir "$work/leak" --kill gpg-agent
gpg --homedir "$work/leak" --batch --export >"$work/leak-revoking.pgp"
[[ $(gpg --homedir "$work/leak" --batch --with-colons --fixed-list-mode --show-keys "$work/leak-revoking.pgp" \
    2>/dev/null | awk -F: '$1 == "sub" { print ($2 == "r" ? "revoked" : "in force") }' | tr '\n' ' ') == \
    'revoked in force ' ]] || bad "gpg didn't revoke the first subkey alone."
L=$work/releases-leak
release "$L" linux-v1.0.0 1.0.0-1 "$work/leak-before.pgp"
release "$L" linux-v1.0.1 1.0.1-1 "$work/leak-revoking.pgp"
GNUPGHOME=$work/leak bash "$script" build --folder "$L" --keyring "$work/leak-revoking.pgp" --signing-key "${leak[2]}" \
    "$work/tree-leak" >"$work/said" 2>&1 || bad "build with a revoked subkey failed: $(cat "$work/said")"
grep -qF "Leaving reqly 1.0.0-1 for amd64 out of stable: its keyring trusts the subkey ${leak[1]} to sign," \
    "$work/said" || bad "build said: $(cat "$work/said")"
[[ $(packages "$work/tree-leak" stable arm64) == 1.0.1-1 && $(packages "$work/tree-leak" beta amd64) == 1.0.1-1 ]] ||
    bad "With a revoked subkey, stable has $(packages "$work/tree-leak" stable arm64)"
# Not in the pool either, where apt could still fetch it from the address an older Packages gives.
[[ $(poolOf "$work/tree-leak") == 'reqly_1.0.1-1_amd64.deb reqly_1.0.1-1_arm64.deb' ]] ||
    bad "With a revoked subkey, the pool has $(poolOf "$work/tree-leak")"
ok "an older .deb whose keyring trusts a subkey --keyring has revoked is left out of Packages and the pool"
release "$L" linux-v1.0.1 1.0.1-1 "$work/leak-before.pgp"
refuses "a suite's newest .deb whose keyring trusts a revoked subkey" \
    "stable's newest, carries a keyring that won't do" env GNUPGHOME="$work/leak" bash "$script" build \
    --folder "$L" --keyring "$work/leak-revoking.pgp" --signing-key "${leak[2]}" "$work/out"

# A subkey revoked on a computer whose clock was behind: the revocation, as if on 2025-09-01, is
# older than the second user ID, as if on 2026-01-01, so both keyrings have that time, with other
# bytes. postinst copies a keyring as new as the one it noted, so the run stops, though the older
# .deb is left out for trusting the revoked subkey: it's still on its release's page.
install -d -m 0700 "$work/behind"
behind() { gpg --homedir "$work/behind" --batch --pinentry-mode loopback --passphrase '' "$@" 2>/dev/null; }
behind --faked-system-time '20250101T000000!' --quick-gen-key 'Behind <behind@reqly.invalid>' ed25519 cert never
fingerprints() { gpg --homedir "$1" --batch --with-colons --list-keys | awk -F: '$1 == "fpr" { print $10 }'; }
mapfile -t late < <(fingerprints "$work/behind")
behind --faked-system-time '20250101T000000!' --quick-add-key "${late[0]}" ed25519 sign never
behind --faked-system-time '20250601T000000!' --quick-add-key "${late[0]}" ed25519 sign never
behind --faked-system-time '20260101T000000!' --quick-add-uid "${late[0]}" 'Behind <behind-too@reqly.invalid>'
gpg --homedir "$work/behind" --batch --export >"$work/behind-before.pgp"
printf 'key 1\nrevkey\ny\n0\n\ny\nsave\n' | behind --faked-system-time '20250901T000000!' --command-fd 0 \
    --edit-key "${late[0]}" >/dev/null
gpg --homedir "$work/behind" --batch --export >"$work/behind-revoking.pgp"
mapfile -t late < <(fingerprints "$work/behind")
[[ $(stampOf "$work/behind-before.pgp" | cut -d ' ' -f 1) == "$(date -u -d 2026-01-01 +%s)" &&
    $(stampOf "$work/behind-revoking.pgp" | cut -d ' ' -f 1) == "$(date -u -d 2026-01-01 +%s)" ]] &&
    ! cmp -s "$work/behind-before.pgp" "$work/behind-revoking.pgp" &&
    [[ $(gpg --homedir "$work/behind" --batch --with-colons --fixed-list-mode --show-keys "$work/behind-revoking.pgp" \
        2>/dev/null | awk -F: '$1 == "sub" { print $2 }' | tr '\n' ' ') == 'r u ' ]] ||
    bad "The keyrings made with a clock behind aren't as they should be."
T=$work/releases-behind
release "$T" linux-v1.0.0 1.0.0-1 "$work/behind-before.pgp"
release "$T" linux-v1.0.1 1.0.1-1 "$work/behind-revoking.pgp"
refuses "two .debs whose keyrings have other bytes but the same time, one left out" \
    "carry keyrings with other bytes but the same time, 2026-01-01 00:00:00" env GNUPGHOME="$work/behind" \
    bash "$script" build --folder "$T" --keyring "$work/behind-revoking.pgp" --signing-key "${late[2]}" "$work/out"
# Once a user ID made with a clock that's right makes the revoking keyring newer, the run goes on.
behind --quick-add-uid "${late[0]}" 'Behind <behind-later@reqly.invalid>'
gpgconf --homedir "$work/behind" --kill gpg-agent
gpg --homedir "$work/behind" --batch --export >"$work/behind-later.pgp"
release "$T" linux-v1.0.1 1.0.1-1 "$work/behind-later.pgp"
GNUPGHOME=$work/behind bash "$script" build --folder "$T" --keyring "$work/behind-later.pgp" \
    --signing-key "${late[2]}" "$work/tree-behind" >"$work/said" 2>&1 || bad "build failed: $(cat "$work/said")"
grep -qF "Leaving reqly 1.0.0-1 for amd64 out of stable: its keyring trusts the subkey ${late[1]} to sign," \
    "$work/said" || bad "build said: $(cat "$work/said")"
[[ $(packages "$work/tree-behind" stable amd64) == 1.0.1-1 ]] ||
    bad "stable has $(packages "$work/tree-behind" stable amd64)"
rm -rf "$work/tree-behind"
ok "once the revoking keyring is newer, the run goes on, and leaves the older .deb out"
# And the same two keyrings, the older one carried only by a release outside both suites, as three
# releases with the newer one came after it: that release stays on its page, so it still counts,
# from a folder and from GitHub's list, which build downloads it from.
W=$work/releases-window
release "$W" linux-v1.0.0 1.0.0-1 "$work/behind-before.pgp"
for version in 1.0.1 1.0.2 1.0.3; do
    release "$W" "linux-v$version" "$version-1" "$work/behind-revoking.pgp"
done
said=$(bash "$script" list --folder "$W" | cut -d ' ' -f 1 | tr '\n' ' ')
[[ $said == 'linux-v1.0.3 linux-v1.0.2 linux-v1.0.1 ' ]] || bad "list took $said"
refuses "two .debs whose keyrings have other bytes but the same time, one outside both suites" \
    "make each release that carries it a draft, linux-v1.0.3, linux-v1.0.2 and linux-v1.0.1, and release again" \
    env GNUPGHOME="$work/behind" \
    bash "$script" build --folder "$W" --keyring "$work/behind-revoking.pgp" --signing-key "${late[2]}" "$work/out"
githubPages "$W" >"$work/window.json"
refuses "the same, from GitHub's list" "carry keyrings with other bytes but the same time, 2026-01-01 00:00:00" \
    env GNUPGHOME="$work/behind" bash "$script" build --github-json "$work/window.json" \
    --keyring "$work/behind-revoking.pgp" --signing-key "${late[2]}" "$work/out"
# Done as it says, once: the three releases drafts, and a newer one with a keyring made again,
# newer than both, the run goes on.
copyOf "$W" "$work/releases-window-after"
rm -rf "$work/releases-window-after"/linux-v1.0.[123]
release "$work/releases-window-after" linux-v1.0.4 1.0.4-1 "$work/behind-later.pgp"
GNUPGHOME=$work/behind bash "$script" build --folder "$work/releases-window-after" \
    --keyring "$work/behind-later.pgp" --signing-key "${late[2]}" "$work/tree-window" >"$work/said" 2>&1 ||
    bad "build after the drafts failed: $(cat "$work/said")"
[[ $(packages "$work/tree-window" stable amd64) == 1.0.4-1 ]] ||
    bad "stable has $(packages "$work/tree-window" stable amd64)"
rm -rf "$work/tree-window"
ok "once each release that carries that keyring is a draft, and a newer keyring is released, the run goes on"

# A subkey deleted from the keyring rather than revoked, as if its secret part were lost: the newer
# version's keyring is older than the one before it, by the deleted subkey's time, so an upgrade
# wouldn't bring it, and the older version installed by hand would bring the subkey back.
install -d -m 0700 "$work/dropped"
dropped() { gpg --homedir "$work/dropped" --batch --pinentry-mode loopback --passphrase '' "$@" 2>/dev/null; }
dropped --faked-system-time '20250101T000000!' --quick-gen-key 'Dropped <dropped@reqly.invalid>' ed25519 cert never
mapfile -t drop < <(fingerprints "$work/dropped")
dropped --faked-system-time '20250101T000000!' --quick-add-key "${drop[0]}" ed25519 sign never
dropped --faked-system-time '20250601T000000!' --quick-add-key "${drop[0]}" ed25519 sign never
gpg --homedir "$work/dropped" --batch --export >"$work/dropped-before.pgp"
printf 'key 2\ndelkey\ny\nsave\n' | dropped --command-fd 0 --edit-key "${drop[0]}" >/dev/null
gpgconf --homedir "$work/dropped" --kill gpg-agent
gpg --homedir "$work/dropped" --batch --export >"$work/dropped-after.pgp"
mapfile -t drop < <(fingerprints "$work/dropped")
[[ ${#drop[@]} == 2 && $(stampOf "$work/dropped-before.pgp" | cut -d ' ' -f 1) == "$(date -u -d 2025-06-01 +%s)" &&
    $(stampOf "$work/dropped-after.pgp" | cut -d ' ' -f 1) == "$(date -u -d 2025-01-01 +%s)" ]] ||
    bad "The keyrings with a subkey deleted aren't as they should be."
D=$work/releases-dropped
release "$D" linux-v1.0.0 1.0.0-1 "$work/dropped-before.pgp"
release "$D" linux-v1.1.0 1.1.0-1 "$work/dropped-after.pgp"
refuses "a .deb whose keyring is older than a lower version's, as a subkey was deleted" \
    "reqly 1.1.0-1 for amd64 carries a keyring with other bytes than reqly 1.0.0-1 for amd64, a lower version, but" \
    env GNUPGHOME="$work/dropped" bash "$script" build --folder "$D" --keyring "$work/dropped-after.pgp" \
    --signing-key "${drop[1]}" "$work/out"
# A beta outside both suites, below three betas, that sorts above a release stable serves, and
# carries the keyring without the newer subkey: the beta is the higher version, by Debian's order,
# not by where the release is listed.
O=$work/releases-order
release "$O" linux-v1.0.0 1.0.0-1 "$work/dropped-before.pgp"
release "$O" linux-v1.1.0-beta.1 1.1.0~beta.1-1 "$work/dropped-after.pgp"
for version in 1.1.0 1.2.0 1.3.0-beta.1 1.3.0-beta.2 1.3.0-beta.3; do
    release "$O" "linux-v$version" "${version/-/\~}-1" "$work/dropped-before.pgp"
done
said=$(bash "$script" list --folder "$O" | cut -d ' ' -f 1 | tr '\n' ' ')
[[ $said == 'linux-v1.3.0-beta.3 linux-v1.3.0-beta.2 linux-v1.3.0-beta.1 linux-v1.2.0 linux-v1.1.0 linux-v1.0.0 ' ]] ||
    bad "list took $said"
refuses "a beta outside both suites above a served release, with an older keyring" \
    "reqly 1.1.0~beta.1-1 for amd64 carries a keyring with other bytes than reqly 1.0.0-1 for amd64, a lower version" \
    env GNUPGHOME="$work/dropped" bash "$script" build --folder "$O" --keyring "$work/dropped-before.pgp" \
    --signing-key "${drop[1]}" "$work/out"

# A .deb whose reqly-archive-keyring.time isn't its keyring's time and sum, or that has none: its
# postinst would fail, so it's left out, and stops the run as a suite's newest. More after the sum,
# on its line or after it, is left for a later version, as postinst reads only the first two fields.
copyOf "$A" "$work/odd"
odd() {
    local arch
    for arch in amd64 arm64; do
        fakeDeb "$2" "$arch" "$work/keyring.pgp" "$work/odd/$1/reqly-${1#linux-v}-$arch.deb" '' "$3"
    done
    (cd "$work/odd/$1" && sha256sum reqly-*.deb >SHA256SUMS)
}
odd linux-v1.0.0 1.0.0-1 "$(stampOf "$work/other.pgp")"
odd linux-v1.0.1 1.0.1-1 "$(stampOf "$work/keyring.pgp") 1.0.1-1"$'\n'"more"
build --folder "$work/odd" "$work/tree-odd" >"$work/said" 2>&1 || bad "build failed: $(cat "$work/said")"
grep -qF "Leaving reqly 1.0.0-1 for amd64 out of stable: its reqly-archive-keyring.time isn't its keyring's time" \
    "$work/said" || bad "build said: $(cat "$work/said")"
[[ $(packages "$work/tree-odd" stable arm64) == '1.1.0-1 1.0.1-1' ]] ||
    bad "stable has $(packages "$work/tree-odd" stable arm64)"
[[ $(poolOf "$work/tree-odd") != *reqly_1.0.0-1_* ]] || bad "The pool has $(poolOf "$work/tree-odd")"
rm -rf "$work/tree-odd"
ok "an older .deb whose .time is another keyring's is left out, and one with more after its sum is served"
odd linux-v1.1.0 1.1.0-1 none
refuses "a suite's newest .deb with no .time" "its reqly-archive-keyring.time isn't its keyring's time and sum" \
    build --folder "$work/odd" "$work/out"
# The keyring's own sum, but another time, or neither as postinst reads them: a second later, a time
# with a 0 before it, the sum in capitals, two spaces between them, or the line second.
stamp=$(stampOf "$work/keyring.pgp")
made=${stamp%% *} sum=${stamp#* }
odd linux-v1.1.0 1.1.0-1 ''
for line in "$((made + 1)) $sum" "0$made $sum" "$made $(tr a-f A-F <<<"$sum")" "$made  $sum" $'\n'"$stamp"; do
    odd linux-v1.0.0 1.0.0-1 "$line"
    build --folder "$work/odd" "$work/tree-odd" >"$work/said" 2>&1 || bad "build failed: $(cat "$work/said")"
    grep -qF "Leaving reqly 1.0.0-1 for amd64 out of stable: its reqly-archive-keyring.time isn't its keyring's" \
        "$work/said" || bad "build served a .deb whose .time is '$line': $(cat "$work/said")"
    [[ $(poolOf "$work/tree-odd") != *reqly_1.0.0-1_* ]] || bad "The pool has $(poolOf "$work/tree-odd")"
    rm -rf "$work/tree-odd"
done
ok "an older .deb whose .time has its keyring's sum but another time, or isn't as postinst reads it, is left out"
odd linux-v1.1.0 1.1.0-1 "$((made - 1)) $sum"
refuses "a suite's newest .deb whose .time has its keyring's sum but another time" \
    "its reqly-archive-keyring.time isn't its keyring's time and sum" build --folder "$work/odd" "$work/out"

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
# One that revokes a subkey as no longer used, from which Debian 13's sqv still takes a list that
# says it was signed before the revocation, as package.sh refuses it too.
mapfile -t soft < <(newKey "$work/soft" 'Soft <soft@reqly.invalid>' '' never never)
printf 'key 1\nrevkey\ny\n3\n\ny\nsave\n' | gpg --homedir "$work/soft" --batch --pinentry-mode loopback \
    --passphrase '' --command-fd 0 --edit-key "${soft[0]}" >/dev/null 2>&1
gpgconf --homedir "$work/soft" --kill gpg-agent
gpg --homedir "$work/soft" --batch --export >"$work/soft.pgp"
[[ $(gpg --homedir "$work/read" --batch --list-packets "$work/soft.pgp" 2>/dev/null) == \
    *'revocation reason 0x03 '* ]] || bad "gpg didn't revoke the subkey as no longer used."
refuses "a keyring that revokes a subkey as no longer used" "revokes a subkey as superseded or no longer used" \
    env GNUPGHOME="$work/soft" bash "$script" build --folder "$A" --keyring "$work/soft.pgp" \
    --signing-key "${soft[2]}" "$work/out"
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
    --faked-system-time '20200101T000000!')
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
grep -qF "has a subkey that ends later, ${next[2]}, which this tree isn't signed with" "$work/said" &&
    grep -qF "switch APT_SIGNING_KEY, APT_SIGNING_PASSPHRASE and APT_SIGNING_FINGERPRINT to it" "$work/said" ||
    bad "build didn't say to switch to the next subkey: $(cat "$work/said")"
! grep -qF "has no subkey that ends later" "$work/said" || bad "build warned otherwise: $(cat "$work/said")"
ok "a subkey that ends within a year, with a next one in the keyring, signs with a warning to switch to that one"
# A subkey that ended on 2025-07-01, which Debian 13's apt still takes a list from that says it was
# signed before then, so build warns while --keyring doesn't revoke it. Once --keyring revokes it,
# as after it leaked, an older .deb whose keyring only has it ended is left out, as it still trusts it.
install -d -m 0700 "$work/ended"
ended() { gpg --homedir "$work/ended" --batch --pinentry-mode loopback --passphrase '' "$@" 2>/dev/null; }
ended --faked-system-time '20250101T000000!' --quick-gen-key 'Ended <ended@reqly.invalid>' ed25519 cert never
mapfile -t lapsed < <(fingerprints "$work/ended")
ended --faked-system-time '20250101T000000!' --quick-add-key "${lapsed[0]}" ed25519 sign 2025-07-01
ended --faked-system-time '20250101T000000!' --quick-add-key "${lapsed[0]}" ed25519 sign never
mapfile -t lapsed < <(fingerprints "$work/ended")
gpg --homedir "$work/ended" --batch --export >"$work/ended.pgp"
GNUPGHOME=$work/ended bash "$script" build --folder "$empty" --keyring "$work/ended.pgp" --signing-key "${lapsed[2]}" \
    "$work/tree-ended" >"$work/said" 2>&1 || bad "build with a subkey that has ended failed: $(cat "$work/said")"
grep -qF "The subkey ${lapsed[1]} ended on 2025-07-01, but $work/ended.pgp doesn't revoke it" "$work/said" ||
    bad "build didn't warn: $(cat "$work/said")"
ok "a signing subkey that has ended, but isn't revoked, signs with a warning"
# And with releases whose keyring has it ended too, as --keyring has it: they still trust only what
# --keyring does, so both are served, with the warning.
release "$work/releases-ended-kept" linux-v1.0.0 1.0.0-1 "$work/ended.pgp"
release "$work/releases-ended-kept" linux-v1.0.1 1.0.1-1 "$work/ended.pgp"
GNUPGHOME=$work/ended bash "$script" build --folder "$work/releases-ended-kept" --keyring "$work/ended.pgp" \
    --signing-key "${lapsed[2]}" "$work/tree-ended-kept" >"$work/said" 2>&1 ||
    bad "build of releases with a subkey that has ended failed: $(cat "$work/said")"
grep -qF "The subkey ${lapsed[1]} ended on 2025-07-01, but $work/ended.pgp doesn't revoke it" "$work/said" ||
    bad "build didn't warn: $(cat "$work/said")"
for suite in stable beta; do
    [[ $(packages "$work/tree-ended-kept" "$suite" arm64) == '1.0.1-1 1.0.0-1' ]] ||
        bad "$suite has $(packages "$work/tree-ended-kept" "$suite" arm64)"
done
rm -rf "$work/tree-ended-kept"
ok "releases whose keyring has the same ended subkey as --keyring are served, with the warning"
printf 'key 1\nrevkey\ny\n0\n\ny\nsave\n' | ended --command-fd 0 --edit-key "${lapsed[0]}" >/dev/null
gpgconf --homedir "$work/ended" --kill gpg-agent
gpg --homedir "$work/ended" --batch --export >"$work/ended-revoked.pgp"
E=$work/releases-ended
release "$E" linux-v1.0.0 1.0.0-1 "$work/ended.pgp"
release "$E" linux-v1.0.1 1.0.1-1 "$work/ended-revoked.pgp"
GNUPGHOME=$work/ended bash "$script" build --folder "$E" --keyring "$work/ended-revoked.pgp" \
    --signing-key "${lapsed[2]}" "$work/tree-ended-revoked" >"$work/said" 2>&1 ||
    bad "build with a subkey that ended, then was revoked, failed: $(cat "$work/said")"
grep -qF "Leaving reqly 1.0.0-1 for amd64 out of stable: its keyring trusts the subkey ${lapsed[1]} to sign," \
    "$work/said" || bad "build said: $(cat "$work/said")"
! grep -qF "doesn't revoke it" "$work/said" || bad "build warned of a revoked subkey: $(cat "$work/said")"
[[ $(packages "$work/tree-ended-revoked" stable amd64) == 1.0.1-1 ]] ||
    bad "stable has $(packages "$work/tree-ended-revoked" stable amd64)"
ok "an older .deb whose keyring has a subkey ended that --keyring revokes is left out, and nothing warns"

# A package's copy of the key may be older than --keyring's, with an earlier end for the subkey, which
# apt then goes by on the computers that install it.
mapfile -t short < <(newKey "$work/short" 'Short <short@reqly.invalid>' '' 7d)
gpg --homedir "$work/short" --batch --export >"$work/short-7d.pgp"
gpg --homedir "$work/short" --batch --pinentry-mode loopback --passphrase '' \
    --quick-set-expire "${short[0]}" 200d "${short[1]}" 2>/dev/null
gpg --homedir "$work/short" --batch --export >"$work/short-200d.pgp"
gpg --homedir "$work/short" --batch --pinentry-mode loopback --passphrase '' \
    --quick-set-expire "${short[0]}" never "${short[1]}" 2>/dev/null
gpgconf --homedir "$work/short" --kill gpg-agent
gpg --homedir "$work/short" --batch --export >"$work/short.pgp"
S=$work/releases-short
release "$S" linux-v1.0.0 1.0.0-1 "$work/short-7d.pgp"
refuses "a suite's newest .deb whose copy of the subkey ends within 14 days" \
    "by its keyring, the signing subkey ends on" env GNUPGHOME="$work/short" bash "$script" build --folder "$S" \
    --keyring "$work/short.pgp" --signing-key "${short[1]}" "$work/out"
release "$S" linux-v1.0.0 1.0.0-1 "$work/short-200d.pgp"
GNUPGHOME=$work/short bash "$script" build --folder "$S" --keyring "$work/short.pgp" --signing-key "${short[1]}" \
    "$work/tree-short" >"$work/said" 2>&1 || bad "build with a package's copy of 200 days failed: $(cat "$work/said")"
grep -qF "is stable's newest, and by its keyring, the signing subkey ends on" "$work/said" ||
    bad "build didn't warn: $(cat "$work/said")"
ok "a suite's newest .deb whose copy of the subkey ends within a year signs with a warning"
# And a copy that trusts the subkey for longer than --keyring, as when --keyring has brought its
# end forward.
longer=$work/releases-longer
release "$longer" linux-v1.0.0 1.0.0-1 "$work/short.pgp"
refuses "a suite's newest .deb whose keyring trusts the subkey for longer than --keyring" "for longer than" \
    env GNUPGHOME="$work/short" bash "$script" build --folder "$longer" --keyring "$work/short-200d.pgp" \
    --signing-key "${short[1]}" "$work/out"

# A subkey ends with its main key.
signer=$(oddKey "$work/main-soon" 'Main key soon <main-soon@reqly.invalid>' cert 7d)
refuses "a main key that ends within 14 days" "The main key ends on" env GNUPGHOME="$work/main-soon" \
    bash "$script" build --folder "$empty" --keyring "$work/main-soon.pgp" --signing-key "$signer" "$work/out"
signer=$(oddKey "$work/main-year" 'Main key in a year <main-year@reqly.invalid>' cert 200d)
GNUPGHOME=$work/main-year bash "$script" build --folder "$empty" --keyring "$work/main-year.pgp" \
    --signing-key "$signer" "$work/tree-main-year" >"$work/said" 2>&1 ||
    bad "build with a main key of 200 days failed: $(cat "$work/said")"
grep -qF "The main key ends on" "$work/said" && grep -qF ", with its main key." "$work/said" ||
    bad "build didn't say the main key ends: $(cat "$work/said")"
ok "a main key that ends within a year signs with a warning, and the subkey's end is the main key's"

# A keyring named without a slash is the file in this folder, as gpgv would otherwise look in its own.
(cd "$work" && GNUPGHOME=$work/gnupg bash "$script" build --folder "$empty" --keyring keyring.pgp \
    --signing-key "$subkey" "$work/tree-bare") >"$work/said" 2>&1 ||
    bad "build with --keyring keyring.pgp failed: $(cat "$work/said")"
ok "--keyring with a file's name alone, in this folder, signs and checks"
# And GNUPGHOME named from this folder, though gpg signs in each suite's.
(cd "$work" && GNUPGHOME=gnupg bash "$script" build --folder "$empty" --keyring keyring.pgp --signing-key "$subkey" \
    "$work/tree-relative-home") >"$work/said" 2>&1 || bad "build with GNUPGHOME=gnupg failed: $(cat "$work/said")"
ok "GNUPGHOME named from this folder signs"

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
if printf 'x\n' | gpg --homedir "$work/locked" --batch --pinentry-mode loopback --passphrase '' \
    --local-user "${locked[1]}!" --detach-sign >/dev/null 2>&1; then
    bad "After build, gpg signs with the subkey without its passphrase: its agent kept it."
fi
gpgconf --homedir "$work/locked" --kill gpg-agent
ok "after build, nothing signs with the subkey without its passphrase"

# An empty repository, the first one published, which apt reads too.
for arch in amd64 arm64; do
    [[ ! -s $work/tree-next/dists/stable/main/binary-$arch/Packages ]] || bad "The empty tree has packages."
done
bash "$script" check "$work/tree-next" --keyring "$work/next.pgp" ${verifier:+--verifier "$verifier"} \
    >"$work/said" 2>&1 || bad "check of the empty tree failed: $(cat "$work/said")"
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
bash "$script" check "$work/tree-b" --keyring "$work/keyring.pgp" ${verifier:+--verifier "$verifier"} \
    >"$work/said" 2>&1 || bad "check of the tree with carried files failed: $(cat "$work/said")"
# Built again within the hour, as a re-run is, it keeps what the previous tree carried too, which a
# cached InRelease from two trees ago names.
byHash() { [[ -f $1/dists/$2/$(dirname "${3%/*}")/by-hash/SHA256/${3##*/} ]]; }
build --folder "$B" --previous "$work/tree-b" "$work/tree-c" >"$work/said" 2>&1 ||
    bad "build with --previous failed: $(cat "$work/said")"
for suite in stable beta; do
    ! cmp -s <(hashes "$work/tree-a/dists/$suite/Release") <(hashes "$work/tree-b/dists/$suite/Release") ||
        bad "$suite's indexes are the same in two trees with other releases."
    while read -r entry; do
        byHash "$work/tree-c" "$suite" "$entry" ||
            bad "$suite's ${entry%/*} from two trees ago wasn't carried forward, though the previous tree is new."
    done < <(hashes "$work/tree-a/dists/$suite/Release")
done
ok "within the hour, the indexes the previous tree carried go forward too"
bash "$script" check "$work/tree-c" --keyring "$work/keyring.pgp" ${verifier:+--verifier "$verifier"} \
    >"$work/said" 2>&1 || bad "check of the tree built again failed: $(cat "$work/said")"
# An hour on, only those the previous tree's own Release files name.
copyOf "$work/tree-b" "$work/tree-b-old"
redate "$work/tree-b-old/dists/stable/Release" "$work/tree-b-old/dists/beta/Release"
build --folder "$B" --previous "$work/tree-b-old" "$work/tree-d" >"$work/said" 2>&1 ||
    bad "build with an older --previous failed: $(cat "$work/said")"
for suite in stable beta; do
    while read -r entry; do
        byHash "$work/tree-d" "$suite" "$entry" ||
            bad "$suite's ${entry%/*} from the previous tree wasn't carried forward."
    done < <(hashes "$work/tree-b/dists/$suite/Release")
    while read -r entry; do
        if ! grep -qxF "$entry" <(hashes "$work/tree-b/dists/$suite/Release") && byHash "$work/tree-d" "$suite" "$entry"
        then
            bad "$suite's ${entry%/*} from two trees ago was carried forward, though the previous tree is old."
        fi
    done < <(hashes "$work/tree-a/dists/$suite/Release")
done
ok "an hour on, only the previous tree's own indexes go forward"

refuses "a suite's newest going back" "would go back from 1.3.0-1" build --folder "$A" --previous "$work/tree-b" \
    "$work/out"
# As when 1.3.0's release was made a draft to stop serving it: each suite's newest goes back, with a
# warning, and the previous tree's indexes still go forward.
build --folder "$A" --previous "$work/tree-b" --allow-older "$work/tree-older" >"$work/said" 2>&1 ||
    bad "build with --allow-older failed: $(cat "$work/said")"
for suite in stable beta; do
    for arch in amd64 arm64; do
        grep -qF "warning: $suite's newest for $arch goes back from 1.3.0-1" "$work/said" ||
            bad "build with --allow-older didn't warn that $suite's newest for $arch goes back: $(cat "$work/said")"
        ! grep -qx 'Version: 1.3.0-1' "$work/tree-older/dists/$suite/main/binary-$arch/Packages" ||
            bad "With --allow-older, $suite still serves 1.3.0-1 for $arch."
    done
    while read -r entry; do
        byHash "$work/tree-older" "$suite" "$entry" ||
            bad "With --allow-older, $suite's ${entry%/*} from the previous tree wasn't carried forward."
    done < <(hashes "$work/tree-b/dists/$suite/Release")
done
[[ $(poolOf "$work/tree-older") != *reqly_1.3.0-1_* ]] ||
    bad "With --allow-older, the pool has $(poolOf "$work/tree-older")"
bash "$script" check "$work/tree-older" --keyring "$work/keyring.pgp" ${verifier:+--verifier "$verifier"} \
    >"$work/said" 2>&1 || bad "check of the tree that went back failed: $(cat "$work/said")"
ok "with --allow-older, a suite's newest goes back, with a warning, and the previous tree's indexes go forward"
copyOf "$A" "$work/odd"
fakeDeb 1.1.0-1 amd64 "$work/keyring.pgp" "$work/odd/linux-v1.1.0/reqly-1.1.0-amd64.deb" "other bytes"
(cd "$work/odd/linux-v1.1.0" && sha256sum reqly-*.deb >SHA256SUMS)
refuses "a release's .deb that changed since the previous tree" "has other bytes" build --folder "$work/odd" \
    --previous "$work/tree-a" "$work/out"

echo "apt-repository.sh passed all $passed checks, in $(($(date +%s) - start)) s."
