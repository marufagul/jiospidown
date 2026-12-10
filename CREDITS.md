# Credits & Acknowledgments

JioSpidown is maintained by **[marufagul](https://github.com/marufagul)**.

## Contributors & Acknowledgments

- **[TheRohit](https://github.com/TheRohit/lookout)** — Original creator of `lookout`, whose OpenWrt router dashboard architecture, probes, and UI design served as the foundation for JioSpidown.
- **marufagul** — JioRouter AX6000 (`JIDU6101` / `JIDU6J01` / `JIDU6401`) telemetry probes, OpenWrt 25.12 fixes, Wi-Fi channel scanner & room comparison upgrades, and packaging.
- **Google Gemini** — AI-assisted engineering, architecture, UI/UX refinements, OpenWrt 25.12 debugging, and test verification.

## Open-Source Ecosystems & Data Sources

- **[OpenWrt](https://openwrt.org/)**, **`iw`**, **`wl`**, **`hostapd`**, **`uhttpd`**, **`nftables` / `fw4`**, **`dnsmasq`**, **`nlbwmon`**, and **`stubby`** — core router telemetry, networking, and encrypted DNS building blocks.
- **Universal LAN Companion (`agent/`)** — Built natively on **Node.js 20+** standard APIs (`node:dgram`, `node:tls`, `node:http`, `node:crypto`, `node:net`, `node:os`) supporting UPnP IGD SOAP, SSDP, mDNS, NetBIOS NBNS, SNMP v1/v2c ASN.1 BER, and DNS-over-TLS (`RFC 7858`) with zero external npm dependencies.
- **Location Database (`geo.bin`)** — Built offline from [DB-IP Lite](https://db-ip.com) (*IP Geolocation by DB-IP*, CC BY 4.0) and [iptoasn](https://iptoasn.com) (PDDL / Public Domain).
- **Ad Blocker Hosts** — [StevenBlack Unified Hosts](https://github.com/StevenBlack/hosts) (MIT).
- **Brand & App Icons** — Vector glyphs derived from [Simple Icons](https://simpleicons.org/) (CC0), used solely to identify network destinations locally in the browser.
