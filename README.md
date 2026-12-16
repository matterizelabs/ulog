# ulog

ulog records newline-delimited USB serial output on Linux. One systemd service supervises a worker for each configured port. Each worker locks and configures its terminal, then runs a GNU awk process that timestamps records and writes them to disk. Serial payloads stay inside that process, so embedded NUL bytes survive capture and export.

## Quick start

On Debian or Ubuntu, install the runtime tools and run the installer from a reviewed checkout:

```bash
sudo apt install gawk coreutils util-linux sed
git clone https://github.com/matterizelabs/ulog.git
cd ulog
sudo ./install.sh
sudo ulog doctor
sudo ulog status
```

For `/dev/ttyUSB0` at 115200 baud, the default configuration is ready. To log another device, edit `/etc/ulog.conf` or add a drop-in under `/etc/ulog.d/`. Then check capture and follow the live log:

```bash
sudo ulog live ttyUSB0
```

`ulog live` follows the current file through rotation. Press Ctrl+C to stop watching; recording continues.

## Install and upgrade

The requirements are Bash 4.4+, a systemd Linux host with udev, GNU awk, GNU coreutils (including `stty`), GNU sed, and util-linux (`flock`, `runuser`). `socat` and `bubblewrap` are needed only for the test suite.

From a checkout:

```bash
sudo ./install.sh
```

The one-line installer downloads and runs the latest published release. Use `ULOG_VERSION=v1.3.0` on the right side of the pipe to pin a release. Only install trusted releases as root. The installer requires `v1.3.0` or later because the installed layout uses the unified `ulog` command.

```bash
curl -fsSL https://raw.githubusercontent.com/matterizelabs/ulog/main/install.sh | sudo bash
```

Installation creates the `ulog` service account, installs `/usr/bin/ulog`, puts helper modules under `/usr/lib/ulog`, installs the systemd units and udev rules, and starts `ulog.service` and `ulog-genconfig.path`. Installing or upgrading restarts capture. Existing configuration files are preserved.

Install-time environment overrides:

| Variable | Default | Purpose |
|---|---|---|
| `ULOG_BIN_DIR` | `/usr/bin` | Directory containing the installed `ulog` command |
| `ULOG_LIB_DIR` | `/usr/lib/ulog` | Directory for `ulog-*.sh` helper modules |
| `ULOG_ETC_DIR` | `/etc` | Configuration directory containing `ulog.conf` and `ulog.d` |
| `ULOG_VERSION` | latest release | Release tag to download when not installing from a checkout |
| `ULOG_CHECKSUMS` | unset | Optional `sha256sum -c` manifest with paths relative to the source tree |

Upgrading from an older installation:

- Existing `/etc/ulog.conf` and `/etc/ulog.d/*.conf` files are preserved. If any drop-in files exist, they define the device list; `/etc/ulog.conf` still provides default baud and storage settings.
- Older installs may contain an installer-created `/etc/ulog.d/ttyUSB0.conf`. Edit it, or move it out of `/etc/ulog.d/`, if you want to configure the single-device `/etc/ulog.conf` instead.
- `LOG_DIR` must be a direct, non-symlink directory under `/var/log/ulog`. Move unsupported custom paths before upgrading.
- The old `ulog-export` and `ulog-genconfig` commands are removed from the binary directory. Use `ulog export` and `ulog genconfig` instead. Existing log directories and session indexes remain readable.
- The old midnight rollover timer is disabled during installation. Workers rotate files without reopening the serial port.

Uninstall from a checkout with `sudo ./uninstall.sh`. It removes configuration and runtime state but leaves `/var/log/ulog` in place. Remove that directory manually if you no longer need the logs.

## Configuration

For one port, edit `/etc/ulog.conf`:

```ini
DEVICE=/dev/ttyUSB0
BAUD=115200
```

For multiple ports, create one drop-in file per device under `/etc/ulog.d/`:

```ini
# /etc/ulog.d/sensor.conf
DEVICE=/dev/serial/by-id/usb-FTDI_FT232R_123-if00-port0
BAUD=115200
LOG_DIR=/var/log/ulog/sensor
```

```ini
# /etc/ulog.d/gps.conf
DEVICE=/dev/ttyACM0
BAUD=9600
```

Protect configuration files so only root can write them and the `ulog` group can read them:

```bash
sudo chown root:ulog /etc/ulog.d/{sensor,gps}.conf
sudo chmod 0640 /etc/ulog.d/{sensor,gps}.conf
sudo ulog doctor
```

Use `ls -l /dev/serial/by-id/` to find stable links. A unique by-id link keeps one physical adapter's logs together when Linux renumbers tty devices. For adapters without a unique link, use separate tty paths and log directories. A tty name identifies a port, not a permanent device. Vendor ID, product ID, and serial number are stored per session; devices reporting the same serial number do not share worker state.

Configuration rules:

- Device names come from the drop-in filename without `.conf`, or from the device basename in single-device mode.
- `DEVICE` must be a `/dev/tty*` path or a link under `/dev/serial/by-id/`.
- `BAUD` must be a decimal integer from 1 to 4000000 that `stty` and the adapter support.
- `LOG_DIR` defaults to `/var/log/ulog/<device basename>`.
- Duplicate ports and duplicate log directories are rejected. Device locks are advisory, so stop other serial monitors before starting capture.
- Saving configuration reloads only workers whose settings changed. Global storage settings are picked up without reopening serial ports. Check `journalctl -u ulog-genconfig.service -u ulog.service -f` for errors.

Global storage settings live only in `/etc/ulog.conf`:

```ini
MIN_FREE_MB=128
MAX_LOG_MB=0
RETENTION_DAYS=0
```

| Setting | Effect |
|---|---|
| `MIN_FREE_MB` | Pause capture below this much free disk space in MiB. |
| `MAX_LOG_MB` | Pause when a device directory reaches this many MiB of apparent size. Zero disables the limit. |
| `RETENTION_DAYS` | Zero never deletes logs. A positive value deletes indexed, inactive segments dated before the cutoff when a segment opens. Back up logs before enabling it. |

Limits are sampled every 30 seconds while records arrive and checked before a new segment opens. They are not hard quotas. Retention never deletes the active segment of the current capture. If `current` points to an older closed segment, retention removes that stale link with the expired file.

## Commands

Every action is available through the single `ulog` command.

```bash
ulog --help
sudo ulog status
sudo ulog doctor
sudo ulog live sensor
sudo ulog sessions
sudo ulog sessions sensor
sudo ulog export sensor --output latest.log
sudo ulog genconfig
```

| Action | Purpose |
|---|---|
| `ulog status` | Show device state, time since last complete line, and current file size |
| `ulog doctor` | Check dependencies, service directory write access, serial device access, capture state, and storage pressure. Run as root to check as the `ulog` service user. Exits nonzero on failure. |
| `ulog live NAME` | Follow NAME's current log across rotation |
| `ulog sessions [NAME] [filters]` | List sessions from one device or all devices |
| `ulog export [NAME] [options]` | Export logs to stdout or atomically to `--output FILE` |
| `ulog genconfig` | Regenerate systemd units and udev rules as root |
| `ulog run` | Run the capture supervisor in the foreground (used by systemd) |

`status` reports `waiting`, `idle`, `capturing`, `error`, or `stopped`. `waiting` means the configured device is absent. `idle` means the worker is connected but has not seen a complete new line recently. `capturing` means a complete record was written within the last 30 seconds. `error` means the worker is retrying after a failure. `stopped` means the supervisor is not running.

The service runs as the `ulog` user. Reading logs and running `ulog doctor` as root checks access as that user. `ulog genconfig` must run as root; the path watcher invokes it automatically when configuration changes.

## Export

```bash
sudo ulog sessions
sudo ulog sessions sensor
sudo ulog export sensor > latest.log
sudo ulog export sensor --session 0120-1830-a1b2 > session.log
sudo ulog export ttyUSB0 --session 0120-1830-a1b2,0120-2000-c3d4 --no-header > combined.log
sudo ulog export --vendor 10c4 --product ea60 --serial 0001 --output adapters.log
```

A device name without filters selects that device's latest session. A session export requires a device. USB filters select all matches and combine with device and session selections. `--serial` is a prefix match. Session IDs use `MMDD-HHMM-xxxxxxxx` format; unique prefixes of the final hex field with at least four hex digits are accepted. `--no-header` omits the export metadata block, not timestamps.

`--output FILE` writes to a temporary file next to the destination and replaces it only after a successful export. The destination must not be inside the log tree, a symlink, or a special file. Shell redirection with `>` does not protect an existing destination if export fails. Exporting an ongoing session reads data available at the time, not future records.

## Long-running capture

Each connection creates a session. Logs live under `/var/log/ulog/<device>/YYYY-MM-DD/`, and every segment starts with `#ULOG:` metadata. Records are written as `Jan 18 14:30:00 sensor reading: 42.5`.

At the first record of a new local day, the writer closes the old file and opens a new dated file using the same open terminal descriptor. It does not reopen the serial port. `session.index` tracks all segments for a device, and `current` points to the active segment.

If a worker exits unexpectedly, the next session marks stale `ongoing` entries as `interrupted`. Older indexes remain readable, but file references missing from earlier versions cannot be reconstructed automatically.

Workers retry failed captures independently after 1, 2, 4, 8, 16, 32, and then 60 seconds. After a capture runs for a minute, the next retry delay starts over at one second. Restoring disk space or reconnecting the device resumes capture. Data sent while disconnected or unable to write is not recoverable.

Approximate steady-state storage for continuous 8N1 serial input at line saturation, excluding the 16-byte timestamp prefix per record:

| Baud | Payload per day | Payload per 30 days |
|---:|---:|---:|
| 9,600 | 83 MB | 2.5 GB |
| 115,200 | 0.99 GB | 30 GB |
| 921,600 | 7.96 GB | 239 GB |
| 4,000,000 | 34.6 GB | 1.04 TB |

This is a line logger, not a binary recorder. Send bounded, newline-terminated records. A partial line can remain in memory until a newline or EOF, and an abrupt disconnect or stop may lose it. Flushing each record to the OS is not a power-loss guarantee. Test your adapter, baud rate, and storage before relying on unattended capture.

## Troubleshooting

- **`waiting`:** The configured path is not currently a character device, usually because it is unplugged or the path is wrong. Check `ls -l /dev/ttyUSB0` or the by-id link. If the device exists but the service cannot open it, the state is `error`; confirm the `ulog` user belongs to the device's group and run `sudo ulog doctor`.
- **`idle`:** The worker is connected but has not received a complete line recently. Check the sender, wiring, and baud rate.
- **`error`:** Inspect `journalctl -u ulog.service -n 100`. Check for storage pressure, missing directories, or device permission errors. The worker retries with backoff; fix the cause and check `ulog status`.
- **`stopped`:** Check `systemctl status ulog.service` and restart with `sudo systemctl start ulog.service`.
- **Configuration rejected:** Reload keeps the previous valid configuration. Inspect `journalctl -u ulog-genconfig.service` and `journalctl -u ulog.service`. Confirm files are owned by `root:ulog` with mode `0640`, and that device paths and log directories are unique and valid.
- **`ulog doctor` fails:** Run `sudo ulog doctor`. It reports missing commands, filesystem or device access failures for the service account, non-running capture states, and storage pressure.

See [CONTRIBUTING.md](CONTRIBUTING.md) for tests and [SECURITY.md](SECURITY.md) for the trust model. MIT licensed.
