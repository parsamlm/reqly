#!/bin/bash
# The steps of .github/workflows/linux-apt.yml, which publishes apt.reqly.net, Reqly for Linux's
# apt repository, from the published Linux releases, with apt-repository.sh:
#   linux/scripts/apt-publish.sh gate
#   linux/scripts/apt-publish.sh release
#   linux/scripts/apt-publish.sh key --work <folder> [--throwaway]
#   linux/scripts/apt-publish.sh previous --from <repository> --out <folder>
#   linux/scripts/apt-publish.sh build --work <folder> --keyring <file> --signing-key <fingerprint>
#       (--github <owner>/<repo> | --folder <folder>) [--previous <folder> [--allow-older]] --out <folder>
#   linux/scripts/apt-publish.sh deploy --work <folder> --tree <folder> --to <repository> --message <text>
#   linux/scripts/apt-publish.sh clean --work <folder>
# Each says what the next steps need, as name=value lines, which it also adds to $GITHUB_OUTPUT
# when that's set, and the rest on its standard error.
# gate says whether the run goes on, from EVENT, release or workflow_dispatch, TAG, the release's
# tag, which must be a Linux release's, DRY_RUN, true or false, and APT_SIGNING_FINGERPRINT, the
# repository's variable:
#   go         false when the run stops here, with a warning: until the variable is set,
#              apt.reqly.net isn't set up, so a release, or a run by hand that would deploy, stops
#              there, and a dry run goes on with a throwaway key
#   signing    real, for the subkey the variable names, or throwaway
#   deploy     true for a release, or a run by hand without dry-run
# release stops when TAG's release is a draft or isn't there, and for a release or a run by hand,
# when the latest release is a Linux one, this one or another. Then it prints the command that sets
# the Mac's newest release as the latest again: copies of Reqly for Mac read their updates from it.
# It asks GitHub with gh, for REPOSITORY, such as parsamlm/reqly.
# key makes <folder>, which only its owner can open, and in it the GnuPG folder gnupg, with the
# subkey that signs: APT_SIGNING_KEY, the subkey's secret part, armored, as gpg
# --export-secret-subkeys gives it, with APT_SIGNING_PASSPHRASE, its passphrase, in the file
# passphrase. That subkey must be APT_SIGNING_FINGERPRINT's, of the main key in
# linux/packaging/reqly-archive-keyring.pgp, the committed keyring, and the secret must hold no
# other secret part: never the main key's, which stays offline. With --throwaway, it makes a key
# there instead, shaped as Reqly's, and its keyring, keyring.pgp. It says:
#   keyring       the keyring the tree is built and checked with
#   fingerprint   the subkey that signs
# previous fetches the tree served now, the gh-pages branch of <repository>, into <folder>, for
# build's --previous, or says there's none yet, as before the first publish:
#   previous      <folder>, or nothing
# build runs apt-repository.sh build with <folder>'s GnuPG folder and passphrase. That stops if the
# subkey ends within 14 days, and warns when it ends within a year: to add the next subkey when the
# keyring has none that ends later, and otherwise to switch the secrets and the variable to that
# one. It also stops when a suite's newest version would go back from --previous's,
# unless --allow-older lets it, as when you've made that release a draft to stop serving it. Once
# that's done, whether it signed or stopped, build deletes the GnuPG folder and the passphrase, so
# the subkey is gone before the steps after it run. Then it adds what GitHub Pages needs:
# .nojekyll, so Pages serves every file as it is, and CNAME, apt.reqly.net. In GitHub Actions the
# releases come only from --github, so apt-repository.sh checks each .deb's attestation; --folder is
# for checks. It says:
#   tree          <out>
# deploy makes one commit of the tree, with no history, so old .debs never pile up in git, and
# force-pushes it to the gh-pages branch of <repository>, whose name must be reqly-apt, never the
# app's own. Then it checks that the branch is that commit. To an SSH address, such as
# git@github.com:parsamlm/reqly-apt.git, it pushes with APT_DEPLOY_KEY, a deploy key's private part,
# from a file in <folder>, and only to the host key GitHub publishes for github.com.
# clean stops <folder>'s gpg-agent and deletes <folder>, with the GnuPG folder and the passphrase,
# if build hasn't, and the deploy key's file. The workflow runs it however the job ends.
# It uses bash, coreutils, gpg, gpg-agent, jq and git, gh for release, ssh for deploy, and what
# apt-repository.sh uses for build.
set -euo pipefail

usage() {
    sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//' >&2
    exit 2
}
fail() {
    [[ ${GITHUB_ACTIONS:-} != true ]] || echo "::error::$*"
    echo "apt-publish.sh: $*" >&2
    exit 1
}
warn() {
    [[ ${GITHUB_ACTIONS:-} != true ]] || echo "::warning::$*"
    echo "apt-publish.sh: warning: $*" >&2
}
notice() {
    [[ ${GITHUB_ACTIONS:-} != true ]] || echo "::notice::$*"
    echo "apt-publish.sh: $*" >&2
}
need() {
    for tool in "$@"; do
        command -v "$tool" >/dev/null || fail "There's no $tool here."
    done
}
said=()
say() {
    said+=("$1=$2")
}

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
committed=linux/packaging/reqly-archive-keyring.pgp
number='(0|[1-9][0-9]*)'
releaseTag="^linux-v$number\\.$number\\.$number(-beta\\.[1-9][0-9]*)?\$"
# github.com's Ed25519 host key, as GitHub publishes it, in its documentation and its API's meta,
# whose fingerprint is SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU.
githubHostKey='github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl'
export GIT_TERMINAL_PROMPT=0

[[ $# -ge 1 ]] || usage
command=$1
shift
work= throwaway=false from= out= keyring= signing= github= folder= previous= allowOlder=false tree= to= message=
while [[ $# -gt 0 ]]; do
    case $1 in
        --throwaway) throwaway=true ;;
        --allow-older) allowOlder=true ;;
        --work | --from | --out | --keyring | --signing-key | --github | --folder | --previous | --tree | --to | \
            --message)
            [[ $# -ge 2 && -n $2 ]] || usage
            case $1 in
                --work) work=$2 ;;
                --from) from=$2 ;;
                --out) out=$2 ;;
                --keyring) keyring=$2 ;;
                --signing-key) signing=$2 ;;
                --github) github=$2 ;;
                --folder) folder=$2 ;;
                --previous) previous=$2 ;;
                --tree) tree=$2 ;;
                --to) to=$2 ;;
                --message) message=$2 ;;
            esac
            shift
            ;;
        *) usage ;;
    esac
    shift
done

# The Mac's newest release, which should be the latest, from every page of the list.
macCommand() {
    local newest
    newest=$(gh api --paginate "repos/$REPOSITORY/releases" 2>/dev/null | jq -r -s '.[][] |
        select((.draft | not) and (.prerelease | not)) | .tag_name | select(test("^v[0-9]"))' | sort -V | tail -n 1) ||
        newest=
    [[ -n $newest ]] || newest="v<the Mac's newest version>"
    printf 'gh release edit %s --repo %s --latest\n' "$newest" "$REPOSITORY"
}

case $command in
    gate)
        [[ $# -eq 0 ]] || usage
        event=${EVENT:-} tag=${TAG:-} dry=${DRY_RUN:-}
        case $event in
            release)
                [[ $tag =~ $releaseTag ]] ||
                    fail "$tag isn't a Linux release's tag, such as linux-v1.0.0, or linux-v1.0.0-beta.1 for a beta."
                dry=false
                ;;
            workflow_dispatch)
                [[ $dry == true || $dry == false ]] || fail "DRY_RUN is ${dry:-not set}, not true or false."
                ;;
            *) fail "EVENT is ${event:-not set}, not release or workflow_dispatch." ;;
        esac
        if [[ -n ${APT_SIGNING_FINGERPRINT:-} ]]; then
            say go true
            say signing real
            if [[ $dry == true ]]; then
                say deploy false
                notice "A dry run: it signs with the subkey ${APT_SIGNING_FINGERPRINT}, and keeps the tree with the" \
                    "run, deploying nothing."
            else
                say deploy true
            fi
        elif [[ $dry == true ]]; then
            say go true
            say signing throwaway
            say deploy false
            notice "No APT_SIGNING_FINGERPRINT variable, so Reqly's apt key isn't set up: this dry run signs with a" \
                "throwaway key it makes, and keeps the tree with the run, deploying nothing."
        else
            say go false
            say signing none
            say deploy false
            warn "No APT_SIGNING_FINGERPRINT variable, so apt.reqly.net isn't set up, and this run publishes" \
                "nothing. private/releasing.md says how to set it up."
        fi
        ;;

    release)
        [[ $# -eq 0 ]] || usage
        need gh jq
        [[ ${REPOSITORY:-} =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] ||
            fail "REPOSITORY is ${REPOSITORY:-not set}, not a repository such as parsamlm/reqly."
        event=${EVENT:-} tag=${TAG:-}
        if answer=$(gh api "repos/$REPOSITORY/releases/latest" 2>&1); then
            latest=$(jq -r '.tag_name // empty' <<<"$answer") || fail "GitHub's latest release isn't one: $answer"
            [[ -n $latest ]] || fail "GitHub's latest release has no tag: $answer"
        elif [[ $answer == *"HTTP 404"* ]]; then
            latest=
        else
            fail "gh couldn't say which release is the latest: $answer"
        fi
        if [[ $event == release ]]; then
            [[ $tag =~ $releaseTag ]] || fail "$tag isn't a Linux release's tag."
            if ! answer=$(gh api "repos/$REPOSITORY/releases/tags/$tag" 2>&1); then
                [[ $answer == *"HTTP 404"* ]] || fail "gh couldn't read the release $tag: $answer"
                fail "There's no published release $tag: it's a draft, or it's gone. Publish it, and this runs again."
            fi
            [[ $(jq -r '.draft' <<<"$answer") == false ]] ||
                fail "The release $tag is a draft. Publish it, and this runs again."
            if [[ $latest == "$tag" ]]; then
                fail "The release $tag is the latest release, which copies of Reqly for Mac read their updates" \
                    "from. Set the Mac's newest release as the latest again, then run this by hand: $(macCommand)"
            elif [[ $latest == linux-v* ]]; then
                fail "The latest release is $latest, a Linux one, and copies of Reqly for Mac read their updates" \
                    "from the latest. Set the Mac's newest release as the latest again, then run this by hand:" \
                    "$(macCommand)"
            fi
            echo "apt-publish.sh: $tag is published, and isn't the latest release${latest:+, $latest is}." >&2
        elif [[ $event == workflow_dispatch ]]; then
            if [[ $latest == linux-v* ]]; then
                fail "The latest release is $latest, a Linux one, and copies of Reqly for Mac read their updates" \
                    "from the latest. Set the Mac's newest release as the latest again: $(macCommand)"
            fi
            echo "apt-publish.sh: the latest release is ${latest:-none}, not a Linux one." >&2
        else
            fail "EVENT is ${event:-not set}, not release or workflow_dispatch."
        fi
        ;;

    key)
        [[ -n $work ]] || usage
        need gpg gpgconf
        [[ ! -e $work ]] || fail "$work is there already."
        install -d -m 0700 "$work" "$work/gnupg"
        gnupg=$work/gnupg
        if $throwaway; then
            gpg=(gpg --homedir "$gnupg" --batch --pinentry-mode loopback --passphrase '')
            "${gpg[@]}" --quick-gen-key 'Reqly apt throwaway key <apt@reqly.invalid>' ed25519 cert never 2>/dev/null
            main=$(gpg --homedir "$gnupg" --batch --with-colons --list-keys | awk -F: '$1 == "fpr" { print $10; exit }')
            "${gpg[@]}" --quick-add-key "$main" ed25519 sign never 2>/dev/null
            gpg --homedir "$gnupg" --batch --export "$main" >"$work/keyring.pgp"
            fingerprint=$(gpg --homedir "$gnupg" --batch --with-colons --list-keys |
                awk -F: '$1 == "sub" { subkey = 1; next } $1 == "fpr" && subkey { print $10; exit }')
            say keyring "$work/keyring.pgp"
            say fingerprint "$fingerprint"
            notice "Signing with a throwaway key made here, $fingerprint, which nothing trusts: this tree is" \
                "never deployed."
        else
            fingerprint=${APT_SIGNING_FINGERPRINT:-}
            fingerprint=${fingerprint//[[:space:]]/}
            fingerprint=${fingerprint%!}
            fingerprint=${fingerprint^^}
            [[ $fingerprint =~ ^[0-9A-F]{40}$ ]] ||
                fail "APT_SIGNING_FINGERPRINT isn't a subkey's whole fingerprint, 40 hex digits."
            [[ -n ${APT_SIGNING_KEY:-} ]] || fail "There's no APT_SIGNING_KEY secret in the environment apt."
            [[ -f $root/$committed ]] || fail "$committed isn't committed."
            # The committed keyring's main key, read in a folder of its own.
            install -d -m 0700 "$work/read"
            main=$(gpg --homedir "$work/read" --batch --with-colons --show-keys "$root/$committed" 2>/dev/null |
                awk -F: '$1 == "pub" { pub = 1; next } $1 == "fpr" && pub { print $10; exit }') || main=
            rm -rf "$work/read"
            [[ -n $main ]] || fail "$committed isn't a keyring gpg reads."
            # printf is bash's own, so the secret never shows in a process's arguments.
            printf '%s\n' "$APT_SIGNING_KEY" | gpg --homedir "$gnupg" --batch --import 2>"$work/import.log" ||
                fail "gpg couldn't import APT_SIGNING_KEY: $(grep -v '^gpg: key' "$work/import.log" | head -n 3)"
            rm -f "$work/import.log"
            # Each secret part: sec for a main key, ssb for a subkey, then its fingerprint. The 15th
            # field is # where gpg has only a stub, which can't sign.
            secrets=$(gpg --homedir "$gnupg" --batch --with-colons --list-secret-keys | awk -F: '
                $1 == "sec" || $1 == "ssb" { kind = $1; stub = ($15 == "#"); next }
                $1 == "fpr" && kind != "" { print kind, $10, (stub ? "stub" : "secret"); kind = "" }')
            [[ $(awk '$1 == "sec"' <<<"$secrets" | wc -l) -eq 1 && $(awk '$1 == "sec" { print $2 }' <<<"$secrets") == \
                "$main" ]] || fail "APT_SIGNING_KEY isn't a subkey of the main key in $committed, $main."
            [[ $(awk '$1 == "sec" { print $3 }' <<<"$secrets") == stub ]] ||
                fail "APT_SIGNING_KEY holds the main key's secret part, which must stay offline. Export the" \
                    "subkey alone, with gpg --export-secret-subkeys --armor ${fingerprint}!, and change the secret."
            [[ $(awk -v fpr="$fingerprint" '$1 == "ssb" && $2 == fpr { print $3 }' <<<"$secrets") == secret ]] ||
                fail "APT_SIGNING_KEY hasn't the secret part of the subkey $fingerprint that APT_SIGNING_FINGERPRINT" \
                    "names."
            others=$(awk -v fpr="$fingerprint" '$1 == "ssb" && $2 != fpr && $3 == "secret" { print $2 }' <<<"$secrets")
            [[ -z $others ]] || fail "APT_SIGNING_KEY holds other subkeys' secret parts too: $(echo $others)." \
                "Export the signing subkey alone."
            if [[ -n ${APT_SIGNING_PASSPHRASE:-} ]]; then
                (umask 077 && printf '%s' "$APT_SIGNING_PASSPHRASE" >"$work/passphrase")
            fi
            say keyring "$committed"
            say fingerprint "$fingerprint"
        fi
        ;;

    previous)
        [[ -n $from && -n $out ]] || usage
        need git
        [[ ! -e $out ]] || fail "$out is there already."
        [[ $from != -* ]] || usage
        heads=$(git ls-remote --heads "$from" gh-pages) || fail "git couldn't read $from."
        if [[ -z $heads ]]; then
            say previous ""
            echo "apt-publish.sh: $from has no gh-pages branch yet, so nothing is served: this is the first" \
                "publish." >&2
        else
            git clone --quiet --depth 1 --branch gh-pages --single-branch -- "$from" "$out" ||
                fail "git couldn't fetch $from's gh-pages."
            rm -rf "$out/.git"
            say previous "$out"
            echo "apt-publish.sh: the tree served now, $from's gh-pages at ${heads%%[[:space:]]*}, is in $out." >&2
        fi
        ;;

    build)
        [[ -n $work && -n $keyring && -n $signing && -n $out ]] || usage
        [[ -n $github || -n $folder ]] || usage
        [[ -z $github || -z $folder ]] || usage
        [[ ${GITHUB_ACTIONS:-} != true || -n $github ]] ||
            fail "In GitHub Actions the releases come from --github alone, which checks each .deb's attestation."
        [[ -d $work/gnupg ]] || fail "There's no GnuPG folder in $work: run key first."
        source=(--folder "$folder")
        [[ -z $github ]] || source=(--github "$github")
        options=(--keyring "$keyring" --signing-key "$signing")
        [[ ! -f $work/passphrase ]] || options+=(--passphrase-file "$work/passphrase")
        [[ -z $previous ]] || options+=(--previous "$previous")
        ! $allowOlder || options+=(--allow-older)
        built=0
        GNUPGHOME=$work/gnupg bash "$root/linux/scripts/apt-repository.sh" build "${source[@]}" "${options[@]}" \
            "$out" >&2 || built=$?
        # Only this signs: the subkey goes now, whatever happened.
        gpgconf --homedir "$work/gnupg" --kill all 2>/dev/null || true
        rm -rf -- "$work/gnupg" "$work/passphrase"
        [[ ! -e $work/gnupg && ! -e $work/passphrase ]] || fail "$work/gnupg or $work/passphrase is still there."
        ((built == 0)) || exit "$built"
        : >"$out/.nojekyll"
        printf 'apt.reqly.net\n' >"$out/CNAME"
        chmod 0644 "$out/.nojekyll" "$out/CNAME"
        say tree "$out"
        ;;

    deploy)
        [[ -n $work && -n $tree && -n $to && -n $message ]] || usage
        need git
        [[ -d $work ]] || fail "There's no folder $work."
        [[ $to != -* && ($to == *reqly-apt.git || $to == *reqly-apt) ]] ||
            fail "$to isn't the apt repository's, reqly-apt: deploy pushes nowhere else."
        [[ -s $tree/dists/stable/InRelease && -s $tree/dists/beta/InRelease ]] ||
            fail "$tree isn't a tree apt-repository.sh built: it has no dists/stable/InRelease or dists/beta/InRelease."
        [[ -f $tree/.nojekyll && -f $tree/CNAME && $(<"$tree/CNAME") == apt.reqly.net ]] ||
            fail "$tree has no .nojekyll, or no CNAME that says apt.reqly.net: build adds them."
        if [[ $to == *@*:* || $to == ssh://* ]]; then
            [[ -n ${APT_DEPLOY_KEY:-} ]] || fail "There's no APT_DEPLOY_KEY secret in the environment apt."
            need ssh
            (umask 077 && printf '%s\n' "$APT_DEPLOY_KEY" >"$work/deploy-key")
            printf '%s\n' "$githubHostKey" >"$work/known_hosts"
            GIT_SSH_COMMAND="ssh -i $(printf %q "$work/deploy-key") -o IdentitiesOnly=yes -o IdentityAgent=none"
            GIT_SSH_COMMAND+=" -o UserKnownHostsFile=$(printf %q "$work/known_hosts") -o GlobalKnownHostsFile=/dev/null"
            GIT_SSH_COMMAND+=" -o StrictHostKeyChecking=yes -o HostKeyAlgorithms=ssh-ed25519 -o BatchMode=yes"
            export GIT_SSH_COMMAND
        fi
        export GIT_DIR=$work/pages.git GIT_WORK_TREE=$tree
        git init --quiet
        git add --all
        git -c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
            -c commit.gpgsign=false commit --quiet --message "$message"
        commit=$(git rev-parse HEAD)
        git push --quiet --force "$to" HEAD:refs/heads/gh-pages || fail "git couldn't push to $to."
        pushed=$(git ls-remote "$to" refs/heads/gh-pages | cut -f 1) || fail "git couldn't read $to after the push."
        [[ $pushed == "$commit" ]] || fail "$to's gh-pages is ${pushed:-gone}, not the commit pushed, $commit."
        unset GIT_DIR GIT_WORK_TREE
        rm -rf "$work/pages.git" "$work/deploy-key" "$work/known_hosts"
        say commit "$commit"
        echo "apt-publish.sh: $to's gh-pages is $commit alone, the tree in $tree." >&2
        ;;

    clean)
        [[ -n $work ]] || usage
        if [[ -d $work ]]; then
            gpgconf --homedir "$work/gnupg" --kill all 2>/dev/null || true
            rm -rf -- "$work"
        fi
        [[ ! -e $work ]] || fail "$work is still there."
        echo "apt-publish.sh: $work is gone, with the GnuPG folder, the passphrase and the deploy key's file." >&2
        ;;

    *) usage ;;
esac
((${#said[@]} == 0)) || printf '%s\n' "${said[@]}"
[[ -z ${GITHUB_OUTPUT:-} || ${#said[@]} -eq 0 ]] || printf '%s\n' "${said[@]}" >>"$GITHUB_OUTPUT"
