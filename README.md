<div align="center">

# JioSpidown Universal

**Self-hosted multi-router & stock-ISP network dashboard — works on non-rooted routers too.**

One modern UI (`port 9080`) spanning **zero-root stock routers** (via a lightweight Node.js LAN companion), **Linux/Broadcom routers**, and **full OpenWrt firmware** (`JioRouter AX6000` & generic targets). Auto-detects gateway, brand, UPnP IGD, SNMP, mDNS/NBNS/OUI devices, OS icons, Wi-Fi channels, and optional AdBlock/DoT/Data Map telemetry.

[**Explore Live Interactive Demo ↗**](https://marufagul.github.io/jiospidown/) · [**Universal Companion Guide**](#universal-companion) · [**OpenWrt Install**](#install) · [**Supported Routers Matrix**](#supported-routers)

[![Demo](https://img.shields.io/badge/demo-live-0e9f6e?style=flat-square)](https://marufagul.github.io/jiospidown/)
[![Branch](https://img.shields.io/badge/branch-universal-2563eb?style=flat-square)](https://github.com/marufagul/jiospidown/tree/universal)
[![Version](https://img.shields.io/badge/release-v1.0.1-16a34a?style=flat-square)](https://github.com/marufagul/jiospidown/releases/latest)
[![Port](https://img.shields.io/badge/port-9080-7c3aed?style=flat-square)](#install)
[![License](https://img.shields.io/badge/license-Personal%20Non--Commercial-ea580c?style=flat-square)](LICENSE)

<br>

[![JioSpidown Universal Dashboard](docs/screens/hero.png)](https://marufagul.github.io/jiospidown/)

*All screenshots use **Hide sensitive** mode in the top bar (one click blurs IPs, MACs, SSIDs, device names & domains for safe sharing).*

</div>

---

## Choose Your Mode

| Feature | Mode 1: **Zero-Root Companion** (`agent/`) | Mode 2: **Non-OpenWrt Linux** (`tarball`) | Mode 3: **Full OpenWrt** (`main`) |
|---|---|---|---|
| **Router Root / Flashing Needed?** | **None** — works on locked ISP/OEM routers | SSH / shell access (Merlin, Tomato, DD-WRT) | OpenWrt `24.10` / `25.12` (`apk` / `opkg`) |
| **Runs On** | Windows, Linux, Raspberry Pi, macOS, Termux, Docker | Router `/opt/jiospidown` | Router native (`JioRouter AX6000` & any target) |
| **Gateway, Ping & Brand Detection** | Yes (auto HTTP/UPnP/SNMP/OUI fingerprint) | Yes (`/proc`, `nvram`, `ip`) | Yes (`ubus`, board_name, target) |
| **LAN Devices, Vendor, OS & Icons** | Yes (`/24` sweep, ARP, mDNS, SSDP, NBNS, 58k `oui.gz`, WoL) | Yes (`ip neigh` / ARP + DHCP + `oui.gz`, WoL) | Yes (FDB switch ports, leases, hostapd, mDNS, 58k `oui.gz`, WoL) |
| **WAN Live Mbps, CGNAT & Link Status** | UPnP IGD / SNMP / LuCI / MikroTik / ASUS + CGNAT `nat4` | `/proc/net/dev` + `ifconfig` | `net_ubus`, VLAN `1015`, `464XLAT`, IPv6-PD, WED |
| **Wi-Fi Signal & Neighbor Channels** | Host Wi-Fi adapter (`netsh` / `iw` / `airport`) | `wl` (Broadcom) or `iw` | Dual-band `hostapd` (MIMO, airtime, retries, channel switch) |
| **Apps, Domains, AdBlock & Data Map** | Optional `--dns` (`:53`) + `geo-update` | `dnsmasq` / AdGuard log parser | Native `dnsmasq` / AdGuard + Stubby DoT + `geo.bin` |
| **Router Metrics (`/metrics`)** | Live `1s` host CPU/load/memory/interfaces & JSON/CSV export | `/proc` CPU/mem/load + interfaces + JSON/CSV | Full stacked CPU, ZRAM/slab, thermals, `fw4` offload, UBI wear & PIDs |
| **VPN & Policy Routing (`/vpn`)** | Companion read-only host VPN interface visibility (`wg`/`tun`/`tailscale`) | Kernel `ip rule` / `wg` / `tailscale` status | Per-device `nftables` PBR, WireGuard / **AmneziaWG** / **OpenVPN** imports (`Route All OFF`), Strict Kill Switch + IPv4-only v6 drop, DoT/DoQ 853 guard & **6-vector Leak Self-Test** |
| **Edge Shield, DDNS & Uplinks (`Settings`)** | Clean companion fallback (`Requires router root`) | Safe read-only status & CGNAT detection | Instant-apply **CVE-2026-139281** IPv6 frag guard, WAN ICMPv4/v6 toggles, `dnsguard` watchdog, stale v6 sweep, PPPoE `PADT`, `mwan3`/TS mark audit, `sysupgrade.conf` keep-list, active-only **DDNS + CGNAT gate**, custom WAN labels, opt-in 2-hop ONT finder & USB tether MAC pin |
| **Mesh & Satellites (`/mesh`)** | Companion read-only gateway summary | Wired APs & ping monitor | `802.11s` peers + `mpath`, `LLDP`, `relayd` unrelaying, `802.11k/v/r` parity audit & channel overlap advisor |
| **Topology Lenses & USB NAS / DLNA** | Interactive lenses, zoom & search highlight | Interactive lenses + mounted USB drives | Satellite AP backhaul badges, USB 2.0/3.0 + `SMART` health, SMB clients, MiniDLNA counts & rescan |
| **Verified Auto-Update & CSV Exports** | Companion `git pull` notice + formula-safe CSV exports | SHA-256 verified release checker + CSV exports | Header pill, strict 64-hex SHA-256 + optional `usign`, dual-buffer rollback guard, `/live` VPN/proto filters |
| **Blocks, `.pcap`, Speedtest & Zapret DPI** | Read-only (no router root) | `iptables` (if available) | Full `nftables` block, `tcpdump`, Ookla speedtest & `zapret` DPI bypass |

---

## <a id="supported-routers"></a>Supported Routers & Auto-Detection

The **`universal`** branch automatically identifies and adapts to **14 router families** out of the box without hard-coding models:

| Router Brand / Firmware | Auto-Detected Via | Live Telemetry Source (No Flashing Required) |
|---|---|---|
| **Reliance Jio Home Gateway / JioFiber / AirFiber** | HTTP fingerprint, OUI, UPnP | LAN devices, latency, read-only HTTP probe, UPnP IGD, or full native OpenWrt on **JIDU6101 / JIDU6J01 / JIDU6401** ([jio-airfiber-openwrt-5g-wan](https://github.com/marufagul/jio-airfiber-openwrt-5g-wan)) |
| **ASUS / Asuswrt-Merlin** | HTTP `<title>` / UPnP / OUI | Built-in `login.cgi` + `appGet.cgi` HTTP adapter (`--router-user` / `--router-pass`) or native Broadcom `wl` probe on Merlin |
| **MikroTik RouterOS** | HTTP WebFig / OUI / SNMP | Built-in `/rest/system/resource` & `/rest/ip/arp` REST adapter (`--router-user`) + SNMP v1/v2c |
| **OpenWrt / GL.iNet (LuCI)** | `/cgi-bin/luci` fingerprint | Built-in `ubus` HTTP RPC adapter (`--router-user root --router-pass ...`) — or native `apk` / `opkg` install |
| **TP-Link (Archer / Deco / Mercusys)** | HTTP / UPnP / OUI | UPnP IGD WAN throughput + public IP + SSDP/mDNS/ARP discovery + SNMP |
| **Airtel Xstream / Nokia ONT (`G-2425`, `G-140W`)** | HTTP / UPnP / OUI | LAN sweep, gateway ping, UPnP IGD (when enabled on ONT), optional `--dns` app/adblock gateway |
| **Huawei (`EchoLife` / `OptiXstar`), ZTE (`ZXHN`), Sercomm** | HTTP / UPnP / OUI | Auto brand detection, LAN discovery, SNMP / UPnP IGD, optional `--dns` |
| **Ubiquiti, NETGEAR, D-Link, Tenda, AVM FRITZ!Box** | HTTP / UPnP / SNMP / OUI | Auto brand detection, UPnP IGD / SNMP WAN counters, LAN discovery |
| **FreshTomato / DD-WRT / Generic Linux Routers** | `wl` / `nvram` / `/proc` | Standalone bundle (`/opt/jiospidown`) with `wifi_wl.lua`, multi-path DHCP leases & `system_proc.lua` |

---

## <a id="universal-companion"></a>Quick Start — Zero-Root Companion (`agent/`)

Run JioSpidown on any laptop, desktop, Raspberry Pi, HomeLab server, Android phone (Termux), or Docker host on the same Wi-Fi/LAN as your router — **zero `npm install`, zero dependencies, Node.js 20+ only**:

```sh
git clone -b universal https://github.com/marufagul/jiospidown.git
cd jiospidown
node agent/index.mjs
```

Open **`http://127.0.0.1:9080/`** in your browser (or `http://<your-lan-ip>:9080/` from any phone on Wi-Fi).

### Platform Launchers

- **Windows (PowerShell or Double-Click):**
  ```powershell
  powershell -ExecutionPolicy Bypass -File agent\jiospidown.ps1 -OpenBrowser
  ```
  Or double-click [`agent/jiospidown.bat`](agent/jiospidown.bat).
- **Linux / macOS / Raspberry Pi / Android Termux (`pkg install nodejs`):**
  ```sh
  ./agent/run.sh
  ```
- **Docker (Host Network for SSDP / mDNS / ARP):**
  ```sh
  docker compose -f agent/docker-compose.yml up -d
  ```
- **One-Shot JSON Self-Check:**
  ```sh
  node agent/index.mjs --once
  ```

### Connect Optional Router Credentials (Zero SSH)

Give JioSpidown read-only access to your router's built-in web API or SNMP counters for live CPU, memory, router ARP table, and WAN Mbps:

```sh
# OpenWrt LuCI / GL.iNet / MikroTik / ASUS stock routers
node agent/index.mjs --router-user admin --router-pass "your-router-password"

# Routers with SNMP v1/v2c enabled (TP-Link, MikroTik, ASUS, etc.)
node agent/index.mjs --snmp-community public
```

### Unlock Apps, Domains, Ad Blocker & Data Map Without Rooting

1. Download and SHA-256 verify the offline IP geolocation + ASN table (`geo.bin`):
   ```sh
   node agent/index.mjs geo-update
   ```
2. Start the companion with its built-in **UDP/TCP DNS + Encrypted DoT resolver**:
   ```sh
   # Windows: run inside an Administrator terminal
   # Linux/macOS: run as root once, or grant cap_net_bind_service: sudo setcap cap_net_bind_service=+ep "$(command -v node)"
   node agent/index.mjs --dns
   ```
3. Point your stock router's **DHCP Primary DNS** (or a single phone/PC) to this computer's LAN IP:
   - Unlocks live **Top Apps (`144+` signatures)**, per-device **domains & `/flows` feed**, **StevenBlack Ad Blocker** + allowlist, interactive **Encrypted DoT upstream presets (`Cloudflare` / `Quad9` / `AdGuard`)** in **Settings**, and **Where Your Data Goes** country/ASN arcs!

---

## <a id="install"></a>OpenWrt & Linux Router Install (`router/`)

If your router runs **OpenWrt `24.10` / `25.12`** (including JioRouter AX6000 `JIDU6101` / `JIDU6J01` / `JIDU6401`):

```sh
wget -qO- https://raw.githubusercontent.com/marufagul/jiospidown/dist/install.sh | sh
```

Then open **`http://192.168.1.1:9080/`** (`#9080` never conflicts with LuCI on `:80`/`:443`). On **Settings -> Sign-in**, sign in with your OpenWrt router login (`root` + router password) or set a standalone dashboard password anytime.

Options (`... | sh -s -- <option>`): `--no-luci`, `--to root@192.168.1.1` (push from laptop), `--version 1.0.1`, `--uninstall`.

> *First install leaves `1 MB` free flash and dry-runs `apk`/`opkg` before changing anything; network, firewall, and Wi-Fi never restart automatically.*

---

## <a id="standalone-install"></a>Standalone / Non-OpenWrt Linux Bundle

For Broadcom **Asuswrt-Merlin**, **FreshTomato**, **DD-WRT**, Entware, or older Linux routers with Lua 5.1+ where `apk`/`opkg` is absent:

```sh
curl -fsSL https://raw.githubusercontent.com/marufagul/jiospidown/dist/install.sh | JIOSPIDOWN_KIND=generic sh
```

- Installs cleanly into `/opt/jiospidown` (`JIOSPIDOWN_DIR` to customize) with `probes/wifi_wl.lua` (`wl`), `/etc/os-release` & `nvram` fallback detection, `ip -4 addr` WAN detection, and multi-path `dnsmasq.leases` auto-discovery (`/tmp/dhcp.leases`, `/var/lib/misc/dnsmasq.leases`, `/tmp/dnsmasq.leases`, etc.).
- Manages start/stop/status with `/opt/jiospidown/start.sh` & `/opt/jiospidown/stop.sh`.

---

## Key Highlights & Screenshots

<table>
  <tr>
    <td width="50%">
      <strong>Where Your Data Goes (Global Map)</strong><br>
      <a href="docs/screens/map.png"><img src="docs/screens/map.png" alt="Data map"></a><br>
      <sub>Offline geolocation via <code>geo.bin</code> tracing traffic arcs, India vs. abroad split, carrier ASNs & RTT server placement.</sub>
    </td>
    <td width="50%">
      <strong>Room-by-Room Wi-Fi Coverage</strong><br>
      <a href="docs/screens/coverage.png"><img src="docs/screens/coverage.png" alt="Wi-Fi coverage"></a><br>
      <sub>Walk-test rooms logging 10 one-second RSSI samples on 5 GHz & 2.4 GHz with before-vs-after deltas & printable report.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <strong>Devices, Brands & OS Detection</strong><br>
      <a href="docs/screens/devices.png"><img src="docs/screens/devices.png" alt="Devices"></a><br>
      <sub>Instant 58k IEEE <code>oui.gz</code> + mDNS + SSDP + NBNS fingerprinting, custom OS/device icons &amp; Wake-on-LAN.</sub>
    </td>
    <td width="50%">
      <strong>Wi-Fi Channel & Congestion Map</strong><br>
      <a href="docs/images/channels.png"><img src="docs/images/channels.png" alt="Wi-Fi channels"></a><br>
      <sub>2.4 GHz & 5 GHz neighbor BSSID occupancy (Windows <code>netsh</code>, Linux <code>iw</code>, macOS <code>airport</code>, OpenWrt <code>iwinfo</code>).</sub>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <strong>Router Metrics &amp; Subsystem Telemetry (<code>/metrics</code>)</strong><br>
      <a href="docs/screens/metrics.png"><img src="docs/screens/metrics.png" alt="Router metrics"></a><br>
      <sub>Live 1s synchronized stacked CPU &amp; Memory ceiling charts across <code>3m</code> / <code>1h</code> / <code>24h</code>, ZRAM, thermals, <code>fw4</code> offload, UBI wear &amp; PIDs.</sub>
    </td>
    <td width="50%">
      <strong>VPN &amp; Leak Self-Test (<code>/vpn</code>)</strong><br>
      <a href="docs/screens/vpn.png"><img src="docs/screens/vpn.png" alt="VPN leak self-test"></a><br>
      <sub>6-vector Leak &amp; Kill-Switch Self-Test, DoT/DoQ 853 guard, boot DNS guard, <code>.conf</code> importer &amp; split-tunneling.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <strong>Mesh &amp; Satellites (<code>/mesh</code>)</strong><br>
      <a href="docs/screens/mesh.png"><img src="docs/screens/mesh.png" alt="Mesh and satellites"></a><br>
      <sub>Wired 2.5G APs, <code>802.11s</code> peers/mpath, LLDP, <code>802.11k/v/r</code> parity audit &amp; channel overlap advisor.</sub>
    </td>
    <td width="50%">
      <strong>Interactive Topology (<code>/topology</code>)</strong><br>
      <a href="docs/screens/topology.png"><img src="docs/screens/topology.png" alt="Interactive topology"></a><br>
      <sub><code>Traffic</code> / <code>Signal</code> / <code>Channels</code> / <code>Backhaul</code> lenses, zoom, search highlight, APs &amp; USB NAS hub.</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" colspan="2">
      <strong>Settings, USB NAS/DLNA &amp; Updates</strong><br>
      <a href="docs/images/settings.png"><img src="docs/images/settings.png" alt="Settings"></a><br>
      <sub>USB 3.0 <code>SMART</code> &amp; MiniDLNA quick panel, SHA-256 verified updates, Ookla speedtest &amp; Zapret DPI bypass.</sub>
    </td>
  </tr>
</table>

<details>
<summary><strong>More screenshots: Insights, Radios, Topology, Live Connections, Logs & Settings</strong></summary>

| | |
|---|---|
| **30-Day Insights**<br>[![Insights](docs/images/insights.png)](docs/images/insights.png) | **Wi-Fi Radios & MIMO / Airtime**<br>[![Radios](docs/images/radios.png)](docs/images/radios.png) |
| **Home Network Topology**<br>[![Topology](docs/images/topology.png)](docs/images/topology.png) | **Live Connection Feed (`/flows`)**<br>[![Live](docs/images/live.png)](docs/images/live.png) |
| **30-Day Device & Router Logs**<br>[![Logs](docs/images/logs.png)](docs/images/logs.png) | **Settings, Ad Blocker & DoT**<br>[![Settings](docs/images/settings.png)](docs/images/settings.png) |

</details>

---

## <a id="privacy"></a>Privacy, Storage & Telemetry

- **100% Local-First:** All state, room tests, device labels, DNS logs, and daily usage stay strictly on your own router or companion machine (`~/.jiospidown/`). **Zero analytics, zero telemetry, zero phone-home.**
- **One-Click Redaction:** Click **Hide sensitive** in the header anytime before capturing screenshots — all IPs, MAC addresses, SSIDs, device hostnames, and visited domains blur immediately in-browser.
- **No Unwanted Internet Exposure:** Both the companion server (`agent/server.mjs`) and OpenWrt `httpd` are LAN-local by default with optional scrypt password authentication (`Settings → Sign-in`). Never forward port `9080` directly to WAN — see [docs/remote-access.md](docs/remote-access.md) for Tailscale or Cloudflare Access setup.
- **Storage & RAM:** OpenWrt native daemon uses ~4 MB RAM (`ubus`/`iw`/`sqlite3`); Universal Node.js companion uses ~45–65 MB RSS host RAM and <10 MB JSON history.

---

## Documentation & Development

- [agent/README.md](agent/README.md) — Universal Zero-Root Companion flags, DNS `:53` unlock, Docker, and Termux guide
- [docs/architecture.md](docs/architecture.md) — Companion + router-native dataflow architecture
- [docs/features.md](docs/features.md) — Full page-by-page feature tour and router requirements matrix
- [docs/hardware.md](docs/hardware.md) — Tested OpenWrt router matrix (`dev/gen-hardware.lua`)
- [docs/profiles.md](docs/profiles.md) — Router profiles & stock brand adapters
- [docs/remote-access.md](docs/remote-access.md) — Tailscale & Cloudflare Tunnel + Access setup
- [docs/cloud-sync.md](docs/cloud-sync.md) — Optional Turso libSQL, HMAC webhooks & Prometheus `/metrics`
- [docs/schema.md](docs/schema.md) — `state.v2` & `channels.v1` JSON contract

### Verify Locally

```sh
node agent/test.mjs              # Universal companion probes, adapters, DNS & schema tests
node dev/test-ui.mjs             # Browser JS modules (call, kit redaction, model)
python3 dev/check-schema.py      # Validate state.v2 & channels.v1 JSON schemas
python3 dev/contract_test.py     # API / schema contract suite
sh dev/check-names.sh            # Core code hygiene & credential guard
lua tests/run.lua                # Full Lua unit & replay fixture suite (OpenWrt container)
```

---

## Credits & License

**Author & Maintainer:** [marufagul](https://github.com/marufagul)

**Contributors & Acknowledgments:** Based on [lookout](https://github.com/TheRohit/lookout) by **[TheRohit](https://github.com/TheRohit)**. Full credits to **TheRohit**, **marufagul**, and **Google Gemini** in [CREDITS.md](CREDITS.md).

> [!WARNING]
> **Copyright &copy; 2026 marufagul.** Strictly for **personal, non-commercial use**. Creating, publishing, or monetizing video content based on this repository is prohibited without prior written permission — see **[LICENSE](LICENSE)** for full terms.
