#!/bin/bash
# Checks the version of a Linux release before .github/workflows/linux-release.yml builds it, and
# says what the build needs, as name=value lines, which it also adds to $GITHUB_OUTPUT when that's
# set:
#   linux/scripts/release-version.sh tag <tag> --releases <file> --main <comparison>
#   linux/scripts/release-version.sh rehearsal <run> --releases <file>
# <file> is the repository's releases, as gh lists them, or as GitHub's API gives them, a page or
# several one after the other:
#   gh release list --repo parsamlm/reqly --limit 1000 --json tagName,isDraft,isPrerelease
#   gh api --paginate repos/parsamlm/reqly/releases
# <comparison> is how the tag's commit compares with main, as GitHub's API says it:
#   gh api repos/parsamlm/reqly/compare/main...<commit> --jq .status
# tag is for a pushed tag, linux-v<version>: linux-v1.0.0 for a release, or linux-v1.0.0-beta.1
# for a beta. It stops unless all of these hold:
# - the tag's commit is on main: <comparison> is identical, or behind once main has moved on, and
#   not ahead or diverged, as for a tag on a pull request's branch;
# - <version> is App.version, in linux/Sources/ReqlyApp/App.swift;
# - the newest release in linux/packaging/net.reqly.Reqly.metainfo.xml, its first <release>, is
#   this version, as AppStream orders them: 1.0.0, or 1.0.0~beta.1 for a beta, with a ~ for its -,
#   since AppStream puts 1.0.0-beta.1 after 1.0.0; with a date, such as 2027-01-31, no later than
#   today in any time zone;
# - no release has the tag yet, not even a draft, where the list shows drafts: only a token that
#   can push sees them, so the draft job looks again before it drafts;
# - its Debian version, 1.0.0-1, or 1.0.0~beta.1-1 for a beta, is above every published Linux
#   release's, each linux-v tag whose release isn't a draft, by dpkg's order, so apt offers it;
# - GitHub calls each published Linux release a prerelease when it's a beta, and only then, as
#   apt-repository.sh stops on any other;
# - the repository variable APT_SIGNING_FINGERPRINT, which it reads from the environment, names a
#   subkey by its whole fingerprint, and linux/packaging/reqly-archive-keyring.pgp, the apt
#   repository's public key, is committed and holds that subkey, able to sign, in force, and not
#   ending within 14 days, nor its main key: the package carries that keyring, and one built
#   before the real key was committed would carry a keyring that can't read apt.reqly.net. When
#   the subkey or its main key ends within a year, it warns, as apt-repository.sh does: to add the
#   next subkey and ship it, when the keyring has no subkey that ends later, as the package
#   carries that keyring, and otherwise to switch the secrets and the variable to that one, as
#   apt.reqly.net is still signed with the subkey that ends. Within 30 days, it also says the day
#   linux-apt.yml stops signing with it, 14 days before its end, which this release must be
#   published before; when the subkey ends before its main key, to switch to a later subkey first
#   only if a published release carries it; and when the main key ends first, to extend its end,
#   as every subkey ends with it.
# rehearsal is for a run by hand, numbered <run>, which builds and checks, and drafts nothing. It
# makes the same checks, for linux-v<App.version>, and says, as warnings, what a tag would stop on,
# but stops only when App.version doesn't start with a version's three numbers, such as 1.0.0 in
# 1.0.0-dev. Its package's version is CI's: those numbers, ~~ci<run> and -1, such as
# 1.0.0~~ci42-1, below every beta and release of those numbers, so nothing a rehearsal builds can
# pass for a release. Its package carries the committed keyring when APT_SIGNING_FINGERPRINT, the
# keyring and the subkey in it are all there, as for a tag, and otherwise a throwaway key's, which
# it says.
# What it says:
#   tag, version   the tag, linux-v<App.version>, and App.version
#   debian         the package's Debian version
#   name           the version in its files' names, which have no ~: App.version, or for a
#                  rehearsal, 1.0.0-ci42, as apt-repository.sh names CI's versions
#   prerelease     true for a beta, false for a release
#   previous       the newest published Linux release below the package's version, which the
#                  check jobs install it over, or nothing before the first
#   stable         for a release whose previous is a beta, the newest published release below it
#                  that isn't one, which stable's computers upgrade from, so the check jobs install
#                  it over that too; nothing otherwise
#   keyring        linux/packaging/reqly-archive-keyring.pgp, the keyring the package carries, or
#                  nothing for a rehearsal's throwaway key
#   throwaway      true when the build makes a throwaway key for the package
#   draft          true for a tag: the run drafts the release
# It uses bash, jq, gpg, dpkg and perl.
set -euo pipefail

usage() {
    sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//' >&2
    exit 2
}
fail() {
    echo "release-version.sh: $*" >&2
    exit 1
}
warn() {
    if [[ ${GITHUB_ACTIONS:-} == true ]]; then
        echo "::warning::$*"
    fi
    echo "release-version.sh: warning: $*" >&2
}

[[ ($# -eq 6 && $1 == tag && $5 == --main) || ($# -eq 4 && $1 == rehearsal) ]] && [[ $3 == --releases ]] || usage
mode=$1 given=$2 releases=$4 comparison=${6:-}
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
keyringPath=linux/packaging/reqly-archive-keyring.pgp
metainfo=$root/linux/packaging/net.reqly.Reqly.metainfo.xml
number='(0|[1-9][0-9]*)'
releaseTag="^linux-v$number\\.$number\\.$number(-beta\\.[1-9][0-9]*)?\$"
for tool in jq gpg dpkg perl; do
    command -v "$tool" >/dev/null || fail "There's no $tool here."
done
scratch=$(mktemp -d "${TMPDIR:-/tmp}/reqly-release-version.XXXXXX")
trap 'gpgconf --homedir "$scratch/gnupg" --kill gpg-agent 2>/dev/null || true; rm -rf "$scratch"' EXIT
install -d -m 0700 "$scratch/gnupg"

# What a tag would stop on. For a tag it stops the run; for a rehearsal it's a warning, and the
# run goes on.
problems=0
problem() {
    if [[ $mode == tag ]]; then
        fail "$*"
    fi
    problems=$((problems + 1))
    if [[ ${GITHUB_ACTIONS:-} == true ]]; then
        echo "::warning::A tag $tag would stop here: $*"
    fi
    echo "release-version.sh: warning: a tag $tag would stop here: $*" >&2
}
said=()
say() {
    said+=("$1=$2")
}

# App.version, the one version the source has.
versions=$(sed -n 's/^ *static let version = "\(.*\)"$/\1/p' "$root/linux/Sources/ReqlyApp/App.swift")
[[ -n $versions && $versions != *$'\n'* ]] ||
    fail "linux/Sources/ReqlyApp/App.swift doesn't have one static let version = \"...\" line."
version=$versions
if [[ $mode == tag ]]; then
    tag=$given
    [[ $tag =~ $releaseTag ]] ||
        fail "$tag isn't a Linux release's tag, such as linux-v1.0.0, or linux-v1.0.0-beta.1 for a beta."
    case $comparison in
        identical | behind) ;;
        ahead | diverged)
            fail "The tag $tag isn't on main: its commit is $comparison of main, as for a tag on a pull request's" \
                "branch. Tag the merge on main, as private/releasing.md says." ;;
        *) fail "--main is ${comparison:-nothing}, not identical, behind, ahead or diverged, as GitHub compares." ;;
    esac
    [[ $tag == "linux-v$version" ]] ||
        fail "The tag is $tag, but App.version is $version, whose tag is linux-v$version."
else
    [[ $given =~ ^[1-9][0-9]*$ ]] || fail "$given isn't a run's number."
    tag=linux-v$version
    [[ $tag =~ $releaseTag ]] ||
        problem "$tag isn't a Linux release's tag, such as linux-v1.0.0, or linux-v1.0.0-beta.1 for a beta."
fi
# The first - becomes ~, so a beta sorts before its release.
upstream=$version
[[ $upstream != *-* ]] || upstream=${upstream/-/\~}
debian=$upstream-1
prerelease=false
[[ $version != *-* ]] || prerelease=true
# The version the package is built with, and the one its files are named with: the tag's, or for
# a rehearsal, CI's, as apt-repository.sh names it.
built=$debian name=$version
if [[ $mode == rehearsal ]]; then
    [[ $version =~ ^$number\.$number\.$number ]] ||
        fail "App.version, $version, doesn't start with a version's three numbers, such as 1.0.0."
    built=${BASH_REMATCH[0]}~~ci$given-1 name=${BASH_REMATCH[0]}-ci$given
fi

# The metainfo's newest release: its first <release>, outside comments.
newest=$(perl -0777 -ne 's/<!--.*?-->//gs; print "$1\n" if /<release\s([^>]*?)\/?>/s' "$metainfo")
named=$(sed -n 's/.*\bversion="\([^"]*\)".*/\1/p' <<<"$newest")
date=$(sed -n 's/.*\bdate="\([^"]*\)".*/\1/p' <<<"$newest")
if [[ -z $newest ]]; then
    problem "The metainfo has no release. Add <release version=\"$upstream\" date=\"$(date -u +%F)\"> first in" \
        "its <releases>, with a few lines of notes."
elif [[ $named != "$upstream" ]]; then
    hint=
    [[ $named != "$version" || $version == "$upstream" ]] ||
        hint=" A beta's has a ~ for its -, as AppStream puts $version after ${version%%-*}."
    problem "The metainfo's newest release is ${named:-one with no version}, not $upstream.$hint"
elif ! [[ $date =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || ! date -u -d "$date" +%F >/dev/null 2>&1; then
    problem "The metainfo's release $named has no date such as $(date -u +%F): ${date:-none}."
elif [[ $date > $(date -u -d tomorrow +%F) ]]; then
    problem "The metainfo's release $named is dated $date, after today."
fi

# The releases: the tag, whether GitHub calls it a draft, and whether a prerelease, from either
# shape of the list.
[[ -s $releases ]] && jq -e -s 'length > 0 and all(.[]; type == "array")' "$releases" >/dev/null 2>&1 ||
    fail "$releases isn't a list of releases, as gh release list --json or GitHub's API gives it."
jq -r -s '.[][] | if has("tagName") then [.tagName, .isDraft, .isPrerelease] else [.tag_name, .draft, .prerelease]
    end | map(tostring) | @tsv' "$releases" >"$scratch/releases" ||
    fail "$releases isn't a list of releases, as gh release list --json or GitHub's API gives it."
previous= stable= above=
while IFS=$'\t' read -r listed draft pre; do
    [[ ($draft == true || $draft == false) && ($pre == true || $pre == false) && -n $listed ]] ||
        fail "$releases lists a release without its tag, or whether it's a draft or a prerelease."
    if [[ $listed == "$tag" ]]; then
        what=a
        [[ $draft == false ]] || what="a draft"
        problem "There's $what release for $tag already. A new version needs a new tag: the workflows never" \
            "delete a release."
    fi
    [[ $listed == linux-v* && $draft == false ]] || continue
    [[ $listed =~ $releaseTag ]] || fail "The published release $listed isn't named by a Linux release's tag." \
        "apt-repository.sh would stop on it too: make it a draft."
    theirs=${listed#linux-v}
    beta=false
    [[ $theirs != *-* ]] || beta=true
    if $beta && [[ $pre != true ]]; then
        fail "The published release $listed is a beta, but GitHub doesn't call it a prerelease, and" \
            "apt-repository.sh would stop on it too. Make it one: gh release edit $listed --prerelease --latest=false"
    elif ! $beta && [[ $pre != false ]]; then
        fail "GitHub calls the published release $listed a prerelease, but its tag isn't a beta's, and" \
            "apt-repository.sh would stop on it too. Make it a release: gh release edit $listed --prerelease=false" \
            "--latest=false"
    fi
    [[ $theirs != *-* ]] || theirs=${theirs/-/\~}
    theirs=$theirs-1
    if ! dpkg --compare-versions "$debian" gt "$theirs"; then
        above+=" $listed"
    fi
    # The newest published release below the package, to install it over, and the newest that
    # isn't a beta.
    dpkg --compare-versions "$built" gt "$theirs" || continue
    if [[ -z $previous ]] || dpkg --compare-versions "$theirs" gt "$previousDebian"; then
        previous=$listed previousDebian=$theirs
    fi
    if ! $beta && { [[ -z $stable ]] || dpkg --compare-versions "$theirs" gt "$stableDebian"; }; then
        stable=$listed stableDebian=$theirs
    fi
done <"$scratch/releases"
if [[ -n $above ]]; then
    problem "$debian isn't above every published Linux release's version, so apt wouldn't offer it:${above}."
fi
# Only for a release, and only when previous isn't that one already.
[[ $prerelease == false && $stable != "$previous" ]] || stable=

# The key the package carries, and the subkey that signs apt.reqly.net.
fingerprint=${APT_SIGNING_FINGERPRINT:-}
fingerprint=${fingerprint//[[:space:]]/}
fingerprint=${fingerprint%!}
fingerprint=${fingerprint^^}
keyed=false
if [[ -z $fingerprint ]]; then
    problem "The repository has no APT_SIGNING_FINGERPRINT variable, so Reqly's apt key isn't set up:" \
        "private/releasing.md says how."
elif ! [[ $fingerprint =~ ^[0-9A-F]{40}$ ]]; then
    problem "APT_SIGNING_FINGERPRINT isn't a subkey's whole fingerprint, 40 hex digits."
elif [[ ! -f $root/$keyringPath ]]; then
    problem "$keyringPath isn't committed: its pull request comes before the first tag."
else
    # Each key's kind, fingerprint, what it can do, its end and its validity: r for revoked, e for
    # ended.
    keys=$(gpg --homedir "$scratch/gnupg" --batch --with-colons --fixed-list-mode --show-keys \
        "$root/$keyringPath" 2>/dev/null | awk -F: '
        $1 == "pub" || $1 == "sub" { kind = $1; caps = $12; ends = $7; valid = $2; next }
        $1 == "fpr" && kind != "" { print kind, $10, caps, (ends == "" ? "never" : ends), valid; kind = "" }') ||
        keys=
    read -r _ _ _ mainEnds mainValid < <(awk '$1 == "pub"' <<<"$keys") || mainEnds=
    read -r _ _ caps ends valid < <(awk -v fpr="$fingerprint" '$1 == "sub" && $2 == fpr' <<<"$keys") || caps=
    soon=$(($(date +%s) + 14 * 86400))
    if [[ -z $mainEnds || $(awk '$1 == "pub"' <<<"$keys" | wc -l) -ne 1 ]]; then
        problem "$keyringPath isn't a keyring of one key that gpg can read."
    elif [[ $mainValid == [reid] ]]; then
        problem "In $keyringPath, the main key has been revoked or has ended."
    elif [[ -z $caps ]]; then
        problem "$keyringPath hasn't the subkey $fingerprint that APT_SIGNING_FINGERPRINT names. It names" \
            "the signing subkey, not the main key."
    elif [[ $caps != *s* || $valid == [reid] ]]; then
        problem "In $keyringPath, the subkey $fingerprint can't sign, or has been revoked or has ended."
    elif [[ $ends != never && $ends -le $soon ]] || [[ $mainEnds != never && $mainEnds -le $soon ]]; then
        problem "In $keyringPath, the subkey $fingerprint, or its main key, ends within 14 days. Ship a keyring" \
            "with the next subkey, and set APT_SIGNING_FINGERPRINT to it."
    else
        keyed=true
        # Within a year: with no subkey that can sign, is in force and ends later, every computer
        # that installs this package stops reading apt.reqly.net then; with one, apt.reqly.net is
        # still signed with this subkey, and Ubuntu's apt refuses what it signed once it ends.
        now=$(date +%s)
        year=$((now + 365 * 86400))
        later=$(awk -v fpr="$fingerprint" -v ends="$ends" '$1 == "sub" && $2 != fpr && $3 ~ /s/ && $5 !~ /[reid]/ &&
            ($4 == "never" || (ends != "never" && $4 + 0 > ends + 0)) { printf "%s%s", (n++ ? " " : ""), $2 }' \
            <<<"$keys")
        if [[ $mainEnds != never && $mainEnds -lt $year ]]; then
            warn "In $keyringPath, the main key ends on $(date -u -d "@$mainEnds" +%F), and every subkey with it," \
                "so computers that install this package stop reading apt.reqly.net then. Extend its end, and ship" \
                "the keyring in a release."
        elif [[ $ends != never && $ends -lt $year && -z $later ]]; then
            warn "In $keyringPath, the subkey $fingerprint ends on $(date -u -d "@$ends" +%F), and the keyring has" \
                "no subkey that ends later, so computers that install this package stop reading apt.reqly.net then." \
                "Add the next one, and ship it in a release."
        elif [[ $ends != never && $ends -lt $year ]]; then
            warn "In $keyringPath, the subkey $fingerprint, which APT_SIGNING_FINGERPRINT names and which signs" \
                "apt.reqly.net, ends on $(date -u -d "@$ends" +%F), and the keyring has a subkey that ends later," \
                "$later. Once a release, not only a beta, has carried it a few months, switch APT_SIGNING_KEY," \
                "APT_SIGNING_PASSPHRASE and APT_SIGNING_FINGERPRINT to it, and run linux-apt.yml by hand, as" \
                "private/releasing.md's calendar says: Ubuntu's apt refuses what the subkey signed once it ends."
        fi
        # linux-apt.yml stops signing with it 14 days before it ends, or its main key does, and this
        # release is published only once its run is done and you've read its draft. Switching to a
        # later subkey first is right only when this subkey ends before its main key, and a
        # published release carries the later one already: computers that have only this subkey
        # can't read what the later one signs, so they'd never get this release, which brings it to
        # them. When the main key ends first, or with it, every subkey ends then too, so no switch
        # helps: only a keyring with the main key's end extended does.
        first=$mainEnds subkeyFirst=false
        if [[ $ends != never && ($mainEnds == never || $ends -lt $mainEnds) ]]; then
            first=$ends subkeyFirst=true
        fi
        if [[ $first != never ]] && ((first - now < 30 * 86400)); then
            if $subkeyFirst; then
                whose="the subkey $fingerprint ends on $(date -u -d "@$first" +%F)"
                next=
                if [[ -n $later ]]; then
                    next=" Switch to the next subkey first only if a published release, not only a beta, carries"
                    next+=" it already, as private/releasing.md's calendar says."
                fi
            else
                whose="the main key ends on $(date -u -d "@$first" +%F), and the subkey $fingerprint with it"
                next=" Switching to another subkey can't help, as every subkey ends with the main key: extend the"
                next+=" main key's end, and ship the keyring in a release."
            fi
            warn "In $keyringPath, $whose, so linux-apt.yml stops signing with it from" \
                "$(date -u -d "@$((first - 14 * 86400))" +%F), 14 days before. Publish this release before then," \
                "so it's signed with the subkey computers trust now.$next"
        fi
    fi
fi

say tag "$tag"
say version "$version"
say debian "$built"
say name "$name"
say prerelease "$prerelease"
say previous "$previous"
say stable "$stable"
if [[ $mode == tag ]]; then
    say keyring "$keyringPath"
    say throwaway false
    say draft true
else
    if $keyed; then
        say keyring "$keyringPath"
        say throwaway false
    else
        say keyring ""
        say throwaway true
        if [[ ${GITHUB_ACTIONS:-} == true ]]; then
            echo "::notice::Reqly's apt key isn't set up, so this run's packages carry a throwaway key's keyring."
        fi
        echo "release-version.sh: Reqly's apt key isn't set up, so this run's packages carry a throwaway key's" \
            "keyring." >&2
    fi
    say draft false
    echo "release-version.sh: a run by hand builds and checks with CI's version, $built, and drafts nothing;" \
        "a tag $tag would stop on $problems of its checks." >&2
fi
printf '%s\n' "${said[@]}"
[[ -z ${GITHUB_OUTPUT:-} ]] || printf '%s\n' "${said[@]}" >>"$GITHUB_OUTPUT"
