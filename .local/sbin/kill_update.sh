#!/usr/bin/env bash
# Unwedge the pop-upgrade daemon when it is stuck in its 100% CPU busy loop.
#
#   sudo kill_update.sh          # verify the signature, then SIGKILL
#   kill_update.sh -n            # report only, no root needed
#   sudo kill_update.sh -f       # SIGKILL without checking the signature
#
# Pop!_OS 22.04 ships pop-upgrade 1.0.0~...~f2903ce, whose D-Bus handlers call
# futures::executor::block_on() on tokio I/O from inside #[tokio::main]. Every
# call drains tokio's 128-unit cooperative scheduling budget, which never
# refills; after ~5 release checks it hits zero, every poll returns Pending and
# self-wakes, and the main thread re-polls forever on one core making no
# syscalls. The D-Bus event loop is starved, so clients hang and SIGTERM is
# never seen -- SIGKILL is the only way out. See pop-os/upgrade#401 and #404.
#
# The daemon is D-Bus activated (Type=dbus, BusName=com.system76.PopUpgrade),
# so killing it is cheap: the next client starts a fresh one with a full budget.
# Delete this script once a pop-upgrade newer than f2903ce reaches jammy; the
# upstream fix is pop-os/upgrade#420, merged 2026-12-07.
set -euo pipefail

WINDOW=${WINDOW:-5}       # sampling window in seconds
dry=0 force=0

while getopts ':nfh' opt; do
    case $opt in
        n) dry=1 ;;
        f) force=1 ;;
        h) sed -n '2,7p' "$0" | sed 's/^# \?//'; exit 0 ;;
        *) echo "unknown option -$OPTARG (try -h)" >&2; exit 2 ;;
    esac
done

pid=$(systemctl show pop-upgrade.service -p MainPID --value)
if [[ -z $pid || $pid == 0 ]]; then
    echo "pop-upgrade daemon is not running -- nothing to do."
    exit 0
fi

# /proc/<pid>/stat: strip through the comm field, which is parenthesised and may
# contain spaces. State is then field 1, utime 12, stime 13.
sample() { sed 's/.*) //' "/proc/$pid/stat" | awk '{print $1, $12, $13}'; }

read -r state0 u0 s0 <<<"$(sample)"
echo "pop-upgrade daemon pid $pid, state $state0 -- sampling ${WINDOW}s..."
sleep "$WINDOW"
read -r state1 u1 s1 <<<"$(sample)"

du=$(( u1 - u0 )) ds=$(( s1 - s0 ))
pct=$(( (du + ds) * 100 / (WINDOW * 100) ))
echo "  user ${du} ticks, system ${ds} ticks  (~${pct}% of one core)"

# The wedge is a pure userspace spin: ~100% user time and almost no system time.
# Real apt/dpkg work is I/O heavy and always shows system time, so that ratio is
# what separates the bug from a daemon doing its job.
wedged=0
if [[ $state0 == R && $state1 == R ]] \
   && (( du >= WINDOW * 90 )) && (( ds <= WINDOW * 5 )); then
    wedged=1
fi

if (( wedged )); then
    echo "  -> matches the known busy-loop signature (pop-os/upgrade#401)."
elif (( force )); then
    echo "  -> does NOT match the busy-loop signature, but -f was given."
else
    echo "  -> does not match the busy-loop signature; leaving it alone."
    echo "     Re-run with -f if you want it killed anyway."
    exit 1
fi

(( dry )) && { echo "Dry run, nothing killed."; exit 0; }

if [[ $EUID -ne 0 ]]; then
    echo -e "\e[1;41mThis script must be run as root to kill the daemon.\e[0m"
    exit 1
fi

# Refuse to interrupt a real transaction; a half-killed upgrade is far worse
# than a spinning daemon.
if pgrep -af '/usr/bin/pop-upgrade (release upgrade|recovery)' >/dev/null \
   || fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1; then
    echo -e "\e[1;41mAn upgrade or package transaction is in flight -- refusing to kill.\e[0m"
    exit 1
fi

echo -n "Killing daemon $pid... "
systemctl kill -s SIGKILL pop-upgrade.service
echo done.

# Clients blocked on the reply that never came are orphaned; dropping them lets
# pop-upgrade-notify.timer re-arm on its normal daily schedule.
if clients=$(pgrep -f '/usr/bin/pop-upgrade release check'); then
    for c in $clients; do
        echo -n "Killing orphaned client $c... "
        kill -9 "$c" 2>/dev/null && echo done. || echo "already gone."
    done
fi
