# Wall Panel

An old Galaxy Tab A7 (SM-T505, Android 12, last security patch 2024-06) hangs on the wall as a dashboard
and Home Assistant remote. It runs FreeKiosk as Device Owner and is treated as **untrusted**: it sits in
the router's guest Wi-Fi and reaches the Pi only through the tailnet as `tag:wallpanel`.

## What it can reach

| Service | Target | Path |
|---|---|---|
| Homepage | `raspberrypi-1:10012` | `homepage-wallpanel` Service, pinned ClusterIP `10.43.100.12` |
| Home Assistant | `raspberrypi-1:10010` | host port 8123 |
| Pi-hole | `raspberrypi-1:10002` | host port 8081 |
| Beszel | `raspberrypi-1:10013` | `beszel` Service, pinned ClusterIP `10.43.73.18` |
| ntfy | `raspberrypi-1:10003` | `ntfy` Service, pinned ClusterIP |
| Lern-PWA, Fitness-PWA | `lern-pwa:443`, `fitness-pwa:443` | their Tailscale sidecars |

Nothing else, and nothing can reach the tablet: no ACL rule has it as a destination.

## Why the panel never gets a Traefik port

The Traefik ports (10001, 10005 to 10009) pick the backend with `HeaderRegexp(X-Forwarded-Host, ...)`.
`tailscale serve` overwrites a client-supplied `X-Forwarded-Host`, but builds it from the client's
`Host` header. A client that may reach *one* Traefik port can therefore reach *all* Traefik services:

```bash
H=raspberrypi-1.tailddc8f7.ts.net
curl -s https://$H:10008/ -H "Host: $H:10007" | grep -o '<title>[^<]*'
# <title>AFFiNE, although :10008 is Beszel
```

Tailscale ACLs filter by port, not by path or header. Every service the panel needs gets its own
`tailscale serve` port that points straight at a pinned ClusterIP or host port, never at Traefik.
For personal devices this does not matter, as they may reach every port anyway.

## Tailscale policy

```jsonc
"hosts": {
	"lern-pwa":    "<tailnet address>",
	"fitness-pwa": "<tailnet address>",
	"ausrichtung": "<tailnet address>",
	"pocket-id":   "<tailnet address>",
},
"tagOwners": {
	"tag:wallpanel": ["autogroup:admin"],
},
"acls": [
	{
		"action": "accept",
		"src":    ["tag:wallpanel"],
		"dst":    ["tag:pi:10012,10010,10002,10013,10003", "lern-pwa:443", "fitness-pwa:443"],
	},
],
"tests": [
	{
		"src":    "tag:wallpanel",
		"accept": ["tag:pi:10012", "tag:pi:10013", "lern-pwa:443"],
		"deny":   ["tag:pi:10001", "tag:pi:10006", "tag:pi:22", "tag:pi:8123", "ausrichtung:443", "pocket-id:443"],
	},
],
```

Tagged devices do not expire, so the panel keeps its key. The Pi is tagged as well
(`tag:pi`, [disaster-recovery.md](disaster-recovery.md#tailscale-oauth-client-for-the-pi-once)), so
neither expires. The policy names the Pi only by its tag, never by address: its tailnet address changes
with every rebuild. The sidecars keep theirs as long as their `<app>-ts-state` volume exists; if one is
registered anew, put its new address (`tailscale status`) into `hosts`. Tailscale runs the `tests` on
every save and refuses a policy that fails one.

## Secrets on the panel

- **Homepage `href`s reach every browser**, the panel included. They must never carry a token; the
  OpenClaw token was removed for this reason (#26).
- **Widget credentials stay server-side.** Homepage calls the APIs itself and sends only the results.
- The Pi-hole widget reads an app password from the Secret `pihole-homepage-key` (namespace
  `homepage`), SOPS-encrypted in `clusters/dev/secrets/homepage-pihole-homepage-key.yaml`
  ([secrets.md](secrets.md)). The bootstrap applies it; after a change, as root in the clone on the Pi:

```bash
sops -d clusters/dev/secrets/homepage-pihole-homepage-key.yaml | k3s kubectl apply -f -
k3s kubectl -n homepage rollout restart deploy/homepage
```

  The env var is `optional`, so Homepage starts without it.

## Tablet hardening

- Preinstalled apps disabled with `pm disable-user --user 0` (Galaxy Store, Bixby, Quick Share, Smart View,
  Edge panels, Google and partner apps, Chrome, camera app). Reversible with `pm enable`.
- Android System WebView updated through the Play Store before the Device Owner was set; FreeKiosk
  renders the pages with it.
- FreeKiosk as Device Owner (`dpm set-device-owner com.freekiosk/.DeviceAdminReceiver`), REST API and
  MQTT off, URL filter in whitelist mode for the tailnet hostnames above.
- Tailscale and FreeKiosk exempt from Doze (`dumpsys deviceidle whitelist +<package>`).
- USB debugging and developer options off once the setup is done.

## Provisioning

The scripts in [scripts/wallpanel/](../scripts/wallpanel/) set up the tablet over USB with `adb`. The order matters:

1. Turn on developer options and USB debugging, connect the tablet and tick **Always allow from this
   computer**. Lock Mode blocks this prompt later on.
2. `scripts/wallpanel/disable-packages.sh` disables every app in `disabled-packages.txt`;
   `enable-all.sh` undoes it.
3. Sign in to the Play Store with a dedicated account, update Android System WebView and install
   Tailscale.
4. Join the tailnet and tag the device `tag:wallpanel`. The Tailscale login opens a browser, so Chrome
   has to be enabled for this step (`pm enable com.android.chrome`), then wiped with `pm clear` and
   disabled again.
5. Remove the Play Store account: `dpm set-device-owner` refuses while any account exists.
6. Install the FreeKiosk APK from its GitHub release, check its SHA-256 against the release, and run
   `adb shell dpm set-device-owner com.freekiosk/.DeviceAdminReceiver` before opening the app.
7. `adb shell dumpsys deviceidle whitelist +com.tailscale.ipn`, and the same for `com.freekiosk`.
8. Set the PIN and start URL in FreeKiosk, then run `scripts/wallpanel/freekiosk-apply.sh`. It asks for
   the PIN and turns on Lock Mode, the in-page back button, start on boot and the URL whitelist.

Pitfalls:

- `adb shell` reads stdin, so inside a `while read` loop it swallows the rest of the list. The scripts
  pass `< /dev/null`.
- Android's toybox `nc` has no `-z`. Port test from the tablet: `printf x | nc -w 4 -q 1 <ip> <port>`.
  A timeout means the policy drops the packet; "connection refused" means it passed and nothing listens.
- With Lock Mode on, `adb shell dumpsys activity activities | grep mLockTaskModeState` shows `LOCKED`.

## Known trade-offs

- **Home Assistant has no per-entity permissions.** The panel's non-admin user can still switch every
  entity, including `switch.ki_server` (Jarvis on/off).
- **Pi-hole has no read-only role.** Logged in on the panel means full Pi-hole admin.
- **ntfy has no authentication** here, so the panel can publish as well as read.
- Android's `com.android.proxyhandler` listens on a TCP port on all interfaces. Client isolation in
  the guest Wi-Fi must stay on.
