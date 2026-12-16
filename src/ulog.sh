#!/bin/bash
set -uo pipefail
umask 027
export ULOG_LIB_DIR=${ULOG_LIB_DIR:-/usr/lib/ulog}
if [[ ! -f $ULOG_LIB_DIR/ulog-common.sh ]]; then
    ULOG_LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
fi
# shellcheck source=/dev/null
source "$ULOG_LIB_DIR/ulog-common.sh" || exit 1
# shellcheck source=/dev/null
source "$ULOG_LIB_DIR/ulog-storage.sh" || exit 1
STATE_DIR=/var/lib/ulog/sessions
log_error() { echo "ulog: ERROR: $*" >&2; }

get_device_identity() {
    local tty path vendor product serial
    tty=$(readlink -f -- "$1") || tty=''
    path=$(readlink -f "/sys/class/tty/${tty##*/}/device") || path=''
    while [[ $path == /sys/devices/* ]]; do
        if [[ -r $path/idVendor && -r $path/idProduct ]]; then
            vendor=$(<"$path/idVendor")
            product=$(<"$path/idProduct")
            serial=''
            if [[ -r $path/serial ]]; then serial=$(<"$path/serial"); fi
            serial=${serial//[[:cntrl:][:space:]:|]/}
            printf '%s:%s:%s\n' "${vendor:-unknown}" "${product:-unknown}" "${serial:-unknown}"
            return
        fi
        path=${path%/*}
    done
    echo unknown:unknown:unknown
}

retry_delay() {
    if (( $1 > 6 )); then echo 60; else echo "$((1 << ($1 - 1)))"; fi
}

worker_state() {
    local file=$STATE_DIR/$name.status
    printf '%s|%s|%s|%s|%s\n' "$BASHPID" "$1" "$DEVICE" "$baud" "$LOG_DIR" > "$file.tmp" &&
        mv -T -- "$file.tmp" "$file" || log_error "Cannot publish status for $name"
}

capture() {
    local rc
    exec {dirfd}<"$LOG_DIR" || return 1
    flock -n "$dirfd" || { log_error "$LOG_DIR already in use"; return 1; }
    exec {tty}<>"$DEVICE" || return 1
    flock -n "$tty" || { log_error "$DEVICE already in use"; return 1; }
    stty raw -echo -crtscts clocal "$baud" <&"$tty" || return 1
    export IDENTITY SESSION START DAY FILE
    IDENTITY=$(get_device_identity "$DEVICE") || return 1
    START=$(date -Iseconds) || return 1
    DAY=${START%%T*}
    SESSION=$(date +%m%d-%H%M)-$(od -An -N4 -tx1 /dev/urandom | tr -d '[:space:]') || return 1
    FILE=$(new_segment "$DAY") || return 1
    echo "ulog[$name]: $DEVICE $IDENTITY session $SESSION logging to $FILE"
    capture_stream <&"$tty" &
    writer=$!
    worker_state connected
    if (( stopping )); then kill "$writer" 2>/dev/null; fi
    wait "$writer"; rc=$?
    if (( stopping )); then wait "$writer" 2>/dev/null || :; fi
    writer=''
    close_session || return 1
    return "$rc"
}

worker() {
    local name=$1 baud=$3 writer='' stopping=0 failures=0 started rc delay
    export DEVICE=$2 LOG_DIR=$4
    trap 'stopping=1; if [[ -n $writer ]]; then kill "$writer" 2>/dev/null || :; fi' TERM INT
    trap '' USR1
    while (( !stopping )); do
        if [[ ! -c $DEVICE ]]; then
            worker_state waiting
            until [[ -c $DEVICE ]] || (( stopping )); do sleep 1; done
            (( stopping )) && break
        fi
        started=$SECONDS
        # Limit the lifetime of both locks to one capture attempt.
        local tty='' dirfd=''
        mkdir -p -- "$LOG_DIR" && capture
        rc=$?
        if [[ -n $tty ]]; then exec {tty}>&-; fi
        if [[ -n $dirfd ]]; then exec {dirfd}<&-; fi
        (( stopping )) && break
        if (( SECONDS - started >= 60 )); then failures=0; fi
        ((++failures))
        delay=$(retry_delay "$failures")
        log_error "$name: capture ended (status $rc), retry $failures in ${delay}s"
        worker_state error
        for ((i=0; i<delay && !stopping; i++)); do
            [[ -c $DEVICE ]] || break
            sleep 1
        done
    done
    worker_state stopped
}

declare -A pids=() signatures=()
stop_worker() {
    local pid=${pids[$1]}
    kill "$pid" 2>/dev/null || :
    wait "$pid" 2>/dev/null || :
    unset 'pids[$1]' 'signatures[$1]'
}

supervise() {
    local name reload=0 stopping=0 limits
    load_config || return 1
    trap 'stopping=1' TERM INT
    trap 'reload=1' HUP USR1
    while (( !stopping )); do
        if (( reload )); then
            reload=0
            load_config || log_error 'Rejected reload, keeping previous configuration'
        fi
        limits=$RETENTION_DAYS:$MAX_LOG_MB:$MIN_FREE_MB
        for name in "${!pids[@]}"; do
            if [[ ${signatures[$name]} != "${PORTS[$name]:-}|${RATES[$name]:-}|${DIRS[$name]:-}|$limits" ]] ||
                ! kill -0 "${pids[$name]}" 2>/dev/null; then
                stop_worker "$name"
            fi
        done
        for name in "${!PORTS[@]}"; do
            [[ -z ${pids[$name]:-} ]] || continue
            worker "$name" "${PORTS[$name]}" "${RATES[$name]}" "${DIRS[$name]}" &
            pids[$name]=$!
            signatures[$name]="${PORTS[$name]}|${RATES[$name]}|${DIRS[$name]}|$limits"
        done
        sleep 1
    done
    for name in "${!pids[@]}"; do stop_worker "$name"; done
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    supervise
fi
