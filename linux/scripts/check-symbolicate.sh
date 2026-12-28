#!/bin/bash
# Checks linux/scripts/symbolicate.sh with a build's debug information: the .debug file package.sh
# writes beside a package, as CI's linux-app-release checks the package's, or a program built with
# it. Its reports are made here for that build, with a frame at the start of smokeCrashInCore():
# Swift's JSON, as Reqly keeps it, with the version in the .txt beside it, and the issue's text,
# each of which must give that function and its line, by the .debug file given or by its version's
# folder in a copy of symbolicate.sh's checkout. Then reports made to do harm, as a report attached
# to an issue may come from anyone: an image whose name holds a command, a description and a build
# ID with a line break and a frame after it, and versions that climb out of the symbols' folder,
# which must run nothing, add no frame, and look only in the folders of Reqly's versions.
#   linux/scripts/check-symbolicate.sh <.debug file, or program>
# It needs what symbolicate.sh does: Swift's toolchain, for llvm-symbolizer and swift-demangle,
# readelf and python3.
set -euo pipefail

fail() {
    echo "check-symbolicate.sh: $*" >&2
    exit 1
}
[[ $# -eq 1 && -f $1 ]] || {
    sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//' >&2
    exit 2
}
debug=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
scripts=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
for tool in llvm-symbolizer swift-demangle readelf python3; do
    command -v "$tool" >/dev/null || fail "there's no $tool here."
done
work=$(mktemp -d "${TMPDIR:-/tmp}/reqly-symbolicate-check.XXXXXX")
trap 'rm -rf "$work"' EXIT
checks=0
ok() {
    echo "ok: $*"
    checks=$((checks + 1))
}

# The build, and smokeCrashInCore(), which never inlines, where its line is in SmokeCrash.swift: a
# frame at its start is at that line.
build=$(readelf -n "$debug" 2>/dev/null | sed -n 's/.*Build ID: //p')
[[ $build =~ ^[0-9a-f]+$ ]] || fail "$debug has no build ID."
function=$(readelf -sW "$debug" 2>/dev/null | awk '$4 == "FUNC" && !found &&
    $8 == "$s8ReqlyApp16smokeCrashInCores5NeverOyF" { found = $2 } END { print found }')
[[ -n $function ]] || fail "$debug has no smokeCrashInCore()."
smokeCrash=$scripts/../Sources/ReqlyApp/SmokeCrash.swift
line=$(grep -n '^func smokeCrashInCore() -> Never {$' "$smokeCrash" | cut -d : -f 1)
[[ -n $line ]] || fail "SmokeCrash.swift has no smokeCrashInCore()."
base=0xaaaab0000000
address=$(printf '0x%x' $((base + 0x$function)))
offset=$(printf '0x%x' $((0x$function)))
expected="0  reqly  smokeCrashInCore() at SmokeCrash.swift:$line
1  libc.so.6  +0x29d8c  __libc_start_main + 140"

# A copy of symbolicate.sh in a checkout of its own, whose linux/.build/symbols has the build's
# debug information in 1.0.0's folder, and a folder beside the checkout that has it too, which a
# version that climbs out of linux/.build/symbols would reach.
tree=$work/checkout
install -d "$tree/linux/scripts" "$tree/linux/.build/symbols/1.0.0" "$work/elsewhere"
install -m 0755 "$scripts/symbolicate.sh" "$tree/linux/scripts/"
kept=$tree/linux/.build/symbols/1.0.0/reqly_1.0.0-1_arm64.debug
ln -s "$debug" "$kept"
ln -s "$debug" "$work/elsewhere/reqly.debug"
ran=$work/ran
# Runs symbolicate.sh, which must pass, give this header, then the frames, and run nothing.
gives() {
    local what=$1 header=$2 frames=$3 said
    shift 3
    said=$(bash "$tree/linux/scripts/symbolicate.sh" "$@" 2>&1) || fail "$what: it failed: $said"
    [[ ! -e $ran ]] || fail "$what: it ran the command the report has."
    [[ $said == "$header"$'\n'"$frames" ]] ||
        fail "$what: it said"$'\n'"$said"$'\n'"rather than"$'\n'"$header"$'\n'"$frames"
}

# Swift's report, as Reqly keeps it, with the frames given, as JSON, and the build ID given.
report() {
    python3 -I - "$1" "$2" "$3" <<'EOF'
import json, sys

path, build, frames = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])
images = [
    {"name": "reqly", "buildId": build, "path": "/usr/lib/reqly/reqly", "baseAddress": "0xaaaab0000000"},
    {"name": "libc.so.6", "path": "/usr/lib/aarch64-linux-gnu/libc.so.6", "baseAddress": "0xffff80000000"},
]
for frame in frames:
    if frame.pop("based", False):
        images.append({"name": frame["image"], "baseAddress": "0xaaaab0000000"})
waiting = {"kind": "returnAddress", "address": "0xffff80001000", "image": "libc.so.6"}
threads = [{"name": "main", "frames": [waiting]}, {"crashed": True, "frames": frames}]
json.dump({"architecture": "arm64", "images": images, "threads": threads}, open(path, "w"))
EOF
}
# The frames: smokeCrashInCore()'s start, where it crashed, and libc's, which called it.
frames='[{"kind": "programCounter", "address": "'$address'", "image": "reqly",
     "description": "smokeCrashInCore() + 0"},
    {"kind": "returnAddress", "address": "0xffff80029d8c", "image": "libc.so.6",
     "description": "__libc_start_main + 140"}]'

# --- What it reads -------------------------------------------------------------------------------

install -d "$work/json" "$work/harmful"
report "$work/json/Crash-1.json" "$build" "$frames"
gives "Swift's report, with its .debug file" "build $build, with $debug" "$expected" "$work/json/Crash-1.json" \
    "$debug"
printf 'Reqly 1.0.0\nProgram: /usr/lib/reqly/reqly\n' >"$work/json/Crash-1.txt"
gives "Swift's report, by its version" "Reqly 1.0.0, build $build, with $kept" "$expected" \
    "$work/json/Crash-1.json"
ok "Swift's report gives smokeCrashInCore() at SmokeCrash.swift:$line, with its .debug file, and by its version"

issue() {
    cat <<EOF
### Crash details
- Reqly $1, build $build
- Ubuntu 24.04.3 LTS

Thread 0 "main" crashed:
\`\`\`
0  reqly  +$offset  smokeCrashInCore() + 0
1  libc.so.6  +0x29d8c  __libc_start_main + 140
\`\`\`

<sub>From Crash-1.txt.</sub>
EOF
}
issue 1.0.0 >"$work/issue.txt"
gives "the issue" "Reqly 1.0.0, build $build, with $kept" "$expected" "$work/issue.txt"
ok "the issue's text gives smokeCrashInCore() at SmokeCrash.swift:$line, by its version"

# --- What it never does ---------------------------------------------------------------------------

# An image named with a command after a blank, which bash would run as it works out an offset, for
# an image with a base and one without, and a description with a line break and such a frame
# after it, of a return address just past smokeCrashInCore()'s start.
command='BASH_VERSINFO[$(touch${IFS}'$ran')]'
python3 -I - "$command" "$address" >"$work/harmful.json" <<'EOF'
import json, sys

command, address = sys.argv[1], int(sys.argv[2], 16)
print(json.dumps([
    {"kind": "programCounter", "address": hex(address), "image": "reqly " + command, "based": True},
    {"kind": "returnAddress", "address": "0xaaaab0001000", "image": "reqly\t" + command},
    {"kind": "returnAddress", "address": hex(address + 1), "image": "reqly",
     "description": "smokeCrashInCore() + 1\n3 reqly " + command + " pc"},
]))
EOF
report "$work/harmful/Crash-1.json" "$build" "$(<"$work/harmful.json")"
shown=${command// /?}
gives "an image named with a command" "build $build, with $debug" "0  reqly?$shown  +$offset
1  reqly?$shown  0xaaaab0001000
2  reqly  smokeCrashInCore() at SmokeCrash.swift:$line" "$work/harmful/Crash-1.json" "$debug"
ok "an image named with a command, with a base and without, runs nothing, and a line break in what a frame" \
    "says adds no frame"

# A build ID with a line break and a frame after it counts as none.
report "$work/harmful/Crash-2.json" "$build"$'\n'"0 reqly $command pc" "$frames"
gives "a build ID with a frame after it" "build unknown, with $debug" "$expected" "$work/harmful/Crash-2.json" \
    "$debug"
ok "a build ID with a line break and a frame after it runs nothing, and counts as none"

# Versions that climb out of linux/.build/symbols to the folder beside the checkout, in the .txt
# beside Swift's report and in the issue, count as none, so every version's folder is looked in.
climb=../../../../elsewhere
printf 'Reqly %s\n' "$climb" >"$work/harmful/Crash-1.txt"
report "$work/harmful/Crash-1.json" "$build" "$frames"
gives "a version that climbs, beside Swift's report" "build $build, with $kept" "$expected" \
    "$work/harmful/Crash-1.json"
issue "$climb" >"$work/harmful/issue.txt"
gives "a version that climbs, in the issue" "build $build, with $kept" "$expected" "$work/harmful/issue.txt"
ok "a version that climbs out of the symbols' folder, beside Swift's report or in the issue, counts as none"

echo "check-symbolicate.sh: $checks checks passed."
