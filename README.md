# ulog

ulog records newline-delimited USB serial output on Linux. Bash supervises one worker per configured port. Each worker opens and locks its terminal, configures it with `stty`, and monitors a GNU awk process that timestamps records and writes the log. Bash never stores the serial payload in a variable, so embedded NUL bytes survive capture and export.

## Install

Use a systemd Linux host with Bash 4.4+, GNU awk, GNU coreutils, GNU sed, util-linux (`flock`) and udev. `socat` is only needed for the pseudo-terminal tests. On Debian or Ubuntu:

```bash
sudo apt install gawk coreutils util-linux sed
sudo ./install.sh
sudo ulog status
```

Install from a reviewed checkout for the changes on this branch. The remote installer selects the latest published release by default:

```bash
curl -fsSL https://raw.githubusercontent.com/matterizelabs/ulog/main/install.sh | sudo bash
```

Use `sudo ULOG_VERSION=<tag> bash` on the right of the pipe to select a release with the same installer layout. `ULOG_CHECKSUMS` can point to a `sha256sum -c` manifest with paths relative to the source tree. Only run trusted releases as root.

The installer preserves existing configurations, disables the old rollover timer on upgrade, and starts `ulog.service` and `ulog-genconfig.path`. Installing or upgrading restarts capture. `sudo ./uninstall.sh` removes configuration and runtime state but leaves `/var/log/ulog` in place.

## Choose the device

For one port, edit `/etc/ulog.conf`:

```ini
DEVICE=/dev/ttyUSB0
BAUD=115200
```

If **any** `/etc/ulog.d/*.conf` files exist, they define the device list instead. The main file still supplies default baud and storage settings. Older installations may have an installer-created `/etc/ulog.d/ttyUSB0.conf`. Edit that file or move it outside the directory to use the single-device configuration.

For two ports, create `/etc/ulog.d/sensor.conf` and `/etc/ulog.d/gps.conf`. Each file needs its own device and log directory. For example:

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

```bash
sudo chown root:ulog /etc/ulog.d/{sensor,gps}.conf
sudo chmod 0640 /etc/ulog.d/{sensor,gps}.conf
sudo ulog doctor
```

Use `ls -l /dev/serial/by-id/` to find the actual link. A unique by-id link keeps logs together if Linux renumbers a port. For adapters without a unique link, use distinct tty paths and directories. A tty name identifies a port, not a permanent physical device. USB vendor, product and serial are recorded per session; identical serial numbers do not share worker state.

- Names are the configuration filename without `.conf`, or the device basename in single-device mode.
- `LOG_DIR` defaults to `/var/log/ulog/<device basename>`. Only direct, non-symlink directories below `/var/log/ulog` are supported. Migrate other paths before upgrading.
- Baud must be a decimal number from 1 to 4000000 that `stty` and the device support.
- The service rejects duplicate ports and log directories. Locks are advisory. Stop other serial monitors before capture.
- Saving configuration reloads changed workers. A rejected reload leaves running workers alone. Check `journalctl -u ulog-genconfig.service -u ulog.service -f` for errors.

## Check capture

```bash
sudo ulog status
sudo ulog doctor
sudo ulog live sensor
sudo ulog sessions sensor
sudo ulog sessions
```

`status` reports `waiting`, `idle`, `capturing`, `error` or `stopped`, with age of last data and current file size. Idle means no complete line in the past 30 seconds, not necessarily a fault. `doctor` exits nonzero for inactive devices or storage pressure. `live` follows the `current` symlink across rotation and reconnects. Press Ctrl+C to stop watching, not recording.

The service runs as `ulog`. Reading logs requires root or appropriate group access. The examples use `sudo` because log directories are private.

## Export

```bash
sudo ulog export sensor > latest.log
sudo ulog export sensor --session 0120-1830-a1b2 > session.log
sudo ulog-export --list --all
sudo ulog-export --device ttyUSB0 --session 0120-1830-a1b2,0120-2000-c3d4 --no-header > combined.log
sudo ulog-export --vendor 10c4 --product ea60 --serial 0001 --output adapters.log
```

A device without filters selects its latest session. USB filters select all matches and combine with device and session selections. `--serial` matches a prefix. Session IDs use `MMDD-HHMM-xxxxxxxx`; prefixes with at least four hex digits must identify one session. `--no-header` omits export metadata, not timestamps.

`--output` writes a temporary file next to its destination and replaces the destination only after success. It refuses log-tree destinations, symlinks and special files. Shell redirection (`>`) does not protect an existing destination on failure. Exporting an active session reads data available at the time, not future records.

## Long-running capture

A worker creates a session on each connection. Logs live under `/var/log/ulog/<device>/YYYY-MM-DD/` and start with `#ULOG:` metadata. Data looks like `Jan 18 14:30:00 sensor reading: 42.5`. On the first record of a new local day the worker changes files without reopening the terminal. `session.index` tracks all segments. After an unclean exit the next session marks stale ongoing entries `interrupted`. Old indexes remain readable. Missing references from earlier versions cannot be reconstructed automatically.

Set storage policy only in `/etc/ulog.conf`:

```ini
MIN_FREE_MB=128
MAX_LOG_MB=0
RETENTION_DAYS=0
```

| Setting | Effect |
|---|---|
| `MIN_FREE_MB` | Pause capture below this much free disk space in MiB. |
| `MAX_LOG_MB` | Pause when a device directory reaches this many MiB of apparent size. Zero disables the limit. |
| `RETENTION_DAYS` | **Zero never deletes logs.** A positive value deletes indexed, inactive segments dated before the cutoff when a segment opens. Back up logs first. |

The writer checks space before opening a segment and every 30 seconds while records arrive. Limits are sampled, not hard quotas. Workers retry failures independently after 1, 2, 4, 8, 16, 32 and then 60 seconds. After a stable minute, the next retry starts at one second. Restore space to resume. Bytes transmitted while disconnected or unable to write cannot be recovered.

This is a line logger, not a binary recorder. Send bounded, newline-terminated records. A partial line can remain in memory until a newline or EOF, and an abrupt disconnect or stop may lose it. Flushing each record to the OS is not a power-loss guarantee. Test your adapter, speed and disk before relying on unattended capture.

See [CONTRIBUTING.md](CONTRIBUTING.md) for tests and [SECURITY.md](SECURITY.md) for the trust model. MIT licensed.
