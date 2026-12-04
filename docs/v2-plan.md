# Luna Sovereign Mesh v2.0: Plan

Started on 4 December 2026. v2.0 rebuilds the whole setup on Ubuntu 26.04 LTS with new credentials everywhere, post-quantum encryption wherever it exists today, and a rebuild that needs no manual work.

Decisions behind it: [ADR 0001](adr/0001-enforce-hardware-key-at-the-target.md) (the target enforces the key), [ADR 0002](adr/0002-human-only-secrets-with-a-hardware-gated-vault.md) (only the operator sets secrets), [ADR 0003](adr/0003-one-touch-rebuild.md) (rebuild with one touch).

## Goals

1. **Rebuild with one touch.** A broken Pi is replaced by flashing a new SSD, plugging in a YubiKey and touching it once. Configuration comes from this repository, data from the latest backup.
2. **Post-quantum confidentiality.** Everything that is encrypted and stored or published long-term uses hybrid ML-KEM-768 + X25519.
3. **Secure from the first minute.** A fresh system never runs in a weaker state that gets hardened later.
4. **Nothing old carries over.** No old secret, key, account or right reaches the new system. Only user data is restored.
5. **The operator is the only one who knows secrets.** The AI assistant prepares structure and never sees a value.

## The rebuild, as it should work

1. Flash Ubuntu 26.04 LTS onto the SSD with Raspberry Pi Imager, plus the cloud-init file from this repository.
2. First boot: cloud-init clones the repository and starts `bootstrap.sh`.
3. `bootstrap.sh` waits for a YubiKey. One touch decrypts the Pi's own age identity, which is stored in the repository, encrypted to the operator's YubiKeys and the paper recovery key.
4. From then on the Pi decrypts everything else itself: environment file, Tailscale credentials, cluster secrets.
5. Host, Tailscale, k3s, Argo CD and all apps come up; `restore.sh` restores the latest backup.
6. A push notification reports the result.

## What happens to which data

| Data | v2.0 |
|---|---|
| Vaultwarden | restored; afterwards new master password and YubiKeys |
| AFFiNE (database, files) | restored |
| Plane (database, uploads) | restored |
| Lern-PWA, Fitness-PWA, Ausrichtung | restored |
| Beaver Habits | **removed**; a final archive is kept in the backup |
| Home Assistant | **fresh**, set up later |
| Pi-hole | fresh, from the configuration in this repository |
| Metrics and logs | not carried over |
| Kubernetes secrets, age keys, tokens | **not carried over**; all replaced |

## Workstreams

### W1: Clean up the public repository

- [ ] One environment file for everything site-specific (hostnames, tailnet name, user name, ports, domains), SOPS-encrypted; manifests and scripts read from it
- [ ] Remove the site-specific values from manifests, scripts and docs
- [ ] CI check that fails when a hostname, tailnet name or IP address appears in plaintext
- [ ] Remove Beaver Habits; drop unused leftovers

### W2: Post-quantum keys

- [ ] Operator recipients: `age-plugin-fido2-hmac` (v0.6+, ML-KEM-768 + X25519 by default) on **both** YubiKeys
- [ ] Recovery key: `age-keygen -pq`, printed and stored offline only
- [ ] Pi identity: `age-keygen -pq`, stored in the repository encrypted to the operator recipients and the recovery key
- [ ] `.sops.yaml`: every file encrypted to Pi, both YubiKeys and recovery key
- [ ] Check that SOPS handles the `fido2-hmac` plugin recipients; fallback: a post-quantum operator identity wrapped by the plugin
- [ ] Backups encrypted to the same recipients

### W3: Host secure by default

- [ ] Ubuntu 26.04 LTS; test `sudo-rs`, the Rust coreutils and every host script
- [ ] SSH: only `sk-ssh-ed25519` keys, ML-KEM key exchange only, no passwords, no root
- [ ] sudo only with a YubiKey (`pam_u2f`), no passwordless sudo entry
- [ ] Separate account for the AI assistant: no sudo, no docker group, a Kubernetes role without access to Secrets; more only in a time-limited approval window
- [ ] Move the PWAs from Docker Compose into the cluster, so the host needs no Docker at all if possible
- [ ] Firewall and unattended upgrades as before

### W4: Rebuild with one touch

- [ ] cloud-init file that clones the repository and starts the bootstrap
- [ ] `bootstrap.sh` in stages: wait for the YubiKey, unlock the Pi identity, then everything else unattended
- [ ] Tailscale login with an OAuth client stored in SOPS (auth keys expire after at most 90 days)
- [ ] Everything that is set up by hand today goes into the bootstrap: Hailo driver, `tailscale serve` map, Home Assistant base configuration
- [ ] `restore.sh latest` without questions; notification when done
- [ ] Rebuild test every three months on a spare microSD card

### W5: Identity and vault

- [ ] Vaultwarden: new master password, FIDO2 on both YubiKeys, no organisations or sharing, invitations off, admin page off
- [ ] Pocket ID with passkeys on both YubiKeys; OIDC for every service that supports it; a break-glass admin per service, password in the vault
- [ ] The operator sets every new secret (ADR 0002)
- [ ] Wrapper for the Bitwarden CLI that unlocks only with a touch

### W6: GitHub and Tailscale

- [ ] `main` protected: pull requests only, CI must pass
- [ ] Commits signed with the YubiKey (SSH signature, `ed25519-sk`)
- [ ] Secret scanning with push protection
- [ ] Argo CD reads the repository with a fine-grained, read-only token that expires
- [ ] Tailscale ACLs as a file in this repository
- [ ] Tailnet Lock; to be checked how it works with OAuth-created auth keys during an unattended rebuild

### W7: Backups

- [ ] Backup stick in the Pi as before, encrypted to the post-quantum recipients
- [ ] Second copy on an external drive kept elsewhere (archives stay below 4 GB, so FAT32 works)
- [ ] Restore verified as part of every rebuild test

### W8: Release

- [ ] Tag the current state as `v1.0.0`
- [ ] Work on the `v2` branch, one pull request per workstream
- [ ] Migration guide from v1, changelog, release `v2.0.0`

## Migration from v1

**A. Prepare while the old Pi keeps running**

1. Vaultwarden on the old Pi: new master password and YubiKeys (W5).
2. New keys on the laptop (W2).
3. The operator generates every new secret in Vaultwarden and enters it into the SOPS files encrypted to the new keys.
4. W1, W3 and W4 merged on `v2`; rebuild tested on a microSD card.
5. Final backup of the data to keep; copy to the external drive.

**B. Switch**

1. Flash the SSD, plug in the YubiKey, touch once (the rebuild above).
2. Check every service; set up Pocket ID and OIDC.

**C. Close**

1. Revoke old tokens at GitHub, Tailscale and Docker; remove old devices from the tailnet.
2. Delete the old age keys.
3. Release `v2.0.0`.

## Limits that stay

- **Tailscale/WireGuard** uses Curve25519 for its key exchange and offers no post-quantum option yet.
- **Signatures** (SSH keys, YubiKey, passkeys, GitHub) are not post-quantum. A recorded signature cannot be reused later, so this matters only once a quantum computer exists, and then the keys are replaced.
- The limits of [ADR 0001](adr/0001-enforce-hardware-key-at-the-target.md) remain: the key has no display, and malware running as the operator can use an open approval window.
