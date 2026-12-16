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
    local rc previous='' last
    exec {dirfd}<"$LOG_DIR" || return 1
    flock -n "$dirfd" || { log_error "$LOG_DIR already in use"; return 1; }
    exec {tty}<>"$DEVICE" || return 1
    flock -n "$tty" || { log_error "$DEVICE already in use"; return 1; }
    stty raw cs8 -parenb -cstopb -echo -crtscts clocal "$baud" <&"$tty" || return 1
    export IDENTITY SESSION START DAY FILE
    IDENTITY=$(get_device_identity "$DEVICE") || return 1
    if [[ -s $LOG_DIR/session.index ]]; then
        last=$(tail -n 1 -- "$LOG_DIR/session.index") || return 1
        IFS='|' read -r _ _ _ previous _ <<< "$last"
        if [[ $last != '#'* && -n $previous && $previous != "$IDENTITY" ]]; then
            echo "ulog[$name]: WARNING: device identity changed from $previous to $IDENTITY" >&2
        fi
    fi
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

reload_config() {
    load_config || return 1
    # Existing writers pick up the new policy without closing their serial ports.
    printf '%s %s %s\n' "$RETENTION_DAYS" "$MAX_LOG_MB" "$MIN_FREE_MB" > "$ULOG_LIMITS_FILE.tmp" &&
        mv -T -- "$ULOG_LIMITS_FILE.tmp" "$ULOG_LIMITS_FILE"
}

supervise() {
    local name reload=0 stopping=0
    export ULOG_LIMITS_FILE=$STATE_DIR/limits
    reload_config || return 1
    trap 'stopping=1' TERM INT
    trap 'reload=1' HUP USR1
    while (( !stopping )); do
        if (( reload )); then
            reload=0
            reload_config || log_error 'Could not apply configuration reload'
        fi
        for name in "${!pids[@]}"; do
            if [[ ${signatures[$name]} != "${PORTS[$name]:-}|${RATES[$name]:-}|${DIRS[$name]:-}" ]] ||
                ! kill -0 "${pids[$name]}" 2>/dev/null; then
                stop_worker "$name"
            fi
        done
        for name in "${!PORTS[@]}"; do
            [[ -z ${pids[$name]:-} ]] || continue
            worker "$name" "${PORTS[$name]}" "${RATES[$name]}" "${DIRS[$name]}" &
            pids[$name]=$!
            signatures[$name]="${PORTS[$name]}|${RATES[$name]}|${DIRS[$name]}"
        done
        sleep 1
    done
    for name in "${!pids[@]}"; do stop_worker "$name"; done
}

probe_directory() {
    local probe rc=0
    probe=$(mktemp -- "$1/.ulog-check.XXXXXX") || return 1
    printf 'ulog\n' > "$probe" || rc=1
    rm -f -- "$probe" || return 1
    return "$rc"
}

show_status() {
    local mode=$1 name pid state port baud dir file modified age bytes rc=0 tool
    if [[ $mode == doctor ]]; then
        for tool in gawk flock stty stat mktemp df du realpath sed grep date od tr tail; do
            command -v "$tool" >/dev/null || { log_error "Missing dependency: $tool"; rc=1; }
        done
        probe_directory "$STATE_DIR" || { log_error "Cannot write $STATE_DIR"; rc=1; }
    fi
    load_config || return 1
    printf '%-18s %-22s %-8s %-12s %-10s %s\n' NAME DEVICE BAUD STATE LAST_DATA FILE_BYTES
    for name in "${!PORTS[@]}"; do
        state=stopped age=- bytes=-
        if [[ -r $STATE_DIR/$name.status ]] &&
            IFS='|' read -r pid state port baud dir < "$STATE_DIR/$name.status" &&
            [[ $pid =~ ^[0-9]+$ && -d /proc/$pid && $port == "${PORTS[$name]}" && $baud == "${RATES[$name]}" && $dir == "${DIRS[$name]}" ]]; then
            file=$dir/current
            if [[ $state == connected ]]; then
                if [[ ! -f $file ]] || ! modified=$(stat -Lc %Y -- "$file"); then
                    state=error
                else
                    bytes=$(stat -Lc %s -- "$file")
                    state=idle
                    if LC_ALL=C grep -aqm1 -v '^#ULOG:' "$file"; then
                        age=$(( $(date +%s) - modified ))
                        if (( age <= 30 )); then state=capturing; fi
                        age+=s
                    fi
                fi
            fi
        else
            state=stopped
        fi
        printf '%-18s %-22s %-8s %-12s %-10s %s\n' "$name" "${PORTS[$name]}" "${RATES[$name]}" "$state" "$age" "$bytes"
        if [[ $mode == doctor ]]; then
            [[ $state == capturing || $state == idle ]] || rc=1
            port=${PORTS[$name]}
            dir=${DIRS[$name]}
            if [[ ! -c $port || ! -r $port || ! -w $port ]]; then
                log_error "$name: missing or inaccessible serial device $port"
                rc=1
            fi
            probe_directory "$dir" || { log_error "$name: cannot write $dir"; rc=1; }
            LOG_DIR=$dir check_storage pressure || rc=1
        fi
    done
    return "$rc"
}

live_log() {
    local dir=$1 target='' followed='' tail_pid='' stopping=0
    trap 'stopping=1; if [[ -n ${tail_pid:-} ]]; then kill "$tail_pid" 2>/dev/null || :; wait "$tail_pid" 2>/dev/null || :; fi' INT TERM
    while (( !stopping )); do
        if target=$(readlink -f -- "$dir/current" 2>/dev/null) && [[ -f $target ]]; then
            if [[ $target != "$followed" ]]; then
                if [[ -n $tail_pid ]]; then
                    sleep 0.2
                    kill "$tail_pid" 2>/dev/null || :
                    wait "$tail_pid" 2>/dev/null || :
                    tail_pid=''
                fi
                if [[ -n $followed ]]; then
                    tail -n +1 -f -- "$target" &
                else
                    tail -n 10 -f -- "$target" &
                fi
                tail_pid=$!
                followed=$target
            fi
        fi
        if [[ -n $tail_pid ]] && ! kill -0 "$tail_pid" 2>/dev/null; then
            wait "$tail_pid" 2>/dev/null || :
            tail_pid=''
            followed=''
        fi
        sleep 0.2
    done
    if [[ -n $tail_pid ]]; then
        kill "$tail_pid" 2>/dev/null || :
        wait "$tail_pid" 2>/dev/null || :
    fi
}

usage() {
    echo 'Usage: ulog ACTION [arguments]
  ulog status                    Show device and capture state
  ulog doctor                    Check service access, dependencies and storage
  ulog live NAME                 Follow a device across log rotation
  ulog sessions [NAME] [filters] List matching sessions
  ulog export [NAME] [options]   Export logs to stdout or --output FILE
  ulog run                       Run the capture supervisor in the foreground
  ulog genconfig                 Regenerate systemd and udev configuration as root'
}

main() {
    local action=${1:-help} name=${2:-}
    case $action in
        help|-h|--help) usage; return ;;
        sessions|export) exec bash "$ULOG_LIB_DIR/ulog-export.sh" "$@" ;;
        run|genconfig|status|doctor|live) ;;
        *) log_error "Unknown action: $action"; usage >&2; return 1 ;;
    esac
    if [[ $name == --help || $name == -h ]]; then usage; return; fi
    if [[ $action == live ]]; then
        [[ $# == 2 && $name =~ ^[[:alnum:]_][[:alnum:]_.+-]*$ ]] || { log_error 'Usage: ulog live NAME'; return 1; }
        load_config || return 1
        [[ -n ${DIRS[$name]:-} ]] || { log_error "Unknown device: $name"; return 1; }
        live_log "${DIRS[$name]}"
        return
    fi
    [[ $# == 1 ]] || { log_error "Usage: ulog $action"; return 1; }
    case $action in
        run) supervise ;;
        genconfig) exec bash "$ULOG_LIB_DIR/ulog-genconfig.sh" ;;
        doctor)
            if (( EUID == 0 )); then exec runuser -u ulog -- /bin/bash "$0" doctor; fi
            show_status doctor ;;
        status) show_status status ;;
    esac
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
