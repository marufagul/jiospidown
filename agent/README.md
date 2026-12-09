# JioSpidown Universal (Zero-Root & Multi-Router Companion)

Run the **JioSpidown** telemetry & Wi-Fi dashboard against **any stock, non-rooted, or third-party router** (stock Jio Home Gateway, Airtel Xstream / Nokia ONT, TP-Link, ASUS, Huawei, ZTE, NETGEAR, D-Link, Tenda, MikroTik, Ubiquiti, GL.iNet, OpenWrt LuCI) from Windows, Linux, Raspberry Pi, macOS, Android Termux, or Docker — with **zero dependencies** (`npm install` not required, Node.js 20+ only).

---

## Quick Start

```sh
git clone -b universal https://github.com/marufagul/jiospidown.git
cd jiospidown
node agent/index.mjs
```

Open **`http://127.0.0.1:9080/`** in your browser.

- **Windows:** Double-click `agent\jiospidown.bat` or run `powershell -File agent\jiospidown.ps1 -OpenBrowser`
- **Linux / macOS / Raspberry Pi / Android Termux (`pkg install nodejs`):** `./agent/run.sh`
- **Docker (Linux host networking for full LAN/UPnP/mDNS discovery):**
  ```sh
  docker compose -f agent/docker-compose.yml up -d
  ```

---

## What Auto-Detects Automatically (Zero Router Root)

1. **Default Gateway & Brand Fingerprinting:** Auto-detects the LAN gateway IP, interface, subnet, latency (`gateway`, `1.1.1.1`, `8.8.8.8`), and router vendor/model (`Reliance Jio`, `TP-Link`, `ASUS`, `Nokia/Airtel`, `Huawei`, `ZTE`, `MikroTik`, `Ubiquiti`, `NETGEAR`, `D-Link`, `Tenda`, `GL.iNet`, `OpenWrt LuCI`).
2. **UPnP IGD Telemetry:** Auto-discovers UPnP Internet Gateway Devices via SSDP (`239.255.255.250:1900`) and polls public WAN IPv4, link uptime, max line rates, and real-time WAN download/upload Mbps.
3. **Router Web-Admin Adapters (Optional Credentials):**
   - **OpenWrt / LuCI (`--router-user root --router-pass ...`)**: Polls `ubus` RPC over HTTP/HTTPS (`system`, `network.interface`, connected hosts) without SSH or package installs.
   - **MikroTik RouterOS (`--router-user admin ...`)**: Polls REST `/rest/system/resource` & `/rest/ip/arp`.
4. **SNMP v1/v2c Auto-Poller (`--snmp-community public`):** Pure JS ASN.1 BER poller reading `sysDescr`, `sysUpTime`, WAN interface byte counters, and router ARP tables on SNMP-enabled routers.
5. **LAN Device, mDNS, OUI, OS & Icon Discovery:** Sweeps the active `/24` subnet, reads ARP/Neighbor tables, listens/queries mDNS (`224.0.0.251:5353`), resolves NetBIOS (`UDP 137`) & reverse DNS hostnames, identifies hardware vendors via MAC OUI, detects randomized MACs, and classifies OS + device icons automatically.
6. **Wi-Fi Health, Nearby Channel Scanner & Room Coverage:** Reads the host Wi-Fi adapter (`netsh wlan` on Windows, `iw` on Linux, `airport` on macOS) for live signal `dBm`, band/channel, link rate, Wi-Fi generation (`Wi-Fi 4/5/6/7`), neighbor SSID channel surveys, and room-by-room walk tests.

---

## Unlock Full Apps, Per-Device Sites, Ad Blocker & Data Map Without Root

Run the built-in DNS/DoT server alongside the dashboard:

```sh
# Linux/macOS (root or CAP_NET_BIND_SERVICE for port 53) or Windows Administrator
node agent/index.mjs --dns
```

Then set your stock router's **DHCP Primary DNS** (or any individual phone/PC's DNS) to this machine's LAN IP (`http://<LAN-IP>:9080/`):
- Live per-device **Top Apps** (`144+` apps including YouTube, Netflix, JioHotstar, Steam, Discord, WhatsApp, Instagram, Claude, GitHub, UPI/Banking)
- Per-device visited **domains & live connection feed**
- Built-in **Ad Blocker** (`StevenBlack Unified Hosts` + UI allowlist) & **DoT upstream switcher** (`Cloudflare`, `Quad9`, `AdGuard`)
- Offline **Data Map** country/ASN resolution when `geo.bin` is placed in `~/.jiospidown/geo.bin` or `router/geo.bin` (`curl -L https://raw.githubusercontent.com/marufagul/jiospidown/dist/geo.bin -o ~/.jiospidown/geo.bin`)
