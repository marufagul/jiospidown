# Features

A page-by-page tour of the JioSpidown dashboard and what each capability reads from the router.

All screenshots are captured directly from a live JioRouter AX6000 with **Hide sensitive** mode enabled: one button in the header blurs every IP address, MAC address, SSID, device name, and domain name for safe sharing. Hardware matrix: [hardware.md](hardware.md).

## Tour

### Dashboard

Live router summary, WAN link state (`VLAN 1015`, IPv6-PD, `464XLAT` dual-stack status), throughput chart (`1H` / `1D` / `1W` / `1M` across Internet, Wi-Fi, and open connections), active devices, top apps (`144` built-in signatures), per-device retry grid, Wi-Fi health score, signal strip, router CPU/memory/flash/RAM/conntrack health, kernel crash diagnostics, and DNS + Ad Blocker metrics.

![Dashboard](screens/hero.png)

### Insights

Thirty-day reliability timeline tracking clean days vs slow evenings, WAN outages and reboots, busiest household hours by day of week, evening ISP latency comparisons, estimated screen/active time, and daily data usage.

![Insights](images/insights.png)

### Where your data goes

Interactive globe tracing live traffic arcs from home to destination countries, showing the share staying inside India vs abroad, carrier ASN breakdown, top cloud/service owners, and RTT-verified server placement.

![Data map](screens/map.png)

### Router metrics

Live 1-second router health telemetry (`Live 3m`, `Last hour`, `Last 24 hours`) pairing a stacked CPU area graph (`User`, `System`, `Softirq`, `IO wait`) with a selectable `Memory ceiling` / `Temp °C` / `WAN Mbps` secondary trace and synchronized crosshair readout. Includes expandable **Processor details** (per-core bars, clock/governor, kernel PSI pressure, interrupts, context switches) and **Memory & ZRAM details**, a **Services & subsystems** vs **Top Processes (`PIDs`)** attribution switcher, clickable **Busiest moments & verdicts**, multi-sensor thermals (`thermal_zone` + `hwmon`), `fw4` HW/SW/CPU flow-offload conntrack + softnet/socket breakdown, interface link speeds & carrier flaps, MTD/UBI wear (`EC` & bad PEBs) + flash write budget, and one-click JSON/CSV export.

![Router metrics](screens/metrics.png)

### VPN & policy routing

Multi-tunnel control plane discovering kernel WireGuard clients, Tailscale exit nodes, and built-in `wg_home`. Features inline WireGuard `.conf` import (`route_allowed_ips='0'` so normal LAN traffic stays untouched), per-device `nftables` policy-based routing (`inet jiospidown_pbr` with `fw4` flow-offload bypass `ct mark`), **Strict Kill Switch** + boot-time `forward`/`input 53` DNS guard (`40-jiospidown-vpn.nft`) and fail-closed disable confirmation, dual-stack **IPv6 Leak Shield**, **DoT / DoQ (port 853) Guard**, failover `dns_ip2`, **6-vector Leak & Kill-Switch Self-Test** (`A+`–`FAIL` grade, live `nft` counters, one-click Fix buttons), `mwan3`/port-forward conflict audit, curated **App & Domain Split-Tunneling** (`Indian Banking & UPI`, `AI Assistants`, `Streaming`, `Developer & Cloud`), and live tunnel RTT probing.

![VPN & policy routing](screens/vpn.png)

### Mesh & satellites

Multi-AP and mesh dashboard tracking the main router alongside wired Dumb APs (`2.5G`/`1G`/`100M` slow-cable detection), `802.11s` mesh peers (`iw station dump` + `mpath dump` next-hop routes), `WDS` repeaters, `LLDP` neighbors, and `relayd` MAC unrelaying. Includes an **802.11k/v/r (FT mobility domain) roaming parity audit**, **mesh-aware channel overlap advisor** (skips mesh-to-mesh links), ping-pong roamer detection, LAN AP candidate discovery, and inline Add Satellite + probe controls.

![Mesh and satellites](screens/mesh.png)

### Wi-Fi coverage by room

Walk room to room with your phone while the router logs 10 one-second RSSI samples per band (`5 GHz` and `2.4 GHz`). Saves median dBm, link rate, and retry percentage, tracks **before-vs-after deltas** (`+dB` / `-dB`) across re-measurements, gives per-room band guidance, and exports a plain-text **Home Wi-Fi Coverage Report**.

![Coverage by room](screens/coverage.png)

### Topology

Real-time tree view from ISP -> Router -> Satellite APs & USB NAS hub -> Wi-Fi bands & Ethernet ports -> Devices, with animated traffic flow indicators, **`Traffic` / `Signal` / `Channels` / `Backhaul` lenses**, live search-path highlight, zoom controls (`60%–180%`), and one-click inspection.

![Topology](screens/topology.png)

### Wi-Fi radios

Dual-band radio cards (`2.4 GHz` & `5 GHz`) with active channel map, transmit power, signal strip, retry histogram, room coverage card, and connected Wi-Fi stations displaying **Wi-Fi generation** (`Wi-Fi 4 / 5 / 6 / 7`), **MIMO spatial streams** (`1×1`, `2×2`), live **airtime share**, link rate, and per-band filtering.

![Wi-Fi radios](images/radios.png)

### Wi-Fi channels

Spectrum occupancy view for `2.4 GHz` and `5 GHz`, neighbor BSSID deduplication, DFS radar non-occupancy tracking, congestion percentages (`Busy %`), an on-demand **Scan nearby Wi-Fi** trigger for fresh active channel surveys, and one-click UCI channel/width switching.

![Wi-Fi channels](images/channels.png)

### Devices

Searchable and filterable device directory sorted by smoothed live traffic. Each device view displays the path to the internet, **Using now** active apps & sites, 24-hour signal & activity sparklines, Wi-Fi standard/MIMO/airtime specs, connectivity logs, active flows, DNS lookup table, **Rename + Custom Device Type/Icon picker** (`Phone`, `Set-top box`, `Smart TV`, `Camera`, `Printer`, `Console`, etc.), 30-second `.pcap` packet capture, and `nftables` internet blocking.

![Devices](screens/devices.png)

### Live connections

Real-time stream of newly opened internet flows (`conntrack`), automatically filtering out router-self health probes and local multicast/broadcast chatter (`224.x`, `239.x`, `fe80::`, `ffxx::`).

![Live connections](images/live.png)

### Logs

Two-pane daily device usage log (`30` days kept on USB or flash) alongside a searchable household event stream (joins, leaves, IP leases, weak-signal warnings, and kernel panic locations).

![Logs](images/logs.png)

### Voice Hub, Browser Calling, AI Screening & Home VPN

Make and receive calls directly from a browser microphone (`https://router:9443/voice` + `wss://router:9444`) using the optional lightweight `jio-voice-core` engine (~`2.0 MB` static C++17 with Mbed TLS 3.6.8), or scan QR codes / copy manual SIP credentials (`Server`, `Port`, `Transport`, `Username`, `Auth ID`, `Password`) for Linphone, Zoiper Free, and MicroSIP. Supports free local intercom (`1001`–`1016`), simultaneous fork-ringing, upstream **Jio AirFiber JUICE (`:5068 TLS`)**, **JioFiber VLAN 406**, and **Asterisk / BYO SIP trunks**, optional direct **OpenAI / ElevenLabs / Gemini AI** call answering/screening with one-click browser **Take over call**, USB-first 8 kHz WAV recording + inline Call History playback, async HMAC-SHA256 webhooks, and built-in **WireGuard Home VPN (`wg_home`)** endpoint switching. Built on our earlier work in [openwrt-jiofiber-voice-lan](https://github.com/marufagul/openwrt-jiofiber-voice-lan) and [jiofiber-asterisk-global-pbx](https://github.com/marufagul/jiofiber-asterisk-global-pbx).

![Voice Tab UI](screens/voice.png)

![Voice & Home VPN Architecture](screens/voice-topo.png)

### Settings

Jio router services card (WAN VLAN / `464XLAT` / WED offload telemetry, one-click `stubby` DoT upstream switcher including `Quad9 Unfiltered` and retired-resolver audit, USB mounts, Samba/MiniDLNA, SIP voice, USB printer, tunnels), **Edge Shield** (atomic instant-apply **CVE-2026-139281** IPv6 fragment guard, WAN ICMPv4/ICMPv6 ping toggles, live `dnsguard` self-heal watchdog + banner alert, stale IPv6 unreachable route sweep, PPPoE `PADT` fast reconnect, `mwan3`/Tailscale mark audit, `/etc/sysupgrade.conf` keep-list sync + browser `reset_epoch`), **Dynamic DNS** (7 active providers, retired services blocked, automatic CGNAT/double-NAT IPv4 gate keeping IPv6 active), **Uplinks & Modem** (friendly WAN label + uptime on Home, opt-in 2-hop ONT finder, drop history, USB modem MAC pin + IPv6 relay + power alert), **Speedtest & DPI bypass** (multi-stream Ookla CLI speedtest, `zapret` / `nfqws` strategy switcher + auto-probe, Path MTU check, Router LED dim/off/on, Ethernet port speed, IPv6 DAD guard, USB sharing service controls, bedtime parental schedules), router resources, Ad Blocker toggle/allowlist, recording & privacy toggles, cloud sync, Tailscale / WireGuard Home VPN (`wg_home`) / Cloudflare Tunnel setup, setup wizard deep links, and OpenWrt / custom dashboard authentication switcher.

![Settings](images/settings.png)

## Router Requirements Matrix

| Feature | Needs on Router | Behavior When Absent |
|---|---|---|
| Wi-Fi radios, MIMO & airtime | `hostapd` ubus / `iw` | Wired & neighbour view only |
| On-demand channel scan | `iw dev <if> scan ap-force` | Cached scan data only |
| Wired port mapping | Bridge FDB (`bridge` or `brctl showmacs`) | Listed without switch port |
| Byte counts with offload | `conntrack` accounting or `nlbwmon` | Estimated via flow counts |
| Apps, sites & Using now | `dnsmasq` query logging or AdGuard Home | Traffic & raw sockets only |
| Ad blocker | `dnsmasq` `addnhosts` (or read-only AdGuard) | Disabled |
| Device internet block | `nftables` (`fw4`) or `iptables` | Button disabled |
| Crash diagnostics | Kernel `pstore` / `ramoops` | Restarts logged without cause |
| Packet capture | `tcpdump-mini` | Button disabled |
| Browser & SIP trunk calling | `jio-voice-core` (`jiospidown voice install`) | QR/manual SIP extension & mic check only |
| Built-in WireGuard Home VPN | `wireguard-tools` + kernel `wireguard` | WireGuard toggle shows install hint |
| Router Metrics (`/metrics`) | `/proc` + `/sys` (`hwmon` / `zram` / `ubi`) | Core CPU/RAM & mounts shown when sensors absent |
| VPN Policy Routing (`/vpn`) | `nftables` (`fw4`) + `ip rule` + `wg` / `amneziawg` / `openvpn` / `tailscale` | Tunnels listed read-only or ready for `.conf`/`.ovpn` import |
| Edge Shield & DDNS (`Settings`) | `nftables` (`fw4`) + `ip` / `sysupgrade.conf` | Safe defaults shown; retired DDNS/DoT flagged automatically |
| Uplinks & USB Tether (`Settings`) | Optional `usb0` / `wwan0` + `uci` | Friendly WAN label, drop history & opt-in ONT finder still work |
| Ookla Speedtest & Zapret DPI | Ookla `speedtest` CLI / `zapret` (`nfqws`) | Disabled with inline package/setup hint |
| Mesh & satellites (`/mesh`) | `iw` / `lldpd` (optional) | Wired APs & ping monitor still work |
| Verified auto-update | HTTPS (`uclient-fetch`/`wget`/`curl`), optional `usign` | Displays manual SSH upgrade command |
| USB NAS & DLNA panel | Mounted `/mnt/*`, optional `smartctl`/`ksmbd`/`minidlna` | Shows unmounted / available services |

Run `jiospidown doctor` over SSH to inspect every check and copy-paste commands for missing capabilities.

Back to [README](../README.md) · Internals: [architecture.md](architecture.md).
