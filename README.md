# Task 5: Linux Patch Compliance and Safe Update Management

## 1. Environment

| Item | Value |
|---|---|
| Lab | Linux Server Rescue Practical Lab (disposable systemd container `relay`), run in GitHub Codespaces |
| OS | Ubuntu 26.04.1 LTS (resolute) |
| User | `rescue` (non-root, uses `sudo`) |
| Date of work | 2026-11-30 (UTC) |
| Production / primary host touched? | **No.** Everything ran inside the disposable container. |

No EC2 or paid cloud service was used.

## 2. Method (change control)

1. **Baseline** the system before any change: failed units, health-check service, installed versions.
2. `apt update` to refresh the package index (changes no packages).
3. `apt list --upgradable` to list candidates.
4. `apt -s upgrade` to simulate and review: what is installed, removed or held back.
5. **Decision**: apply all four updates (all from `resolute-security`/`resolute-updates`, none remove or add packages).
6. `apt upgrade -y` to apply.
7. **Verify**: versions, no updates left, health check, failed units, reboot flag.
8. **Evidence**: `/var/log/apt/history.log`.

Commands are in `patch_check.sh`; raw sanitized output is in `output/`.

## 3. Simulation review

```
Upgrading: 4, Installing: 0, Removing: 0, Not Upgrading: 0
```

Nothing is removed, nothing new is installed, nothing is held back, so the change is low-risk.

## 4. Patch table

| Package | Current | Candidate | Source | Action | Result |
|---|---|---|---|---|---|
| libc6 | 2.43-2ubuntu2.4 | 2.43-2ubuntu2.7 | resolute-updates, resolute-security | Upgraded | Success, now 2.43-2ubuntu2.7 |
| libc-bin | 2.43-2ubuntu2.4 | 2.43-2ubuntu2.7 | resolute-updates, resolute-security | Upgraded | Success, now 2.43-2ubuntu2.7 |
| libc-gconv-modules-extra | 2.43-2ubuntu2.4 | 2.43-2ubuntu2.7 | resolute-updates, resolute-security | Upgraded | Success, now 2.43-2ubuntu2.7 |
| perl-base | 5.40.1-7ubuntu0.3 | 5.40.1-7ubuntu0.4 | resolute-updates, resolute-security | Upgraded | Success, now 5.40.1-7ubuntu0.4 |

**Held-back packages:** none (`Not Upgrading: 0`).
**Failed updates:** none.

## 5. Verification

| Check | Before | After |
|---|---|---|
| Package versions | `.4` / `.3` (see table) | `.7` / `.4` (see table) |
| `apt list --upgradable` | 4 packages | empty |
| `rescue-web.service` | active (PID 92) | active |
| Failed units | `getty@tty1`, `systemd-modules-load` | the same two, no new failures |
| `/var/run/reboot-required` | n/a | not present |
| APT history | n/a | `apt upgrade -y` entry, `Requested-By: rescue`, 2026-11-30 12:11:59 to 12:12:01 |

The two failed units existed **before** the upgrade (a container has no console and cannot load kernel modules), so they are not caused by patching.

`debconf: unable to initialize frontend` warnings appeared during the upgrade. They only mean the container has no interactive dialog tool; debconf fell back to text mode and the upgrade completed normally.

## 6. Limitations (stated honestly)

- **HTTP check not completed.** `curl` to `127.0.0.1:8100` returned `HTTP 000` (connection failed) both before and after, and I did not investigate why. The health check therefore relies on `systemctl is-active` plus the service's own journal line (`GET /health ... 200`) seen before the upgrade.
- **No restart verification for libc.** glibc was upgraded, so already-running processes keep the old library mapped until restarted. The absence of `reboot-required` does not prove no restart is needed (that file is mainly written for kernel and similar updates). I did not check which processes use the old libc, and I did not restart `rescue-web.service`.
- **ssh and cron** are not running in this container, so they could not serve as health-check targets.
- The automatic-update timers have **not run yet**; only a dry run was tested.

## 7. If an update is held back or fails: safe recovery approach

**Held back** (apt says `The following packages have been kept back`):
1. Run `apt -s full-upgrade` and read what it would add or remove.
2. If the removals/additions are acceptable, apply `apt full-upgrade` after a snapshot; if not, leave the package held and track it.
3. Check `apt-mark showhold` for manual holds.

**Failed or interrupted install:**
1. Read the error and `/var/log/apt/term.log`.
2. `sudo dpkg --configure -a` then `sudo apt -f install` to finish or repair a half-configured state.
3. If a bad version is the cause, install the previous version explicitly: `sudo apt install <pkg>=<old-version>` (old versions are recorded in `history.log`) and hold it with `apt-mark hold <pkg>` until fixed.
4. Re-run the health check and compare with the baseline.

**Before touching production:** take a VM/volume snapshot, test the same updates in a staging copy first (as done here), and apply in a maintenance window with a rollback plan.

## 8. Bonus: automatic security updates

Installed `unattended-upgrades`. It created these files itself:

- `/etc/apt/apt.conf.d/20auto-upgrades`:
  ```
  APT::Periodic::Update-Package-Lists "1";
  APT::Periodic::Unattended-Upgrade "1";
  ```
- `/etc/apt/apt.conf.d/50unattended-upgrades` (allowed origins and reboot policy)

Tests done:
- `unattended-upgrade --dry-run --debug` finished with `upgrade result: True` and `No packages found that can be upgraded unattended`.
- Timers `apt-daily.timer` (02:55 UTC) and `apt-daily-upgrade.timer` (06:41 UTC) are scheduled.
- The service was not started immediately because the container's `policy-rc.d` blocks it; this is normal in containers.

### Monitoring failures

- Logs: `/var/log/unattended-upgrades/unattended-upgrades.log` and `unattended-upgrades-dpkg.log`.
- Journal: `journalctl -u apt-daily-upgrade.service --since yesterday` and `systemctl status apt-daily-upgrade.service`.
- Alerts: `systemctl --failed` in a monitoring check; optionally set `Unattended-Upgrade::Mail` (needs a mail transport) so failures are emailed.
- APT history: `/var/log/apt/history.log` shows what was changed and when.

### Monitoring required reboots

- Check for `/var/run/reboot-required` (and `/var/run/reboot-required.pkgs` for the package list).
- `needrestart` (suggested by apt, not installed here) lists services that need a restart after library updates.
- Policy: `Unattended-Upgrade::Automatic-Reboot` controls automatic reboot; I did not change it, so check its value in `50unattended-upgrades` (commonly `false` by default). For production, schedule reboots with `Automatic-Reboot-Time` in a maintenance window, or alert and reboot manually.

## 9. Maintenance recommendation

Keep the update cycle small and routine: enable automatic **security** updates, and apply the rest in a scheduled weekly window using the staged flow from this task (update, list, simulate, review, apply, verify, check logs). Always baseline failed units first so pre-existing problems are not blamed on patches, test on a staging copy before production, and take a snapshot beforehand. After library updates such as glibc, restart the affected services (or reboot in the window), and monitor `apt-daily-upgrade` logs and the reboot flag so failures and pending restarts are not missed.

## Files

| File | Purpose |
|---|---|
| `README.md` | This report |
| `patch_check.sh` | Staged patch check script (report-only by default, `--apply` to upgrade) |
| `output/01_baseline.txt` | Environment and pre-upgrade baseline |
| `output/02_apt_update_and_upgradable.txt` | Index refresh and candidate list |
| `output/03_simulation.txt` | `apt -s upgrade` result |
| `output/04_upgrade_run.txt` | The actual upgrade |
| `output/05_after_upgrade.txt` | Post-upgrade verification and history |
| `output/06_unattended_upgrades.txt` | Bonus: automatic updates setup and dry run |

Sanitization: the Docker container ID was replaced with `<container-id>`, and long debconf/pinning lines were trimmed (marked in the files).
