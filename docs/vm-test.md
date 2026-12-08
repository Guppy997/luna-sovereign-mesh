# Rebuild test in a VM

Rebuilds the Pi in a virtual machine on the laptop, with the same cloud-init file, the same `scripts/rebuild.sh` and the encrypted backup copy, so the path is known to work before it is needed. It is Phase 4 of the [v2.0 plan](v2-plan.md) and, after the release, the test every three months from [ADR 0003](adr/0003-one-command-rebuild.md).

The VM runs next to the real Pi and must not disturb it: it gets its own hostname (`luna-test`), a Tailscale node that disappears when the VM is off, and it never touches the USB stick.

## What you need

- [UTM](https://mac.getutm.app/) (`brew install --cask utm`). Not Lima: Lima brings its own cloud-init with its own user and SSH keys, so it would not test this repository's file.
- The Ubuntu 26.04 server cloud image for ARM64 (`ubuntu-26.04-server-cloudimg-arm64.img` from `cloud-images.ubuntu.com/releases/26.04/release/`). Check it against the `SHA256SUMS` file next to it.
- The encrypted backup copy on the laptop (Phase 1.3, folder `v2-migration`). It is encrypted to the new keys, so the VM can open it with the Pi's key.
- One of the YubiKeys.
- A Mac with memory to spare. The VM takes 8 GB; on a 16 GB Mac quit Docker Desktop and other virtual machines first. Check with `sysctl vm.swapusage`: if the swap is nearly full, the VM is starved and the run fails with a high load although the VM itself has memory left (see section 5).

## 1. Seed image with the cloud-init file

cloud-init reads its configuration from a small disk named `cidata` (NoCloud). It holds the same `user-data` as the Pi's boot partition, only with the test hostname:

```bash
seed=$(mktemp -d)
scripts/make-cloud-init.sh luna-test > "$seed/user-data"
printf 'instance-id: luna-test-%s\nlocal-hostname: luna-test\n' "$(date +%s)" > "$seed/meta-data"
hdiutil makehybrid -iso -joliet -default-volume-name cidata -o ~/luna-test-seed.iso "$seed"
rm -rf "$seed"
```

A new `instance-id` each time makes cloud-init run again on a reused disk.

## 2. VM in UTM

Create a new VM: **Virtualize → Linux**, skip the installer ISO. Then in its settings:

- 4 CPU cores, 8 GB memory;
- drive: **import** the cloud image, resize it to 64 GB;
- a second drive: removable CD, with `luna-test-seed.iso`;
- network: **Shared Network**. Note its address range (for example `192.168.64.0/24`); it is `TEST_LAN` below.

Start the VM. The console shows cloud-init at work and finally `cloud-init fertig`. Nobody can log in at the console (no passwords), by design. The VM's address is in the Mac's DHCP leases:

```bash
grep -B1 -A3 'luna-test' /var/db/dhcpd_leases
```

The first `ssh` asks to trust the host key: compare the fingerprint with the one on the VM's console.

## 3. Backup copy into the VM

`restore.sh latest` takes the newest folder named like a date, so the copy goes into one:

```bash
ssh root@<vm-ip> 'install -d -m 0700 /var/tmp/luna-backup'
scp -r <copy>/v2-migration root@<vm-ip>:/var/tmp/luna-backup/2026-12-05   # touch the YubiKey
```

To test the switch as [migration-v1-to-v2.md](migration-v1-to-v2.md) does it, keep the folder name `v2-migration` and run the restore by hand after the rebuild: first with `--dry-run`, then without.

## 4. Rebuild

Yourself, in your own terminal:

```bash
BRANCH=v2 TEST_LAN=<vm-network> TEST_BACKUP_ROOT=/var/tmp/luna-backup \
  scripts/rebuild.sh <vm-ip> --restore
```

The three variables make it a test machine. `rebuild.sh` writes them to `/etc/luna/site.local.env` on the VM, and `config/site.env` reads that file:

| Setting | Effect on the VM |
|---|---|
| `BRANCH=v2` | the clone and every Argo CD application follow `v2` instead of `main`; without this, Argo CD would deploy what is on `main` |
| `TEST_LAN` | UFW lets SSH and DNS in from the VM network instead of the home network; without it, the firewall would cut the laptop off |
| `TEST_BACKUP_ROOT` | `restore.sh` reads the copy from this folder instead of the USB stick |
| `TEST_LAN` or `TEST_BACKUP_ROOT` | Tailscale logs in as an ephemeral node, which disappears once the VM is off |

Without the OAuth client (`host/secrets/tailscale-oauth.yaml`) the bootstrap stops once for the Tailscale login link.

The push notifications go to the ntfy inside the VM, which your phone does not follow. Read the outcome on the laptop instead, or later with `scripts/rebuild.sh <vm-ip> --follow`.

## 5. Check (Phase 4.3)

**The measurement first.** `rebuild-run.sh` starts the service `luna-measure` before the bootstrap. Once a minute
it writes load, memory pressure, available memory, swap (and how much of it is k3s), the memory of k3s and of the
pods (in use and file cache apart), the answer time of the API server and the number of healthy applications to
`/var/log/luna-rollout/measure.csv`, for up to four hours. The rebuild prints the verdict at its end; later, as
on the VM, in the clone:

```bash
host/scripts/rollout-measure.sh report
```

A run passes when all four hold ([ADR 0005](adr/0005-core-first-on-8-gb.md)):

| Criterion | Limit | Variable |
|---|---|---|
| API server gave no answer, after its first answer | never | `CRIT_API_FAIL` |
| Load (5 min), highest value | at most 2 × cores | `CRIT_LOAD5` |
| Memory pressure (PSI `full`, `avg60`), highest value | at most 5 % | `CRIT_PSI_MEM` |
| Memory available at the end (mean of the last three values) | at least 1500 MiB | `CRIT_AVAIL_MB` |

Compare runs by these numbers, one change at a time. A new run moves the old file to `measure.csv.prev`.

**If the load is far over the limit but memory pressure stays low,** look at the Mac before the mesh. On
8 December 2026 the same commit failed (load 17, API server silent 14 times, Kyverno restarting from the platform
stage on, 88 minutes) and passed 40 minutes later (load 2.6, 20 minutes). The only change: Docker Desktop was quit.
With it the Mac's swap was full (24.5 of 25.6 GB) and `kernel_task` used two cores.

Then the rest:

- `kubectl -n argocd get applications` as root: every application `Synced`/`Healthy`, all on revision `v2`.
- Data from the backup in Vaultwarden, AFFiNE and Plane (through the VM's tailnet name: `https://luna-test.<tailnet>.ts.net:<port>`, the ports are in `scripts/apply-tailscale-serve.sh`).
  If the page does not load although the name resolves, the VM has no certificate: Let's Encrypt issues five per name in seven days, and every fresh VM asks for a new one. `journalctl -u tailscaled | grep -i ratelimited` on the VM shows it and names the time of the next try. Until then, go around it with a tunnel to the service and open `http://localhost:8080` (a browser treats `localhost` as secure, so the Vaultwarden vault works):

  ```bash
  ssh root@<vm-ip> kubectl -n vaultwarden get service vaultwarden   # its cluster address
  ssh -N -L 8080:<cluster-address>:80 root@<vm-ip>                  # AFFiNE: its service, port 3010
  ```

  Plane needs the routing of Traefik and cannot be checked this way.
- The AI assistant's account cannot read Secrets: `ssh claude@<vm-ip> kubectl auth can-i get secrets -A` answers `no`.
- Root over SSH needs a touch; `ssh aaron@<vm-ip> sudo true` is refused (no YubiKey in the VM).
- Old passwords do not work (after Phase 3, when every secret is new).
- `scripts/check-lan-exposure.py <vm-ip>`: only SSH and DNS answer.

## 6. Clean up

- Delete the VM in UTM, then `~/luna-test-seed.iso`.
- Tailscale admin console: `luna-test` disappears on its own (ephemeral). The app sidecars register their own nodes (`lern-pwa-1`, `fitness-pwa-1` and so on, because the real ones exist): delete them.
- `ssh-keygen -R <vm-ip>`, so the next VM on that address is not refused.

## What the VM cannot show

- the USB stick, the nightly backup onto it and the Pi's network: checked after the switch (Phase 5.3);
- links that use the real Pi's tailnet name (Homepage, Pi-hole, alert scripts) point at the real Pi, not at the VM.
