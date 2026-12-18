# Secrets: what goes where

Every secret the cluster and the bootstrap read, with what it is for and how to make a new value. It is the list for Phase 3.3 of the [v2.0 plan](v2-plan.md) and for every later rotation.

The rules are those of [ADR 0002](adr/0002-human-only-secrets-with-a-hardware-gated-vault.md):

- A value is **generated in Vaultwarden first** and stored there; the SOPS file is the copy the cluster reads.
- **You enter it yourself** in your own terminal with `sops set` or `sops edit` (a touch on a YubiKey, see "Entering a value"), then open a pull request. The AI assistant prepares files with the placeholder `ERSETZEN` and never sees a value.
- Every value is **new**. The old ones are still in the Git history, encrypted without post-quantum protection, so re-encrypting them would not help.

The files are in `clusters/dev/secrets/`; each starts with the placeholder `ERSETZEN` until you fill it in.

## Entering a value

sops needs to know that the YubiKey holds the key. `age-plugin-fido2-hmac -m` prints an identity that only says "ask the YubiKey"; it is not secret ([keys/README.md](../keys/README.md)). With it, `sops set` writes one field without an editor, and the value never appears on the screen or in the clipboard:

```bash
read -rs VALUE   # paste the value, nothing is shown; check with: echo ${#VALUE}
printf '%s' "$VALUE" | jq -Rs . | PATH=$HOME/.local/bin:$PATH \
  SOPS_AGE_KEY="$(PATH=$HOME/.local/bin:$PATH age-plugin-fido2-hmac -m)" \
  sops set --value-stdin clusters/dev/secrets/<file>.yaml '["stringData"]["<field>"]'
unset VALUE
```

Touch the YubiKey when it blinks. No output means it worked. `jq -Rs .` turns the value into the JSON string that `sops set` expects, so quotes and braces in it need no escaping. For whole files such as an SSH key, `sops edit` with the same `SOPS_AGE_KEY` works too.

Do not copy commands from a chat or a web page while a value sits in the clipboard: copying the command replaces the value.

## Changing a value on the running Pi

Argo CD does not read `clusters/dev/secrets/`, and repo-sync only moves the clone. A value reaches the cluster when `bootstrap.sh` runs, or by hand. After the pull request is merged, log in as root on the Pi in your own terminal and run (the assistant never runs `sops -d`, ADR 0002):

```bash
cd /home/aaron/luna-sovereign-mesh
runuser -u aaron -- git -c credential.helper= pull -q --ff-only
runuser -u aaron -- git log --oneline -1      # the merge of your pull request
SOPS_AGE_KEY_FILE=/root/.config/sops/age/keys.txt \
  sops -d clusters/dev/secrets/<file>.yaml | k3s kubectl apply -f -
```

The value goes from `sops` straight into `kubectl`; the only output is `secret/<name> configured`. The External Secrets Operator copies it into the app's namespace within five minutes (`refreshInterval`). Apps that read it as an environment variable see it only after a restart: delete their pods (`k3s kubectl -n <namespace> delete pod <pod>`). Do not use `rollout restart`, which Argo CD reports as a difference.

## Passwords and keys

"Generator" means the Vaultwarden password generator. Use letters and digits only where a value ends up inside a URL (the database passwords), so that no character needs escaping.

| File | Field | What it is for | New value |
|---|---|---|---|
| `kubara-env-secret.yaml` | `ARGOCD_WIZARD_ACCOUNT_PASSWORD` | Argo CD's `wizard` account, created by kubara | generator, 32 characters |
| | `DOCKERCONFIG_BASE64` | registry login that kubara reads | the `pull-secret` JSON below, base64-encoded |
| `external-secrets-docker-config.yaml` | `pull-secret` | pulls the private images from `ghcr.io` (Luna PWA and Ausrichtung) as kubara's `image-pull-secret` | JSON with the registry read token, see below |
| `external-secrets-grafana-credentials.yaml` | `admin-user` | Grafana's local admin, the break-glass login next to Pocket ID | `admin` |
| | `admin-password` | | generator, 32 characters |
| `affine-affine-secrets.yaml` | `postgres-password` | AFFiNE's database | generator, 32 letters and digits |
| | `database-url` | the same password, as AFFiNE reads it | `postgresql://affine:<postgres-password>@postgres:5432/affine` |
| | `admin-email` | AFFiNE's first admin account | your email (the one Pocket ID has) |
| | `admin-password` | | generator, 32 characters; see "After the restore" |
| `external-secrets-plane-secrets.yaml` | `db-password` | Plane's database | generator, 32 letters and digits |
| | `database-url` | the same password, as Plane reads it | `postgresql://plane:<db-password>@postgresql:5432/plane` |
| | `secret-key` | Django's `SECRET_KEY` (sessions, signed links) | generator, 50 letters and digits |
| | `minio-access-key` | MinIO's root user, Plane's file uploads | generator, 20 letters and digits |
| | `minio-secret-key` | MinIO's root password | generator, 40 letters and digits; see "After the restore" |
| `external-secrets-pocket-id.yaml` | `encryption-key` | encrypts Pocket ID's signing keys and secrets | `openssl rand -base64 32`. **Set once, never change it with `sops edit`** ([security.md](security.md#pocket-id)) |

The database passwords must be the same in both fields of their file: `database-url` carries the password a second time.

## Tokens from other services

| File | Field | What it is for | Where it comes from |
|---|---|---|---|
| `external-secrets-docker-config.yaml` | `pull-secret` | see above | GitHub → Settings → Developer settings → Personal access tokens (classic): scope `read:packages` only, no expiry or a long one |
| `external-secrets-tailscale-pwa-oauth.yaml` | `client-secret` | the app sidecars register their Tailscale nodes | Tailscale OAuth client, scope `auth_keys`, tag `tag:pwa-sidecar` (Phase 3.4) |
| `external-secrets-homeassistant-kiserver-ssh.yaml` | (SSH key) | Home Assistant switches the AI server off | new `ed25519` key pair, the public key on the AI server (Phase 3.4) |
| `external-secrets-homeassistant-token.yaml` | `token` | Homepage widget and the Jarvis control page read Home Assistant | Home Assistant → your profile → Security → long-lived access token |
| `homepage-pihole-homepage-key.yaml` | `key` | Homepage's Pi-hole widget | Pi-hole → Settings → Web interface / API → app password (Pi-hole lives on the host, its admin password comes from the vault through `pihole setpassword`) |
| `external-secrets-grafana-oidc.yaml`, `external-secrets-argocd-oidc.yaml` | client secret | login through Pocket ID | the OIDC clients in Pocket ID (Phase 5.4, [security.md](security.md#pocket-id)) |

Some of these exist only once the new Pi runs: the Home Assistant token, the Beszel user and the Pocket ID client secrets. They stay `ERSETZEN` until Phase 5 and are filled in then; the apps that use them start anyway, with that one widget or login not working yet.

### Registry login (`pull-secret`, `DOCKERCONFIG_BASE64`)

`pull-secret` is a whole Docker config JSON, not the bare token, and `DOCKERCONFIG_BASE64` is that JSON once more in base64. In your own terminal, with the new token from Vaultwarden:

```bash
read -rs TOKEN    # paste the token, nothing is shown; echo ${#TOKEN} shows 40
VALUE=$(printf '{"auths":{"ghcr.io":{"auth":"%s"}}}' "$(printf '%s:%s' <github-user> "$TOKEN" | base64)")
echo "${VALUE:0:29}"   # {"auths":{"ghcr.io":{"auth":"
```

Then set both fields as under "Entering a value": `printf '%s' "$VALUE" | jq -Rs . | … sops set --value-stdin clusters/dev/secrets/external-secrets-docker-config.yaml '["stringData"]["pull-secret"]'`, and for kubara `printf '%s' "$VALUE" | base64 | tr -d '\n' | jq -Rs . | … sops set --value-stdin clusters/dev/secrets/kubara-env-secret.yaml '["stringData"]["DOCKERCONFIG_BASE64"]'`. Finish with `unset TOKEN VALUE`.

### OpenClaw (cloud VM)

The Pi holds no OpenClaw secrets in v2.0 for now: the Luna Dashboard (luna-pwa with its adapter) was removed from the rollout and returns in a new version ([v2 plan](v2-plan.md#special-task-in-v20-luna-pwa-new-version)); until then OpenClaw is reached through its own app, paired over the tailnet. On 18 December 2026 the v1 Pi's device was removed from the OpenClaw gateway on the Oracle Cloud VM and the gateway token was replaced; the new token lives only in the vault. The new Luna PWA gets its own token and device key then.

To pair a phone, run `openclaw qr --limited --public-url wss://<host>.<tailnet>.ts.net` on the VM and scan the code in the app; the app refuses unencrypted addresses, and `--limited` leaves out admin rights. The gateway has to trust Tailscale Serve through `gateway.trustedProxies`: Serve forwards to the VM's own tailnet address, so that address belongs in the list next to `127.0.0.1`. Without it the HTTPS link answers 403 with "Proxy client attribution is required".

## New tokens (Phase 3.4)

Four credentials come from other services. Create them new; the old ones keep working until Phase 6.1 (see "When the old ones go").

### Registry read token (`pull-secret`, `DOCKERCONFIG_BASE64`)

GitHub → Settings → Developer settings → Personal access tokens → **Tokens (classic)** → Generate new token (classic). Fine-grained tokens cannot read packages.

| Setting | Value |
|---|---|
| Note | `luna-sovereign-mesh registry pull (v2)` |
| Expiration | one year; note the date in the vault entry, an expired token shows up as failed image pulls |
| Scopes | `read:packages` only, nothing else |

Then build both fields with the lines under "Registry login" above.

### Tailscale OAuth client for the Pi (`host/secrets/tailscale-oauth.yaml`)

Steps 1 to 3 in [disaster-recovery.md](disaster-recovery.md#tailscale-oauth-client-for-the-pi-once): the policy entries for `tag:pi` (`tagOwners`, `autoApprovers` for the exit node), then the client:

Admin console → Settings → **Trust credentials** → **+ Credential** → **OAuth** (older consoles call the page "OAuth clients"; the "Keys" page only makes auth keys and API tokens, which expire).

| Setting | Value |
|---|---|
| Description | `luna pi bootstrap` |
| Scope | Auth Keys: Write, nothing else ("OAuth Keys" is a different scope: it could create new clients) |
| Tags | `tag:pi` |

The file is new, so it is created encrypted from stdin, with the one line `client_secret: tskey-client-…` ([disaster-recovery.md, step 3](disaster-recovery.md#tailscale-oauth-client-for-the-pi-once)). Encrypting needs no touch.

### Tailscale OAuth client for the app sidecars (`tailscale-pwa-oauth`)

The sidecars of the four apps and Pocket ID's node `id` log in with it. Same console path as for the Pi: Trust credentials → + Credential → OAuth.

| Setting | Value |
|---|---|
| Description | `luna pwa sidecars (v2)` |
| Scope | Auth Keys, write |
| Tags | `tag:pwa-sidecar` (already in `tagOwners` from v1) |

Its secret goes into `client-secret` of `external-secrets-tailscale-pwa-oauth.yaml`, with `sops set` as under "Entering a value". Run that line only once: `unset VALUE` at its end means a second run would write an empty value.

### SSH key for switching off the AI server (`homeassistant-kiserver-ssh`)

The steps are in [homeassistant.md](homeassistant.md#set-up-the-ai-server-once-operator): a new `ed25519` key on the laptop, the private part into `id_ed25519` with `sops edit`, the public part to the user `ha-poweroff` on the AI server. Add the new key now; removing the old key of Home Assistant v1 waits for Phase 5.5, so the running Pi can still switch the AI server off.

## When the old ones go

The v1 Pi keeps running until the switch (Phase 5) and still uses the old credentials. Revoke them only in **Phase 6.1**, once the new Pi runs:

| Old credential | Used by the v1 Pi for | Revoke |
|---|---|---|
| GitHub token with repository access (`ARGOCD_GIT_PAT_OR_PASSWORD`) | Argo CD reading the repository | 6.1 |
| old registry token | image pulls | 6.1 |
| old Tailscale OAuth client and auth keys | the app sidecars, the Pi's login | 6.1 |
| old OpenClaw gateway token and device | Luna Dashboard on the v1 Pi | 5.6, done 18 December 2026 |
| old SSH key on the AI server | Home Assistant v1 switching it off | 5.5 |

Revoking earlier would break the running Pi: Argo CD would stop syncing, and pods that restart could not pull their images.

## After the restore

`restore.sh` brings back data from the old Pi. Some of it carries old credentials with it:

- **AFFiNE**: `admin-email` and `admin-password` only create the first admin of an empty database. After the restore, the account from the backup keeps its old password: change it in AFFiNE to the one in the vault.
- **Home Assistant**: its long-lived tokens are part of the restored data, so the old token still works. Create the new one, put it into the SOPS file, then delete the old token in Home Assistant.
- **MinIO (Plane)**: the data folder is restored as it was, and MinIO starts with the new root credentials. If it refuses to start with an error about credentials, the old `.minio.sys/` folder in the restored data is the cause: remove it before MinIO starts; the buckets with the uploads stay intact. To be checked in the VM test (Phase 4).
- **AFFiNE and Plane databases** come back as SQL dumps into a fresh database, so the new database passwords simply apply.

## Removed

- `ARGOCD_GIT_PAT_OR_PASSWORD` in `kubara-env-secret.yaml`: Argo CD reads the public repository without a token, and kubara gets the placeholder `none` from `host/kubara.env`. The old token is in the Git history: **revoke it in Phase 6.1** (GitHub → Settings → Developer settings → Personal access tokens), not before, because the v1 Pi still uses it.
- `external-secrets-openclaw-dashboard-token.yaml`: nothing has read it since the token left the Homepage link (#26). Change that token on the OpenClaw VM as well, because the old value is in the Git history.
