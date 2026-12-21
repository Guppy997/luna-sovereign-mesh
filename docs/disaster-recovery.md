# Disaster Recovery

From an empty SD card or SSD to the full stack running again:

1. flash the system with the cloud-init file from this repository,
2. plug in the USB backup stick,
3. run `scripts/rebuild.sh <ip> --restore` on the laptop and touch the YubiKey,
4. wait for the push notifications: one when every app is up, one when the data is back.

`rebuild.sh` hands the Pi its key and starts `bootstrap.sh`, which rebuilds the host and the cluster from this repository; `restore.sh` puts the data back from the stick. Both are idempotent and safe to re-run. Neither prints secret values.

## What you need offline

| What | Why |
|---|---|
| **Recovery key** (age private key for `age16ggv…`, in the password manager / on paper) | Decrypts every backup archive and every file under `clusters/dev/secrets/`. Also decrypts `sops-age-key.txt.age` on the stick, which holds the Pi's own SOPS key. |
| **USB backup stick** (exFAT, UUID `6A36-8E61`) | The only copy of the data: Postgres dumps, PVC contents, the host apps, Home Assistant, Pi-hole. 14 daily versions. |
| **GitHub login with 2FA** (account `Guppy997`) | Cloning the private app repos, the token for Argo CD and Renovate. |
| **Tailscale login with 2FA** | Re-joining the tailnet and creating auth keys for the app sidecars. |
| Raspberry Pi Imager, a computer with an SSH key | Flashing the system. |

## Steps

### 1. Flash the system

Raspberry Pi Imager → **Ubuntu Server 26.04 LTS (64-bit)**, **without** OS customisation. The first boot is configured by a cloud-init file generated from this repository instead ([`scripts/make-cloud-init.sh`](../scripts/make-cloud-init.sh)):

```bash
scripts/make-cloud-init.sh > /Volumes/system-boot/user-data   # replaces the file Ubuntu ships
diskutil eject /Volumes/system-boot
```

For a test in a VM, pass another hostname: `scripts/make-cloud-init.sh luna-test`.

The first boot only sets up SSH, then waits:

- hostname from `config/site.env`, time zone Europe/Berlin, security updates installed once;
- root and the operator account `aaron` accept only the YubiKey keys from `keys/ssh/` (touch required), [`host/ssh/10-hardening.conf`](../host/ssh/10-hardening.conf) applies from the start;
- no `ubuntu` user and no password login. `aaron` has no password either, so nobody can log in at the console yet; set the console password later yourself (it never goes into the repository).

Connect over Ethernet (the router hands out the address). On the first connection SSH asks whether to trust the new host key: compare the fingerprint with the one cloud-init prints on the Pi's screen. When the screen shows "cloud-init fertig", the Pi is ready for step 3.

### 2. Clean up the tailnet first

In the Tailscale admin console, **remove the old machines** `raspberrypi-1`, `lern-pwa`, `fitness-pwa` and `ausrichtung`. Otherwise the new nodes get a suffix (`raspberrypi-1-1`), and the MagicDNS names used throughout the manifests, Pi-hole and the alert scripts no longer match.

On 8 December 2026 the suffix came anyway, although the old machines had been removed an hour before. The bootstrap therefore compares the Pi's tailnet name with `SITE_FQDN` from `config/site.env` right after the login. If they differ, it says so and waits up to 30 minutes: in the admin console, Machines → the Pi → Edit machine name, enter the expected name and switch off "Auto-generate from OS hostname". The bootstrap goes on by itself and sets up Tailscale Serve under the right name. The app sidecars can get a suffix the same way (`lern-pwa-1`); rename them in the admin console too.

#### Tailscale OAuth client for the Pi (once)

The bootstrap logs the Pi in with an OAuth client, so it needs no browser. The Pi becomes a tagged device (`tag:pi`): its key does not expire, and it belongs to the tag instead of your user. Set this up once; it survives every rebuild.

1. Policy file in the admin console: let admins own the tag and approve the exit node automatically.

   ```jsonc
   "tagOwners": {
   	"tag:pi": ["autogroup:admin"],
   },
   "autoApprovers": {
   	"exitNode": ["tag:pi"],
   },
   ```

   Rules that name the Pi through your user (`autogroup:self`, your login) no longer match it. The Pi needs its own rules:

   | From | To | Why |
   |---|---|---|
   | your devices | `tag:pi:*` | SSH, the serve ports, DNS through Pi-hole |
   | `tag:pi` | `tag:openclaw-server:18789` | the Luna adapter talks to the OpenClaw gateway; Homepage's OpenClaw tile checks it there, not on 443 |
   | `tag:pi` | `tag:pwa-sidecar:443` | pods reach Pocket ID and the apps by their tailnet names |
   | `tag:wallpanel` | `tag:pi:` the wall panel ports | as in [wallpanel.md](wallpanel.md#tailscale-policy) |
   | your devices | `tag:ai-server:*` | administer the AI server |
   | `tag:ai-server` | `tag:pi:53` | the tailnet's DNS resolver is the Pi (Pi-hole), so the AI server has to ask it |

   Nothing allows `tag:pi` to reach your devices; add a `tests` entry that denies it, so a later edit cannot open that by accident. Do the same for the sources that have no rule at all (`tag:openclaw-server`, `tag:pwa-sidecar`) and for `tag:ai-server`, which may reach nothing but DNS on the Pi.

   The AI server needs its own tag (`tag:ai-server`, owned by `autogroup:admin` in `tagOwners`, set in the admin console under Machines, Edit ACL tags, and without key expiry). An untagged AI server counts as one of your devices and gets all their rights. Home Assistant switches it on and off over the LAN (Wake-on-LAN and SSH), not through the tailnet, so no rule from `tag:pi` is needed.
2. Settings → **Trust credentials** → **+ Credential** → **OAuth** (older consoles: Settings → OAuth clients). Description `luna pi bootstrap`, scope **Auth Keys: Write** and nothing else, tag `tag:pi`. Copy the secret (`tskey-client-…`) into the vault at once; it is shown only once.
3. Store it, on the laptop. SOPS encrypts it to the Pi, the paper key and both YubiKeys (`.sops.yaml`); encrypting needs no touch:

   ```bash
   read -rs VALUE   # paste the secret, nothing is shown
   mkdir -p host/secrets && printf 'client_secret: %s\n' "$VALUE" | sops encrypt \
     --filename-override host/secrets/tailscale-oauth.yaml --input-type yaml --output-type yaml /dev/stdin \
     > host/secrets/tailscale-oauth.yaml
   unset VALUE
   ```

   Commit it through a pull request.

Without the file the bootstrap falls back to the login link.

### 3. Rebuild from the laptop

Run it yourself in your own terminal, never through the AI assistant: it decrypts the Pi's key.

```bash
scripts/rebuild.sh <ip> --restore        # without --restore: rebuild only, data stays as it is
                                         # BRANCH=v2 scripts/rebuild.sh <ip> for a test before the release
```

[`scripts/rebuild.sh`](../scripts/rebuild.sh) needs `age` and `age-plugin-fido2-hmac` on the laptop and about two touches:

1. one SSH connection as root (touch). Every later step reuses it; its socket sits in a private temporary folder and is closed when the script ends, also after Ctrl-C;
2. waits until cloud-init has finished (its package upgrade holds the apt lock);
3. decrypts `keys/pi-identity.yubikeys.age` with a YubiKey (touch; YubiKey 1 asks for its PIN first), checks it against `keys/recipients/pi.txt` and writes it over SSH to `/root/.config/sops/age/keys.txt`. It never lands in a file on the laptop. If the Pi already has it, this step is skipped;
4. clones this repository as `aaron` to `/home/aaron/luna-sovereign-mesh`;
5. starts [`host/scripts/rebuild-run.sh`](../host/scripts/rebuild-run.sh) as its own service (`luna-bootstrap`) and shows its output live: `bootstrap.sh`, which rolls the apps out in stages (platform first, then the own apps stage by stage as listed in `clusters/dev/apps.enabled`, each stage waiting as long as its apps still come up, going on after 5 minutes without progress or 30 minutes at most, and starting only once the node has room again: load below twice the cores and memory pressure below 5 %, waiting at most 15 minutes; so the 8 GB Pi is not flooded at once), then it waits until every Argo CD application is green (at most 20 minutes) and sends a push notification over ntfy, saying either that all apps are up or which are not. With `--restore` it then runs `restore.sh latest` (step 6) and sends a second notification: data restored, or which parts were skipped and the command to repeat them. If the connection drops, everything keeps running; `scripts/rebuild.sh <ip> --follow` attaches again. Running the script again after a failure starts the bootstrap anew; every step of it is idempotent.

Use `--restore` only on a fresh Pi. The restore drops the databases and loads last night's backup, so on a running Pi everything written since then would be lost. Without it, running `rebuild.sh` again on a running Pi is harmless.

#### By hand, without the laptop script

Everything runs as root (`ssh root@<ip>`). The clone belongs to `aaron`, because repo-sync and the reports run as `aaron` from it; the Pi's key belongs to root alone.

```bash
apt-get update && apt-get install -y git age
runuser -u aaron -- git clone https://github.com/Guppy997/luna-sovereign-mesh.git /home/aaron/luna-sovereign-mesh
install -d -m 0700 /root/.config/sops/age
```

Then put the Pi's key in place. From the laptop, with a YubiKey or with the paper key (`pi-identity.recovery.age`, see [keys/README.md](../keys/README.md)):

```bash
age -d -j fido2-hmac keys/pi-identity.yubikeys.age \
  | ssh root@<ip> 'umask 077; cat > /root/.config/sops/age/keys.txt'
```

Or on the Pi, from the stick with the recovery key:

```bash
mkdir -p /mnt/backup && mount UUID=6A36-8E61 /mnt/backup
latest=$(ls -1d /mnt/backup/20??-??-?? | sort | tail -1)
(umask 077; age -d -i /path/to/recovery-key.txt "$latest/sops-age-key.txt.age" > /root/.config/sops/age/keys.txt)
```

The recovery key alone also works as `keys.txt`: every SOPS file is encrypted to both keys. Restoring the original key keeps the Pi's identity unchanged for future backups.

Then start the bootstrap:

```bash
cd /home/aaron/luna-sovereign-mesh
./bootstrap.sh
```

### 4. What the bootstrap does

It runs as root only and unattended; only without the Tailscale OAuth client (step 2) does it stop once, for the login link. It needs no GitHub login: the repository is public. Everything else runs unattended:

- **Packages and tools** at pinned versions, each checked against its SHA-256: k3s, Tailscale, sops, age, yq, kubara, Beszel agent.
- **Host configuration from `host/`:** sysctl, journald, UFW, fstab entry for the stick, cron jobs, DNS watchdog, unattended-upgrades → ntfy.
- **DNS:** Unbound, then Pi-hole with the base config from `host/pihole/pihole.base.toml`.
- **Cluster:**
  - all secrets from `clusters/dev/secrets/` via `sops -d | kubectl apply`;
  - Argo CD via `kubara bootstrap`, with `.env` generated from the encrypted `kubara-env-secret.yaml`;
  - the platform switches from `config.yaml` as labels on Argo CD's cluster secret;
  - the Applications listed in `clusters/dev/apps.enabled` ([ADR 0005](adr/0005-core-first-on-8-gb.md): the core first; AFFiNE, Home Assistant, Plane and the first stage of the monitoring stack are switched on one by one, Loki and Alloy stay off for now);
  - the `tailscale serve` port map;
  - the account `claude` for the AI assistant (read-only).
- **Last:** sudo only with a YubiKey plugged into the Pi.

The apps (Lern-PWA, Fitness-PWA, Ausrichtung, Home Assistant and the rest) come from Argo CD and start with empty data. The operator account `aaron` gets no cluster access: cluster admin is root only.

`./bootstrap.sh host` and `./bootstrap.sh cluster` run one half only.

### 5. Wait for Argo CD

```bash
kubectl -n argocd get applications
```

All applications should reach `Synced`/`Healthy`. Each app's first start creates its PVC and empty databases; `restore.sh` needs both. You do not have to wait by hand: `restore.sh` waits for each app itself.

### 6. Restore the data

```bash
./restore.sh latest --dry-run   # decrypts and lists every archive, writes nothing
./restore.sh latest
```

What it does, per part:

| Part | Restores | How |
|---|---|---|
| `affine` | Postgres `affine`, PVC `affine-storage` | pauses the Argo app, scales the app to 0, drops and recreates the database, replaces the PVC contents |
| `plane` | Postgres `plane`, PVC `minio-data` | same |
| `vaultwarden` | its data PVC | same, without a database; then deletes `rsa_key*`, so Vaultwarden makes a new key pair and every old session ends (log in again everywhere), and clears `users.key_id` (see below) |
| `pocket-id` | PVC `pocket-id-data` | same as `vaultwarden`; users, passkeys and OIDC clients come back, readable only with the `ENCRYPTION_KEY` from SOPS |
| `pwas` | PVCs `lern-pwa-data`, `fitness-pwa-data`, `ausrichtung-data` | same as `vaultwarden`, per app, then checks the SQLite database |
| `homeassistant` | PVC `homeassistant-config` | same as `vaultwarden` |
| `pihole` | `/etc/pihole`, `/etc/dnsmasq.d` | stops FTL, replaces both, starts FTL |

Each cluster part first waits until its Argo CD application is `Synced`/`Healthy` (so Postgres is up too) and its volumes exist, for at most 15 minutes (`RESTORE_WAIT_MIN=30` for longer); the dry run lists what is still missing. A part that does not get ready, or fails, is skipped and the others go on; at the end the script names the skipped parts, prints the command to repeat them and exits with 1.

**Why `users.key_id` is cleared:** after the account encryption key is rotated (as in step 3.1 of the [v2 plan](v2-plan.md)), Vaultwarden up to at least 1.37.5 keeps the old key id, and current Bitwarden clients then cannot create new items (HTTP 422 "Invalid key cipher", [vaultwarden#7927](https://github.com/dani-garcia/vaultwarden/issues/7927)); the web vault still can. With the field empty, the next login records the current id. If it was right anyway, nothing changes.

Single parts: `./restore.sh latest pihole pwas`. An older day: `./restore.sh 2026-10-20`. With the recovery key instead of the SOPS key: `AGE_IDENTITY=/path/to/recovery-key.txt ./restore.sh latest`.

### 7. Tailscale nodes of the PWAs

Lern-PWA, Fitness-PWA, Ausrichtung and the Luna PWA each run in the cluster with a Tailscale sidecar, so every app keeps its own hostname (`<app>.<tailnet>.ts.net`). All sidecars log in with one Tailscale OAuth client (tag `tag:pwa-sidecar`) from `clusters/dev/secrets/external-secrets-tailscale-pwa-oauth.yaml`. An OAuth client does not expire, so a rebuild with empty volumes needs no new key. If the client was revoked, create a new one (scope `auth_keys`, tag `tag:pwa-sidecar`) and enter its secret with `sops edit`.

Before a rebuild on new hardware, delete the old nodes in the Tailscale admin console; otherwise the new ones get a suffix (`lern-pwa-1`).

### 8. Check

- `tailscale serve status` lists ports 10001–10008, 10010, 10012 and 10013.
- Homepage at `https://raspberrypi-1.<tailnet>.ts.net:10001` shows every service as up.
- `dig @<pi-ip> example.com` answers from the LAN; the Pi-hole admin works with the old password.
- The Pi has a new tailnet address after every rebuild. Put it first among the global nameservers in the admin console (DNS), above the public fallback, and check from a laptop in the tailnet that `dig @<pi-tailnet-ip> example.com` answers.
- Vaultwarden, AFFiNE and Plane show the data from the backup.
- The next night's backup (03:00) reports success over ntfy.

## Where everything comes from

| What | Source |
|---|---|
| Cluster configuration | this repository, via Argo CD |
| Cluster secrets | `clusters/dev/secrets/`, SOPS-encrypted to the SOPS key and the recovery key |
| Argo CD itself | `kubara bootstrap` with `config.yaml` and `.env` (from `kubara-env-secret.yaml`) |
| Images of the private apps | `ghcr.io/guppy997` (private), pull secret via SOPS. |
| Other images | their public registries |
| Host packages and configuration | `host/`, applied by `bootstrap.sh` |
| Data | the USB stick, via `restore.sh` |
| Pi-hole blocklists, local DNS, admin password; Home Assistant configuration | the USB stick. They contain personal data, so they are deliberately not in this repository. |

## Not covered, and known limits

- **Rehearse in a VM:** [vm-test.md](vm-test.md) rebuilds the Pi in a VM on the laptop, from the same cloud-init file and the backup copy.
- **Not rehearsed end to end.** `bootstrap.sh` and `restore.sh` are checked with `bash -n`, shellcheck and a dry-run against the real stick, but have not yet rebuilt a Pi from scratch. The rehearsal is the VM test in [vm-test.md](vm-test.md) (Phase 4 of the [v2.0 plan](v2-plan.md)); until it has passed, treat this walkthrough as untested.
- **One data copy, by decision.** The stick sits next to the Pi, and there is no second copy elsewhere ([v2 plan](v2-plan.md#not-in-v20)). Fire, theft or a power surge at the Pi would take the app data with it.
- **Data written after 03:00 is lost.** The restore drops and recreates the databases.
- **Not in the backup, start empty:** Loki logs, Prometheus metrics, Beszel history, the ntfy message cache. Dashboards and alert rules are in Git.
  Beszel then has a new key and no systems: add the Pi in Beszel again (host `10.42.0.1`, port 45876), put the shown public key into `host/systemd/beszel-agent.service`; Pocket ID is set up again as in [security.md](security.md#pocket-id).
- **Expiry dates:** the registry pull token. The Pi's Tailscale key does not expire once it is logged in with the OAuth client (`tag:pi`); logged in through the link, it does, and the weekly report warns 30 days ahead. An expired pull token shows up as failed image pulls. Argo CD needs no GitHub token any more, so the failure of the [2026-07-05 incident](incidents/2026-07-05-argocd-github-token-expiry.md) cannot recur.
