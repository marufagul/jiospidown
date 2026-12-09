# Architecture

JioSpidown `universal` supports two deployment architectures serving the exact same browser UI ([`router/www/`](../router/www/)) and [`state.v2`](schema/state.v2.schema.json) / [`channels.v1`](schema/channels.v1.schema.json) JSON schemas:

## 1. Universal LAN Companion (`agent/`) — Zero Router Root

Runs on any always-on LAN host (Windows, Linux, Raspberry Pi, macOS, Android Termux, or Docker `network_mode: host`) against any unmodified stock/OEM router:

```
  Stock / OEM Router (gateway: UPnP IGD, SNMP, HTTP/RPC)
        │  SSDP · UDP 161 · HTTP(S) · ARP/Ping
        ▼
  ┌──────────────────────────────────────────────────────────┐
  │ agent/index.mjs (Node.js 20+, zero npm dependencies)     │
  │                                                          │
  │  probes/upnp.mjs   ─ SSDP IGD + LAN device XML metadata  │
  │  probes/snmp.mjs   ─ ASN.1 BER v1/v2c counters & ARP     │
  │  probes/lan.mjs    ─ /24 sweep, ARP, mDNS 5353, NBNS 137 │
  │  probes/wifi.mjs   ─ netsh (Win) / iw (Linux) / airport  │
  │  probes/dns.mjs    ─ Optional :53 UDP/TCP + DoT + AdBlock│
  │  probes/geo.mjs    ─ Pure JS LKGEO1 / geo.bin lookup     │
  │  adapters/*        ─ Brand fingerprint + LuCI/MT/ASUS/Jio│
  │  store.mjs         ─ Local JSON ring buffer & 35d daily  │
  └────────────────────────────┬─────────────────────────────┘
                               │ state.v2 & channels.v1
                               ▼
                      agent/server.mjs (:9080)
                               │
                               ▼
                 Browser UI (router/www/app.js)
```

## 2. Router-Native Collector (`router/`) — OpenWrt & Linux Routers

Runs directly on OpenWrt routers (`24.10` / `25.12`) or Broadcom/Linux firmware (Asuswrt-Merlin, FreshTomato, DD-WRT):

- **Collector (`router/jiospidownd.lua`):** Plain Lua 5.1 daemon with all OS/process access isolated in `sys.lua` (`ubus`, `uci`, `/proc`, `/sys`, `iw`, `wl`, `nft`, `dnsmasq`).
- **Auto-selected probes (`router/lib/jiospidown/caps.lua`):** Scores hardware capabilities (`system_ubus` / `system_proc`, `net_ubus` / `net_proc`, `wifi_hostapd` / `wifi_iw` / `wifi_wl`, `hosts_fdb` / `hosts_leases`, `flows_conntrack`, `dns_dnsmasq` / `dns_adguard`, `adblock_hosts` / `adblock_adguard`) and outputs normalized `state.json`.
- **Web API (`router/api.lua` + `router/httpd.lua`):** Serves `router/www/` static assets and `/api/x` JSON/action endpoints on port `9080` with `rpcd`/LuCI or scrypt/key session authentication.
- **Storage & Sync (`router/lib/jiospidown/store.lua`, `sync/`):** SQLite / USB history ring buffer (`35` days) plus optional scheduled export to Turso/libSQL, signed webhooks, or Prometheus `/metrics`.
