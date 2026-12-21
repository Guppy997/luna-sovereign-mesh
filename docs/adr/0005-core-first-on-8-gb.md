# ADR 0005: Core first: the rebuild starts with the core, heavy services join one by one

- **Status:** accepted
- **Date:** 2026-12-08
- **Related:** [v2.0 plan](../v2-plan.md), [ADR 0003](0003-one-command-rebuild.md), [ADR 0004](0004-one-runtime-no-docker.md)

## Context

The rebuild test in a VM with 8 GB (plan Phase 4) failed twice. Both times the node tipped over while the apps
were rolled out: load above 100, the API server stopped answering, Kyverno's fail-closed webhook then blocked
every change, and the bootstrap failed. Four real bugs were found and fixed on the way (zram, the MinIO image,
Postgres probes, Grafana's memory limit), but they were not the cause. Measurements showed three things.

**The memory budget is used up.** The v1 Pi after 21 days, steady state:

| Part | Memory |
|---|---|
| k3s (API server, datastore, controllers, kubelet) | 2.1 GB |
| Pods (51) | 4.0 GB |
| Docker apps, Tailscale, Pi-hole, the rest | about 0.8 GB |
| **Available** | **1.5 GB of 7.9 GB** |

v2 moves more into the cluster (Home Assistant, Pocket ID, the PWAs with a Tailscale sidecar each), which
leaves an estimated 1 GB. A first start needs more than the steady state: images are unpacked, databases
created, migrations run, Argo CD compares everything for the first time. v1 never had to do that: it grew over
months and never started everything cold.

**The node does not protect itself.** The k3s configuration reserves nothing for the system or for k3s: all of
the memory counts as allocatable. The kubelet does not evict pods for memory at all, because k3s sets its
eviction thresholds for the disk only, and that drops the default for memory. The apps request 2.4 GiB in total
but may use 8.4 GiB, so the scheduler packs everything onto the node.

**Swap hits the wrong process.** Pods do not swap (the kubelet's default, `NoSwap`), so the zram swap is only
used by what runs outside of pods: mainly k3s itself. Under pressure the kernel swaps out the control plane
(1.5 GB in the VM), and the API server stalls.

**Containers could not signal their own processes.** Found later, when AFFiNE was switched on alone on a calm
node and its database still did not start. Ubuntu 26.04 sets `kernel.apparmor_restrict_unprivileged_unconfined=1`
(24.04, and with it the v1 Pi, does not). Container processes then carry the label
`cri-containerd.apparmor.d//&unconfined`, and the signal rule in the profile that containerd v2.3.7 brings does
not match it. The kernel log of the VM showed 1,070 denials within 80 minutes, from Postgres, Argo CD's
`git-lfs` and `helm`, ntfy, Tailscale, Traefik, Kyverno and external-secrets. Postgres wakes its processes by
signal: without it the server stood still for exactly five minutes twice, connections hung in "authentication",
the startup probe ran out. The 95 hanging Postgres connections of the second run were first put down to the
overload; they had this cause. How much it added to the node tipping over cannot be told apart afterwards.

Ruled out by measurement: Kyverno (about one report every two seconds), the request volume at the API server
(about 11 requests per second) and the kernel settings (identical on v1 and in the VM).

## Decision

The Pi stays at 8 GB. The rebuild rolls out **the core only**; heavy services are switched on one by one, each
with a measurement, and only while the budget holds.

**Core (about 4 GB in steady state):**

| Part | Memory (measured on v1) |
|---|---|
| k3s | 2.1 GB |
| Argo CD | about 0.5 GB |
| Kyverno with its policies | about 0.3 GB |
| Traefik, cert-manager, external-secrets, CoreDNS | about 0.45 GB |
| Host: Tailscale, Pi-hole, Unbound | about 0.2 GB |
| Vaultwarden, Pocket ID, ntfy | about 0.1 GB |
| Homepage, the PWAs, automation, Beszel | about 0.4 GB |

**Switched on later, in this order:**

| Service | Memory (measured on v1) | Switch |
|---|---|---|
| AFFiNE | about 0.45 GB | a line in `clusters/dev/apps.enabled` |
| Home Assistant | about 0.45 GB | a line in `clusters/dev/apps.enabled` |
| Plane | about 0.9 GB | a line in `clusters/dev/apps.enabled` |
| Monitoring: Prometheus, Grafana, Loki, Alloy, Policy Reporter, `monitoring-alerts` | about 1.25 GB | `status: enabled` in `config.yaml`, plus the line for `monitoring-alerts` |

All four together do not fit next to the core with room for start-up peaks. Which of them run in the end is
decided by measurement, not in advance.

What is on is written in Git, in two places:

- `config.yaml` (kubara): the platform services. The bootstrap copies their status to the labels of Argo CD's
  cluster secret, which the ApplicationSet follows.
- `clusters/dev/apps.enabled`: the own apps, one rollout stage per line.

Switching a service on is a change in Git and `./bootstrap.sh cluster` on the Pi. The rebuild stays one command
(ADR 0003); it builds what Git says is on.

**The node protects itself**, with three settings in `host/k3s/config.yaml` and one drop-in for the k3s service:

| Setting | Value | Why |
|---|---|---|
| `kube-reserved` | 2200 MiB | k3s itself; measured 2.0 GB in the VM with the core, 2.1 GB on v1 |
| `system-reserved` | 300 MiB | the rest of the host; measured 0.2 GB, with room for Tailscale, Pi-hole and Unbound (500 MiB at first) |
| `eviction-hard` | below 500 MiB available | the kubelet evicts pods before k3s runs short; the thresholds for the disk stay as k3s sets them |
| `MemorySwapMax=0` for `k3s.service` | | k3s is never swapped out; its memory is reserved instead |

This leaves about 4.8 GiB for pods on 8 GB (4.7 GiB with the first 500 MiB for `system-reserved`). A pod whose
request does not fit stays `Pending` instead of tipping the node over, so the requests have to be honest: the
core requested 3.6 GiB in the first measured run and used 1.3 GB.

**Requests follow measurements.** A request is the higher of two measured values (v1 after three weeks, the VM
with the core) plus about 30 %; limits stay where they were, so a start-up peak still has room. That brings the
core from 3.6 GiB to about 2.6 GiB of requests and leaves about 2 GiB for the services that join later. Most of
the slack was in the platform: Argo CD, Kyverno, cert-manager, external-secrets and Traefik. Four of them had
request equal to limit; with a lower request they are no longer the last to be evicted. Lowering their limits
instead would have risked crashes at start-up.

**Requests after the services joined** (21 December 2026, Pi with the core, AFFiNE, Home Assistant and Plane on).
The node had 95 % of its allocatable memory requested while the pods used about 3.5 GB, so nothing more could be
scheduled although about 2.4 GB of RAM was free. Two rules came out of it. Where a pod used more than it requested
(Home Assistant, the Argo CD ApplicationSet controller, Jarvis Control, Pocket ID, Vaultwarden, the Ausrichtung
backend, the cert-manager webhook), the request was raised to the use plus about 30 %. For Plane and AFFiNE,
which one person uses and which may be slow, "measured plus 30 %" would have saved almost nothing, so their
requests sit below their use on purpose, with the limits unchanged. Under memory pressure they are evicted first,
which is the order wanted. The Argo CD application controller and the Kyverno and cert-manager controllers
were cut to their measured use plus a margin. An init container counts towards the request of its pod, so the
migration steps of Plane and AFFiNE request no more than the app itself.

**Monitoring in two stages** (22 December 2026). Stage 1 is Prometheus, Grafana, Alertmanager, the exporters and
`monitoring-alerts`; stage 2 is Loki, Alloy and Policy Reporter. With the chart's own requests stage 1 asked for
about 930 MiB, which did not fit into the 920 MiB left after the cuts above and `system-reserved` at 300 MiB. The
requests now follow what the pieces use (Prometheus keeps one day of data at a 60 second interval): about 730 MiB
in total, limits unchanged. Stage 2 is not switched on: it needs about 450 MiB more and would fill the node.
It comes only after this stage has run for a while and been measured.

**Containers may signal their own processes again.** `host/apparmor/cri-containerd.apparmor.d` is containerd's
profile with the two rules of the upstream fix (containerd PR #14487); the bootstrap loads it before k3s starts.
AppArmor and Ubuntu's restriction stay on. The file goes when k3s ships a containerd with the fix
(k3s-io/k3s#15079).

**First measured run** (8 December 2026, VM with 8 GB, core only, before the node protection): passed. Every
application was up after 15 minutes; load (5 min) at most 2.9, memory pressure at most 0.2 %, no swap, 3.9 GB
available at the end.

**Measured runs with services added** (VM with 8 GB, fresh rebuild each time, all four limits held):

| Date | Services | Load (5 min), highest | Memory pressure, highest | Available at the end | In use: k3s / pods |
|---|---|---|---|---|---|
| 8 December 2026 | core | 2.9 | 0.2 % | 3.9 GB | 1.9 GB / 1.2 GB |
| 8 December 2026 | core, AFFiNE | 3.9 | 0.2 % | 3.5 GB | 2.1 GB / 1.5 GB |
| 8 December 2026 | core, AFFiNE, Home Assistant (added to the running node) | 1.0 | 0.4 % | 3.7 GB | 1.9 GB / 1.5 GB |
| 8 December 2026 | core, AFFiNE, Home Assistant, Plane (added to the running node) | 1.3 | 0.9 % | 3.2 GB | 1.9 GB / 2.0 GB |
| 8 December 2026 | all of them, fresh rebuild in five stages (dress rehearsal) | 2.6 | 0.5 % | 2.9 GB | 2.2 GB / 2.0 GB |

The run with AFFiNE also came back after a restart of k3s and after a reboot, with no signal denied.

**The dress rehearsal** is the build the Pi gets: a fresh machine, every stage in one run. It took 20 minutes;
19 of 19 applications were healthy, 43 pods ran without a restart, no signal was denied. The memory requests add
up to 4538 of 4710 MiB (96 %). Afterwards `restore.sh v2-migration affine plane vaultwarden pwas` brought the data
back, and the node stayed healthy. A first attempt on the same commit failed because the laptop that hosts the VM
was out of memory, not the node ([vm-test.md, section 5](../vm-test.md#5-check-phase-43)).

## Consequences

- Without the monitoring stack there are no Prometheus alerts, no Grafana and no central logs. Beszel shows the
  host and the containers, ntfy still carries the messages of the scripts (boot, backup, updates), and
  `journalctl` and `kubectl logs` remain. The Prometheus CRDs are still installed, because Traefik and Kyverno
  ship ServiceMonitors.
- The Homepage shows tiles for services that are off; they stay as a reminder until the service is on or dropped.
- `restore.sh` is called with the parts whose apps are on; the data of the others stays in the backup until then.
- Switching a platform service off again makes the ApplicationSet drop its Application. What happens to its
  resources and volumes then has not been tested: back up first.
- Every run is measured: `host/scripts/rollout-measure.sh` records the node once a minute during the rebuild and
  checks it against fixed limits (no silent API server, load at most 2 × cores, memory pressure at most 5 %, at
  least 1.5 GB available at the end). A change counts when these numbers say so
  ([docs/vm-test.md](../vm-test.md)).
- Still to do: let pods use the swap (`LimitedSwap`); until then the zram swap is hardly used. The requests of
  AFFiNE, Home Assistant and Plane were checked on 21 December 2026 (see above).

## Alternatives considered

- **A Pi with 16 GB.** Solves it with hardware; rejected for now, the Pi stays.
- **Move heavy services to a second machine.** Possible later; adds a second node to keep alive.
- **Keep everything and tune the rollout only** (more stages, stricter waits). Tried in part: it softens the
  start-up peak, but the steady state stays at the edge.
