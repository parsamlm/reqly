#!/bin/sh
# Checks the answers DebianVersion's tests hold, linux/Tests/AppSetupTests/DebianVersions.txt,
# against dpkg's own order, as CI's linux-package runs it on Ubuntu 24.04, Ubuntu 26.04 and
# Debian 13:
#   linux/scripts/check-debian-versions.sh [--write] <answers>
# The answers are every pair of the versions below, a line each, as "<a> <lt|eq|gt> <b>", which
# dpkg --compare-versions says is true. It fails when a line differs from dpkg's answer, or when the
# file doesn't have exactly those pairs. With --write, it writes the file from dpkg's answers, as
# after a version is added here. It needs only dpkg.
set -eu

write=no
if [ "${1:-}" = --write ]; then
    write=yes
    shift
fi
[ $# -eq 1 ] || {
    echo "Usage: check-debian-versions.sh [--write] <answers>" >&2
    exit 2
}
answers=$1

# Reqly's own, a release's, a beta's, a release candidate's and CI's, and others that show each
# of dpkg's rules: epochs, revisions, a tilde before anything, letters before other characters,
# digits as numbers, and the end.
versions='
0.9.9-1
1.0
1.0-1
1.00-1
1.0.0
1.0.0-0
1.0.0-1
1.0.0-1.1
1.0.0-1~bpo1
1.0.0-1ubuntu1
1.0.0-2
1.0.0-10
1.0.0~-1
1.0.0~~-1
1.0.0~~ci7-1
1.0.0~~ci42-1
1.0.0~~ci1234-1
1.0.0~a-1
1.0.0~A-1
1.0.0~beta.1-1
1.0.0~beta.2-1
1.0.0~beta.10-1
1.0.0~dev-1
1.0.0~rc.1-1
1.0.0+1-1
1.0.0+dfsg-1
1.0.0.1-1
1.0.0a-1
1.0-1-1
1.0.1~~ci7-1
1.0.1-1
1.1.0~beta.1-1
1.1.0-1
1.9.0-1
1.10.0-1
10.0.0-1
1:0.1-1
1:1.0.0-1
2:0.1-1
'

compute() {
    echo "# dpkg's answers for linux/scripts/check-debian-versions.sh's versions, which it writes and checks."
    rest=$versions
    for a in $versions; do
        rest=${rest#*"
$a
"}
        rest="
$rest"
        for b in $rest; do
            if dpkg --compare-versions "$a" lt "$b"; then
                echo "$a lt $b"
            elif dpkg --compare-versions "$a" eq "$b"; then
                echo "$a eq $b"
            else
                echo "$a gt $b"
            fi
        done
    done
}

if [ $write = yes ]; then
    compute >"$answers"
    echo "Wrote $(grep -vc '^#' "$answers") answers to $answers."
    exit 0
fi

computed=$(mktemp)
trap 'rm -f "$computed"' EXIT
compute >"$computed"
if ! diff -u "$computed" "$answers"; then
    echo "$answers differs from dpkg's answers, above: dpkg's are the lines with -." >&2
    exit 1
fi
echo "dpkg $(dpkg-query -W -f='${Version}' dpkg) agrees with all $(grep -vc '^#' "$answers") answers in $answers."
