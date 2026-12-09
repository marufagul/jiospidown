# JioSpidown Universal (Zero-Root & Multi-Router Companion)

Run the **JioSpidown** telemetry, LAN discovery, Wi-Fi channel scanner & privacy dashboard against **any stock, non-rooted, or third-party router** (stock Jio Home Gateway, Airtel Xstream / Nokia ONT, TP-Link, ASUS, Huawei, ZTE, NETGEAR, D-Link, Tenda, MikroTik, Ubiquiti, GL.iNet, FRITZ!Box, OpenWrt LuCI) from **Windows, Linux, Raspberry Pi, macOS, Android Termux, or Docker** — with **zero npm dependencies** (Node.js 20+ only).

---

## Quick Start

```sh
git clone -b universal https://github.com/marufagul/jiospidown.git
cd jiospidown
node agent/index.mjs
```

Open **`http://127.0.0.1:9080/`** in your browser.

- **Windows:** Double-click `agent\jiospidown.bat` or run:
  ```powershell
  powershell -ExecutionPolicy Bypass -File agent\jiospidown.ps1 -OpenBrowser
  ```
- **Linux / macOS / Raspberry Pi / Android Termux (`pkg install nodejs`):**
  ```sh
  ./agent/run.sh
  ```
- **Docker (Linux `network_mode: host` for full LAN / UPnP / mDNS / ARP discovery):**
  ```sh
  docker compose -f agent/docker-compose.yml up -d
  ```
- **One-shot diagnostic JSON dump (auto-detect check):**
  ```sh
  node agent/index.mjs --once
  ```

---

## What Auto-Detects Automatically (Zero Router Root)

1. **Default Gateway, Latency & Brand Fingerprinting:** Auto-detects the default gateway, primary network interface, LAN subnet CIDR, gateway/Cloudflare/Google RTT latency, gateway MAC OUI vendor, and router web-admin brand (`Reliance Jio`, `TP-Link`, `ASUS`, `Nokia/Airtel`, `Huawei`, `ZTE`, `MikroTik`, `Ubiquiti`, `NETGEAR`, `D-Link`, `Tenda`, `GL.iNet`, `AVM FRITZ!Box`, `OpenWrt LuCI`).
2. **UPnP IGD & SSDP Smart Device Discovery:** Sends SSDP discovery (`239.255.255.250:1900`), extracts Internet Gateway Device (IGD) WAN IPv4, link uptime, max line rates, and real-time WAN download/upload Mbps, plus enriches LAN Smart TVs, printers, and NAS devices with UPnP friendly names and models.
3. **Router Web-Admin Adapters (No SSH / No Flashing):**
   - **OpenWrt / LuCI (`--router-user root --router-pass <pass>`):** Polls `ubus` RPC over HTTP/HTTPS (`system`, `network.interface`, `luci-rpc.getHostHints`).
   - **MikroTik RouterOS (`--router-user admin --router-pass <pass>`):** Polls `/rest/system/resource` and `/rest/ip/arp`.
   - **ASUS / Asuswrt-Merlin (`--router-user admin --router-pass <pass>`):** Polls `login.cgi` + `appGet.cgi` (`cpu_usage`, `memory_usage`, `get_clientlist`, WAN IP & status).
   - **Reliance Jio Stock HTTP:** Read-only model & firmware hint probe without credentials.
4. **SNMP v1/v2c Auto-Poller (`--snmp-community public`):** Pure JS ASN.1 BER poller reading `sysDescr`, `sysUpTime`, WAN interface byte counters, and gateway ARP tables on SNMP-enabled routers.
5. **LAN Device, mDNS, NBNS, OUI, OS & Icon Discovery:** Sweeps the active `/24` subnet, reads OS ARP/Neighbor tables (`arp -a`, `ip neigh`, `arp -an`), listens/queries mDNS (`224.0.0.251:5353`), resolves NetBIOS (`UDP 137`) & reverse DNS hostnames, identifies hardware vendors via MAC OUI, flags randomized MACs, and assigns OS & device icons automatically.
6. **Wi-Fi Health, Nearby Channel Scanner & Room Coverage:** Reads the host Wi-Fi adapter (`netsh wlan` on Windows, `iw dev ... link` + `scan dump`/`scan` on Linux, `airport -I` + `-s` on macOS) for live signal `dBm`, band/channel, link rate, Wi-Fi generation (`Wi-Fi 4/5/6/7`), neighbor BSSID congestion on `/channels`, and room-by-room walk tests on `/wifi`.

---

## Unlock Full Apps, Per-Device Sites, Ad Blocker & Data Map Without Root

Start the built-in UDP/TCP DNS + Encrypted DoT resolver alongside the dashboard:

```sh
# Windows (Administrator shell for :53) or Linux/macOS (root / CAP_NET_BIND_SERVICE)
node agent/index.mjs --dns
```

Download the verified offline IP-to-country/ASN table (`geo.bin`) first if you want the **Data Map** globe:

```sh
node agent/index.mjs geo-update
```

> **Tip (Linux without running as root):** Allow Node to bind port `53` cleanly:
> ```sh
> sudo setcap cap_net_bind_service=+ep "$(command -v node)"
> ```

Point your stock router's **DHCP Primary DNS** (or any individual phone/PC DNS setting) to this machine's LAN IP (`http://<LAN-IP>:9080/`):
- Live per-device **Top Apps** (`144+` built-in signatures: YouTube, Netflix, JioHotstar, Steam, Discord, WhatsApp, Instagram, Claude, GitHub, UPI/Banking)
- Per-device visited **domains & live connection feed** (`/flows`)
- Built-in **Ad Blocker** (`StevenBlack Unified Hosts` + allowlist) and interactive **Settings → Encrypted DNS (DoT)** preset switcher (`Cloudflare 1.1.1.1`, `Quad9 9.9.9.9`, `AdGuard Public`)
- Offline **Data Map** country/ASN attribution via `~/.jiospidown/geo.bin`

---

## CLI Options

| Flag / Command | Default | Description |
|---|---|---|
| `geo-update` | — | Download & SHA-256 verify `geo.bin` into `--data-dir/geo.bin` |
| `--port <n>` | `9080` | Web dashboard port |
| `--data-dir <path>` | `~/.jiospidown` | Persistent JSON state, room tests, and `geo.bin` directory |
| `--dns` | off | Enable local DNS / Ad Blocker / DoT upstream server |
| `--dns-port <n>` | `53` | DNS listen port (implies `--dns`; e.g. `5353` unprivileged) |
| `--upstream <ip>` | auto / `1.1.1.1` | Fallback UDP upstream DNS when DoT is unreachable |
| `--snmp-community <s>` | `public` | SNMP v1/v2c read community string |
| `--gateway <ip>` | auto | Override auto-detected router gateway IPv4 |
| `--router-user <u>` | — | Optional Web UI username (`LuCI` / `MikroTik` / `ASUS`) |
| `--router-pass <p>` | — | Optional Web UI password |
| `--once` | off | Run one discovery cycle, print JSON state, and exit |
| `--version` | — | Print companion version and exit |
