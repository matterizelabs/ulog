#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -r -- "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
reject() { if "$@" >"$tmp/out" 2>"$tmp/error"; then fail "accepted $*"; fi; }
log_error() { echo "$*" >&2; }
# No root privileges needed for fixtures. Keep permission checks real.
stat() {
    if [[ $1 == -c && $2 == %u ]]; then echo 0; else command stat "$@"; fi
}
export ULOG_ETC_DIR=$tmp/etc
mkdir -p "$ULOG_ETC_DIR/ulog.d"
(
source src/ulog-common.sh
validate_device /dev/serial/by-id/usb-FTDI_FT232R_123-if00-port0 || fail 'stable serial path'
reject validate_device /dev/serial/by-id/../other
reject validate_log_dir /var/log/elsewhere
reject validate_log_dir /var/log/ulog/a/b
reject validate_baud 09600
umask 027
printf 'DEVICE=/dev/ttyACM0\nBAUD=9600\n' > "$ULOG_ETC_DIR/ulog.conf"
load_config
[[ ${PORTS[ttyACM0]} == /dev/ttyACM0 && ${RATES[ttyACM0]} == 9600 ]] || fail 'global config'
printf 'DEVICE=/dev/ttyUSB0\n' > "$ULOG_ETC_DIR/ulog.d/a.conf"
load_config
[[ ${#PORTS[@]} == 1 && ${RATES[a]} == 9600 && ${DIRS[a]} == /var/log/ulog/ttyUSB0 ]] || fail 'drop-in defaults'
cp "$ULOG_ETC_DIR/ulog.d/"{a,b}.conf
reject load_config
printf 'DEVICE=/dev/ttyUSB1\nLOG_DIR=/var/log/ulog/ttyUSB0\n' > "$ULOG_ETC_DIR/ulog.d/b.conf"
reject load_config
chmod 666 "$ULOG_ETC_DIR/ulog.d/b.conf"
reject load_config
rm "$ULOG_ETC_DIR/ulog.d/b.conf"
# Exercise stdin mode up to, but never through, the privilege boundary.
awk '/^\[\[ \$EUID/ {exit} {print}' install.sh | bash || fail 'piped install'
echo 'PASS configuration and installer startup'
)
bash tests/install.sh
(source tests/capture.sh)
(source tests/storage.sh)
(source tests/cli.sh)
if command -v socat >/dev/null; then
    (source tests/serial.sh)
else
    echo 'SKIP PTY tests (install socat)'
fi
