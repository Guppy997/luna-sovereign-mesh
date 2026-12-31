# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). Changes before 1.0.0 are recorded in the commit
history and in the [incident postmortems](docs/incidents/).

## [Unreleased]

### Fixed

- **Updates no longer wait for memory that is not there.** Vaultwarden, Beszel, MinIO, AFFiNE and its Redis,
  Homepage and Grafana now delete the old pod before they create the new one. The node has about 144 MiB left to
  schedule, so a second AFFiNE or Grafana pod would have stayed pending, and Vaultwarden started a second instance
  on the same database. Each update now means a short pause. Server-Side Apply refuses a switch to `Recreate`, so
  this uses `maxSurge: 0`. Unlike `Recreate` it does not wait for the old pod to be gone: the new one can start
  while the old one is still shutting down.
- **The Beszel agent accepts the new hub.** It still carried the v1 hub's public key; Beszel on the rebuilt Pi
  started empty with a new key, so it showed no systems. The Pi is added again (host `10.42.0.1`, the bridge from
  the cluster to the host) and the agent has the new key.
- **The Beszel tile on Homepage shows no stats widget any more.** Homepage's Beszel widget logs in only as a Beszel
  superuser, a full admin of Beszel; a read-only user gets "No items returned". Rather than keep an admin login in
  Homepage, the tile is a link with its health check, and the credentials file is gone. CPU and RAM stay in
  Homepage's header through Kubernetes.
- **Beszel logs in through Pocket ID.** The OIDC provider is set in Beszel's own database, as `docs/security.md`
  describes.

### Changed

- **AFFiNE 0.27.5.** The desktop app updates itself, and from 0.27.5 on it only talks to a server of at least the same
  version, so sync stopped. The server in turn now only syncs with apps from 0.27.5 on; the web version always fits.
  The update migrates the database, so the way back is the backup, not the old image.
- **Health checks run far fewer commands inside the containers.** Every exec probe writes two AppArmor audit lines,
  and with about 106,000 probes a day the journal reached back 12 days instead of 3 months. Postgres, Redis and the
  ntfy bridge now answer a TCP connect for readiness, and the real command runs once a minute as the liveness probe.
  A hung database is restarted after three minutes instead of under one.
- **Monitoring stage 1 is switched on:** Prometheus, Grafana (login through Pocket ID), Alertmanager with its ntfy
  route, the exporters and `monitoring-alerts`. The requests of the stack follow what its pieces use (about 730 MiB
  instead of about 930 MiB), limits unchanged, so it fits next to the services. Loki, Alloy and Policy Reporter stay
  off. ADR 0005 has the budget.
- **The node reserves 300 MiB for the rest of the system instead of 500 MiB.** Tailscale, Pi-hole, Unbound and
  journald use about 0.2 GB on the Pi, so 200 MiB more can be requested by pods (about 4.8 GiB). `kube-reserved`
  and the eviction threshold stay. The file reaches the Pi with the next `bootstrap.sh`, which restarts k3s.
- **Memory requests follow the measurement again.** With the services on, the node had 95 % of its memory requested
  while the pods used about 3.5 GB, so the monitoring would not have been scheduled. Plane, AFFiNE, the Argo CD
  application controller and the Kyverno, cert-manager and external-secrets controllers request less; Home
  Assistant, Jarvis Control, Pocket ID, Vaultwarden, the Ausrichtung backend and two controllers that used more than
  they requested request more. No limit changes. About 0.5 GiB of requests are freed. ADR 0005 has the reasoning.
- **The Pi-hole widget key comes from SOPS.** `clusters/dev/secrets/homepage-pihole-homepage-key.yaml` replaces the
  Secret made by hand, so a rebuild brings it back. The Pi-hole admin password restored from the v1 backup is
  replaced by a new one from the vault.
- **OpenClaw is reached through its own app, not through Signal** (plan step 5.6). The v1 Pi's device is removed from
  the gateway on the cloud VM, the gateway token is replaced, failed logins are rate limited, and the phone is paired
  with limited operator rights. `docs/secrets.md` describes the pairing and the `gateway.trustedProxies` setting that
  Tailscale Serve needs. Signal stays an option for later.
- **The AI server has its own Tailscale tag.** `tag:ai-server` replaces the untagged device that counted as one of
  your devices and had all their rights. Your devices may reach it; it may only ask the Pi for DNS. New `tests`
  entries pin this and the one-way rule for the OpenClaw node and the app sidecars. `docs/disaster-recovery.md`
  and `docs/security.md` describe the rules.

## [2.0.1] - 2026-12-12

Fixes found on release day.

### Fixed

- **`argo-upgrade.sh` no longer waits for `argocd-dex-server`.** dex has been disabled since June 2026; Argo CD
  logs in through Pocket ID directly. The v1 Pi still had an old dex deployment, so the wait passed there; on the
  rebuilt Pi it does not exist, and the release switch (`switch-to-main.sh`) stopped right after Argo CD had
  rolled out.
- **`switch-to-main.sh` checks only what the applications point at now.** Its final check also read the sync
  history in `.status`, which still names `v2` after the switch, and reported all 19 applications as not on `main`
  although they were.
- **The release checklist warns that merging `v2` deletes the branch.** The repository deletes the head branch of a
  merged pull request; until the Pi was switched, Argo CD could not resolve `v2`. `docs/release-v2.md` step 3 now
  says how to put it back.

## [2.0.0] - 2026-12-11

v2.0: the Pi rebuilt on Ubuntu 26.04 LTS with new credentials, post-quantum encryption, hardware keys for root,
every app in the cluster and a rebuild with one command. The plan and its state: [docs/v2-plan.md](docs/v2-plan.md);
the switch from v1: [docs/migration-v1-to-v2.md](docs/migration-v1-to-v2.md).

### Added

- **Plan and decisions:** `docs/v2-plan.md` with ADR 0002 (only the operator sets secrets, Vaultwarden is the
  single source of truth), ADR 0003 (rebuild with one command) and ADR 0004 (one runtime, no Docker).
- **Rebuild with one command:** `scripts/make-cloud-init.sh` writes the cloud-init file for the first boot (SSH only
  with the YubiKey keys for root and the operator, hardened from the start, no `ubuntu` user, no passwords).
  `scripts/rebuild.sh <ip>` waits for cloud-init, hands the Pi its age key (decrypted with a YubiKey, never
  written to a file on the laptop), clones the repository and runs `bootstrap.sh` as a service, so a dropped
  connection does not stop it. It reports over ntfy when every Argo CD application is up, or names the ones that
  are not; with `--restore` it also restores the data and names skipped parts.
- **Tailscale without a browser:** the bootstrap logs the Pi in with an OAuth client from
  `host/secrets/tailscale-oauth.yaml` (new SOPS rule) as the tagged device `tag:pi`, whose key does not expire.
  The CI secret check covers `host/secrets/` and `tskey-client-` secrets.
- **Rebuild test in a VM:** `docs/vm-test.md` (UTM). `scripts/rebuild.sh` takes `BRANCH`, `TEST_LAN` and
  `TEST_BACKUP_ROOT`; it writes them to `/etc/luna/site.local.env`, which `config/site.env` reads, so Argo CD
  follows that branch, UFW lets SSH in from the VM network, `restore.sh` reads the backup copy and Tailscale logs
  in as an ephemeral node.
- **Pocket ID**, a passkey-only OIDC provider, as an app in the cluster on its own Tailscale node `id`, with backup
  and restore; its `ENCRYPTION_KEY` comes from SOPS. Grafana and Argo CD log in through it (group
  `luna_admins`), with the local admin kept as break-glass. AFFiNE and Beszel can log in through it too: setup
  steps in `docs/security.md` (client IDs, callback URLs, AFFiNE's `allowPrivateNetwork` for the tailnet issuer);
  both keep these settings in their own database.
- **The AI assistant's own account** `claude` (`host/claude-account.sh`): no password, no sudo, SSH only with the
  YubiKey-backed keys and `restrict`. In Kubernetes it reads state through `claude-readonly`
  (`clusters/dev/apps/ai-access/`), without logs, Secrets, `exec` or changes; logs need a root session.
- **`scripts/laptop/vw`:** the Bitwarden CLI without a stored session. It asks for the master password in the
  terminal on every call, locks again at once and puts passwords on the clipboard for 30 seconds.
- **`docs/secrets.md`:** every secret with its purpose and how to make a new value, the exact settings for the new
  registry token, both Tailscale OAuth clients and the AI server's SSH key, and when each old credential may be
  revoked (Phase 6.1, after the switch; not while the v1 Pi runs).
- **`restore.sh` clears Vaultwarden's `users.key_id`** together with `rsa_key*`. After the account key rotation, the
  stored old id made current clients fail to create items (422 "Invalid key cipher", vaultwarden#7927); the next
  login records the right one.
- **New passwords and keys** (Phase 3.3): Argo CD `wizard`, Grafana admin, AFFiNE database and admin, Plane database,
  `SECRET_KEY` and MinIO, Pocket ID `ENCRYPTION_KEY`; all generated in Vaultwarden and entered by the operator.
- **New SSH key for switching off the AI server** in `homeassistant-kiserver-ssh` (Phase 3.4); on the AI server
  the user `ha-poweroff` may run only `poweroff`. `docs/homeassistant.md` creates the key in a private temporary
  folder and writes it with `sops set`; the old v1 key and sudo rule go in Phase 5.5. `keys/README.md`: losing the
  touch-only YubiKey 2 means replacing every secret.
- **Tailscale OAuth client for the app sidecars** in `tailscale-pwa-oauth` (Phase 3.4, tag `tag:pwa-sidecar`).
- **Tailscale OAuth client for the Pi** in `host/secrets/tailscale-oauth.yaml` (Phase 3.4). `docs/disaster-recovery.md`
  lists the policy rules `tag:pi` needs (devices to the Pi, the Pi to the OpenClaw gateway and the sidecars, the
  wall panel ports) and the current console path (Trust credentials). The wall panel policy in
  `docs/wallpanel.md` names the Pi only as `tag:pi`, since its address changes with every rebuild, and shows no
  addresses. Homepage checks the OpenClaw tile on the gateway port 18789, the only port the Pi may reach there.
- **New registry read token** in `docker-config` and `kubara-env-secret.yaml` (Phase 3.4). `docs/secrets.md`
  shows how to enter a value with `sops set` and the YubiKey, without an editor or the clipboard.
- **`docs/migration-v1-to-v2.md`:** the order of the switch, what changes for the devices, the way back.
- **`scripts/check-lan-exposure.py`** checks from the laptop that only SSH and DNS answer from the LAN.
- **The rebuild measures itself.** `host/scripts/rollout-measure.sh` runs as the service `luna-measure` during the
  rebuild and writes one line per minute (load, memory pressure, swap, memory of k3s and of the pods, answer time
  of the API server). `report` checks the run against fixed limits; the rebuild prints the verdict and puts it in
  its ntfy message ([ADR 0005](docs/adr/0005-core-first-on-8-gb.md), [docs/vm-test.md](docs/vm-test.md)).
- **Dress rehearsal passed** (8 December 2026): a fresh VM, every service in five stages in one run, then the
  restore from `v2-migration`. The numbers are in [ADR 0005](docs/adr/0005-core-first-on-8-gb.md).
  [docs/vm-test.md](docs/vm-test.md) now says what the laptop needs (memory, no second VM) and what to do when the
  VM gets no certificate; [docs/migration-v1-to-v2.md](docs/migration-v1-to-v2.md) warns against flashing the Pi
  several times in a week (Let's Encrypt issues five certificates per name in seven days).

### Changed

- **Core first on the 8 GB Pi ([ADR 0005](docs/adr/0005-core-first-on-8-gb.md)).** The rebuild rolls out the
  platform without the monitoring stack (kube-prometheus-stack, Loki and the Policy Reporter are `disabled` in
  `config.yaml`) and only the apps listed in the new `clusters/dev/apps.enabled`, one stage per line: ntfy,
  Pocket ID, Vaultwarden, the PWAs, Homepage, Beszel and the small helpers. AFFiNE, Home Assistant, Plane and the
  monitoring stack are switched on later, one by one and measured. Two VM runs had tipped over: v1 has 1.5 GB
  free in steady state, the node reserves nothing for k3s, and swap only reaches k3s itself. `bootstrap.sh` now
  copies the platform switches from `config.yaml` to Argo CD's cluster labels on every run.
- **The node protects itself ([ADR 0005](docs/adr/0005-core-first-on-8-gb.md)).** k3s reserves 2200 MiB for itself
  and 500 MiB for the system, the kubelet evicts pods below 500 MiB of available memory (before, never for
  memory), and k3s itself is kept out of swap. About 4.7 GiB of 8 GB are left for pods; what does not fit stays
  `Pending`. `bootstrap.sh` restarts k3s when its configuration changes and reports the allocatable memory.
- **AFFiNE, Home Assistant and Plane are switched on again** in `clusters/dev/apps.enabled`, each as its own
  stage. Core plus AFFiNE passed the measured rebuild in the VM, a restart of k3s and a reboot. Their requests
  follow the measurement (AFFiNE: app 384 MiB, Postgres 144 MiB, Redis 24 MiB; Home Assistant 512 MiB; Plane:
  API 208, worker 224, web 96, MinIO 112, Postgres 64, Redis 16 MiB). The monitoring stack stays off: with all
  three on, about 170 MiB of the 4.7 GiB for pods are left.
- **Memory requests follow measurements ([ADR 0005](docs/adr/0005-core-first-on-8-gb.md)).** Argo CD, Kyverno,
  cert-manager, external-secrets and Traefik request what they were measured to use plus about 30 %, with
  unchanged limits; the core now requests about 2.6 GiB instead of 3.6 GiB. ntfy, Vaultwarden, Homepage,
  `jarvis-control` and the Tailscale sidecars requested less than they use and were raised. The limit of
  cert-manager's cainjector goes from 150 to 192 MiB (it used 124).
- **The firewall step retries.** On a node where k3s already runs, `ufw` could fail with `ERROR: initcaps` when
  k3s wrote its own rules at the same moment; `bootstrap.sh` now tries up to five times.
- **Rollout stages wait for progress and for a calm node.** A stage no longer waits a fixed 15 minutes: it waits
  as long as its apps still turn healthy, and goes on after 5 minutes without progress (`STAGE_STALL_MIN`) or
  30 minutes at most (`STAGE_MAX_MIN`). Before each stage the bootstrap waits until the node has room again: load
  below twice the cores and memory pressure (PSI) below 5 %, at most 15 minutes (`CALM_MAX_MIN`). In the VM test
  the AFFiNE and Plane stage started while the node was already overloaded.
- **zram starts with zstd right away.** `systemd-zram-generator` sets up zram as soon as it is installed, with its
  own defaults (`lzo-rle`); the bootstrap's configuration came 40 seconds later and only applied after a reboot.
  The bootstrap now writes the configuration before installing the package, and restarts zram once if it still
  runs with another algorithm while almost nothing is swapped out. On v1, zstd packs swap about 4:1.
- **Grafana gets 384 Mi instead of 256 Mi** (request 200 Mi). On v1 it runs at about 230 Mi; its first start on a
  fresh cluster (creating the database, moving the dashboards into unified storage and indexing them) needs more.
  In the VM rebuild it sat at the limit, kept re-reading its binary and ran into timeouts, which drove the load
  above 20 and left Kyverno without endpoints.
- **MinIO for Plane from Chainguard:** MinIO no longer publishes free images (`minio/minio` and `minio/mc` are gone
  from Docker Hub, quay.io needs a login); v1 only ran from the node's image cache, so the VM rebuild could not
  pull it. MinIO and the `minio-init` job now use `cgr.dev/chainguard/minio` and `minio-client`, pinned by digest
  because Chainguard publishes only `latest` for free. The job needs no shell: `mc` reaches MinIO through
  `MC_HOST_local`.
- **Containers can signal their own processes on Ubuntu 26.04.** The AppArmor profile that k3s's containerd
  (v2.3.7) loads for every container denies signals between the processes of a container there: Postgres stood
  still for five minutes at a time and never became ready, Go programs lost their `SIGURG`.
  `host/apparmor/cri-containerd.apparmor.d` is that profile plus the two rules of the upstream fix; the bootstrap
  loads it before k3s starts ([ADR 0005](docs/adr/0005-core-first-on-8-gb.md)).
- **AFFiNE and Plane become healthy on a rebuilt node.** Their manifests still defined the volumes of Postgres 16
  as a way back. Nothing mounts them, so on a new node they stayed `Pending` and Argo CD kept the applications at
  `Progressing` although every pod ran. The two claims are removed.
- **The boot report no longer holds up the boot.** `boot-report.service` waited up to 15 minutes as a oneshot
  unit; until then systemd reported the system as `starting`, and `cloud-init status --wait` in
  `scripts/rebuild.sh` hung after a reboot. It also always waited the full time while Home Assistant was not
  rolled out. The unit now counts as started at once, and the report checks Home Assistant only if it is there.
- **Postgres for AFFiNE and Plane gets a startup probe** (up to 10 minutes). In the VM test the liveness probe
  killed both databases while they were still starting under load (exit 137), 88 times in six hours.
- **The bootstrap sets up zram swap** (4 GB, zstd, `vm.page-cluster=0`), as on the v1 Pi since the
  [2026-06-12 incident](docs/incidents/2026-06-12-argocd-oom-crashloop.md). It had been added by hand and was
  missing from the rebuild: the VM test froze the same way, with the kernel re-reading evicted program code at
  about 700 MB/s.
- **The bootstrap rolls the apps out in stages:** first the platform from kubara's ApplicationSet (Traefik,
  cert-manager, external-secrets, kube-prometheus-stack, Kyverno and its policies), then the own apps in three
  groups, AFFiNE and Plane last. Each stage waits until its apps are healthy, at most 15 minutes, then goes on
  anyway. Everything at once took the 8 GB VM to a load above 30 with almost no free memory. Kyverno now comes
  before the own apps, because its rules check pods only when they are created.
- **The bootstrap runs kubara again after an aborted run:** it skipped kubara as soon as `argocd-server` existed,
  so a run that broke off halfway never installed the CRDs, and Traefik waited for `ServiceMonitor` forever.
  Now it skips only when Argo CD runs and both CRD sets are there. Found in the VM test.
- **The Argo CD project allows the Homepage chart repository:** the project listed no repositories, so only the
  project's own repo secret counted and the Homepage app was refused on a new install.
- **The bootstrap creates Argo CD's `argocd-redis` secret** when it is missing: the chart's `redis-secret-init`
  job is a Helm hook, which kubara skips, so on a fresh cluster no Argo CD pod started. Random value made on the
  Pi, as the job would. Found in the VM test.
- **kubara installs the missing CRDs on a fresh cluster** (`--with-es-crds`, `--with-prometheus-crds`, only when
  they are absent): the Argo CD chart needs `ClusterExternalSecret` and `ServiceMonitor` before Argo CD can manage
  external-secrets and kube-prometheus-stack. A failed bootstrap reports to ntfy once instead of retrying for two
  minutes (ntfy runs in the cluster, which is not there yet). Found in the VM test.
- **The bootstrap installs Helm** (v3.22.1, pinned and checked against SHA-256): kubara calls `helm` to install
  Argo CD, and Ubuntu has no Helm. On v1 it had been installed by hand. Found in the VM test.
- **kubara gets the kubeconfig explicitly** (`--kubeconfig`) in `bootstrap.sh` and `argo-upgrade.sh`: kubara reads
  only `~/.kube/config`, not `KUBECONFIG`, and root has none. Found in the VM test (Phase 4); kubara's fatal
  errors (`FTL`) now show in the output.
- **Every app in the cluster.** Lern-PWA, Fitness-PWA and Ausrichtung run in `clusters/dev/apps/<app>/` instead
  of Docker Compose: images from the GitHub registry pinned by digest, SQLite on a volume, own Tailscale node per
  app. All sidecars, the Luna PWA's included, log in with one Tailscale OAuth client instead of auth keys that
  expire. The Luna PWA pulls its images from the registry instead of local builds. Homepage checks the PWAs
  through their in-cluster services.
- **Home Assistant in the cluster** (`clusters/dev/apps/homeassistant/`, `docs/homeassistant.md`) with host
  networking and a Kyverno exception for its namespace only. Switching the AI server on and off stays; the new SSH
  key may run only `poweroff` as its own user there, and the AI server's host key is pinned.
- **Backup and restore** of the PWAs and Home Assistant read and write their cluster volumes instead of the old
  Docker folders; archive names stay the same, a missing volume is reported and skipped. `restore.sh` can run
  right after the bootstrap: each part waits up to 15 minutes until its Argo CD application is healthy and its
  volumes exist, and a part that is not ready or fails is skipped instead of stopping the whole restore. A backup
  without Pocket ID (older than v2) means "start empty", not a failure. Restoring Vaultwarden deletes its
  `rsa_key*` files, so it makes a new key pair and every older session ends.
- **SSH** accepts only YubiKey-backed keys (`sk-ssh-ed25519`) with a touch on every login, and only post-quantum
  hybrid key exchange (`mlkem768x25519-sha256`, `sntrup761x25519-sha512`). Root may log in only with these keys;
  `bootstrap.sh` installs root's `authorized_keys` from `keys/ssh/`. Agent and X11 forwarding are off.
- **sudo needs a YubiKey plugged into the Pi** (`pam_u2f`, no password), so it cannot be used remotely; console
  login needs password and YubiKey. `host/pam/setup-u2f.sh` removes every `NOPASSWD` entry and runs as the last
  step of `bootstrap.sh`.
- **Root only for root work.** `bootstrap.sh`, `restore.sh`, `host/updates.sh`, `host/scripts/argo-upgrade.sh` and
  `scripts/apply-tailscale-serve.sh` run as root over SSH with a YubiKey instead of as the operator with sudo.
  Cluster admin, the Pi's age key (`/root/.config/sops/age/keys.txt`) and kubara's `.env` are root only; the
  operator account keeps the repository clone but no longer gets a kubeconfig.
- **Secrets on v2 keys.** Every SOPS file is encrypted to the four v2 recipients (post-quantum Pi and paper keys,
  two YubiKeys). The nine files still on the v1 keys are placeholders until the operator enters new values;
  `kubara-env-secret.yaml` has no Git token any more.
- **No GitHub credentials on the Pi:** `bootstrap.sh` neither logs in `gh` nor writes `~/.git-credentials`, Argo CD
  reads the public repository anonymously (kubara's placeholder credentials are removed after each run), and the
  weekly report uses the public search API.
- **Vaultwarden** has no invitations, organisations, Send or emergency access; the admin page is off.
- **Pinned installers:** `bootstrap.sh` no longer pipes installers into a root shell. The k3s install script and
  binary and the Pi-hole install script (v6.6) are pinned and checked against SHA-256 first; a malformed pinned
  value fails instead of passing with a warning.
- **Site values in one file:** the host scripts read the tailnet name, the ntfy address and the GitHub owners from
  `config/site.env` instead of eight hardcoded copies; `host/ufw.sh` reads the LAN range from it too, so a test VM
  in another network works. These values are not secret.
- **Documentation for v2.0:** README, `docs/security.md`, `docs/disaster-recovery.md` and `docs/operations.md`
  describe v2.0: status "v2.0 built, rebuild test pending", Pocket ID, Home Assistant and the own apps in the
  cluster, the port map with the apps' own tailnet names, the security phases as v2.0 implements them, the single
  backup medium as a decision.
- **A rebuild that is not green says so.** `host/scripts/rebuild-run.sh` ends with exit code 1 when applications
  are still not `Synced`/`Healthy` after the waiting time, so `scripts/rebuild.sh` reports "mit Fehler beendet"
  instead of "Neuaufbau fertig". The count in the ntfy title keeps the last known total when the API server does
  not answer (it read "13 von 0 Apps" on an overloaded node). The verdict of the measurement still does not change
  the exit code.
- **The Pi can be rebuilt from a branch without becoming a test machine.** `BRANCH=v2 scripts/rebuild.sh <ip>` no
  longer makes the node ephemeral in the tailnet; only `TEST_LAN` or `TEST_BACKUP_ROOT` do that. The switch to v2.0
  runs from `v2` before the merge into `main` ([docs/migration-v1-to-v2.md](docs/migration-v1-to-v2.md)).
- **Pi-hole answers the tailnet.** `host/pihole/pihole.base.toml` sets `dns.listeningMode = "ALL"`: the default
  `LOCAL` ignored every tailnet device, because `tailscale0` is a /32, so the Pi as the tailnet's nameserver timed
  out and devices fell back to the public resolver without blocking. UFW still limits port 53 to the LAN and the
  tailnet. After a rebuild the Pi's new tailnet address goes first among the global nameservers
  ([docs/disaster-recovery.md](docs/disaster-recovery.md)).
- **What the switch taught, written down.** Home Assistant 2026.x ignores the `http:` block in
  `configuration.yaml`; the seed drops it, and `docs/homeassistant.md` sets up the reverse proxy in the web
  interface through an SSH tunnel. `docs/secrets.md` shows how a changed SOPS value reaches the running Pi, which
  neither Argo CD nor repo-sync does. `docs/operations.md` explains the test boot of new kernels and initrds
  (piboot) and how to restart the Pi by hand. AFFiNE's OIDC setting needs `"args": {}`. The migration steps for
  OpenClaw and Home Assistant match the plan again, and Phase 4.1, 4.2 and 5.1 to 5.5 are ticked.
- **The rebuild waits for unattended-upgrades.** Right after the first boot, `apt-daily-upgrade.timer` catches up
  on its missed run, and `bootstrap.sh` stopped with exit code 100 because unattended-upgrades held the dpkg lock
  (rebuild of 8 December 2026). It now waits up to 30 minutes for `apt-daily` and `apt-daily-upgrade` to finish
  and says so. `host/apt/90-dpkg-lock-timeout.conf` lets every later `apt-get` wait up to 15 minutes for the lock
  instead of failing at once.
- **The Sunday reboot really waits for updates.** `host/scripts/reboot-if-required.sh` meant to hold the reboot
  while repo-sync or unattended-upgrades runs, but asked `systemctl is-active --quiet`, which says "not active"
  for a running oneshot unit (its state is `activating`). It now counts that state as busy.
- **The rebuild checks the Pi's tailnet name.** On 8 December 2026 the Pi came up as `raspberrypi-1-1`, and
  Tailscale Serve had to be reset after the rename. `bootstrap.sh` now compares the name with `SITE_FQDN` right
  after the Tailscale login; if it differs, it shows how to rename the machine in the admin console and waits up to
  30 minutes, so Serve is set up under the right name. A test VM (`TAILSCALE_EPHEMERAL=true`) has its own name and
  is not checked.
- **Switching the Pi to `main` at the release is one script.** Until v2.0 is merged, Argo CD on the Pi follows
  `v2`. `host/scripts/switch-to-main.sh` checks that `main` holds everything that runs, removes the branch setting
  from `/etc/luna/site.local.env` (never on a test VM), moves the clone to `main`, applies the OIDC secrets for
  Argo CD and Grafana, runs `argo-upgrade.sh` for the Pocket ID login, applies the apps from `apps.enabled` again
  and waits until everything is green and nothing points at `v2` any more. `--check` only reports.
  `argo-upgrade.sh` now says why it refuses before the release: kubara always points the ApplicationSets at
  `main`, which would pull the platform back to the old state.
- **Release day has a checklist.** `docs/release-v2.md` orders Phase 6: set up commit signing with the YubiKey,
  take `main` into `v2` with `merge -s ours` (a plain merge would re-apply the revert of #104 and stopped with
  conflicts in 35 files), merge `v2` into `main` with a merge commit, tag and publish v2.0.0, run
  `switch-to-main.sh`, require signed commits on `main`, revoke the old credentials, and what follows two weeks
  later. Git signs through Homebrew's `ssh-keygen` (the one macOS ships cannot use a security key), behind a
  wrapper that announces the touch; all three public keys go to GitHub as signing keys.

### Removed

- **Luna Dashboard (luna-pwa, luna-adapter)** from the rollout: its application, manifests, SOPS file, Homepage
  entry and the `tailscale serve` port 10004. It is being reworked and returns in a new version as a special task
  in v2.0 ([v2 plan](docs/v2-plan.md)); until then OpenClaw is reached through Signal (plan step 5.6). In the VM
  test it only crash-looped, because its OpenClaw values stay placeholders until the switch.
- **Docker on the host:** `bootstrap.sh` neither installs Docker nor starts Compose apps. `pi-autodeploy`, the
  Renovate container, `check-ts-key-expiry.sh`, `host/apps*` and the user crontab are gone. The new
  `host/scripts/repo-sync.sh` only keeps the repository clone on the Pi current; boot and weekly report check pods
  and repo-sync instead of containers and deploys.
- **`host/claude-sudo`**, the time-limited passwordless sudo window for the AI assistant. Root needs a YubiKey,
  either over SSH (touch on the laptop) or for sudo (key in the Pi).
- **Beaver Habits:** manifests, Argo CD application, Homepage tile, Tailscale serve port 10009, and its backup and
  restore steps. It was no longer in use.
- **`tailscale serve` ports 10000 and 10011:** they pointed at host apps that no longer exist.
- **Unused secrets:** the Vaultwarden admin token (ExternalSecret and SOPS file) and the
  `openclaw-dashboard-token`.

## [1.0.0] - 2026-12-04

The setup as it ran on Ubuntu 24.04 until the switch to v2.0.

### Added

- `docs/security.md`: hardware keys as the root of trust, as implemented on 3 and 4 December 2026 (two
  YubiKeys, `ed25519-sk` SSH only, `gh` token encrypted with age + `age-plugin-fido2-hmac`, approval windows),
  with its limits and the next phases. Replaces the earlier "planned hardening" section.
- `docs/adr/0001-enforce-hardware-key-at-the-target.md`: why the target enforces the key and the control
  station only shows and triggers.
- `host/ssh/10-hardening.conf`: SSH with keys only and no root login is now part of the repo; `bootstrap.sh`
  installs it and checks it with `sshd -t` before reloading.
- `docs/security.md`: how the AI assistant gets host access, including the current permanent `NOPASSWD`
  entry, and the planned move to hardware security keys (YubiKey) for SSH, sudo, accounts and the age key.
- Publishing basics: `.env.example` for `kubara bootstrap`, issue forms (bug, idea) with a link to private
  vulnerability reporting, and a pull request template.
- Wall panel: an old Android tablet shows Homepage and Home Assistant in kiosk mode and is treated as an
  untrusted device (`tag:wallpanel`), see [docs/wallpanel.md](docs/wallpanel.md).
- Direct `tailscale serve` entry points that bypass Traefik: `:10012` for Homepage (Service
  `homepage-wallpanel`) and `:10013` for Beszel.
- Pi-hole statistics widget on Homepage. The app password stays server-side in the Secret
  `pihole-homepage-key`.
- Provisioning scripts for the tablet in [scripts/wallpanel/](scripts/wallpanel/).
- Updates without manual work on the host: `pi-autodeploy` deploys the Docker Compose apps after merges
  (green CI only, backup first, rollback if not healthy), a Sunday reboot runs only when an update requires
  it, and ntfy gets a report after every boot and a weekly summary. See
  [docs/operations.md](docs/operations.md#updates-run-on-their-own).
- `host/scripts/argo-upgrade.sh` applies a merged argo-cd chart update with filtered `kubara` output.
- External watchdog: `pi-heartbeat.timer` pings an external service every hour, which sends an e-mail when
  the Pi goes silent. ntfy runs on the Pi itself and cannot report the Pi's own outage. See
  [docs/operations.md](docs/operations.md#external-watchdog).
- `host/updates.sh` installs the update automation on its own; `bootstrap.sh` calls it.

### Changed

- Security docs no longer claim that nothing is reachable from the local network: DNS and key-only SSH are
  open there. The host firewall trusts the tailnet interface; per-device limits come from the Tailscale ACLs.
- README no longer says that no data leaves the local network: the OpenClaw backend runs on a cloud VM,
  reached only through the tailnet.
- The pull request template no longer forbids tailnet names and internal IPs, which are documented on purpose.
- CI pins `actions/checkout` to a commit hash and runs with `TZ=Europe/Berlin`.
- `.gitignore` also excludes keys, certificates, databases and backups.
- README: nine postmortems, port map with 14 ports and 17 services, the Oracle VM hosts OpenClaw (no test
  sandbox any more); copyright entered in `LICENSE`.
- Renovate runs for every own repo with a `renovate.json` (autodiscover) at 01:30 instead of only for this
  repo at 02:30. Minor updates of stateless helper images auto-merge, and Renovate now tracks k3s
  (`K3S_VERSION` in `bootstrap.sh`) and Home Assistant (pinned to 2026.9.4 instead of `stable`).
- unattended-upgrades also updates Docker and runs at 02:15 instead of in the morning.
- Renovate runs a pinned image (version and digest) instead of `latest` and updates itself three days after
  a release at the earliest.
- The Homepage tile for Beszel links to `:10013`, and the `beszel` Service has a pinned ClusterIP.
- Tailscale on the host runs 1.104.4 and is no longer pinned to 1.102.5. Since 1.104 `tailscale serve`
  only answers on `tailscale0`, see [docs/operations.md](docs/operations.md).

### Fixed

- pi-autodeploy deployed only the first app in `host/apps.txt`: `docker compose exec` (the backup before an
  update) read the rest of the list from stdin. The list is now read before the loop.
- Renovate ran out of memory with all repos in one process (Node heap ~384 MB in the 768 MB container). The
  mesh now runs in a process of its own, and the ntfy alert shows the error lines instead of a stack trace.
- Homepage status checks (`siteMonitor`) use internal addresses. Through the serve URLs they fail with
  Tailscale 1.104 and later.

### Removed

- The OpenClaw gateway token in the Homepage link, together with its ExternalSecret. Links reach every
  browser that opens Homepage, the panel included.

### Security

- Traefik ports can be bypassed with a forged `Host` header: `tailscale serve` derives `X-Forwarded-Host`
  from it, and the IngressRoutes match on that header. Restricted clients therefore only get direct ports.
- The Pi-hole web interface now requires a password.

[Unreleased]: https://github.com/Guppy997/luna-sovereign-mesh/compare/v2.0.1...HEAD
[2.0.1]: https://github.com/Guppy997/luna-sovereign-mesh/compare/v2.0.0...v2.0.1
[2.0.0]: https://github.com/Guppy997/luna-sovereign-mesh/compare/v1.0.0...v2.0.0
[1.0.0]: https://github.com/Guppy997/luna-sovereign-mesh/releases/tag/v1.0.0
