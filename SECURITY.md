# Security Policy

## Supported Versions

| Version | Supported          |
| ------- | ------------------ |
| 1.3.x   | Yes                |
| 1.2.x   | Yes                |
| 1.1.x   | No                 |
| 1.0.x   | No (critical vulnerabilities) |

## Reporting a Vulnerability

If you discover a security vulnerability in ulog, please report it responsibly:

1. **Do not** open a public GitHub issue
2. Email: abu@matterize.io
3. Include:
   - Description of the vulnerability
   - Steps to reproduce
   - Potential impact
   - Suggested fix (if any)

We will respond within 48 hours and work with you to understand and address the issue.

## Security Model

### Threat Model

ulog is designed for logging serial data from USB devices in trusted environments. The security model assumes:

- The system administrator controls `/etc/ulog.conf`
- The USB device is trusted
- Local users may be untrusted

### Trust Boundaries

| Component | Trust Level |
|-----------|-------------|
| `/etc/ulog.conf` | Root-only write, ulog group read |
| `/usr/bin/ulog` capture actions | Runs as `ulog` user |
| `/usr/bin/ulog genconfig` | Runs as root |
| `/usr/bin/ulog doctor` as root | Also checks access as `ulog` user |
| `/var/log/ulog/` | Owned by `ulog` user |
| Serial device | Trusted input |

## Security Measures

### Input Validation

All configuration values are strictly validated:

- **DEVICE**: A tty name under `/dev/` or a single stable link under `/dev/serial/by-id/`
- **BAUD**: Must be numeric, 1-4000000
- **LOG_DIR**: One non-symlink device directory under `/var/log/ulog/`

### Privilege Separation

- Service runs as dedicated `ulog` user (not root)
- The installer grants available `dialout`, `uucp` and `tty` group memberships for serial access
- Config file owned by root, readable by ulog group
- Root `ulog doctor` drops to the `ulog` user for access checks

### Systemd Hardening

The generated service includes:

```ini
User=ulog
Group=ulog
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ReadWritePaths=/var/lib/ulog /var/log/ulog
CapabilityBoundingSet=
PrivateDevices=no
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
RestrictRealtime=yes
LockPersonality=yes
RestrictSUIDSGID=yes
RemoveIPC=yes
```

### Safe Configuration Parsing

Configuration files are parsed safely without shell execution:

- No `source` or `eval` of config files
- Key-value parsing with strict validation
- Unknown keys are ignored

### File System Protection

- Log files created with `0640` permissions
- New logs use unique names created by `mktemp`
- Generated units, session indexes and named exports use same-directory replacement
- Retention is opt-in and applies to indexed, inactive log segments only
- Keep the log and state trees writable only by the service user and root. Device locks do not exclude programs that ignore advisory locks.

## Known Limitations

1. **Serial data is not encrypted**: Data is logged as-is from the device
2. **No authentication**: Anyone with access to logs can read them
3. **Device trust**: Malicious USB devices could send crafted data

## Security Changelog

### v1.3.1

- Made `ulog live` poll the `current` symlink so rotation is followed across tail implementations

### v1.3.0

- Replaced the per-device shell capture wrapper with locked, independently supervised workers
- Added checked writes, crash-safe session recovery, opt-in retention, and configurable storage limits
- Unified management under `ulog`; helper modules are non-executable files under `/usr/lib/ulog`
- Added `ulog doctor` access and dependency checks

### v1.1.0 (Security Release)

- Fixed: Arbitrary code execution via config sourcing (VULN-001)
- Fixed: Command injection via DEVICE parameter (VULN-002)
- Fixed: Command injection via BAUD parameter (VULN-003)
- Fixed: Path traversal via LOG_DIR (VULN-004)
- Fixed: Udev rule injection (VULN-005)
- Fixed: Environment variable config override (VULN-006)
- Added: Comprehensive systemd hardening (VULN-007)
- Fixed: Symlink attacks on log files (VULN-009)
- Fixed: Non-atomic config writes (VULN-010)
- Added: Dedicated service user

### v1.0.0

- Initial release (contains critical vulnerabilities - do not use)

## Security Audit

A full security audit was performed on v1.0.0, identifying 10 vulnerabilities. All critical and high severity issues have been addressed in v1.1.0.
