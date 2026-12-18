# Luna Sovereign Mesh v2.0: Plan

Started on 4 December 2026. v2.0 rebuilds the whole setup on Ubuntu 26.04 LTS: new credentials everywhere, post-quantum encryption for everything secret, every app in the kubara/k3s cluster without Docker, and a rebuild that takes one command.

Decisions behind it:

- [ADR 0001](adr/0001-enforce-hardware-key-at-the-target.md): the target enforces the hardware key
- [ADR 0002](adr/0002-human-only-secrets-with-a-hardware-gated-vault.md): only the operator sets secrets; Vaultwarden is the single source of truth
- [ADR 0003](adr/0003-one-command-rebuild.md): rebuild with one command; the Pi's key is stored encrypted in the repository
- [ADR 0004](adr/0004-one-runtime-no-docker.md): one runtime: every app runs in the cluster, Docker is removed
- [ADR 0005](adr/0005-core-first-on-8-gb.md): core first: the rebuild starts with the core on the 8 GB Pi, heavy services join one by one

## What v2.0 improves over v1.0

| | v1.0 | v2.0 |
|---|---|---|
| Deployment | GitOps for the cluster, scripts and Docker Compose for host apps | One path: everything through Git and Argo CD |
| Container runtimes | containerd (k3s) and Docker | containerd only |
| Root through the back door | the operator account is in the `docker` group | no `docker` group exists |
| Images of own apps | built on the Pi | built in CI, pinned, pulled from a private registry |
| Secrets in plaintext on the Pi | Tailscale keys of the sidecars, Renovate token, Git credentials | none of these exist any more |
| Encryption of secrets and backups | age X25519 | age ML-KEM-768 + X25519 (post-quantum hybrid) |
| Root | passwordless sudo entry | only through SSH with a YubiKey (touch on the laptop); no remote sudo |
| AI assistant on the Pi | same account as the operator, can read every secret | own account, read-only role without Secrets, no Docker, no sudo |
| Secrets | created in several places | set only by the operator, vault is the single source of truth |
| Rebuild | several manual steps | flash, one command on the laptop, touch |
| Rebuild tested | once, by hand | in a VM on the laptop, every three months |

## Principles

- **The operator alone sees and sets secrets.** The AI assistant prepares files with placeholders and never runs a command that prints a secret.
- **Every change goes through a pull request into `v2`.** The operator merges. `main` stays on v1 until the switch.
- **The old Pi keeps running until v2.0 has passed the rebuild test.**
- **Both YubiKeys are enrolled everywhere:** SSH, root, age, Vaultwarden, Pocket ID. One key is enough to get in.
- **Secret means encrypted, everything else stays plain.** Hostnames, tailnet name, ports and user names are not secrets; they are collected in one configuration file for the scripts, unencrypted.

## Data

| Data | v2.0 |
|---|---|
| Vaultwarden | new master password and YubiKeys on the **old** Pi first, then restored; `rsa_key.pem` is not restored, so every old session ends (`restore.sh` deletes `rsa_key*` on every restore) |
| AFFiNE (database, files) | restored |
| Plane (database, uploads) | restored |
| Lern-PWA, Fitness-PWA, Ausrichtung | restored into volumes in the cluster |
| Pocket ID | new; part of the backup from then on |
| Beaver Habits | **removed**; a final archive is kept |
| Home Assistant | **fresh**, in the cluster |
| Pi-hole | fresh from the configuration in this repository; stays on the host, without Docker |
| Metrics and logs | not carried over |
| Kubernetes secrets, age keys, tokens | **not carried over**; all replaced |

## Phase 0: Keys (on the laptop, operator) — done 5 December 2026

- [x] 0.1 age identity on **YubiKey 1** (backup key, PIN) with `age-plugin-fido2-hmac -g`, no identity file on disk
- [x] 0.2 the same on **YubiKey 2** (daily key, touch only)
- [x] 0.3 new recovery key with `age-keygen -pq`, on paper only; only its public recipient is kept
- [x] 0.4 new Pi key with `age-keygen -pq`, never written in plaintext: `pi-identity.yubikeys.age` (YubiKey 1 and 2) and `pi-identity.recovery.age` (paper key)
- [x] 0.5 tests: each YubiKey and the paper key decrypt the Pi key; encrypting to the YubiKeys needs no key present; SOPS 3.13.3 encrypts to all four recipients and decrypts with a YubiKey

**Finding:** age refuses to mix post-quantum and classic recipients in one file, and it treats the `fido2-hmac` plugin recipients as classic. Their stanzas do carry an ML-KEM-768 + X25519 hybrid (same header size as `mlkem768x25519`), but plugin v0.6.0 does not tell age so. Consequences:

- The Pi key is stored as two files instead of one.
- Backups are encrypted to the Pi key and the paper key only, both native post-quantum age recipients. The YubiKeys reach the backups through the Pi key. Backups then do not depend on the plugin at all.
- SOPS is not affected: it encrypts its data key to each recipient separately.

## Phase 1: Secure the data (assistant, with approval) — done 5 December 2026

Runs after step 3.1 (Vaultwarden on the old Pi has its new master password), so the copy already holds the new state.

- [x] 1.1 Folder `v2-migration` on the backup stick: the archives to keep, decrypted with the old key and re-encrypted to the new recipients in one stream, no plaintext on disk
- [x] 1.2 Each archive opens through the Pi key (unlocked with a YubiKey); decrypted sizes match the source backup byte for byte
- [x] 1.3 Encrypted copy on the laptop (about 335 MB)
- [x] 1.4 The backup cleanup only removes folders named `20*`, so `v2-migration` stays

## Phase 2: Rebuild the repository (one pull request per workstream into `v2`)

### W1: Clean up

- [x] One plain configuration file for the site values used by the scripts
- [x] Remove Beaver Habits and leftovers
- [x] Renovate rules for the tool versions in `bootstrap.sh`

### W2: Keys

- [x] `.sops.yaml` with four recipients: Pi, YubiKey 1, YubiKey 2, recovery key
- [x] `backup.sh` encrypts to the Pi key and the paper key (native post-quantum recipients; see the finding in Phase 0), read from `keys/recipients/`; the old SOPS key is no longer backed up
- [x] The public recipients and the two encrypted Pi key files are in `keys/`
- [x] CI also rejects post-quantum age secret keys (`AGE-SECRET-KEY-PQ-1`)

### W3: Host secure from the start

- [ ] Ubuntu 26.04 LTS; `sudo-rs` and the Rust coreutils tested with every script
- [x] SSH: only `sk-ssh-ed25519` keys; key exchange only `mlkem768x25519-sha256` and `sntrup761x25519-sha512` (both post-quantum hybrid); no passwords
- [ ] Root only through SSH with the YubiKey-backed keys (`PermitRootLogin prohibit-password`, root's `authorized_keys` contains only the two `sk` keys); every root session needs a touch on the laptop. FIDO2 is not forwarded over SSH, so `pam_u2f` cannot guard a remote `sudo`
- [x] No sudo rights for anyone remotely; `pam_u2f` only for the local console, with a YubiKey plugged into the Pi: sudo needs the key in the Pi (no password), console login needs password and key, every `NOPASSWD` entry is removed, `claude-sudo` is gone ([`host/pam/setup-u2f.sh`](../host/pam/setup-u2f.sh)). The YubiKeys are registered once for the fixed origin `pam://luna` (`keys/pam/u2f_keys`). `bootstrap.sh` and `restore.sh` still call `sudo` many times, so they run as root from W5 on
- [x] Account for the AI assistant (`claude`, [`host/claude-account.sh`](../host/claude-account.sh)): no password, no sudo, no `docker` group, no system logs; SSH only with the YubiKey-backed keys and `restrict` (no forwarding, no terminal). Kubernetes role `claude-readonly` ([`ai-access`](../clusters/dev/apps/ai-access/manifests/claude-readonly.yaml)): read state, but no logs, no Secrets, no `exec`, `attach`, `port-forward`, no changes. Not the built-in `view`, because that allows `pods/log`. Logs and everything else that needs root: as root over SSH, only after a touch on the YubiKey
- [x] Every program and installer that `bootstrap.sh` downloads is checked against a pinned SHA-256 before it runs or is unpacked: sops, age, yq, kubara, beszel-agent, the k3s install script and binary, the Pi-hole install script. Nothing is piped into a shell any more. Not pinned, because nothing of it runs: the Tailscale apt key and source list (apt checks the packages against that key) and the DNS root hints (DNSSEC checks the answers)
- [x] Firewall and unattended upgrades as in v1; with Docker gone, UFW also covers host-network apps (Home Assistant's port 8123 stays closed to the LAN unless a device needs it). Measured on 5 December 2026 from the LAN: only 22 and 53 answer; 9100 (node exporter, `hostNetwork` like Home Assistant later) is closed, so no new rule is needed. The LAN range comes from `config/site.env`. [`scripts/check-lan-exposure.py`](../scripts/check-lan-exposure.py) repeats the measurement and fails on any other open port; it runs in Phase 4, Phase 5 and the weekly check

### W4: One runtime (ADR 0004)

- [x] Lern-PWA, Fitness-PWA and Ausrichtung as apps in the cluster, data on volumes. Each keeps its own Tailscale node and hostname (sidecar, as the Luna PWA already did), not a `tailscale serve` port: Android WebAPKs tell apps apart by hostname only. All sidecars, the Luna PWA's included, log in with one Tailscale OAuth client, which does not expire; a rebuild with empty volumes needs no new key. Deployments use `Recreate`, so SQLite and the Tailscale state are never open twice
- [x] GitHub Actions in the app repositories build pinned images into the GitHub registry (`images.yml`). Images follow their repository: public for lern-pwa and fitness-pwa, private for ausrichtung and luna-pwa. The cluster pulls with a read-only token from SOPS (kubara's `image-pull-secret`, given to every namespace labelled for this project), and every Deployment references it
- [x] luna-pwa and luna-adapter from the registry instead of local builds
- [x] Home Assistant in the cluster with host networking ([docs/homeassistant.md](homeassistant.md)): pinned image, configuration on a volume, base configuration copied only on the first start, no `/run/dbus`. Kyverno exception for its namespace only (host network, host ports, writable root filesystem; privilege escalation stays forbidden). Switching the AI server on (Wake-on-LAN) and off (SSH) stays; the new key may run only `poweroff` as its own user on the AI server, and the AI server's host key is pinned
- [ ] Renovate as the GitHub app instead of a container with a token on the Pi (repository side done: no Docker Compose manager, no self-update rule; the operator installs the app; until the switch the old container keeps running on the v1 Pi)
- [x] Remove `pi-autodeploy`, Docker and everything that installed or used them: Docker install and group, Compose apps, `apps.txt`, the Renovate container and its key-expiry check, the Docker rule for unattended upgrades, the user crontab (app-internal backups; the nightly backup covers the data). `pi-autodeploy` also kept the repository clone current; [`host/scripts/repo-sync.sh`](../host/scripts/repo-sync.sh) does only that now (fast-forward on a clean `main`, no credentials). Boot and weekly report check pods and repo-sync instead of containers and deploys
- [x] Backup and restore of the PWAs and Home Assistant work on their volumes instead of the old Docker folders (`host/backup.sh`, `restore.sh`): same archive names, consistent SQLite snapshots, a missing volume is reported and skipped. Restore follows the Vaultwarden path (pause Argo CD, scale to 0, replace the volume). The Tailscale state volumes are not backed up; the OAuth client registers the node again

### W5: Rebuild with one command (ADR 0003)

- [x] cloud-init file: first boot sets up SSH with the YubiKey keys for root and the operator, and waits. Generated from the repository by [`scripts/make-cloud-init.sh`](../scripts/make-cloud-init.sh) (keys, SSH hardening, hostname; another hostname for the VM test), so nothing is kept twice; checked with `cloud-init schema`. No `ubuntu` user, no passwords; the host key is checked against the fingerprint on the Pi's screen
- [x] `bootstrap.sh`, `restore.sh` and the scripts they call run as root (no sudo). The clone stays at `/home/aaron/luna-sovereign-mesh` and belongs to `aaron`, who runs repo-sync and the reports from it; cluster admin, the Pi's key and kubara's `.env` are root only, `aaron` has no kubeconfig. `argo-upgrade.sh` runs git as `aaron`, so root never writes into the clone's `.git`
- [x] One command on the laptop ([`scripts/rebuild.sh`](../scripts/rebuild.sh)): one SSH connection as root, waits for cloud-init, decrypts the Pi key with a YubiKey (PIN if needed) and writes it over SSH without a file on the laptop, clones the repository as `aaron`, starts the bootstrap as a service and follows its output. About two touches; a dropped connection does not stop the bootstrap (`--follow` attaches again)
- [x] Tailscale login with an OAuth client from SOPS (`host/secrets/tailscale-oauth.yaml`, own SOPS rule; scope `auth_keys`, tag `tag:pi`). The Pi becomes a tagged device whose key does not expire; the exit node is approved through `autoApprovers`. The secret reaches `tailscale up` through a root-only file, never as an argument. Without the file the bootstrap falls back to the login link. The operator creates the client and the ACL entries (docs/disaster-recovery.md)
- [x] `tailscale serve` map and Home Assistant base configuration in the bootstrap: both were already there (`scripts/apply-tailscale-serve.sh` in `setup_cluster`; the Home Assistant seed from W4). The Hailo driver is dropped from v2.0: nothing uses the AI HAT yet, and on Ubuntu the driver needs a download behind Hailo's login plus a kernel module rebuilt on every kernel update. It comes back when a workload needs it, for example a small local language model, installed by the bootstrap with a pinned checksum
- [x] `restore.sh` waits per app until database and volume are ready, then restores without questions: each cluster part waits until its Argo CD application is `Synced`/`Healthy` and its volumes are bound (at most `RESTORE_WAIT_MIN`, 15 minutes). Each part runs on its own; one that does not get ready or fails is skipped and named at the end, with the command to repeat it
- [x] Push notification when everything is up: `host/scripts/rebuild-run.sh` runs as the service started by `rebuild.sh`, waits until every Argo CD application is green (at most 20 minutes) and reports over ntfy which are up and which are not. `rebuild.sh --restore` also runs `restore.sh latest` and reports the result; the restore is never automatic, because on a running Pi it would replace today's data with last night's

### W6: Identity and vault

- [x] Vaultwarden: invitations off, admin page off (no `ADMIN_TOKEN`; switching it on for a moment is in [security.md](security.md#vaultwarden)), no organisations, Send or emergency access. One secret less for Phase 3
- [x] Pocket ID as an app (`clusters/dev/apps/pocket-id`): pinned distroless image, SQLite on a volume, `Recreate`, its own Tailscale node `id.<tailnet>.ts.net` like the PWAs, so the passkeys are bound to an address that does not depend on the Pi's name. A pod can reach a sidecar node by its tailnet name (tested on 6 December 2026 against `lern-pwa`: HTTP 200), so the apps can use that address as the OIDC issuer. `ENCRYPTION_KEY` comes from SOPS; the placeholder is too short on purpose, so Pocket ID does not start before Phase 3
- [x] OIDC through Pocket ID for Grafana and Argo CD (W6.2): fixed client IDs `grafana` and `argocd`, PKCE, admin only for the Pocket ID group `luna_admins`, the local admin stays as break-glass with its password in the vault. The client secrets are SOPS placeholders until the clients exist (Phase 5.4, steps in [security.md](security.md#pocket-id)); Argo CD's secret comes through the small app `argocd-oidc`, because kubara's secret template cannot label it for Argo CD
- [x] OIDC through Pocket ID for AFFiNE and Beszel (W6.3): fixed client IDs `affine` and `beszel`, both link the login to the existing account by email, the email login stays as break-glass with its password in the vault. Both keep the OIDC settings in their own database (set up in Phase 5.4, steps in [security.md](security.md#pocket-id)), so nothing changes in the repository; AFFiNE needs `allowPrivateNetwork` for the tailnet issuer. Plane stays on its own login: OIDC is only in Plane's paid editions
- [x] Bitwarden CLI wrapper (W6.4, `scripts/laptop/vw`): the master password is asked in the terminal on every call, one command per unlock, locked again at once; no stored session and no stored master password, not even encrypted for a YubiKey, because ADR 0002 wants knowledge plus possession and the YubiKey already guards the login. Passwords go to the clipboard, which is cleared after 30 seconds if unchanged. Without a terminal it stops, so the AI assistant cannot use it; Claude Code also refuses `bw`, `vw` and `pbpaste`. The CLI logs in with the personal API key, because it cannot do FIDO2 ([security.md](security.md#the-vault-from-the-terminal))

### W7: GitHub and backups

- [x] Argo CD reads the public repository without a token; no Git credentials on the Pi. The app manifests live in this repository and the images come from the registry, so nothing on the Pi clones the private app repositories. kubara 0.9 insists on a Git password, so it gets the placeholder `none` and `bootstrap.sh` (and `argo-upgrade.sh`) remove the credentials from the repository secret afterwards. No `gh` and no `~/.git-credentials` on the Pi; the weekly report asks the public search API anonymously and so sees only the public repositories
- [x] Backups on the stick, encrypted and kept for 14 days. A second copy elsewhere is not part of v2.0 (see "Not in v2.0")
- [x] Pocket ID in backup and restore: `backup.sh` saves `pocket-id-data` like a PWA (consistent SQLite snapshot plus uploads), `restore.sh` has the part `pocket-id`. The backup opens only together with the `ENCRYPTION_KEY` from SOPS

### W8: Documentation

- [x] Disaster recovery, security design and README for v2.0 (#89)
- [x] Migration guide from v1, changelog (#90)
- [ ] One language, English, from the v2.0 release on (open-source standard, as in the operator's `repo-publish-standard`): code comments and script output translated; a "Conventions" section in the repository (English, Conventional Commits, no dashes); a CI check that rejects pull request titles that are not Conventional Commits; the operator aligns the `repo-anlegen` skill, which still asks for German commits. Until the release, commits and pull requests stay German; earlier German commits and pull request titles stay as they are, history is not rewritten

## Phase 3: New secrets (operator)

- [x] 3.1 Vaultwarden on the **old** Pi, done before Phase 1: organisations replaced by folders and deleted, emergency access removed, KDF Argon2id (64 MiB, 6 iterations, 4 threads), FIDO2 on both YubiKeys with the recovery code on paper, new master password (six-word passphrase) with the account encryption key rotated
- [x] 3.2 The assistant creates every SOPS file with placeholders and a list: which field, what for ([secrets.md](secrets.md)). The nine files still on the v1 keys are new, with `ERSETZEN` in every field and the four v2 recipients. `kubara-env-secret.yaml` no longer has `ARGOCD_GIT_PAT_OR_PASSWORD`; `external-secrets-openclaw-dashboard-token.yaml` is gone, nothing read it since #26. Revoking the old GitHub token is the operator's, in 3.3
- [x] 3.3 The operator generates every value in Vaultwarden and enters it with `sops edit` in their own terminal. Done 6 December 2026 with `sops set` ([secrets.md](secrets.md#entering-a-value)). Still `ERSETZEN`, on purpose: the Pocket ID client secrets, the Home Assistant token and the Beszel widget user (they exist only on the new Pi) and the OpenClaw values (changed at the switch, so the v1 Pi keeps its connection)
- [x] 3.4 New tokens: registry read token (`docker-config`, `read:packages` only), Tailscale OAuth clients (`tailscale-pwa-oauth`, scope `auth_keys`, tag `tag:pwa-sidecar`; `host/secrets/tailscale-oauth.yaml`, tag `tag:pi`), SSH key for switching off the AI server (`homeassistant-kiserver-ssh`); the assistant names the exact settings ([secrets.md](secrets.md#new-tokens-phase-34)). The old credentials stay valid until 6.1, because the v1 Pi still uses them. Done 6 December 2026 (#91, #92, #93 and the AI server key); the Tailscale policy has the rules for `tag:pi`

## Phase 4: Rebuild test in a VM on the laptop

- [x] 4.1 Ubuntu 26.04 (ARM64) in a VM with the same cloud-init file, a test hostname and an ephemeral Tailscale node, so it cannot collide with the running v1 Pi. Prepared: [docs/vm-test.md](vm-test.md) (UTM, seed image, backup copy, clean-up); `BRANCH`, `TEST_LAN` and `TEST_BACKUP_ROOT` for `rebuild.sh` make Argo CD follow `v2`, let SSH in from the VM network, read the backup copy instead of the stick and log Tailscale in as an ephemeral node. The real Phase 4 runs after W6 and Phase 3: until then nine SOPS files are still encrypted to the v1 keys
- [x] 4.2 Rebuild with one command; restore from the copy on the laptop. Dress rehearsal on 8 December 2026: a fresh VM, every service in five stages in 20 minutes, 19 of 19 applications green, then the restore ([ADR 0005](adr/0005-core-first-on-8-gb.md))
- [x] 4.3 Check: every service runs, data is there, the assistant cannot read Secrets, root over SSH needs a YubiKey touch, remote `sudo` is refused, old passwords do not work. Done on 10 December 2026 on the real Pi instead of the VM: 19 of 19 applications Synced/Healthy; the account `claude` is refused Secrets, pod logs, `exec` and every change, cannot read the Pi's key, the cluster config or `.env`, and sees only its own journal; sshd accepts only `sk-ssh-ed25519` keys, no passwords, key exchange `mlkem768x25519`/`sntrup761` only; `sudo` as `aaron` over SSH fails; the old Vaultwarden master password and the old AFFiNE password are refused
- [x] 4.4 Fix, repeat; afterwards delete the VM, its data and its node in the tailnet. Two runs on 6 and 7 December 2026 tipped the 8 GB VM over during the rollout; the analysis and the way on are in [ADR 0005](adr/0005-core-first-on-8-gb.md): core first, then protect the node, measure with fixed criteria, and switch AFFiNE, Home Assistant, Plane and the monitoring stack on one by one. The dress rehearsal on 8 December passed (4.2); the VM, its seed image and the logs were deleted on 10 December 2026, and the tailnet has no test nodes left

## Phase 5: Switch

The order and what changes for the devices: [migration-v1-to-v2.md](migration-v1-to-v2.md).

- [x] 5.1 Final backup and final re-encryption into `v2-migration`
- [x] 5.2 Flash the Pi's SSD with Ubuntu 26.04 and the cloud-init file; run the rebuild command. Done 8 December 2026 from `v2`; the restore brought back AFFiNE, Plane, Vaultwarden and the PWAs
- [x] 5.3 Check what the VM could not: backup stick, network. The nightly backup reports success; from the LAN only 22 and 53 answer; Pi-hole answers the LAN and, since 10 December, the tailnet
- [x] 5.4 Pocket ID: passkeys on both YubiKeys, group `luna_admins`, OIDC clients for Grafana, Argo CD, AFFiNE and Beszel and their secrets ([security.md](security.md#pocket-id)). Done 9 December 2026; AFFiNE logs in through Pocket ID. Not yet: Beszel's side of the login and its widget user, and Argo CD's login, which comes with the release
- [x] 5.5 Home Assistant is ready to be set up; AI server: user `ha-poweroff` with the new key, old key removed ([docs/homeassistant.md](homeassistant.md)). Done 10 December 2026: set up through the tunnel, token in SOPS, switching on and off tested, old key and sudo rule gone
- [x] 5.6 OpenClaw through its own app instead of Signal, so the assistant is reachable without the Luna Dashboard. *Done 18 December 2026: the v1 Pi's device is removed from the gateway on the cloud VM, the gateway token is replaced (the new one is only in the vault), failed logins are rate limited, and the phone is paired with the OpenClaw app through the tailnet with limited operator rights. Signal stays an option for later: it would be an inbound channel from the internet and needs its own number and tighter agent rights first* ([secrets.md](secrets.md#openclaw-cloud-vm))

**Fallback** if the switch fails: flash Ubuntu 24.04, check out `v1.0.0`, restore the old Pi key from the backup stick with the old recovery key.

## Special task in v2.0: Luna PWA, new version

The Luna Dashboard (luna-pwa and luna-adapter) is not part of the rebuild any more: it was removed from `v2` on 8 December 2026 because it is being reworked. Until the new version exists, OpenClaw is used through its own app (5.6).

- [ ] L.1 Rework the Luna PWA in its own repository; decide what it still needs next to the OpenClaw app
- [ ] L.2 Bring it back into the cluster as its own app with its own tailnet node, new OpenClaw token and device key in SOPS, an entry on the Homepage and in the bootstrap's app list; measure its memory before it joins the rollout

## Phase 6: Close

Release day, step by step: [release-v2.md](release-v2.md).

- [x] 6.1 Revoke old tokens (GitHub, Tailscale, Docker Hub) and remove the old devices from the tailnet. *Done 12 December 2026: the v1 Pi's GitHub token with repository access and two expired tokens deleted (the `registry pull (v2)` token stays); all five Docker Hub tokens deleted, v2 pulls from Docker Hub without a login; in Tailscale only the two new OAuth clients are left (`tag:pi`, `pwa-sidecar`), no old auth keys; the v1 Pi had already left the tailnet.*
- [x] 6.2 GitHub: `main` only through pull requests with passing CI, secret scanning with push protection, commits signed with a YubiKey. *Done 11 and 12 December 2026: Git signs through Homebrew's `ssh-keygen` behind a wrapper that announces the touch, all three keys are signing keys on GitHub, the ruleset "main schützen" requires signed commits.*
- [x] 6.3 Merge `v2` into `main`, release `v2.0.0`; from here on commits and pull requests are English. *Done 11 and 12 December 2026: #139 took `main` into `v2` with `merge -s ours`, #140 merged `v2` into `main`, signed tag and release v2.0.0, the Pi switched to `main` with `switch-to-main.sh` (two script bugs fixed in #141 and #142), Argo CD login through Pocket ID works.*
- [ ] 6.4 After two stable weeks: delete `v2-migration` and the copy on the laptop; retire the old recovery key
- [ ] 6.5 Weekly security check through ntfy, including a scan of the logs for known token patterns; rebuild test in a VM every three months

## Not in v2.0

- **Tailnet Lock:** every new node would have to be signed by an existing one, which conflicts with the rebuild goal. It protects mainly against a compromised Tailscale coordination server; to be considered later.
- **A second backup copy elsewhere:** the backups stay on the USB stick next to the Pi. A copy on a drive at the laptop, checked against checksums, was built and dropped (#87): plugging in a drive every week is more effort than the setup is worth for now. Fire, theft or a power surge at the Pi would take the stick too; the repository, the keys and the vault's offline copy on the devices survive, the app data would not.
- **kubara update:** the bootstrap stays on kubara 0.9.0 with Helm 3 for v2.0; the current release (0.18) is nine versions ahead, and kubara generated this repository's catalog and has quirks the scripts work around. Updating it, together with Helm 4, is its own step after the release, with its own VM test.
- **Encrypting non-secret site values:** Argo CD reads manifests straight from Git, the values are in the history anyway, and they are useless without access to the tailnet.

## Limits that stay

- **YubiKey 2 opens the SOPS files with a touch alone.** The repository is public, so losing that key means replacing every secret ([keys/README.md](../keys/README.md#if-something-is-lost)). Whether the daily key should also need its PIN for SOPS is an open decision, to be made after Phase 3.

- **Tailscale/WireGuard** uses Curve25519 for its key exchange and offers no post-quantum option yet.
- **Signatures** (SSH keys, YubiKey, passkeys, GitHub) are not post-quantum. A recorded signature cannot be reused later, so this matters only once a quantum computer exists; then the keys are replaced.
- **Logs can contain secrets** when a service prints them. The assistant's account cannot read logs; a root session (touch on the YubiKey) can. A weekly scan of the logs for known token patterns, reported through ntfy, is part of the weekly security check (6.5).
- **Pi-hole's installer** is pinned and checked, but it fetches Pi-hole's own code and web interface with `git clone` and the FTL binary from the latest release; FTL is checked only against a SHA-1 from the same source. A full pin would need a package or a container, and Pi-hole stays native on the host.
- The limits of [ADR 0001](adr/0001-enforce-hardware-key-at-the-target.md) remain: the key has no display, and malware running as the operator can use an open approval window.
