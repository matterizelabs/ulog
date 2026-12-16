#!/bin/bash
source src/ulog-storage.sh
export LOG_DIR=$tmp/limits
mkdir -p "$LOG_DIR/2020-01-01" "$LOG_DIR/2020-01-02"
old=2020-01-01/2020-01-01_00-00-00.log
active=2020-01-02/2020-01-02_00-00-00.log
printf 'first\n' > "$LOG_DIR/$old"
printf 'second\n' > "$LOG_DIR/$active"
ln -s "$active" "$LOG_DIR/current"
printf 'sid|start|ongoing|id|%s,%s\n' "$old" "$active" > "$LOG_DIR/session.index"
check_storage || fail 'default limits rejected capture'
[[ -f $LOG_DIR/$old ]] || fail 'default deletion'
RETENTION_DAYS=7 check_storage
[[ ! -e $LOG_DIR/$old && -f $LOG_DIR/$active ]] || fail 'retention did not protect current file'
[[ $(<"$LOG_DIR/session.index") == "sid|start|ongoing|id|$active" ]] || fail 'stale retained index'
truncate -s 2M "$LOG_DIR/$active"
MAX_LOG_MB=1 reject check_storage
MIN_FREE_MB=999999999 reject check_storage
[[ -f $LOG_DIR/$active ]] || fail 'pressure removed current file'
printf 'sid|start|end|id|%s\n' "$active" > "$LOG_DIR/session.index"
RETENTION_DAYS=7 MAX_LOG_MB=1 check_storage || fail 'closed current file blocked recovery'
[[ ! -e $LOG_DIR/$active && ! -L $LOG_DIR/current ]] || fail 'expired link or file survived'
source src/ulog-common.sh
printf 'DEVICE=/dev/ttyUSB0\nRETENTION_DAYS=-1\n' > "$ULOG_ETC_DIR/ulog.conf"
reject load_config
printf 'DEVICE=/dev/ttyUSB0\nRETENTION_DAYS=7\nMAX_LOG_MB=500\nMIN_FREE_MB=100\n' > "$ULOG_ETC_DIR/ulog.conf"
load_config
[[ $RETENTION_DAYS:$MAX_LOG_MB:$MIN_FREE_MB == 7:500:100 ]] || fail 'storage configuration'
echo 'PASS safe retention, storage limits and config validation'
