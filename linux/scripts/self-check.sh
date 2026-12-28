#!/bin/bash
# Runs Reqly's self-check headless, as `linux/scripts/app.sh self-check` does in its container:
#   linux/scripts/self-check.sh <program> [reqly options]
# Reqly runs with a new scratch folder as its home and every XDG folder, on a session bus of its
# own (dbus-run-session), on a virtual X screen (xvfb-run), with GSettings in memory, and with its
# own files and stand-ins for everything of yours it could change: your desktop's proxy settings,
# its certificate's trust and key, and the secrets. It captures only on 127.0.0.1, and lets no
# devices on the network in. The options given here come after those, so they can choose the
# parts, such as --smoke-parts window,events, or change any of them. Prints the report, and exits
# with Reqly's status: 0 when every part passed. The parts find the scripts and saved sessions
# they use in the checkout this script is in, and keep their pictures in $REQLY_PICTURES when it
# names a folder, and otherwise in the scratch folder, which goes. While some of the parts'
# steps run, what Reqly writes to its standard error goes to a file in the scratch folder,
# printed as the step ends; if Reqly crashes meanwhile, this prints the file, with Swift's report
# of the crash. Run through the package's launcher, /usr/bin/reqly, Reqly has Swift write that
# report to the Crashes folder in its state folder instead, here the scratch folder's, so after a
# crash this prints what's there too. With REQLY_POISON_FREED_MEMORY=1 (app.sh's
# --poison-freed-memory), glibc fills all the memory Reqly frees, including what its per-thread
# cache would have kept as it was, so using memory after it's freed crashes Reqly nearly every
# time, rather than now and then.
set -euo pipefail

if [[ $# -lt 1 || $1 == -h || $1 == --help ]]; then
    sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//' >&2
    exit 2
fi
program=$1
shift
REQLY_CHECKOUT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
export REQLY_CHECKOUT

scratch=$(mktemp -d "${TMPDIR:-/tmp}/reqly-self-check.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
export HOME=$scratch/home XDG_CONFIG_HOME=$scratch/config XDG_DATA_HOME=$scratch/data \
    XDG_STATE_HOME=$scratch/state XDG_CACHE_HOME=$scratch/cache XDG_RUNTIME_DIR=$scratch/runtime
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
# Nothing of a desktop this may run in: its bus, its screens or its settings.
unset DBUS_SESSION_BUS_ADDRESS DISPLAY WAYLAND_DISPLAY XDG_CURRENT_DESKTOP
export GSETTINGS_BACKEND=memory GDK_BACKEND=x11
# dpkg's variables, which point dpkg-query at another database: the updates part puts databases
# with a newer Reqly in these folders, which the dpkg-query Reqly runs must never read.
export DPKG_ADMINDIR=$scratch/dpkg-elsewhere DPKG_ROOT=$scratch/dpkg-root

poison=()
[[ ${REQLY_POISON_FREED_MEMORY:-} != 1 ]] ||
    poison=(env MALLOC_PERTURB_=165 GLIBC_TUNABLES=glibc.malloc.tcache_count=0)

report=$scratch/report.txt
status=0
dbus-run-session -- xvfb-run --auto-servernum --server-args="-screen 0 1280x800x24 -nolisten tcp" \
    ${poison[@]+"${poison[@]}"} "$program" --smoke "$report" \
    --settings-file "$scratch/Settings.json" --rules-file "$scratch/Rules.json" \
    --connections-file "$scratch/Connections.json" --protobuf-file "$scratch/Protobuf.json" \
    --devices-file "$scratch/Devices.json" --sessions-folder "$scratch/Sessions" \
    --crash-reports-folder "$scratch/Crashes" \
    --proxy-settings-stand-in "$scratch/ProxySettings.json" --proxy-restore-file "$scratch/ProxyRestore.json" \
    --root-stand-in "$scratch/Root.dat" --root-file "$scratch/Certificate.dat" \
    --secrets-stand-in "$scratch/Secrets.json" \
    --allows-network-devices no --checks-for-updates no --has-seen-welcome yes --port 9191 \
    "$@" || status=$?
# A crash: what a part kept of the standard error, with Swift's report, and the report the
# launcher had Swift write in its Crashes folder, $XDG_STATE_HOME/reqly/Crashes, before the
# scratch folder goes.
if ((status > 128)); then
    for file in "$scratch"/standard-error-*.txt "$XDG_STATE_HOME"/reqly/Crashes/*; do
        [[ -f $file && -s $file ]] || continue
        echo "self-check.sh: Reqly ended with status $status; ${file#"$scratch"/}:" >&2
        cat "$file" >&2
        [[ -z $(tail -c 1 "$file") ]] || echo >&2
    done
fi
if [[ -s $report ]]; then
    cat "$report"
else
    echo "self-check.sh: Reqly wrote no report, and ended with status $status" >&2
    ((status != 0)) || status=1
fi
exit "$status"
