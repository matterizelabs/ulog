# Contributing to ulog

Run the suite from a checkout, without sudo:

```bash
sudo apt install gawk socat shellcheck bubblewrap
shellcheck -S error src/*.sh tests/*.sh install.sh uninstall.sh
bash tests/run.sh
ULOG_TEST_LINES=1000000 bash tests/run.sh
```

The tests use temporary logs and simulated configuration ownership. `socat` connects two real pseudo-terminals for serial, disconnect, reconnect, locking, shutdown, and selective reload tests. Without `socat`, those tests are skipped. The numbered stream test compares every received record with its input. It measures local throughput, not real USB timing.

`tests/install.sh` exercises piped installation, upgrade, generated units, and uninstall in a private bubblewrap mount and user namespace. It skips when `bwrap` or user namespaces are unavailable. It never installs into the host filesystem.

For deployment tests use a disposable systemd Linux host. Install from the checkout, check `sudo ulog doctor`, and verify the installed units:

```bash
systemd-analyze verify ulog.service ulog-genconfig.path ulog-genconfig.service
journalctl -u ulog.service -u ulog-genconfig.service
```

For a hardware soak test, emit increasing sequence numbers across local midnight. Edit an unrelated device configuration and verify the first device keeps its session. Compare the exported sequence with the sender. Exercise disconnects separately. Include the distribution, systemd version, adapter, baud, and relevant journal lines in reports. Redact secrets.

Keep changes focused, include a regression test, and use scoped conventional commits.
