#!/usr/bin/env python3
"""Prüft vom Laptop im Heimnetz, welche TCP-Ports des Pi aus dem LAN antworten.

Erwartet sind genau SSH (22) und DNS (53), siehe host/ufw.sh. Jeder andere offene
Port ist ein Fehler (Exit-Code 1), ebenso wenn 22 oder 53 nicht antworten: dann
stimmt die Adresse nicht oder ein Dienst ist ausgefallen, und nichts wurde geprüft.
Gedacht für den VM-Test (Phase 4), nach der Umstellung (Phase 5) und die
wöchentliche Sicherheitsprüfung.

    scripts/check-lan-exposure.py <LAN-Adresse des Pi>

Nur aus dem LAN aussagekräftig: über das Tailnet ist alles erlaubt
(ufw allow in on tailscale0), dort entscheiden die Tailscale-ACLs.
"""
import ipaddress
import socket
import sys
from concurrent.futures import ThreadPoolExecutor

EXPECTED_OPEN = {22, 53}

# Alles, was auf dem Pi lauscht oder lauschen könnte: Dienste, Cluster, Serve-Ports,
# häufige Standardports und Stichproben aus dem NodePort-Bereich.
PORTS = sorted(
    {21, 22, 23, 25, 53, 80, 111, 443, 445, 2379, 2380, 3000, 5000, 5335, 6443,
     8000, 8080, 8081, 8123, 8443, 8472, 9090, 9093, 9100, 10250, 10256,
     30000, 30080, 30443, 31000, 32000, 32767}
    | set(range(10000, 10020))
)
TIMEOUT = 2.0


def is_open(host: str, port: int) -> bool:
    try:
        with socket.create_connection((host, port), timeout=TIMEOUT):
            return True
    except OSError:
        return False


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__.strip().splitlines()[0], file=sys.stderr)
        print(f"Aufruf: {sys.argv[0]} <LAN-Adresse des Pi>", file=sys.stderr)
        return 2
    host = sys.argv[1]
    try:
        addr = ipaddress.ip_address(socket.gethostbyname(host))
    except (OSError, ValueError) as err:
        print(f"{host} nicht auflösbar: {err}", file=sys.stderr)
        return 2
    if addr in ipaddress.ip_network("100.64.0.0/10"):
        print(f"{host} ist eine Tailnet-Adresse ({addr}); bitte die LAN-Adresse nehmen.", file=sys.stderr)
        return 2

    with ThreadPoolExecutor(max_workers=32) as pool:
        results = dict(zip(PORTS, pool.map(lambda p: is_open(host, p), PORTS)))
    open_ports = {p for p, ok in results.items() if ok}

    print(f"{len(PORTS)} Ports geprüft, offen: {', '.join(map(str, sorted(open_ports))) or 'keiner'}")
    unexpected = open_ports - EXPECTED_OPEN
    missing = EXPECTED_OPEN - open_ports
    status = 0
    if missing:
        # Sonst wäre eine falsche oder tote Adresse "grün": dann antwortet gar nichts.
        print(f"FEHLER: erwartet offen, aber zu: {', '.join(map(str, sorted(missing)))} "
              f"(falsche Adresse, Pi aus, oder SSH/Pi-hole ausgefallen)", file=sys.stderr)
        status = 1
    if unexpected:
        print(f"FEHLER: aus dem LAN erreichbar, obwohl nur 22 und 53 erlaubt sind: "
              f"{', '.join(map(str, sorted(unexpected)))}", file=sys.stderr)
        status = 1
    if status:
        return status
    print("ok: aus dem LAN nur SSH und DNS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
