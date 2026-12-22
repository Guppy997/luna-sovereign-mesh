# To do

Open work after v2.0, from the setup review of 2026-12-22 and from before. Older open items are the unticked boxes
in [v2-plan.md](v2-plan.md). Items marked **at the Pi** need someone next to the machine.

## Next

- [ ] External watchdog: put the ping URL on the Pi and keep a copy in the password manager, so it survives a
  rebuild ([operations.md](operations.md#external-watchdog))
- [ ] Renovate: install the GitHub app, and make the weekly report warn when Renovate has been silent

## Backup

- [ ] Back up the most important data first, keep going after an error and report it at the end
- [ ] Copy the encrypted backups off site automatically
- [ ] Include Beszel's database
- [ ] Test a restore on a schedule

## Stability

- [ ] Let a hanging boot reset itself (boot timeout and hardware watchdog), **at the Pi**
- [ ] Install the newer bootloader firmware, **at the Pi**
- [ ] Give k3s a fixed IPv4 node address, so a new IPv6 prefix does not make it exit once
- [ ] Priority classes: Vaultwarden and Pocket ID stay, heavy apps go first when memory runs out
- [ ] Check the DNS fallback of the router
- [ ] Keep Prometheus data for 7 days instead of 1 (`retention` and `retentionSize`)

## Memory

All services stay installed (decided 2026-12-22).

- [ ] Try a lower `GOGC` for k3s and measure before and after
- [ ] Raise Kyverno's leader election retry period, so it writes less to the k3s database

## Security

- [ ] NetworkPolicies between the apps, one app at a time
- [ ] Protect the secrets against theft of the SSD
- [ ] Look at the accesses AppArmor has blocked
- [ ] Check GitHub secret scanning and push protection
- [ ] Check the router's port forwards
- [ ] Limit what the OpenClaw agents may do
- [ ] Weekly security check ([v2-plan.md](v2-plan.md), step 6.5)

## Housekeeping

- [ ] Release step 7, from 2026-12-26 ([release-v2.md](release-v2.md))
- [ ] CI: shellcheck, a check that the memory requests fit the node, the cluster's Kubernetes and Helm versions
- [ ] Bring README, security.md and operations.md up to date
- [ ] Tailscale Services: names instead of port numbers
- [ ] Find a use for the AI accelerator board, or replace it with an NVMe drive
- [ ] Remove the Beszel leftovers and the old branches
