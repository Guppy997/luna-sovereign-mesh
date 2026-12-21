# Security Design

## SOPS + Age for Secret Encryption

All Kubernetes secrets are encrypted with [Mozilla SOPS](https://github.com/getsops/sops) using [Age](https://github.com/FiloSottile/age) as the key provider before being pushed to GitHub.

**Why SOPS + Age over HashiCorp Vault?**

| | SOPS + Age | HashiCorp Vault |
|---|---|---|
| Infrastructure required | None: files are self-contained | Needs a running Vault server |
| GitOps compatibility | Native: encrypted files live in Git | Requires external secret sync |
| Operational overhead | Near-zero | High (HA, unsealing, backups) |
| Cost | Free, open-source | Free tier limited, OSS complex |

For a single-operator homelab, Vault's operational overhead outweighs its benefits. SOPS integrates directly into the GitOps flow: encrypt locally, push ciphertext, Argo CD + external-secrets decrypts at deploy time.

The Age private key is stored offline (not in this repository) and is the single credential required to recover the entire stack.

### What is encrypted

```
clusters/dev/secrets/*.yaml   ← AES256-GCM encrypted, Age-keyed
```

Metadata (Kubernetes resource names, namespaces) remains readable intentionally; only `data` and `stringData` fields are encrypted.

### What is never in Git

- Age private key
- `.env` file (plaintext credentials)
- Unencrypted secret drafts (`*.dec.yaml`, `*.plaintext.yaml`)

## Zero-Trust Network Access

The cluster is not reachable from the internet, and its services are not reachable from the local network either. The LAN is treated as untrusted, the same way a corporate network would be in a zero-trust model; only DNS and SSH are open there (see below).

- **Nothing is exposed to the internet.** No router port forwarding, no Tailscale Funnel. Argo CD only *pulls* from GitHub; there is no inbound path.
- **All access to services goes through the tailnet** (Tailscale, WireGuard-based). Services are reached via MagicDNS hostnames; HTTPS endpoints are published with Tailscale Serve.
- **LAN exposure is reduced to two ports:** DNS (53, Pi-hole serves the home network) and SSH (22, key-only, root login disabled) as a break-glass fallback.
- **Enforcement happens at two independent layers:**
  - *Kubernetes:* the Traefik LoadBalancer carries `loadBalancerSourceRanges: [100.64.0.0/10]`, enforced by kube-proxy in the kernel. NodePort allocation is disabled (`allocateLoadBalancerNodePorts: false`), a deliberate choice, because NodePort traffic bypasses host firewalls entirely.
  - *Host:* UFW with a default-deny inbound policy covers everything that does not run in Kubernetes (SSH, Pi-hole, kubelet, node exporter). The host trusts the `tailscale0` interface as a whole (`ufw allow in on tailscale0`), so the per-port tailnet rules in [`host/ufw.sh`](../host/ufw.sh) only document intent. Pods with `hostNetwork` (node exporter, Home Assistant in v2.0) land in the same input chain and stay closed to the LAN; [`scripts/check-lan-exposure.py`](../scripts/check-lan-exposure.py) checks from the LAN that only SSH and DNS answer. Which device may reach which port is decided by the Tailscale ACLs, not by the host firewall.
- **Tailscale ACLs follow least privilege:** personal devices may reach the Pi; the tagged cloud node that runs OpenClaw may not. Traffic to it is strictly one-way (Pi → cloud). The wall tablet (`tag:wallpanel`) reaches a handful of direct ports and never a Traefik port, see [wallpanel.md](wallpanel.md). The AI server is a tagged device too (`tag:ai-server`): your devices may reach it, but it may only ask the Pi for DNS, so it cannot reach the Pi's other ports, your devices or the OpenClaw node. Without a tag it would count as one of your devices and have all their rights. `tests` entries pin this for the AI server, the OpenClaw node and the app sidecars, so a later edit cannot open it by accident.
- **Split DNS:** Pi-hole forwards the tailnet DNS zone (`*.ts.net`) to MagicDNS, so service hostnames resolve consistently for every device in the house.

## Host Access and the AI Assistant

Parts of this setup are built and operated with an AI coding assistant (Claude Code). It connects to the Pi over SSH from the laptop. The goal is that it can read state and prepare changes, while anything that needs root stays a decision the operator makes with a YubiKey.

**Root needs a YubiKey, always:**

- **Over SSH:** root logs in only with the YubiKey-backed keys ([`host/ssh/10-hardening.conf`](../host/ssh/10-hardening.conf)). Every session needs a touch on the laptop, and the notification names the command, so a root session is a visible decision.
- **sudo:** only with a YubiKey plugged into the Pi ([`host/pam/setup-u2f.sh`](../host/pam/setup-u2f.sh), `pam_u2f`, no password). FIDO2 is not forwarded over SSH, so nobody can use sudo remotely. Console login needs password and YubiKey.
- There is no `NOPASSWD` entry and no passwordless sudo window any more; the former `claude-sudo` is removed.

**What remains:**

- **Cluster admin and the Pi's key are root only.** `bootstrap.sh` and `restore.sh` run as root; the kubeconfig (`/etc/rancher/k3s/k3s.yaml`), the Pi's age key (`/root/.config/sops/age/keys.txt`) and kubara's `.env` are readable by root alone. The operator account `aaron` owns the repository clone and runs repo-sync and the reports, but has no cluster access and no Docker group. Cluster work means `ssh root@<pi>` with a touch.
- **The assistant has its own account** (`claude`, [`host/claude-account.sh`](../host/claude-account.sh)): no password, no sudo, no system logs, SSH only with the YubiKey-backed keys and `restrict`. In the cluster it may read state but not logs or Secrets, and it cannot `exec` or change anything ([`claude-readonly`](../clusters/dev/apps/ai-access/manifests/claude-readonly.yaml)). Logs can contain secrets, so the assistant reads them only in a root session, which needs a touch.
- SSH is reachable only from the LAN and the tailnet, and every change to the cluster goes through a pull request and CI; the assistant does not merge them.

## Hardware Security Keys as the Root of Trust

Implemented on 3 and 4 December 2026. The reasoning behind the main design choice is recorded in [ADR 0001](adr/0001-enforce-hardware-key-at-the-target.md).

The goal: a copied file, a stolen laptop disk or a leaked password is not enough on its own to reach the Pi or to act on GitHub. Each of these steps needs a FIDO2 hardware key that is physically present and is touched for that action.

### Two keys

Two YubiKeys (FIDO2) are the root of trust, a daily key and a backup key. Everything below is enrolled on both, so losing one key locks nothing out.

### SSH: only `ed25519-sk`

- SSH logins use only FIDO2-backed `ed25519-sk` keys. The private key never leaves the YubiKey. The file on the laptop is only a handle and is useless without the hardware.
- **Daily key:** needs a touch for every new connection.
- **Backup key:** needs a touch **and** its PIN.
- **All old key files are removed.** A key file that still worked would bypass everything else here.

### The GitHub token: encrypted, one touch per call

The `gh` CLI token is not stored in plaintext. It is encrypted with [age](https://github.com/FiloSottile/age) and [`age-plugin-fido2-hmac`](https://github.com/olastor/age-plugin-fido2-hmac), so only a present YubiKey can decrypt it. A small wrapper around `gh` decrypts the token anew for **each call**. Every `gh` call therefore needs a touch, including calls that an AI assistant makes on my behalf.

### Knowing what a touch is for

A YubiKey has no display. It blinks, but it cannot say *what* it is about to approve. To make up for part of this, the laptop shows a macOS notification for every request that names the reason, for example "SSH login" or "gh pr list". A touch nobody asked for, or one whose notification makes no sense, is a reason to stop and not to touch.

### Approval windows instead of a touch for every command

A touch for every single SSH command would be unusable, and it would train me to touch without thinking. Instead there are **approval windows**:

- A window is one OpenSSH `ControlMaster` connection. The touch happens when it opens; later commands reuse that connection without another touch.
- A window lasts **15 or 30 minutes** with a **fixed expiry**. Activity does not extend it.
- **It closes when the laptop wakes from sleep.** Leaving the laptop open in the evening does not carry a window into the next morning.
- The **control station (Leitstand)**, my own operator app, shows which windows are open and how long they have left, and can open and close them. Opening a window there takes a **long press** to confirm, so it cannot happen with a stray tap.

The control station only displays and triggers. Whether a connection is allowed is decided by SSH and the YubiKey, not by the app (see below).

### Why the target enforces it, not the app

Two designs were compared:

- **Option A:** the control station asks for the YubiKey and then grants access itself.
- **Option B:** the target (the SSH server, the encrypted token) demands the key, and the control station only shows and starts what the target will check anyway.

Option A was rejected. It would make the app a gatekeeper: a bug in it, or anything that talks to the target past it, would skip the key entirely. With option B the check sits where the access happens and holds even if the control station is broken or bypassed. Details: [ADR 0001](adr/0001-enforce-hardware-key-at-the-target.md).

```mermaid
flowchart TB
  subgraph trust["Root of trust"]
    yk1["YubiKey (daily)<br/>touch"]
    yk2["YubiKey (backup)<br/>touch + PIN"]
  end

  subgraph laptop["Laptop"]
    note["macOS notification<br/>'what is this touch for?'"]
    leit["Control station (Leitstand)<br/>shows windows · long press to open"]
    cm["Approval window<br/>OpenSSH ControlMaster<br/>15 / 30 min, fixed expiry<br/>closes on wake"]
    wrap["gh wrapper<br/>decrypts per call"]
    tok[("gh token<br/>age + fido2-hmac")]
  end

  subgraph targets["Targets: the check happens here"]
    ssh["SSH server<br/>accepts only ed25519-sk"]
    gh["GitHub"]
  end

  yk1 & yk2 -. "touch" .-> cm
  yk1 & yk2 -. "touch" .-> wrap
  note --- cm
  note --- wrap
  leit -- "opens / closes" --> cm
  cm --> ssh
  tok --> wrap --> gh

  subgraph v2["v2.0 on the Pi"]
    sudo["sudo only with a key<br/>plugged into the Pi (pam_u2f)"]
    pq["SOPS + backups<br/>post-quantum age"]
  end
  ssh -.-> sudo
```

### Limits

What this setup does **not** protect against, stated plainly:

- **The key has no display.** A touch approves whatever is asking right now. The macOS notification helps, but it comes from the same laptop it is supposed to protect against.
- **Malware running as my own user.** It cannot copy the SSH private keys, which never leave the YubiKey, but it can wait for an open approval window and use it, or start a request at the moment I expect to touch anyway. Short windows with a fixed expiry and closing on wake reduce this; they do not prevent it.
- **Not quantum-safe.** `ed25519` signatures, and therefore the SSH keys, would be broken by a sufficiently large quantum computer. There is no practical post-quantum option for FIDO2 SSH keys yet.

### Phases

| Phase | What | State |
|---|---|---|
| 1 and 2 | YubiKeys, `ed25519-sk` SSH, old key files removed, encrypted `gh` token, notifications, approval windows | done (Dec 2026) |
| 3 | Secrets on the Pi encrypted with age instead of plaintext files | in v2.0: the Pi's key is stored encrypted in the repository and unlocked with a touch; no plaintext tokens left on the Pi |
| 4 | sudo through `pam_u2f`: root needs the physical key, which ends passwordless sudo | in v2.0 (W3), active after the rebuild |
| 5 | The control station approves `git push`, enforced on the target in the same way | not in v2.0; `main` gets branch protection and signed commits instead (v2 plan, 6.2) |
| afterwards | A weekly security check that reports its result through ntfy | after the v2.0 switch (v2 plan, 6.5) |

**v2.0: built, rebuild test pending.** A rebuild on Ubuntu 26.04 LTS with new credentials everywhere, post-quantum encryption, a hardware-gated vault as the single source of truth, a restricted account for the AI assistant and a rebuild that takes one command. See the [v2.0 plan](v2-plan.md) and ADRs [0002](adr/0002-human-only-secrets-with-a-hardware-gated-vault.md) and [0003](adr/0003-one-command-rebuild.md).

Still open from the original plan and not part of these phases: passkeys for the GitHub and Tailscale logins and the offline age recovery key on a YubiKey. (Vaultwarden has FIDO2 on both YubiKeys since step 3.1 of the v2 plan.)

## Vaultwarden

One account, nothing shared. The deployment ([`deployment.yaml`](../clusters/dev/apps/vaultwarden/manifests/deployment.yaml)) turns off everything that would add accounts or let secrets leave the vault:

| Setting | Effect |
|---|---|
| `SIGNUPS_ALLOWED=false`, `INVITATIONS_ALLOWED=false` | no new accounts |
| `ORG_CREATION_USERS=none` | no organisations, so no sharing |
| `SENDS_ALLOWED=false` | no Send links |
| `EMERGENCY_ACCESS_ALLOWED=false` | no emergency access by another account |
| no `ADMIN_TOKEN` | the admin page `/admin` is switched off |

The admin page is rarely needed. If it is, switch it on for that moment only, as root on the Pi. The token goes into a Secret, not into the Deployment, because the assistant's account can read Deployments but not Secrets:

```bash
app=luna-sovereign-mesh-vaultwarden
kubectl -n argocd annotate application "$app" argocd.argoproj.io/skip-reconcile=true
kubectl -n vaultwarden create secret generic vaultwarden-admin-once \
  --from-literal=ADMIN_TOKEN="$(openssl rand -base64 48)"
kubectl -n vaultwarden set env deploy/vaultwarden --from=secret/vaultwarden-admin-once
kubectl -n vaultwarden get secret vaultwarden-admin-once -o jsonpath='{.data.ADMIN_TOKEN}' | base64 -d; echo
# … log in at /admin with this token, do the task …
kubectl -n argocd annotate application "$app" argocd.argoproj.io/skip-reconcile-
kubectl -n argocd annotate application "$app" argocd.argoproj.io/refresh=normal --overwrite
kubectl -n vaultwarden rollout status deploy/vaultwarden   # Argo CD has removed the token again
kubectl -n vaultwarden delete secret vaultwarden-admin-once
```

## The vault from the terminal

[`scripts/laptop/vw`](../scripts/laptop/vw) wraps the Bitwarden CLI (`bw`) for the laptop. Every call asks for the master password in the terminal, unlocks for that one command and locks again; no session stays open.

| Command | Effect |
|---|---|
| `vw pw <item>` | password to the clipboard; cleared after 30 seconds if it is still there |
| `vw user <item>` | username to the clipboard |
| `vw show <item>` | password in the terminal, refused into a pipe or file |
| `vw sync` | reload the vault from the server |

The master password is not stored anywhere, not even encrypted for a YubiKey ([ADR 0002](adr/0002-human-only-secrets-with-a-hardware-gated-vault.md): knowledge plus possession). The YubiKey guards the login, not the unlock: once `bw` is logged in, it keeps an encrypted copy of the vault on the laptop, and only the master password opens it. A master password stored for a touch-only YubiKey would make laptop plus key enough for the whole vault.

Without a terminal `vw` stops before it asks. Commands the AI assistant runs have none, so it cannot use `vw`; in addition, Claude Code refuses `bw`, `vw` and `pbpaste` for the assistant (`permissions.deny` in `~/.claude/settings.json`). The master password reaches `bw` only through an environment variable of that one process (`--passwordenv`), never as an argument that `ps` would show.

### Setting it up (once, yourself)

```bash
brew install bitwarden-cli
bw config server https://<pi>.<tailnet>.ts.net:10006
bw login --apikey                       # client_id and client_secret, typed at the prompt
install -m 0555 scripts/laptop/vw ~/.local/bin/vw
```

The CLI cannot do FIDO2 as the second factor, so it logs in with the personal API key (web vault → Settings → Security → Keys → View API key). The key lets the CLI download the encrypted vault, not open it. Type it at the prompt, do not store it in a file; if the laptop is lost, rotate it there, which also ends the CLI's login.

`vw` is installed as a copy, not as a link into the repository: a link would run whatever is in the working tree, including a change nobody has reviewed. After a change, review the diff and install again.

### Limits

- Same user: malware running as the operator could replace `~/.local/bin/vw` or read the clipboard during the 30 seconds. A stored master password would be worse: that malware would then need nothing more.
- Universal Clipboard sends the clipboard to nearby Apple devices of the same account, and clipboard managers keep a history. For passwords, turn Handoff off or exclude the terminal in the clipboard manager.
- The master password itself lives in your head, in Apple Passwords and on the emergency sheet; never in Vaultwarden alone, which runs on the Pi it would be needed to rebuild.

## Pocket ID

[Pocket ID](https://github.com/pocket-id/pocket-id) is the login for the web services: passkeys only, no passwords, on both YubiKeys. It runs on its own Tailscale node `id.<tailnet>.ts.net` (`clusters/dev/apps/pocket-id`). The passkeys are bound to that address, which does not depend on the Pi's name, so they survive every rebuild.

| Service | Login | Fallback |
|---|---|---|
| Grafana | Pocket ID, admin only for the group `luna_admins` | local `admin`, password in the vault |
| Argo CD | Pocket ID, group `luna_admins` is `role:admin` | local `admin`, password in the vault |
| AFFiNE | Pocket ID, linked to the existing account by email | its own email login, password in the vault |
| Beszel | Pocket ID, linked to the existing account by email | its own email login, password in the vault |
| Plane | own login: OIDC is only in Plane's paid editions | — |

Its `ENCRYPTION_KEY` (SOPS) protects the signing keys and secrets in its database; database and backups are readable only with exactly that key. Never replace it with `sops edit`, only with Pocket ID's rotation command.

### Setting it up (Phase 5.4, once)

1. Open `https://id.<tailnet>.ts.net/setup` and create your account with a passkey on YubiKey 2, then add a second passkey on YubiKey 1.
2. Create the group with the name `luna_admins` and add yourself as a member. Pocket ID has two fields: the `groups` claim carries the name, not the display name, and Argo CD and Grafana check for exactly `luna_admins`.
3. Mark your email as verified: AFFiNE refuses an unverified one, and Beszel then does not find your account. Pocket ID creates the first account unverified and does not let you change that on your own account, but it marks a changed email as verified once the setting is on. So: Application Configuration → turn on "Emails verified"; then in your account change the email to any other address, save, change it back, save.
4. Create the OIDC clients, each with a fixed client ID, PKCE on and restricted to `luna_admins`:

   | Client ID | Callback URL |
   |---|---|
   | `grafana` | `https://<pi>.<tailnet>.ts.net:10001/grafana/login/generic_oauth` |
   | `argocd` | `https://<pi>.<tailnet>.ts.net:10001/argocd/auth/callback` |
   | `affine` | `https://<pi>.<tailnet>.ts.net:10007/oauth/callback` |
   | `beszel` | `https://<pi>.<tailnet>.ts.net:10008/api/oauth2-redirect` and `https://<pi>.<tailnet>.ts.net:10013/api/oauth2-redirect` |

5. Store each client secret, in your own terminal, with `sops set` as in [secrets.md](secrets.md#entering-a-value): `external-secrets-grafana-oidc.yaml` and `…-argocd-oidc.yaml` (each 32 characters), then a pull request. Argo CD does not sync these files: after the merge bring them onto the running Pi ([secrets.md](secrets.md#changing-a-value-on-the-running-pi)). Argo CD reads its OIDC settings only from `kubara bootstrap`. At the v2.0 release `host/scripts/switch-to-main.sh` does both: it applies the two secrets and runs `FORCE=1 host/scripts/argo-upgrade.sh`. After the release, a changed setting needs only `FORCE=1 host/scripts/argo-upgrade.sh` as root.
6. AFFiNE and Beszel keep their OIDC settings in their own database, not in the repository; the nightly backup carries them, and the client secrets also go into the vault. Both link a Pocket ID login to the existing account with the same email address, so your email in Pocket ID must be the one of those accounts, and verified (step 3).
   - **AFFiNE**: admin panel (`/admin`) → Settings → OAuth → OIDC:

     ```json
     {
       "clientId": "affine",
       "clientSecret": "<from Pocket ID>",
       "issuer": "https://id.<tailnet>.ts.net",
       "allowPrivateNetwork": true,
       "args": {}
     }
     ```

     AFFiNE refuses the setting without `"args": {}` ("providers.oidc Required"); pasting it as one line works. `allowPrivateNetwork` is needed because the issuer has a tailnet address, which AFFiNE otherwise refuses as private; it trusts only the issuer's own address. AFFiNE always uses PKCE and asks for `openid profile email`.
   - **Beszel**: PocketBase admin (`/_/`) → Collections → `users` → the gear next to the name → Options → OAuth2 → add "OpenID Connect" with client ID `beszel`, the client secret, and the URLs `https://id.<tailnet>.ts.net/authorize`, `…/api/oidc/token` and `…/api/oidc/userinfo`. PKCE is on by default. Beszel builds the callback from the address in the browser, so it needs both URLs: `:10008` through Traefik and `:10013` direct, which the Homepage tile uses. New accounts through Pocket ID stay off (`USER_CREATION` is not set), so only the existing account can log in this way. Beszel hides the gear: first untick Settings → Application → "Hide collection create and edit controls", and tick it again when done.
7. Log out and in again with "Pocket ID" in Grafana, Argo CD, AFFiNE and Beszel. Keep the local admin passwords in the vault for the day Pocket ID is down.

## Disaster Recovery

The full stack is recoverable from three things:

1. **This repository:** cluster configuration, host configuration (`host/`) and every hand-made Kubernetes secret, SOPS-encrypted under `clusters/dev/secrets/`.
2. **An age private key:** either the Pi's SOPS key or the offline recovery key. Every SOPS file and every backup archive is encrypted to both, so either one is enough.
3. **The USB backup stick:** the data, see [Backup](#backup).

`./bootstrap.sh` rebuilds host and cluster, and `./restore.sh latest` puts the data back. The full walkthrough from an empty SD card, including what to keep offline, is in **[disaster-recovery.md](disaster-recovery.md)**.

## Backup

A daily cron job (`/etc/cron.d/pi-backup`, 03:00) runs [`host/backup.sh`](../host/backup.sh) on the Pi host. It writes one directory per day to a USB stick mounted at `/mnt/backup` (57 GB, auto-mounted via `/etc/fstab`): `/mnt/backup/<YYYY-MM-DD>/`.

**Nothing is stored in plaintext on the stick.** It is exFAT, which has no file permissions, so encryption is the only protection if it is lost or stolen. Each source is first copied to a root-only staging directory on the SSD, including consistent SQLite snapshots (`.backup`), and then written to the stick as an age-encrypted archive. Database dumps are piped straight into age, so no plaintext dump exists even temporarily.

| What | Archive |
|---|---|
| PostgreSQL databases (Plane, AFFiNE) | `<app>-postgres.sql.age` (`pg_dump` via `kubectl exec`) |
| Vaultwarden | `vaultwarden-data.tar.age` (SQLite snapshot + attachments; vault entries are additionally end-to-end encrypted by the Bitwarden clients) |
| AFFiNE file storage and config | `affine-storage.tar.age` |
| MinIO uploads (Plane) | `minio-data.tar.age` |
| Lern-PWA, Fitness-PWA, Ausrichtung | `<pwa>.tar.age` (SQLite snapshot + data dir) |
| Home Assistant, Pi-hole | `homeassistant.tar.age`, `pihole.tar.age` |
| All Kubernetes secrets | `k8s-secrets.yaml.age` |
| SOPS age key | `sops-age-key.txt.age`, encrypted to the recovery key **only** |

Every archive except the SOPS key is encrypted to two recipients: the **recovery key**, whose private half is kept offline and never on the Pi, and the **SOPS key**, so an intact Pi can restore without fetching the offline key. Restore steps: [host/README.md](../host/README.md).

Everything is kept for 14 days (`RETENTION_DAYS`). A daily set is about 530 MB and takes about 40 s. Failures are pushed to ntfy.

**Single medium, by decision:** the stick sits in the Pi, so fire, theft or a power surge would take both. A second copy on a drive at the laptop was built and dropped, because plugging it in every week cost more than it saved ([v2 plan](v2-plan.md#not-in-v20)). The repository, the keys and the vault survive such a loss; the app data would not.

Log: `/mnt/backup/backup.log`

### What is NOT backed up here

Everything in this Git repository is the backup for the cluster configuration: encrypted secrets, manifests, Helm values. The USB stick covers only the runtime state that Git cannot capture (live database contents, uploaded files, secret values).

## On Running Production Tooling on a Single Pi

kubara and k3s are designed for multi-node production clusters. In that environment a forced node reboot is routine: the control plane stays up, workloads reschedule, and CNI state synchronizes from surviving members.

On a single-node Pi there is no redundancy: a CNI crash takes the entire cluster offline. Implementing automated single-node recovery (ordered CNI restart, DNS restoration, health gating) would be significant tooling work for a rare edge case. The accepted tradeoff is manual recovery, documented as a runbook in the [incident postmortems](incidents/).
