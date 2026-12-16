#!/bin/bash
set -euo pipefail

ULOG_BIN_DIR="${ULOG_BIN_DIR:-/usr/bin}"
ULOG_LIB_DIR="${ULOG_LIB_DIR:-/usr/lib/ulog}"
ULOG_ETC_DIR="${ULOG_ETC_DIR:-/etc}"
ULOG_CHECKSUMS="${ULOG_CHECKSUMS:-}"
ULOG_VERSION="${ULOG_VERSION:-}"

red()    { printf '\033[0;31m%s\033[0m\n' "$*"; }
green()  { printf '\033[0;32m%s\033[0m\n' "$*"; }
yellow() { printf '\033[0;33m%s\033[0m\n' "$*"; }
info()   { printf '\033[0;34m%s\033[0m\n' "$*"; }
die()    { red "Error: $1"; exit 1; }

SRC_DIR=
if [[ -n ${BASH_SOURCE[0]:-} ]]; then
    SRC_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
fi

[[ $EUID -eq 0 ]] || die "this script must be run as root (use sudo)"
command -v systemctl &>/dev/null || die "systemd is required"
for dir in "$ULOG_BIN_DIR" "$ULOG_LIB_DIR" "$ULOG_ETC_DIR"; do
    [[ $dir =~ ^/[a-zA-Z0-9_.-]+(/[a-zA-Z0-9_.-]+)*$ && $dir != *..* ]] || die "Invalid installation directory: $dir"
done
for c in gawk flock stty realpath runuser; do
    command -v "$c" &>/dev/null || die "$c is required (install gawk, util-linux and coreutils)"
done

if [[ -z $SRC_DIR || ! -f "$SRC_DIR/src/ulog.sh" ]]; then
    info "Fetching ulog ${ULOG_VERSION:-latest}..."
    command -v curl &>/dev/null || die "curl is required"
    if [[ -z "$ULOG_VERSION" ]]; then
        ULOG_VERSION="$(curl -fsSL https://api.github.com/repos/matterizelabs/ulog/releases/latest | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1)"
        [[ -n "$ULOG_VERSION" ]] || die "failed to determine latest release"
        info "Latest release: $ULOG_VERSION"
    fi
    [[ $ULOG_VERSION =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[a-zA-Z0-9.-]+)?$ ]] || die 'Expected a release tag such as v1.3.0'
    [[ ! $ULOG_VERSION =~ ^v(0\.|1\.[012]\.) ]] || die 'This installer requires v1.3.0 or later. For older versions, use the installer from that checkout.'
    ULOG_RAW="https://raw.githubusercontent.com/matterizelabs/ulog/$ULOG_VERSION"
    SRC_DIR="$(mktemp -d)"
    trap 'rm -rf "$SRC_DIR"' EXIT
    for f in src/ulog.sh src/ulog-genconfig.sh src/ulog-export.sh src/ulog-common.sh src/ulog-storage.sh src/ulog.conf \
             services/ulog-genconfig.path services/ulog-genconfig.service; do
        curl --create-dirs -fsSL "$ULOG_RAW/$f" -o "$SRC_DIR/$f" || die "failed to download $f"
    done
fi

if [[ -n "$ULOG_CHECKSUMS" ]]; then
    checksums=$(realpath "$ULOG_CHECKSUMS")
    (cd "$SRC_DIR" && sha256sum -c "$checksums") || die "checksum verification failed"
    green "checksum verification passed"
fi

info "Installing ulog..."

if ! id -u ulog &>/dev/null; then
    useradd -r -s /sbin/nologin -d /nonexistent -c "ulog service account" ulog
fi
for group in uucp dialout tty; do
    if getent group "$group" &>/dev/null; then
        usermod -aG "$group" ulog
    fi
done

for module in common storage export genconfig; do
    install -Dm644 "$SRC_DIR/src/ulog-$module.sh" "$ULOG_LIB_DIR/ulog-$module.sh"
done
install -Dm755 "$SRC_DIR/src/ulog.sh" "$ULOG_BIN_DIR/ulog"
if [[ $ULOG_LIB_DIR != /usr/lib/ulog || $ULOG_ETC_DIR != /etc || $ULOG_BIN_DIR != /usr/bin ]]; then
    sed -i "2i export ULOG_LIB_DIR=$ULOG_LIB_DIR ULOG_ETC_DIR=$ULOG_ETC_DIR ULOG_BIN_DIR=$ULOG_BIN_DIR" "$ULOG_BIN_DIR/ulog"
fi

if [[ ! -e $ULOG_ETC_DIR/ulog.conf ]]; then
    install -Dm640 -o root -g ulog "$SRC_DIR/src/ulog.conf" "$ULOG_ETC_DIR/ulog.conf"
fi
install -dm750 -o root -g ulog "$ULOG_ETC_DIR/ulog.d"

install -Dm644 "$SRC_DIR/services/ulog-genconfig.path" /usr/lib/systemd/system/ulog-genconfig.path
install -Dm644 "$SRC_DIR/services/ulog-genconfig.service" /usr/lib/systemd/system/ulog-genconfig.service
if [[ $ULOG_BIN_DIR != /usr/bin || $ULOG_ETC_DIR != /etc ]]; then
    sed -i "s|/usr/bin/ulog |$ULOG_BIN_DIR/ulog |" /usr/lib/systemd/system/ulog-genconfig.service
    sed -i "s|=/etc/ulog|=$ULOG_ETC_DIR/ulog|" /usr/lib/systemd/system/ulog-genconfig.path
fi
if [[ -f /usr/lib/systemd/system/ulog-rollover.timer ]]; then
    systemctl disable --now ulog-rollover.timer
    rm -f /usr/lib/systemd/system/ulog-rollover.{timer,service}
fi

install -dm750 -o ulog -g ulog /var/log/ulog
install -dm750 -o ulog -g ulog /var/lib/ulog
install -dm750 -o ulog -g ulog /var/lib/ulog/sessions

info "Generating systemd service and udev rules..."
export ULOG_ETC_DIR ULOG_BIN_DIR ULOG_LIB_DIR
ULOG_INSTALLING=1 "$ULOG_BIN_DIR/ulog" genconfig
rm -f -- "$ULOG_BIN_DIR/ulog-export" "$ULOG_BIN_DIR/ulog-genconfig"
systemctl enable ulog.service ulog-genconfig.path
systemctl restart ulog.service ulog-genconfig.path

echo
green "ulog installed."
echo
info "Config: $ULOG_ETC_DIR/ulog.d/*.conf, or $ULOG_ETC_DIR/ulog.conf when no drop-ins exist (root:ulog 0640)"
