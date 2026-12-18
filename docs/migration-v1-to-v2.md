# Switching the Pi from v1 to v2.0

The checklist for Phase 5 of the [v2.0 plan](v2-plan.md): the running v1 Pi is replaced by a fresh v2.0 install on the same hardware, with the data carried over. Each step points to where the details are; this page only gives the order and what is different from a plain rebuild.

## Before you start

- [ ] **Phase 3 is done:** every SOPS file has its new value, no `ERSETZEN` left except the values that only exist once the new Pi runs (Home Assistant token, Beszel widget user, Pocket ID client secrets; [secrets.md](secrets.md#tokens-from-other-services)).
- [ ] **Phase 4 is done:** the rebuild passed in the VM ([vm-test.md](vm-test.md)), including the MinIO check from [secrets.md](secrets.md#after-the-restore).
- [ ] **On hand:** both YubiKeys, the paper recovery key, the laptop with the repository on `v2`, an Ethernet cable, a screen for the Pi.
- [ ] **Time:** an evening. The services are down from step 2 until the restore is through.
- [ ] **One attempt, not many.** Every fresh install asks Let's Encrypt for a new certificate for the Pi's tailnet name, and only five are issued per name in seven days. After that HTTPS over the tailnet hangs until the limit lifts ([vm-test.md, section 5](vm-test.md#5-check-phase-43)). If the rebuild stops, start `scripts/rebuild.sh` again on the same install instead of flashing again.

## The switch

1. **Last backup and re-encryption (5.1).** Stop using the apps, so nothing changes after the backup. Run the nightly backup once by hand, then re-encrypt the archives to keep into `v2-migration` on the stick, as in Phase 1 of the plan. Check that each archive opens with a YubiKey.
2. **Shut down the v1 Pi** and leave the stick in it.
3. **Clean up the tailnet:** remove the old machines in the Tailscale admin console ([disaster-recovery.md, step 2](disaster-recovery.md#2-clean-up-the-tailnet-first)). Without this the new nodes get a suffix and every address in the manifests is wrong.
4. **Flash and boot (5.2):** Ubuntu 26.04 with the cloud-init file, compare the SSH host key with the one on the Pi's screen ([disaster-recovery.md, step 1](disaster-recovery.md#1-flash-the-system)).
5. **Rebuild with one command** from the laptop, a touch when asked ([disaster-recovery.md, step 3](disaster-recovery.md#3-rebuild-from-the-laptop)). Wait until Argo CD shows every app `Synced`/`Healthy` (step 5).
   As long as `v2` is not merged into `main` (6.3), the command is `BRANCH=v2 scripts/rebuild.sh <ip>`, without `TEST_LAN` and `TEST_BACKUP_ROOT`: the clone and Argo CD follow `v2`, and the Pi joins the tailnet for good (only test machines join as ephemeral nodes). The nightly repo sync skips with a notice until then. After the merge, run `scripts/rebuild.sh <ip>` once more without `BRANCH`; that moves the clone and Argo CD to `main` and is harmless on a running Pi.
6. **Restore from `v2-migration`, not `latest`.** `latest` picks the newest dated folder, which is the last v1 backup and still encrypted to the old keys:

   ```bash
   ./restore.sh v2-migration --dry-run affine plane vaultwarden pwas
   ./restore.sh v2-migration affine plane vaultwarden pwas
   ```

   Pocket ID, Home Assistant and Pi-hole start fresh in v2.0 and are not restored ([v2 plan, Data](v2-plan.md#data)). The restore also repairs the Vaultwarden error 422 for new items ([disaster-recovery.md, step 6](disaster-recovery.md#6-restore-the-data)): log in again in the browser extension and create a test item there. Afterwards follow [secrets.md, After the restore](secrets.md#after-the-restore): change the AFFiNE admin password, and remove MinIO's old `.minio.sys/` if MinIO does not start.
7. **Check what the VM could not (5.3):** the stick is mounted and tonight's backup reports success over ntfy; DNS from the LAN answers through Pi-hole; [`scripts/check-lan-exposure.py`](../scripts/check-lan-exposure.py) finds only the expected ports.
8. **Pocket ID (5.4):** account and passkeys on both YubiKeys, group `luna_admins`, the OIDC clients and their secrets ([security.md, Pocket ID](security.md#pocket-id)). Then fill in the Grafana and Argo CD client secrets with `sops set`; Argo CD does not sync them, so they reach the Pi by hand ([secrets.md](secrets.md#changing-a-value-on-the-running-pi)), at the latest with the release, when Argo CD's login through Pocket ID is switched on.
9. **Tailscale policy:** the Pi and the sidecars are new nodes with new tailnet addresses. Update the `hosts` entries and the addresses in `tests` of the policy, and drop the old `raspberrypi-1` target from the wall panel rule ([wallpanel.md](wallpanel.md#tailscale-policy)). Under DNS, replace the v1 Pi's address among the global nameservers with the new Pi's, first in the list.
10. **OpenClaw (5.6):** the Pi holds no OpenClaw secrets in v2.0 ([secrets.md, OpenClaw](secrets.md#openclaw-cloud-vm)). Done 18 December 2026: on the OpenClaw VM the v1 Pi's device is removed, the gateway token (whose old value is in the Git history) is replaced, and the phone is paired with the OpenClaw app instead of Signal.
11. **Home Assistant (5.5):** set it up fresh through an SSH tunnel and save the reverse proxy setting in its web interface ([homeassistant.md, First setup](homeassistant.md#first-setup)); the AI server gets the new key and loses the old one. Enter the long-lived token with `sops set` and bring it onto the running Pi; the Beszel widget user goes the same way.

## What changes for you and the devices

- **The addresses stay.** The Pi and the apps keep their tailnet names, as long as step 3 removed the old machines. Installed PWAs on the phone keep working, bookmarks too.
- **Lern-PWA and Fitness-PWA** are only reachable under their own names (`<app>.<tailnet>.ts.net`); the old ports 10000 and 10011 are gone.
- **Logins:** Grafana, Argo CD, AFFiNE and Beszel log in through Pocket ID with a passkey. Vaultwarden ends every old session: log in again on every device, with the new master password and a YubiKey.
- **Root:** `ssh root@<pi>` with a touch. There is no sudo over SSH; at the Pi's console, sudo needs a YubiKey plugged in.
- **SSH:** the Pi has a new host key; replace the old line in `known_hosts` after comparing the fingerprint.

## If it fails

Go back to v1, as the plan describes: flash Ubuntu 24.04, check out `v1.0.0`, restore the old Pi key from the stick with the old recovery key, then `./restore.sh latest`. The old credentials still work, because they are only revoked afterwards.

## Afterwards

- **6.1 to 6.3:** sign commits, merge `v2` into `main`, release `v2.0.0`, switch the Pi to `main`, require signed commits and revoke the old credentials: step by step in [release-v2.md](release-v2.md).
- **6.4 after two stable weeks:** delete `v2-migration` on the stick and the copy on the laptop, retire the old recovery key.
