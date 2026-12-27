#!/bin/bash
# Drafts a Linux release, for .github/workflows/linux-release.yml's draft job, from the packages
# its build jobs made:
#   linux/scripts/release-draft.sh <folder>
# <folder> holds the release's files, reqly-<version>-amd64.deb and reqly-<version>-arm64.deb, and
# nothing else. It reads TAG, VERSION, DEBIAN, PREVIOUS and PRERELEASE, as release-version.sh says
# them, and GH_REPO, the repository, such as parsamlm/reqly. Each package's Package must be reqly,
# its Version DEBIAN and its Architecture the one its name says. It checks with gh that no release
# has the tag, not even a draft, which only a token that can push sees, writes SHA256SUMS beside
# the packages, and then drafts the release with gh: titled "Reqly for Linux <version>", never the
# latest release, a prerelease for a beta, and with the notes GitHub writes from what's changed
# since PREVIOUS, the Linux release before, when there's one. It never makes a tag: gh release
# create --verify-tag stops when the tag isn't on GitHub. It uses bash, dpkg-deb, sha256sum and gh.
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
for name in TAG VERSION DEBIAN PRERELEASE GH_REPO; do
    [[ -n ${!name:-} ]] || fail "$name isn't set."
done
PREVIOUS=${PREVIOUS:-}
[[ $TAG == "linux-v$VERSION" ]] || fail "TAG is $TAG, but VERSION is $VERSION."
[[ $PRERELEASE == true || $PRERELEASE == false ]] || fail "PRERELEASE is $PRERELEASE, not true or false."
[[ $VERSION != *-* || $PRERELEASE == true ]] || fail "$VERSION is a beta's version, but PRERELEASE is false."
[[ $VERSION == *-* || $PRERELEASE == false ]] || fail "$VERSION is a release's version, but PRERELEASE is true."
for tool in dpkg-deb sha256sum gh; do
    command -v "$tool" >/dev/null || fail "There's no $tool here."
done
[[ -d $folder ]] || fail "There's no folder $folder."
cd "$folder"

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
sha256sum "${files[@]}" >SHA256SUMS
cat SHA256SUMS

options=(--draft --latest=false --verify-tag --title "Reqly for Linux $VERSION" --generate-notes)
[[ -z $PREVIOUS ]] || options+=(--notes-start-tag "$PREVIOUS")
[[ $PRERELEASE == false ]] || options+=(--prerelease)
gh release create "$TAG" "${options[@]}" "${files[@]}" SHA256SUMS
echo "release-draft.sh: drafted $TAG, never the latest release, with ${files[*]} and SHA256SUMS."
