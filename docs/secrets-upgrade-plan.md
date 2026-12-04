# Secrets Upgrade Plan

Started on 4 December 2026. The decisions behind it: [ADR 0002](adr/0002-human-only-secrets-with-a-hardware-gated-vault.md). The current security design: [security.md](security.md).

**The rule for every step:** the operator sets and sees secrets; the AI assistant prepares structure and never sees a value. "Operator" steps are done by hand, in the operator's own terminal or browser.

## Step 1: Check versions (read-only)

- [x] Vaultwarden version: 1.37.5, sign-ups already disabled; invitations still enabled (to be disabled in step 3)
- [ ] No organisation, sharing or emergency access in use (operator checks in the web vault)
- [x] Laptop: age 1.3.1 and SOPS 3.13.3; encrypting to and decrypting from an `age1pq…` recipient tested with a throwaway key
- [ ] Pi: SOPS and age versions
- [x] Laptop: OpenSSH 10.6, ML-KEM key exchange by default
- [ ] Pi: OpenSSH version
- [ ] Which services support OIDC (Grafana, Argo CD, AFFiNE, Beszel; Plane to be checked)

## Step 1b: Ubuntu 26.04 LTS on the Pi

Fresh install instead of an in-place upgrade, using the [disaster recovery](disaster-recovery.md) path. That also proves the recovery works from scratch.

- [x] `bootstrap.sh`: age 1.3.1 from the official release instead of the Ubuntu package (post-quantum keys need 1.3), SOPS 3.13.3
- [x] Docker and Tailscale publish packages for 26.04
- [ ] Renovate rules for the tool versions pinned in `bootstrap.sh` (needs the operator's approval, it changes the update automation)
- [ ] Full image of the current SSD as a fallback, or a spare microSD card for a test run first
- [ ] Things to test on 26.04: Ubuntu now ships `sudo-rs` and the Rust coreutils by default (check `claude-sudo`, `visudo` and the host scripts), and the Hailo driver must match the new kernel
- [ ] `./bootstrap.sh` and `./restore.sh latest` on the fresh system; all Argo CD apps healthy, host services running

## Step 2: A restricted account for the AI assistant

- [ ] New account on the Pi for the assistant: no sudo, not in the docker group
- [ ] Kubernetes ServiceAccount and kubeconfig that can read everything except Secrets
- [ ] SSH for this account only with the same `ed25519-sk` keys and approval windows
- [ ] Claude Code: deny rules for commands that print secrets (`sops -d`, `kubectl get secret`, …) as a safeguard against mistakes
- [ ] Check: from the new account, reading a Secret and `docker inspect` both fail

## Step 3: Set up Vaultwarden as the vault (operator)

- [ ] New master password, known only to the operator
- [ ] Both YubiKeys as FIDO2 second factor; recovery code stored offline
- [ ] Sign-ups disabled; admin page disabled or its token replaced
- [ ] Check: login without a YubiKey fails

## Step 4: Post-quantum SOPS

- [ ] New hybrid age key pair for the operator; private identity wrapped with `age-plugin-fido2-hmac` on both YubiKeys
- [ ] New key pair for the Pi; new offline recovery key
- [ ] Update `.sops.yaml`, re-encrypt every file (`sops updatekeys`); backups encrypted to the new recipients
- [ ] Check: Argo CD syncs, a restore from backup works

## Step 5: Replace every secret (operator)

The assistant prepares each file with placeholders; the operator generates the value in Vaultwarden and enters it with `sops edit`.

- [ ] Grafana admin
- [ ] Argo CD admin; Git access token replaced by a fine-grained, read-only token
- [ ] Docker pull secret
- [ ] Vaultwarden admin token
- [ ] Plane (database and application secrets)
- [ ] Home Assistant and OpenClaw tokens used by Homepage
- [ ] Logins of AFFiNE, Beszel, Beaver Habits, Pi-hole, Home Assistant and the PWAs
- [ ] Check after each one: the service runs and the old value no longer works

## Step 6: Single sign-on with a passkey (Pocket ID)

- [ ] Pocket ID in the cluster, reachable only through the tailnet
- [ ] Passkeys on both YubiKeys
- [ ] OIDC for every service that supports it; local break-glass admin kept, password in the vault
- [ ] Check: login works with each key, and fails without one

## Step 7: Vault access for tools

- [ ] Wrapper for the Bitwarden CLI that unlocks only with a touch, like the `gh` wrapper
- [ ] The assistant gets scoped tokens for its work, never passwords

## Afterwards

Phases 3 to 5 and the weekly security check from [security.md](security.md#next-phases) continue as planned.
