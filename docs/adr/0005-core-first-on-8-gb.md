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

**The node does not protect itself.** The k3s configuration reserves nothing for the system or for k3s, and the
kubelet evicts only below 100 MiB of free memory. The apps request 2.4 GiB in total but may use 8.4 GiB, so the
scheduler packs everything onto the node.

**Swap hits the wrong process.** Pods do not swap (the kubelet's default, `NoSwap`), so the zram swap is only
used by what runs outside of pods: mainly k3s itself. Under pressure the kernel swaps out the control plane
(1.5 GB in the VM), and the API server stalls.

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
- Still to do, each as its own step: protect the node (reserves, eviction threshold, keep k3s out of swap, swap
  for pods) and set requests to measured values.

## Alternatives considered

- **A Pi with 16 GB.** Solves it with hardware; rejected for now, the Pi stays.
- **Move heavy services to a second machine.** Possible later; adds a second node to keep alive.
- **Keep everything and tune the rollout only** (more stages, stricter waits). Tried in part: it softens the
  start-up peak, but the steady state stays at the edge.
