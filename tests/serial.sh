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
pair
await grep -q '|connected|' "$STATE_DIR/test.status"
[[ $old != "$(readlink "$tmp/serial/current")" ]] || fail 'reconnect reused the log'
printf 'new-session\n' > "$tmp/out"
await grep -aq 'new-session' "$tmp/serial/current"
kill "$logger"; wait "$logger"; logger=''
flock -n "$tmp/in" true || fail 'port still held'
if grep -q ongoing "$tmp/serial/session.index"; then fail 'unclosed session'; fi
echo 'PASS serial PTY capture, exclusive port, reconnect and shutdown'
