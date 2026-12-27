# JioSpidown — Universal Any-Model OpenWrt Auto-Detection (`autodetect-openwrt`)

Separate experimental branch evolving JioSpidown from profile-assisted probing into a **zero-hardcode, weighted multi-signal capability engine** that adapts safely to *any* OpenWrt router (`64 MB MIPS fw3/swconfig` up to `4 GB+ x86_64/Wi-Fi 7/WWAN`).

## What's Implemented in Phase 1

- **Weighted Multi-Signal Capability DAG** ([`cap_graph.lua`](router/lib/jiospidown/cap_graph.lua)):
  - Kahn topological sort with cycle guard.
  - Positive, negative (`iptables-nft` wrapper suppression), and `hard_req` evidence signals -> deterministic `confidence` (`0.0–1.0`) + `status` (`native` / `degraded` / `fallback` / `missing` / `budget_disabled` / `unsupported`).
  - Per-probe circuit breaker (`3` fails -> exponential open up to `1 h` -> `half_open` trial).
  - Self-healing tmpfs cache keyed on `boot_id`, `pkg_db_mtime`, pure Lua 5.1 FNV-1a config hash, USB signature, and TTL.
  - Package-manager-aware `PKG_MAP` (`apk add` vs `opkg install` + OpenWrt 25.12 no-`apk upgrade` safety note).
  - Dynamic `capabilities.v1` JSON manifest & UI layout (`nav`, `dash_tiles`, `metrics_sections`, `settings_cards`, `device_actions`) via `GET /api/x?op=caps` and `GET /api/x?op=caps_refresh`.
- **5-Tier RAM/CPU/Flash-Wear Budget Engine** ([`budget.lua`](router/lib/jiospidown/budget.lua)):
  - `T0_survival (<=64MB)` → `T4_workstation (>=769MB/x86)`.
  - Wear-class auto-storage (`ram_only` / `ram` / `flash` / `usb` / `disk`).
  - `MemAvailable` hysteresis pressure governor (`normal` ↔ `elevated` ↔ `critical` ↔ `emergency`, 30 s recovery dwell).
- **New Universal Probes (`router/lib/jiospidown/probes/`):**
  - `runtime_env.lua` (Lua/ucode, BusyBox applets, CA certs, clock, arch, kernel)
  - `distro_id.lua` (single+double-quoted `/etc/openwrt_release`, ImmortalWrt / iStoreOS / GL.iNet / TurrisOS forks)
  - `switch_topo.lua` (`DSA` / `swconfig` / `multi_nic` / `single_nic_vlan` / `usb_only`)
  - `wifi_iwinfo.lua` (fills missing slot in `caps.lua`; separates zero-Wi-Fi `unsupported` from missing `iw`)
  - `wifi_caps.lua` (6 GHz `Band 4`, Wi-Fi 7 `EHT320` / MLO, `802.11s`, `802.11k/v/r`)
  - `qos_probe.lua` (`sqm`/`cake`/`qosify`/`nft-qos` + HW offload bypass conflict warning)
  - `vpn_probe.lua`, `dns_extras.lua`, `modem_probe.lua`
- **Bug Fixes Found During Audit:**
  - `probes/wifi_iw.lua`: fixed 6 GHz misclassification using `putil.band(mhz)`.
  - `probes/fw_iptables.lua`: suppressed `iptables-nft` wrapper false positive on `fw4` routers.
  - `routertools.lua`: fixed `st.total_bytes`/`st.free_bytes` -> `st.total`/`st.free` and replaced `wget||uclient-fetch` shell call with `sys.http()`.
  - `uplinks.lua`: removed BusyBox-unsafe `dmesg | tail -n 120` pipe.
  - `voice.lua`: removed hardcoded `/mnt/sda5` binary path.
- **Schema & Unit Tests:** `docs/schema/capabilities.v1.schema.json`, `tests/unit/cap_graph_test.lua`, `tests/unit/budget_test.lua`.

## Next Phase (Phase 2)
- Wire `router/www/model.js` + `app.js` to consume `op=caps` dynamically (hide `Radios` on no-Wi-Fi routers, auto-pack mobile 4+More rail, Settings → Capabilities matrix card).
- Add the 7 simulated replay fixtures (`mips-64mb-swconfig-fw3`, `armv7-256mb-dsa-ath10k`, `mt7986-512mb-ax6000-wed`, `x86-4gb-nowifi-multinic`, `wifi7-triband-6g-mlo`, `wwan-5g-mm-glinet`, `pppoe-sqm-adguard-conflict`).
- Add `jiospidown doctor --fingerprint` anonymous hardware report export and expanded VPN/PPPoE/modem secret redaction.
