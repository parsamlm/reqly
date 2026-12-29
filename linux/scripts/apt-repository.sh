#!/bin/bash
# Builds Reqly for Linux's apt repository, the tree https://apt.reqly.net serves, from the published
# Linux releases, or checks one:
#   linux/scripts/apt-repository.sh build <releases> --keyring <file> --signing-key <fingerprint>
#       [--passphrase-file <file>] [--previous <tree> [--allow-older]] <out-dir>
#   linux/scripts/apt-repository.sh list <releases>
#   linux/scripts/apt-repository.sh check <tree> --keyring <file> [--verifier gpgv|sqv]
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
# reqly-<version>-arm64.deb, both of them, though one of CI's versions may have one: each must
# match its sum, its Package must be reqly, its Version the tag's, and its Architecture the one its
# name says. Its keyring, which postinst copies into place, must be one package.sh takes, as
# --keyring is below, and hold the signing subkey, which must not end within 14 days by its own
# copy of the keys, or a computer that installs it couldn't read the repository. Nor may it trust a
# subkey to sign that --keyring has revoked, as after a leak, or hasn't, or trust one for longer
# than --keyring does, or a computer that installs it would trust that subkey again. A subkey that
# has ended counts as trusted: Debian 13's apt still takes a list it signed when the list says it
# was signed before the end. So once the next subkey signs, revoke the one before, as compromised
# or with no reason, and after a leak always revoke it: letting it end isn't enough. build warns
# while --keyring has a signing subkey that has ended but isn't revoked. Beside the keyring,
# reqly-archive-keyring.time must hold its time and sum as package.sh writes them, or its
# postinst would fail. An older version whose keyring won't do is left out of the indexes and the
# pool, with a warning, so the tree doesn't serve it at all, and a suite's newest for an
# architecture stops the run. So does a .deb whose pool file in --previous has other bytes, since
# apt would then refuse it, and a .deb whose keyring has other bytes than a lower version's but
# isn't newer, or the same time as another's: postinst copies a keyring only when it's at least as
# new as the one it noted, so an upgrade from the lower version wouldn't bring it, or the lower
# version installed by hand over it would bring its own back, and trust again what it revoked or
# dropped. A keyring isn't newer when its revocation or subkey was made on a computer whose clock
# was behind, or when a subkey, a user ID or a signature was taken out rather than revoked. That
# counts every published release's .debs, not only the ones served, as each stays on its page, and
# can be installed by hand. So build downloads them all, a release at a time, and reads those it
# doesn't serve for their keyrings' times, with the same checks of their files as those it serves: a
# release outside both suites whose SHA256SUMS, a .deb or its fields aren't as above stops the run
# too, until you make it a draft or put its file back. With --github, build also asks gh attestation
# verify for each .deb it serves: GitHub's attestation must say that the repository's
# .github/workflows/linux-release.yml built it, for the release's tag, from the commit the tag
# names now, which gh api says, on one of GitHub's own runners, or the run stops. So a release that
# anything else published, such as another workflow with the repository's token, never gets signed,
# nor one whose tag has moved since its packages were built. That needs GitHub's own gh, from
# https://cli.github.com: Ubuntu's and Debian's own, 2.45 and 2.46, have no gh attestation. Before
# it downloads anything, build checks that gh attestation verify has --signer-workflow, --source-ref,
# --source-digest and --deny-self-hosted-runners, and stops, saying so, when it hasn't. --github-json
# and --folder take a release's files as they are: they're for checks, and for a tree built from
# files you've checked yourself.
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
# repository's public key, as the package carries it: one main key, which only certifies and hasn't
# expired or been revoked, and no subkey revoked as superseded or no longer used, as package.sh
# asks, with the signing subkey, --signing-key, whose secret part must be in $GNUPGHOME, which must
# be set, so a run never signs with what's in your own ~/.gnupg. It signs InRelease and Release.gpg
# with that subkey alone, with SHA-512. It stops if the subkey has ended or ends within 14 days, or
# its main key does, since a subkey ends with it, and warns when it ends within a year: to add the
# next subkey when the keyring has none that ends later, and otherwise to sign with that one, as
# Ubuntu's apt refuses what a subkey signed once it ends. Once it has signed, it stops $GNUPGHOME's
# gpg-agent, so nothing can sign with the subkey after the run. --passphrase-file holds the subkey's
# passphrase, read once. --previous is the tree served now, such as a checkout of the site's branch:
# the indexes its Release files name are carried forward by hash, as a cache may serve its old
# InRelease for 10 minutes, and apt then asks for them by hash. When that tree was built within the
# hour, every index it has by hash goes forward, those it carried too, since the InRelease before
# it may still be served. A suite's newest version for an architecture never goes back from
# --previous's, which would mean a release that's gone, or a list that's short, unless
# --allow-older says it may, as when you've made that release a draft to stop serving it: then
# build warns of each that goes back. Nothing else is kept between runs. build then checks the
# tree's sums and signatures, with gpgv, and with sqv when it's there.
# list prints the releases build would take, newest first: the tag, the Debian version and its
# suites. It downloads nothing.
# check is for a container of a system Reqly supports, as root: apt reads the tree through a file:
# source, signed by --keyring, which the tree's own keyring must be, binary and armored, with lists
# and a cache of its own, so the system's sources are neither read nor changed, and apt-get update
# fails on anything it can't read. apt must list each version this machine's architecture has in
# each suite, and download each. It also checks every sum Release and Packages give, and the
# signatures with gpgv and sqv, where they're installed. With --verifier, apt must have checked
# the signatures with that one: on Ubuntu it's gpgv, on Debian 13 sqv. --keyring is needed, never
# the tree's own: a tree's key vouches for nothing about who signed it.
# It uses bash, coreutils, dpkg-deb, apt-ftparchive (apt-utils), gpg (and gpg-agent to sign),
# gpgv, xz and tar; curl and jq for GitHub, and GitHub's own gh for build's attestations, which
# reads GH_TOKEN or GITHUB_TOKEN; and apt-get and apt-cache for check.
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

github= json= folder= keyring= signing= passphraseFile= previous= verifier= allowOlder=false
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
        --allow-older) allowOlder=true; shift ;;
        --verifier) [[ $# -ge 2 && ($2 == gpgv || $2 == sqv) ]] || usage; verifier=$2; shift 2 ;;
        -h | --help) usage ;;
        -*) usage ;;
        *) positional+=("$1"); shift ;;
    esac
done
# gpgv reads a keyring named without a slash from its own folder, not from this one.
[[ -z $keyring || $keyring == */* ]] || keyring=./$keyring

scratch=$(mktemp -d "${TMPDIR:-/tmp}/reqly-apt.XXXXXX")
# A GnuPG folder of its own for reading keyrings, so nothing is imported into $GNUPGHOME.
readHome=$scratch/read-gnupg
# build signs through $GNUPGHOME's gpg-agent, which keeps the subkey's passphrase for a while, so
# anything run as this account could sign with it: the agent goes with the run.
cleanUp() {
    if [[ $command == build && -n ${GNUPGHOME:-} ]]; then
        gpgconf --kill gpg-agent 2>/dev/null || true
    fi
    gpgconf --homedir "$readHome" --kill gpg-agent 2>/dev/null || true
    rm -rf "$scratch"
}
trap cleanUp EXIT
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

# GitHub's list of releases, every page, into one file. A page that isn't a list stops the run,
# rather than end the list there.
fetchList() {
    local page=1 answer=$scratch/page.json size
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
        size=$(jq -e 'if type == "array" then length else error("not a list") end' "$answer" 2>/dev/null) ||
            fail "GitHub's answer for page $page of $github's releases isn't a list of releases."
        ((size > 0)) || break
        cat "$answer" >>"$scratch/releases.json"
        page=$((page + 1))
    done
    ((page <= 50)) || fail "$github has more than 5,000 releases, more than this reads."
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

# Chooses each suite's newest versions. Sets chosen, newest first, and suitesOf[tag], and for
# every release, rankOf[tag], its place by Debian version: 0 for the newest.
chosen=()
declare -A suitesOf=() rankOf=()
chooseReleases() {
    local tag stable=0 beta=0 rank=0
    while read -r tag; do
        [[ -n $tag ]] || continue
        rankOf[$tag]=$rank
        rank=$((rank + 1))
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

# What's wrong with a keyring as the package would carry it, said of name, or nothing when it's as
# package.sh asks: binary, of public keys in OpenPGP's version 4, and one main key, which only
# certifies, so it can't sign a list itself, and hasn't expired or been revoked. keysOf gives a
# key's own uses in lowercase.
keyringProblem() {
    local file=$1 name=$2 first tag packets keys old gone signs
    if [[ ! -f $file ]]; then
        echo "There's no keyring at $file."
        return 0
    fi
    first=$(od -An -tu1 -N1 "$file" | tr -d ' ')
    if [[ -z $first ]] || ! ((first & 0x80)); then
        echo "$name isn't a binary OpenPGP keyring: it may be armored text."
        return 0
    fi
    if ((first & 0x40)); then tag=$((first & 0x3f)); else tag=$(((first >> 2) & 0x0f)); fi
    if ((tag != 6)); then
        echo "$name doesn't start with a public key."
    elif ! packets=$(gpg --homedir "$readHome" --batch --list-packets "$file" 2>&1); then
        echo "gpg can't read $name: $packets"
    elif grep -q '^:secret \(sub \)\{0,1\}key packet:' <<<"$packets"; then
        echo "$name has a secret key in it."
    else
        read -r keys old < <(awk '/^:public key packet:/ { keys++ } /^:public (sub )?key packet:/ { getline
            if ($0 !~ /^\tversion 4,/) old++ } END { print keys + 0, old + 0 }' <<<"$packets")
        read -r gone signs < <(keysOf "$file" | awk '$1 == "pub" { if ($5 ~ /^[eri]$/) gone++; if ($3 ~ /s/) signs++ }
            END { print gone + 0, signs + 0 }')
        # A subkey's revocation, signature class 0x28, with a reason in subpacket 29 other than
        # compromise (0x02) or none (0x00), as package.sh refuses: Debian 13's sqv still takes a
        # signature from that subkey that says it was made before the revocation.
        soft=$(awk '/^:/ { revocation = 0 }
            /^\tversion [0-9]+, .*sigclass 0x28$/ { revocation = 1 }
            revocation && /subpkt 29 len [0-9]+ \(revocation reason 0x/ {
                code = $0; sub(/.*revocation reason 0x/, "", code)
                if (substr(code, 1, 2) != "00" && substr(code, 1, 2) != "02") soft++ }
            END { print soft + 0 }' <<<"$packets")
        if ((keys != 1)); then
            echo "$name has $keys main keys, not 1."
        elif ((old != 0)); then
            echo "$name has keys that aren't OpenPGP's version 4."
        elif ((gone != 0)); then
            echo "$name's main key has expired, or has been revoked."
        elif ((signs != 0)); then
            echo "$name's main key can sign. Reqly's main key only certifies, and its subkey signs."
        elif ((soft != 0)); then
            echo "$name revokes a subkey as superseded or no longer used, or for a reason other than compromise," \
                "so Debian 13's apt still takes a list that subkey signed if the list says it was signed before."
        fi
    fi
}
# A keyring's time and sum, as package.sh writes them beside the keyring a package carries: the
# newest time on any key, subkey or signature in it, on the line gpg gives after each one's packet.
stampOfKeyring() {
    local newest
    newest=$(gpg --homedir "$readHome" --batch --list-packets "$1" 2>/dev/null | awk '
        /^:(public (sub )?key|signature) packet:/ {
            getline; if (match($0, /created [0-9]+/)) print substr($0, RSTART + 8, RLENGTH - 8) }' |
        sort -n | tail -n 1)
    printf '%s %s\n' "$newest" "$(sha256sum <"$1" | cut -d ' ' -f 1)"
}
checkKeyring() {
    local problem
    problem=$(keyringProblem "$1" "$1")
    [[ -z $problem ]] || fail "$problem"
}

# Whether a keyring holds this subkey, able to sign and in force.
hasSigningKey() {
    keysOf "$1" | awk -v fpr="$2" '$1 == "sub" && $2 == fpr && $3 ~ /s/ && $5 !~ /[re]/ { found = 1 }
        END { exit !found }'
}

# When signing with this subkey stops working, as a keyring has it: when the subkey ends, or when
# its main key does, if that's sooner, since a subkey ends with its main key. Prints the time, or
# never, and subkey or main for which key's end it is.
endOf() {
    keysOf "$1" | awk -v fpr="$2" '
        $1 == "pub" { main = $4 }
        $1 == "sub" && $2 == fpr { own = $4 }
        END {
            if (main != "never" && (own == "never" || main + 0 < own + 0)) print main, "main"
            else print own, "subkey"
        }'
}
# The subkeys in a keyring that can sign, are in force and end after this time.
laterSubkeys() {
    keysOf "$1" | awk -v ends="$2" '
        $1 == "sub" && $3 ~ /s/ && $5 !~ /[re]/ && ($4 == "never" || $4 + 0 > ends + 0) { print $2 }'
}
day() { date -u -d "@$1" +%F; }
moment() { date -u -d "@$1" '+%F %T'; }

# The subkey that signs: in the keyring, able to sign, and not ending within 14 days, nor its main
# key. Within a year it warns: to add the next subkey when the keyring has none that ends later, and
# otherwise to sign with that one, as Ubuntu's apt refuses what this subkey signed once it ends.
checkSigningKey() {
    local now ends whose later
    signing=${signing%!}
    signing=${signing//[[:space:]]/}
    signing=${signing^^}
    [[ $signing =~ ^[0-9A-F]{40}$ ]] || fail "--signing-key needs the subkey's whole fingerprint, 40 hex digits."
    hasSigningKey "$keyring" "$signing" || fail "$keyring has no subkey $signing that can sign and is in force." \
        "--signing-key is the subkey's fingerprint, not the main key's."
    now=$(date +%s)
    read -r ends whose < <(endOf "$keyring" "$signing")
    [[ $ends != never ]] || return 0
    if [[ $whose == main ]]; then
        ((ends - now > 14 * 86400)) || fail "The main key ends on $(day "$ends"), within 14 days, and the signing" \
            "subkey $signing with it. Extend the main key's end, and ship the keyring in a release."
        if ((ends - now < 365 * 86400)); then
            warn "The main key ends on $(day "$ends"), and every subkey with it. Extend its end, and ship the" \
                "keyring in a release."
        fi
        return 0
    fi
    ((ends - now > 14 * 86400)) || fail "The signing subkey $signing ends on $(day "$ends"), within 14 days." \
        "Sign with the next one."
    ((ends - now < 365 * 86400)) || return 0
    later=$(laterSubkeys "$keyring" "$ends" | paste -sd ' ')
    if [[ -z $later ]]; then
        warn "The signing subkey $signing ends on $(day "$ends"), and the keyring has no subkey that ends later." \
            "Add the next one, and ship it in a release."
    else
        warn "The signing subkey $signing ends on $(day "$ends"), and the keyring has a subkey that ends later," \
            "$later, which this tree isn't signed with: Ubuntu's apt refuses what the signing subkey signed once" \
            "it ends. Once a release, not only a beta, has carried it a few months, switch APT_SIGNING_KEY," \
            "APT_SIGNING_PASSPHRASE and APT_SIGNING_FINGERPRINT to it, and run linux-apt.yml by hand."
    fi
}

# Each subkey in --keyring that can sign and has ended, but isn't revoked. Debian 13's apt still
# takes a list it signed when the list says it was signed before the end, so whoever has its secret
# part could still sign one: it's revoked once the next one signs.
checkEnded() {
    local sub ends
    while read -r sub ends; do
        warn "The subkey $sub ended on $(day "$ends"), but $keyring doesn't revoke it, and Debian 13's apt still" \
            "takes a list it signed that says it was signed before then. Revoke it, as compromised or with no reason," \
            "and ship the keyring in a release."
    done < <(keysOf "$keyring" | awk '$1 == "sub" && $3 ~ /s/ && $5 == "e" { print $2, $4 }')
}

# The keyring a .deb carries, which postinst copies into place, and apt then checks the repository
# with: it must be one package.sh takes, as --keyring is, with the signing subkey in force, and by
# its own copy of the keys, which may be older than --keyring's, neither the subkey nor its main
# key may end within 14 days. Each subkey it trusts to sign, those that have ended too, must be
# there and not revoked in --keyring, and end no later there, so a subkey --keyring has revoked or
# brought the end of forward isn't trusted again on the computers that install it. One that has
# ended still counts, as Debian 13's apt still takes a list it signed when the list says it was
# signed before the end: so a subkey that ended, then leaked, is revoked in --keyring, and a copy
# that only has it ended won't do. Sets issue to what's wrong, or nothing, and soon when, by that
# copy, they end within a year and it has no subkey that ends later.
checkCarried() {
    local file=$1 ends whose now what sub theirs
    issue= soon=
    issue=$(keyringProblem "$file" "its keyring")
    [[ -z $issue ]] || return 0
    if ! hasSigningKey "$file" "$signing"; then
        issue="its keyring hasn't the signing subkey $signing, able to sign and in force."
        return 0
    fi
    # Every subkey that copy trusts to sign, and until when, as --keyring has it too.
    while read -r sub ends; do
        theirs=$(keysOf "$keyring" | awk -v fpr="$sub" '$1 == "sub" && $2 == fpr && $3 ~ /s/ && $5 != "r" { print $4 }')
        if [[ -z $theirs ]]; then
            issue="its keyring trusts the subkey $sub to sign, which $keyring has revoked, or hasn't."
            return 0
        fi
        if [[ $theirs != never && ($ends == never || $ends -gt $theirs) ]]; then
            issue="its keyring trusts the subkey $sub for longer than $keyring does, which ends it on $(day "$theirs")."
            return 0
        fi
    done < <(keysOf "$file" | awk '$1 == "sub" && $3 ~ /s/ && $5 != "r" { print $2, $4 }')
    read -r ends whose < <(endOf "$file" "$signing")
    [[ $ends != never ]] || return 0
    now=$(date +%s)
    what="the signing subkey"
    [[ $whose == subkey ]] || what="the signing subkey's main key"
    if ((ends - now <= 14 * 86400)); then
        issue="by its keyring, $what ends on $(day "$ends"), within 14 days."
    elif ((ends - now < 365 * 86400)) && [[ $whose == main || -z $(laterSubkeys "$file" "$ends") ]]; then
        soon="by its keyring, $what ends on $(day "$ends"), and it has no subkey that ends later."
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

# With --github, that GitHub's attestation says the repository's linux-release.yml built the .deb,
# for the release's tag, from the commit the tag names now, on one of GitHub's own runners. A tag
# moved since, as when a run for its old commit drafted the release, names another commit than its
# packages were built from. gh checks the attestation's signature against Sigstore's and GitHub's
# keys.
checkAttested() {
    local tag=$1 deb=$2 name=$3 said commit
    commit=$(gh api "repos/$github/commits/refs/tags/$tag" --jq .sha 2>&1) && [[ $commit =~ ^[0-9a-f]{40}$ ]] ||
        fail "gh couldn't say which commit the release $tag's tag names: $commit"
    said=$(gh attestation verify "$deb" --repo "$github" \
        --signer-workflow "$github/.github/workflows/linux-release.yml" --source-ref "refs/tags/$tag" \
        --source-digest "$commit" --deny-self-hosted-runners 2>&1) ||
        fail "The release $tag's $name has no attestation that $github's linux-release.yml built it for $tag," \
            "from $commit, the commit its tag names now, so nothing says it's Reqly's own build. If the tag has" \
            "moved since the release was built, make the release a draft, and tag the next version: $said"
}

# That gh attestation verify has the flags checkAttested gives it. Ubuntu's and Debian's own gh has
# no gh attestation at all, and would fail on every .deb as though its release had no attestation.
# Its help writes a flag's name, then a space, or for a flag that's true or false, as gh 2.106 on
# GitHub's runners and 2.108 do, [=true|false]: so the name must end with one of those or =, and a
# longer flag that starts with it isn't it.
checkGh() {
    local help flag version
    help=$(gh attestation verify --help 2>&1) || true
    for flag in --signer-workflow --source-ref --source-digest --deny-self-hosted-runners; do
        grep -qE -- "(^|[[:space:]])$flag([[:space:]=]|\[|\$)" <<<"$help" && continue
        version=$(gh --version 2>/dev/null | head -n 1) || true
        [[ -n $version ]] || version="a gh that won't say its version"
        fail "build --github needs gh attestation verify with --signer-workflow, --source-ref, --source-digest" \
            "and --deny-self-hosted-runners, and this is $version, which hasn't them. Ubuntu's and Debian's own gh" \
            "is too old: install GitHub's own, from https://cli.github.com."
    done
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

# Checks a release's files, and when serve is true, puts in the pool each .deb whose keyring will
# do. Adds a line to debsOf for each .deb, its tag and its architecture, with what's wrong with its
# keyring in issueOf, and soonOf, as checkCarried says, and its keyring's time and sum in stampOf,
# when its reqly-archive-keyring.time has them, as postinst reads it: the first line's first two
# fields. A release that isn't served is read only for checkTimes: no attestation is asked for, and
# its keyring needn't do.
debsOf=()
declare -A issueOf=() soonOf=() stampOf=()
takeRelease() {
    local tag=$1 dir=$2 serve=$3 version debian line hash name arch deb fields poolName prior names= issue soon stamp
    version=$(appVersion "$tag")
    debian=$(debianVersion "$tag")
    [[ -f $dir/SHA256SUMS ]] || fail "The release $tag has no SHA256SUMS."
    # A last line without its newline counts too.
    while IFS= read -r line || [[ -n $line ]]; do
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
        [[ -z $github ]] || ! $serve || checkAttested "$tag" "$deb" "$name"
        fields=$(dpkg-deb -f "$deb" Package 2>&1 && dpkg-deb -f "$deb" Version && dpkg-deb -f "$deb" Architecture) ||
            fail "$name isn't a .deb dpkg can read: $fields"
        [[ $fields == "reqly"$'\n'"$debian"$'\n'"$arch" ]] ||
            fail "The release $tag's $name should be reqly $debian for $arch, but its Package, Version and" \
                "Architecture are: $(tr '\n' ' ' <<<"$fields")"
        poolName=reqly_${debian}_$arch.deb
        prior=${previous:+$previous/$pool/$poolName}
        if $serve && [[ -n $prior && -e $prior ]] && ! cmp -s "$prior" "$deb"; then
            fail "$poolName in $previous has other bytes than the release $tag's $name." \
                "apt has its old sums, and would refuse it: a release's files mustn't change."
        fi
        # The keyring it carries, which postinst copies into place, and the time and sum beside it.
        stamp= issue= soon=
        if dpkg-deb --fsys-tarfile "$deb" | tar -xOf - ./usr/share/reqly/reqly-archive-keyring.pgp \
            >"$scratch/carried.pgp" 2>/dev/null; then
            ! $serve || checkCarried "$scratch/carried.pgp"
            stamp=$(dpkg-deb --fsys-tarfile "$deb" |
                tar -xOf - ./usr/share/reqly/reqly-archive-keyring.time 2>/dev/null |
                LC_ALL=C sed -n '1s/^\(0\|[1-9][0-9]\{0,11\}\) \([0-9a-f]\{64\}\)\( .*\)\{0,1\}$/\1 \2/p') || stamp=
            if [[ $stamp != "$(stampOfKeyring "$scratch/carried.pgp")" ]]; then
                stamp=
                if [[ -z $issue ]]; then
                    issue="its reqly-archive-keyring.time isn't its keyring's time and sum as package.sh writes"
                    issue+=" them, so its postinst would fail." soon=
                fi
            fi
        else
            issue="it has no /usr/share/reqly/reqly-archive-keyring.pgp." soon=
        fi
        # writeIndexes leaves a .deb whose keyring won't do out of every Packages, so it stays out of
        # the pool too, where apt could still fetch it from the address an older Packages gives.
        ! $serve || [[ -n $issue ]] || cp "$deb" "$tree/$pool/$poolName"
        debsOf+=("$tag $arch")
        issueOf["$tag $arch"]=$issue
        soonOf["$tag $arch"]=$soon
        stampOf["$tag $arch"]=$stamp
    done <"$dir/SHA256SUMS"
    [[ -n $names ]] || fail "The release $tag's SHA256SUMS names no .deb."
    # Every release and beta has both. Only CI's versions may have one.
    if [[ $tag =~ $releaseTag ]]; then
        for arch in "${architectures[@]}"; do
            [[ " $names " == *" $arch "* ]] ||
                fail "The release $tag's SHA256SUMS doesn't name reqly-$version-$arch.deb, which every release has."
        done
    fi
}

# A line of debsOf as the messages name it.
debName() { printf 'reqly %s for %s' "$(debianVersion "${1% *}")" "${1#* }"; }

# The releases whose .debs carry the same keyring as the line of debsOf given, by its sum, newest
# first, as the messages name them: linux-v1.0.3, linux-v1.0.2 and linux-v1.0.1.
carriersOf() {
    local entry tag sum=${stampOf[$1]#* } listed=" " carriers=() text k
    for entry in "${debsOf[@]}"; do
        tag=${entry% *}
        [[ ${stampOf[$entry]#* } == "$sum" && $listed != *" $tag "* ]] || continue
        listed+="$tag "
    done
    while read -r _ tag; do
        carriers+=("$tag")
    done < <(for tag in $listed; do printf '%s %s\n' "${rankOf[$tag]}" "$tag"; done | sort -n)
    text=${carriers[0]}
    for ((k = 1; k < ${#carriers[@]}; k++)); do
        if ((k == ${#carriers[@]} - 1)); then text+=" and ${carriers[k]}"; else text+=", ${carriers[k]}"; fi
    done
    printf '%s' "$text"
}

# Two .debs whose keyrings have other bytes, where the higher version's isn't newer than the lower
# one's, or the two have the same time, of every published release, served or not, since each stays
# on its page. postinst copies a keyring only when it's at least as new as the one it noted. So an
# upgrade from the lower version wouldn't bring the higher one's keyring, or the lower version
# installed by hand over the higher one would bring its own back, and trust again what the higher
# one revoked or dropped. A version's two architectures only mustn't have the same time. Each
# message names every release that carries the higher version's keyring, as all of them must be
# drafts before a build can go on.
checkTimes() {
    local entry i j newer older newTime oldTime
    local stamped=()
    for entry in "${debsOf[@]+"${debsOf[@]}"}"; do
        [[ -z ${stampOf[$entry]} ]] || stamped+=("$entry")
    done
    for ((i = 0; i < ${#stamped[@]}; i++)); do
        for ((j = i + 1; j < ${#stamped[@]}; j++)); do
            newer=${stamped[i]} older=${stamped[j]}
            [[ ${stampOf[$newer]#* } != "${stampOf[$older]#* }" ]] || continue
            if ((${rankOf[${newer% *}]} > ${rankOf[${older% *}]})); then
                newer=${stamped[j]} older=${stamped[i]}
            fi
            newTime=${stampOf[$newer]%% *} oldTime=${stampOf[$older]%% *}
            if ((newTime == oldTime)); then
                fail "$(debName "$newer") and $(debName "$older") carry keyrings with other bytes but the same" \
                    "time, $(moment "$newTime"): postinst copies a keyring as new as the one it noted, so either" \
                    "installed by hand over the other would bring its keyring back. Make the newer version's keyring" \
                    "again, with its revocation or subkey made on a computer whose clock is right, so it's newer than" \
                    "all the other keyring had, make each release that carries it a draft, $(carriersOf "$newer")," \
                    "and release again with the new keyring."
            elif [[ ${newer% *} != "${older% *}" ]] && ((newTime < oldTime)); then
                fail "$(debName "$newer") carries a keyring with other bytes than $(debName "$older"), a lower" \
                    "version, but older: its time is $(moment "$newTime"), and the other's $(moment "$oldTime")." \
                    "postinst copies a keyring only when it's at least as new as the one it noted, so an upgrade from" \
                    "the lower version wouldn't bring it, and the lower version installed by hand over it would bring" \
                    "its own back. A keyring gets older when a subkey, a user ID or a signature is taken out of it." \
                    "Make the higher version's keyring again: take a subkey out by revoking it, as compromised or" \
                    "with no reason, never by deleting it, and if only signatures went, add one made now, such as a" \
                    "user ID, so it's newer than all the other keyring had. Then make each release that carries it a" \
                    "draft, $(carriersOf "$newer"), and release again with the new keyring."
            fi
        done
    done
}

# --- Writing the tree -----------------------------------------------------------------------------

ftparchive=(apt-ftparchive -o APT::FTPArchive::MD5=false -o APT::FTPArchive::SHA1=false
    -o APT::FTPArchive::SHA512=false)

# Each suite's Packages for each architecture, newest first, from the stanzas apt-ftparchive
# writes for the pool.
writeIndexes() {
    local suite arch entry tag index newest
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
            # The newest version that has a .deb for this architecture.
            newest=true
            for tag in "${chosen[@]+"${chosen[@]}"}"; do
                [[ " ${suitesOf[$tag]} " == *" $suite "* ]] || continue
                for entry in "${debsOf[@]}"; do
                    [[ $entry == "$tag $arch" ]] || continue
                    if [[ -n ${issueOf[$entry]} ]]; then
                        if $newest; then
                            fail "reqly $(debianVersion "$tag") for $arch, $suite's newest, carries a keyring that" \
                                "won't do, so a computer that installs it couldn't read the repository, or would" \
                                "trust more than Reqly's key: ${issueOf[$entry]}"
                        fi
                        warn "Leaving reqly $(debianVersion "$tag") for $arch out of $suite: ${issueOf[$entry]}"
                    else
                        if $newest && [[ -n ${soonOf[$entry]} ]]; then
                            warn "reqly $(debianVersion "$tag") for $arch is $suite's newest, and ${soonOf[$entry]}" \
                                "Ship a keyring with the next subkey in a release."
                        fi
                        cat "$scratch/stanzas/reqly_$(debianVersion "$tag")_$arch.deb" >>"$index/Packages"
                    fi
                    newest=false
                done
            done
            xz -9 -c "$index/Packages" >"$index/Packages.xz"
        done
    done
}

# A suite's newest version never goes back from the previous tree's: that would mean a release
# that's gone, or a list that's short, such as GitHub's answering part of it. With --allow-older
# it may, as when that release was made a draft, and each that does is a warning.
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
            if [[ -z $was ]] || { [[ -n $now ]] && dpkg --compare-versions "$now" ge "$was"; }; then
                continue
            fi
            $allowOlder || fail "$suite's newest for $arch would go back from $was, in $previous, to" \
                "${now:-nothing}. Is a release missing from the list? If you've made it a draft to stop serving" \
                "it, build again with --allow-older."
            warn "$suite's newest for $arch goes back from $was, in $previous, to ${now:-nothing}, as" \
                "--allow-older lets it."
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

# The indexes the previous tree's Release files name, by hash, beside the new ones. When it was
# built within the hour, by its Release's Date, every index it has by hash, those it carried too,
# since a cache may still serve the InRelease from before it, which names those.
carryForward() {
    local suite hash folder from to carried=0 date built recent
    [[ -n $previous ]] || return 0
    for suite in "${suites[@]}"; do
        [[ -f $previous/dists/$suite/Release ]] || continue
        date=$(sed -n 's/^Date: //p' "$previous/dists/$suite/Release")
        recent=false
        if built=$(date -u -d "$date" +%s 2>/dev/null) && [[ -n $date ]]; then
            (($(date +%s) - built >= 3600)) || recent=true
        else
            warn "dists/$suite/Release in $previous has no Date that can be read, so only its own indexes go forward."
        fi
        while read -r hash folder; do
            from=$previous/dists/$suite/$folder/by-hash/SHA256/$hash
            to=$tree/dists/$suite/$folder/by-hash/SHA256/$hash
            [[ $hash =~ ^[0-9a-f]{64}$ && -f $from && ! -e $to ]] || continue
            if [[ $(sha256sum "$from" | cut -d' ' -f1) != "$hash" ]]; then
                warn "Not carrying $from forward: its bytes don't match its name."
                continue
            fi
            mkdir -p "$(dirname "$to")"
            cp "$from" "$to"
            carried=$((carried + 1))
        done < <(
            if $recent; then
                (cd "$previous/dists/$suite" && find . -path '*/by-hash/SHA256/*' -type f -printf '%f %h\n') |
                    sed 's| \./\(.*\)/by-hash/SHA256$| \1|'
            else
                awk '/^SHA256:/ { on = 1; next } /^[^ ]/ { on = 0 }
                    on && NF == 3 { folder = $3; sub(/\/[^\/]*$/, "", folder); print $1, folder }' \
                    "$previous/dists/$suite/Release"
            fi
        )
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
        # gpg signs in each suite's folder, where a GNUPGHOME named from this folder would be another.
        [[ $GNUPGHOME == /* ]] || GNUPGHOME=$PWD/$GNUPGHOME
        export GNUPGHOME
        need dpkg dpkg-deb apt-ftparchive gpg gpgv xz tar sha256sum cmp od
        if [[ -n $github ]]; then
            need gh
            checkGh
        fi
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
        checkEnded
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
            takeRelease "$tag" "$dir" true
        done
        # And every other release, for checkTimes, with the same checks of its files, which stop the
        # run as for a release served. Its files go once read.
        for tag in "${tags[@]+"${tags[@]}"}"; do
            [[ -z ${suitesOf[$tag]:-} ]] || continue
            releaseFiles "$tag"
            takeRelease "$tag" "$dir" false
            [[ -n $folder ]] || rm -rf "$dir"
        done
        checkTimes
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
        read -r ends whose < <(endOf "$keyring" "$signing")
        [[ $ends == never ]] || ends=$(day "$ends")
        [[ $whose == subkey ]] || ends="$ends, with its main key"
        echo "Signed by the subkey $signing, which ends: $ends. The tree is in $out."
        ;;

    check)
        ((${#positional[@]} == 1)) || usage
        root=$(cd "${positional[0]}" && pwd) || fail "There's no tree at ${positional[0]}."
        [[ -n $keyring ]] || fail "check needs --keyring, Reqly's key, which the tree must be signed with." \
            "The tree's own keyring vouches for nothing: whoever signed the tree could have put theirs there."
        [[ $(id -u) -eq 0 ]] || fail "check runs apt-get update, so it runs as root, in a container."
        need apt-get apt-cache dpkg gpg sha256sum xz cmp od
        [[ $root =~ ^[A-Za-z0-9/._-]+$ ]] ||
            fail "apt reads $root as a file: address only without spaces or other signs."
        checkKeyring "$keyring"
        # The key the tree serves, for people who add the source by hand.
        cmp -s "$root/reqly-archive-keyring.pgp" "$keyring" &&
            gpg --homedir "$readHome" --batch --dearmor <"$root/reqly-archive-keyring.asc" 2>/dev/null |
            cmp -s - "$keyring" ||
            fail "$root serves another key than $keyring, in reqly-archive-keyring.pgp or .asc."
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
