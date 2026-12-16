# Bash capture implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Address the 15 capture, configuration and UX findings without a language migration.

**Architecture:** Keep a Bash supervisor with one independent worker per device. Read the configured terminal directly with a checked, binary-safe GNU awk timestamp filter. Keep the same descriptor over rotation. Use the existing pipe-delimited session index and replace it atomically. Keep deletion off by default.

**Tech Stack:** Bash 4.4+, Linux, systemd, GNU coreutils, util-linux flock and GNU awk.

**Spec:** The approved five-step sequence and audit in this session. Preserve existing logs and config, keep capture running across midnight and unrelated edits, show real health and fail incomplete exports.

## Global Constraints

No Python. Do not install into the host or delete user logs. Run `bash tests/run.sh` before each commit and validate the commit message on stdin with commitlint.

## Review Focus

- A symlink and port may refer to the same character device.
- A failed write must not replace a valid index or export.
- Unplug during identity resolution must not spin.
- Quiet devices must not be reported as healthy after exit.
- NUL bytes and an unterminated final record must survive export.

### Task 1: configuration and installation

Files: install.sh, src/ulog-common.sh, src/ulog-genconfig.sh, src/ulog.sh, tests/run.sh. Produce load_config with normalized devices, names, speeds and directories.
- [ ] Test defaults, overrides, duplicate ports, path restrictions and piped installation. Expect failures on legacy scripts.
- [ ] Share configuration validation, keep user files on upgrade and fix installer startup.
- [ ] Run bash tests/run.sh and commit config fixes.

### Task 2: storage and capture

Files: src/ulog.sh, src/ulog-storage.sh, service units, installer and tests. Consume load_config. Produce session.index, current log link and worker state.
- [ ] Reproduce missing writes, crash recovery, duplicate identity, retries and rotation on an open input.
- [ ] Implement checked writes, crash recovery, uninterrupted rotation, independent workers and reload.
- [ ] Run bash tests/run.sh and commit capture fixes.

### Task 3: storage limits

Files: src/ulog-storage.sh, src/ulog-common.sh, tests. Consume storage metadata.
- [ ] Test retention on closed vs active files, threshold stops and default preservation.
- [ ] Enforce opt-in limits and report pressure without unlinking active captures.
- [ ] Run bash tests/run.sh and commit limits.

### Task 4: export and health

Files: src/ulog-export.sh, src/ulog.sh, tests. Consume session index and worker state.
- [ ] Test binary-safe exports, failed outputs, missing files, ambiguous prefixes, combined filters and health transitions.
- [ ] Consolidate exports and expose `ulog status`, `ulog live`, `ulog doctor`, `ulog sessions`, and `ulog export` actions.
- [ ] Run bash tests/run.sh and commit CLI fixes.

### Task 5: deployment verification

Files: tests, .github/workflows/shellcheck.yml, README.md, SECURITY.md, CONTRIBUTING.md.
- [ ] Exercise serial input using pseudo-terminals and document actual limitations.
- [ ] Run bash tests/run.sh, syntax checks and diff checks. Commit tests and docs.
