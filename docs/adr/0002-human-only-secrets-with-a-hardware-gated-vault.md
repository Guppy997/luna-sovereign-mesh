# ADR 0002: Only the operator sets secrets; a hardware-gated vault is the single source of truth

- **Status:** accepted
- **Date:** 2026-12-04
- **Related:** [ADR 0001](0001-enforce-hardware-key-at-the-target.md), [v2.0 plan](../v2-plan.md)

## Context

All service passwords and tokens are being replaced. Parts of this setup are operated with an AI coding assistant. Until now, secrets were created in several places (by hand, by scripts, sometimes in a session with the assistant), and the assistant's account on the Pi can read every Kubernetes Secret and every container's environment.

Goals:

1. One place holds every secret: the **vault**.
2. The vault and everything derived from it can only be opened with a YubiKey that is present and touched.
3. The AI assistant does not know any secret, old or new, and cannot read one without an explicit, time-limited approval.
4. Encrypted secrets in the public repository stay confidential even against a future quantum computer ("harvest now, decrypt later").

## Decision

1. **Vaultwarden is the vault.** It already runs in the cluster and has clients for every device. It is unlocked with a master password that only the operator knows, plus FIDO2 on both YubiKeys as the second factor. Organisations, sharing and emergency access are not used: those features rely on RSA, while a personal vault is encrypted with AES-256 only.
2. **Only the operator creates and enters secrets.** A new value is generated in Vaultwarden and entered into its SOPS file by the operator in their own terminal (`sops edit`). The assistant prepares file structure, keys and manifests with placeholders, and never runs a command that prints a secret.
3. **SOPS moves to post-quantum age recipients.** Files in the repository are encrypted to hybrid ML-KEM-768 + X25519 recipients: both YubiKeys through `age-plugin-fido2-hmac` (post-quantum by default from v0.6), an offline recovery key, and the Pi's own key so that the cluster can decrypt without the operator. Editing a secret needs a touch. How the Pi's key survives a rebuild is decided in [ADR 0003](0003-one-command-rebuild.md).
4. **The assistant gets its own account on the Pi** without docker group membership and with a Kubernetes role that can read everything except Secrets. More rights only inside an approval window that needs a touch, the same rule as in ADR 0001.
5. **Services that support OIDC sign in through a self-hosted identity provider** (Pocket ID) with a passkey on the YubiKey. Each service keeps a local break-glass admin account whose password lives in the vault.

## Alternatives considered

- **Master password on the YubiKey (static password slot).** Rejected: anyone holding the key would hold the vault. Knowledge plus possession is the stronger combination.
- **`age-plugin-yubikey` for the SOPS identity.** Rejected for the repository secrets: it uses PIV with P-256, which is not post-quantum. `age-plugin-fido2-hmac` binds the key to the YubiKey and uses a post-quantum hybrid.
- **Syncing secrets from the vault into the cluster automatically** (external-secrets with a Bitwarden provider). Not possible with Vaultwarden, which does not implement Bitwarden Secrets Manager, and it would give the cluster read access to the vault. The vault stays the source; SOPS is the copy the cluster reads.
- **A KeePassXC file with YubiKey challenge-response** instead of Vaultwarden. Independent of the Pi, but no comfortable phone client; Vaultwarden clients keep an offline copy, which covers a Pi outage for reading.

## Consequences

- Every secret exists twice: in the vault, and as SOPS ciphertext for the cluster. The vault is authoritative; a value is always changed there first.
- The recovery key and the emergency sheet must **not** live only in Vaultwarden, because Vaultwarden runs on the Pi it would be needed to rebuild. They stay offline.
- Old SOPS ciphertexts stay in Git history and were encrypted without post-quantum protection. Re-encrypting does not protect them, so every long-lived secret is **replaced**, not only re-encrypted.
- Limits stay as in ADR 0001: a command that uses a secret can reveal it to whoever runs the command, and malware running as the operator can use an open approval window.
