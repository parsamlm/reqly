#!/bin/bash
# Drafts a Linux release, for .github/workflows/linux-release.yml's draft job, from the packages
# its build jobs made:
#   linux/scripts/release-draft.sh <folder>
# <folder> holds the release's files, reqly-<version>-amd64.deb and reqly-<version>-arm64.deb, and
# nothing else. It reads TAG, VERSION, DEBIAN, PREVIOUS and PRERELEASE, as release-version.sh says
# them, GH_REPO, the repository, such as parsamlm/reqly, and GITHUB_SHA, the commit the run built,
# which GitHub sets. Each package's Package must be reqly, its Version DEBIAN and its Architecture
# the one its name says. It checks with gh that no release has the tag, not even a draft, which only
# a token that can push sees. Then, when there's a Linux release before, PREVIOUS, the newest
# published, it downloads its packages with gh, checks them against its SHA256SUMS, and holds the
# keyring each package carries to that release's, by the time and sum beside it,
# reqly-archive-keyring.time, as apt-repository.sh holds every published release's: with other
# bytes, it must be newer, or linux-apt.yml would stop on this release once it's published, and the
# release's packages would be out on its page but not on apt.reqly.net. A keyring isn't newer when
# its revocation or subkey was made on a computer whose clock was behind, or when a subkey, a user
# ID or a signature was taken out rather than revoked. It writes SHA256SUMS beside the packages, and
# checks with gh that the tag still names GITHUB_SHA: a run for a tag that has moved since it
# started, or a run re-run after the move, which GitHub runs with the commit it started with, built
# its packages from another commit than the tag's. Then it drafts the release with gh: titled
# "Reqly for Linux <version>", never the latest release, a prerelease for a beta, and with the notes
# GitHub writes from what's changed since PREVIOUS. It never makes a tag: gh release create
# --verify-tag stops when the tag isn't on GitHub. It uses bash, dpkg-deb, tar, sha256sum and gh.
set -euo pipefail

fail() {
    echo "release-draft.sh: $*" >&2
    exit 1
}
if [[ $# -ne 1 || $1 == -* ]]; then
    sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//' >&2
    exit 2
fi
folder=$1
for name in TAG VERSION DEBIAN PRERELEASE GH_REPO GITHUB_SHA; do
    [[ -n ${!name:-} ]] || fail "$name isn't set."
done
PREVIOUS=${PREVIOUS:-}
[[ $TAG == "linux-v$VERSION" ]] || fail "TAG is $TAG, but VERSION is $VERSION."
[[ $GITHUB_SHA =~ ^[0-9a-f]{40}$ ]] || fail "GITHUB_SHA is $GITHUB_SHA, not a commit."
[[ $PRERELEASE == true || $PRERELEASE == false ]] || fail "PRERELEASE is $PRERELEASE, not true or false."
[[ $VERSION != *-* || $PRERELEASE == true ]] || fail "$VERSION is a beta's version, but PRERELEASE is false."
[[ $VERSION == *-* || $PRERELEASE == false ]] || fail "$VERSION is a release's version, but PRERELEASE is true."
for tool in dpkg-deb tar sha256sum gh; do
    command -v "$tool" >/dev/null || fail "There's no $tool here."
done
[[ -d $folder ]] || fail "There's no folder $folder."
cd "$folder"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/reqly-release-draft.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

# The time and sum beside the keyring a package carries, as postinst reads them: the first line's
# first two fields.
stampOf() {
    dpkg-deb --fsys-tarfile "$1" 2>/dev/null | tar -xOf - ./usr/share/reqly/reqly-archive-keyring.time 2>/dev/null |
        LC_ALL=C sed -n '1s/^\(0\|[1-9][0-9]\{0,11\}\) \([0-9a-f]\{64\}\)\( .*\)\{0,1\}$/\1 \2/p'
}
moment() { date -u -d "@$1" '+%F %T'; }

files=("reqly-$VERSION-amd64.deb" "reqly-$VERSION-arm64.deb")
found=$(find . -mindepth 1 -maxdepth 1 -printf '%f\n' | sort | tr '\n' ' ')
[[ $found == "${files[0]} ${files[1]} " ]] ||
    fail "$folder should hold ${files[0]} and ${files[1]} alone, not: ${found:-nothing}."
for file in "${files[@]}"; do
    [[ $file != *'~'* ]] || fail "$file has a ~ in its name, which GitHub may change."
    arch=${file%.deb}
    arch=${arch##*-}
    fields=$(dpkg-deb -f "$file" Package Version Architecture 2>/dev/null | tr '\n' ' ') ||
        fail "$file isn't a package dpkg-deb reads."
    [[ $fields == "Package: reqly Version: $DEBIAN Architecture: $arch " ]] ||
        fail "$file says $fields, not reqly $DEBIAN for $arch."
done
# Only a token that can push sees drafts.
if said=$(gh release view "$TAG" --json tagName,isDraft 2>&1); then
    fail "There's a release for $TAG already: $said. The workflows never delete a release."
fi
[[ $said == *"release not found"* ]] || fail "gh couldn't say whether there's a release for $TAG: $said"

if [[ -n $PREVIOUS ]]; then
    old=${PREVIOUS#linux-v}
    gh release download "$PREVIOUS" --dir "$scratch" --pattern SHA256SUMS --pattern "reqly-$old-*.deb" \
        2>"$scratch/gh.log" || fail "gh couldn't download $PREVIOUS's packages: $(cat "$scratch/gh.log")"
    for file in "${files[@]}"; do
        arch=${file%.deb}
        arch=${arch##*-}
        theirs=reqly-$old-$arch.deb
        [[ -f $scratch/$theirs ]] || fail "$PREVIOUS has no $theirs."
        (cd "$scratch" && awk -v name="$theirs" '$2 == name || $2 == "*" name' SHA256SUMS |
            sha256sum --strict --quiet -c - >/dev/null 2>&1) || fail "$PREVIOUS's $theirs doesn't match its SHA256SUMS."
        mine=$(stampOf "$file") || mine=
        [[ -n $mine ]] || fail "$file has no reqly-archive-keyring.time as postinst reads it."
        before=$(stampOf "$scratch/$theirs") || before=
        if [[ -z $before ]]; then
            echo "release-draft.sh: $PREVIOUS's $theirs has no reqly-archive-keyring.time as postinst reads it," \
                "so apt-repository.sh doesn't compare its keyring either." >&2
            continue
        fi
        [[ ${mine#* } != "${before#* }" ]] || continue
        mineTime=${mine%% *} beforeTime=${before%% *}
        if ((mineTime == beforeTime)); then
            fail "$file carries a keyring with other bytes than $PREVIOUS's $theirs, but the same time," \
                "$(moment "$mineTime"): postinst copies a keyring as new as the one it noted, so either installed by" \
                "hand over the other would bring its keyring back, and linux-apt.yml would stop on this release." \
                "Make the keyring again, with its revocation or subkey made on a computer whose clock is right, so" \
                "it's newer than all $PREVIOUS's had, commit it, and tag again, as private/releasing.md says."
        elif ((mineTime < beforeTime)); then
            fail "$file carries a keyring with other bytes than $PREVIOUS's $theirs, but older: its time is" \
                "$(moment "$mineTime"), and that one's $(moment "$beforeTime"). postinst copies a keyring only" \
                "when it's at least as new as the one it noted, so an upgrade wouldn't bring it, and linux-apt.yml" \
                "would stop on this release. A keyring gets older when a subkey, a user ID or a signature is taken" \
                "out of it: take a subkey out by revoking it, never by deleting it, and if only signatures went," \
                "add one made now, such as a user ID. Commit it, and tag again, as private/releasing.md says."
        fi
    done
    echo "release-draft.sh: the packages' keyring is $PREVIOUS's, or newer." >&2
fi

sha256sum "${files[@]}" >SHA256SUMS
cat SHA256SUMS

# Last, as close to the draft as it can be: the tag must still name the commit this run built.
named=$(gh api "repos/$GH_REPO/commits/refs/tags/$TAG" --jq .sha 2>&1) ||
    fail "gh couldn't say which commit $TAG names: $named"
[[ $named == "$GITHUB_SHA" ]] ||
    fail "The tag $TAG names $named now, but this run built $GITHUB_SHA: the tag has moved since the run started," \
        "so this run's packages aren't the tag's. Let the run that started after the move draft it, as" \
        "private/releasing.md says."

options=(--draft --latest=false --verify-tag --title "Reqly for Linux $VERSION" --generate-notes)
[[ -z $PREVIOUS ]] || options+=(--notes-start-tag "$PREVIOUS")
[[ $PRERELEASE == false ]] || options+=(--prerelease)
gh release create "$TAG" "${options[@]}" "${files[@]}" SHA256SUMS
echo "release-draft.sh: drafted $TAG, never the latest release, with ${files[*]} and SHA256SUMS."
