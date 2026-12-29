#!/bin/bash
# Checks the scripts .github/workflows/linux-release.yml and linux-apt.yml run, which GitHub runs
# only once they're on main, with keys made here and thrown away, and stand-ins for GitHub, so
# nothing reaches the network:
# - throwaway-keyring.sh: the keyring's shape, and that nothing of its secret half stays;
# - release-version.sh, against made-up lists of releases, in both of gh's shapes: every refusal
#   for a tag, a tag whose commit isn't on main and a published release whose prerelease flag isn't
#   its tag's among them, and every pass, a release's and a beta's, with what it says, the releases
#   it's installed over, and its warnings when the subkey ends within a year, to add the next one or
#   to switch to it, and the day linux-apt.yml stops signing with it, with a switch only when the
#   subkey ends before its main key, and a run by hand's, with the throwaway key and with Reqly's;
# - release-draft.sh, with a stand-in for gh that keeps what it's asked: the files it checks, the
#   keyring its packages carry against the release before's, that the tag still names the run's
#   commit, the release it drafts, and what it refuses;
# - apt-publish.sh's steps, with that stand-in for gh: what gate decides for each event, release's
#   refusal of a draft, of a release that's the latest, and of a Linux latest release, for a release
#   and by hand, with the command it prints; key's refusals of a secret with the main key's secret
#   part, or another key's, or other subkeys'; build's stop when the subkey ends within 14 days,
#   and its warnings when it ends within a year, to add the next subkey or to switch to it, its stop
#   when a suite's newest would go back from what's served, unless --allow-older lets it, and that the
#   subkey and its passphrase are gone once it has signed or stopped; deploy, twice, to a local bare
#   repository, as one commit each time, and with a stand-in for ssh, to GitHub's address, with the
#   deploy key's file and GitHub's host key; that no secret is printed; and that clean leaves
#   nothing, with no gpg-agent running. Then the whole of a release's run, step after step;
# - and in both workflows, that each action is pinned to its commit, linux-release.yml's build image
#   to its digest, and that GitHub's token goes to the steps that use it, never through a whole
#   job's env, though actions/checkout still gets it as its token input's default; that
#   linux-release.yml's check job installs nothing with Recommends before its self-check; and that
#   linux-release-workflows.yml checks them when either, it or this script changes.
# Run it in a throwaway container of a system Reqly supports, as CI does, with jq, gpg, gpg-agent,
# gpgv, git, apt-utils and xz-utils installed:
#   linux/scripts/check-release-scripts.sh
# --workflows checks the workflows alone, the last item, with nothing but bash and grep, in a
# second, as .github/workflows/linux-release-workflows.yml does when they or this script change,
# since CI leaves them out of its paths and runs this without --workflows. The whole run checks
# that --workflows makes those checks alone:
#   linux/scripts/check-release-scripts.sh --workflows
set -euo pipefail

workflowsOnly=false
if [[ $# -eq 1 && $1 == --workflows ]]; then
    workflowsOnly=true
elif [[ $# -gt 0 ]]; then
    sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//' >&2
    exit 2
fi
# GitHub sets these in every step, as in CI's jobs that run this, and the scripts read them: with
# GITHUB_ACTIONS, apt-publish.sh build takes releases only from --github, and each script adds
# what it says to the step's GITHUB_OUTPUT. So the checks run as they do anywhere else, and those
# that need them set them for the script they run.
unset GITHUB_ACTIONS GITHUB_OUTPUT
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source=$(cd "$here/../.." && pwd)
tools=(jq gpg gpg-agent gpgv git apt-ftparchive xz dpkg-deb perl)
! $workflowsOnly || tools=(grep)
for tool in "${tools[@]}"; do
    command -v "$tool" >/dev/null || { echo "check-release-scripts.sh: there's no $tool here." >&2; exit 1; }
done
work=$(mktemp -d "${TMPDIR:-/tmp}/reqly-release-check.XXXXXX")
cleanup() {
    local home
    for home in "$work"/keys/* "$work"/run-*/gnupg; do
        [[ ! -d $home ]] || gpgconf --homedir "$home" --kill all 2>/dev/null || true
    done
    rm -rf "$work"
}
trap cleanup EXIT
start=$(date +%s)
passed=0

ok() {
    echo "ok: $*"
    passed=$((passed + 1))
}
bad() {
    echo "check-release-scripts.sh: $*" >&2
    exit 1
}
# Runs a command that must fail, saying something with this text in it. Sets said.
refuses() {
    local what=$1 text=$2
    shift 2
    if said=$("$@" 2>&1); then
        bad "$what: it didn't refuse. It said: $said"
    fi
    grep -qF -- "$text" <<<"$said" || bad "$what: it refused otherwise: $said"
    ok "$what"
}
# Runs a command that must pass. Sets said to its standard output, and told to its standard error.
passes() {
    local what=$1
    shift
    said=$("$@" 2>"$work/told") || bad "$what: it failed: $(cat "$work/told")"
    told=$(<"$work/told")
}

# --- The workflows' actions, image and token -------------------------------------------------------

# What linux-release.yml's build makes is what linux-apt.yml signs, once GitHub's attestation says
# that workflow built it, so neither runs an action by a tag that can be moved, nor the build in an
# image by its tag, and no step gets GitHub's token through a job's or the workflow's env. The
# checkout gets it anyway, as its token input's default, so the pins are what keep it safe there.
for workflow in linux-release linux-apt; do
    file=$source/.github/workflows/$workflow.yml
    [[ -f $file ]] || bad "There's no $file."
    used=0
    while IFS= read -r line; do
        [[ $line =~ ^\ +(-\ )?uses:\ actions/[a-z-]+@[0-9a-f]{40}\ \#\ v[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
            bad "$workflow.yml uses an action that isn't pinned to its commit, with its version beside it: $line"
        used=$((used + 1))
    done < <(grep -E '^ +(- )?uses:' "$file")
    ((used > 0)) || bad "$workflow.yml uses no action."
    ! grep -nE '^ {2,6}(GH|GITHUB)_TOKEN:' "$file" ||
        bad "$workflow.yml gives GitHub's token to a whole job, or to every job."
done
images=$(grep -E '^ +container: swift' "$source/.github/workflows/linux-release.yml")
[[ $images =~ ^\ +container:\ swift:6\.4\.1-noble@sha256:[0-9a-f]{64}$ ]] ||
    bad "linux-release.yml's build image isn't swift:6.4.1-noble pinned to its digest: $images"
ok "the release workflows' actions are pinned to their commits, the build's image to its digest, and no job's" \
    "or workflow's env gives GitHub's token to every step"
# linux-release.yml's check job runs the whole self-check on what CI's linux-app-elsewhere runs it
# on, so nothing before it installs with Recommends: libvulkan1's bring Mesa's Vulkan drivers, with
# which GTK 4.22 warns as each copy of Reqly starts on an arm64 runner, which has no GPU, and the
# parts that read a copy's log fail on any warning.
job=false installs=()
while IFS= read -r line; do
    case $line in
        '  check:') job=true ;;
        '  '[^\ ]* | *'- name: Run its self-check') ! $job || break ;;
        *'apt-get install '*) ! $job || installs+=("$line") ;;
    esac
done <"$source/.github/workflows/linux-release.yml"
((${#installs[@]} > 0)) || bad "linux-release.yml's check job installs nothing before its self-check."
for line in "${installs[@]}"; do
    [[ $line == *' --no-install-recommends '* ]] ||
        bad "linux-release.yml's check job installs with Recommends before its self-check, which CI never runs" \
            "it on: ${line#"${line%%[! ]*}"}"
done
ok "linux-release.yml's check job installs nothing with Recommends before its self-check, as linux-app-elsewhere"
# linux-release-workflows.yml makes these checks, on a push to main and on a pull request, whenever
# either workflow, it or this script changes, as CI leaves the workflows out of its paths and runs
# this without --workflows: a change here that broke --workflows would fail only the next change to
# a workflow alone.
small=$source/.github/workflows/linux-release-workflows.yml
[[ -f $small ]] || bad "There's no $small."
watched=" " on=false event= paths=false
while IFS= read -r line; do
    case $line in
        'on:') on=true ;;
        [^\ ]*) on=false ;;
        '  push:' | '  pull_request:') event=${line//[ :]/} paths=false ;;
        '  '[^\ ]*) event= paths=false ;;
        '    paths:') paths=true ;;
        '    '[^\ ]*) paths=false ;;
        '      - '*) ! $on || ! $paths || [[ -z $event ]] || watched+="$event:${line#      - } " ;;
    esac
done <"$small"
for event in push pull_request; do
    for path in .github/workflows/linux-release.yml .github/workflows/linux-apt.yml \
        .github/workflows/linux-release-workflows.yml linux/scripts/check-release-scripts.sh; do
        [[ $watched == *" $event:$path "* ]] ||
            bad "linux-release-workflows.yml doesn't run on a $event that changes $path."
    done
done
ok "linux-release-workflows.yml makes these checks whenever a push to main or a pull request changes either" \
    "release workflow, it or this script"
if $workflowsOnly; then
    echo "check-release-scripts.sh: the release workflows' check passed."
    exit 0
fi
# --workflows makes the checks above alone, in a second, as linux-release-workflows.yml needs, and
# stops there. Other arguments get how to run it. Never from a --workflows that went on past its
# stop, which would start itself again and again.
if ! $workflowsOnly; then
    workflowChecks=$passed
    said=$(bash "$here/check-release-scripts.sh" --workflows 2>&1) || bad "--workflows failed: $said"
    [[ $(grep -c '^ok: ' <<<"$said") -eq $workflowChecks &&
        $said == *$'\ncheck-release-scripts.sh: the release workflows\' check passed.' ]] ||
        bad "--workflows didn't make the workflows' $workflowChecks checks alone, then stop: $said"
    for wrong in --workflow '--workflows again'; do
        read -ra words <<<"$wrong"
        status=0
        said=$(bash "$here/check-release-scripts.sh" "${words[@]}" 2>&1) || status=$?
        [[ $status -eq 2 && $said == *'linux/scripts/check-release-scripts.sh --workflows'* ]] ||
            bad "check-release-scripts.sh $wrong didn't stop with how to run it: $status, $said"
    done
    ok "--workflows makes the workflows' checks alone, and stops, and other arguments get how to run it"
fi

# --- Keys ---------------------------------------------------------------------------------------

# A GnuPG folder with a main key that only certifies, until the end given, and a signing subkey
# for each end given after it. Prints the main key's fingerprint and the subkeys', a line each, and
# leaves its public keyring in <name>.pgp.
install -d -m 0700 "$work/keys" "$work/read"
newKey() {
    local name=$1 passphrase=$2 mainEnd=$3 home=$work/keys/$1 main end
    shift 3
    install -d -m 0700 "$home"
    local gpg=(gpg --homedir "$home" --batch --pinentry-mode loopback --passphrase "$passphrase")
    "${gpg[@]}" --quick-gen-key "Reqly check $name <$name@reqly.invalid>" ed25519 cert "$mainEnd" 2>/dev/null
    main=$(gpg --homedir "$home" --batch --with-colons --list-keys 2>/dev/null |
        awk -F: '$1 == "fpr" { print $10; exit }')
    for end in "$@"; do
        "${gpg[@]}" --quick-add-key "$main" ed25519 sign "$end" 2>/dev/null
    done
    gpgconf --homedir "$home" --kill gpg-agent
    gpg --homedir "$home" --batch --export >"$work/keys/$name.pgp" 2>/dev/null
    gpg --homedir "$home" --batch --with-colons --list-keys 2>/dev/null | awk -F: '$1 == "fpr" { print $10 }'
}
# A subkey's secret part, armored, as APT_SIGNING_KEY holds it: the subkeys named, or all of them.
secretOf() {
    local name=$1 passphrase=$2
    shift 2
    gpg --homedir "$work/keys/$name" --batch --pinentry-mode loopback --passphrase "$passphrase" --armor \
        --export-secret-subkeys "$@" 2>/dev/null
    gpgconf --homedir "$work/keys/$name" --kill gpg-agent
}
fingerprints() {
    gpg --homedir "$work/read" --batch --with-colons --show-keys "$1" 2>/dev/null | awk -F: '$1 == "fpr" { print $10 }'
}

passphrase='two words'
mapfile -t reqly < <(newKey reqly "$passphrase" never never)
mapfile -t other < <(newKey other '' never never)
mapfile -t double < <(newKey double '' never never never)
mapfile -t soon < <(newKey soon '' never 7d)
mapfile -t month < <(newKey month '' never 30d)
mapfile -t mainSoon < <(newKey main-soon '' 7d never)
newKey fortnight '' never 15d >/dev/null
newKey half-year '' never 200d >/dev/null
newKey half-year-later '' never 200d never >/dev/null
newKey twenty-later '' never 20d never >/dev/null
newKey main-year '' 200d never >/dev/null
newKey main-month '' 20d never >/dev/null
newKey main-month-later '' 20d 2y never >/dev/null
mapfile -t encrypt < <(newKey encrypt '' never)
gpg --homedir "$work/keys/encrypt" --batch --pinentry-mode loopback --passphrase '' --quick-add-key "${encrypt[0]}" \
    cv25519 encr never 2>/dev/null
gpg --homedir "$work/keys/encrypt" --batch --export >"$work/keys/encrypt.pgp" 2>/dev/null
mapfile -t encrypt < <(fingerprints "$work/keys/encrypt.pgp")
# Made as if in 2020, on a clock that stands still there, its subkey ended that year.
install -d -m 0700 "$work/keys/expired"
gpg --homedir "$work/keys/expired" --batch --pinentry-mode loopback --passphrase '' \
    --faked-system-time '20200101T000000!' --quick-gen-key 'Expired <expired@reqly.invalid>' ed25519 cert never \
    2>/dev/null
mapfile -t expired < <(gpg --homedir "$work/keys/expired" --batch --with-colons --list-keys 2>/dev/null |
    awk -F: '$1 == "fpr" { print $10 }')
gpg --homedir "$work/keys/expired" --batch --pinentry-mode loopback --passphrase '' \
    --faked-system-time '20200101T000000!' --quick-add-key "${expired[0]}" ed25519 sign 2020-12-31 2>/dev/null
gpg --homedir "$work/keys/expired" --batch --export >"$work/keys/expired.pgp" 2>/dev/null
mapfile -t expired < <(fingerprints "$work/keys/expired.pgp")
# A main key revoked.
mapfile -t gone < <(newKey gone '' never never)
printf 'revkey\ny\n0\n\ny\nsave\n' | gpg --homedir "$work/keys/gone" --batch --pinentry-mode loopback \
    --passphrase '' --command-fd 0 --edit-key "${gone[0]}" >/dev/null 2>&1
gpg --homedir "$work/keys/gone" --batch --export >"$work/keys/gone.pgp" 2>/dev/null
cat "$work/keys/reqly.pgp" "$work/keys/other.pgp" >"$work/keys/two.pgp"
printf 'not a keyring\n' >"$work/keys/garbage.pgp"

# throwaway-keyring.sh: a main key that only certifies, a first subkey revoked, a second in force,
# as if in 2020, with no secret part, and nothing left in its temporary folder.
install -d "$work/tmp"
refuses "throwaway-keyring.sh needs a file" "throwaway-keyring.sh <keyring>" bash "$here/throwaway-keyring.sh"
TMPDIR=$work/tmp passes "throwaway-keyring.sh" bash "$here/throwaway-keyring.sh" "$work/keys/throwaway.pgp"
[[ -z $(ls -A "$work/tmp") ]] || bad "throwaway-keyring.sh left $(ls -A "$work/tmp") in its temporary folder."
# Each key's kind, whether it's revoked, when it was made, and what it can do itself.
listing=$(gpg --homedir "$work/read" --batch --with-colons --fixed-list-mode --show-keys "$work/keys/throwaway.pgp" |
    awk -F: '$1 == "pub" || $1 == "sub" { caps = $12; gsub(/[A-Z]/, "", caps)
        printf "%s:%s:%s:%s ", $1, ($2 == "r" ? "revoked" : "in-force"), $6, caps }')
first=$(date -u -d 2020-01-01 +%s) second=$(date -u -d 2020-02-01 +%s)
[[ $listing == "pub:in-force:$first:c sub:revoked:$first:s sub:in-force:$second:s " ]] ||
    bad "throwaway-keyring.sh's key is $listing"
! gpg --homedir "$work/read" --batch --list-packets "$work/keys/throwaway.pgp" 2>/dev/null | grep -q 'secret' ||
    bad "throwaway-keyring.sh's keyring has a secret part."
mapfile -t throwaway < <(fingerprints "$work/keys/throwaway.pgp")
ok "throwaway-keyring.sh: a main key that only certifies, a subkey revoked, one in force, no secret, nothing left"

# --- A copy of the repository's files the scripts read --------------------------------------------

repo=$work/repo
mkdir -p "$repo/linux/scripts" "$repo/linux/Sources/ReqlyApp" "$repo/linux/packaging"
cp "$here"/{release-version,release-draft,apt-publish,apt-repository}.sh "$repo/linux/scripts/"
committed=$repo/linux/packaging/reqly-archive-keyring.pgp
# App.version, in a copy of App.swift.
appVersion() {
    sed 's/^\( *static let version = \)".*"$/\1"'"$1"'"/' "$source/linux/Sources/ReqlyApp/App.swift" \
        >"$repo/linux/Sources/ReqlyApp/App.swift"
    grep -qF "static let version = \"$1\"" "$repo/linux/Sources/ReqlyApp/App.swift" ||
        bad "App.swift has no version line to change."
}
# The metainfo's releases, in a copy of it.
metainfo() {
    RELEASES=$1 perl -0777 -pe 's{<releases\s*/>|<releases>.*?</releases>}{<releases>$ENV{RELEASES}</releases>}s' \
        "$source/linux/packaging/net.reqly.Reqly.metainfo.xml" >"$repo/linux/packaging/net.reqly.Reqly.metainfo.xml"
}
keyring() {
    if [[ $1 == none ]]; then
        rm -f "$committed"
    else
        cp "$work/keys/$1.pgp" "$committed"
    fi
}
today=$(date -u +%F)
# A list of releases, from tag:draft:prerelease lines: in gh release list --json's shape, or
# GitHub's API's, in two pages.
ghList() {
    local file=$1 spec tag draft pre
    shift
    for spec in "$@"; do
        IFS=: read -r tag draft pre <<<"$spec"
        jq -n --arg tag "$tag" --argjson draft "$draft" --argjson pre "$pre" \
            '{tagName: $tag, isDraft: $draft, isPrerelease: $pre, name: $tag}'
    done | jq -s . >"$file"
}
apiList() {
    local file=$1 spec tag draft pre
    shift
    for spec in "$@"; do
        IFS=: read -r tag draft pre <<<"$spec"
        jq -n --arg tag "$tag" --argjson draft "$draft" --argjson pre "$pre" \
            '{tag_name: $tag, draft: $draft, prerelease: $pre, assets: []}'
    done >"$file.each"
    { jq -s '.[:2]' "$file.each"; jq -s '.[2:]' "$file.each"; } >"$file"
    rm "$file.each"
}
mac=(v1.0:false:false v1.0.1:false:false windows-v1.0.0-beta.1:false:true windows-v1.0.0-beta.2:false:true)
# A tag's commit is on main, as GitHub compares it, unless MAIN says otherwise.
version() {
    if [[ ${1:-} == tag ]]; then
        bash "$repo/linux/scripts/release-version.sh" "$@" --main "${MAIN:-identical}"
    else
        bash "$repo/linux/scripts/release-version.sh" "$@"
    fi
}
fpr=${reqly[1]}

# --- release-version.sh: what passes --------------------------------------------------------------

lists=$work/lists
mkdir -p "$lists"
ghList "$lists/mac.json" "${mac[@]}"
appVersion 1.0.0
metainfo "<release version=\"1.0.0\" date=\"$today\"><description><p>The first.</p></description></release>"
keyring reqly
: >"$work/output"
APT_SIGNING_FINGERPRINT=$fpr GITHUB_OUTPUT=$work/output passes "a release" \
    version tag linux-v1.0.0 --releases "$lists/mac.json"
expected="tag=linux-v1.0.0
version=1.0.0
debian=1.0.0-1
name=1.0.0
prerelease=false
previous=
stable=
keyring=linux/packaging/reqly-archive-keyring.pgp
throwaway=false
draft=true"
[[ $said == "$expected" ]] || bad "A release: it said $said"
[[ $(<"$work/output") == "$expected" ]] || bad "A release: \$GITHUB_OUTPUT has $(<"$work/output")"
ok "a release, beside the Mac's and Windows' releases, says what the build needs, in \$GITHUB_OUTPUT too"

appVersion 1.0.0-beta.1
metainfo "<release version=\"1.0.0~beta.1\" date=\"$today\"/>"
APT_SIGNING_FINGERPRINT=$fpr passes "a beta" version tag linux-v1.0.0-beta.1 --releases "$lists/mac.json"
[[ $said == *$'\ndebian=1.0.0~beta.1-1\nname=1.0.0-beta.1\nprerelease=true\nprevious=\nstable=\n'* ]] ||
    bad "A beta: it said $said"
ok "a beta: 1.0.0~beta.1-1, a prerelease, with the metainfo's 1.0.0~beta.1"

# The release after two betas, with GitHub's API's shape, in two pages; drafts never count, and
# a later beta's draft isn't a release to be above.
appVersion 1.0.0
metainfo "<release version=\"1.0.0\" date=\"$today\"/><release version=\"1.0.0~beta.2\" date=\"2026-12-01\"/>"
apiList "$lists/betas.json" "${mac[@]}" linux-v1.0.0-beta.1:false:true linux-v1.0.0-beta.2:false:true \
    linux-v1.0.0-beta.3:true:true linux-v2.0.0:true:false
APT_SIGNING_FINGERPRINT=$fpr passes "a release after betas" version tag linux-v1.0.0 --releases "$lists/betas.json"
[[ $said == *$'\nprevious=linux-v1.0.0-beta.2\nstable=\n'* ]] || bad "A release after betas: it said $said"
ok "a release after two betas, from GitHub's API in two pages: installed over the second, and no release before;" \
    "drafts don't count"

appVersion 1.0.0-beta.10
metainfo "<release version=\"1.0.0~beta.10\" date=\"$today\"/>"
ghList "$lists/nine.json" linux-v1.0.0-beta.2:false:true linux-v1.0.0-beta.9:false:true
APT_SIGNING_FINGERPRINT=$fpr passes "beta 10" version tag linux-v1.0.0-beta.10 --releases "$lists/nine.json"
[[ $said == *$'\nprevious=linux-v1.0.0-beta.9\nstable=\n'* ]] || bad "Beta 10: it said $said"
ok "beta 10 is above beta 9, by dpkg's order"

appVersion 1.1.0
metainfo "<!-- <release version=\"9.9.9\" date=\"$today\"/> -->
    <release version=\"1.1.0\" date=\"$(date -u -d yesterday +%F)\"/>"
ghList "$lists/many.json" "${mac[@]}" linux-v1.0.0:false:false linux-v1.0.1:false:false \
    linux-v1.1.0-beta.1:false:true linux-v1.0.2:false:false
APT_SIGNING_FINGERPRINT="  ${fpr,,}! " MAIN=behind passes "a release after several" \
    version tag linux-v1.1.0 --releases "$lists/many.json"
[[ $said == *$'\nprevious=linux-v1.1.0-beta.1\nstable=linux-v1.0.2\n'* ]] ||
    bad "A release after several: it said $said"
ok "1.1.0 over the newest below it, 1.1.0-beta.1, and over the newest release, 1.0.2, listed after the beta;" \
    "a fingerprint in small letters, with spaces and !; yesterday's date; a commented-out release; a tag on a" \
    "commit main has moved on from"
appVersion 1.1.0-beta.2
metainfo "<release version=\"1.1.0~beta.2\" date=\"$today\"/>"
APT_SIGNING_FINGERPRINT=$fpr passes "a beta after several" version tag linux-v1.1.0-beta.2 --releases "$lists/many.json"
[[ $said == *$'\nprevious=linux-v1.1.0-beta.1\nstable=\n'* ]] || bad "A beta after several: it said $said"
ok "a beta after a beta: installed over that beta alone"

appVersion 1.0.0
metainfo "<release version=\"1.0.0\" date=\"$(date -u -d tomorrow +%F)\"/>"
for case in "month:${month[1]}" "throwaway:${throwaway[2]}"; do
    keyring "${case%%:*}"
    APT_SIGNING_FINGERPRINT=${case#*:} passes "keyring ${case%%:*}" version tag linux-v1.0.0 \
        --releases "$lists/mac.json"
done
ok "a subkey that ends in 30 days, the second subkey of a keyring that revoked the first, and tomorrow's date," \
    "as somewhere it's today"
# A subkey or a main key that ends within a year, with no subkey that ends later, is a warning:
# every computer that installs the package stops reading apt.reqly.net then. So is one with a subkey
# that ends later, as apt.reqly.net is still signed with the one that ends.
for case in "fortnight:subkey:has no subkey that ends later" "month:subkey:has no subkey that ends later" \
    "half-year:subkey:has no subkey that ends later" "main-year:main key:the main key ends on" \
    "half-year-later:subkey:has a subkey that ends later" "reqly::"; do
    IFS=: read -r name what text <<<"$case"
    keyring "$name"
    mapfile -t keys < <(fingerprints "$committed")
    GITHUB_ACTIONS=true APT_SIGNING_FINGERPRINT=${keys[1]} passes "keyring $name" version tag linux-v1.0.0 \
        --releases "$lists/mac.json"
    if [[ -n $text ]]; then
        grep -q "^::warning::In linux/packaging/reqly-archive-keyring.pgp, .*$text" <<<"$said" &&
            grep -q "^release-version.sh: warning: .*$text" <<<"$told" ||
            bad "keyring $name: it didn't warn that the $what ends within a year: $said $told"
    elif grep -q warning <<<"$said$told"; then
        bad "keyring $name: it warned: $said $told"
    fi
done
ok "a warning when the subkey, in 15 days, 30 or 200, or the main key, in 200, ends within a year with no subkey" \
    "that ends later, or with one, and none with no end"
# With a later subkey, the warning names it, and says to switch the secrets and the variable to it;
# within 30 days, it says the day linux-apt.yml stops signing with the one that ends, which the
# release must be published before, and not before then, and to switch first only once a published
# release carries the later one, as computers that have only the one that ends can't read what the
# later one signs. With no later subkey, there's nothing to switch to.
keyring twenty-later
mapfile -t keys < <(fingerprints "$committed")
GITHUB_ACTIONS=true APT_SIGNING_FINGERPRINT=${keys[1]} passes "keyring twenty-later" version tag linux-v1.0.0 \
    --releases "$lists/mac.json"
for text in "the keyring has a subkey that ends later, ${keys[2]}. Once a release, not only a beta, has carried" \
    "switch APT_SIGNING_KEY, APT_SIGNING_PASSPHRASE and APT_SIGNING_FINGERPRINT to it, and run linux-apt.yml by hand" \
    "ends on $(date -u -d '+20 days' +%F), so linux-apt.yml stops signing with it from $(date -u -d '+6 days' +%F)" \
    "Publish this release before then, so it's signed with the subkey computers trust now." \
    "Switch to the next subkey first only if a published release, not only a beta, carries it already"; do
    grep '^::warning::' <<<"$said" | grep -qF -- "$text" && grep -qF -- "$text" <<<"$told" ||
        bad "keyring twenty-later: it didn't say: $text. It said: $said $told"
done
! grep -qF 'or switch to the next subkey first' <<<"$said$told" || bad "keyring twenty-later: it said $told"
keyring fortnight
mapfile -t keys < <(fingerprints "$committed")
APT_SIGNING_FINGERPRINT=${keys[1]} passes "keyring fortnight" version tag linux-v1.0.0 --releases "$lists/mac.json"
grep -qF "Publish this release before then, so it's signed with the subkey computers trust now." <<<"$told" ||
    bad "keyring fortnight: it didn't say to publish the release before linux-apt.yml stops: $told"
! grep -qiF 'switch to the next subkey' <<<"$told" || bad "keyring fortnight: it said to switch to a subkey: $told"
# When the main key ends first, every subkey ends with it, so it says to extend the main key's end,
# and never to switch: not with a signing subkey that never ends and no other, nor with one that
# ends after the main key and a later one beside it.
for name in main-month main-month-later; do
    keyring "$name"
    mapfile -t keys < <(fingerprints "$committed")
    APT_SIGNING_FINGERPRINT=${keys[1]} passes "keyring $name" version tag linux-v1.0.0 --releases "$lists/mac.json"
    for text in "the main key ends on $(date -u -d '+20 days' +%F), and the subkey ${keys[1]} with it, so" \
        "linux-apt.yml stops signing with it from $(date -u -d '+6 days' +%F), 14 days before." \
        "Publish this release before then, so it's signed with the subkey computers trust now." \
        "Switching to another subkey can't help, as every subkey ends with the main key: extend the main key's end"; do
        grep -qF -- "$text" <<<"$told" || bad "keyring $name: it didn't say: $text. It said: $told"
    done
    ! grep -qiF 'switch to the next subkey' <<<"$told" || bad "keyring $name: it said to switch to a subkey: $told"
done
keyring half-year-later
mapfile -t keys < <(fingerprints "$committed")
APT_SIGNING_FINGERPRINT=${keys[1]} passes "keyring half-year-later" version tag linux-v1.0.0 \
    --releases "$lists/mac.json"
! grep -qF 'stops signing with it' <<<"$told" || bad "keyring half-year-later: it said $told"
ok "a subkey that ends in 20 days, with one that ends later: a warning that names the later one, to switch to it," \
    "and the day linux-apt.yml stops signing with the one that ends, which it doesn't say 200 days ahead, and to" \
    "switch first only once a published release carries the later one, which it doesn't say with none, nor when" \
    "the main key ends first, in 20 days, where it says to extend the main key's end"

# --- release-version.sh: what a tag stops on --------------------------------------------------------

appVersion 1.0.0
metainfo "<release version=\"1.0.0\" date=\"$today\"/>"
keyring reqly
export APT_SIGNING_FINGERPRINT=$fpr
for tag in linux-v1.0 linux-v01.0.0 linux-v1.0.0-rc.1 linux-v1.0.0-beta.0 linux-v1.0.0-beta.01 linux-v1.0.0-beta \
    v1.0.0 linux-v1.0.0.1 'linux-v1.0.0 ' linux-v1.0.0-beta.1-1 ''; do
    refuses "the tag '$tag'" "isn't a Linux release's tag" version tag "$tag" --releases "$lists/mac.json"
done
refuses "a tag that isn't App.version" "but App.version is 1.0.0" version tag linux-v1.0.1 --releases "$lists/mac.json"
appVersion 1.0.0-beta.1
refuses "a release's tag on a beta's App.version" "but App.version is 1.0.0-beta.1" \
    version tag linux-v1.0.0 --releases "$lists/mac.json"
sed '/static let version/d' "$source/linux/Sources/ReqlyApp/App.swift" >"$repo/linux/Sources/ReqlyApp/App.swift"
refuses "App.swift without a version" "doesn't have one static let version" \
    version tag linux-v1.0.0 --releases "$lists/mac.json"

appVersion 1.0.0
metainfo ""
refuses "a metainfo with no release" "The metainfo has no release" version tag linux-v1.0.0 --releases "$lists/mac.json"
metainfo "<release version=\"0.9.0\" date=\"$today\"/><release version=\"1.0.0\" date=\"$today\"/>"
refuses "a metainfo whose newest is another" "newest release is 0.9.0, not 1.0.0" \
    version tag linux-v1.0.0 --releases "$lists/mac.json"
appVersion 1.0.0-beta.1
metainfo "<release version=\"1.0.0-beta.1\" date=\"$today\"/>"
refuses "a beta named with a -" "A beta's has a ~ for its -" \
    version tag linux-v1.0.0-beta.1 --releases "$lists/mac.json"
appVersion 1.0.0
for date in none 2027-13-45 27-01-01 "$(date -u -d '+3 days' +%F)"; do
    if [[ $date == none ]]; then
        metainfo '<release version="1.0.0"/>'
    else
        metainfo "<release version=\"1.0.0\" date=\"$date\"/>"
    fi
    text="has no date"
    [[ $date != 20??-??-?? || $date == 2027-13-45 ]] || text="after today"
    refuses "a metainfo release dated $date" "$text" version tag linux-v1.0.0 --releases "$lists/mac.json"
done

metainfo "<release version=\"1.0.0\" date=\"$today\"/>"
ghList "$lists/there.json" "${mac[@]}" linux-v1.0.0:false:false
refuses "a release that's there" "There's a release for linux-v1.0.0 already" \
    version tag linux-v1.0.0 --releases "$lists/there.json"
apiList "$lists/draft.json" "${mac[@]}" linux-v1.0.0:true:false
refuses "a draft that's there" "There's a draft release for linux-v1.0.0 already" \
    version tag linux-v1.0.0 --releases "$lists/draft.json"
appVersion 1.0.0-beta.1
metainfo "<release version=\"1.0.0~beta.1\" date=\"$today\"/>"
ghList "$lists/above.json" "${mac[@]}" linux-v1.0.0:false:false
refuses "a beta below a release" "isn't above every published Linux release's version" \
    version tag linux-v1.0.0-beta.1 --releases "$lists/above.json"
appVersion 1.0.0-beta.2
metainfo "<release version=\"1.0.0~beta.2\" date=\"$today\"/>"
ghList "$lists/ten.json" linux-v1.0.0-beta.10:false:true
refuses "beta 2 below beta 10" "1.0.0~beta.2-1 isn't above every published" \
    version tag linux-v1.0.0-beta.2 --releases "$lists/ten.json"
appVersion 1.0.0
metainfo "<release version=\"1.0.0\" date=\"$today\"/>"
ghList "$lists/later.json" linux-v1.0.1:false:false linux-v2.0.0-beta.1:false:true
refuses "a release below two" "linux-v1.0.1 linux-v2.0.0-beta.1." \
    version tag linux-v1.0.0 --releases "$lists/later.json"
ghList "$lists/odd.json" linux-v1.0:false:false
refuses "a published release with an odd tag" "The published release linux-v1.0 isn't named" \
    version tag linux-v1.0.0 --releases "$lists/odd.json"
# A published release GitHub calls a prerelease, or a beta it doesn't, as apt-repository.sh refuses;
# a draft's flag doesn't count.
ghList "$lists/flag-release.json" linux-v0.9.0:false:true
refuses "a published release GitHub calls a prerelease" \
    "GitHub calls the published release linux-v0.9.0 a prerelease, but its tag isn't a beta's" \
    version tag linux-v1.0.0 --releases "$lists/flag-release.json"
grep -qF 'gh release edit linux-v0.9.0 --prerelease=false --latest=false' <<<"$said" ||
    bad "It didn't say how to make it a release: $said"
apiList "$lists/flag-beta.json" "${mac[@]}" linux-v0.9.0-beta.1:false:false
refuses "a published beta GitHub doesn't call a prerelease" \
    "The published release linux-v0.9.0-beta.1 is a beta, but GitHub doesn't call it a prerelease" \
    version tag linux-v1.0.0 --releases "$lists/flag-beta.json"
grep -qF 'gh release edit linux-v0.9.0-beta.1 --prerelease --latest=false' <<<"$said" ||
    bad "It didn't say how to make it a prerelease: $said"
ghList "$lists/flag-draft.json" linux-v0.9.0-beta.1:true:false linux-v0.9.0:true:true
passes "drafts with either flag" version tag linux-v1.0.0 --releases "$lists/flag-draft.json"
ok "drafts with either flag don't count"
# A tag whose commit isn't on main, as GitHub compares it.
for comparison in ahead diverged; do
    MAIN=$comparison refuses "a tag $comparison of main" "isn't on main: its commit is $comparison of main" \
        version tag linux-v1.0.0 --releases "$lists/mac.json"
done
MAIN=unknown refuses "a comparison GitHub doesn't make" "--main is unknown" \
    version tag linux-v1.0.0 --releases "$lists/mac.json"
refuses "a tag without --main" "release-version.sh tag <tag>" bash "$repo/linux/scripts/release-version.sh" \
    tag linux-v1.0.0 --releases "$lists/mac.json"
refuses "a run by hand with --main" "release-version.sh tag <tag>" bash "$repo/linux/scripts/release-version.sh" \
    rehearsal 7 --releases "$lists/mac.json" --main identical
printf '{"tag_name": "linux-v0.9.0"}\n' >"$lists/object.json"
: >"$lists/empty.json"
printf '[{"tagName": "linux-v0.9.0"}]\n' >"$lists/fields.json"
refuses "a list that's an object" "isn't a list of releases" version tag linux-v1.0.0 --releases "$lists/object.json"
refuses "an empty file" "isn't a list of releases" version tag linux-v1.0.0 --releases "$lists/empty.json"
refuses "a missing file" "isn't a list of releases" version tag linux-v1.0.0 --releases "$lists/missing.json"
refuses "a release without its fields" "without its tag, or whether it's a draft" \
    version tag linux-v1.0.0 --releases "$lists/fields.json"

for case in \
    ":reqly:no APT_SIGNING_FINGERPRINT variable" \
    "${fpr:1}:reqly:isn't a subkey's whole fingerprint" \
    "${fpr}0:reqly:isn't a subkey's whole fingerprint" \
    "$fpr:none:isn't committed" \
    "$fpr:garbage:isn't a keyring of one key" \
    "$fpr:two:isn't a keyring of one key" \
    "${reqly[0]}:reqly:hasn't the subkey ${reqly[0]}" \
    "${other[1]}:reqly:hasn't the subkey ${other[1]}" \
    "${throwaway[1]}:throwaway:has been revoked or has ended" \
    "${encrypt[1]}:encrypt:can't sign" \
    "${expired[1]}:expired:has been revoked or has ended" \
    "${soon[1]}:soon:ends within 14 days" \
    "${mainSoon[1]}:main-soon:ends within 14 days" \
    "${gone[1]}:gone:the main key has been revoked"; do
    IFS=: read -r subkey file text <<<"$case"
    keyring "$file"
    APT_SIGNING_FINGERPRINT=$subkey refuses "the keyring $file with the subkey ${subkey:-none}" "$text" \
        version tag linux-v1.0.0 --releases "$lists/mac.json"
done
keyring reqly
refuses "no arguments" "release-version.sh tag <tag>" version
refuses "a third mode" "release-version.sh tag <tag>" version release linux-v1.0.0 --releases "$lists/mac.json"

# --- release-version.sh: a run by hand --------------------------------------------------------------

appVersion 1.0.0-dev
metainfo ""
keyring none
ghList "$lists/none.json"
unset APT_SIGNING_FINGERPRINT
GITHUB_ACTIONS=true GITHUB_OUTPUT=$work/hand passes "a run by hand before the key" \
    version rehearsal 7 --releases "$lists/none.json"
grep -q '^::notice::.*throwaway key' <<<"$said" || bad "A run by hand: it didn't say it uses a throwaway key: $said"
grep -q "^::warning::A tag linux-v1.0.0-dev would stop here: .*no APT_SIGNING_FINGERPRINT" <<<"$said" ||
    bad "A run by hand: it didn't warn of the missing variable: $said"
[[ $(<"$work/hand") == "tag=linux-v1.0.0-dev
version=1.0.0-dev
debian=1.0.0~~ci7-1
name=1.0.0-ci7
prerelease=true
previous=
stable=
keyring=
throwaway=true
draft=false" ]] || bad "A run by hand: \$GITHUB_OUTPUT has $(<"$work/hand")"
grep -qF 'would stop on 3 of its checks' <<<"$told" || bad "A run by hand: it said $told"
ok "a run by hand before the key: CI's version, a throwaway key, no draft, and the 3 checks a tag would stop on," \
    "as warnings"

appVersion 1.1.0
metainfo "<release version=\"1.1.0\" date=\"$today\"/>"
keyring reqly
ghList "$lists/one.json" "${mac[@]}" linux-v1.0.0:false:false
APT_SIGNING_FINGERPRINT=$fpr passes "a run by hand with the key" version rehearsal 42 --releases "$lists/one.json"
[[ $said == *$'\ndebian=1.1.0~~ci42-1\nname=1.1.0-ci42\nprerelease=false\nprevious=linux-v1.0.0\nstable=\n'* &&
    $said == *$'\nkeyring=linux/packaging/reqly-archive-keyring.pgp\nthrowaway=false\ndraft=false' ]] ||
    bad "A run by hand with the key: it said $said"
grep -qF 'would stop on 0 of its checks' <<<"$told" || bad "A run by hand with the key: it said $told"
ok "a run by hand with the key: Reqly's keyring, installed over 1.0.0, nothing a tag would stop on"

appVersion 1.0.0-dev
ghList "$lists/beta.json" linux-v1.0.0-beta.1:false:true
keyring none
APT_SIGNING_FINGERPRINT=$fpr passes "a run by hand below a beta" version rehearsal 42 --releases "$lists/beta.json"
[[ $said == *$'\nprevious=\nstable=\nkeyring=\nthrowaway=true\n'* ]] || bad "A run by hand below a beta: it said $said"
grep -qF "isn't committed" <<<"$told" || bad "A run by hand below a beta: it said $told"
ok "a run by hand whose version, 1.0.0~~ci42-1, is below the beta's: nothing to install it over, and no keyring," \
    "so a throwaway key's"
appVersion dev
refuses "a run by hand of no version" "doesn't start with a version's three numbers" \
    version rehearsal 7 --releases "$lists/none.json"
appVersion 1.0.0
for run in 0 seven -1; do
    refuses "a run numbered $run" "isn't a run's number" version rehearsal "$run" --releases "$lists/none.json"
done

# --- release-draft.sh, with a stand-in for gh -------------------------------------------------------

# A stand-in for gh: it keeps each call's arguments, a line each, in $GH_STAND_IN/calls, and answers
# from $GH_STAND_IN's files: api <path> from api/<path with each / as _>, through --jq's filter when
# it's given, or with its .error as an error, or GitHub's 404; release view <tag> from release-<tag>,
# or its .error, or gh's "release not
# found"; release download <tag> by copying the files in download-<tag> that a --pattern matches
# into its --dir, or with "release not found"; and release create, whose files must be there, by
# keeping its arguments in create.
mkdir -p "$work/bin"
cat >"$work/bin/gh" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >>"$GH_STAND_IN/calls"
if [[ $1 == api ]]; then
    shift
    [[ $1 != --paginate ]] || shift
    file=$GH_STAND_IN/api/${1//\//_} filter=
    [[ ${2:-} != --jq ]] || filter=$3
    if [[ -f $file && -n $filter ]]; then
        jq -r "$filter" "$file"
    elif [[ -f $file ]]; then
        cat "$file"
    elif [[ -f $file.error ]]; then
        cat "$file.error" >&2
        exit 1
    else
        echo 'gh: Not Found (HTTP 404)' >&2
        exit 1
    fi
elif [[ $1 == release && $2 == view ]]; then
    if [[ -f $GH_STAND_IN/release-$3 ]]; then
        cat "$GH_STAND_IN/release-$3"
    elif [[ -f $GH_STAND_IN/release-$3.error ]]; then
        cat "$GH_STAND_IN/release-$3.error" >&2
        exit 1
    else
        echo 'release not found' >&2
        exit 1
    fi
elif [[ $1 == release && $2 == download ]]; then
    from=$GH_STAND_IN/download-$3 dir=. patterns=()
    shift 3
    while [[ $# -gt 0 ]]; do
        case $1 in
            --dir) dir=$2 ;;
            --pattern) patterns+=("$2") ;;
            *) echo "The stand-in for gh doesn't know: release download $1" >&2; exit 1 ;;
        esac
        shift 2
    done
    [[ -d $from ]] || { echo 'release not found' >&2; exit 1; }
    for file in "$from"/*; do
        for pattern in "${patterns[@]}"; do
            # shellcheck disable=SC2053
            if [[ ${file##*/} == $pattern ]]; then
                cp "$file" "$dir/"
                break
            fi
        done
    done
elif [[ $1 == release && $2 == create ]]; then
    for argument in "$@"; do
        [[ $argument != *.deb && $argument != SHA256SUMS ]] || [[ -f $argument ]] ||
            { echo "no $argument" >&2; exit 1; }
    done
    printf '%s\n' "$@" >"$GH_STAND_IN/create"
else
    echo "The stand-in for gh doesn't know: $*" >&2
    exit 1
fi
EOF
chmod +x "$work/bin/gh"
standIn() {
    export GH_STAND_IN=$work/gh-$1
    rm -rf "$GH_STAND_IN"
    mkdir -p "$GH_STAND_IN/api"
    : >"$GH_STAND_IN/calls"
}
# Times and sums as package.sh writes them beside a keyring: an older keyring's, a newer one's, one
# of other bytes but the older one's time, and one older still.
sumOf() { printf '%s' "$1" | sha256sum | cut -d ' ' -f 1; }
stampOld="1600000000 $(sumOf old)" stampNew="1700000000 $(sumOf new)"
stampSame="1600000000 $(sumOf same)" stampOlder="1500000000 $(sumOf older)"
# A stand-in for a package: its control fields, and the time and sum beside its keyring, the old
# keyring's unless another is given, or none.
fakeDeb() {
    local version=$1 arch=$2 out=$3 stamp=${4:-$stampOld} root=$work/deb-root
    rm -rf "$root"
    mkdir -p "$root/DEBIAN" "$root/usr/share/reqly"
    printf 'Package: reqly\nVersion: %s\nArchitecture: %s\nMaintainer: Reqly CI <ci@reqly.invalid>\n' \
        "$version" "$arch" >"$root/DEBIAN/control"
    printf 'Description: A stand-in for Reqly\n Made by check-release-scripts.sh.\n' >>"$root/DEBIAN/control"
    [[ $stamp == none ]] || printf '%s\n' "$stamp" >"$root/usr/share/reqly/reqly-archive-keyring.time"
    dpkg-deb --root-owner-group -Zxz -b "$root" "$out" >/dev/null
}
draftFolder() {
    local name=$1 debian=$2 stamp=${3:-} folder=$work/draft-$1
    rm -rf "$folder"
    mkdir -p "$folder"
    fakeDeb "$debian" amd64 "$folder/reqly-$name-amd64.deb" "$stamp"
    fakeDeb "$debian" arm64 "$folder/reqly-$name-arm64.deb" "$stamp"
    echo "$folder"
}
# A published release's files, as gh release download gives them.
releaseFiles() {
    local tag=$1 debian=$2 stamp=$3 name=${1#linux-v} dir=$GH_STAND_IN/download-$1
    mkdir -p "$dir"
    fakeDeb "$debian" amd64 "$dir/reqly-$name-amd64.deb" "$stamp"
    fakeDeb "$debian" arm64 "$dir/reqly-$name-arm64.deb" "$stamp"
    (cd "$dir" && sha256sum reqly-*.deb >SHA256SUMS)
}
draft() { PATH=$work/bin:$PATH bash "$repo/linux/scripts/release-draft.sh" "$@"; }
export GH_REPO=parsamlm/reqly
# The commit the run built, and the one a tag names, as GitHub's API says it.
commitOf() { printf '%s' "$1" | sha1sum | cut -d ' ' -f 1; }
export GITHUB_SHA
GITHUB_SHA=$(commitOf built)
tagged() {
    jq -n --arg sha "$2" '{sha: $sha, commit: {message: "A stand-in"}}' \
        >"$GH_STAND_IN/api/repos_parsamlm_reqly_commits_refs_tags_$1"
}

standIn draft
tagged linux-v1.0.0 "$GITHUB_SHA"
folder=$(draftFolder 1.0.0 1.0.0-1)
TAG=linux-v1.0.0 VERSION=1.0.0 DEBIAN=1.0.0-1 PREVIOUS= PRERELEASE=false passes "a release's draft" draft "$folder"
[[ $(<"$GH_STAND_IN/create") == "release
create
linux-v1.0.0
--draft
--latest=false
--verify-tag
--title
Reqly for Linux 1.0.0
--generate-notes
reqly-1.0.0-amd64.deb
reqly-1.0.0-arm64.deb
SHA256SUMS" ]] || bad "A release's draft: gh was asked $(<"$GH_STAND_IN/create")"
(cd "$folder" && sha256sum --quiet -c SHA256SUMS) || bad "A release's draft: SHA256SUMS doesn't match."
[[ $(cut -d ' ' -f 3 "$folder/SHA256SUMS" | tr '\n' ' ') == "reqly-1.0.0-amd64.deb reqly-1.0.0-arm64.deb " ]] ||
    bad "A release's draft: SHA256SUMS names $(cut -d ' ' -f 3 "$folder/SHA256SUMS")"
grep -qx 'release view linux-v1.0.0 --json tagName,isDraft' "$GH_STAND_IN/calls" ||
    bad "A release's draft: it didn't look for the release first: $(<"$GH_STAND_IN/calls")"
asked='api repos/parsamlm/reqly/commits/refs/tags/linux-v1.0.0 --jq .sha'
[[ $(tail -n 2 "$GH_STAND_IN/calls" | head -n 1) == "$asked" ]] ||
    bad "A release's draft: it didn't look for the tag's commit just before it drafted: $(<"$GH_STAND_IN/calls")"
ok "a release's draft: SHA256SUMS, never the latest, the tag GitHub has, on the commit the run built, with GitHub's" \
    "notes"

# A run for a tag that has moved since it started, or one re-run after the move, which GitHub runs
# with the commit it started with: its packages aren't the tag's.
export TAG=linux-v1.0.0 VERSION=1.0.0 DEBIAN=1.0.0-1 PREVIOUS= PRERELEASE=false
standIn moved
tagged linux-v1.0.0 "$(commitOf moved)"
folder=$(draftFolder 1.0.0 1.0.0-1)
refuses "a draft whose tag has moved since the run started" \
    "The tag linux-v1.0.0 names $(commitOf moved) now, but this run built $GITHUB_SHA: the tag has moved" \
    draft "$folder"
[[ ! -f $GH_STAND_IN/create ]] || bad "release-draft.sh drafted a release for a tag that has moved."
standIn unnamed
folder=$(draftFolder 1.0.0 1.0.0-1)
refuses "a draft whose tag gh can't find" "gh couldn't say which commit linux-v1.0.0 names" draft "$folder"
folder=$(draftFolder 1.0.0 1.0.0-1)
GITHUB_SHA= refuses "a draft with no commit" "GITHUB_SHA isn't set" draft "$folder"
GITHUB_SHA=main refuses "a draft whose commit isn't one" "GITHUB_SHA is main, not a commit" draft "$folder"
[[ ! -f $GH_STAND_IN/create ]] || bad "release-draft.sh drafted a release for a tag gh can't find, or with no commit."
ok "a draft whose tag has moved since the run started, or whose commit gh can't say, is never made"
unset TAG VERSION DEBIAN PREVIOUS PRERELEASE

standIn beta
tagged linux-v1.0.0-beta.2 "$GITHUB_SHA"
releaseFiles linux-v1.0.0-beta.1 1.0.0~beta.1-1 "$stampOld"
folder=$(draftFolder 1.0.0-beta.2 1.0.0~beta.2-1)
TAG=linux-v1.0.0-beta.2 VERSION=1.0.0-beta.2 DEBIAN=1.0.0~beta.2-1 PREVIOUS=linux-v1.0.0-beta.1 PRERELEASE=true \
    passes "a beta's draft" draft "$folder"
expected="release create linux-v1.0.0-beta.2 --draft --latest=false --verify-tag --title Reqly for Linux 1.0.0-beta.2"
expected+=" --generate-notes --notes-start-tag linux-v1.0.0-beta.1 --prerelease reqly-1.0.0-beta.2-amd64.deb"
expected+=" reqly-1.0.0-beta.2-arm64.deb SHA256SUMS "
[[ $(tr '\n' ' ' <"$GH_STAND_IN/create") == "$expected" ]] ||
    bad "A beta's draft: gh was asked $(<"$GH_STAND_IN/create")"
grep -qx "release download linux-v1.0.0-beta.1 --dir .* --pattern SHA256SUMS --pattern reqly-1.0.0-beta.1-\*.deb" \
    "$GH_STAND_IN/calls" ||
    bad "A beta's draft: it didn't download the beta before's packages: $(<"$GH_STAND_IN/calls")"
ok "a beta's draft: a prerelease, with notes from the beta before, whose keyring its packages carry"

# The keyring the packages carry, against the release before's: newer passes; the same time with
# other bytes, or older, stops it, as linux-apt.yml would once it's published.
export TAG=linux-v1.0.1 VERSION=1.0.1 DEBIAN=1.0.1-1 PREVIOUS=linux-v1.0.0 PRERELEASE=false
for case in "$stampNew:" "$stampSame:but the same time, 2020-09-13 12:26:40" \
    "none:reqly-1.0.1-amd64.deb has no reqly-archive-keyring.time as postinst reads it" \
    "$stampOlder:but older: its time is 2017-07-14 02:40:00, and that one's 2020-09-13 12:26:40"; do
    stamp=${case%%:*} text=${case#*:}
    standIn keyring
    tagged linux-v1.0.1 "$GITHUB_SHA"
    releaseFiles linux-v1.0.0 1.0.0-1 "$stampOld"
    folder=$(draftFolder 1.0.1 1.0.1-1 "$stamp")
    if [[ -z $text ]]; then
        passes "a draft whose keyring is newer than the release before's" draft "$folder"
        [[ -f $GH_STAND_IN/create ]] || bad "A draft whose keyring is newer: nothing was drafted."
    else
        refuses "a draft whose keyring's time is ${stamp%% *}" "$text" draft "$folder"
        [[ ! -f $GH_STAND_IN/create ]] || bad "release-draft.sh drafted a release whose keyring it refused."
    fi
done
grep -qF "reqly-1.0.1-amd64.deb carries a keyring with other bytes than linux-v1.0.0's reqly-1.0.0-amd64.deb" \
    <<<"$said" || bad "It didn't name the packages: $said"
standIn keyring
releaseFiles linux-v1.0.0 1.0.0-1 "$stampOld"
fakeDeb 1.0.0-1 arm64 "$GH_STAND_IN/download-linux-v1.0.0/reqly-1.0.0-arm64.deb" "$stampNew"
folder=$(draftFolder 1.0.1 1.0.1-1 "$stampNew")
refuses "a release before whose package doesn't match its SHA256SUMS" \
    "linux-v1.0.0's reqly-1.0.0-arm64.deb doesn't match its SHA256SUMS" draft "$folder"
standIn keyring
refuses "a release before that gh can't download" "gh couldn't download linux-v1.0.0's packages" draft "$folder"
[[ ! -f $GH_STAND_IN/create ]] || bad "release-draft.sh drafted a release it refused."
ok "a draft's keyring: newer than the release before's passes; the same time with other bytes, older, or no" \
    "time stop it, as does a release before that doesn't match its SHA256SUMS, or can't be downloaded"
unset TAG VERSION DEBIAN PREVIOUS PRERELEASE

export TAG=linux-v1.0.0 VERSION=1.0.0 DEBIAN=1.0.0-1 PREVIOUS= PRERELEASE=false
standIn there
printf '{"tagName": "linux-v1.0.0", "isDraft": true}\n' >"$GH_STAND_IN/release-linux-v1.0.0"
folder=$(draftFolder 1.0.0 1.0.0-1)
refuses "a draft that's there" "There's a release for linux-v1.0.0 already" draft "$folder"
standIn broken
printf 'HTTP 502: Bad Gateway\n' >"$GH_STAND_IN/release-linux-v1.0.0.error"
refuses "gh failing otherwise" "gh couldn't say whether there's a release" draft "$folder"
standIn files
fakeDeb 1.0.1-1 arm64 "$folder/reqly-1.0.0-arm64.deb"
refuses "a .deb of another version" "says Package: reqly Version: 1.0.1-1" draft "$folder"
fakeDeb 1.0.0-1 amd64 "$folder/reqly-1.0.0-arm64.deb"
refuses "a .deb of the other architecture" "not reqly 1.0.0-1 for arm64" draft "$folder"
folder=$(draftFolder 1.0.0 1.0.0-1)
touch "$folder/notes.txt"
refuses "a file more" "should hold reqly-1.0.0-amd64.deb and reqly-1.0.0-arm64.deb alone" draft "$folder"
rm "$folder/notes.txt" "$folder/reqly-1.0.0-arm64.deb"
refuses "a file less" "should hold reqly-1.0.0-amd64.deb and reqly-1.0.0-arm64.deb alone" draft "$folder"
folder=$(draftFolder 1.0.0 1.0.0-1)
TAG=linux-v1.0.1 refuses "a tag of another version" "TAG is linux-v1.0.1, but VERSION is 1.0.0" draft "$folder"
TAG=linux-v1.0.0-beta.1 VERSION=1.0.0-beta.1 refuses "a beta not a prerelease" "but PRERELEASE is false" draft "$folder"
PRERELEASE=true refuses "a release as a prerelease" "but PRERELEASE is true" draft "$folder"
GH_REPO= refuses "no repository" "GH_REPO isn't set" draft "$folder"
[[ ! -f $GH_STAND_IN/create ]] || bad "release-draft.sh drafted a release it refused."
ok "release-draft.sh drafts nothing it refuses"
unset TAG VERSION DEBIAN PREVIOUS PRERELEASE

# --- apt-publish.sh: gate and release ---------------------------------------------------------------

publish() { PATH=$work/bin:$PATH bash "$repo/linux/scripts/apt-publish.sh" "$@"; }
for case in \
    "release:linux-v1.0.0::$fpr:go=true signing=real deploy=true" \
    "release:linux-v1.0.0-beta.1:true:$fpr:go=true signing=real deploy=true" \
    "release:linux-v1.0.0:::go=false signing=none deploy=false" \
    "workflow_dispatch::true::go=true signing=throwaway deploy=false" \
    "workflow_dispatch::false::go=false signing=none deploy=false" \
    "workflow_dispatch::true:$fpr:go=true signing=real deploy=false" \
    "workflow_dispatch::false:$fpr:go=true signing=real deploy=true"; do
    IFS=: read -r event tag dry variable expected <<<"$case"
    : >"$work/output"
    EVENT=$event TAG=$tag DRY_RUN=$dry APT_SIGNING_FINGERPRINT=$variable GITHUB_OUTPUT=$work/output \
        GITHUB_ACTIONS=true passes "gate for $case" publish gate
    [[ $(grep -v '^::' <<<"$said" | tr '\n' ' ') == "$expected " && $(tr '\n' ' ' <"$work/output") == "$expected " ]] ||
        bad "gate for $case: it said $said, and \$GITHUB_OUTPUT has $(<"$work/output")"
    case $expected in
        go=false*)
            grep -q '^::warning::No APT_SIGNING_FINGERPRINT variable' <<<"$said" || bad "gate for $case: $said" ;;
        *throwaway*) grep -q '^::notice::.*throwaway key' <<<"$said" || bad "gate for $case: $said" ;;
        *deploy=false) grep -q '^::notice::A dry run' <<<"$said" || bad "gate for $case: $said" ;;
    esac
done
ok "gate: a release signs and deploys; a dry run signs and keeps the tree, with a throwaway key before the" \
    "variable; without it, the rest stop, with a warning"
EVENT=release TAG=linux-v1.0 refuses "gate for an odd tag" "isn't a Linux release's tag" publish gate
EVENT=push refuses "gate for a push" "not release or workflow_dispatch" publish gate
EVENT=workflow_dispatch DRY_RUN= refuses "gate for a run by hand without dry-run" "DRY_RUN is not set" publish gate

export REPOSITORY=parsamlm/reqly
releasesOf() {
    local spec tag draft pre
    for spec in "$@"; do
        IFS=: read -r tag draft pre <<<"$spec"
        jq -n --arg tag "$tag" --argjson draft "$draft" --argjson pre "$pre" \
            '{tag_name: $tag, draft: $draft, prerelease: $pre}'
    done | jq -s . >"$GH_STAND_IN/api/repos_parsamlm_reqly_releases"
}
latest() {
    jq -n --arg tag "$1" '{tag_name: $tag, draft: false, prerelease: false}' \
        >"$GH_STAND_IN/api/repos_parsamlm_reqly_releases_latest"
}
published() {
    jq -n --arg tag "$1" --argjson draft "${2:-false}" '{tag_name: $tag, draft: $draft, prerelease: false}' \
        >"$GH_STAND_IN/api/repos_parsamlm_reqly_releases_tags_$1"
}
standIn release
releasesOf v1.0:false:false v1.2:false:false v1.10-beta.1:false:true v1.11:true:false v1.0.1:false:false \
    linux-v1.0.0:false:false windows-v1.0.0-beta.2:false:true
published linux-v1.0.0
latest v1.2
EVENT=release TAG=linux-v1.0.0 passes "release for a published release" publish release
[[ -z $said && $told == *"linux-v1.0.0 is published, and isn't the latest release, v1.2 is."* ]] ||
    bad "release: it said $said $told"
ok "release: a published Linux release that isn't the latest"
latest linux-v1.0.0
EVENT=release TAG=linux-v1.0.0 refuses "a release that's the latest" \
    "the latest again, then run this by hand: gh release edit v1.2 --repo parsamlm/reqly --latest" publish release
EVENT=workflow_dispatch refuses "a run by hand while a Linux release is the latest" \
    "The latest release is linux-v1.0.0, a Linux one" publish release
grep -qF 'gh release edit v1.2 --repo parsamlm/reqly --latest' <<<"$said" || bad "It didn't print the command: $said"
published linux-v1.0.1
EVENT=release TAG=linux-v1.0.1 refuses "a release while another Linux release is the latest" \
    "The latest release is linux-v1.0.0, a Linux one" publish release
grep -qF 'gh release edit v1.2 --repo parsamlm/reqly --latest' <<<"$said" || bad "It didn't print the command: $said"
rm "$GH_STAND_IN/api/repos_parsamlm_reqly_releases_tags_linux-v1.0.1"
latest v1.2
published linux-v1.0.0 true
EVENT=release TAG=linux-v1.0.0 refuses "a release that's a draft" "The release linux-v1.0.0 is a draft" publish release
rm "$GH_STAND_IN/api/repos_parsamlm_reqly_releases_tags_linux-v1.0.0"
EVENT=release TAG=linux-v1.0.0 refuses "a release that's gone" "There's no published release linux-v1.0.0" \
    publish release
EVENT=workflow_dispatch passes "release for a run by hand" publish release
[[ $told == *"the latest release is v1.2, not a Linux one."* ]] || bad "release by hand: it said $told"
rm "$GH_STAND_IN/api/repos_parsamlm_reqly_releases_latest"
EVENT=workflow_dispatch passes "release for a run by hand with no latest" publish release
[[ $told == *"the latest release is none"* ]] || bad "release by hand with no latest: it said $told"
printf 'gh: Server Error (HTTP 500)\n' >"$GH_STAND_IN/api/repos_parsamlm_reqly_releases_latest.error"
EVENT=workflow_dispatch refuses "gh failing otherwise" "gh couldn't say which release is the latest" publish release
ok "release: a run by hand when the latest is the Mac's, or there's none"
REPOSITORY='parsamlm/reqly; true' EVENT=workflow_dispatch refuses "an odd repository" "not a repository" publish release

# --- apt-publish.sh: key -------------------------------------------------------------------------

run=0
newRun() {
    run=$((run + 1))
    runWork=$work/run-$run
}
keyring reqly
export APT_SIGNING_FINGERPRINT=$fpr
newRun
APT_SIGNING_KEY=$(secretOf reqly "$passphrase" "$fpr!") APT_SIGNING_PASSPHRASE=$passphrase \
    passes "key" publish key --work "$runWork"
[[ $said == "keyring=linux/packaging/reqly-archive-keyring.pgp
fingerprint=$fpr" ]] || bad "key: it said $said"
[[ $(stat -c %a "$runWork") == 700 && $(stat -c %a "$runWork/passphrase") == 600 &&
    $(<"$runWork/passphrase") == "$passphrase" ]] ||
    bad "key: the folder or the passphrase's file isn't only its owner's."
ok "key: the subkey alone, in a folder only its owner can open, with its passphrase"
for case in \
    "the main key's secret part:holds the main key's secret part:reqly:$passphrase:" \
    "another key's subkey:isn't a subkey of the main key:other::" \
    "both subkeys' secret parts:holds other subkeys' secret parts too:double::${double[1]}" \
    "the other subkey's secret part:hasn't the secret part of the subkey ${double[1]}:double::${double[2]}!"; do
    IFS=: read -r what text name secretPassphrase subkeys <<<"$case"
    if [[ $what == "the main key's secret part" ]]; then
        secret=$(gpg --homedir "$work/keys/reqly" --batch --pinentry-mode loopback --passphrase "$passphrase" --armor \
            --export-secret-keys 2>/dev/null)
        gpgconf --homedir "$work/keys/reqly" --kill gpg-agent
    elif [[ $name == double && $subkeys == "${double[1]}" ]]; then
        secret=$(secretOf double '')
    else
        secret=$(secretOf "$name" "$secretPassphrase" ${subkeys:+"$subkeys"})
    fi
    keyring "$name"
    [[ $name != double ]] || export APT_SIGNING_FINGERPRINT=${double[1]}
    [[ $name != other ]] || keyring reqly
    newRun
    APT_SIGNING_KEY=$secret refuses "key with $what" "$text" publish key --work "$runWork"
done
keyring reqly
export APT_SIGNING_FINGERPRINT=$fpr
newRun
APT_SIGNING_KEY='not a key' refuses "key with something else" "gpg couldn't import APT_SIGNING_KEY" \
    publish key --work "$runWork"
newRun
refuses "key without the secret" "There's no APT_SIGNING_KEY secret" publish key --work "$runWork"
keyring none
newRun
APT_SIGNING_KEY=x refuses "key without the keyring" "isn't committed" publish key --work "$runWork"
keyring reqly
APT_SIGNING_KEY=x refuses "key in a folder that's there" "is there already" publish key --work "$runWork"

# --- apt-publish.sh: build ------------------------------------------------------------------------

# A key's time and sum, as package.sh writes them beside the keyring a package carries.
stampOf() {
    local newest
    newest=$(gpg --homedir "$work/read" --batch --list-packets "$1" 2>/dev/null | awk '
        /^:(public (sub )?key|signature) packet:/ {
            getline; if (match($0, /created [0-9]+/)) print substr($0, RSTART + 8, RLENGTH - 8) }' |
        sort -n | tail -n 1)
    echo "$newest $(sha256sum <"$1" | cut -d ' ' -f 1)"
}
# A release in a folder, as GitHub has it, with stand-in packages that carry the keyring given.
release() {
    local folder=$1 tag=$2 debian=$3 carried=$4 arch root=$work/deb-root
    local dir=$folder/$tag version=${2#linux-v}
    mkdir -p "$dir"
    for arch in amd64 arm64; do
        rm -rf "$root"
        mkdir -p "$root/DEBIAN" "$root/usr/share/reqly"
        cp "$carried" "$root/usr/share/reqly/reqly-archive-keyring.pgp"
        stampOf "$carried" >"$root/usr/share/reqly/reqly-archive-keyring.time"
        printf 'Package: reqly\nVersion: %s\nArchitecture: %s\nMaintainer: Reqly CI <ci@reqly.invalid>\n' \
            "$debian" "$arch" >"$root/DEBIAN/control"
        printf 'Description: A stand-in for Reqly\n Made by check-release-scripts.sh.\n' >>"$root/DEBIAN/control"
        dpkg-deb --root-owner-group -Zxz -b "$root" "$dir/reqly-$version-$arch.deb" >/dev/null
    done
    (cd "$dir" && sha256sum reqly-*.deb >SHA256SUMS)
}
releases=$work/releases
release "$releases" linux-v1.0.0-beta.1 1.0.0~beta.1-1 "$committed"
release "$releases" linux-v1.0.0 1.0.0-1 "$committed"
mkdir -p "$work/none"

newRun
APT_SIGNING_KEY=$(secretOf reqly "$passphrase" "$fpr!") APT_SIGNING_PASSPHRASE=$passphrase \
    passes "key for build" publish key --work "$runWork"
passes "build" publish build --work "$runWork" --keyring "$committed" --signing-key "$fpr" --folder "$releases" \
    --out "$runWork/tree"
tree=$runWork/tree
[[ $said == "tree=$tree" && -f $tree/.nojekyll && ! -s $tree/.nojekyll && $(<"$tree/CNAME") == apt.reqly.net ]] ||
    bad "build: it said $said, with $(ls -A "$tree")"
for suite in stable beta; do
    gpgv --keyring "$committed" "$tree/dists/$suite/InRelease" 2>/dev/null ||
        bad "build: $suite's InRelease isn't signed by the subkey."
done
versions=$(sed -n 's/^Version: //p' "$tree/dists/beta/main/binary-amd64/Packages" | tr '\n' ' ')
[[ $versions == "1.0.0-1 1.0.0~beta.1-1 " ]] ||
    bad "build: beta has $(sed -n 's/^Version: //p' "$tree/dists/beta/main/binary-amd64/Packages")"
# The subkey is gone once it has signed, and no agent keeps it.
gone() {
    local process
    [[ ! -e $1/gnupg && ! -e $1/passphrase ]] || bad "$2: the GnuPG folder or the passphrase is still there."
    for process in /proc/[0-9]*; do
        ! tr '\0' ' ' <"$process/cmdline" 2>/dev/null | grep -qE -- "$1/gnupg( |\$)" ||
            bad "$2: a process still runs with the GnuPG folder: $(tr '\0' ' ' <"$process/cmdline")"
    done
}
gone "$runWork" "build"
ok "build: signed with the subkey from APT_SIGNING_KEY, its passphrase from the file, with .nojekyll and CNAME," \
    "then deleted the subkey and its passphrase"

for case in "soon::within 14 days" "main-soon::within 14 days" "half-year:200:has no subkey that ends later" \
    "half-year-later:200:has a subkey that ends later" "twenty-later:20:has a subkey that ends later" "other::"; do
    IFS=: read -r name days text <<<"$case"
    keyring "$name"
    newRun
    mapfile -t keys < <(fingerprints "$committed")
    export APT_SIGNING_FINGERPRINT=${keys[1]}
    APT_SIGNING_KEY=$(secretOf "$name" '' "${keys[1]}!") passes "key for $name" publish key --work "$runWork"
    if [[ $name == *soon ]]; then
        refuses "build with a subkey that ends within 14 days ($name)" "$text" publish build --work "$runWork" \
            --keyring "$committed" --signing-key "${keys[1]}" --folder "$work/none" --out "$runWork/tree"
        [[ ! -e $runWork/tree ]] || bad "build with $name left a tree."
        gone "$runWork" "build that stopped ($name)"
    else
        passes "build with $name" publish build --work "$runWork" --keyring "$committed" --signing-key "${keys[1]}" \
            --folder "$work/none" --out "$runWork/tree"
        if [[ -n $text ]]; then
            warning="warning: The signing subkey ${keys[1]} ends on $(date -u -d "+$days days" +%F), and the keyring"
            grep -qF "$warning $text" <<<"$told" || bad "build with $name didn't warn: $told"
            if [[ $text == *"has a subkey"* ]]; then
                warning="ends later, ${keys[2]}, which this tree isn't signed with: Ubuntu's apt refuses what the"
                warning+=" signing subkey signed once it ends. Once a release, not only a beta, has carried it a few"
                warning+=" months, switch APT_SIGNING_KEY, APT_SIGNING_PASSPHRASE and APT_SIGNING_FINGERPRINT to it"
                grep -qF "$warning" <<<"$told" || bad "build with $name didn't say to switch: $told"
            fi
            ok "build warns when the subkey ends in $days days, and the keyring $text"
        else
            ! grep -q warning <<<"$told" || bad "build with $name warned: $told"
            ok "build doesn't warn when the subkey never ends"
        fi
    fi
done
keyring reqly
export APT_SIGNING_FINGERPRINT=$fpr
newRun
mkdir -p "$runWork"
refuses "build before key" "run key first" publish build --work "$runWork" --keyring "$committed" \
    --signing-key "$fpr" --folder "$work/none" --out "$runWork/tree"
GITHUB_ACTIONS=true refuses "build in GitHub Actions from a folder" "from --github alone" publish build \
    --work "$runWork" --keyring "$committed" --signing-key "$fpr" --folder "$work/none" --out "$runWork/tree"

# --- apt-publish.sh: previous, deploy and clean -----------------------------------------------------

pages=$work/pages/reqly-apt.git
git init --quiet --bare "$pages"
# The repository's own branch, which the deploys must leave as it is.
git -C "$work" init --quiet seed
git -C "$work/seed" -c user.name=Seed -c user.email=seed@reqly.invalid commit --quiet --allow-empty -m Seed
git -C "$work/seed" push --quiet "$pages" HEAD:refs/heads/main
mainBefore=$(git -C "$pages" rev-parse refs/heads/main)

passes "previous before the first publish" publish previous --from "$pages" --out "$work/previous-1"
[[ $said == "previous=" && ! -e $work/previous-1 ]] || bad "previous: it said $said"
grep -qF 'this is the first publish' <<<"$told" || bad "previous: it said $told"
ok "previous: no gh-pages yet, so nothing is served"
refuses "previous from nowhere" "git couldn't read" publish previous --from "$work/pages/missing.git" \
    --out "$work/previous-0"

newRun
APT_SIGNING_KEY=$(secretOf reqly "$passphrase" "$fpr!") APT_SIGNING_PASSPHRASE=$passphrase \
    passes "key for deploy" publish key --work "$runWork"
passes "build for deploy" publish build --work "$runWork" --keyring "$committed" --signing-key "$fpr" \
    --folder "$releases" --out "$runWork/tree"
passes "deploy" publish deploy --work "$runWork" --tree "$runWork/tree" --to "$pages" --message 'apt.reqly.net, first'
first=$(git -C "$pages" rev-parse refs/heads/gh-pages)
[[ $said == "commit=$first" && $(git -C "$pages" rev-list --count refs/heads/gh-pages) == 1 ]] ||
    bad "deploy: it said $said, and gh-pages has $(git -C "$pages" rev-list --count refs/heads/gh-pages) commits"
[[ $(git -C "$pages" log -1 --format=%s refs/heads/gh-pages) == 'apt.reqly.net, first' ]] || bad "deploy: its message."
[[ $(git -C "$pages" ls-tree -r --name-only refs/heads/gh-pages | sort) == \
    "$(cd "$runWork/tree" && find . -type f | sed 's|^\./||' | sort)" ]] || bad "deploy: gh-pages isn't the tree."
git -C "$pages" ls-tree --name-only refs/heads/gh-pages | grep -qx .nojekyll || bad "deploy: no .nojekyll"
[[ $(git -C "$pages" show refs/heads/gh-pages:CNAME) == apt.reqly.net ]] || bad "deploy: no CNAME"
[[ $(git -C "$pages" rev-parse refs/heads/main) == "$mainBefore" ]] || bad "deploy changed main."
[[ ! -e $runWork/pages.git ]] || bad "deploy left its repository."
ok "deploy: one commit on gh-pages, the tree with .nojekyll and CNAME, and main as it was"

passes "previous after the first publish" publish previous --from "$pages" --out "$work/previous-2"
[[ $said == "previous=$work/previous-2" && ! -e $work/previous-2/.git ]] || bad "previous: it said $said"
diff -r "$runWork/tree" "$work/previous-2" >/dev/null || bad "previous: the tree fetched isn't the one deployed."
ok "previous: the tree served, without git's folder"

release "$releases" linux-v1.0.1 1.0.1-1 "$committed"
passes "clean" publish clean --work "$runWork"
newRun
APT_SIGNING_KEY=$(secretOf reqly "$passphrase" "$fpr!") APT_SIGNING_PASSPHRASE=$passphrase \
    passes "key for the second deploy" publish key --work "$runWork"
passes "build for the second deploy" publish build --work "$runWork" --keyring "$committed" --signing-key "$fpr" \
    --folder "$releases" --previous "$work/previous-2" --out "$runWork/tree"
passes "the second deploy" publish deploy --work "$runWork" --tree "$runWork/tree" --to "$pages" \
    --message 'apt.reqly.net, second'
second=$(git -C "$pages" rev-parse refs/heads/gh-pages)
[[ $second != "$first" && $(git -C "$pages" rev-list --count refs/heads/gh-pages) == 1 ]] ||
    bad "The second deploy: gh-pages has $(git -C "$pages" rev-list --count refs/heads/gh-pages) commits"
git -C "$pages" show refs/heads/gh-pages:dists/stable/main/binary-amd64/Packages | grep -qx 'Version: 1.0.1-1' ||
    bad "The second deploy doesn't serve 1.0.1."
[[ $(git -C "$pages" rev-parse refs/heads/main) == "$mainBefore" ]] || bad "The second deploy changed main."
ok "deploy again: gh-pages is the new tree's one commit alone, with no history"

# 1.0.1 made a draft, to stop serving it: each suite's newest would go back from what's served,
# which build refuses, unless --allow-older lets it.
passes "previous after the second publish" publish previous --from "$pages" --out "$work/previous-3"
withdrawn=$work/withdrawn
mkdir -p "$withdrawn"
cp -a "$releases/linux-v1.0.0-beta.1" "$releases/linux-v1.0.0" "$withdrawn/"
passes "clean" publish clean --work "$runWork"
newRun
APT_SIGNING_KEY=$(secretOf reqly "$passphrase" "$fpr!") APT_SIGNING_PASSPHRASE=$passphrase \
    passes "key for a release made a draft" publish key --work "$runWork"
refuses "build with a release made a draft" "stable's newest for amd64 would go back from 1.0.1-1" publish build \
    --work "$runWork" --keyring "$committed" --signing-key "$fpr" --folder "$withdrawn" --previous "$work/previous-3" \
    --out "$runWork/tree"
grep -qF -- "--allow-older" <<<"$said" || bad "build with a release made a draft didn't say how to go on: $said"
passes "clean" publish clean --work "$runWork"
newRun
APT_SIGNING_KEY=$(secretOf reqly "$passphrase" "$fpr!") APT_SIGNING_PASSPHRASE=$passphrase \
    passes "key for a release made a draft" publish key --work "$runWork"
passes "build with a release made a draft, and --allow-older" publish build --work "$runWork" --keyring "$committed" \
    --signing-key "$fpr" --folder "$withdrawn" --previous "$work/previous-3" --allow-older --out "$runWork/tree"
grep -qF "warning: stable's newest for amd64 goes back from 1.0.1-1" <<<"$told" ||
    bad "build with --allow-older didn't warn: $told"
! grep -qx 'Version: 1.0.1-1' "$runWork/tree/dists/stable/main/binary-amd64/Packages" ||
    bad "build with --allow-older still serves 1.0.1."
ok "build: a suite's newest going back from what's served stops it, as when a release was made a draft," \
    "unless --allow-older lets it, with a warning"

cp -a "$runWork/tree" "$work/no-cname"
rm "$work/no-cname/CNAME"
refuses "deploy without CNAME" "no CNAME that says apt.reqly.net" publish deploy --work "$runWork" \
    --tree "$work/no-cname" --to "$pages" --message x
refuses "deploy of an empty folder" "isn't a tree apt-repository.sh built" publish deploy --work "$runWork" \
    --tree "$work/none" --to "$pages" --message x
git init --quiet --bare "$work/pages/reqly.git"
refuses "deploy to the app's repository" "isn't the apt repository's" publish deploy --work "$runWork" \
    --tree "$runWork/tree" --to "$work/pages/reqly.git" --message x
refuses "deploy to the app's repository on GitHub" "isn't the apt repository's" publish deploy --work "$runWork" \
    --tree "$runWork/tree" --to git@github.com:parsamlm/reqly.git --message x
refuses "deploy to GitHub without the deploy key" "There's no APT_DEPLOY_KEY secret" publish deploy \
    --work "$runWork" --tree "$runWork/tree" --to git@github.com:parsamlm/reqly-apt.git --message x
[[ -z $(git -C "$work/pages/reqly.git" for-each-ref) ]] || bad "A refused deploy pushed something."

# To GitHub's address, through a stand-in for ssh, which keeps what git gives it, with the deploy
# key's file and the known hosts it names, and fails, as nothing here reaches GitHub.
mkdir -p "$work/ssh-bin"
cat >"$work/ssh-bin/ssh" <<'EOF'
#!/bin/bash
[[ $* != *' -G '* && $1 != -G ]] || exit 0
printf '%s\n' "$*" >>"$SSH_STAND_IN/calls"
while [[ $# -gt 0 ]]; do
    case $1 in
        -i) cp "$2" "$SSH_STAND_IN/key"; stat -c %a "$2" >"$SSH_STAND_IN/key-mode"; shift ;;
        -o) [[ $2 != UserKnownHostsFile=* ]] || cp "${2#UserKnownHostsFile=}" "$SSH_STAND_IN/known_hosts"; shift ;;
    esac
    shift
done
echo 'ssh: the stand-in reaches nothing' >&2
exit 255
EOF
chmod +x "$work/ssh-bin/ssh"
export SSH_STAND_IN=$work/ssh
mkdir -p "$SSH_STAND_IN"
deployKey=$'-----BEGIN OPENSSH PRIVATE KEY-----\nc3RhbmQtaW4gZGVwbG95IGtleQ==\n-----END OPENSSH PRIVATE KEY-----'
APT_DEPLOY_KEY=$deployKey PATH=$work/ssh-bin:$PATH refuses "deploy to GitHub through the stand-in for ssh" \
    "git couldn't push to git@github.com:parsamlm/reqly-apt.git" publish deploy --work "$runWork" \
    --tree "$runWork/tree" --to git@github.com:parsamlm/reqly-apt.git --message x
! grep -qF 'c3RhbmQtaW4gZGVwbG95IGtleQ' <<<"$said" || bad "deploy printed the deploy key."
call=$(grep -F git-receive-pack "$SSH_STAND_IN/calls") ||
    bad "git didn't push through ssh: $(cat "$SSH_STAND_IN/calls")"
for option in "-i $runWork/deploy-key" "-o IdentitiesOnly=yes" "-o IdentityAgent=none" \
    "-o UserKnownHostsFile=$runWork/known_hosts" "-o GlobalKnownHostsFile=/dev/null" "-o StrictHostKeyChecking=yes" \
    "-o HostKeyAlgorithms=ssh-ed25519" "-o BatchMode=yes" "git@github.com git-receive-pack 'parsamlm/reqly-apt.git'"; do
    [[ $call == *"$option"* ]] || bad "deploy's ssh hasn't $option: $call"
done
[[ $(<"$SSH_STAND_IN/key") == "$deployKey" && $(<"$SSH_STAND_IN/key-mode") == 600 ]] ||
    bad "deploy's key file isn't the deploy key, only its owner's."
hostKey='github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl'
[[ $(<"$SSH_STAND_IN/known_hosts") == "$hostKey" ]] ||
    bad "deploy's known hosts are $(<"$SSH_STAND_IN/known_hosts")"
ok "deploy to GitHub: with the deploy key's file, only its owner's, and GitHub's own host key alone"

[[ -f $runWork/deploy-key ]] || bad "The deploy key's file went before clean."
passes "clean after a failed deploy" publish clean --work "$runWork"
[[ ! -e $runWork ]] || bad "clean left $runWork."
for process in /proc/[0-9]*; do
    ! tr '\0' ' ' <"$process/cmdline" 2>/dev/null | grep -qE -- "$runWork/gnupg( |\$)" ||
        bad "A process still runs with the run's GnuPG folder: $(tr '\0' ' ' <"$process/cmdline")"
done
passes "clean again" publish clean --work "$runWork"
ok "clean: the GnuPG folder, the passphrase and the deploy key's file are gone, with no gpg-agent left, and" \
    "clean again is fine"

# --- A release's run, step after step, as linux-apt.yml has them ------------------------------------

standIn whole
releasesOf v1.0.1:false:false linux-v1.0.0-beta.1:false:true linux-v1.0.0:false:false linux-v1.0.1:false:false
published linux-v1.0.1
latest v1.0.1
newRun
: >"$work/output"
secret=$(secretOf reqly "$passphrase" "$fpr!")
# Joined with &&, as set -e doesn't stop a list that's followed by ||.
export EVENT=release TAG=linux-v1.0.1 DRY_RUN=false
GITHUB_OUTPUT=$work/output publish gate >"$work/whole.log" 2>&1 &&
    GITHUB_OUTPUT=$work/output publish release >>"$work/whole.log" 2>&1 &&
    APT_SIGNING_KEY=$secret APT_SIGNING_PASSPHRASE=$passphrase GITHUB_OUTPUT=$work/output \
        publish key --work "$runWork" >>"$work/whole.log" 2>&1 &&
    GITHUB_OUTPUT=$work/output publish previous --from "$pages" --out "$runWork-previous" >>"$work/whole.log" 2>&1 &&
    GITHUB_OUTPUT=$work/output publish build --work "$runWork" --keyring "$committed" --signing-key "$fpr" \
        --folder "$releases" --previous "$runWork-previous" --out "$runWork-tree" >>"$work/whole.log" 2>&1 &&
    GITHUB_OUTPUT=$work/output publish deploy --work "$runWork" --tree "$runWork-tree" --to "$pages" \
        --message 'apt.reqly.net, for linux-v1.0.1' >>"$work/whole.log" 2>&1 &&
    GITHUB_OUTPUT=$work/output publish clean --work "$runWork" >>"$work/whole.log" 2>&1 ||
    bad "A release's run failed: $(cat "$work/whole.log")"
unset EVENT TAG DRY_RUN
[[ $(cut -d = -f 1 "$work/output" | tr '\n' ' ') == "go signing deploy keyring fingerprint previous tree commit " ]] ||
    bad "A release's run said $(cat "$work/output")"
! grep -qF -- "$passphrase" "$work/whole.log" || bad "A release's run printed the passphrase."
while read -r line; do
    [[ $line == -----* || -z $line ]] || ! grep -qF -- "$line" "$work/whole.log" ||
        bad "A release's run printed the secret."
done <<<"$secret"
[[ ! -e $runWork && $(git -C "$pages" log -1 --format=%s refs/heads/gh-pages) == 'apt.reqly.net, for linux-v1.0.1' ]] ||
    bad "A release's run didn't deploy, or left its folder."
ok "a release's run: gate, release, key, previous, build, deploy and clean, printing no secret"

echo "check-release-scripts.sh: $passed checks passed, in $(($(date +%s) - start)) seconds."
