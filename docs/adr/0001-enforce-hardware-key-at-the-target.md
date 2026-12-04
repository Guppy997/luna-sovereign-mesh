# ADR 0001: Enforce the hardware key at the target, not in the control station

- **Status:** accepted
- **Date:** 2026-12-04
- **Context document:** [docs/security.md](../security.md#hardware-security-keys-as-the-root-of-trust)

## Context

SSH access to the Pi and every `gh` call should need a FIDO2 hardware key (YubiKey) that is present and touched. Two YubiKeys are the root of trust. To keep this usable, SSH access is granted in short approval windows (one OpenSSH `ControlMaster` connection, 15 or 30 minutes, fixed expiry, closed when the laptop wakes from sleep).

The control station (Leitstand), my own operator app, should show these windows and let me open and close them. The open question was where the hardware key is actually checked.

## Options

**Option A: approval in the control station.** The app asks for the YubiKey, checks it itself and then grants access, for example by unlocking a key file or starting a connection with credentials it holds.

**Option B: enforcement at the target.** The target demands the key: the SSH server accepts only `ed25519-sk` keys, and the `gh` token can only be decrypted with the YubiKey (age + `age-plugin-fido2-hmac`). The control station only shows the state and starts actions that the target checks anyway.

## Decision

Option B.

## Reasons

- **The check sits where the access happens.** With option A the app is a gatekeeper. A bug in it, or anything that reaches the target past it (a plain `ssh` in a terminal, a script, an AI assistant), would skip the key. With option B there is no path around it: without the key, the SSH server refuses and the token stays encrypted.
- **Less to trust.** The control station holds no credentials and makes no security decision. If it is broken or compromised, it can show wrong information, but it cannot grant access.
- **Standard tools do the security work.** OpenSSH, FIDO2 and age are widely reviewed. Option A would need my own code for exactly the part where mistakes matter most.

## Consequences

- The control station needs no access to credentials, which keeps it simple.
- Every new tool that needs access has to be protected at its target. Phase 4 (sudo with `pam_u2f`) and phase 5 (the control station approves `git push`) follow the same rule: the target enforces, the app shows and triggers.
- The long press to confirm in the control station protects against mistakes, not against attackers. The actual protection is the touch on the key.
- What remains open is listed under [Limits](../security.md#limits): the key has no display, and malware running as my own user can use an open window.
