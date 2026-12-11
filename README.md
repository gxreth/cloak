# Cloak

A free, fail-closed privacy tunnel for macOS. It stacks well-audited tools
(WireGuard, Tor and the macOS `pf` firewall) so traffic only leaves the way you chose.
If anything breaks, traffic is **blocked, never leaked**.

```
VPN:      you ─► WireGuard (Proton Free) ─► site
ghost:    you ─► WireGuard ─► Tor (3 relays, exit country of your choice) ─► site
          everything else ─► ✘ dropped by the firewall
```

It comes as a Mac app (**Cloak.app**, in `Cloak.dmg`) and a command-line engine
(`cloak`). The app only drives the engine, so both always agree.

## Install

1. `brew install wireguard-tools tor` (free components).
2. Open `Cloak.dmg`, drag **Cloak** to Applications, open it with **right-click → Open**
   (it is not signed by Apple, so macOS asks once).
3. Click **Install engine** / **Update engine** and enter your Mac password.
4. Click **Import** and pick your WireGuard `.conf` files.

Command line only: `./install.sh` (add `--skip-brew` if the tools are already installed).

## Get free VPN locations

**Proton VPN Free**: account.protonvpn.com → Downloads → WireGuard configuration →
platform macOS → pick a free server (NL, US, JP, RO, PL, CA, MX, NO, SG...) → Create.
Download several: cloak picks the fastest working one and fails over to the next.

**Tor** gives you about 50 more exit countries for free, no account needed.

## Locations and switching

| What | Command |
|---|---|
| List every location with its speed | `cloak locations` |
| Connect (fastest known server) | `sudo cloak up` |
| A specific server | `sudo cloak up nl-free-43` |
| The fastest server in a country | `sudo cloak up us` |
| Ghost mode, any exit | `sudo cloak ghost on` |
| Ghost mode, exit in Germany | `sudo cloak ghost on de` |
| Change the Tor exit country | `sudo cloak exit se` / `sudo cloak exit any` |
| Where do sites think I am? | `cloak where` |
| Disconnect but stay blocked | `sudo cloak down` |
| Back to normal internet | `sudo cloak off` |

Switching is safe: the kill switch is re-armed for the new server *before* the old
tunnel is removed. A server that accepts the connection but passes no traffic is
detected, marked `dead`, and the next server in that country is tried.

## Speed ratings

`sudo cloak speedtest vpn` and `sudo cloak speedtest tor` measure every location and mark
it **fast / ok / slow / dead**, relative to your own connection without the VPN
(so a slow home line doesn't make everything "slow").

## Protection layers

| Layer | What it stops |
|---|---|
| Kill switch (pf) | any packet outside the tunnel; armed before connecting |
| IPv6 off while protected | IPv6 leaks, including system services that skip pf (restored on `off`) |
| DNS lock | lookups only through the tunnel (or Tor); your own DNS restored on `off` |
| Network reset on first connect | connections opened *before* cloak (Safari/iCloud QUIC) that would otherwise survive the kill switch |
| Ghost mode | Tor on top of the VPN; only the Tor process may use the network |
| Scrub | your Mac's name, MAC address, ping/port-scan answers on the local network |
| Lockdown | no internet from boot until the VPN is up |
| Panic | cuts everything immediately |
| Config sanitizing | strips `PostUp`-style commands so a config can't run code as root |
| Time zone match (opt-in) | `sudo cloak tz match`: your clock follows the exit country |

## Checking it

| Command | What it does |
|---|---|
| `cloak test` | IP, DNS, IPv6 and Tor leak test |
| `sudo cloak audit 60` | watches the real network card for 60 s; any packet outside the tunnel is shown |
| `sudo cloak flows` | live connections still on the real network card |
| `sudo cloak resetnet` | restart Wi-Fi so every app must reconnect through the tunnel |
| `sudo cloak watchdog reconnect` | reconnect automatically if the tunnel dies |

## What websites see (tested on whoer.net / whoer.com)

- IP and country: the VPN's (or the Tor exit's). No DNS leak, no WebRTC leak, no IPv6.
- **Time zone**: your Mac's real zone, unless you run `sudo cloak tz match`.
- **"VPN / data centre IP"**: free VPN servers and Tor exits are known addresses. Sites
  can tell you use a VPN or Tor, but not who you are. Some sites (Cloudflare-protected
  ones such as whatismyip.com) show a bot check on these addresses.

## Honest limits

- **Your browser identifies you more than your IP does.** Logins, cookies and fingerprinting
  (screen, fonts, GPU) defeat any VPN. Use **Tor Browser** for real anonymity.
- **The VPN provider can see where you connect** (not inside HTTPS). Ghost mode removes
  that trust: the VPN sees only encrypted Tor traffic.
- **Ghost mode is TCP only**: video calls, some games and QUIC are blocked, not leaked.
- **Newer Macs refuse manual MAC changes**: use Wi-Fi settings → Private Wi-Fi address → Rotating.
- **Not security-audited.** WireGuard, Tor and pf are; cloak wires them together in bash you can read.

**If your internet ever stops working: open Cloak and click Turn off, or run `sudo cloak off`.**

## Files

| Path | What |
|---|---|
| `/usr/local/bin/cloak` | the engine |
| `/etc/cloak/*.conf` | your WireGuard configs (root-only) |
| `/etc/cloak/settings`, `speeds`, `tor-exits` | settings, speed results, Tor country list |
| `/etc/cloak/dns.saved`, `ipv6.saved`, `tz.saved` | your own settings, put back by `cloak off` |
| `/var/run/cloak/` | live state and the generated `pf.conf` |
| `/var/log/cloak-tor.log` | Tor log |

## Ideas borrowed from

- Alexandrshy/wireguard-killswitch, badeax/MacOS-Wireguard-VPN-Killswitch, vpn-kill-switch/killswitch: pf kill switch patterns
- sunknudsen/privacy-guides, term7/SpoofMAC, 0xhsn/macbonk: hostname, MAC and stealth hardening
- Mullvad's app: fail-closed design and leak checks
