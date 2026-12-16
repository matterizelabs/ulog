#!/bin/bash
readonly BAUD_MIN=1 BAUD_MAX=4000000

parse_config() {
    local config_file="$1"

    PARSED_DEVICE=""
    PARSED_BAUD=""
    PARSED_LOG_DIR=""

    if [[ ! -f "$config_file" || -L "$config_file" || ! -r "$config_file" ]]; then
        log_error "Config file not found: $config_file"
        return 1
    fi

    local file_owner file_perms
    file_owner=$(stat -c %u "$config_file")
    file_perms=$(stat -c %a "$config_file")

    if [[ "$file_owner" != "0" ]]; then
        log_error "Config file must be owned by root: $config_file"
        return 1
    fi

    if [[ "$file_perms" != 640 && "$file_perms" != 600 ]]; then
        log_error "Config file must not be world-accessible (expected 0640): $config_file"
        return 1
    fi

    while IFS='=' read -r key value || [[ -n "$key" ]]; do
        [[ -z "$key" || "$key" =~ ^[[:space:]]*# ]] && continue
        key=$(printf '%s' "$key" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
        value=$(printf '%s' "$value" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')

        case "$key" in
            DEVICE)  PARSED_DEVICE="$value" ;;
            BAUD)    PARSED_BAUD="$value" ;;
            LOG_DIR) PARSED_LOG_DIR="$value" ;;
            RETENTION_DAYS|MAX_LOG_MB|MIN_FREE_MB)
                if [[ $config_file != "${ULOG_ETC_DIR:-/etc}/ulog.conf" || ! $value =~ ^(0|[1-9][0-9]{0,8})$ ]]; then
                    log_error "Invalid global $key in $config_file"
                    return 1
                fi
                case $key in
                    RETENTION_DAYS) days=$value ;;
                    MAX_LOG_MB) max_mb=$value ;;
                    MIN_FREE_MB) min_mb=$value ;;
                esac
                ;;
        esac
    done < "$config_file"
}

validate_device() {
    [[ $1 =~ ^/dev/tty[A-Za-z]+[0-9]*$ || $1 =~ ^/dev/serial/by-id/[[:alnum:]_.+-]+$ && ${1##*/} != .* ]]
}

validate_baud() {
    local baud="$1"
    [[ $baud =~ ^[1-9][0-9]{0,6}$ ]] || return 1
    (( baud >= BAUD_MIN && baud <= BAUD_MAX )) || return 1
}

validate_log_dir() {
    [[ $1 =~ ^/var/log/ulog/[a-zA-Z0-9_][a-zA-Z0-9_.+-]*$ && $(realpath -m -- "$1") == "$1" ]]
}

declare -A PORTS RATES DIRS
load_config() {
    local base=${ULOG_ETC_DIR:-/etc} config name port dir canonical default_baud=115200
    local days=0 max_mb=0 min_mb=128
    local -a files=("$base"/ulog.d/*.conf)
    local -A seen=() destinations=() ports=() rates=() dirs=()
    if [[ -f $base/ulog.conf ]]; then
        parse_config "$base/ulog.conf" || return 1
        default_baud=${PARSED_BAUD:-115200}
    fi
    [[ -e ${files[0]:-} ]] || files=("$base/ulog.conf")
    for config in "${files[@]}"; do
        parse_config "$config" || return 1
        port=$PARSED_DEVICE
        name=${config##*/}
        name=${name%.conf}
        [[ $config != "$base/ulog.conf" ]] || name=${port##*/}
        dir=${PARSED_LOG_DIR:-/var/log/ulog/${port##*/}}
        if [[ ! $name =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.+-]*$ ]] || ! validate_device "$port" ||
            ! validate_baud "${PARSED_BAUD:-$default_baud}" || ! validate_log_dir "$dir"; then
            log_error "Invalid name, DEVICE, BAUD or LOG_DIR in $config"
            return 1
        fi
        canonical=$(realpath -m -- "$port") || return 1
        if [[ -n ${seen[$canonical]:-} || -n ${destinations[$dir]:-} ]]; then
            log_error "Duplicate DEVICE or LOG_DIR in $config: $port, $dir"
            return 1
        fi
        seen[$canonical]=1
        destinations[$dir]=1
        ports[$name]=$port
        rates[$name]=${PARSED_BAUD:-$default_baud}
        dirs[$name]=$dir
    done
    export RETENTION_DAYS=$days MAX_LOG_MB=$max_mb MIN_FREE_MB=$min_mb
    PORTS=() RATES=() DIRS=()
    for name in "${!ports[@]}"; do
        PORTS[$name]=${ports[$name]}
        RATES[$name]=${rates[$name]}
        DIRS[$name]=${dirs[$name]}
    done
}

format_identity() {
    local identity="$1"
    local vendor product serial
    IFS=':' read -r vendor product serial <<< "$identity"
    if [[ ${#serial} -gt 8 ]]; then
        serial="${serial:0:8}"
    fi
    echo "${vendor}:${product}:${serial}"
}
