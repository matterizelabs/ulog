#!/bin/bash
# The worker holds the directory lock across every segment and index update.
update_index() {
    local segment=$1 end=$2 index=$LOG_DIR/session.index tmp input=/dev/null
    [[ ! -e $index ]] || input=$index
    tmp=$(mktemp "$index.XXXXXX") || return 1
    if gawk -F'|' -v OFS='|' -v id="$SESSION" -v path="$segment" -v end="$end" '
        /^#/ {print; next}
        $1 == id {
            found = 1
            if (path != "") $5 = $5 "," path
            $3 = end
        }
        $1 != id && $3 == "ongoing" {$3 = "interrupted"}
        {print}
        END {
            if (!NR) print "# session_id|start_time|end_time|device_identity|files"
            if (!found && path == "") exit 1
            if (!found) print id, ENVIRON["START"], end, ENVIRON["IDENTITY"], path
        }
    ' "$input" > "$tmp" && chmod 0640 "$tmp" && mv -T -- "$tmp" "$index"; then
        return 0
    fi
    rm -f -- "$tmp"
    return 1
}

prune_segments() {
    local index=$LOG_DIR/session.index tmp expired cutoff current path
    [[ -f $index ]] || return 0
    cutoff=$(date -d "$RETENTION_DAYS days ago" +%F) || return 1
    current=$(readlink "$LOG_DIR/current" || :)
    tmp=$(mktemp "$index.XXXXXX") || return 1
    expired=$tmp.expired
    # Publish a complete index before deleting anything. Never glob the log tree.
    if ! gawk -F'|' -v OFS='|' -v cutoff="$cutoff" -v expired="$expired" '
        /^#/ || NF != 5 {print; next}
        {
            n = split($5, files, ","); keep = ""
            for (i = 1; i <= n; i++) {
                f = files[i]
                active = ($3 == "ongoing" && i == n && (!ENVIRON["SESSION"] || $1 == ENVIRON["SESSION"]))
                if (!active && substr(f,1,10) < cutoff &&
                    f ~ /^[0-9-]{10}\/[0-9-]{10}_[0-9-]{8}(\.[a-zA-Z0-9]{6})?\.log$/) {
                    print f > expired
                } else keep = keep (keep ? "," : "") f
            }
            if (keep != "") {$5 = keep; print}
        }
    ' "$index" > "$tmp" || ! chmod 0640 "$tmp" || ! mv -T -- "$tmp" "$index"; then
        rm -f -- "$tmp" "$expired"
        return 1
    fi
    if [[ -f $expired ]]; then
        while IFS= read -r path; do
            [[ ! -L $LOG_DIR/${path%/*} ]] || return 1
            if [[ $path == "$current" ]]; then rm -f -- "$LOG_DIR/current" || return 1; fi
            rm -f -- "$LOG_DIR/$path" || return 1
        done < "$expired"
        rm -f -- "$expired"
    fi
}

check_storage() {
    local free used
    local RETENTION_DAYS=${RETENTION_DAYS:-0} MAX_LOG_MB=${MAX_LOG_MB:-0} MIN_FREE_MB=${MIN_FREE_MB:-128}
    if [[ -n ${ULOG_LIMITS_FILE:-} ]]; then
        read -r RETENTION_DAYS MAX_LOG_MB MIN_FREE_MB < "$ULOG_LIMITS_FILE" || return 1
        [[ $RETENTION_DAYS =~ ^[0-9]{1,9}$ && $MAX_LOG_MB =~ ^[0-9]{1,9}$ && $MIN_FREE_MB =~ ^[0-9]{1,9}$ ]] || return 1
    fi
    if [[ ${1:-} != pressure ]] && (( ${RETENTION_DAYS:-0} > 0 )); then
        prune_segments || return 1
    fi
    if (( ${MIN_FREE_MB:-128} > 0 )); then
        free=$(df -B1 --output=avail -- "$LOG_DIR") || return 1
        free=${free##*$'\n'}
        if (( free < ${MIN_FREE_MB:-128} * 1048576 )); then
            echo "ulog: free space below reserve for $LOG_DIR" >&2
            return 1
        fi
    fi
    if (( ${MAX_LOG_MB:-0} > 0 )); then
        used=$(du -sb -- "$LOG_DIR") || return 1
        if (( ${used%%$'\t'*} >= MAX_LOG_MB * 1048576 )); then
            echo "ulog: storage limit reached for $LOG_DIR" >&2
            return 1
        fi
    fi
}

new_segment() {
    local day=$1 dir=$LOG_DIR/$1 file vendor product serial
    [[ $day =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && ! -L $dir ]] || return 1
    check_storage || return 1
    mkdir -p -- "$dir" || return 1
    file=$(mktemp --suffix=.log "$dir/$(date +%F_%H-%M-%S).XXXXXX") || return 1
    IFS=: read -r vendor product serial <<< "$IDENTITY"
    printf '#ULOG:SESSION_ID=%s\n#ULOG:SESSION_START=%s\n#ULOG:DEVICE=%s\n#ULOG:VENDOR_ID=%s\n#ULOG:PRODUCT_ID=%s\n#ULOG:SERIAL=%s\n' \
        "$SESSION" "$START" "$DEVICE" "$vendor" "$product" "$serial" > "$file" || return 1
    chmod 0640 "$file" || return 1
    update_index "$day/${file##*/}" ongoing || return 1
    ln -sfnT -- "$day/${file##*/}" "$LOG_DIR/current" || return 1
    printf '%s\n' "$file"
}

close_session() {
    update_index '' "$(date -Iseconds)"
}

# Bash variables cannot carry NUL bytes. Keep serial payloads inside GNU awk.
capture_stream() {
    LC_ALL=C exec gawk '
        BEGIN {day = ENVIRON["DAY"]; file = ENVIRON["FILE"]; check = systime() + 30}
        {
            # Reading a rotated path with getline changes RT.
            terminator = RT
            now = systime()
            if (now >= check) {
                if (system("bash \"$ULOG_LIB_DIR/ulog-storage.sh\" pressure") != 0) exit 1
                check = now + 30
            }
            today = strftime("%Y-%m-%d", now)
            if (today != day) {
                if (close(file) != 0 && written) exit 1
                cmd = "bash \"$ULOG_LIB_DIR/ulog-storage.sh\" " today
                if ((cmd | getline file) != 1 || close(cmd) != 0) exit 1
                day = today
            }
            printf "%s %s%s", strftime("%b %d %H:%M:%S", now), $0, terminator >> file
            if (fflush(file) != 0) exit 1
            written = 1
        }
        END {if (written && close(file) != 0) exit 1}
    '
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    set -u
    if [[ $1 == pressure ]]; then check_storage pressure; else new_segment "$1"; fi
fi
