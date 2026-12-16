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

new_segment() {
    local day=$1 dir=$LOG_DIR/$1 file vendor product serial
    [[ $day =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && ! -L $dir ]] || return 1
    mkdir -p -m 0750 -- "$dir" || return 1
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
        BEGIN {day = ENVIRON["DAY"]; file = ENVIRON["FILE"]}
        {
            now = systime()
            today = strftime("%Y-%m-%d", now)
            if (today != day) {
                if (close(file) != 0 && written) exit 1
                cmd = "bash \"$ULOG_LIB_DIR/ulog-storage.sh\" " today
                if ((cmd | getline file) != 1 || close(cmd) != 0) exit 1
                day = today
            }
            printf "%s %s%s", strftime("%b %d %H:%M:%S", now), $0, RT >> file
            if (fflush(file) != 0) exit 1
            written = 1
        }
        END {if (written && close(file) != 0) exit 1}
    '
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    set -u
    new_segment "$1"
fi
