# Keys

Everything in this folder is either public or encrypted with a post-quantum hybrid scheme (ML-KEM-768 + X25519). No private key is stored here in plaintext. Decisions: [ADR 0002](../docs/adr/0002-human-only-secrets-with-a-hardware-gated-vault.md), [ADR 0003](../docs/adr/0003-one-command-rebuild.md).

## Public recipients

| File | Key | Where the private part lives |
|---|---|---|
| `recipients/pi.txt` | the Pi's age key (`age1pq…`) | encrypted in this folder, see below; decrypted only on the Pi, root-only |
| `recipients/recovery.txt` | paper recovery key (`age1pq…`) | on paper only, offline |
| `recipients/yubikey1.txt` | YubiKey 1, backup key with PIN (`age1fido2-hmac…`) | inside the YubiKey; needs [`age-plugin-fido2-hmac`](https://github.com/olastor/age-plugin-fido2-hmac) |
| `recipients/yubikey2.txt` | YubiKey 2, daily key (`age1fido2-hmac…`) | inside the YubiKey; same plugin |

## SSH keys

`ssh/*.pub` are the public halves of the YubiKey-backed SSH keys (`sk-ssh-ed25519`). The private half never leaves the YubiKey. `yubikey2-alltag.pub` is a second key on YubiKey 2, the daily key; its built-in comment still says `yubikey-1-alltag` from before the two keys swapped roles. `bootstrap.sh` writes them to root's `authorized_keys`; [`host/ssh/10-hardening.conf`](../host/ssh/10-hardening.conf) accepts no other key type.

## sudo keys

`pam/u2f_keys` maps the operator account to the two YubiKeys for `pam_u2f` (sudo and console login). It holds only key handles and public keys. Both are registered for the fixed origin `pam://luna`, so the file works after every rebuild and in the test VM. YubiKey 1 also asks for its PIN, YubiKey 2 only for a touch. Register on the laptop (`brew install pam-u2f`):

```bash
mkdir -p keys/pam
pamu2fcfg -u aaron -o pam://luna -i pam://luna > /tmp/u2f-2       # YubiKey 2 plugged in: touch
pamu2fcfg -n -N -o pam://luna -i pam://luna > /tmp/u2f-1          # YubiKey 1 plugged in: PIN and touch
printf '%s%s\n' "$(cat /tmp/u2f-2)" "$(cat /tmp/u2f-1)" > keys/pam/u2f_keys
```

pam_u2f expects one line per user: `aaron:<key 2>:<key 1>`. The second command prints only `:<key 1>` (`-n`), so the last line joins both. [`host/pam/setup-u2f.sh`](../host/pam/setup-u2f.sh) installs the file.

## The Pi's key

The Pi's age identity is stored twice, encrypted:

- `pi-identity.yubikeys.age`: opens with YubiKey 1 **or** YubiKey 2
- `pi-identity.recovery.age`: opens with the paper key

There are two files because age refuses to mix plugin recipients with native post-quantum recipients in one file. The plugin does use an ML-KEM-768 + X25519 hybrid, but it does not tell age so (plugin v0.6.0).

## What is encrypted to which keys

| What | Recipients |
|---|---|
| SOPS files under `clusters/*/secrets/` and `host/secrets/` (`.sops.yaml`) | all four: Pi, paper, YubiKey 1, YubiKey 2. SOPS wraps its data key for each recipient separately, so mixing is not a problem there. |
| Nightly backups (`host/backup.sh`) | Pi and paper. The YubiKeys reach them through the Pi's key, and backups do not depend on the plugin. |

## Common commands

```bash
# Edit a secret (asks for a YubiKey touch)
age-plugin-fido2-hmac -m > /tmp/fido2-identity.txt   # not secret: tells age to ask the YubiKey
SOPS_AGE_KEY_FILE=/tmp/fido2-identity.txt sops edit clusters/dev/secrets/<file>.yaml

# Check that a YubiKey opens the Pi's key, without printing it
age -d -j fido2-hmac keys/pi-identity.yubikeys.age | age-keygen -y | cmp -s - keys/recipients/pi.txt && echo OK

# Same check with the paper key (typed in, not stored; zsh syntax)
read -rs "K?Paper key: "; echo
age -d -i <(printf '%s\n' "$K") keys/pi-identity.recovery.age | age-keygen -y | cmp -s - keys/recipients/pi.txt && echo OK
unset K
```

## If something is lost

- **One YubiKey:** use the other one. Then remove the lost one: delete its recipient, run `sops updatekeys` on every file, and re-encrypt `pi-identity.yubikeys.age` to the remaining key and a new one.
  - **YubiKey 1** needs its PIN and locks itself after a few wrong tries; removing it is enough.
  - **YubiKey 2** needs only a touch. The repository is public, so whoever has the key can decrypt every SOPS file and `pi-identity.yubikeys.age`, including the versions in the Git history, which `sops updatekeys` does not change. After losing YubiKey 2, also **generate a new Pi key and replace every secret**, as for a stolen Pi. Vaultwarden (master password), SSH to the Pi (tailnet access) and sudo (presence at the Pi) still need more than the key.
- **Both YubiKeys:** the paper key opens `pi-identity.recovery.age` and every SOPS file.
- **The Pi with its SSD (stolen):** generate a new Pi key, replace `recipients/pi.txt` and both identity files, run `sops updatekeys` on every file, and replace every secret.
