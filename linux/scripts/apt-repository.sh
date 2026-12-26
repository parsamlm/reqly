#!/bin/bash
# Builds Reqly for Linux's apt repository, the tree https://apt.reqly.net serves, from the published
# Linux releases, or checks one:
#   linux/scripts/apt-repository.sh build <releases> --keyring <file> --signing-key <fingerprint>
#       [--passphrase-file <file>] [--previous <tree>] <out-dir>
#   linux/scripts/apt-repository.sh list <releases>
#   linux/scripts/apt-repository.sh check <tree> [--keyring <file>] [--verifier gpgv|sqv]
# <releases> says where the releases come from, and is one of:
#   --github <owner>/<repo>  the repository's published releases, which GitHub's API lists, with
#                            $GITHUB_TOKEN when it's set, for its rate limit; their files come from
#                            the addresses it gives, over HTTPS
#   --github-json <file>     the same, with the list read from the file rather than the network: GitHub's
#                            answer, a page or several one after the other. An address in it may be a
#                            file: URL, so the whole run can be tried without the network
#   --folder <folder>        a folder for each release, named by its tag, holding its files as the
#                            release does. Each counts as published. It may also hold CI's versions,
#                            which no release has: linux-v1.0.0-ci42 is 1.0.0~~ci42-1, which sorts
#                            before every beta, as CI's packages do, and linux-v1.0.0-ci42.1 comes
#                            after it
# Only releases whose tags start with linux-v count, and drafts never do. A tag is linux-v1.0.0 for
# a release, which goes in the suites stable and beta, or linux-v1.0.0-beta.1 for a beta, which goes
# in beta alone; GitHub must call a beta a prerelease, and a release not. Its Debian version has a ~
# for the first -, and -1 after: 1.0.0-1, 1.0.0~beta.1-1. Each suite keeps its newest 3 by Debian
# version. A release's files are SHA256SUMS and the .debs it names, reqly-<version>-amd64.deb and
# reqly-<version>-arm64.deb: each must match its sum, its Package must be reqly, its Version the
# tag's, and its Architecture the one its name says. Its keyring, which postinst copies into place,
# must hold the signing subkey, or a computer that installs it couldn't read the repository: an
# older version without it is left out, with a warning, and a suite's newest without it stops the
# run. So does a .deb whose pool file in --previous has other bytes, since apt would then refuse
# it.
# build writes this, newer files in a scratch folder first, then moves it to <out-dir>, which must
# be empty or missing:
#   index.html                           what this is, and a link to the install page
#   reqly-archive-keyring.pgp, .asc      --keyring, binary as given, and armored
#   dists/stable, dists/beta             InRelease, Release and Release.gpg
#     main/binary-amd64, binary-arm64    Packages, Packages.xz and by-hash/SHA256
#   pool/main/r/reqly                    reqly_<Version>_<Architecture>.deb, by its control fields
# Release's fields never change: Origin and Label Reqly, Suite and Codename the suite's name,
# Components main, Architectures amd64 arm64, Description Reqly for Linux, Acquire-By-Hash yes, and
# no Valid-Until, so nothing has to sign it again on a timer. Only SHA256 sums. --keyring is the
# repository's public key, as the package carries it: one main key, which only certifies and
# hasn't expired or been revoked, as package.sh asks, with the signing subkey, --signing-key, whose
# secret part must be in $GNUPGHOME, which must be set, so a run never signs with what's in your
# own ~/.gnupg. It signs InRelease and Release.gpg with that subkey alone, with SHA-512. It stops
# if the subkey has ended or ends within 14 days, and warns when it ends within a year and the
# keyring has no subkey that ends later. --passphrase-file holds the subkey's passphrase, read
# once. --previous is the tree served now, such as a checkout of the site's branch: the indexes its
# Release files name are carried forward by hash, as a cache may serve its old InRelease for 10
# minutes, and apt then asks for them by hash. Nothing else is kept between runs. build then
# checks the tree's sums and signatures, with gpgv, and with sqv when it's there.
# list prints the releases build would take, newest first: the tag, the Debian version and its
# suites. It downloads nothing.
# check is for a container of a system Reqly supports, as root: apt reads the tree through a file:
# source, signed by --keyring, by default the tree's own, with lists and a cache of its own, so the
# system's sources are neither read nor changed, and apt-get update fails on anything it can't
# read. apt must list each version this machine's architecture has in each suite, and download
# each. It also checks every sum Release and Packages give, and the signatures with gpgv and sqv,
# where they're installed. With --verifier, apt must have checked the signatures with that one: on
# Ubuntu it's gpgv, on Debian 13 sqv.
# It uses bash, coreutils, dpkg-deb, apt-ftparchive (apt-utils), gpg (and gpg-agent to sign),
# gpgv, xz and tar; curl and jq for GitHub; and apt-get and apt-cache for check.
set -euo pipefail

usage() {
    sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//' >&2
    exit 2
}
fail() {
    echo "apt-repository.sh: $*" >&2
    exit 1
}
warn() {
    if [[ ${GITHUB_ACTIONS:-} == true ]]; then
        echo "::warning::$*"
    fi
    echo "apt-repository.sh: warning: $*" >&2
}
need() {
    for tool in "$@"; do
        command -v "$tool" >/dev/null || fail "There's no $tool here."
    done
}

suites=(stable beta)
architectures=(amd64 arm64)
keep=3
pool=pool/main/r/reqly
installPage=https://reqly.net/docs/install/
number='(0|[1-9][0-9]*)'
releaseTag="^linux-v$number\\.$number\\.$number(-beta\\.[1-9][0-9]*)?\$"
ciTag="^linux-v$number\\.$number\\.$number-ci[1-9][0-9]*(\\.[1-9][0-9]*)?\$"
umask 022

[[ $# -ge 1 ]] || usage
command=$1
shift
case $command in
    build | list | check) ;;
    -h | --help) usage ;;
    *) usage ;;
esac

github= json= folder= keyring= signing= passphraseFile= previous= verifier=
positional=()
while [[ $# -gt 0 ]]; do
    case $1 in
        --github) [[ $# -ge 2 ]] || usage; github=$2; shift 2 ;;
        --github-json) [[ $# -ge 2 ]] || usage; json=$2; shift 2 ;;
        --folder) [[ $# -ge 2 ]] || usage; folder=$2; shift 2 ;;
        --keyring) [[ $# -ge 2 ]] || usage; keyring=$2; shift 2 ;;
        --signing-key) [[ $# -ge 2 ]] || usage; signing=$2; shift 2 ;;
        --passphrase-file) [[ $# -ge 2 ]] || usage; passphraseFile=$2; shift 2 ;;
        --previous) [[ $# -ge 2 ]] || usage; previous=$2; shift 2 ;;
        --verifier) [[ $# -ge 2 && ($2 == gpgv || $2 == sqv) ]] || usage; verifier=$2; shift 2 ;;
        -h | --help) usage ;;
        -*) usage ;;
        *) positional+=("$1"); shift ;;
    esac
done

scratch=$(mktemp -d "${TMPDIR:-/tmp}/reqly-apt.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
# A GnuPG folder of its own for reading keyrings, so nothing is imported into $GNUPGHOME.
readHome=$scratch/read-gnupg
install -d -m 0700 "$readHome"
readKeys() { gpg --homedir "$readHome" --batch --with-colons --fixed-list-mode --show-keys "$1" 2>/dev/null; }

# The keys in a keyring, a line each, main key first: pub or sub, fingerprint, what it can do, when
# it ends (empty for never), and whether it's revoked or has ended (r or e).
keysOf() {
    readKeys "$1" | awk -F: '
        $1 == "pub" || $1 == "sub" { kind = $1; caps = $12; ends = $7; valid = $2; next }
        $1 == "fpr" && kind != "" { print kind, $10, caps, (ends == "" ? "never" : ends), valid; kind = "" }'
}

# --- Versions and tags ----------------------------------------------------------------------------

# A tag's app version and Debian version.
appVersion() { printf '%s\n' "${1#linux-v}"; }
debianVersion() {
    local version
    version=$(appVersion "$1")
    case $version in
        *-ci*) version=${version/-/\~\~} ;;
        *-*) version=${version/-/\~} ;;
    esac
    printf '%s-1\n' "$version"
}
isBeta() { [[ $(appVersion "$1") == *-* ]]; }

# Sorts tags newest first, by Debian version, the way apt does.
newestFirst() {
    local sorted=() tag i j version
    for tag in "$@"; do
        version=$(debianVersion "$tag")
        sorted+=("$tag")
        i=$((${#sorted[@]} - 1))
        while ((i > 0)); do
            j=$((i - 1))
            dpkg --compare-versions "$version" gt "$(debianVersion "${sorted[j]}")" || break
            sorted[i]=${sorted[j]}
            sorted[j]=$tag
            i=$j
        done
    done
    ((${#sorted[@]} == 0)) || printf '%s\n' "${sorted[@]}"
}

# --- Listing the releases -------------------------------------------------------------------------

# GitHub's list of releases, every page, into one file.
fetchList() {
    local page=1 answer=$scratch/page.json
    need curl jq
    [[ $github =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || fail "$github isn't a repository such as parsamlm/reqly."
    : >"$scratch/releases.json"
    while ((page <= 50)); do
        # The token goes in a header curl reads from its standard input, never on its command line.
        {
            printf 'header = "Accept: application/vnd.github+json"\n'
            printf 'header = "X-GitHub-Api-Version: 2022-11-28"\n'
            [[ -z ${GITHUB_TOKEN:-} ]] || printf 'header = "Authorization: Bearer %s"\n' "$GITHUB_TOKEN"
        } | curl -fsS --proto =https --retry 3 -K - -o "$answer" \
            "https://api.github.com/repos/$github/releases?per_page=100&page=$page" ||
            fail "GitHub's list of $github's releases didn't come."
        [[ $(jq 'length' "$answer") -gt 0 ]] || break
        cat "$answer" >>"$scratch/releases.json"
        page=$((page + 1))
    done
    [[ -s $scratch/releases.json ]] || echo '[]' >"$scratch/releases.json"
    json=$scratch/releases.json
}

# Sets tags, the releases that count, from the source given.
tags=()
listReleases() {
    local count=0 tag prerelease
    [[ -n $github ]] && count=$((count + 1))
    [[ -n $json ]] && count=$((count + 1))
    [[ -n $folder ]] && count=$((count + 1))
    ((count == 1)) || fail "Give one of --github, --github-json and --folder."
    if [[ -n $folder ]]; then
        [[ -d $folder ]] || fail "There's no folder $folder."
        folder=$(cd "$folder" && pwd)
        for tag in "$folder"/linux-v*; do
            [[ -d $tag ]] || continue
            tag=$(basename "$tag")
            [[ $tag =~ $releaseTag || $tag =~ $ciTag ]] || fail "$folder/$tag isn't named by a Linux release's tag," \
                "such as linux-v1.0.0 or linux-v1.0.0-beta.1."
            tags+=("$tag")
        done
    else
        [[ -z $github ]] || fetchList
        need jq
        [[ -s $json ]] || fail "There's no file $json, or it's empty."
        jq -e -s 'all(.[]; type == "array")' "$json" >/dev/null 2>&1 ||
            fail "$json isn't GitHub's list of releases: one or more JSON arrays."
        while IFS=$'\t' read -r tag prerelease; do
            [[ $tag =~ $releaseTag ]] || fail "The release $tag isn't named by a Linux release's tag," \
                "such as linux-v1.0.0 or linux-v1.0.0-beta.1."
            if isBeta "$tag"; then
                [[ $prerelease == true ]] ||
                    fail "The release $tag is a beta, but GitHub doesn't call it a prerelease."
            else
                [[ $prerelease == false ]] ||
                    fail "GitHub calls the release $tag a prerelease, but its tag isn't a beta's."
            fi
            [[ " ${tags[*]} " != *" $tag "* ]] || fail "GitHub lists the release $tag twice."
            tags+=("$tag")
        done < <(jq -r '.[] | select(.draft | not) | select(.tag_name | startswith("linux-v")) |
            [.tag_name, (.prerelease | tostring)] | @tsv' "$json")
    fi
}

# Chooses each suite's newest versions. Sets chosen, newest first, and suitesOf[tag].
chosen=()
declare -A suitesOf=()
chooseReleases() {
    local tag stable=0 beta=0
    while read -r tag; do
        [[ -n $tag ]] || continue
        local in=
        if ! isBeta "$tag" && ((stable < keep)); then
            in=stable
            stable=$((stable + 1))
        fi
        if ((beta < keep)); then
            in="${in:+$in }beta"
            beta=$((beta + 1))
        fi
        [[ -n $in ]] || continue
        chosen+=("$tag")
        suitesOf[$tag]=$in
    done < <(newestFirst "${tags[@]+"${tags[@]}"}")
}

# --- Keys -----------------------------------------------------------------------------------------

# A keyring as the package carries it, as package.sh asks: binary, of public keys in OpenPGP's
# version 4, and one main key, which only certifies, so it can't sign a list itself, and hasn't
# expired or been revoked. keysOf gives a key's own uses in lowercase.
checkKeyring() {
    local file=$1 first tag packets keys old gone signs
    [[ -f $file ]] || fail "There's no keyring at $file."
    first=$(od -An -tu1 -N1 "$file" | tr -d ' ')
    [[ -n $first ]] && ((first & 0x80)) || fail "$file isn't a binary OpenPGP keyring: it may be armored text."
    if ((first & 0x40)); then tag=$((first & 0x3f)); else tag=$(((first >> 2) & 0x0f)); fi
    ((tag == 6)) || fail "$file doesn't start with a public key."
    packets=$(gpg --homedir "$readHome" --batch --list-packets "$file" 2>&1) || fail "gpg can't read $file: $packets"
    ! grep -q '^:secret \(sub \)\{0,1\}key packet:' <<<"$packets" || fail "$file has a secret key in it."
    read -r keys old < <(awk '/^:public key packet:/ { keys++ } /^:public (sub )?key packet:/ { getline
        if ($0 !~ /^\tversion 4,/) old++ } END { print keys + 0, old + 0 }' <<<"$packets")
    ((keys == 1)) || fail "$file has $keys main keys, not 1."
    ((old == 0)) || fail "$file has keys that aren't OpenPGP's version 4."
    read -r gone signs < <(keysOf "$file" | awk '$1 == "pub" { if ($5 ~ /^[eri]$/) gone++; if ($3 ~ /s/) signs++ }
        END { print gone + 0, signs + 0 }')
    ((gone == 0)) || fail "$file's main key has expired, or has been revoked."
    ((signs == 0)) || fail "$file's main key can sign. Reqly's main key only certifies, and its subkey signs."
}

# Whether a keyring holds this subkey, able to sign and in force.
hasSigningKey() {
    keysOf "$1" | awk -v fpr="$2" '$1 == "sub" && $2 == fpr && $3 ~ /s/ && $5 !~ /[re]/ { found = 1 }
        END { exit !found }'
}

# The subkey that signs: in the keyring, able to sign, and not ending within 14 days.
checkSigningKey() {
    local now ends later
    signing=${signing%!}
    signing=${signing//[[:space:]]/}
    signing=${signing^^}
    [[ $signing =~ ^[0-9A-F]{40}$ ]] || fail "--signing-key needs the subkey's whole fingerprint, 40 hex digits."
    hasSigningKey "$keyring" "$signing" || fail "$keyring has no subkey $signing that can sign and is in force." \
        "--signing-key is the subkey's fingerprint, not the main key's."
    now=$(date +%s)
    ends=$(keysOf "$keyring" | awk -v fpr="$signing" '$2 == fpr { print $4 }')
    if [[ $ends != never ]]; then
        ((ends - now > 14 * 86400)) || fail "The signing subkey $signing ends on $(date -u -d "@$ends" +%F)," \
            "within 14 days. Sign with the next one."
        if ((ends - now < 365 * 86400)); then
            later=$(keysOf "$keyring" | awk -v ends="$ends" '$1 == "sub" && $3 ~ /s/ && $5 !~ /[re]/ &&
                ($4 == "never" || $4 > ends) { print $2 }')
            [[ -n $later ]] || warn "The signing subkey $signing ends on $(date -u -d "@$ends" +%F)," \
                "and the keyring has no subkey that ends later. Add the next one, and ship it in a release."
        fi
    fi
}

# --- Getting and checking a release's files -------------------------------------------------------

# The address GitHub's list gives a release's file.
assetURL() {
    jq -r --arg tag "$1" --arg name "$2" '.[] | select((.draft | not) and .tag_name == $tag) | .assets[] |
        select(.name == $name) | .browser_download_url' "$json"
}

# Downloads a release's file into dir. Only over HTTPS, but for --github-json, also from file:.
download() {
    local tag=$1 name=$2 url protocols==https
    need curl
    [[ -n $github ]] || protocols==https,file
    url=$(assetURL "$tag" "$name")
    [[ -n $url && $url != *$'\n'* ]] || fail "The release $tag has no file $name."
    curl -fsSL --proto "$protocols" --proto-redir =https --retry 3 -o "$dir/$name" "$url" ||
        fail "The release $tag's $name didn't come from $url."
}

# Sets dir to a folder with the release's files: its own in --folder, or one they're downloaded to.
releaseFiles() {
    local tag=$1 name
    if [[ -n $folder ]]; then
        dir=$folder/$tag
        return
    fi
    dir=$scratch/releases/$tag
    mkdir -p "$dir"
    download "$tag" SHA256SUMS
    while read -r _ name; do
        download "$tag" "${name#\*}"
    done < <(grep -v '^[[:space:]]*$' "$dir/SHA256SUMS" || true)
}

# Checks a release's files, and puts its .debs in the pool. Adds a line to debsOf for each: its
# tag, its architecture, and whether its keyring has the signing subkey.
debsOf=()
takeRelease() {
    local tag=$1 dir=$2 version debian line hash name arch deb fields poolName prior names=
    version=$(appVersion "$tag")
    debian=$(debianVersion "$tag")
    [[ -f $dir/SHA256SUMS ]] || fail "The release $tag has no SHA256SUMS."
    while IFS= read -r line; do
        [[ $line =~ ^[[:space:]]*$ ]] && continue
        [[ $line =~ ^([0-9a-f]{64})\ [\ *](.+)$ ]] ||
            fail "The release $tag's SHA256SUMS has a line it can't read: $line"
        hash=${BASH_REMATCH[1]} name=${BASH_REMATCH[2]}
        [[ $name =~ ^reqly-${version//./\\.}-(amd64|arm64)\.deb$ ]] ||
            fail "The release $tag's SHA256SUMS names $name, not reqly-$version-amd64.deb or reqly-$version-arm64.deb."
        arch=${BASH_REMATCH[1]}
        [[ " $names " != *" $arch "* ]] || fail "The release $tag's SHA256SUMS names $name twice."
        names+=" $arch"
        deb=$dir/$name
        [[ -f $deb ]] || fail "The release $tag has no $name."
        [[ $(sha256sum "$deb" | cut -d' ' -f1) == "$hash" ]] ||
            fail "The release $tag's $name doesn't match its SHA256SUMS."
        fields=$(dpkg-deb -f "$deb" Package 2>&1 && dpkg-deb -f "$deb" Version && dpkg-deb -f "$deb" Architecture) ||
            fail "$name isn't a .deb dpkg can read: $fields"
        [[ $fields == "reqly"$'\n'"$debian"$'\n'"$arch" ]] ||
            fail "The release $tag's $name should be reqly $debian for $arch, but its Package, Version and" \
                "Architecture are: $(tr '\n' ' ' <<<"$fields")"
        poolName=reqly_${debian}_$arch.deb
        prior=${previous:+$previous/$pool/$poolName}
        if [[ -n $prior && -e $prior ]] && ! cmp -s "$prior" "$deb"; then
            fail "$poolName in $previous has other bytes than the release $tag's $name." \
                "apt has its old sums, and would refuse it: a release's files mustn't change."
        fi
        cp "$deb" "$tree/$pool/$poolName"
        # The keyring it carries, which postinst copies into place.
        if dpkg-deb --fsys-tarfile "$deb" | tar -xOf - ./usr/share/reqly/reqly-archive-keyring.pgp \
            >"$scratch/carried.pgp" 2>/dev/null && hasSigningKey "$scratch/carried.pgp" "$signing"; then
            debsOf+=("$tag $arch yes")
        else
            debsOf+=("$tag $arch no")
        fi
    done <"$dir/SHA256SUMS"
    [[ -n $names ]] || fail "The release $tag's SHA256SUMS names no .deb."
}

# --- Writing the tree -----------------------------------------------------------------------------

ftparchive=(apt-ftparchive -o APT::FTPArchive::MD5=false -o APT::FTPArchive::SHA1=false
    -o APT::FTPArchive::SHA512=false)

# Each suite's Packages for each architecture, newest first, from the stanzas apt-ftparchive
# writes for the pool.
writeIndexes() {
    local suite arch entry tag a has index newest
    mkdir -p "$scratch/stanzas"
    (cd "$tree" && "${ftparchive[@]}" packages "$pool") | awk -v dir="$scratch/stanzas" '
        BEGIN { RS = ""; FS = "\n" }
        { name = ""; for (i = 1; i <= NF; i++) if ($i ~ /^Filename: /) { name = $i; sub(/.*\//, "", name) }
          if (name == "") { print "a stanza has no Filename" > "/dev/stderr"; exit 1 }
          file = dir "/" name; print $0 "\n" > file; close(file) }'
    for suite in "${suites[@]}"; do
        for arch in "${architectures[@]}"; do
            index=$tree/dists/$suite/main/binary-$arch
            mkdir -p "$index"
            : >"$index/Packages"
            newest=true
            for tag in "${chosen[@]+"${chosen[@]}"}"; do
                [[ " ${suitesOf[$tag]} " == *" $suite "* ]] || continue
                for entry in "${debsOf[@]}"; do
                    read -r _ a has <<<"$entry"
                    [[ $entry == "$tag "* && $a == "$arch" ]] || continue
                    if [[ $has == no ]]; then
                        if $newest; then
                            fail "reqly $(debianVersion "$tag") for $arch, $suite's newest, carries a keyring without" \
                                "the signing subkey $signing, so a computer that installs it couldn't read the" \
                                "repository. Sign with a subkey its keyring has."
                        fi
                        warn "Leaving reqly $(debianVersion "$tag") for $arch out of $suite: its keyring hasn't" \
                            "the signing subkey $signing."
                        continue
                    fi
                    cat "$scratch/stanzas/reqly_$(debianVersion "$tag")_$arch.deb" >>"$index/Packages"
                done
                newest=false
            done
            xz -9 -c "$index/Packages" >"$index/Packages.xz"
        done
    done
}

# A suite's newest version never goes back from the previous tree's: that would mean a release
# that's gone, or a list that's short, such as GitHub's answering part of it.
highest() {
    local version top=
    [[ -f $1 ]] || return 0
    while read -r version; do
        if [[ -z $top ]] || dpkg --compare-versions "$version" gt "$top"; then
            top=$version
        fi
    done < <(sed -n 's/^Version: //p' "$1")
    printf '%s\n' "$top"
}
checkNotBack() {
    local suite arch was now
    [[ -n $previous ]] || return 0
    for suite in "${suites[@]}"; do
        for arch in "${architectures[@]}"; do
            was=$(highest "$previous/dists/$suite/main/binary-$arch/Packages")
            now=$(highest "$tree/dists/$suite/main/binary-$arch/Packages")
            [[ -z $was ]] || { [[ -n $now ]] && dpkg --compare-versions "$now" ge "$was"; } ||
                fail "$suite's newest for $arch would go back from $was, in $previous, to ${now:-nothing}." \
                    "Is a release missing from the list?"
        done
    done
}

# Release for each suite, with its indexes copied by hash, then signed.
writeReleases() {
    local suite sign=(gpg --batch --yes --pinentry-mode loopback --local-user "$signing!" --digest-algo SHA512)
    [[ -z $passphraseFile ]] || sign+=(--passphrase-fd 3)
    for suite in "${suites[@]}"; do
        (cd "$tree/dists" && "${ftparchive[@]}" -o APT::FTPArchive::DoByHash=true \
            -o APT::FTPArchive::Release::Origin=Reqly -o APT::FTPArchive::Release::Label=Reqly \
            -o APT::FTPArchive::Release::Suite="$suite" -o APT::FTPArchive::Release::Codename="$suite" \
            -o APT::FTPArchive::Release::Architectures="${architectures[*]}" \
            -o APT::FTPArchive::Release::Components=main \
            -o APT::FTPArchive::Release::Description="Reqly for Linux" release "$suite") >"$scratch/Release"
        mv "$scratch/Release" "$tree/dists/$suite/Release"
        (
            cd "$tree/dists/$suite"
            "${sign[@]}" --clearsign --output InRelease Release 3<<<"$passphrase"
            "${sign[@]}" --armor --detach-sign --output Release.gpg Release 3<<<"$passphrase"
        ) 2>"$scratch/gpg.log" || fail "gpg couldn't sign $suite's Release: $(cat "$scratch/gpg.log")"
    done
}

# The indexes the previous tree's Release files name, by hash, beside the new ones.
carryForward() {
    local suite hash path from to carried=0
    [[ -n $previous ]] || return 0
    for suite in "${suites[@]}"; do
        [[ -f $previous/dists/$suite/Release ]] || continue
        while read -r hash path; do
            from=$previous/dists/$suite/$(dirname "$path")/by-hash/SHA256/$hash
            to=$tree/dists/$suite/$(dirname "$path")/by-hash/SHA256/$hash
            [[ -f $from && ! -e $to ]] || continue
            if [[ $(sha256sum "$from" | cut -d' ' -f1) != "$hash" ]]; then
                warn "Not carrying $from forward: its bytes don't match its name."
                continue
            fi
            mkdir -p "$(dirname "$to")"
            cp "$from" "$to"
            carried=$((carried + 1))
        done < <(awk '/^SHA256:/ { on = 1; next } /^[^ ]/ { on = 0 } on && NF == 3 { print $1, $3 }' \
            "$previous/dists/$suite/Release")
    done
    echo "Carried $carried index files forward by hash from $previous."
}

# The key, as given and armored, and the page that says what this is.
writeKeyAndPage() {
    local main grouped
    cp "$keyring" "$tree/reqly-archive-keyring.pgp"
    # The same bytes, armored: GnuPG's armor of the file, under a public key's label.
    gpg --homedir "$readHome" --batch --enarmor <"$keyring" |
        sed 's/PGP ARMORED FILE/PGP PUBLIC KEY BLOCK/; /^Comment: /d' >"$tree/reqly-archive-keyring.asc"
    gpg --homedir "$readHome" --batch --dearmor <"$tree/reqly-archive-keyring.asc" | cmp -s - "$keyring" ||
        fail "The armored keyring doesn't hold the same bytes as $keyring."
    main=$(keysOf "$keyring" | awk '$1 == "pub" { print $2 }')
    grouped=$(sed 's/\(....\)/\1 /g; s/ $//' <<<"$main")
    cat >"$tree/index.html" <<EOF
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Reqly's apt repository</title>
</head>
<body>
<h1>Reqly's apt repository</h1>
<p>apt installs Reqly for Linux from here, and keeps it up to date. Reqly's package adds this
repository as it installs.</p>
<p>To add it by hand, or to stop Reqly adding it, see <a href="$installPage">Install Reqly</a>.</p>
<p>Its key is <a href="reqly-archive-keyring.pgp">reqly-archive-keyring.pgp</a>, or
<a href="reqly-archive-keyring.asc">reqly-archive-keyring.asc</a> as text, with the fingerprint
<code>$grouped</code>.</p>
</body>
</html>
EOF
}

# --- Checking a tree ------------------------------------------------------------------------------

# Every sum each Release gives, and each by-hash copy, and every pool file each Packages names.
checkSums() {
    local root=$1 suite hash size path file count field
    for suite in "${suites[@]}"; do
        for file in InRelease Release Release.gpg; do
            [[ -f $root/dists/$suite/$file ]] || fail "$root has no dists/$suite/$file."
        done
        for field in "Origin: Reqly" "Label: Reqly" "Suite: $suite" "Codename: $suite" "Components: main" \
            "Architectures: ${architectures[*]}" "Description: Reqly for Linux" "Acquire-By-Hash: yes"; do
            grep -qxF -- "$field" "$root/dists/$suite/Release" || fail "dists/$suite/Release doesn't say $field."
        done
        ! grep -q '^Valid-Until:' "$root/dists/$suite/Release" || fail "dists/$suite/Release has a Valid-Until."
        ! grep -qE '^(MD5Sum|SHA1|SHA512):' "$root/dists/$suite/Release" ||
            fail "dists/$suite/Release has sums other than SHA256."
        count=0
        while read -r hash size path; do
            file=$root/dists/$suite/$path
            [[ -f $file && $(stat -c %s "$file") == "$size" && $(sha256sum "$file" | cut -d' ' -f1) == "$hash" ]] ||
                fail "dists/$suite/$path doesn't match dists/$suite/Release."
            cmp -s "$file" "$root/dists/$suite/$(dirname "$path")/by-hash/SHA256/$hash" ||
                fail "dists/$suite/$path has no copy by its hash."
            count=$((count + 1))
        done < <(awk '/^SHA256:/ { on = 1; next } /^[^ ]/ { on = 0 } on && NF == 3 { print $1, $2, $3 }' \
            "$root/dists/$suite/Release")
        for arch in "${architectures[@]}"; do
            for file in Packages Packages.xz; do
                grep -qE " main/binary-$arch/$file\$" "$root/dists/$suite/Release" ||
                    fail "dists/$suite/Release doesn't name main/binary-$arch/$file."
            done
            file=$root/dists/$suite/main/binary-$arch/Packages
            xz -dc "$file.xz" | cmp -s - "$file" ||
                fail "dists/$suite/main/binary-$arch/Packages.xz doesn't hold Packages."
            while read -r path size hash; do
                file=$root/$path
                [[ -f $file && $(stat -c %s "$file") == "$size" && $(sha256sum "$file" | cut -d' ' -f1) == "$hash" ]] ||
                    fail "$path doesn't match dists/$suite/main/binary-$arch/Packages."
            done < <(awk 'BEGIN { RS = ""; FS = "\n" } { f = s = h = ""
                    for (i = 1; i <= NF; i++) { if ($i ~ /^Filename: /) f = substr($i, 11)
                        if ($i ~ /^Size: /) s = substr($i, 7); if ($i ~ /^SHA256: /) h = substr($i, 9) }
                    print f, s, h }' "$root/dists/$suite/main/binary-$arch/Packages")
        done
        ((count == 2 * ${#architectures[@]})) ||
            fail "dists/$suite/Release names $count indexes, not $((2 * ${#architectures[@]}))."
    done
}

# Both signatures of each suite, with gpgv, and with sqv as apt runs it, where they're installed:
# good, from the subkey when one's given, with SHA-512, and over Release's own text.
checkSignatures() {
    local root=$1 keys=$2 subkey=${3:-} suite verified=0 status
    for suite in "${suites[@]}"; do
        local dir=$root/dists/$suite
        if command -v gpgv >/dev/null; then
            for pair in "InRelease:" "Release.gpg:Release"; do
                local signature=${pair%%:*} data=${pair#*:}
                status=$(gpgv --status-fd 1 --keyring "$keys" "$dir/$signature" ${data:+"$dir/$data"} 2>/dev/null) ||
                    fail "gpgv doesn't accept dists/$suite/$signature."
                awk -v fpr="$subkey" '$2 == "VALIDSIG" && (fpr == "" || $3 == fpr) && $10 == 10 { ok = 1 }
                    END { exit !ok }' <<<"$status" ||
                    fail "dists/$suite/$signature isn't signed with SHA-512${subkey:+ by $subkey}."
            done
            gpgv --keyring "$keys" --output "$scratch/signed" "$dir/InRelease" 2>/dev/null &&
                cmp -s "$scratch/signed" "$dir/Release" || fail "dists/$suite/InRelease doesn't hold Release's text."
            verified=1
        fi
        if command -v sqv >/dev/null; then
            # As apt runs it, with apt's policy, and as that policy will be in a year, so a signature
            # that's about to stop counting stops here first.
            local sqv=(sqv --keyring "$keys") help
            [[ ! -f /usr/share/apt/default-sequoia.config ]] ||
                sqv=(env SEQUOIA_CRYPTO_POLICY=/usr/share/apt/default-sequoia.config "${sqv[@]}")
            help=$(sqv --help 2>&1 || true)
            [[ $help != *--policy-as-of* ]] || sqv+=(--policy-as-of "$(date -u -d '+1 year' +%F)")
            "${sqv[@]}" "$dir/Release.gpg" "$dir/Release" >/dev/null 2>&1 ||
                fail "sqv doesn't accept dists/$suite/Release.gpg."
            if [[ $help == *--cleartext* ]]; then
                # sqv never writes over a file.
                rm -f "$scratch/signed"
                "${sqv[@]}" --cleartext --output "$scratch/signed" "$dir/InRelease" >/dev/null 2>&1 ||
                    fail "sqv doesn't accept dists/$suite/InRelease."
                # Clear-signed text ends without its last line's newline.
                head -c -1 "$dir/Release" | cmp -s - "$scratch/signed" ||
                    fail "dists/$suite/InRelease doesn't hold Release's text."
            fi
            verified=1
        fi
    done
    ((verified)) || fail "There's neither gpgv nor sqv here to check the signatures with."
}

# --- The commands ---------------------------------------------------------------------------------

case $command in
    list)
        ((${#positional[@]} == 0)) || usage
        need dpkg
        listReleases
        chooseReleases
        for tag in "${chosen[@]+"${chosen[@]}"}"; do
            printf '%s %s %s\n' "$tag" "$(debianVersion "$tag")" "${suitesOf[$tag]}"
        done
        ((${#chosen[@]} > 0)) || echo "apt-repository.sh: there are no Linux releases." >&2
        ;;

    build)
        ((${#positional[@]} == 1)) || usage
        out=${positional[0]}
        [[ -n $keyring && -n $signing ]] || usage
        [[ -n ${GNUPGHOME:-} ]] ||
            fail "Set GNUPGHOME to the GnuPG folder with the signing subkey, so it never signs with your own."
        need dpkg dpkg-deb apt-ftparchive gpg gpgv xz tar sha256sum cmp od
        if [[ -e $out ]]; then
            [[ -d $out && -z $(ls -A "$out") ]] || fail "$out isn't empty."
        fi
        if [[ -n $previous ]]; then
            [[ -d $previous ]] || fail "There's no folder $previous."
            previous=$(cd "$previous" && pwd)
        fi
        passphrase=
        if [[ -n $passphraseFile ]]; then
            passphrase=$(<"$passphraseFile") || fail "Can't read $passphraseFile."
        fi
        checkKeyring "$keyring"
        checkSigningKey
        # Signing a line first says now, before any download, whether the subkey and its
        # passphrase are there.
        printf 'Reqly\n' | gpg --batch --yes --pinentry-mode loopback --local-user "$signing!" \
            ${passphraseFile:+--passphrase-fd 3} --detach-sign --output "$scratch/first.sig" 3<<<"$passphrase" \
            2>"$scratch/gpg.log" ||
            fail "gpg can't sign with $signing from $GNUPGHOME: $(cat "$scratch/gpg.log")"

        listReleases
        chooseReleases
        tree=$scratch/tree
        mkdir -p "$tree/$pool"
        for tag in "${chosen[@]+"${chosen[@]}"}"; do
            releaseFiles "$tag"
            takeRelease "$tag" "$dir"
        done
        writeIndexes
        checkNotBack
        writeReleases
        carryForward
        writeKeyAndPage
        chmod -R u=rwX,go=rX "$tree"
        checkSums "$tree"
        checkSignatures "$tree" "$keyring" "$signing"

        [[ ! -d $out ]] || rmdir "$out"
        mkdir -p "$(dirname "$out")"
        mv "$tree" "$out"
        for suite in "${suites[@]}"; do
            for arch in "${architectures[@]}"; do
                versions=$(sed -n 's/^Version: //p' "$out/dists/$suite/main/binary-$arch/Packages" | tr '\n' ' ')
                echo "$suite, $arch: ${versions:-nothing}"
            done
        done
        ends=$(keysOf "$keyring" | awk -v fpr="$signing" '$2 == fpr { print $4 }')
        [[ $ends == never ]] || ends=$(date -u -d "@$ends" +%F)
        echo "Signed by the subkey $signing, which ends: $ends. The tree is in $out."
        ;;

    check)
        ((${#positional[@]} == 1)) || usage
        root=$(cd "${positional[0]}" && pwd) || fail "There's no tree at ${positional[0]}."
        keyring=${keyring:-$root/reqly-archive-keyring.pgp}
        [[ $(id -u) -eq 0 ]] || fail "check runs apt-get update, so it runs as root, in a container."
        need apt-get apt-cache dpkg gpg sha256sum xz cmp od
        [[ $root =~ ^[A-Za-z0-9/._-]+$ ]] ||
            fail "apt reads $root as a file: address only without spaces or other signs."
        checkKeyring "$keyring"
        checkSums "$root"
        checkSignatures "$root" "$keyring"

        # apt's file: method links to the tree's files, which apt then reads as _apt.
        if id _apt >/dev/null 2>&1; then
            runuser -u _apt -- test -r "$root/dists/stable/InRelease" ||
                fail "apt reads the tree as _apt, which can't read $root: make it and the folders it's in" \
                    "readable by everyone."
        fi
        native=$(dpkg --print-architecture)
        [[ " ${architectures[*]} " == *" $native "* ]] || fail "This system is $native, which Reqly isn't built for."
        apt=$scratch/apt
        mkdir -p "$apt/sources" "$apt/lists" "$apt/cache" "$apt/downloads"
        cp "$keyring" "$apt/keyring.pgp"
        printf 'Types: deb\nURIs: file:%s\nSuites: %s\nComponents: main\nSigned-By: %s\n' \
            "$root" "${suites[*]}" "$apt/keyring.pgp" >"$apt/sources/reqly-check.sources"
        # apt reads the key and downloads as _apt, and makes its own folders for that.
        chmod 0755 "$scratch" "$apt" "$apt/sources"
        chmod 0644 "$apt/keyring.pgp" "$apt/sources/reqly-check.sources"
        chown _apt "$apt/downloads" 2>/dev/null || true
        options=(-o Dir::Etc::SourceList=/dev/null -o Dir::Etc::SourceParts="$apt/sources"
            -o Dir::State::Lists="$apt/lists" -o Dir::Cache="$apt/cache")
        apt-get "${options[@]}" -o Debug::Acquire::gpgv=1 -o Debug::Acquire::sqv=1 update --error-on=any \
            >"$apt/update.log" 2>&1 || { cat "$apt/update.log" >&2; fail "apt-get update didn't read the repository."; }
        # apt's debug lines say which ran, as apt 2.8, 3.0 and 3.2 all say it: through apt-key on 2.8.
        used=
        ! grep -q '^sqv exited with status 0$' "$apt/update.log" || used+=" sqv"
        ! grep -q '^gpgv exited with status 0$' "$apt/update.log" || used+=" gpgv"
        [[ -n $used ]] || { cat "$apt/update.log" >&2; fail "apt's log doesn't say what checked the signatures."; }
        [[ -z $verifier || $used == " $verifier" ]] ||
            fail "apt checked the signatures with${used}, not with $verifier alone."
        for suite in "${suites[@]}"; do
            expected=$(sed -n 's/^Version: //p' "$root/dists/$suite/main/binary-$native/Packages" | sort)
            listed=$(apt-cache "${options[@]}" madison reqly | awk -F'[|]' -v where=" $suite/main $native Packages" \
                'index($3, where) { gsub(/ /, "", $2); print $2 }' | sort)
            [[ $listed == "$expected" ]] ||
                fail "apt lists $suite's versions for $native as: ${listed:-none}; its Packages has: ${expected:-none}."
            for version in $expected; do
                (cd "$apt/downloads" && apt-get "${options[@]}" -qq download "reqly=$version" \
                    >/dev/null 2>"$apt/download.log") ||
                    { cat "$apt/download.log" >&2; fail "apt couldn't download reqly $version from $suite."; }
            done
            echo "$suite, $native: apt read ${expected:-nothing}" | tr '\n' ' ' | sed 's/ $//'
            echo
        done
        echo "apt checked the signatures with${used}. $root is a repository apt reads."
        ;;
esac
