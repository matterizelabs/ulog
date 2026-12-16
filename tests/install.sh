#!/bin/bash
# A private mount namespace keeps installer tests away from host units and users.
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v bwrap >/dev/null || ! bwrap --ro-bind / / --unshare-user --uid 0 --gid 0 -- true 2>/dev/null; then
    echo 'SKIP installer sandbox (bubblewrap and user namespaces required)'
    exit 0
fi
bwrap --ro-bind / / --unshare-user --uid 0 --gid 0 --unshare-net --dev /dev \
    --tmpfs /tmp --ro-bind "$PWD" /tmp/checkout --chdir /tmp/checkout --tmpfs /run --tmpfs /var \
    --tmpfs /usr/lib/systemd/system --tmpfs /etc/udev --tmpfs /opt -- bash -seu <<'SANDBOX'
mkdir -p /etc/udev/rules.d /opt/bin /opt/etc /opt/lib
export ULOG_BIN_DIR=/opt/bin ULOG_LIB_DIR=/opt/lib ULOG_ETC_DIR=/opt/etc
# User management, network and systemd belong to the host, not this test.
id() { return 0; }
usermod() { :; }
userdel() { :; }
udevadm() { :; }
systemctl() { echo "$*" >> /tmp/systemctl; }
install() {
    local -a args=()
    while (( $# )); do
        case $1 in -o|-g) shift 2 ;; *) args+=("$1"); shift ;; esac
    done
    command install "${args[@]}"
}
curl() {
    if [[ $* == *releases/latest* ]]; then echo '{"tag_name": "v1.3.0"}'; return; fi
    [[ $3 == */v1.3.0/* && $4 == -o ]] || return 1
    command install -D "${3#*/v1.3.0/}" "$5"
}
export -f id usermod userdel udevadm systemctl install curl
printf 'DEVICE=/dev/ttyACM1\n' > /opt/etc/ulog.conf
chmod 640 /opt/etc/ulog.conf
touch /opt/bin/{ulog-export,ulog-genconfig}
if ULOG_VERSION=v1.2.0 bash < install.sh > /tmp/legacy; then exit 1; fi
grep -q 'requires v1.3.0' /tmp/legacy
bash < install.sh > /tmp/installation
if grep -q '^reload ' /tmp/systemctl; then echo 'FAIL: sent new reload signal to legacy process'; exit 1; fi
grep -Fxq 'restart ulog.service ulog-genconfig.path' /tmp/systemctl
[[ $(ls -A /opt/bin) == ulog ]] || { echo 'FAIL: legacy binaries installed'; exit 1; }
grep -Fxq 'ExecStart=/opt/bin/ulog run' /usr/lib/systemd/system/ulog.service
grep -Fxq 'ExecStart=/opt/bin/ulog genconfig' /usr/lib/systemd/system/ulog-genconfig.service
grep -Fxq 'PathModified=/opt/etc/ulog.d' /usr/lib/systemd/system/ulog-genconfig.path
(unset ULOG_LIB_DIR ULOG_ETC_DIR ULOG_BIN_DIR; /opt/bin/ulog status | grep -q ttyACM1; /opt/bin/ulog export --help >/dev/null; /opt/bin/ulog genconfig)
grep -Fxq 'reload ulog.service' /tmp/systemctl
bash uninstall.sh > /tmp/uninstall
[[ ! -e /opt/bin/ulog && ! -e /opt/lib/ulog-export.sh && -d /var/log/ulog ]]
echo 'PASS piped installation, upgrade, generated units and uninstall in sandbox'
SANDBOX
