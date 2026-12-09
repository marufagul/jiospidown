<pre align="center">
     ___       _____       _     __
    / (_)___  / ___/____  (_)___/ /___ _      ______
   / / / __ \ \__ \/ __ \/ / __  / __ \ | /| / / __ \
  / / / /_/ /___/ / /_/ / / /_/ / /_/ / |/ |/ / / / /
/_/_/\____//____/ .___/_/\__,_/\____/|__/|__/_/ /_/
               /_/
</pre>

<p align="center"><b>Real-time router telemetry &amp; Wi-Fi diagnostic dashboard built natively for OpenWrt &amp; Jio Fiber routers.</b><br>
Live per-device bandwidth, Wi-Fi 6 MIMO/airtime health, on-demand channel scanning, encrypted DoT switching, USB NAS/service visibility, and 30 days of local history.<br>
Runs directly on your router at port <code>9080</code> — zero extra hardware, zero telemetry.</p>

<p align="center">
  <a href="https://marufagul.github.io/jiospidown/"><strong>🚀 Try Live Interactive Demo</strong></a> &nbsp;·&nbsp;
  <a href="#installation"><strong>📦 Install</strong></a> &nbsp;·&nbsp;
  <a href="https://github.com/marufagul/jiospidown/releases/latest"><strong>⬇️ Latest Release</strong></a> &nbsp;·&nbsp;
  <a href="docs/features.md"><strong>📸 Screenshots</strong></a>
</p>

<p align="center">
  <a href="https://marufagul.github.io/jiospidown/"><img src="docs/screens/hero.png" alt="JioSpidown live router dashboard in redacted mode"></a>
</p>

> [!NOTE]
> **Branch `universal` — Zero-Root & Multi-Router Support:**
> Works both **without router root** on stock ISP/retail routers (`Reliance Jio`, `Airtel/Nokia`, `TP-Link`, `ASUS`, `Huawei`, `ZTE`, `MikroTik`, `NETGEAR`, `D-Link`, `OpenWrt LuCI`, etc.) via the zero-dependency Node.js companion ([`agent/README.md`](agent/README.md)) **AND directly on routers** running **OpenWrt**, **Asuswrt-Merlin**, **FreshTomato**, **Padavan**, or **DD-WRT** (`router/`).

---

## Highlights

- **Jio WAN & Hardware Offload Telemetry**: Tracks dual-stack IPv6 PD, `464XLAT` (`clat`), PPPoE/VLAN links (`wan.1015`), and `fw4` / MediaTek WED hardware flow offloading alongside `nlbwmon` counters.
- **Device Intelligence & App Signatures**: Identifies connected Wi-Fi/wired hosts via `hostapd`, bridge FDB, DHCP/ARP, and mDNS (`AirPlay`, `Cast`, `HomeKit`, `ESPHome`, `Matter`, `SMB`, `SSH`), recognizes **144 apps & services** (streaming, AI assistants, UPI/banking, gaming, VPNs), and includes a **Rename + Custom Device Type/Icon Picker** (`Phone`, `Set-top box`, `Smart TV`, `Camera`, `Printer`, `Console`, etc.).
- **Wi-Fi 4/5/6/7 Health, Airtime & Live Channel Scanner**: Displays per-client **MIMO streams** (`1×1` / `2×2`), **Wi-Fi generation**, live **airtime share %**, retry histograms, on-demand **Scan nearby Wi-Fi** channel surveys, DFS radar history, and a room-by-room coverage walkthrough with **Before/After dBm comparison** & **Report Export**.
- **Privacy-First DNS & Ad Blocker**: Switch `stubby` DNS-over-TLS presets (`Cloudflare`, `Quad9`, `AdGuard Public`, or custom DoT) directly from Settings, toggle built-in `dnsmasq` ad blocking (`StevenBlack Unified` with atomic inode-safe host updates), and manage allowed domains.
- **USB Storage & Local Homelab Visibility**: Surfaces mounted `/mnt/sd*` storage, flash-saving USB history database mode, `samba4`/`ksmbd`, `minidlna` (`:8200`), SIP voice (`hgw-voice`), USB print servers (`:9100`), and WireGuard/tun interfaces.
- **History, Global Data Map & Actions**: `1H` to `30D` traffic charts, 30-day behavioral Insights, offline DB-IP/iptoasn country & latency globe, instant `nftables` device blocking, and 30-second `.pcap` captures.

<table>
  <tr>
    <td width="33%"><a href="docs/screens/devices.png"><img src="docs/screens/devices.png" alt="Devices page showing live apps, Wi-Fi 6 MIMO telemetry, and redacted host details"></a></td>
    <td width="33%"><a href="docs/screens/map.png"><img src="docs/screens/map.png" alt="Global data map showing destination countries and latency placement"></a></td>
    <td width="33%"><a href="docs/screens/coverage.png"><img src="docs/screens/coverage.png" alt="Room-by-room Wi-Fi coverage measurement and report export"></a></td>
  </tr>
  <tr>
    <td align="center"><sub><b>Devices &amp; Using Now</b> — live apps, MIMO streams &amp; custom types</sub></td>
    <td align="center"><sub><b>Where Your Data Goes</b> — India vs abroad traffic globe</sub></td>
    <td align="center"><sub><b>Room Coverage</b> — 10-second walk tests &amp; deltas</sub></td>
  </tr>
</table>

See every page (Insights, Topology, Radios, Live Channel Scanner, Live Connections, Logs, Settings) in **[docs/features.md](docs/features.md)** with screenshots stored in **[docs/images/](docs/images/)** and supported hardware in **[docs/hardware.md](docs/hardware.md)**.

---

<a id="install"></a>

## Installation

### Non-Rooted / Third-Party Routers (Zero-Root Universal Companion)

Runs on Windows, Linux, Raspberry Pi, macOS, Android Termux, or Docker against **any stock/ISP router** (`node` 20+ required, zero npm dependencies):

```sh
git clone -b universal https://github.com/marufagul/jiospidown.git
cd jiospidown
node agent/index.mjs        # Dashboard at http://127.0.0.1:9080/
# Optional: enable built-in DNS/AdBlock/DoT server (:53) for Apps, Sites & Data Map:
# node agent/index.mjs --dns
```

See **[agent/README.md](agent/README.md)** for Windows (`.bat`/`.ps1`), Docker (`docker-compose.yml`), UPnP/SNMP, and LuCI/MikroTik adapter setup.

### OpenWrt / Linux Routers (`main` / One-Line Installer)

Run as `root` on your OpenWrt router over SSH:

```sh
wget -qO- https://raw.githubusercontent.com/marufagul/jiospidown/dist/install.sh | sh
```

The installer detects your OpenWrt package manager (`.apk` on 25.12, `.ipk` on 24.10, or generic tarball elsewhere), verifies `SHA256SUMS`, preserves at least `1 MB` free flash before unpacking, leaves firewall/DNS untouched until you apply setup, and prints your setup URL (`http://192.168.1.1:9080/`).

- Upgrade anytime: re-run the same command
- Pin version: `sh -s -- --version 1.0.1`
- Remove cleanly: `sh -s -- --uninstall`
- Push from your computer if the router lacks HTTPS: `curl -fsSL https://raw.githubusercontent.com/marufagul/jiospidown/dist/install.sh | sh -s -- --to root@192.168.1.1`

### Manual Package Install

Grab release artifacts from **[GitHub Releases](https://github.com/marufagul/jiospidown/releases/latest)**:

| Target Firmware | Install Command | Port |
|---|---|---|
| OpenWrt `25.12+` (`apk`) | `apk add --allow-untrusted ./jiospidown-1.0.1-r1.apk` | `9080` |
| OpenWrt `24.10` (`opkg`) | `opkg update && opkg install ./jiospidown_1.0.1-r1_all.ipk` | `9080` |
| <a id="standalone-install"></a>Standalone / Legacy OpenWrt | `mkdir -p /opt/jiospidown && tar xzf jiospidown-1.0.1-generic.tgz -C /opt/jiospidown && /opt/jiospidown/install.sh` | `9080` |

Recommended companion packages on OpenWrt:
- `luci-app-jiospidown` (adds **Status -> JioSpidown** with one-click LuCI handoff login)
- `tcpdump-mini` (per-device 30 s `.pcap` packet capture)
- `nlbwmon` (accurate per-device byte totals alongside MediaTek hardware offload)
- `stubby` (encrypted DNS-over-TLS upstream management)

---

## First Run & CLI

On first visit, JioSpidown lets you sign in directly with your **OpenWrt router login** (`rpcd`/`ubus`) or configure a dedicated **dashboard username & password** (switchable anytime in **Settings -> This browser**).

```sh
jiospidown status     # Service state, PID, setup completion & LAN URL
jiospidown url        # Print dashboard address
jiospidown key        # Print or regenerate (--new) dashboard access key
jiospidown doctor     # Check router capabilities & show missing package fixes
jiospidown geo update # Download/refresh offline geo.bin database for Data Map
jiospidown logs       # View recent collector logs
```

For secure remote viewing over **Tailscale** or **Cloudflare Tunnel**, see **[docs/remote-access.md](docs/remote-access.md)**. For optional long-term worker sync, see **[docs/cloud-sync.md](docs/cloud-sync.md)**.

---

<a id="privacy"></a>

## Privacy & Security

- Zero telemetry or external beacons; all UI assets (including vector icons and world map geometry) are bundled offline on the router.
- Nothing is written or tracked until the setup wizard is completed.
- Per-device visited domain lists are toggleable in Settings; **Hide sensitive** blurs all personal IPs, MACs, hostnames, SSIDs, and domains on screen for safe sharing.
- Sensitive DNS/TLS details and tokens are redacted locally before exporting diagnostics (`jiospidown doctor --report`).

---

## Development & Verification

```sh
python3 dev/mock.py              # Run local UI preview server (port 8080, key: devkey)
node dev/test-ui.mjs             # Frontend model, routing, and formatting checks
python3 dev/check-schema.py      # Validate state.v2 & channels.v1 JSON schemas
python3 dev/contract_test.py     # API / schema contract suite
lua tests/run.lua                # Full Lua unit & replay fixture suite (OpenWrt chroot)
```

---

## Credits & License

**Author & Maintainer:** [marufagul](https://github.com/marufagul)

**Contributors & Acknowledgments:** Full credits to **SahilB69** (Qualcomm `jidu6j11-openwrt` `sysupgrade.bin` firmware), **marufagul**, and **Google Gemini** in [CREDITS.md](CREDITS.md).

> [!WARNING]
> **Copyright &copy; 2026 marufagul.** Strictly for **personal, non-commercial use**. Creating, publishing, or monetizing video content based on this repository is prohibited without prior written permission — see **[LICENSE](LICENSE)** for full terms.
