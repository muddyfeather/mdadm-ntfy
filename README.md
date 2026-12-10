# mdadm-ntfy

A state-aware `mdadm --monitor` `PROGRAM` handler that sends clean, enriched push notifications to [ntfy](https://ntfy.sh) without spamming you about routine parity checks or `mdmonitor-oneshot` quirks.

## Why?

A naive `mdadm-ntfy` script triggers constant alert noise on Debian/Ubuntu/Proxmox systems:

1. **False-positive `DeviceDisappeared` + `NewArray` pairs**: `mdmonitor-oneshot.service` (`mdadm --monitor --oneshot --scan`) often hits a `/dev/md/md0` vs `/dev/md0` naming mismatch and emits `DeviceDisappeared` followed immediately by `NewArray` on every timer run—even when the array is completely healthy.
2. **Nightly `RebuildStarted` / `RebuildFinished` spam during scrubs**: Large arrays scrubbed in 6-hour nightly windows via `mdcheck_start.timer` / `mdcheck_continue.timer` emit `RebuildStarted` and `RebuildFinished` every single night, plus `Rebuild20`/`40`/`60`/`80` progress events.

`mdadm-ntfy` solves this by inspecting `/sys/block/<md>/md/*`, `/proc/mdstat`, and `/var/lib/mdcheck/MD_UUID_*` before deciding whether to push to ntfy or log quietly to `journald`.

## Features

- **False-positive suppression**: Verifies `/sys/block/<md>/md/degraded` before alerting on `DeviceDisappeared`.
- **Scrub-aware**: Distinguishes read-only `check` scrubs from real `recover`/`repair`/`resync` rebuilds, and detects paused multi-night `mdcheck` windows.
- **Rich diagnostics**: Real alerts include host, `array_state`, `degraded` count, `sync_action`, `mismatch_cnt`, and the `/proc/mdstat` block.
- **Policy flags via `.env`**: Toggle informational/noisy events without touching code, while keeping P1 failure events (`Fail`, `DegradedArray`, genuine `DeviceDisappeared`, and parity mismatches) always enabled.

## Installation

```bash
git clone https://github.com/muddyfeather/mdadm-ntfy.git
cd mdadm-ntfy
sudo ./install.sh
```

Edit `/opt/mdadm-ntfy/.env` with your ntfy server, topic, and optional bearer token, then configure `/etc/mdadm/mdadm.conf`:

```text
PROGRAM /opt/mdadm-ntfy/mdadm-ntfy.sh
```

Reload the monitor daemon:

```bash
sudo systemctl restart mdmonitor.service
```

## Testing

```bash
sudo /opt/mdadm-ntfy/mdadm-ntfy.sh TestMessage /dev/md0
```

## Configuration Flags

Set these in `/opt/mdadm-ntfy/.env` (or `/etc/mdadm-ntfy.env`):

| Variable | Default | Description |
| --- | --- | --- |
| `NTFY_URL` | `https://ntfy.sh` | Base URL of your ntfy server |
| `NTFY_TOPIC` | `mdadm-alerts` | Target ntfy topic |
| `NTFY_TOKEN` | _(empty)_ | Optional Bearer token for authenticated topics |
| `TITLE` | `RAID Alert (<hostname>)` | Notification title |
| `MDADM_NTFY_ENV_FILE` | _(empty)_ | Optional external env file to source for secrets |
| `NOTIFY_ON_FAILSPARE` | `1` | Notify on `FailSpare` |
| `NOTIFY_ON_SPARES_MISSING` | `1` | Notify on `SparesMissing` |
| `NOTIFY_ON_RESYNC` | `1` | Notify on non-degraded `resync`/`repair` start & finish |
| `NOTIFY_ON_SCRUB_COMPLETE` | `1` | Send a single `low` summary when a full parity scrub finishes cleanly |
| `NOTIFY_ON_SCRUB_WINDOW` | `0` | Notify when nightly `mdcheck` 6h scrub windows start/pause |
| `NOTIFY_ON_PROGRESS` | `0` | Notify on `Rebuild20`/`40`/`60`/`80` progress ticks |
| `NOTIFY_ON_NEW_ARRAY` | `0` | Notify on `NewArray` events |
| `NOTIFY_ON_FALSE_DISAPPEAR` | `0` | Notify on suppressed `DeviceDisappeared` false positives |
| `NOTIFY_ON_UNKNOWN` | `1` | Notify on unrecognized `mdadm` events |

> **Note:** P1 failure events (`Fail`, `DegradedArray`, genuine `DeviceDisappeared`, degraded recovery, and `mismatch_cnt > 0`) are always sent regardless of flags.

## Attribution & License

Adapted from [`farooqu/mdadm-ntfy`](https://github.com/farooqu/mdadm-ntfy) (originally authored by **Daniele Sluijters** and **Umer Farooq**).

Licensed under the [GNU General Public License v3.0](LICENSE). Built for Linux [`mdadm(8)`](https://man7.org/linux/man-pages/man8/mdadm.8.html) monitoring and [ntfy](https://ntfy.sh).
