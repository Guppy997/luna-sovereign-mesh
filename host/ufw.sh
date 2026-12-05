#!/usr/bin/env bash
# UFW-Regeln des Pi. Idempotent: ufw überspringt Regeln, die es schon gibt. Die
# Allow-Regeln für SSH kommen vor `ufw enable`, damit eine laufende SSH-Sitzung nicht
# abreißt.
#
# Aus dem LAN sind nur SSH und DNS offen, alles andere nur über das Tailnet.
#
# v2.0 ohne Docker: Docker hat UFW mit eigenen iptables-Regeln umgangen, das fällt weg.
# Pods mit hostNetwork (Node-Exporter, später Home Assistant auf 8123) landen in der
# INPUT-Kette und damit unter "default deny"; gemessen am 5. Dezember 2026: aus dem LAN
# antworten nur 22 und 53, auch 9100 (Node-Exporter, hostNetwork) ist zu. Prüfen mit
# scripts/check-lan-exposure.py vom Laptop im LAN.
#
# Ein einzelnes Gerät im LAN braucht doch einen Port (z. B. 8123 für Home Assistant)?
# Dann gezielt nur für dieses Gerät, nicht für das ganze LAN:
#   ufw allow from <ip-des-geräts> to any port 8123 proto tcp comment 'HA <gerät>'
set -Eeuo pipefail

# shellcheck source-path=SCRIPTDIR source=../config/site.env
. "$(dirname "$(readlink -f "$0")")/../config/site.env"
LAN="$SITE_LAN"
TAILNET=100.64.0.0/10

ufw default deny incoming
ufw default allow outgoing
ufw default deny routed

# Das Tailnet-Interface ist als Ganzes erlaubt. Die Port-Regeln für $TAILNET darunter
# dokumentieren nur, was gebraucht wird; was ein Gerät erreichen darf, entscheiden die
# Tailscale-ACLs (siehe docs/security.md).
ufw allow in on tailscale0
ufw allow from "$LAN" to any port 22 comment 'SSH lokal'
ufw allow from "$TAILNET" to any port 22 comment 'SSH Tailscale'
ufw allow from "$LAN" to any port 53 comment 'DNS Pi-hole'
ufw allow from "$TAILNET" to any port 8081 comment 'Pi-hole Admin Tailscale'
ufw allow from "$TAILNET" to any port 80 comment 'Traefik HTTP Tailscale'
ufw allow from "$TAILNET" to any port 443 comment 'Traefik HTTPS Tailscale'
ufw allow from "$TAILNET" to any port 6443 comment 'k3s API Tailscale'

# Cluster-interner Verkehr (Pods, Flannel) und Loopback
ufw allow in on cni0
ufw allow in on flannel.1
ufw allow in on lo

ufw --force enable
