#!/bin/bash
set -euo pipefail

readonly ULOG_ETC_DIR="${ULOG_ETC_DIR:-/etc}"
readonly ULOG_BIN_DIR="${ULOG_BIN_DIR:-/usr/bin}"
readonly ULOG_LIB_DIR="${ULOG_LIB_DIR:-/usr/lib/ulog}"
_ulog_common="$ULOG_LIB_DIR/ulog-common.sh"
[[ -f $_ulog_common ]] || _ulog_common="$(dirname "${BASH_SOURCE[0]}")/ulog-common.sh"
# shellcheck source=/dev/null
source "$_ulog_common"
log_error() { echo "ulog genconfig: ERROR: $*" >&2; }

atomic_write() {
    local target=$1 tmp
    tmp=$(mktemp "${target}.XXXXXX")
    printf '%s\n' "$2" > "$tmp"
    chmod 0644 "$tmp"
    mv -T -- "$tmp" "$target"
}

main() {
    [[ $EUID == 0 ]] || { log_error 'Run as root'; exit 1; }
    load_config
    local group groups='' name device rules=''
    for group in uucp dialout tty; do
        if getent group "$group" >/dev/null; then groups+=" $group"; fi
    done
    local service
    read -r -d '' service <<EOF || true
[Unit]
Description=USB Serial Logger
After=local-fs.target

[Service]
Type=simple
ExecStart=$ULOG_BIN_DIR/ulog run
ExecReload=/bin/kill -USR1 \$MAINPID
KillMode=mixed
Restart=on-failure
RestartSec=5
Environment=ULOG_ETC_DIR=$ULOG_ETC_DIR ULOG_LIB_DIR=$ULOG_LIB_DIR
User=ulog
Group=ulog
SupplementaryGroups=$groups
UMask=0027
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ReadWritePaths=/var/lib/ulog /var/log/ulog
CapabilityBoundingSet=
NoNewPrivileges=yes
PrivateDevices=no
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
RestrictRealtime=yes
LockPersonality=yes
RestrictSUIDSGID=yes
RemoveIPC=yes

[Install]
WantedBy=multi-user.target
EOF
    atomic_write /usr/lib/systemd/system/ulog.service "$service"
    for name in "${!PORTS[@]}"; do
        device=${PORTS[$name]}
        # Stable by-id links already use the distribution's serial groups.
        [[ $device == /dev/tty* ]] || continue
        rules+="ACTION==\"add\", KERNEL==\"${device##*/}\", GROUP=\"ulog\", MODE=\"0660\", TAG+=\"systemd\", ENV{SYSTEMD_WANTS}=\"ulog.service\""$'\n'
    done
    atomic_write /etc/udev/rules.d/99-ulog.rules "$rules"
    install -dm750 -o ulog -g ulog /var/lib/ulog /var/lib/ulog/sessions /var/log/ulog
    udevadm control --reload-rules
    systemctl daemon-reload
    # The installer restarts the old process, which may not handle SIGUSR1.
    if [[ ${ULOG_INSTALLING:-0} != 1 ]] && systemctl is-active --quiet ulog.service; then
        systemctl reload ulog.service
    fi
}

main "$@"
