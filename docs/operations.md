# Operations Notes

Things that are not obvious from the manifests and have each cost time at least once.

## Which services are on is written in two files

[ADR 0005](adr/0005-core-first-on-8-gb.md): the Pi has 8 GB, so the rebuild starts with the core and heavy
services join one by one.

- **Platform services** (Traefik, cert-manager, Kyverno, the monitoring stack and so on): `status` in
  `config.yaml`. `bootstrap.sh` copies the status to the labels of the secret `cluster-kubernetes.default.svc`
  in `argocd`, which the ApplicationSet follows. This also covers kubara v0.9 setting `homer-dashboard=enabled`
  regardless of `config.yaml`.
- **Own apps:** `clusters/dev/apps.enabled`, one rollout stage per line. Apps that have an Application file but
  no line are named by the bootstrap as "nicht aktiv" and left alone.

To switch a service on: change the file, merge, then on the Pi `git pull && ./bootstrap.sh cluster`. Check the
memory budget in the ADR first, and measure afterwards. Switching a platform service off makes the ApplicationSet
drop its Application (not tested what happens to its volumes: back up first); a line taken out of
`apps.enabled` removes nothing, delete the Application by hand.

## Application manifests are applied by hand

The `clusters/dev/apps/*-application.yaml` files are not synced by an app-of-apps. A change to one of
them only takes effect after

```bash
kubectl apply -f clusters/dev/apps/<name>-application.yaml
```

The manifests *inside* `clusters/dev/apps/<name>/manifests/` are synced by Argo CD as usual. Drift between
the live Applications and Git can be checked with
`kubectl diff --server-side -f clusters/dev/apps/<name>-application.yaml`.

## Catalog apps only re-render on changes under `managed-service-catalog/`

The ApplicationSet template sets `argocd.argoproj.io/manifest-generate-paths: ".;.."` relative to the
managed chart. A commit that only touches `customer-service-catalog/` does not trigger a new render. Argo CD
reports the new revision as *Synced* while still running the old manifests. After a values-only change:

```bash
kubectl -n argocd annotate application luna-sovereign-mesh-<name> argocd.argoproj.io/refresh=hard --overwrite
```

## `kubara bootstrap` re-enables `homer-dashboard`

Argo CD itself is rolled out with `kubara bootstrap luna-sovereign-mesh` (always run `--dry-run` first). kubara
v0.9 sets the cluster label `homer-dashboard=enabled` regardless of `config.yaml`. Afterwards:

```bash
kubectl -n argocd label secret cluster-kubernetes.default.svc homer-dashboard=disabled --overwrite
# kubara always writes a username and password into the repository secret; Argo CD reads anonymously
kubectl -n argocd patch secret https-init-repo-access --type=merge \
  -p '{"data":{"username":null,"password":null,"forceHttpBasicAuth":null}}'
```

`bootstrap.sh` and `host/scripts/argo-upgrade.sh` run both commands themselves.

## Kyverno policies stay on `ClusterPolicy`

`kyverno-policies` 3.9+ installs CEL `ValidatingPolicy` objects by default, and `policyExclude` does not apply
to them. Without `policyType: ClusterPolicy` (customer values), Alloy and node-exporter (hostPath, host ports)
and k3s ServiceLB (sysctls) are rejected at admission. Moving the exclusions to `vpolExcludeByPolicy` is open.

## MinIO images come from Chainguard

MinIO no longer publishes free images: `minio/minio` and `minio/mc` return *repository does not exist* on
Docker Hub, and quay.io needs a login. Plane's MinIO and the `minio-init` job use `cgr.dev/chainguard/minio` and
`cgr.dev/chainguard/minio-client`. Chainguard publishes only `latest` for free, so both are pinned by digest;
a new digest is a deliberate update. The client image has no shell, so the job reaches MinIO through
`MC_HOST_local` instead of `mc alias set`. MinIO itself is archived upstream; moving Plane to a maintained S3
server (Garage, SeaweedFS) is open for after v2.0.

## Postgres 16 → 18 (2026-10-04)

Plane and AFFiNE were migrated by dump/restore onto new PVCs (`*-pg18`); per-table row counts matched.
The old PVCs (`postgresql-data`, `affine-postgres-data`) were kept as a way back and are gone with v2.0: on a
rebuilt node nothing mounts them, they stay `Pending`, and Argo CD then never reports the application as healthy.

## `tailscale serve` only answers on `tailscale0` (since 1.104)

Since Tailscale 1.104, `tailscale serve` on Linux binds its listeners to the `tailscale0` interface
(`ss -ltn` shows `100.113.125.35%tailscale0:100xx`). A request that reaches the tailnet IP any other way is
refused: from the Pi itself, from a pod, from a Docker container on the host. Devices in the tailnet do not
notice anything.

Nothing on the Pi or in the cluster may therefore call a serve URL (`https://raspberrypi-1…:100xx`). Use an
internal address instead: Homepage's `siteMonitor` checks use cluster DNS names or the host's LAN IP, and the
host scripts send to ntfy through its pinned ClusterIP `http://10.43.235.81`. Settings that only build links
for the browser (`WEB_URL`, `DOMAIN`, `externalUrl`, `root_url`, Homepage `href`) can keep the serve URL.

An automatic update to 1.104.1 on 2026-10-20 broke exactly these calls and was rolled back the same day; the
host stayed pinned to 1.102.5 until 2026-10-31. Tailscale documents `TS_SERVE_ALLOW_ALL_INTERFACES` to bring
back the old behaviour. It is not used here, because it would open serve on every interface again.

Check that nothing inside still depends on a serve URL:

```bash
kubectl exec -n homepage deploy/homepage -- node -e \
  'fetch("https://raspberrypi-1.tailddc8f7.ts.net:10008/").then(r=>console.log(r.status)).catch(e=>console.log(e.cause.code))'
# ECONNREFUSED is expected
```

## Updates run on their own

What happens at night (Europe/Berlin):

| Time | What | Where |
|---|---|---|
| per `renovate.json` | Renovate (GitHub app, not on the Pi) checks every own repo that has a `renovate.json`, opens PRs and merges those its rules allow once all checks are green | `renovate.json`, shared preset |
| 02:15 | unattended-upgrades: Ubuntu security updates | timer drop-in in `host/systemd/`, lock timeout in `host/apt/` |
| 03:00 | Backup to the USB stick, encrypted | `host/backup.sh`, `/etc/cron.d/pi-backup` |
| 04:15 | repo-sync: fast-forwards this clone, no credentials | `host/scripts/repo-sync.sh` |
| Sun 04:30 | Reboot, only if `/var/run/reboot-required` exists | `host/scripts/reboot-if-required.sh` |
| 07:00 | Cluster health digest | `clusters/dev/apps/automation` |
| Sun 18:00 | Weekly report: stale PRs and majors waiting (public repos), repo-sync, backups, key expiry | `host/scripts/weekly-report.sh` |
| hourly | Heartbeat to an external watchdog, which sends an e-mail when the Pi goes silent | `host/scripts/heartbeat.sh` |

**Merges on its own:** in the app repos everything the shared preset
[`Guppy997/renovate-config`](https://github.com/Guppy997/renovate-config) allows (patch, minor and digests
behind green CI, npm releases only after three days; a repo without CI never auto-merges). Here: patch
updates of charts and manifests, and minor updates of the stateless helper images listed in `renovate.json`.

**Stays a manual step:**
- Majors: tick the box in the repo's *Dependency Dashboard* issue, then review the PR.
- Argo CD: after merging an `argo-cd` chart PR, run `host/scripts/argo-upgrade.sh` as root on the Pi (see
  "`kubara bootstrap` re-enables `homer-dashboard`" above; the script resets the label). It refuses while the
  clone is on another branch than `main` (before the v2.0 release: `v2`), because kubara always points the
  ApplicationSets at `main`. At the release, `host/scripts/switch-to-main.sh` moves the Pi to `main` and runs it;
  `--check` first shows what stands in the way without changing anything.
- k3s: Renovate bumps `K3S_VERSION` in `bootstrap.sh`; the PR contains the install command.
- Home Assistant: merge the PR after reading the breaking changes; Argo CD rolls it out.
- Wedding-Kids-PWA (production, not on this Pi) keeps Dependabot security PRs and manual deploys.

Renovate runs as the GitHub app, so no Renovate token lives on the Pi. The Pi holds no GitHub credentials
at all: the clone, repo-sync and Argo CD read the public repository anonymously.

### Kernel updates and the test boot

Ubuntu 26.04 on the Pi 5 keeps two sets of boot files: `/boot/firmware/current` and `/boot/firmware/new`.
When a kernel or an initrd changes (dracut rebuilds it for systemd and udev updates too), flash-kernel writes
the new set to `new/`. The next boot is a double boot: `piboot-try-reboot.service` restarts once with
`tryboot`; if that boot comes up, `piboot-try-validate.service` makes it `current` and keeps the former one as
`old` (`piboot-try --restore-old` goes back). If the test boot hangs, it waits for ever (`rootwait`): unplug
the Pi, it boots `current` again and marks `new` as `bad`. `piboot-try --reset-new` allows another try.

The state is in `/boot/firmware/{current,new,old}/state`, and the login banner names a failed test. On 8
December 2026 the first test boot after the rebuild hung; on 10 December the same files and, after 54 updates,
a new initrd both passed.

The Sunday reboot runs unattended and only after updates that request it. Restart by hand only with someone
at the Pi:

- While the Pi is down, the whole home network has no DNS: the router forwards to Pi-hole and does not fall
  back. A laptop that should stay online gets a public resolver for the time being.
- `piboot-try --reboot` starts the test boot at once instead of the double boot. If the Pi is not back within
  five minutes, unplug it for ten seconds.
- Afterwards: `uname -r`, the `piboot-try-validate` line in `journalctl -b`, every Argo CD application
  Synced/Healthy, the Serve ports, DNS from the LAN and the tailnet, and `scripts/check-lan-exposure.py`.

### repo-sync

At 04:15, [`repo-sync.sh`](../host/scripts/repo-sync.sh) fast-forwards this clone to `origin/main`, so host
scripts and units are current. It only does so on a clean `main`; otherwise it skips and reports via ntfy.
The apps themselves are rolled out by Argo CD.

```bash
~/luna-sovereign-mesh/host/scripts/repo-sync.sh --dry-run
journalctl -u repo-sync --since -7d -o cat
```

### External watchdog

ntfy runs on this Pi. If the Pi itself goes down (power, network, disk), no alert can arrive, and silence
looks like everything is fine. `pi-heartbeat.timer` therefore pings an external watchdog every hour; when the
pings stop, the watchdog sends an e-mail. If ntfy does not answer, the script signals a failure instead,
because no other alert would get through either. Nothing but the ping is sent.

Setup, once:

1. Create a free account at [healthchecks.io](https://healthchecks.io) (open source, can be self-hosted
   later) and add a check with period 1 hour, grace 1 hour and e-mail as the integration.
2. Store the ping URL on the Pi. It stays out of the repo, because anyone who knows it can ping for the Pi.

As root on the Pi (the timer runs as `aaron`, so the file belongs to `aaron`):

```bash
f=/home/aaron/.config/pi-maintenance/heartbeat-url
read -rp "Ping URL: " u && (umask 077; printf '%s\n' "$u" > "$f") && chown aaron:aaron "$f"
systemctl start pi-heartbeat.service && journalctl -u pi-heartbeat -n 5 --no-pager
```

The check turns green with the first ping. Until the URL is stored the timer does nothing, and the weekly
report lists it as a to-do.

### Installing or changing the automation

The scripts run straight from this clone, so a merged change to a script is live after the next
fast-forward (repo-sync, 04:15). Units, timers and the apt config are installed by
`host/updates.sh`, which `bootstrap.sh` also calls. It is safe to re-run, as root:

```bash
runuser -u aaron -- git -C /home/aaron/luna-sovereign-mesh pull --ff-only   # the clone belongs to aaron
/home/aaron/luna-sovereign-mesh/host/updates.sh
```
