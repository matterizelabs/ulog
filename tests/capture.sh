#!/bin/bash
# Sourced from run.sh in a subshell, so all storage stays in its temporary tree.
[[ -e src/ulog-storage.sh ]] || fail 'no checked storage writer'
export ULOG_LIB_DIR=$PWD/src
source src/ulog.sh
export LOG_DIR=$tmp/log DEVICE=/dev/ttyUSB0 IDENTITY=10c4:ea60:TEST SESSION=0120-1830-a1b2c3d4 START=2026-01-20T18:30:00+00:00
mkdir "$LOG_DIR"
export DAY=2026-01-20
FILE=$(new_segment "$DAY")
export FILE
printf 'old\n' >> "$FILE"
printf 'new\000bytes\nlast' | capture_stream
[[ $(find "$LOG_DIR" -name '*.log' | wc -l) == 2 ]] || fail 'midnight did not rotate'
grep -aFq old "$FILE" || fail 'old log missing'
grep -aFq last "$LOG_DIR/current" || fail 'writer did not flush final record'
grep -q 'ongoing|10c4:ea60:TEST|2026-01-20/.*\.log,.*\.log' "$LOG_DIR/session.index" || fail 'lost previous path'
# Simulate a power failure by leaving the first session open.
SESSION=0120-1830-a1b2c3d5
DAY=$(date +%F)
FILE=$(new_segment "$DAY")
grep -q 'a1b2c3d4|.*|interrupted|' "$LOG_DIR/session.index" || fail 'stale ongoing session'
printf 'partial' | DAY=2026-01-01 capture_stream
[[ $(tail -c 1 "$LOG_DIR/current") == l ]] || fail 'rollover invented a newline'
for i in {1..30}; do printf '# %080d\n' "$i"; done >> "$LOG_DIR/session.index"
cp "$LOG_DIR/session.index" "$tmp/before"
if (trap '' XFSZ; ulimit -f 1; close_session) 2> "$tmp/write-error"; then fail 'partial index reported success'; fi
cmp "$tmp/before" "$LOG_DIR/session.index" || fail 'partial index replaced original'
close_session
if printf 'lost\n' | FILE=/dev/full capture_stream 2> "$tmp/full"; then fail 'writer ignored ENOSPC'; fi
[[ $(retry_delay 1) == 1 && $(retry_delay 2) == 2 && $(retry_delay 100) == 60 ]] || fail 'backoff'
readlink() { return 1; }
[[ $(get_device_identity /dev/ttyS0) == unknown:unknown:unknown ]] || fail 'identity lookup failure'
unset -f readlink
printf 'PASS rotation, crash recovery, write failures and retries\n'
