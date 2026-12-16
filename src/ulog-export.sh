#!/bin/bash
set -euo pipefail
readonly LOG_BASE=/var/log/ulog
lib=${ULOG_LIB_DIR:-/usr/lib/ulog}
[[ -f $lib/ulog-common.sh ]] || lib=$(dirname "${BASH_SOURCE[0]}")
# shellcheck source=/dev/null
source "$lib/ulog-common.sh"

log_error() { echo "ulog $action: $*" >&2; }
die() { log_error "$*"; exit 1; }
usage() {
    echo 'Usage: ulog sessions [NAME] [filters]
       ulog export [NAME] [filters] [output]
Filters: --vendor ID --product ID --serial PREFIX --session ID[,ID...]
Use NAME or --device NAME for one device. Sessions default to all devices.
Output:  --output FILE --no-header
Without filters or sessions, export the latest session for NAME.
IDs use MMDD-HHMM-xxxxxxxx. Unique prefixes of at least four hex digits work.'
}

# Scan each index once. Keep only metadata, never serial data, in Bash.
select_sessions() {
    local dir device sid start end identity files v p serial row prefix latest=''
    local -a dirs=("$LOG_BASE"/*) prefixes=()
    local -A matches=()
    if [[ -n $name ]]; then
        [[ $name =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.+-]*$ ]] || die 'Invalid device name'
        dirs=("$LOG_BASE/$name")
        if load_config 2>/dev/null && [[ -n ${DIRS[$name]:-} ]]; then
            dirs=("${DIRS[$name]}")
        fi
    fi
    if [[ -n $ids ]]; then
        [[ -n $name && $ids != *, ]] || die '--session requires a device and valid IDs'
        IFS=, read -ra prefixes <<< "$ids"
        for prefix in "${prefixes[@]}"; do
            [[ $prefix =~ ^[0-9]{4}-[0-9]{4}-[0-9a-f]{4,8}$ ]] || die "Invalid session: $prefix"
        done
    fi
    for dir in "${dirs[@]}"; do
        [[ -f $dir/session.index ]] || continue
        [[ ! -L $dir && ! -L $dir/session.index && -r $dir/session.index ]] || die "Cannot read $dir/session.index"
        device=${dir##*/}
        while IFS='|' read -r sid start end identity files || [[ -n $sid ]]; do
            [[ -n $sid && $sid != '#'* ]] || continue
            IFS=: read -r v p serial <<< "$identity"
            [[ -z $vendor || $v == "$vendor" ]] || continue
            [[ -z $product || $p == "$product" ]] || continue
            [[ $serial == "$serial_prefix"* ]] || continue
            row="$device|$sid|$start|$end|$identity|$files"
            if [[ -n $ids ]]; then
                for prefix in "${prefixes[@]}"; do
                    [[ $sid == "$prefix"* ]] || continue
                    [[ -z ${matches[$prefix]:-} ]] || die "Ambiguous session: $prefix"
                    matches[$prefix]=$row
                done
            elif [[ $list == true || -n $vendor$product$serial_prefix ]]; then
                rows+=("$row")
            else
                latest=$row
            fi
        done < "$dir/session.index"
    done
    if [[ -n $latest ]]; then rows+=("$latest"); fi
    for prefix in "${prefixes[@]}"; do
        [[ -n ${matches[$prefix]:-} ]] || die "Session not found: $prefix"
        rows+=("${matches[$prefix]}")
    done
    (( ${#rows[@]} )) || die 'No matching sessions'
}

list_sessions() {
    local row dev sid start end identity files previous=''
    local -a paths
    for row in "${rows[@]}"; do
        IFS='|' read -r dev sid start end identity files <<< "$row"
        if [[ $dev != "$previous" ]]; then
            printf '=== Device: %s ===\n%-18s %-25s %-25s %-24s %s\n' "$dev" SESSION START END IDENTITY FILES
            previous=$dev
        fi
        IFS=, read -ra paths <<< "$files"
        printf '%-18s %-25s %-25s %-24s %d file(s)\n' "$sid" "$start" "$end" "$identity" "${#paths[@]}"
    done
}

duration() {
    local start end elapsed
    [[ $2 != interrupted ]] || { echo unknown; return; }
    start=$(date -d "$1" +%s) || return 1
    if [[ $2 == ongoing ]]; then end=$(date +%s); else end=$(date -d "$2" +%s) || return 1; fi
    elapsed=$((end - start))
    if (( elapsed < 0 )); then echo unknown; return; fi
    printf '%dh %dm %ds' "$((elapsed / 3600))" "$((elapsed / 60 % 60))" "$((elapsed % 60))"
}

export_sessions() {
    local row dev sid start end identity files path file
    local -a paths
    for row in "${rows[@]}"; do
        IFS='|' read -r dev sid start end identity files <<< "$row"
        [[ -n $files && $files != *, ]] || die "Invalid file list for $sid"
        IFS=, read -ra paths <<< "$files"
        if [[ $no_header == false ]]; then
            printf 'ULOG SESSION EXPORT\nSession ID:    %s\nDevice:        %s\nIdentity:      %s\nStarted:       %s\nEnded:         %s\nDuration:      %s\nFiles:         %d\n\n' \
                "$sid" "$dev" "$identity" "$start" "$end" "$(duration "$start" "$end")" "${#paths[@]}"
        fi
        for path in "${paths[@]}"; do
            file=$LOG_BASE/$dev/$path
            [[ $path =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2}/)?[a-zA-Z0-9_.-]+\.log$ && -f $file && $(realpath -- "$file") == "$file" ]] || die "Missing or invalid log: $file"
            # GNU sed preserves NUL bytes and a missing final newline.
            LC_ALL=C sed -e '/^#ULOG:/d' -e '/^# ULOG_/d' -- "$file"
        done
    done
}

main() {
    local list=false all=false no_header=false name='' ids='' output='' vendor='' product='' serial_prefix=''
    local -a rows=()
    local action=$1
    shift
    if [[ $action == sessions ]]; then list=true; fi
    if [[ -n ${1:-} && $1 != -* ]]; then name=$1; shift; fi
    while (( $# )); do
        case $1 in
            --all) all=true ;;
            --no-header) no_header=true ;;
            -h|--help) usage; return ;;
            --device|--session|--vendor|--product|--serial|--output)
                [[ -n ${2:-} && $2 != --* ]] || die "Missing value for $1"
                case $1 in
                    --device) [[ -z $name ]] || die 'Specify one device'; name=$2 ;;
                    --session) ids=$2 ;;
                    --vendor) vendor=$2 ;;
                    --product) product=$2 ;;
                    --serial) serial_prefix=$2 ;;
                    --output) output=$2 ;;
                esac
                shift ;;
            *) die "Unknown option: $1" ;;
        esac
        shift
    done
    if [[ $all == true && ( $list != true || -n $name ) ]]; then die 'Use --all only with ulog sessions and no device'; fi
    if [[ $list == true ]]; then
        [[ -z $output && $no_header == false ]] || die 'Output options require ulog export'
    elif [[ -z $name$vendor$product$serial_prefix ]]; then
        usage >&2; exit 1
    fi
    select_sessions
    if [[ $list == true ]]; then
        list_sessions
    elif [[ -z $output ]]; then
        export_sessions
    else
        local target
        target=$(realpath -m -- "$output")
        [[ $target != "$LOG_BASE"/* && ! -L $output && ( ! -e $output || -f $output ) ]] || die "Unsafe output: $output"
        temp=$(mktemp -- "$output.XXXXXX")
        trap 'rm -f -- "$temp"' EXIT
        export_sessions > "$temp"
        mv -T -- "$temp" "$output"
        trap - EXIT
        echo "ulog export: Exported to $output" >&2
    fi
}

main "$@"
