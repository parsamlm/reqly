#!/bin/bash
# Says where in Reqly's code each frame of a crash's crashed thread was: the function and the line,
# from that build's debug information. The package's program goes without it, so its frames give
# offsets and function names, such as "4  reqly  +0xf1e270  static SmokeCrash.crash(_:app:) + 835",
# which this gives as "4  reqly  static SmokeCrash.crash(_:app:) at SmokeCrash.swift:42".
#   linux/scripts/symbolicate.sh <report> [<folder, or .debug file>]
# The report is the issue's text, saved to a file, or Swift's report of the crash, a JSON file in
# ~/.local/state/reqly/Crashes, either Crash-<time>.json, which Reqly kept, or the
# reqly-<process>-<time>.json Swift wrote. The issue says Reqly's version, such as 1.0.0 in its
# "- Reqly 1.0.0, build ..." line, and the JSON's Crash-<time>.txt beside it does. That version's
# debug information is in a folder named for it, linux/.build/symbols/1.0.0, unless the second
# argument says where, or names the file: package.sh writes reqly_<package version>_<arch>.debug,
# such as reqly_1.0.0-1_arm64.debug, beside each package, and CI keeps it with the run, so put
# each release's there, in its version's folder. Of the files there, the one with the report's
# build ID is used, so it's the same build's. For a build of your own, give its program, which
# has its debug information. It needs Swift's toolchain, for its llvm-symbolizer and
# swift-demangle, readelf, and python3 for a JSON report. A report attached to an issue may come
# from anyone, so what it says is only ever read, never run, it's shown without the characters a
# terminal would act on, and its version names a folder only in Reqly's form:
# linux/scripts/check-symbolicate.sh checks that, as CI does.
set -euo pipefail

fail() {
    echo "symbolicate.sh: $*" >&2
    exit 1
}
[[ $# -ge 1 && $# -le 2 && -f $1 ]] ||
    fail "give it a crash's report: linux/scripts/symbolicate.sh <report> [<folder, or .debug file>]"
report=$1
symbols=${2:-}
root=$(cd "$(dirname "$0")/../.." && pwd)
for tool in llvm-symbolizer swift-demangle readelf; do
    command -v "$tool" >/dev/null || fail "there's no $tool. It's in Swift's toolchain, or binutils for readelf."
done

# The frames, one a line: the frame's number, its image, its offset in the image, and how it was
# reached, pc for the first, async for an async function's resume point, and ret for a return
# address, which is just past its call, maybe on the next line; then what the report said of it.
version=
build=
frames=
if [[ $(head -c 1 "$report") == "{" ]]; then
    command -v python3 >/dev/null || fail "reading Swift's JSON needs python3."
    frames=$(python3 -I - "$report" <<'EOF'
import json, re, sys

# What a terminal would act on, as an escape sequence starts with one: the C0 and C1 controls.
control = re.compile(r"[\x00-\x1f\x7f-\x9f]")
report = json.load(open(sys.argv[1], encoding="utf-8"))
images = report.get("images") or []
build = str((images[0].get("buildId") if images else None) or "")
print("build", build if re.fullmatch(r"[0-9a-f]{1,128}", build) else "")
bases = {}
for image in images:
    if image.get("name") and image.get("baseAddress"):
        bases.setdefault(image["name"], int(image["baseAddress"], 16))
thread = next((t for t in report.get("threads") or [] if t.get("crashed")), None)
for number, frame in enumerate((thread or {}).get("frames") or []):
    if frame.get("thunk"):
        continue
    image = str(frame.get("image") or "?")
    address = int(frame.get("address") or "0", 16) & 0x0000FFFFFFFFFFFF
    kind = {"programCounter": "pc", "asyncResumePoint": "async"}.get(frame.get("kind"), "ret")
    said = str(frame.get("description") or "")
    said = "" if said == "<unknown>" else said
    # A report may come from anyone, so its words stay in their fields: an image's name in one
    # word, and what it said on the rest of the line, with a ? for each control left in either.
    shown = control.sub("?", re.sub(r"\s", "?", image))
    said = control.sub("?", " ".join(said.split()))
    if image in bases and address >= bases[image]:
        print(number, shown, hex(address - bases[image]), kind, said)
    else:
        print(number, shown, "-", kind, hex(address), said)
EOF
    )
    build=$(sed -n 's/^build //p' <<<"$frames")
    frames=$(sed '/^build /d' <<<"$frames")
    beside=${report%.json}.txt
    [[ ! -f $beside ]] || version=$(sed -n '1s/^Reqly \([^ ]*\)$/\1/p' "$beside")
else
    # The issue: "- Reqly 1.0.0, build <ID>", then the crashed thread's frames, in a block, such as
    # "3  reqly  +0xf1e7ac  smokeCrashInGLib() + 43" or "7  reqly  +0x1c7868  [async]  …". Its lines
    # may end in a carriage return, as text from a browser's form does. An image's name and what a
    # frame said have a ? for each control, a byte at a time, as the C locale reads them: the C0
    # controls, and the C1 controls as UTF-8 has them.
    version=$(sed -n 's/^- Reqly \([^ ,]*\).*/\1/p' "$report" | head -n 1)
    build=$(sed -n 's/^- Reqly [^ ,]*, build \([0-9a-f]*\).*/\1/p' "$report" | head -n 1)
    frames=$(LC_ALL=C awk '
        function shown(text) {
            gsub(/[\001-\037\177]|\302[\200-\237]/, "?", text)
            return text
        }
        { sub(/\r$/, "") }
        /^Thread [0-9]+.* crashed:/ { thread = 1; next }
        thread && /^```/ { if (++fences == 2) exit; next }
        thread && fences == 1 && $1 ~ /^[0-9]+$/ && $3 ~ /^\+0x[0-9a-f]+$/ {
            kind = $1 == 0 ? "pc" : ($4 == "[async]" ? "async" : "ret")
            said = $0
            sub(/^[0-9]+  [^ ]+  \+0x[0-9a-f]+(  \[async\])?(  )?/, "", said)
            print $1, shown($2), substr($3, 2), kind, shown(said)
        }
        thread && fences == 1 && $1 ~ /^[0-9]+$/ && $3 ~ /^0x[0-9a-f]+$/ {
            print $1, shown($2), "-", ($1 == 0 ? "pc" : "ret"), $3
        }
    ' "$report")
fi
[[ -n $frames ]] || fail "$report has no frames of a crashed thread."
# The version names a folder, so it counts only in Reqly's form, such as 1.0.0 or 1.0.0-beta.1,
# as a report may come from anyone. With any other, every version's folder is looked in.
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || version=

# The debug information: the file, or of the folder's, or every version's when the report doesn't
# say its version, the one with the report's build ID.
idOf() { readelf -n "$1" 2>/dev/null | sed -n 's/.*Build ID: //p'; }
if [[ -f $symbols ]]; then
    debug=$symbols
    [[ -z $build || $(idOf "$debug") == "$build" ]] || echo "symbolicate.sh: $debug is build $(idOf "$debug")," \
        "but the report's is $build: the lines would be another build's." >&2
else
    if [[ -z $symbols ]]; then
        if [[ -n $version ]]; then
            symbols=$root/linux/.build/symbols/$version
        else
            symbols=$root/linux/.build/symbols
        fi
    fi
    [[ -d $symbols ]] ||
        fail "there's no $symbols. Put the release's .debug files there, such as reqly_1.0.0-1_arm64.debug."
    [[ -n $build ]] || fail "the report doesn't say its build ID: give the .debug file to use."
    debug=
    while IFS= read -r -d '' file; do
        if [[ $(idOf "$file") == "$build" ]]; then
            debug=$file
            break
        fi
    done < <(find -L "$symbols" -name '*.debug' -type f -print0)
    [[ -n $debug ]] || fail "no .debug file in $symbols is build $build."
fi
echo "${version:+Reqly $version, }build ${build:-unknown}, with $debug"

# A frame's offset is from where the program starts in memory, its first segment's place in the
# file, which is 0 for a program that can load anywhere, as Reqly's is.
first=$(readelf -l -W "$debug" 2>/dev/null | awk '$1 == "LOAD" { print $3; exit }')
[[ ${first:=0x0} =~ ^0x[0-9a-f]{1,16}$ ]] || fail "$debug's first segment is at $first, which isn't an address."
first=$((first & ~0xfff))
lookups=()
while read -r number image offset kind said; do
    [[ $image == reqly && $offset != - ]] || continue
    # Only a number is worked out, as bash would run what's in anything else.
    [[ $offset =~ ^0x[0-9a-f]{1,16}$ ]] || fail "frame $number's offset isn't a number: $offset"
    at=$((offset + first))
    [[ $kind != ret ]] || at=$((at - 1))
    lookups+=("$(printf '0x%x' "$at")")
done <<<"$frames"

# Each address's answers, which end in a blank line: a function's name and its place, for each
# function inlined there, then the one it was inlined into. Swift's names are made short, as
# Swift's backtracer makes them.
answers=
if [[ ${#lookups[@]} -gt 0 ]]; then
    answers=$(printf '%s\n' "${lookups[@]}" |
        llvm-symbolizer --obj="$debug" --inlines --functions=linkage --no-demangle --output-style=LLVM |
        awk '/^$/ { print "--"; next } !name { name = $0; next } { print name "\t" $0; name = "" }' |
        swift-demangle --simplified --compact)
fi

index=0
places=()
while IFS= read -r line; do
    if [[ $line == -- ]]; then
        index=$((index + 1))
        continue
    fi
    places[index]+=$line$'\n'
done <<<"$answers"

index=0
while read -r number image offset kind said; do
    if [[ $offset == - ]]; then
        echo "$number  $image  $said"
        continue
    elif [[ $image != reqly ]]; then
        echo "$number  $image  +$offset${said:+  $said}"
        continue
    fi
    found=${places[index]:-}
    index=$((index + 1))
    shown=0
    count=$(grep -c . <<<"$found" || true)
    while IFS=$'\t' read -r function place; do
        [[ -n $function ]] || continue
        file=${place%%:*}
        row=${place#*:}
        row=${row%%:*}
        [[ $function != '??' && $file != '??' && $row != 0 ]] || continue
        shown=$((shown + 1))
        inlined=
        [[ $shown -ge $count ]] || inlined='[inlined] '
        echo "$number  reqly  $inlined$function at $(basename "$file"):$row"
    done <<<"$found"
    [[ $shown -gt 0 ]] || echo "$number  reqly  +$offset${said:+  $said}"
done <<<"$frames"
