#!/bin/bash
# Makes Reqly for Linux's package, a .deb, from the release program built for it:
#   linux/scripts/package.sh <program> <version> <arch> <keyring> <out-dir>
# <program> is the release program, built as the package's, which nothing else is:
#   linux/scripts/app.sh build -c release --product reqly --static-swift-stdlib \
#       -Xswiftc -DREQLY_PACKAGE --disable-local-rpath
# It's refused unless the second line of its --version is exactly "App ID: net.reqly.Reqly".
# <version> is the package's Debian version: 1.0.0-1 for Reqly 1.0.0, 1.0.0~beta.1-1 for
# 1.0.0-beta.1, and CI's 1.0.0~~ci<run>-1, which sorts before both. <arch> is amd64 or arm64, the
# program's. <keyring> is the apt repository's public key, as a binary OpenPGP keyring, which the
# package carries as /usr/share/reqly/reqly-archive-keyring.pgp; armored text, a keyring with a
# secret key in it, and one with more than one main key, a main key that can sign, or no subkey
# that can sign today, are refused. Beside it, in reqly-archive-keyring.time, goes how new it is:
# the newest time on any key, subkey or signature in it, a revocation and a new subkey's binding
# signature too, as seconds since 1970, and the keyring's sha256 sum. postinst copies the keyring
# only when it's at least as new as the one it copied before, so a keyring with a time in the
# future, as from a computer whose clock was ahead, is refused: it would keep every later one out.
# A new subkey or a revocation raises the time only when it's newer than all the keyring had, so
# make it on a computer whose clock is right: one made with a clock behind leaves the time as it
# was, and an older package installed by hand would then bring the older keyring back. A subkey, a
# user ID or a signature taken out of the keyring leaves the time as it was, with the same result,
# or lowers it, and then an upgrade wouldn't even bring the keyring. apt-repository.sh stops both,
# by refusing a package whose keyring has other bytes than a lower version's but isn't newer. So to
# stop apt trusting a subkey, revoke it, never delete it, and revoke it as compromised or with no
# reason: a keyring that revokes one as superseded, no longer used or for another reason is
# refused, as Debian 13's apt still takes a list that subkey signed if the list says it was signed
# before the revocation. Nor is letting a subkey end enough: Debian 13's apt takes a list it signed
# that says it was signed before the end, so revoke the old one once the next one signs.
# <out-dir> gets reqly_<version>_<arch>.deb, and beside it reqly_<version>_<arch>.debug, the
# program's debug information, which the package leaves out: keep it to read crash reports from
# this build, which name its build ID.
# It lays out the files with their modes, 0755 for programs and folders and 0644 for the rest,
# splits off the program's debug information and keeps its function names, so reports name
# functions, adds the toolchain's swift-backtrace-static as swift-backtrace beside it, takes out
# any RUNPATH, and writes the control file from linux/packaging/control.in, with md5sums and
# conffiles, a changelog that points to the release's page, and the maintainer scripts: postrm,
# and postinst from postinst.in, with the package's suite, beta when its version has a ~ and
# stable otherwise, and its architecture, for the apt source it adds. Then dpkg-deb builds it,
# with xz, as Debian's own packages are, whatever the system's default.
# Run it where the program was built, as an ordinary account, never root: it takes the backtracer
# from the toolchain the swift on PATH belongs to, and checks that toolchain's Swift and ICU against
# the licenses list, linux/packaging/acknowledgements.json, which the package carries, and the
# license linux/packaging/copyright gives each file it installs. It uses readelf, nm, objcopy and
# strip, chrpath, gpg, perl, gzip and dpkg-deb, and runs the program's --version, so GTK's libraries
# have to be there. The same input makes the same .deb: its files' times are SOURCE_DATE_EPOCH, or
# when it's unset, the time of the checkout's last commit.
set -euo pipefail

usage() {
    sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//' >&2
    exit 2
}
fail() {
    echo "package.sh: $*" >&2
    exit 1
}
[[ $# -eq 5 && -n $5 ]] || usage
program=$1 version=$2 arch=$3 keyring=$4 out=$5
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
packaging=$root/linux/packaging
appID=net.reqly.Reqly

[[ $(id -u) -ne 0 ]] || fail "Run it as an ordinary account, not as root. dpkg-deb makes root the files' owner anyway."
[[ $version =~ ^[0-9][A-Za-z0-9.+~]*-[1-9][0-9]*$ ]] ||
    fail "$version isn't a Debian version such as 1.0.0-1 or 1.0.0~beta.1-1."
# The other architecture's loader, which the licenses list names too.
case $arch in
    amd64) machine='Advanced Micro Devices X86-64' otherLoader=ld-linux-aarch64.so.1 ;;
    arm64) machine=AArch64 otherLoader=ld-linux-x86-64.so.2 ;;
    *) fail "$arch isn't amd64 or arm64." ;;
esac
[[ -f $program && -x $program ]] || fail "There's no program at $program."
[[ -f $keyring ]] || fail "There's no keyring at $keyring."
for tool in readelf objcopy strip chrpath gpg perl gzip dpkg-deb swiftc; do
    command -v "$tool" >/dev/null || fail "There's no $tool here."
done

# The package's build, and nothing else: only it is net.reqly.Reqly. --version needs no display.
said=$(timeout 30 "$program" --version </dev/null 2>&1) || fail "$program --version failed: $said"
if [[ $(printf '%s\n' "$said" | wc -l) -ne 2 || $(printf '%s\n' "$said" | sed -n 2p) != "App ID: $appID" ]]; then
    fail "$program isn't the package's build. Its --version says:
$said
Build it with -Xswiftc -DREQLY_PACKAGE, as this script's header says."
fi
[[ $(readelf -h "$program" | sed -n 's/^ *Machine: *//p') == "$machine" ]] || fail "$program isn't built for $arch."
needed=$(readelf -d "$program" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
# Swift's runtime is linked in, so the program needs no library of Swift's. Foundation's networking
# and XML would bring curl and libxml2, whose licenses the list doesn't have.
if grep -E '^lib(swift|Foundation|_Foundation|dispatch|BlocksRuntime|xml2|curl)' <<<"$needed"; then
    fail "$program needs the libraries above. Build it with --static-swift-stdlib," \
        "and without FoundationXML or FoundationNetworking."
fi
[[ $(readelf -S -W "$program") == *' .debug_info '* ]] ||
    fail "$program has no debug information. Give it the build's own program, which this script strips."
# SwiftNIO resolves Swift System, but the program doesn't use it, as the copyright file says. Nor
# does it have SwiftNIO's CNIOSHA1, FreeBSD's SHA-1, which only NIOWebSocket uses, and whose BSD
# license the list doesn't carry.
symbols=$(nm "$program")
[[ $(grep -c '\$s13SystemPackage' <<<"$symbols" || true) -eq 0 ]] ||
    fail "$program has Swift System in it. Mark it linked in PACKAGES, in tools/acknowledgements.py."
[[ $(grep -c 'c_nio_sha1' <<<"$symbols" || true) -eq 0 ]] ||
    fail "$program has SwiftNIO's CNIOSHA1 in it. In tools/acknowledgements.py, take it out of swift-nio's" \
        "unlinked folders, and add its notice to swift-nio's parts."

# ... and a binary OpenPGP keyring of public keys. A packet's first byte has its top bit set, and
# the first packet is a public key, tag 6, in the old format or the new one. Armored text starts
# with "-----BEGIN".
first=$(od -An -tu1 -N1 "$keyring" | tr -d ' ')
[[ -n $first ]] && (( first & 0x80 )) ||
    fail "$keyring isn't a binary OpenPGP keyring: it may be armored text. Export it without --armor."
if (( first & 0x40 )); then tag=$((first & 0x3f)); else tag=$(((first >> 2) & 0x0f)); fi
(( tag == 6 )) || fail "$keyring doesn't start with a public key."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/reqly-package.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir -m 0700 "$tmp/gnupg"
packets=$(gpg --homedir "$tmp/gnupg" --batch --list-packets "$keyring" 2>&1) ||
    fail "gpg can't read $keyring: $packets"
if grep -q '^:secret \(sub \)\{0,1\}key packet:' <<<"$packets"; then
    fail "$keyring has a secret key in it. Give it the public key alone, from gpg --export."
fi
# Every key in OpenPGP's version 4, which Ubuntu's gpgv and Debian 13's sqv both read.
awk '/^:public (sub )?key packet:/ { getline; if ($0 !~ /^\tversion 4,/) old++ } END { exit old > 0 }' \
    <<<"$packets" || fail "$keyring has keys that aren't OpenPGP's version 4."
# Reqly's key alone: apt trusts every key in the file for apt.reqly.net, so a keyring exported with
# other keys in it, as gpg --export without a key's ID does, would have apt take a list any of them
# signed. One main key, as the real key has and CI's: it hasn't expired or been revoked, and it only
# certifies, so it can't sign a list itself. And a subkey that can sign them today: a subkey for
# encryption alone, or one that has expired or been revoked, is no use to apt. gpg says each key's
# own uses in lowercase, in field 12 of its pub or sub line, and in field 2 an e, r or i for one
# that has expired, been revoked or is invalid.
colons=$(gpg --homedir "$tmp/gnupg" --batch --with-colons --show-keys "$keyring" 2>"$tmp/show-keys.txt") ||
    fail "gpg can't read $keyring: $(cat "$tmp/show-keys.txt")"
read -r keys gone signs signers < <(awk -F: '
    $1 == "pub" { keys++; if ($2 ~ /^[eri]$/) gone++; if ($12 ~ /s/) signs++ }
    $1 == "sub" && $2 !~ /^[eri]$/ && $12 ~ /s/ { signers++ }
    END { print keys + 0, gone + 0, signs + 0, signers + 0 }' <<<"$colons")
((keys == 1)) || fail "$keyring has $keys main keys, not 1. Export Reqly's alone, by its fingerprint:
gpg --export <fingerprint> > reqly-archive-keyring.pgp"
((gone == 0)) || fail "$keyring's main key has expired, or has been revoked."
((signs == 0)) || fail "$keyring's main key can sign. Reqly's main key only certifies, and its subkey signs."
((signers > 0)) || fail "$keyring has no subkey that can sign: Reqly's main key only certifies, and its" \
    "subkey signs. A subkey for encryption alone, or one that has expired or been revoked, doesn't count."
# A subkey's revocation, signature class 0x28, says why in subpacket 29. Debian 13's sqv takes a
# signature made before a revocation that says the subkey was superseded (0x01) or is no longer
# used (0x03), and whoever signs says when that was. It takes nothing from a subkey revoked as
# compromised (0x02), or with no reason (0x00, or no subpacket), as gpgv takes nothing from any.
awk '/^:/ { revocation = 0 }
    /^\tversion [0-9]+, .*sigclass 0x28$/ { revocation = 1 }
    revocation && /subpkt 29 len [0-9]+ \(revocation reason 0x/ {
        code = $0; sub(/.*revocation reason 0x/, "", code)
        if (substr(code, 1, 2) != "00" && substr(code, 1, 2) != "02") soft++ }
    END { exit soft > 0 }' <<<"$packets" ||
    fail "$keyring revokes a subkey as superseded or no longer used, or for a reason other than compromise." \
        "Debian 13's apt still takes a list that subkey signed if the list says it was signed before the" \
        "revocation. Revoke it with \"Key has been compromised\", or with no reason."
# How new it is: the newest time on any key, subkey or signature in it, which gpg says on the line
# after each key's or signature's packet, revocations and binding signatures among them.
newest=$(awk '/^:(public (sub )?key|signature) packet:/ {
        getline; if (match($0, /created [0-9]+/)) print substr($0, RSTART + 8, RLENGTH - 8) }' <<<"$packets" |
    sort -n | tail -n 1)
[[ $newest =~ ^[1-9][0-9]{0,11}$ ]] || fail "gpg doesn't say when $keyring's keys and signatures were made."
((newest <= $(date +%s) + 86400)) ||
    fail "$keyring has a key or signature made on $(date -u -d "@$newest" +%F), in the future. postinst" \
        "copies a keyring only when it's at least as new as the one it copied before, so this one would keep" \
        "every later keyring out. Make it again on a computer whose clock is right."
printf '%s %s\n' "$newest" "$(sha256sum <"$keyring" | cut -d ' ' -f 1)" >"$tmp/keyring.time"

# The toolchain is the Swift and ICU whose licenses the list has, and so is the program. This comes
# before the slow steps.
info=$(swiftc -print-target-info)
resources=$(sed -n 's/.*"runtimeResourcePath": "\(.*\)".*/\1/p' <<<"$info")
swift=$(sed -n 's/.*"compilerVersion": "Swift version \([0-9.]*\) .*/\1/p' <<<"$info")
versions=$resources/../swift_static/_foundation_unicode/uvernum.h
icu=$(sed -n 's/^#define U_ICU_VERSION "\(.*\)"$/\1/p' "$versions" 2>/dev/null || true)
backtracer=$resources/../../libexec/swift/linux/swift-backtrace-static
[[ -n $swift && -n $icu && -f $backtracer ]] ||
    fail "The toolchain at $resources doesn't say its Swift and ICU versions, or has no swift-backtrace-static."
listed() {
    perl -MJSON::PP -e '
        my $list = decode_json(do { local $/; <STDIN> });
        print map { "$_->{version}\n" } grep { $_->{name} eq $ARGV[0] } @{$list->{packages}};' "$1" \
        <"$packaging/acknowledgements.json"
}
for pair in "Swift $swift" "ICU $icu"; do
    read -r name carried <<<"$pair"
    [[ $(listed "$name") == "$carried" ]] ||
        fail "The toolchain carries $name $carried, but the licenses list has $name $(listed "$name")." \
            "Update LINUX_RUNTIMES in tools/acknowledgements.py, and the texts it asks for."
done
# The package carries no library, so every one the program and the backtracer need is your
# system's, and the list's From your system names it, with its license: the libraries they name,
# and the loader that starts them. And it names no other, but the other architecture's loader, so
# it never says Reqly uses a library it no longer does.
needed=$({ readelf -d "$program" && readelf -d "$backtracer"; } | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' &&
    { readelf -l "$program" && readelf -l "$backtracer"; } | sed -n 's|.*program interpreter: .*/\([^/]*\)\]$|\1|p') ||
    fail "Couldn't read the libraries the program needs."
needed=$(LC_ALL=C sort -u <<<"$needed")
named=$(perl -MJSON::PP -e '
    my $list = decode_json(do { local $/; <STDIN> });
    print map { map { "$_\n" } @{$_->{files}} } @{$list->{system}{libraries} // []};' \
    <"$packaging/acknowledgements.json" | LC_ALL=C sort -u) || fail "Couldn't read the licenses list's libraries."
unnamed=$(LC_ALL=C comm -23 <(printf '%s\n' "$needed") <(printf '%s\n' "$named"))
unused=$(LC_ALL=C comm -13 <(printf '%s\n' "$needed") <(printf '%s\n' "$named") | grep -vxF "$otherLoader" || true)
[[ -z $unnamed ]] || fail "The program or the backtracer needs libraries the licenses list's From your" \
    "system doesn't name: $(paste -sd ' ' <<<"$unnamed"). Add each to LINUX_SYSTEM in" \
    "tools/acknowledgements.py, with its license, and run it again."
[[ -z $unused ]] || fail "The licenses list's From your system names libraries neither the program nor the" \
    "backtracer needs: $(paste -sd ' ' <<<"$unused"). Take each out of LINUX_SYSTEM in" \
    "tools/acknowledgements.py, and run it again."
built=$(grep -a -o -m1 'Swift version [0-9][0-9.]*' "$program" | head -n1 | sed 's/Swift version //' || true)
[[ $built == "$swift" ]] ||
    fail "$program was built with Swift ${built:-of no version it names}, not this toolchain's $swift."
data=$(grep -a -o -m1 'icudt[0-9]*l' "$program" | head -n1 || true)
[[ $data == "icudt${icu%%.*}l" ]] || fail "$program carries ICU's data ${data:-under no name}, not ICU ${icu%%.*}'s."

# SOURCE_DATE_EPOCH: every file's time, the changelog's date and the archive's.
if [[ -z ${SOURCE_DATE_EPOCH:-} ]]; then
    SOURCE_DATE_EPOCH=$(git -C "$root" -c safe.directory="$root" log -1 --format=%ct 2>/dev/null) ||
        fail "Set SOURCE_DATE_EPOCH, or run it in a git checkout, whose last commit's time it takes."
fi
[[ $SOURCE_DATE_EPOCH =~ ^[0-9]+$ ]] || fail "SOURCE_DATE_EPOCH isn't a number of seconds: $SOURCE_DATE_EPOCH"
export SOURCE_DATE_EPOCH

# The files, laid out as they install, each with its mode.
umask 022
tree=$tmp/tree
install -d -m 0755 "$tree" "$tree/DEBIAN"
put() { install -D -m "$1" "$2" "$tree/$3"; }
put 0755 "$packaging/reqly" usr/bin/reqly
put 0755 "$program" usr/lib/reqly/reqly
put 0755 "$backtracer" usr/lib/reqly/swift-backtrace
put 0755 "$packaging/reqly-trust" usr/libexec/reqly/reqly-trust
put 0644 "$packaging/net.reqly.trust.policy" usr/share/polkit-1/actions/net.reqly.trust.policy
put 0644 "$packaging/$appID.desktop" "usr/share/applications/$appID.desktop"
put 0644 "$packaging/$appID.xml" "usr/share/mime/packages/$appID.xml"
for size in 16 24 32 48 64 128 256 512; do
    icon=icons/hicolor/${size}x$size/apps/$appID.png
    put 0644 "$packaging/$icon" "usr/share/$icon"
done
# The notification area's glyph, which the panels look up by name.
put 0644 "$packaging/icons/hicolor/symbolic/apps/$appID-symbolic.svg" \
    "usr/share/icons/hicolor/symbolic/apps/$appID-symbolic.svg"
put 0644 "$packaging/$appID.metainfo.xml" "usr/share/metainfo/$appID.metainfo.xml"
put 0644 "$keyring" usr/share/reqly/reqly-archive-keyring.pgp
put 0644 "$tmp/keyring.time" usr/share/reqly/reqly-archive-keyring.time
put 0644 "$packaging/acknowledgements.json" usr/share/reqly/acknowledgements.json
put 0644 "$packaging/copyright" usr/share/doc/reqly/copyright
put 0644 "$packaging/lintian-overrides" usr/share/lintian/overrides/reqly
put 0644 "$packaging/apport-report-ignore" etc/apport/report-ignore/reqly
install -d -m 0755 "$tree/usr/share/man/man1"
gzip -9n <"$packaging/reqly.1" >"$tree/usr/share/man/man1/reqly.1.gz"
chmod 0644 "$tree/usr/share/man/man1/reqly.1.gz"
# The changelog every package has: one entry, for this version, pointing to its release's page,
# where the notes are. A beta's Debian version has a ~ where its app version has a -, and CI's
# has two.
upstream=${version%-*}
app=${upstream/\~\~/\~}
app=${app/\~/-}
maintainer=$(sed -n 's/^Maintainer: //p' "$packaging/control.in")
distribution=stable
[[ $upstream != *~* ]] || distribution=beta
{
    printf 'reqly (%s) %s; urgency=medium\n\n' "$version" "$distribution"
    printf '  * Reqly for Linux %s. What it brings is on its release page:\n' "$app"
    printf '    https://github.com/parsamlm/reqly/releases/tag/linux-v%s\n\n' "$app"
    printf ' -- %s  %s\n' "$maintainer" "$(LC_ALL=C date -u -R -d "@$SOURCE_DATE_EPOCH")"
} | gzip -9n >"$tree/usr/share/doc/reqly/changelog.Debian.gz"
chmod 0644 "$tree/usr/share/doc/reqly/changelog.Debian.gz"

# The program's debug information goes to <out-dir>, and the program keeps its symbols, so a
# crash's report names functions where it happens. The debug file's name is in the program.
lib=$tree/usr/lib/reqly
debug=reqly_${version}_$arch.debug
objcopy --only-keep-debug "$lib/reqly" "$tmp/$debug"
strip --strip-debug "$lib/reqly"
objcopy --add-gnu-debuglink="$tmp/$debug" "$lib/reqly"
chmod 0644 "$tmp/$debug"
# The backtracer is Swift's, from the toolchain, and reads the program's names, not its own.
strip "$lib/swift-backtrace"

# No RUNPATH: Swift's runtime is linked in, and both look for every library in the system's
# folders. The toolchain's backtracer has one, for its own folders.
for file in "$lib/reqly" "$lib/swift-backtrace"; do
    if [[ $(readelf -d "$file") == *PATH* ]]; then
        chrpath -d "$file" >/dev/null
    fi
    [[ $(readelf -d "$file") != *PATH* ]] ||
        fail "$(basename "$file") still has a RUNPATH: $(readelf -d "$file" | grep PATH)"
    [[ $(readelf -S -W "$file") != *' .debug_info '* ]] || fail "$(basename "$file") still has debug information."
done
said=$("$lib/reqly" --version </dev/null 2>&1) || fail "The stripped program doesn't start: $said"
[[ $(printf '%s\n' "$said" | sed -n 2p) == "App ID: $appID" ]] || fail "The stripped program says: $said"
message=$("$lib/swift-backtrace" --help 2>&1 >/dev/null) || fail "swift-backtrace doesn't start: $message"

# The license the copyright file gives each file the package installs, by Debian's rule: the last
# paragraph whose Files it matches, where * matches any characters, / too. The icon is under
# Reqly's trademark rule, the backtracer is Swift's, with LLVM's code but none of Foundation's,
# and the rest is Reqly's own.
wrong=$(cd "$tree" && find . -path ./DEBIAN -prune -o -type f -print | sed 's|^\./||' | LC_ALL=C sort | perl -e '
    open(my $copyright, "<", $ARGV[0]) or die "$ARGV[0]: $!\n";
    my @paragraphs;
    { local $/ = ""; while (<$copyright>) {
        my ($files) = /^Files: (.*)$/m or next;
        my ($license) = /^License: (.*)$/m;
        my @patterns = map { (my $p = quotemeta) =~ s/\\\*/.*/g; $p =~ s/\\\?/./g; qr/^$p$/ } split " ", $files;
        push @paragraphs, [\@patterns, $license];
    } }
    while (my $path = <STDIN>) {
        chomp $path;
        my $license = "none";
        for (@paragraphs) { my ($patterns, $name) = @$_; $license = $name if grep { $path =~ $_ } @$patterns; }
        my $expected = $path =~ m{^usr/share/icons/} ? qr/^Reqly-trademark$/
            : $path eq "usr/lib/reqly/swift-backtrace"
                ? qr/^Apache-2\.0 with Swift exception and Apache-2\.0 with LLVM exception$/
            : qr/^Expat$/;
        print "$path: $license\n" unless $license =~ $expected;
    }' "$packaging/copyright")
[[ -z $wrong ]] || fail "$packaging/copyright gives these files the wrong license. Check DEP5_FILES,
DEP5_BACKTRACER and DEP5_TRADEMARK_FILES in tools/acknowledgements.py.
$wrong"

# The control file, md5sums, conffiles and the maintainer scripts. Installed-Size is in KiB, as
# dpkg-gencontrol counts it: each file rounded up to a KiB, and 1 for each folder. postinst's
# source names the suite the changelog does.
sed -e "s/@SUITE@/$distribution/" -e "s/@ARCH@/$arch/" "$packaging/postinst.in" >"$tree/DEBIAN/postinst"
! grep -n '@[A-Z_]*@' "$tree/DEBIAN/postinst" || fail "postinst.in has a field this script doesn't fill."
chmod 0755 "$tree/DEBIAN/postinst"
install -m 0755 "$packaging/postrm" "$tree/DEBIAN/postrm"
for script in postinst postrm; do
    said=$(sh -n "$tree/DEBIAN/$script" 2>&1) || fail "$script isn't a shell script sh can read: $said"
done
printf '/etc/apport/report-ignore/reqly\n' >"$tree/DEBIAN/conffiles"
size=$(find "$tree" -path "$tree/DEBIAN" -prune -o -printf '%y %s\n' |
    awk '{ total += ($1 == "f") ? int(($2 + 1023) / 1024) : 1 } END { print total }')
sed -e "s/@VERSION@/$version/" -e "s/@ARCH@/$arch/" -e "s/@INSTALLED_SIZE@/$size/" \
    "$packaging/control.in" >"$tree/DEBIAN/control"
! grep -n '@[A-Z_]*@' "$tree/DEBIAN/control" || fail "control.in has a field this script doesn't fill."
(cd "$tree" && find . -path ./DEBIAN -prune -o -type f -printf '%P\n' | LC_ALL=C sort |
    xargs -d '\n' md5sum) >"$tree/DEBIAN/md5sums"
chmod 0644 "$tree/DEBIAN/control" "$tree/DEBIAN/conffiles" "$tree/DEBIAN/md5sums"

# Every folder and program is 0755, and every other file 0644.
odd=$(find "$tree" \( -type d ! -perm 0755 \) -o \( -type f ! -perm 0755 ! -perm 0644 \) -o ! -type d ! -type f)
[[ -z $odd ]] || fail "These don't have the modes a package's files should: $odd"
programs=$(cd "$tree" && find . -type f -perm 0755 -printf '%P\n' | LC_ALL=C sort | tr '\n' ' ')
expected='DEBIAN/postinst DEBIAN/postrm usr/bin/reqly usr/lib/reqly/reqly usr/lib/reqly/swift-backtrace'
expected+=' usr/libexec/reqly/reqly-trust '
[[ $programs == "$expected" ]] || fail "The programs are $programs"
find "$tree" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
# md5sums lists every file, as it is now, which dpkg --verify and debsums check once it's installed.
listed=$(wc -l <"$tree/DEBIAN/md5sums")
files=$(find "$tree" -path "$tree/DEBIAN" -prune -o -type f -print | wc -l)
(cd "$tree" && md5sum --quiet --strict -c DEBIAN/md5sums) && [[ $listed -eq $files ]] ||
    fail "md5sums doesn't match the package's $files files, $listed of which it lists."

# The package, with xz at level 6, as Debian's default, since Ubuntu's dpkg uses zstd otherwise.
deb=reqly_${version}_$arch.deb
dpkg-deb --build --root-owner-group -Zxz -z6 "$tree" "$tmp/$deb" >/dev/null
mkdir -p "$out"
mv -f "$tmp/$deb" "$tmp/$debug" "$out/"
megabytes() { awk '{ printf "%.1f MB", $1 / 1e6 }'; }
echo "$out/$deb: $(stat -c %s "$out/$deb" | megabytes), $(( size / 1024 )) MiB installed"
build=$(readelf -n "$lib/reqly" | sed -n 's/.*Build ID: //p')
echo "$out/$debug: $(stat -c %s "$out/$debug" | megabytes), for build ID $build"
echo "Swift $swift and ICU $icu, as the licenses list has them; no RUNPATH; $appID"
echo "Its keyring's newest key or signature: $(date -u -d "@$newest" '+%F %T') UTC, $newest"
