# ADR 0003: Rebuild with one command; the Pi's key lives encrypted in the repository

- **Status:** accepted
- **Date:** 2026-12-04
- **Related:** [ADR 0002](0002-human-only-secrets-with-a-hardware-gated-vault.md), [v2.0 plan](../v2-plan.md)

## Context

If the Pi breaks, replacing it should take no more than: flash the SSD, run one command, touch a YubiKey. Configuration comes from this repository and data from the backup.

The obstacle is the Pi's own age key. The cluster has to decrypt its secrets without the operator, so the Pi needs a key of its own. If a new Pi creates a new key, every encrypted file has to be re-encrypted for it and pushed before the rebuild can go on. That is manual work in exactly the moment when things should be easy.

## Decision

1. **The Pi's age identity is generated once** (`age-keygen -pq`, post-quantum hybrid) and **stored in the repository**, encrypted to the operator's two YubiKeys (`age-plugin-fido2-hmac`, ML-KEM-768 + X25519) and to the offline recovery key.
2. **The fresh Pi only prepares itself.** On first boot, cloud-init sets up SSH with the YubiKey-backed keys and waits.
3. **One command on the laptop finishes the rebuild.** It decrypts the Pi identity with a YubiKey on the laptop (PIN if the key needs one), sends it over SSH, stores it root-only on the Pi and starts the bootstrap as root. From then on everything runs unattended.
4. **Everything else needed for a rebuild is in the repository or the backup.** Anything that is set up by hand counts as a defect.
5. **The rebuild is tested every three months** in an ARM64 VM on the laptop with the same cloud-init file, so the path is known to work before it is needed.

## Alternatives considered

- **Plugging the YubiKey into the Pi and touching it there.** Needs no laptop, but a headless Pi has no terminal for the backup key's PIN, and nobody can see when the bootstrap is waiting for the touch. Rejected.
- **A new key per Pi, re-encrypting all files during the rebuild.** The key would never leave the Pi, but every rebuild would need SOPS and a push in the middle. Rejected.
- **No Pi key; the cluster asks the operator at every start.** Every reboot would need a touch. Not workable for a system that updates and reboots itself.

## Consequences

- The Pi's key exists outside the Pi, as ciphertext in a public repository. That is acceptable because it is encrypted with a post-quantum hybrid scheme to hardware keys and an offline key. Anyone who copies the repository today cannot decrypt it later.
- A rebuild needs the laptop or another machine with SSH and the age plugin.
- The Pi's key does not change between rebuilds. If a Pi is stolen with its SSD, the key must be replaced by hand: generate a new one, re-encrypt, push. This is documented in the disaster recovery guide.
- Losing both YubiKeys is covered by the paper recovery key.
