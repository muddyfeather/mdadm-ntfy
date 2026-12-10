# mdadm-ntfy

Push notifications for Linux software RAID (`mdadm`) via [ntfy](https://ntfy.sh), without the constant false alarms.

## What this fixes

If you point `mdadm --monitor` at a basic notification script on Debian, Ubuntu, or Proxmox, you quickly run into two noisy quirks:

1. **Phantom "array disappeared" alerts**: The periodic `mdmonitor-oneshot` timer often trips over `/dev/md/md0` vs `/dev/md0` naming and logs a `DeviceDisappeared` followed immediately by `NewArray`—even though nothing actually happened and your array is fine.
2. **Nightly parity check spam**: On large arrays, `mdcheck` runs in 6-hour nightly windows (`mdcheck_start` / `mdcheck_continue`) until the whole array is scrubbed. `mdadm` treats each nightly window as `RebuildStarted` and `RebuildFinished`, plus `Rebuild20`/`40`/`60`/`80` progress events. On a big RAID 5/6 array, that means weeks of "rebuild" notifications every night and morning.

This script checks what the kernel is actually doing before sending anything to ntfy:

- If `DeviceDisappeared` fires, it checks `/sys/block/<md>/md/degraded`. If the array is still there and healthy, it logs the false alarm to `journald` and stays quiet.
- If a sync starts or stops, it checks `sync_action` and `/var/lib/mdcheck/` to tell a routine read-only `check` apart from a real `recover`, `resync`, or `repair`.
- Nightly scrub windows stay quiet; by default you only get one low-priority message when the full monthly scrub finishes cleanly (or an immediate high-priority alert if it finds mismatched sectors).
- Real failures (`Fail`, `DegradedArray`, a genuine disconnect, or parity mismatches) always send an alert with the current `/proc/mdstat` status attached.

## Setup

```bash
git clone https://github.com/muddyfeather/mdadm-ntfy.git
cd mdadm-ntfy
sudo ./install.sh
```

Edit `/opt/mdadm-ntfy/.env` with your ntfy URL, topic, and token (if your server requires auth), then tell `mdadm` to use it in `/etc/mdadm/mdadm.conf`:

```text
PROGRAM /opt/mdadm-ntfy/mdadm-ntfy.sh
```

Restart the monitor service so it picks up the change:

```bash
sudo systemctl restart mdmonitor.service
```

To verify your ntfy config works:

```bash
sudo /opt/mdadm-ntfy/mdadm-ntfy.sh TestMessage /dev/md0
```

## Docker (Optional)

Running directly on the host is recommended so RAID alerts don't depend on the Docker daemon being healthy during a storage outage. If you're on a container-only or immutable host, you can run `mdadm --monitor --scan` in a container using the included `Dockerfile` and `compose.yaml`:

```bash
cp .env.example .env
# Edit .env, ensure /etc/mdadm/mdadm.conf has PROGRAM /opt/mdadm-ntfy/mdadm-ntfy.sh,
# and disable the host mdmonitor.service to avoid duplicate alerts.
docker compose up -d --build
```

## Configuration

Settings live in `/opt/mdadm-ntfy/.env` (or `/etc/mdadm-ntfy.env`). All of the `NOTIFY_ON_*` toggles accept `1` (send ntfy) or `0` (log to `journald` only).

| Variable | Defaults to | Description |
| --- | --- | --- |
| `NTFY_URL` | `https://ntfy.sh` | Base URL of your ntfy server |
| `NTFY_TOPIC` | `mdadm-alerts` | Topic to post to |
| `NTFY_TOKEN` | _(empty)_ | Optional bearer token for authenticated topics |
| `TITLE` | `RAID Alert (<hostname>)` | Notification title |
| `MDADM_NTFY_ENV_FILE` | _(empty)_ | Optional path to an external secrets file if you keep tokens elsewhere |
| `NOTIFY_ON_FAILSPARE` | `1` | Alert if a hot spare fails |
| `NOTIFY_ON_SPARES_MISSING` | `1` | Alert if a configured spare is missing |
| `NOTIFY_ON_RESYNC` | `1` | Alert on non-degraded `resync`/`repair` events (e.g. after an unclean reboot) |
| `NOTIFY_ON_SCRUB_COMPLETE` | `1` | Send a single low-priority summary when a full parity scrub finishes with 0 mismatches |
| `NOTIFY_ON_SCRUB_WINDOW` | `0` | Notify every night when a 6-hour `mdcheck` window starts or pauses |
| `NOTIFY_ON_PROGRESS` | `0` | Notify on `Rebuild20`/`40`/`60`/`80` progress ticks |
| `NOTIFY_ON_NEW_ARRAY` | `0` | Notify on `NewArray` events |
| `NOTIFY_ON_FALSE_DISAPPEAR` | `0` | Notify even when `DeviceDisappeared` turns out to be a false positive |
| `NOTIFY_ON_UNKNOWN` | `1` | Forward any unrecognized `mdadm` event |

Actual drive/array failures (`Fail`, `DegradedArray`, genuine `DeviceDisappeared`, and parity mismatches) cannot be turned off via `.env` flags.

## Attribution & License

Adapted from [`farooqu/mdadm-ntfy`](https://github.com/farooqu/mdadm-ntfy), originally written by **Daniele Sluijters** and **Umer Farooq**.

Licensed under the [GNU General Public License v3.0](LICENSE).
