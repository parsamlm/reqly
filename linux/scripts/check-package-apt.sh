#!/bin/bash
# Checks what Reqly's package does to apt as it's installed, upgraded, removed and purged, with the
# package CI built and its throwaway key, as linux-package runs it on each system Reqly supports:
#   linux/scripts/check-package-apt.sh <package-folder> --verifier gpgv|sqv [<case>...]
# <package-folder> is what the release-build job keeps: reqly_<version>_<arch>.deb, with a CI
# version such as 1.0.0~~ci42-1. The keyring it carries is a throwaway key's whose secret half
# went as soon as it was made, so nothing can sign for it. So first it makes a throwaway key of
# its own, shaped like the real one, and repacks the package with that key's keyring, as it is and
# one version higher, 1.0.0~~ci42.1-1. It builds a repository from both with apt-repository.sh,
# signed with that key, and checks that apt reads it through a file: source, with --verifier: gpgv
# on Ubuntu, sqv on Debian 13. Then the cases, each from a system without Reqly, all of them
# unless some are named:
#   opt-out      with add_repository=no in /etc/default/reqly, installs the package from the
#                repository, as a source of the job's own, and upgrades it through apt: no source
#                is written, the key is, and purge takes the key out and leaves the file as it was
#   adds         installs the package: the source is Reqly's, line by line, with the key and
#                /etc/default/reqly; configuring again changes nothing. With its URIs line pointed
#                at the repository, apt-get update reads it through the package's own Signed-By,
#                and apt upgrades to the next version, which replaces an older key, and leaves the
#                changed file. remove keeps it all, and apt-get update still works; apt-get install
#                reqly brings it back; purge leaves nothing
#   deleted      over a source exactly as a release's package wrote it, a beta's writes its own;
#                once you delete it, the next version doesn't add it again, and replaces an older
#                key
#   interrupted  over a source exactly as Reqly writes it, with no /etc/default/reqly, or an empty
#                one, as a postinst that stopped between the two leaves them, the package says it
#                added the source, so once you delete it, the next version doesn't add it again
#   settings     with an /etc/default/reqly of your own, the package adds its line, and purge
#                takes only that line out, also through a link to a file elsewhere, which stays,
#                and with a blank and a CR after the line
#   by-hand      beside a source you wrote, in reqly.sources, another .sources, a .list or
#                sources.list, and a reqly.sources of yours for another address, the package adds
#                nothing, and purge keeps that source and its key. A source that's only a comment
#                doesn't count
#   arguments    postinst's and postrm's other arguments change nothing, even with no source, key
#                or settings, and ones they don't know fail; a release's postinst moves the beta
#                source to stable, but not one you changed to beta; add_repository=no stops it with
#                quotes, blanks, a comment or a CR around it, and a hand-written
#                repository_added=yes with a blank after it counts
# Run it as root in a throwaway container, with apt-utils, gpg, gpg-agent, gpgv and xz-utils, and
# Reqly's dependencies installed: it installs and purges Reqly, and writes in /etc. It never reaches
# https://apt.reqly.net: apt fetches only in apt-get update, which runs here only while no source
# names apt.reqly.net, even in a comment, so the package's own source is pointed at the repository
# first; and while it runs, apt sends anything for apt.reqly.net to a port on this computer where
# nothing listens.
set -euo pipefail

usage() {
    sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//' >&2
    exit 2
}
fail() {
    echo "check-package-apt.sh: $*" >&2
    exit 1
}

[[ $# -ge 3 && $2 == --verifier && ($3 == gpgv || $3 == sqv) ]] || usage
package=$(cd "$1" && pwd) verifier=$3
shift 3
all=(opt-out adds deleted interrupted settings by-hand arguments)
cases=("$@")
((${#cases[@]})) || cases=("${all[@]}")
for name in "${cases[@]}"; do
    [[ " ${all[*]} " == *" $name "* ]] || usage
done
[[ $(id -u) -eq 0 ]] || fail "Run it as root, in a throwaway container."
[[ -f /.dockerenv || -f /run/.containerenv ]] ||
    fail "Run it in a throwaway container: it installs and purges Reqly, and writes in /etc."
scripts=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
checkout=$(cd "$scripts/../.." && pwd)

debs=("$package"/reqly_*.deb)
[[ ${#debs[@]} -eq 1 && -f ${debs[0]} ]] || fail "$package should hold one reqly_*.deb."
artifact=${debs[0]}
version=$(dpkg-deb -f "$artifact" Version)
arch=$(dpkg-deb -f "$artifact" Architecture)
[[ $version =~ ^([0-9]+\.[0-9]+\.[0-9]+)~~ci([1-9][0-9]*)-1$ ]] ||
    fail "reqly $version isn't one of CI's versions, such as 1.0.0~~ci42-1."
app=${BASH_REMATCH[1]} run=${BASH_REMATCH[2]}
next=$app~~ci$run.1-1
[[ $arch == "$(dpkg --print-architecture)" ]] ||
    fail "The package is for $arch, and this is $(dpkg --print-architecture)."

source=/etc/apt/sources.list.d/reqly.sources
settings=/etc/default/reqly
installed=/usr/share/keyrings/reqly-archive-keyring.pgp
# The job's own source for the repository, and sources and settings written by hand.
ours=/etc/apt/sources.list.d/ci-repository.sources
byHand=/etc/apt/sources.list.d/ci-by-hand.list
byHandSources=/etc/apt/sources.list.d/ci-by-hand.sources
list=/etc/apt/sources.list
elsewhere=/etc/ci-settings
guard=/etc/apt/apt.conf.d/00ci-closed-host
postinst=/var/lib/dpkg/info/reqly.postinst
postrm=/var/lib/dpkg/info/reqly.postrm

# apt reads the repository as _apt.
work=$(mktemp -d /tmp/apt-cases.XXXXXX)
chmod 0755 "$work"
# sources.list as it was, which by-hand writes a line in, and puts back.
listWas=
saveList() {
    if [[ -e $list ]]; then
        cp -a "$list" "$work/sources.list"
        listWas=copy
    else
        listWas=none
    fi
}
restoreList() {
    case $listWas in
        copy) cp -a "$work/sources.list" "$list" ;;
        none) rm -f "$list" ;;
    esac
    listWas=
}
trap 'restoreList; rm -rf "$work" "$guard" "$ours" "$byHand" "$byHandSources" "$elsewhere"' EXIT
cat >"$guard" <<'EOF'
// check-package-apt.sh's: nothing for apt.reqly.net leaves this computer while it runs.
Acquire::http::Proxy::apt.reqly.net "http://127.0.0.1:9/";
Acquire::https::Proxy::apt.reqly.net "http://127.0.0.1:9/";
EOF
config=$(apt-config dump)
grep -qF 'Acquire::https::Proxy::apt.reqly.net "http://127.0.0.1:9/";' <<<"$config" || fail "apt doesn't read $guard."

# --- Helpers --------------------------------------------------------------------------------------

# Runs a command, showing what it said only when it fails.
run() {
    "$@" >"$work/said" 2>&1 || { cat "$work/said" >&2; fail "$* failed."; }
}
update() {
    local named
    named=$(grep -rlsF apt.reqly.net /etc/apt/sources.list /etc/apt/sources.list.d || true)
    [[ -z $named ]] || fail "$named names apt.reqly.net, so apt-get update doesn't run."
    run apt-get update --error-on=any
}
# The source and the settings as postinst writes them.
written() {
    cat <<EOF
# Added by Reqly's package, which keeps it up to date through apt. To stop that, delete this
# file; Reqly won't add it again. https://reqly.net/docs/install/
EOF
    if [[ $1 == stable ]]; then
        cat <<EOF
# This source has Reqly's releases. To have its betas as well, change stable to beta below.
# Reqly's package leaves a file you've changed as you left it.
EOF
    else
        cat <<EOF
# This source has Reqly's betas and releases. Once a release is installed, its package moves
# this file to stable, unless you've changed it.
EOF
    fi
    cat <<EOF
Types: deb
URIs: https://apt.reqly.net
Suites: $1
Components: main
Architectures: $arch
Signed-By: /usr/share/keyrings/reqly-archive-keyring.pgp
EOF
}
reqlySettings() {
    cat <<'EOF'
# Written by Reqly's package. repository_added=yes says it has added Reqly's apt source,
# /etc/apt/sources.list.d/reqly.sources, so it won't add it again if you delete it. To stop it
# adding the source at all, write add_repository=no here before you install Reqly.
repository_added=yes
EOF
}
# A file's kind, mode, owner and bytes, or that it isn't there.
state() {
    if [[ -e $1 || -L $1 ]]; then
        stat -c '%F %a %U:%G' "$1"
        sha256sum <"$1"
    else
        echo "no $1"
    fi
}
snapshot() { state "$source" && state "$installed" && state "$settings"; }
# That a file holds what's on standard input, and is root's, with mode 0644.
holds() {
    [[ -f $1 && ! -L $1 ]] || fail "$1 isn't there: $2."
    diff -u - "$1" >"$work/diff" || fail "$1 isn't as it should be: $2."$'\n'"$(cat "$work/diff")"
    [[ $(stat -c '%a %U:%G' "$1") == '644 root:root' ]] || fail "$1 is $(stat -c '%a %U:%G' "$1"): $2."
}
gone() {
    [[ ! -e $1 && ! -L $1 ]] || fail "$1 is there: $2."
}
keyIn() {
    holds "$installed" "$1" <"$keyring"
}
is() {
    local said
    said=$(dpkg-query -W -f='${Version} ${Status}' reqly 2>/dev/null || true)
    [[ $said == "$1" ]] || fail "dpkg says reqly is ${said:-not known}, not $1."
}
# Nothing of Reqly's is left anywhere, but the files passed, in the folders the system and the job
# keep for themselves, or in the checkout, the workspace or the package's folder.
leftovers() {
    local skipped=() kept=() file left
    for file in /proc /sys /dev /tmp /home "$HOME" "${GITHUB_WORKSPACE:-/proc}" "$checkout" "$package"; do
        skipped+=(-path "$file" -o)
    done
    for file in "$@"; do
        kept+=(! -path "$file")
    done
    left=$(find / -xdev \( "${skipped[@]}" -false \) -prune -o -name '*reqly*' "${kept[@]}" -print)
    [[ -z $left ]] || fail "Purging left $(tr '\n' ' ' <<<"$left")"
}
# A system without Reqly, its source, key and settings, or the job's sources.
fresh() {
    local status
    status=$(dpkg-query -W -f='${db:Status-Status}' reqly 2>/dev/null || true)
    [[ -z $status || $status == not-installed ]] || run dpkg --purge reqly
    rm -f "$source" "$settings" "$installed" "$ours" "$byHand" "$byHandSources"
}
madison() {
    apt-cache madison reqly | awk -F'[|]' -v where="file:$work/repo beta/main $arch Packages" \
        'index($3, where) { gsub(/ /, "", $2); print $2 }' | sort | tr '\n' ' '
}

# --- The repository -------------------------------------------------------------------------------

started=$(date +%s)
# The job's key: a main key that only certifies, and a signing subkey, as the real one has.
export GNUPGHOME=$work/gnupg
install -d -m 0700 "$GNUPGHOME"
gpg=(gpg --batch --pinentry-mode loopback --passphrase '')
run "${gpg[@]}" --quick-gen-key 'Reqly CI throwaway key <ci@reqly.invalid>' ed25519 cert never
main=$(gpg --batch --with-colons --list-keys | awk -F: '$1 == "fpr" { print $10; exit }')
run "${gpg[@]}" --quick-add-key "$main" ed25519 sign never
keyring=$work/keyring.pgp
gpg --batch --export >"$keyring"
subkey=$(gpg --batch --with-colons --fixed-list-mode --show-keys "$keyring" 2>/dev/null | awk -F: '
    $1 == "sub" && $12 ~ /s/ && !found { want = 1; next }
    want && $1 == "fpr" { print $10; want = 0; found = 1 }')
[[ -n $subkey ]] || fail "The job's keyring has no signing subkey."
# The keyring CI's package carries: one an older version might have, which an upgrade replaces.
older=$work/older-keyring.pgp
dpkg-deb --fsys-tarfile "$artifact" | tar -xOf - ./usr/share/reqly/reqly-archive-keyring.pgp >"$older"
! cmp -s "$older" "$keyring" || fail "CI's package carries the job's keyring."
# The package as CI built it, with the job's keyring in place of its own and a version, packed
# quickly, with its md5sums.
repack() {
    local tree=$work/repack sum
    rm -rf "$tree"
    dpkg-deb -R "$artifact" "$tree"
    install -m 0644 "$keyring" "$tree/usr/share/reqly/reqly-archive-keyring.pgp"
    sed -i "s/^Version: .*/Version: $1/" "$tree/DEBIAN/control"
    sum=$(cd "$tree" && md5sum usr/share/reqly/reqly-archive-keyring.pgp)
    sed -i "s|^[0-9a-f]\{32\}  usr/share/reqly/reqly-archive-keyring.pgp\$|$sum|" "$tree/DEBIAN/md5sums"
    (cd "$tree" && md5sum --quiet --strict -c DEBIAN/md5sums) || fail "md5sums doesn't match the package for $1."
    dpkg-deb --root-owner-group -Zgzip -z1 -b "$tree" "$2" >/dev/null
    rm -rf "$tree"
    [[ $(dpkg-deb -f "$2" Version) == "$1" ]] || fail "The package for $1 isn't $1."
}
deb=$work/this.deb
repack "$version" "$deb"
repack "$next" "$work/next.deb"
releases=$work/releases
for tag in "linux-v$app-ci$run" "linux-v$app-ci$run.1"; do
    mkdir -p "$releases/$tag"
    file=$deb
    [[ $tag == *.1 ]] && file=$work/next.deb
    cp "$file" "$releases/$tag/reqly-${tag#linux-v}-$arch.deb"
    (cd "$releases/$tag" && sha256sum "reqly-${tag#linux-v}-$arch.deb" >SHA256SUMS)
done
bash "$scripts/apt-repository.sh" build --folder "$releases" --keyring "$keyring" --signing-key "$subkey" "$work/repo"
bash "$scripts/apt-repository.sh" check "$work/repo" --keyring "$keyring" --verifier "$verifier"
# The job's source has a copy of the key of its own, so the package's key is never one it names.
install -m 0644 "$keyring" "$work/job-keyring.pgp"
echo "ok: the repository, with reqly $version and $next, in $(($(date +%s) - started)) s"

# --- The cases ------------------------------------------------------------------------------------

optOut() {
    fresh
    printf 'add_repository=no\n' >"$settings"
    printf 'Types: deb\nURIs: file:%s\nSuites: beta\nComponents: main\nSigned-By: %s\n' \
        "$work/repo" "$work/job-keyring.pgp" >"$ours"
    update
    [[ $(madison) == "$version $next " ]] || fail "apt lists reqly from the repository as $(madison)"
    run apt-get install -y --no-install-recommends "reqly=$version"
    is "$version install ok installed"
    gone "$source" "with add_repository=no"
    keyIn "postinst copies the key whatever the settings say"
    holds "$settings" "postinst leaves your own settings as they are" <<<'add_repository=no'
    run apt-get install -y --only-upgrade reqly
    grep -q '^1 upgraded, 0 newly installed' "$work/said" || fail "The upgrade did more: $(cat "$work/said")"
    is "$next install ok installed"
    gone "$source" "with add_repository=no, after an upgrade"
    keyIn "after an upgrade"
    run apt-get purge -y reqly
    gone "$installed" "after purge, as no source names it"
    holds "$settings" "after purge" <<<'add_repository=no'
    rm -f "$ours" "$settings"
    leftovers
}

adds() {
    local before changed
    fresh
    run apt-get install -y --no-install-recommends "$deb"
    is "$version install ok installed"
    written beta | holds "$source" "postinst writes the beta suite's source for a beta"
    keyIn "postinst copies the key"
    reqlySettings | holds "$settings" "postinst says it added the source"
    before=$(snapshot)
    run "$postinst" configure "$version"
    [[ $(snapshot) == "$before" ]] || fail "Configuring again changed the source, the key or the settings."
    # Pointed at the job's repository, and so no longer as Reqly wrote it.
    sed -i "s|^URIs: https://apt.reqly.net\$|URIs: file:$work/repo|" "$source"
    [[ $(grep -c "^URIs: file:$work/repo\$" "$source") == 1 ]] || fail "The source's URIs line didn't change."
    changed=$(state "$source")
    update
    [[ $(madison) == "$version $next " ]] || fail "apt lists reqly through the package's source as $(madison)"
    # As an older version would have left it: the upgrade copies its own in place.
    install -m 0644 "$older" "$installed"
    run apt-get install -y --only-upgrade reqly
    grep -q '^1 upgraded, 0 newly installed' "$work/said" || fail "The upgrade did more: $(cat "$work/said")"
    is "$next install ok installed"
    [[ $(state "$source") == "$changed" ]] || fail "The upgrade rewrote a source that's no longer as Reqly wrote it."
    keyIn "after the upgrade, over an older key"
    reqlySettings | holds "$settings" "after the upgrade"
    run apt-get remove -y reqly
    is "$next deinstall ok config-files"
    [[ $(state "$source") == "$changed" ]] || fail "remove changed the source."
    keyIn "after remove"
    reqlySettings | holds "$settings" "after remove"
    update
    run apt-get install -y --no-install-recommends reqly
    is "$next install ok installed"
    [[ $(state "$source") == "$changed" ]] || fail "Installing again changed the source."
    run apt-get purge -y reqly
    gone "$source" "after purge, as its first line is still Reqly's"
    gone "$settings" "after purge, as Reqly wrote it"
    gone "$installed" "after purge, as no source names it"
    leftovers
    update
}

deleted() {
    fresh
    # As a release's package would have left them.
    written stable >"$source"
    reqlySettings >"$settings"
    chmod 0644 "$source" "$settings"
    run apt-get install -y --no-install-recommends "$deb"
    written beta | holds "$source" "a beta's package rewrites a source exactly as a release's wrote it"
    reqlySettings | holds "$settings" "after a beta over a release"
    rm "$source"
    install -m 0644 "$older" "$installed"
    run apt-get install -y --no-install-recommends "$work/next.deb"
    is "$next install ok installed"
    gone "$source" "after an upgrade, once you deleted it"
    reqlySettings | holds "$settings" "after an upgrade, once you deleted the source"
    keyIn "after an upgrade over an older key, once you deleted the source"
    run apt-get purge -y reqly
    gone "$settings" "after purge"
    gone "$installed" "after purge"
    leftovers
}

interrupted() {
    local before
    for before in 'no settings' 'empty settings'; do
        fresh
        # As a postinst left them that stopped once it had written the source: before it wrote
        # /etc/default/reqly, or once it had made it, with nothing in it, as when /etc is full.
        written beta >"$source"
        chmod 0644 "$source"
        [[ $before == 'no settings' ]] || install -m 0644 /dev/null "$settings"
        run apt-get install -y --no-install-recommends "$deb"
        written beta | holds "$source" "over a source as Reqly writes it, with $before"
        reqlySettings | holds "$settings" "postinst says it added the source, which it had, with $before"
        rm "$source"
        run apt-get install -y --no-install-recommends "$work/next.deb"
        gone "$source" "after an upgrade, once you deleted it, with $before at first"
        run apt-get purge -y reqly
        gone "$settings" "after purge, with $before at first"
        gone "$installed" "after purge, with $before at first"
        leftovers
    done
}

settingsOfYourOwn() {
    fresh
    # Without its last line's newline.
    printf '# Mine.\nsomething=1' >"$settings"
    chmod 0644 "$settings"
    run apt-get install -y --no-install-recommends "$deb"
    written beta | holds "$source" "beside settings of your own"
    printf '# Mine.\nsomething=1\nrepository_added=yes\n' | holds "$settings" "postinst adds its line to yours"
    run apt-get purge -y reqly
    gone "$source" "after purge"
    gone "$installed" "after purge"
    printf '# Mine.\nsomething=1\n' | holds "$settings" "purge takes only its line out"
    rm "$settings"
    leftovers

    # A link to a file of yours elsewhere, whose line then has a blank and a CR after it, as an
    # editor might leave it.
    mkdir -p "$elsewhere"
    printf '# Mine, elsewhere.\nsomething=1\n' >"$elsewhere/defaults"
    ln -s "$elsewhere/defaults" "$settings"
    run apt-get install -y --no-install-recommends "$deb"
    written beta | holds "$source" "beside a link to settings of your own"
    [[ $(readlink "$settings") == "$elsewhere/defaults" ]] || fail "postinst replaced the link to your settings."
    printf '# Mine, elsewhere.\nsomething=1\nrepository_added=yes\n' |
        holds "$elsewhere/defaults" "postinst adds its line through the link"
    sed -i 's/^repository_added=yes$/repository_added=yes \r/' "$elsewhere/defaults"
    run apt-get purge -y reqly
    [[ $(readlink "$settings") == "$elsewhere/defaults" ]] || fail "purge replaced the link to your settings."
    printf '# Mine, elsewhere.\nsomething=1\n' |
        holds "$elsewhere/defaults" "purge takes its line out through the link, with a blank and a CR after it"
    rm -r "$settings" "$elsewhere"
    leftovers
}

byHand() {
    local hand
    fresh
    # As the install page has you set it up.
    install -m 0644 "$keyring" "$installed"
    printf 'Types: deb\nURIs: https://apt.reqly.net\nSuites: stable\nComponents: main\nSigned-By: %s\n' \
        "$installed" >"$source"
    hand=$(state "$source")
    run apt-get install -y --no-install-recommends "$deb"
    [[ $(state "$source") == "$hand" ]] || fail "postinst changed a reqly.sources you wrote."
    gone "$settings" "beside a source you wrote"
    keyIn "beside a source you wrote"
    run apt-get purge -y reqly
    [[ $(state "$source") == "$hand" ]] || fail "purge changed a reqly.sources you wrote."
    keyIn "after purge, as your source names it"
    leftovers "$source" "$installed"
    rm "$source" "$installed"

    printf 'deb [signed-by=%s] https://apt.reqly.net stable main\n' "$installed" >"$byHand"
    run apt-get install -y --no-install-recommends "$deb"
    gone "$source" "beside a .list you wrote"
    gone "$settings" "beside a .list you wrote"
    keyIn "beside a .list you wrote"
    run apt-get purge -y reqly
    keyIn "after purge, as your .list names it"
    leftovers "$installed"
    rm "$byHand" "$installed"

    printf 'Types: deb\nURIs: https://apt.reqly.net\nSuites: stable\nComponents: main\nSigned-By: %s\n' \
        "$installed" >"$byHandSources"
    run apt-get install -y --no-install-recommends "$deb"
    gone "$source" "beside another .sources you wrote"
    gone "$settings" "beside another .sources you wrote"
    keyIn "beside another .sources you wrote"
    run apt-get purge -y reqly
    keyIn "after purge, as your other .sources names it"
    leftovers "$installed"
    rm "$byHandSources" "$installed"

    saveList
    printf 'deb [signed-by=%s] https://apt.reqly.net stable main\n' "$installed" >>"$list"
    run apt-get install -y --no-install-recommends "$deb"
    gone "$source" "beside a line in sources.list"
    gone "$settings" "beside a line in sources.list"
    keyIn "beside a line in sources.list"
    run apt-get purge -y reqly
    keyIn "after purge, as sources.list names it"
    leftovers "$installed"
    restoreList
    rm "$installed"

    # A reqly.sources of yours for another address, such as a mirror's, isn't Reqly's to write.
    printf 'Types: deb\nURIs: https://mirror.invalid/reqly\nSuites: stable\nComponents: main\nSigned-By: %s\n' \
        "$installed" >"$source"
    hand=$(state "$source")
    run apt-get install -y --no-install-recommends "$deb"
    [[ $(state "$source") == "$hand" ]] || fail "postinst changed a reqly.sources of yours for another address."
    gone "$settings" "beside a reqly.sources of yours for another address"
    keyIn "beside a reqly.sources of yours for another address"
    run apt-get purge -y reqly
    [[ $(state "$source") == "$hand" ]] || fail "purge changed a reqly.sources of yours for another address."
    keyIn "after purge, as your reqly.sources for another address names it"
    leftovers "$source" "$installed"
    rm "$source" "$installed"

    printf '# deb [signed-by=%s] https://apt.reqly.net stable main\n' "$installed" >"$byHand"
    run apt-get install -y --no-install-recommends "$deb"
    written beta | holds "$source" "beside a .list that's only a comment"
    reqlySettings | holds "$settings" "beside a .list that's only a comment"
    run apt-get purge -y reqly
    gone "$source" "after purge"
    gone "$installed" "after purge, as a comment doesn't name it"
    rm "$byHand"
    leftovers
}

arguments() {
    local before argument script changed setting file
    fresh
    run apt-get install -y --no-install-recommends "$deb"
    before=$(snapshot)
    for argument in abort-upgrade abort-remove abort-deconfigure; do
        run "$postinst" "$argument" "$version"
        [[ $(snapshot) == "$before" ]] || fail "postinst $argument changed something."
    done
    # And with none of them there, where configuring would write all three.
    rm "$source" "$settings" "$installed"
    for argument in abort-upgrade abort-remove abort-deconfigure; do
        run "$postinst" "$argument" "$version"
        gone "$source" "after postinst $argument"
        gone "$settings" "after postinst $argument"
        gone "$installed" "after postinst $argument"
    done
    run "$postinst" configure "$version"
    [[ $(snapshot) == "$before" ]] || fail "Configuring didn't put the source, the key and the settings back."
    for argument in upgrade failed-upgrade abort-install abort-upgrade disappear; do
        run "$postrm" "$argument" "$version"
        [[ $(snapshot) == "$before" ]] || fail "postrm $argument changed something."
    done
    for script in "$postinst" "$postrm"; do
        for argument in '' triggered something; do
            if "$script" ${argument:+"$argument"} >/dev/null 2>&1; then
                fail "$(basename "$script") ${argument:-without an argument} didn't fail."
            fi
            [[ $(snapshot) == "$before" ]] || fail "$(basename "$script") $argument changed something."
        done
    done
    # A release's postinst, which says stable.
    sed 's/^suite=beta$/suite=stable/' "$postinst" >"$work/postinst-release"
    grep -qx 'suite=stable' "$work/postinst-release" || fail "postinst has no suite=beta line."
    run sh "$work/postinst-release" configure "$version"
    written stable | holds "$source" "a release's package rewrites the beta source exactly as Reqly wrote it"
    reqlySettings | holds "$settings" "after a release over a beta"
    run "$postinst" configure "$version"
    written beta | holds "$source" "a beta's package rewrites the stable source exactly as Reqly wrote it"
    # Changed to have betas, the way the file says: then neither a beta's package nor a release's
    # rewrites it.
    run sh "$work/postinst-release" configure "$version"
    written stable | holds "$source" "a release's package, again"
    sed -i 's/^Suites: stable$/Suites: beta/' "$source"
    changed=$(state "$source")
    run "$postinst" configure "$version"
    [[ $(state "$source") == "$changed" ]] || fail "A beta's package rewrote a source you changed to beta."
    run sh "$work/postinst-release" configure "$version"
    [[ $(state "$source") == "$changed" ]] || fail "A release's package rewrote a source you changed to beta."
    # The opt-out however it's written, as the last line that sets it.
    for setting in 'add_repository="no"' "add_repository='no'" '  add_repository=no' 'add_repository=no ' \
        $'add_repository=no\t' $'add_repository=no\r' 'add_repository=no # I set up apt myself' \
        "add_repository = 'no'  # off"; do
        rm -f "$source"
        printf '# Mine.\nadd_repository=yes\n%s\n' "$setting" >"$settings"
        chmod 0644 "$settings"
        run "$postinst" configure "$version"
        gone "$source" "with $(printf %q "$setting")"
        printf '# Mine.\nadd_repository=yes\n%s\n' "$setting" | holds "$settings" "with $(printf %q "$setting")"
    done
    # A whole file with CRs, as one written on Windows.
    rm -f "$source"
    printf '# Mine.\r\nadd_repository=yes\r\nadd_repository=no\r\n' >"$settings"
    run "$postinst" configure "$version"
    gone "$source" "with a file whose lines end in CRs"
    # And repository_added=yes, written by hand with a blank after it.
    printf 'repository_added=yes \n' >"$settings"
    run "$postinst" configure "$version"
    gone "$source" "with repository_added=yes and a blank after it"
    run apt-get purge -y reqly
    gone "$installed" "after purge"
    holds "$settings" "purge takes out repository_added=yes with a blank after it" </dev/null
    rm "$settings"
    leftovers
}

for name in "${cases[@]}"; do
    started=$(date +%s)
    case $name in
        opt-out) optOut ;;
        adds) adds ;;
        deleted) deleted ;;
        interrupted) interrupted ;;
        settings) settingsOfYourOwn ;;
        by-hand) byHand ;;
        arguments) arguments ;;
    esac
    echo "ok: $name, in $(($(date +%s) - started)) s"
done
echo "Reqly's package does what it should to apt, with apt checking signatures with $verifier."
