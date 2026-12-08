# Host files

Everything that lives on the Pi itself rather than in the cluster: packages, DNS, firewall, cron jobs, backup and the update automation. Every app runs in the cluster (ADR 0004); there is no Docker on the host. Argo CD does not deploy these files. `../bootstrap.sh host` installs all of them (idempotent), so the host can be rebuilt from this repository. The full disaster-recovery walkthrough is in [`docs/disaster-recovery.md`](../docs/disaster-recovery.md).

None of these files contain secrets or personal data:
- `backup.sh` only holds the two age **public** keys it encrypts to.
- Pi-hole's password, local DNS entries and blocklists, and the Home Assistant configuration come from the encrypted backup via `../restore.sh`.

| File | Installed at | Purpose |
|---|---|---|
| `backup.sh` | `~/backup.sh` (symlink) | Nightly backup to the USB stick, everything age-encrypted |
| `pi-backup.cron` | `/etc/cron.d/pi-backup` | Runs `backup.sh` as root at 03:00 |
| `fstab.backup` | appended to `/etc/fstab` | Mounts the backup stick (exFAT, by UUID) at `/mnt/backup` |
| `claude-account.sh` | run as root by `bootstrap.sh` after the cluster is up | Account `claude` for the AI assistant: no password, no sudo, SSH only with the YubiKey keys and `restrict`, kubeconfig with the read-only role `claude-readonly` (no logs, no Secrets, no `exec`). Checks those limits with `kubectl auth can-i` and fails if the role allows more |
| `pam/setup-u2f.sh` | run once as root, last step of `bootstrap.sh` | sudo only with a YubiKey plugged into the Pi, console login with password and YubiKey, removes every `NOPASSWD` entry. Does nothing while `keys/pam/u2f_keys` is missing |
| `ssh/10-hardening.conf` | `/etc/ssh/sshd_config.d/` | SSH with keys only, no root login (checked with `sshd -t` before reload) |
| `apparmor/cri-containerd.apparmor.d` | `/etc/apparmor.d/`, loaded by `bootstrap.sh` and at boot | containerd's AppArmor profile for all containers plus two rules: on Ubuntu 26.04 the bundled one denies signals between the processes of a container. Remove once k3s ships the fixed containerd ([ADR 0005](../docs/adr/0005-core-first-on-8-gb.md)) |
| `k3s/config.yaml` | `/etc/rancher/k3s/config.yaml` | k3s without its bundled Traefik (Traefik comes from Argo CD); memory reserved for k3s and the system, pods evicted below 500 MiB available ([ADR 0005](../docs/adr/0005-core-first-on-8-gb.md)). `bootstrap.sh` restarts k3s when it changes |
| `systemd/k3s.service.d/10-no-swap.conf` | `/etc/systemd/system/k3s.service.d/` | k3s is never swapped out |
| `ufw.sh` | run once | Firewall: from the LAN (`SITE_LAN` in `config/site.env`) only SSH and DNS, everything else only via the tailnet. Pods with `hostNetwork` fall under the same default deny; check with `scripts/check-lan-exposure.py` from the laptop |
| `updates.sh` | run as root, again after changes to units, timers or the crontab | Installs the update automation: Renovate symlinks, crontab, apt config, and the units and timers below |
| `sysctl/*.conf` | `/etc/sysctl.d/` | Kernel tuning; IP forwarding for the Tailscale exit node |
| `journald/00-size-limit.conf` | `/etc/systemd/journald.conf.d/` | Caps the journal at 500 MB |
| `unbound/pi-hole.conf` | `/etc/unbound/unbound.conf.d/` | Recursive resolver on 127.0.0.1:5335, Pi-hole's only upstream |
| `pihole/pihole.base.toml` | `/etc/pihole/pihole.toml` (before the installer) | Pi-hole settings that differ from the default: upstream, web ports 8081/8443, headers, MagicDNS forwarding |
| `scripts/dns-watchdog.sh` + `cron/dns-watchdog` | `/usr/local/bin/`, `/etc/cron.d/` | Restarts Unbound or Pi-hole if they stop answering (every 2 min) |
| `scripts/apt-upgrade-notify.sh` + `systemd/apt-daily-upgrade.service.d/10-ntfy.conf` | `~/apt-upgrade-notify.sh` (symlink), drop-in | Reports unattended-upgrades results to ntfy |
| `systemd/beszel-agent.service` | `/etc/systemd/system/` | Beszel monitoring agent (`KEY` is the hub's public key) |
| `systemd/apt-daily-upgrade.timer.d/10-nachts.conf` | drop-in | unattended-upgrades runs at 02:15 instead of in the morning |
| `scripts/repo-sync.sh` + `systemd/repo-sync.{service,timer}` | `/etc/systemd/system/`, script runs from this clone | 04:15: fast-forwards this clone to `origin/main` (only on a clean `main`, no credentials, ntfy if skipped), so host scripts and units are current. The apps themselves are rolled out by Argo CD |
| `scripts/reboot-if-required.sh` + `systemd/reboot-if-required.{service,timer}` | same | Sunday 04:30: reboots only if an update requires it, after repo-sync and apt are done |
| `scripts/boot-report.sh` + `systemd/boot-report.service` | same | ntfy report after every boot, planned or not: Argo CD apps, pods, Home Assistant, Tailscale |
| `scripts/weekly-report.sh` + `systemd/weekly-report.{service,timer}` | same | Sunday 18:00: stale PRs, majors waiting for approval, repo-sync, backups, key expiry |
| `scripts/heartbeat.sh` + `systemd/pi-heartbeat.{service,timer}` | same, ping URL in `~/.config/pi-maintenance/heartbeat-url` | Hourly ping to an external watchdog that sends an e-mail when the Pi goes silent |
| `scripts/rebuild-run.sh` | started by `../scripts/rebuild.sh` as the service `luna-bootstrap` | The rebuild on the Pi: `bootstrap.sh`, waits until all Argo CD apps are green, ntfy; with `--restore` also `restore.sh latest` and a second notification |
| `scripts/rollout-measure.sh` | started by `rebuild-run.sh` as the service `luna-measure`; `report` by hand as root | Measures the node once a minute while the apps roll out (load, memory pressure, swap, k3s and pod memory, API server) into `/var/log/luna-rollout/measure.csv`; `report` checks the run against fixed limits ([ADR 0005](../docs/adr/0005-core-first-on-8-gb.md)) |
| `scripts/argo-upgrade.sh` | run by hand as root | Applies a merged argo-cd chart update (`kubara bootstrap`, output filtered) |
| `kubara.env` | merged into `../.env` | The non-secret half of kubara's `.env`; the secret half comes from `clusters/dev/secrets/kubara-env-secret.yaml` |

## Tailscale listens on UDP 41642, not 41641

`/etc/default/tailscaled` sets `PORT="41642"`. On the default port 41641 the Pi never got a direct connection to `open-claw` (Oracle) and all traffic went through the Frankfurt DERP relay. Packet captures on both ends showed that Oracle received the Pi's packets and answered, but the Fritzbox never delivered the replies. Other devices on the LAN also use 41641. A plain UDP hole-punch test on another port worked in both directions, so the Fritzbox can do NAT traversal in general and the problem was limited to that one port. After the change, `tailscale ping open-claw` goes direct (about 10 ms).

```bash
sed -i 's/^PORT=.*/PORT="41642"/' /etc/default/tailscaled   # as root
systemctl restart tailscaled
```

`../bootstrap.sh host` sets this as well.

## Restore one item by hand

```bash
age -d -i <age-private-key> /mnt/backup/<YYYY-MM-DD>/lern-pwa.tar.age | tar -x -C /tmp/restore
```

`<age-private-key>` is either the offline recovery key or, on an intact Pi, the Pi's key (`/root/.config/sops/age/keys.txt`, root only). Every archive is encrypted to both. For a full restore, use `../restore.sh`.
