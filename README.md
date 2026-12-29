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
> Engineered for **JioRouter AX6000** (`JIDU6101` / `JIDU6J01` / `JIDU6401`, MediaTek Filogic `MT7986A`) on **OpenWrt 25.12**, and compatible with standard **OpenWrt 24.10 / 25.12** routers. All screenshots in this repository are captured live with **Hide sensitive** mode active.

---

## Highlights

- **Jio WAN & Hardware Offload Telemetry**: Tracks dual-stack IPv6 PD, `464XLAT` (`clat`), PPPoE/VLAN links (`wan.1015`), and `fw4` / MediaTek WED hardware flow offloading alongside `nlbwmon` counters.
- **Device Intelligence, 58k OUI & Wake-on-LAN**: Identifies connected Wi-Fi/wired hosts via `hostapd`, bridge FDB, DHCP/ARP, compressed **58,000+ IEEE `oui.gz` vendor lookup** (cached on tmpfs), and mDNS (`AirPlay`, `Cast`, `HomeKit`, `ESPHome`, `Matter`, `SMB`, `SSH`), recognizes **144 apps & services** (streaming, AI assistants, UPI/banking, gaming, VPNs), includes a **Rename + Custom Device Type/Icon Picker** (`Phone`, `Set-top box`, `Smart TV`, `Camera`, `Printer`, `Console`, etc.), and one-click **Wake-on-LAN** for offline devices.
- **Router Metrics & Live Subsystem Profiler (`/metrics`)**: Synchronized `1s` stacked CPU (`User`, `System`, `Softirq`, `IO wait`) & dashed-ceiling Memory charts across `Live 3m`, `Last hour`, and `Last 24 hours`; expandable **Processor details** (per-core bars, clock/governor, kernel PSI pressure, context switches) & **Memory & ZRAM details** (`AnonPages`, Page Cache, Slab Reclaimable/Unreclaimable, ZRAM compression ratio, major faults); live **Services & subsystems** vs **Top Processes (`PIDs`)** switch; clickable **Busiest moments & verdicts**; multi-sensor thermals (`thermal_zone` + `hwmon`); `fw4` HW/SW/CPU offload conntrack + softnet/socket breakdown; interface link speeds & carrier flaps; MTD/UBI wear & flash write budget; plus JSON/CSV export.
- **VPN & Policy-Based Device Routing (`/vpn`)**: Discovers WireGuard clients, Tailscale exit nodes, and built-in `wg_home`; one-paste `.conf` importer (with `route_allowed_ips='0'` so unassigned LAN traffic stays untouched); per-device policy routing pins; **Strict Kill Switch** + boot-time `forward`/`input 53` DNS guard & fail-closed toggle prompt; dual-stack **IPv6 Leak Shield**; **DoT / DoQ (port 853) Guard**; Tunnel DNS failover (`dns_ip2`); **Interactive 6-Vector Leak & Kill-Switch Self-Test** (`A+`–`FAIL` grade, live `nft` counters, one-click Fix buttons); `mwan3`/port-forward conflict audit; curated **App & Domain Split-Tunneling** (`Indian Banking & UPI`, `AI Assistants`, `Streaming`, `Developer & Cloud`); and live RTT probing.
- **Multi-AP & 802.11s Mesh Satellites (`/mesh`)**: Hierarchy view across your main router, wired Dumb APs (`2.5G` / `1G` / `100M` slow-cable detection), `802.11s` mesh peers (`iw station dump` + `mpath dump` next-hop routes), `WDS` repeaters, `LLDP` switch neighbors, and `relayd` MAC unrelaying. Includes an **802.11k / 802.11v / 802.11r (FT mobility domain) roaming parity audit**, **mesh-aware channel overlap advisor** (skips mesh-to-mesh links), ping-pong roamer detection, LAN AP candidate discovery, and one-click satellite probing.
- **Interactive Topology & USB NAS / DLNA Quick Panel**: Live topology map with **`Traffic` / `Signal` / `Channels` / `Backhaul` lenses**, search-path highlight, zoom controls (`60%–180%`), satellite AP backhaul badges, and a clickable **USB NAS hub** linking to the **USB NAS & DLNA** Settings card (USB 2.0/3.0 link speed, `SMART` health & temperature, usage bar, active `ksmbd`/`samba4` clients, MiniDLNA media counts, and one-click library rescan).
- **Verified Auto-Update System**: Background release checks with header pill, sanitized release notes modal, **strict line-anchored 64-hex SHA-256 verification before execution**, optional pinned `usign` signature verification, dual-buffer `tmpfs` rollback space guard (`>= 16 MB`), zero caller-supplied URLs/paths, version skip, and one-click **Update now**.
- **CSV Formula-Safe Exports & Live Flow Filters**: Formula-injection-neutralized CSV exports for **Devices**, **Events**, and **Daily Usage**, plus `/live` search, protocol filter (`TCP`/`UDP`/`ICMP`), **VPN-only** toggle, and Pause/Resume.
- **Speedtest, Zapret DPI & Hardware Tools**: Built-in multi-stream Ookla CLI router speedtests, `zapret` / `nfqws` SNI DPI bypass with automatic best-strategy probing, Path MTU discovery, Router LED brightness control (`On` / `Dim` / `Off`), USB Samba/MiniDLNA controls, Ethernet link speed tuning, Jio IPv6 DAD guard, and bedtime parental schedules in **Settings**.
- **Wi-Fi 4/5/6/7 Health, Airtime & Live Channel Scanner**: Displays per-client **MIMO streams** (`1×1` / `2×2`), **Wi-Fi generation**, live **airtime share %**, retry histograms, on-demand **Scan nearby Wi-Fi** channel surveys, DFS radar history, and a room-by-room coverage walkthrough with **Before/After dBm comparison** & **Report Export**.
- **SQM / CAKE Bufferbloat Lab (`Settings`)**: Loaded-latency grader (`A+`–`F`), HW offload / WED bypass conflict detector, overhead presets (`IPoE/464XLAT`, `PPPoE+VLAN`, `VDSL`, `5G/FWA` autorate hint), **Voice Hub `diffserv4` DSCP priority** toggle, validated UCI apply with one-click **Undo**, and `apk`/`opkg`-aware install hints.
- **Stateless Read-Only Router MCP Server (`/api/mcp`)**: Connect AI assistants safely over the bundled zero-dep `mcp/jiospidown-mcp.py` stdio bridge with a dedicated SHA-256 hash-only Bearer token (`0640`), 8 permission groups, prompt-injection warnings, and 10 read-only tools (`network_status`, `sqm_status`, `list_devices`, `wifi_status`, `vpn_leak_grade`, `edge_shield_status`, `mesh_roaming_audit`, `usb_nas_status`, `voice_summary`, `network_events`).
- **Privacy-First DNS & Ad Blocker**: Switch `stubby` DNS-over-TLS presets (`Cloudflare`, `Quad9`, `Quad9 Unfiltered`, `AdGuard Public`, or custom DoT) directly from Settings with retired-resolver audit warnings, toggle built-in `dnsmasq` ad blocking (`StevenBlack Unified` with atomic inode-safe host updates), and manage allowed domains.
- **Edge Shield, Dynamic DNS & Uplinks (`Settings`)**: Immediate-apply atomic controls with zero staging friction — **IPv6 Fragment Drop Guard (`CVE-2026-139281`)**, stale IPv6 `unreachable` route sweep after ISP PD rotation, external **WAN Ping switches** (ICMPv4 / ICMPv6, 5/s rate limit), live **`dnsguard`** self-healing watchdog + health banner badge, **PPPoE Fast Reconnect (`PADT`)** & `mwan3`/Tailscale mark coexistence audit, factory-reset safe keep-list (`/etc/sysupgrade.conf` sync + browser `reset_epoch`), **Dynamic DNS manager** with modern active providers (`Cloudflare`, `DuckDNS`, `No-IP`, `Porkbun`, `Hetzner`, `Gandi`, `FreeMyIP`; retired services blocked) + automatic **CGNAT/double-NAT IPv4 gate**, custom **friendly WAN labels** + uptime + drop history, opt-in **2-hop upstream ONT/modem finder**, and **USB tether MAC pinning** / IPv6 relay / power alerts.
- **VPN & Policy Routing Guardrails + UX Polish**: Extends `/vpn` with **AmneziaWG** & **OpenVPN** config importers (`Route All OFF` on import, orphan pin auto-cleanup, private/ULA IPv6 sender filter, and IPv4-only pin IPv6 leak drop), **median-of-3 latency** probes, **Channel AI move safety gate** (`AP_SCAN`, `+60s`/`+300s` TX progress & `>=70%` station retention rollback), **truncated IPv6 click-to-copy pills**, nested scroll containment, and a compact **Dashboard VPN status strip**.
- **USB Storage & Local Homelab Visibility**: Surfaces mounted `/mnt/sd*` storage, flash-saving USB history database mode, `samba4`/`ksmbd`, `minidlna` (`:8200`), SIP voice (`hgw-voice`), USB print servers (`:9100`), and WireGuard/tun interfaces.
- **Voice Hub, Native C++ SIP Core & Companion HTTPS (`:9443` / `:9444`)**: Call straight from your browser (`AudioWorklet` over HTTPS/WSS) or connect Zoiper / Linphone / MicroSIP via **1-scan QR OR copyable manual SIP credentials** (`1001`–`1016`), fork-ring across browser + phones, bridge **Jio AirFiber JUICE (`:5068 TLS`)**, **JioFiber VLAN 406**, or **Asterisk / BYO SIP trunks**, screen/answer calls with optional **OpenAI / ElevenLabs / Gemini AI keys**, record calls as WAV to USB, and browse/play Call History via the optional **`~2.0 MB` static `jio-voice-core`** engine (`jiospidown voice install`).
- **Built-in WireGuard Home VPN (`< 0.5 MB`)**: Configure a dedicated `wg_home` kernel WireGuard VPN in **Settings -> Remote access**, detect CGNAT vs IPv6 endpoints, and mint per-device `.conf` profiles & QR codes cleanly alongside existing tunnels.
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
  <tr>
    <td width="33%"><a href="docs/screens/metrics.png"><img src="docs/screens/metrics.png" alt="Router Metrics page with stacked CPU, Memory ceiling, subsystems, thermals, and offload counters"></a></td>
    <td width="33%"><a href="docs/screens/vpn.png"><img src="docs/screens/vpn.png" alt="VPN & Policy Routing page showing Leak & Kill-Switch Self-Test, WireGuard/Tailscale tunnels, DoT/DoQ guard, and split-tunneling"></a></td>
    <td width="33%"><a href="docs/screens/mesh.png"><img src="docs/screens/mesh.png" alt="Mesh & Satellites page showing wired 2.5G APs, 802.11s peers, 802.11k/v/r audit, and channel overlap advisor"></a></td>
  </tr>
  <tr>
    <td align="center"><sub><b>Router Metrics (`/metrics`)</b> — stacked CPU, ZRAM, thermals &amp; offload</sub></td>
    <td align="center"><sub><b>VPN &amp; Leak Self-Test (`/vpn`)</b> — 6-vector audit, kill switch &amp; DoT guard</sub></td>
    <td align="center"><sub><b>Mesh &amp; Satellites (`/mesh`)</b> — 802.11s peers, LLDP &amp; k/v/r parity</sub></td>
  </tr>
  <tr>
    <td width="50%" colspan="2"><a href="docs/screens/topology.png"><img src="docs/screens/topology.png" alt="Interactive Topology page with Traffic/Signal/Channels/Backhaul lenses, Satellite APs, and USB NAS node"></a></td>
    <td width="50%"><a href="docs/images/settings.png"><img src="docs/images/settings.png" alt="Settings page showing USB NAS & DLNA Quick Panel, Speedtest, Zapret DPI bypass, and Verified Updates"></a></td>
  </tr>
  <tr>
    <td align="center" colspan="2"><sub><b>Interactive Topology (`/topology`)</b> — lenses, zoom, search, AP backhaul &amp; USB NAS</sub></td>
    <td align="center"><sub><b>Settings (`/settings`)</b> — USB NAS/DLNA, SHA-256 Updates &amp; Tools</sub></td>
  </tr>
</table>

See every page (Router Metrics, VPN & Policy Routing, Voice Hub, Insights, Topology, Radios, Live Channel Scanner, Live Connections, Logs, Settings) in **[docs/features.md](docs/features.md)** with screenshots stored in **[docs/images/](docs/images/)** and supported hardware in **[docs/hardware.md](docs/hardware.md)**.

---

<a id="voice-hub"></a>

## Voice Hub, Browser Calling & Home VPN Topology

Turn any OpenWrt router into a self-hosted voice hub — make and receive **free LAN/VPN intercom calls** or bridge your **Jio landline / Asterisk PBX** straight from a browser tab or softphone, with **no mobile voice pack needed** while roaming.

### Architecture & End-to-End Call Flow

<p align="center">
  <a href="docs/screens/voice-topo.png"><img src="docs/screens/voice-topo.png" alt="jiospidown Voice and WireGuard Home VPN End-to-End Architecture Topology" width="100%"></a>
</p>

### What You Can Do on the Voice Tab

<p align="center">
  <a href="docs/screens/voice.png"><img src="docs/screens/voice.png" alt="jiospidown Voice Tab UI showing Dialer, Upstream SIP/Jio Trunk, Extension QR and Manual SIP Credentials, and Call History" width="100%"></a>
</p>

- **Zero-App Browser Calling (HTTPS `:9443` + WSS `:9444`)**: Open the Voice tab over HTTPS and talk directly from your laptop or phone mic using the built-in 16 kHz `AudioWorklet` bridge (PCMU/PCMA G.711 transcoding + RFC 4733 DTMF tones inside `jio-voice-core`).
- **One-Scan QR + Manual SIP Credentials (`1001`–`1016`)**: Add up to 16 local/VPN extensions and provision Linphone, Zoiper Free, MicroSIP, or IP desk phones in seconds — either scan the QR code or click **Show / Copy** for individual `Server`, `Port`, `Transport`, `Username`, `Auth ID`, and `Password` fields (`0640` protected on router flash).
- **Simultaneous Fork-Ringing & Free Intercom**: Dial extension-to-extension (`1001` ↔ `1002` ↔ `Browser`) with zero carrier charges, or have incoming trunk/PSTN calls ring your browser and registered phones at the same time — first to answer wins cleanly.
- **Built-in Jio & Asterisk Trunk Support**: Switch cleanly between **Local Intercom Only**, **Jio AirFiber JUICE (`127.0.0.1:5068` TLS)**, or **JioFiber / Asterisk / BYO SIP Trunk** (`UDP / TCP / TLS` with MD5 Digest auth).
- **Optional Direct AI Call Assistant, USB WAV Recording & Webhooks**: Paste your own **OpenAI Realtime**, **ElevenLabs ConvAI**, or **Google Gemini Live** API key (stored `0640 root:jiospidown`) to screen/answer calls after a configurable ring delay — click **Take over call** anytime to bridge back into your browser. Automatically record calls to USB (`/mnt/sd*`) as lightweight 8 kHz mono WAV files with inline Call History playback, plus optional HMAC-SHA256 webhook alerts (`call.ringing`, `call.answered`, `call.ended`).
- **Call Anywhere Over Built-In WireGuard Home VPN (`< 0.5 MB`)**: Configure `wg_home` in **Settings -> Remote Access** and flip the Voice credential box between **Home LAN (`192.168.1.1`)** and **WireGuard VPN (`10.66.66.1`)** so you can answer your home number over mobile 5G/Wi-Fi without opening SIP ports to the internet.
- **Built on Our Prior Jio Voice Projects**: Continues the research and production setups from **[marufagul/openwrt-jiofiber-voice-lan](https://github.com/marufagul/openwrt-jiofiber-voice-lan)** (native JioFiber VLAN 406 SIP routing on OpenWrt) and **[marufagul/jiofiber-asterisk-global-pbx](https://github.com/marufagul/jiofiber-asterisk-global-pbx)** (global WireGuard + Asterisk PJSIP calling from anywhere).

| Component | Package / Binary | Footprint | Install |
|---|---|---|---|
| Dashboard + Lua control plane + `wg_home` | `jiospidown` (`PKGARCH=all`) | ~`350 KB` | Default install |
| Optional Native SIP + AI + Media Engine (`Mbed TLS 3.6.8`) | `jio-voice-core` (`static`, zero `.so` deps) | ~`2.0 MB` (ARM64) | `jiospidown voice install` |

---

<a id="install"></a>

## Installation

### One-Line Installer (Recommended)

Run as `root` on your OpenWrt router over SSH:

```sh
wget -qO- https://raw.githubusercontent.com/marufagul/jiospidown/dist/install.sh | sh
```

The installer detects your OpenWrt package manager (`.apk` on 25.12, `.ipk` on 24.10, or generic tarball elsewhere), verifies `SHA256SUMS`, preserves at least `1 MB` free flash before unpacking, leaves firewall/DNS untouched until you apply setup, and prints your setup URL (`http://192.168.1.1:9080/`).

- Upgrade anytime: re-run the same command (or `jiospidown update` on `1.1.0+`)
- Pin version: `sh -s -- --version 1.1.0`
- Remove cleanly: `sh -s -- --uninstall`
- Push from your computer if the router lacks HTTPS: `curl -fsSL https://raw.githubusercontent.com/marufagul/jiospidown/dist/install.sh | sh -s -- --to root@192.168.1.1`

### Upgrading from Previous Versions (`v1.0.x` & Older)

Already running an older build of `jiospidown` without the **Voice** tab, **WireGuard `wg_home`**, or future releases? You can upgrade in place without losing your device history, setup completion, dashboard key, or settings (`/etc/config/jiospidown` and `/etc/jiospidown/` are preserved automatically):

1. **Upgrade the router package / dashboard + enable Voice UI & HTTPS (`:9443`):**
   ```sh
   wget -qO- https://raw.githubusercontent.com/marufagul/jiospidown/dist/install.sh | sh
   ```
   *(On future `1.1.0+` builds, simply run **`jiospidown update`** or **`jiospidown update --voice`** over SSH — or run `--to root@192.168.1.1` from your PC if your router lacks HTTPS/CA certs.)*
2. **Add the optional `jio-voice-core` calling engine (`~2.0 MB`):**
   ```sh
   jiospidown voice install
   ```
   *(If upgrading manually before a new GitHub Release runs, build with `sh dev/build-voice-core.sh` and install via `jiospidown voice install --file ./jio-voice-core-linux-arm64`, or grab the latest `.apk`/`.ipk` from Releases once built.)*

### Manual Package Install

Grab release artifacts from **[GitHub Releases](https://github.com/marufagul/jiospidown/releases/latest)**:

| Target Firmware | Install Command | Port |
|---|---|---|
| OpenWrt `25.12+` (`apk`) | `apk add --allow-untrusted ./jiospidown-1.1.0-r1.apk` | `9080` |
| OpenWrt `24.10` (`opkg`) | `opkg update && opkg install ./jiospidown_1.1.0-r1_all.ipk` | `9080` |
| <a id="standalone-install"></a>Standalone / Legacy OpenWrt | `mkdir -p /opt/jiospidown && tar xzf jiospidown-1.1.0-generic.tgz -C /opt/jiospidown && /opt/jiospidown/install.sh` | `9080` |

Recommended companion packages on OpenWrt:
- `luci-app-jiospidown` (adds **Status -> JioSpidown** with one-click LuCI handoff login)
- `tcpdump-mini` (per-device 30 s `.pcap` packet capture)
- `nlbwmon` (accurate per-device byte totals alongside MediaTek hardware offload)
- `stubby` (encrypted DNS-over-TLS upstream management)

---

## First Run & CLI

On first visit, JioSpidown lets you sign in directly with your **OpenWrt router login** (`rpcd`/`ubus`) or configure a dedicated **dashboard username & password** (switchable anytime in **Settings -> This browser**).

```sh
jiospidown status        # Service state, PIDs (HTTP + TLS :9443 + voice-core) & URLs
jiospidown url           # Print dashboard HTTP & HTTPS URLs
jiospidown key           # Print or regenerate (--new) dashboard access key
jiospidown listen        # Set listen port / addresses or --tls off|port
jiospidown voice install # Download/install static jio-voice-core (~2.0 MB) for browser/SIP calling
jiospidown voice status  # Show jio-voice-core engine, WSS port & SIP registration status
jiospidown update        # Check/upgrade jiospidown in place (--check | --voice)
jiospidown doctor        # Check router capabilities & show missing package fixes
jiospidown geo update    # Download/refresh offline geo.bin database for Data Map
jiospidown logs          # View recent collector logs
```

For secure remote viewing over built-in **WireGuard Home VPN**, **Tailscale**, or **Cloudflare Tunnel**, see **[docs/remote-access.md](docs/remote-access.md)**. For optional long-term worker sync, see **[docs/cloud-sync.md](docs/cloud-sync.md)**.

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

**Contributors & Acknowledgments:** Based on [lookout](https://github.com/TheRohit/lookout) by **[TheRohit](https://github.com/TheRohit)**. Full credits to **TheRohit**, **marufagul**, and **Google Gemini** in [CREDITS.md](CREDITS.md).

> [!WARNING]
> **Copyright &copy; 2026 marufagul.** Strictly for **personal, non-commercial use**. Creating, publishing, or monetizing video content based on this repository is prohibited without prior written permission — see **[LICENSE](LICENSE)** for full terms.
