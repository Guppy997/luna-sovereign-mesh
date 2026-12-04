# ADR 0004: One runtime: every app runs in the cluster, Docker is removed

- **Status:** accepted
- **Date:** 2026-12-04
- **Related:** [v2.0 plan](../v2-plan.md)

## Context

In v1 the Pi runs two container runtimes. k3s uses containerd for the cluster. Docker runs next to it for the host apps: three PWAs (each with a Tailscale sidecar), Home Assistant, Renovate, and the local builds of `luna-pwa` and `luna-adapter`. A separate script (`pi-autodeploy`) deploys the Docker Compose apps after merges.

That means two ways to deploy, two runtimes in 8 GB of RAM, and a `docker` group whose members are root in practice. It also leaves secrets in plaintext on the host: the sidecars' Tailscale keys, Renovate's GitHub token and the Git credentials used to clone and build the apps.

## Decision

Docker is removed from the Pi. Every app runs in the kubara/k3s cluster and is deployed by Argo CD:

- **The PWAs** become cluster apps with their SQLite data on volumes, reached through `tailscale serve` like every other service.
- **Images of own apps** are built by GitHub Actions in the app repositories, pinned, and pushed to a private GitHub registry. The cluster pulls them with a read-only token from SOPS.
- **Home Assistant** runs in the cluster with host networking, so device discovery in the home network keeps working.
- **Renovate** runs as the GitHub app, not as a container with a token on the Pi.
- **`pi-autodeploy`** is removed; Argo CD covers it.
- **Pi-hole stays on the host**, installed natively as in v1. DNS for the whole house must keep working when the cluster does not; earlier incidents showed how a DNS failure cascades.

## Alternatives considered

- **Keep Docker, only take the AI assistant out of the `docker` group.** Fixes the access problem but keeps two deployment paths, two runtimes and the plaintext secrets.
- **Podman instead of Docker.** Rootless and without a daemon, but still a second runtime and a second deployment path.
- **Pi-hole in the cluster.** One runtime would be stricter, but the house's DNS would depend on the health of a single-node cluster.

## Consequences

- One deployment path for everything: a change is a commit, Argo CD applies it.
- No `docker` group, fewer secrets in plaintext on the host, less RAM in use.
- The same images run after a rebuild, because they come from the registry instead of a local build.
- More work in v2.0: manifests for every PWA, build workflows in the app repositories, and a restore path for SQLite data into volumes.
- Home Assistant with host networking shares the host's network namespace; it is the only app that does.
