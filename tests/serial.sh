#!/bin/bash
# Exercise the real terminal flags and worker lifecycle over a pair of PTYs.
export ULOG_LIB_DIR=$PWD/src
source src/ulog.sh
STATE_DIR=$tmp/state
mkdir "$STATE_DIR"
peer='' logger=''
cleanup_ptys() {
    if [[ $logger ]]; then kill "$logger" 2>/dev/null || :; wait "$logger" || :; fi
    if [[ $peer ]]; then kill "$peer" 2>/dev/null || :; wait "$peer" || :; fi
}
trap cleanup_ptys EXIT
await() {
    for _ in {1..150}; do
        if "$@" 2>/dev/null; then return; fi
        sleep .05
    done
    fail "timeout waiting for $*"
}
pair() {
    socat "PTY,raw,echo=0,link=$tmp/in" "PTY,raw,echo=0,link=$tmp/out" 2>>"$tmp/peer-errors" &
    peer=$!
    await test -c "$tmp/in"
}
pair
# PTYs have no USB descriptors. Supply two identities across the disconnect.
get_device_identity() { printf '10c4:ea60:%s\n' "$(<"$tmp/usb-serial")"; }
echo FIRST > "$tmp/usb-serial"
(set +e; worker test "$tmp/in" 115200 "$tmp/serial") >"$tmp/worker.log" 2>&1 &
logger=$!
await grep -q '|connected|' "$STATE_DIR/test.status"
if flock -n "$tmp/in" true; then fail 'second reader acquired port'; fi
printf 'record-1\nrecord-2\000with-nul\n' > "$tmp/out"
await grep -aq 'with-nul' "$tmp/serial/current"
old=$(readlink "$tmp/serial/current")
kill "$peer"; wait "$peer" || :; peer=''
await grep -Eq '\|(waiting|error)\|' "$STATE_DIR/test.status"
grep -q 'retry 1 in 1s' "$tmp/worker.log" || fail 'lost failure count'
echo SECOND > "$tmp/usb-serial"
pair
await grep -q '|connected|' "$STATE_DIR/test.status"
grep -q 'FIRST.*SECOND' "$tmp/worker.log" || fail 'device swap was not reported'
[[ $old != "$(readlink "$tmp/serial/current")" ]] || fail 'reconnect reused the log'
printf 'new-session\n' > "$tmp/out"
await grep -aq 'new-session' "$tmp/serial/current"
kill "$logger"; wait "$logger"; logger=''
flock -n "$tmp/in" true || fail 'port still held'
if grep -q ongoing "$tmp/serial/session.index"; then fail 'unclosed session'; fi
echo 'PASS serial PTY capture, exclusive port, reconnect and shutdown'

# A second device changes settings while the first streams numbered records.
load_config() {
    PORTS=([stream]="$tmp/in" [waiting]="$tmp/not-plugged")
    DIRS=([stream]="$tmp/logs/stream" [waiting]="$tmp/other")
    RATES=([stream]=115200 [waiting]="$(<"$tmp/rate")")
    RETENTION_DAYS=0 MAX_LOG_MB=0 MIN_FREE_MB=$(<"$tmp/reserve")
}
echo 128 > "$tmp/reserve"
echo 9600 > "$tmp/rate"
(set +e; supervise) > "$tmp/service.log" 2>&1 &
logger=$!
await grep -q '|connected|' "$STATE_DIR/stream.status"
await grep -q '|waiting|' "$STATE_DIR/waiting.status"
old=$(readlink "$tmp/logs/stream/current")
echo 129 > "$tmp/reserve"
echo 19200 > "$tmp/rate"
kill -USR1 "$logger"
count=${ULOG_TEST_LINES:-50000}
seq "$count" > "$tmp/records"
cp "$tmp/records" "$tmp/out"
await grep -q " $count$" "$tmp/logs/stream/current"
await grep -q '|19200|' "$STATE_DIR/waiting.status"
[[ $(readlink "$tmp/logs/stream/current") == "$old" ]] || fail 'reload interrupted unrelated device'
MIN_FREE_MB=999999999 ULOG_LIMITS_FILE=$STATE_DIR/limits LOG_DIR=$tmp/logs/stream check_storage pressure || fail 'stale reserve after reload'
ULOG_LIB_DIR=$tmp/bin bash "$tmp/bin/ulog.sh" export stream --no-header | sed 's/^.\{16\}//' > "$tmp/payload"
cmp "$tmp/records" "$tmp/payload" || fail 'stream missing or reordered records'
kill "$logger"; wait "$logger"; logger=''
echo "PASS selective reload and $count sequential PTY records"
