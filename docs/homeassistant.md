# Home Assistant

Home Assistant runs in the cluster ([`clusters/dev/apps/homeassistant/`](../clusters/dev/apps/homeassistant/)), not in Docker. Decision: [ADR 0004](adr/0004-one-runtime-no-docker.md).

## How it runs

- **Host network**, so Home Assistant finds devices in the home network (mDNS, SSDP) and can send Wake-on-LAN. Port 8123 stays closed to the LAN anyway: pods with host networking fall under the host firewall ([`host/ufw.sh`](../host/ufw.sh)). It is reached through Tailscale Serve on port 10010 ([`scripts/apply-tailscale-serve.sh`](../scripts/apply-tailscale-serve.sh)).
- **Kyverno exception** for the namespace `homeassistant` only: host network, the host ports that follow from it, and a writable root filesystem (the image starts as root with s6-overlay and writes to its own filesystem). Privilege escalation stays forbidden. See [`kyverno-policies/values.yaml`](../customer-service-catalog/helm/luna-sovereign-mesh/kyverno-policies/values.yaml).
- **No `/run/dbus`**, so no Bluetooth. Add it as a `hostPath` volume (and to the Kyverno exception for `disallow-host-path`) if a Bluetooth device is ever needed.
- **Configuration** lives on the volume `homeassistant-config` and goes into the backup. The base configuration in the ConfigMap `homeassistant-seed` is copied only on the very first start; after that `configuration.yaml` belongs to Home Assistant. Integrations, devices and automations are set up in the web interface.
- **Updates:** the image is pinned by version and digest. Renovate proposes new versions and never merges them on its own, because Home Assistant releases have breaking changes.

## First setup

Home Assistant 2026.x keeps its HTTP settings in its own storage (`.storage/http`), not in `configuration.yaml`. A fresh instance does not trust Tailscale Serve yet, so every request through port 10010 gets `400: Bad Request`, and the log says "A request from a reverse proxy was received from 127.0.0.1, but your HTTP integration is not set-up for reverse proxies". A restart does not change that; the setting has to be saved in the web interface. The seed therefore has no `http:` block.

The first setup runs through an SSH tunnel, which reaches Home Assistant without a proxy header (port 8123 is closed to the LAN). In your own terminal on the laptop, one YubiKey touch:

```bash
ssh -N -L 8123:127.0.0.1:8123 root@<pi>.<tailnet>.ts.net   # keep it open; it prints nothing
```

1. Open `http://localhost:8123`. Create the owner account with a new vault entry (user name and generated password, URL `https://<pi>.<tailnet>.ts.net:10010`), set the location, leave analytics off.
2. Settings → System → Network → **HTTP server** → Reverse proxy: switch on "Trust X-Forwarded-For" and add one trusted proxy, `127.0.0.1/32` (Tailscale Serve connects from there). **Save** restarts Home Assistant. Save does nothing if the form did not change.
3. Stop the tunnel with Ctrl+C. `https://<pi>.<tailnet>.ts.net:10010` now answers, and the vault fills in the login.
4. Profile → Security → long-lived access token `homepage-v2`. Copy it into the vault before closing the dialog; it is shown once. Enter it into `external-secrets-homeassistant-token.yaml` with `sops set` (length 183), open a pull request, and after the merge bring it onto the running Pi ([secrets.md](secrets.md#changing-a-value-on-the-running-pi)). Homepage and the Jarvis page read it as an environment variable, so delete their pods afterwards.

A restore brings the setting back with the data, so these steps are only needed for a fresh Home Assistant.

## Switching the AI server on and off

The switch "KI-Server" sends Wake-on-LAN to switch it on. To switch it off, Home Assistant logs in over SSH with its own key and runs `poweroff`.

- The private key is in SOPS ([`external-secrets-homeassistant-kiserver-ssh.yaml`](../clusters/dev/secrets/external-secrets-homeassistant-kiserver-ssh.yaml)) and is mounted read-only at `/ssh/key/`.
- The AI server's host key is pinned in the ConfigMap `kiserver-known-hosts`; SSH checks it strictly (`StrictHostKeyChecking=yes`) instead of trusting whatever answers first.
- On the AI server the key belongs to a user of its own, `ha-poweroff`, and may run nothing but `poweroff`.

### Set up the AI server (once, operator)

Create the key on the laptop in a private temporary folder and write the private part straight into SOPS (Phase 3 of the [v2 plan](v2-plan.md); `sops set` as in [secrets.md](secrets.md#entering-a-value), a touch on the YubiKey):

```bash
D=$(mktemp -d) && ssh-keygen -q -t ed25519 -N '' -C homeassistant-poweroff -f "$D/ha-poweroff"
jq -Rs . < "$D/ha-poweroff" | PATH=$HOME/.local/bin:$PATH \
  SOPS_AGE_KEY="$(PATH=$HOME/.local/bin:$PATH age-plugin-fido2-hmac -m)" \
  sops set --value-stdin clusters/dev/secrets/external-secrets-homeassistant-kiserver-ssh.yaml '["stringData"]["id_ed25519"]'
scp "$D/ha-poweroff.pub" KI-Server:/tmp/ha-poweroff.pub
```

Then on the AI server, as an administrator. Run `sudo -v` first, so no password prompt swallows a pasted line:

```bash
id ha-poweroff >/dev/null 2>&1 || sudo useradd --create-home --shell /bin/sh ha-poweroff
sudo usermod -p '*' ha-poweroff   # no password login at all; SSH key only
echo 'ha-poweroff ALL=(root) NOPASSWD: /usr/sbin/poweroff' | sudo tee /etc/sudoers.d/ha-poweroff >/dev/null
sudo chmod 0440 /etc/sudoers.d/ha-poweroff && sudo visudo -c
sudo install -d -o ha-poweroff -g ha-poweroff -m 0700 /home/ha-poweroff/.ssh
# one line: the forced command ignores whatever the client asks to run
echo "command=\"sudo /usr/sbin/poweroff\",restrict $(cat /tmp/ha-poweroff.pub)" \
  | sudo tee /home/ha-poweroff/.ssh/authorized_keys >/dev/null
sudo chown ha-poweroff:ha-poweroff /home/ha-poweroff/.ssh/authorized_keys
sudo chmod 0600 /home/ha-poweroff/.ssh/authorized_keys
rm /tmp/ha-poweroff.pub
```

Test from the laptop: this switches the AI server off, which is the point.

```bash
ssh -i "$D/ha-poweroff" -o IdentitiesOnly=yes -l ha-poweroff KI-Server
rm -P "$D"/ha-poweroff* && rmdir "$D"   # the private key now lives only in SOPS
```

**Phase 5.5, not before:** the v1 Pi still switches the AI server off with the old setup. Once Home Assistant v2 runs, remove the old key of Home Assistant v1 from the operator account on the AI server (the line ending in the comment of the old `kiserver.pub`) and the old rule `/etc/sudoers.d/homeassistant-poweroff`, which let the operator account run `poweroff` without a password.

If the AI server is reinstalled, its host key changes: update `kiserver-known-hosts` (compare `ssh-keyscan -t ed25519 <ip>` with the key shown on the AI server's console).
