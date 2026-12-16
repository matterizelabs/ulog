#!/bin/bash
export ULOG_LIB_DIR=$tmp/bin ULOG_ETC_DIR=$tmp/cli-etc
export -f stat
base=$tmp/logs
mkdir -p "$ULOG_LIB_DIR" "$ULOG_ETC_DIR/ulog.d" "$base/ttyUSB0" "$base/ttyUSB1" "$tmp/states"
for src in ulog.sh ulog-common.sh ulog-storage.sh ulog-export.sh ulog-genconfig.sh; do
    awk -v tmp="$tmp" '{gsub("/var/log/ulog", tmp "/logs"); gsub("/var/lib/ulog/sessions", tmp "/states"); print}' "src/$src" > "$ULOG_LIB_DIR/$src"
done
cli() { bash "$ULOG_LIB_DIR/ulog.sh" "$@"; }
exporter() { cli export "$@"; }
cli --help | grep 'genconfig' >/dev/null || fail 'missing action help'
cli | grep 'ulog run' >/dev/null || fail 'bare ulog should show help'
cli genconfig --help | grep 'ulog genconfig' >/dev/null || fail 'genconfig help'
reject cli run unexpected
reject cli live
reject cli status extra
reject cli invalid
printf 'DEVICE=/dev/ttyUSB0\n' > "$ULOG_ETC_DIR/ulog.d/sensor.conf"
chmod 640 "$ULOG_ETC_DIR/ulog.d/sensor.conf"
index=$base/ttyUSB0/session.index
printf '%s\n' '0120-1830-a1b2c3d4|2026-01-20T18:30:00+00:00|ongoing|10c4:ea60:1234|a.log,b.log' > "$index"
cp "$index" "$base/ttyUSB1/session.index"
printf '#ULOG:SESSION_ID=0120-1830-a1b2c3d4\nfirst\000line\n' > "$base/ttyUSB0/a.log"
printf 'last' > "$base/ttyUSB0/b.log"
printf 'other device\n' > "$base/ttyUSB1/a.log"
: > "$base/ttyUSB1/b.log"
printf 'first\000line\nlast' > "$tmp/expected"
exporter --vendor 10c4 --device ttyUSB0 --no-header > "$tmp/result"
cmp "$tmp/expected" "$tmp/result" || fail 'binary output or combined filter'
exporter --device ttyUSB0 --session 0120-1830-a1b2 --no-header --output "$tmp/result"
cmp "$tmp/expected" "$tmp/result" || fail 'prefix output'
cli export sensor --no-header > "$tmp/result"
cmp "$tmp/expected" "$tmp/result" || fail 'config alias'
cli sessions sensor | grep '0120-1830-a1b2c3d4' >/dev/null || fail 'session list'
cli sessions --vendor 10c4 > "$tmp/all"
[[ $(grep -c '0120-1830-a1b2c3d4' "$tmp/all") == 2 ]] || fail 'filtered session list'
reject cli sessions sensor --vendor ffff
reject cli sessions sensor unexpected
cli sessions --help | grep 'ulog sessions' >/dev/null || fail 'sessions help'
cli export sensor > "$tmp/header"
grep -aq '^Duration:' "$tmp/header" || fail 'export duration missing'
reject exporter --device ttyUSB0 --no-header --output /dev/full
reject exporter --device ttyUSB0 --output "$base/ttyUSB0/a.log"
reject exporter --device
printf '%s\n' '0120-1830-a1b2c3d5|2026-01-20T18:30:00+00:00|ongoing|10c4:ea60:1234|missing.log' >> "$index"
reject exporter --device ttyUSB0 --session 0120-1830-a1b2
reject exporter --device ttyUSB0 --output "$tmp/result"
reject exporter --vendor 10c4 --output "$tmp/result"
cmp "$tmp/expected" "$tmp/result" || fail 'failed export replaced output'
reject exporter --device ttyUSB0 --vendor ffff
cli status | grep -q stopped || fail 'dead worker'
reject cli doctor
printf '%s|connected|/dev/ttyUSB0|115200|%s\n' "$$" "$base/ttyUSB0" > "$tmp/states/sensor.status"
ln -s a.log "$base/ttyUSB0/current"
cli status | grep -q capturing || fail 'active writer'
(
    source "$ULOG_LIB_DIR/ulog.sh"
    load_config() { PORTS=([sensor]="$tmp/missing-tty"); DIRS=([sensor]="$base/ttyUSB0"); RATES=([sensor]=115200); }
    printf '%s|connected|%s|115200|%s\n' "$$" "$tmp/missing-tty" "$base/ttyUSB0" > "$STATE_DIR/sensor.status"
    reject show_status doctor
    grep -q 'missing-tty' "$tmp/error" || fail 'doctor missed missing port'
    load_config() { PORTS=([sensor]=/dev/null); DIRS=([sensor]="$base/ttyUSB0"); RATES=([sensor]=115200); }
    printf '%s|connected|/dev/null|115200|%s\n' "$$" "$base/ttyUSB0" > "$STATE_DIR/sensor.status"
    show_status doctor >/dev/null || fail 'doctor rejected working device and storage'
    chmod 555 "$base/ttyUSB0"
    if (( EUID != 0 )); then reject show_status doctor; fi
    chmod 755 "$base/ttyUSB0"
    command() { if [[ $* == '-v gawk' ]]; then return 1; fi; builtin command "$@"; }
    reject show_status doctor
    grep -q gawk "$tmp/error" || fail 'doctor missed dependency'
)
printf '%s|connected|/dev/ttyUSB0|115200|%s\n' "$$" "$base/ttyUSB0" > "$tmp/states/sensor.status"
touch -d '2 minutes ago' "$base/ttyUSB0/a.log"
cli status | grep -q idle || fail 'idle writer'
# Some tail builds keep following the old target when a symlink is replaced.
real_tail=$(command -v tail)
mkdir "$tmp/alt-bin"
printf '#!/bin/bash\nargs=()\nfor arg; do [[ $arg == -F ]] && arg=-f; args+=("$arg"); done\nexec %q "${args[@]}"\n' "$real_tail" > "$tmp/alt-bin/tail"
chmod +x "$tmp/alt-bin/tail"
PATH="$tmp/alt-bin:$PATH" timeout 2 bash "$ULOG_LIB_DIR/ulog.sh" live sensor > "$tmp/live" 2> "$tmp/live-err" &
follower=$!
for _ in {1..40}; do grep -aq first "$tmp/live" && break; sleep .02; done
ln -sfnT b.log "$base/ttyUSB0/current"
wait "$follower" || [[ $? == 124 ]]
grep -aq last "$tmp/live" || fail 'live missed a rotated log'
mkdir "$base/sensor"
printf '0120-1830-00000000|start|end|old|old.log\n' > "$base/sensor/session.index"
cli sessions sensor | grep '0120-1830-a1b2c3d4' >/dev/null || fail 'old directory masks configured device'
echo 'PASS exports, atomic output, filtering, aliases, live rotation and health'
