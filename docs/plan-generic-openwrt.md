# Plan: jiospidown on any OpenWrt router

Branch: `generic-openwrt`. Status: plan only, no code changed. Written 2026-12-07; revised the same day with the first-run onboarding design (section 16), remote access and cloud sync (section 17), the rename to `jiospidown` everywhere (section 12.2) and the owner's answers (section 18).

## 0. Summary

jiospidown today is one 1,776-line Lua file that assumes one router (Airtel AOT5222ZY). The plan splits it into four layers, without a rewrite and without changing language:

1. **Probes** read one data domain each (system, network, Wi-Fi, hosts, flows, DNS, ad block, firewall, crash). Several probes can exist per domain; one is chosen at startup by capability detection.
2. **Normalizer** turns probe output into one versioned schema (`schema: 2`), with a `caps` object saying what this router can and cannot report.
3. **Analytics** (apps, "using now", history, insights, map, events) read only normalized data.
4. **API and UI** read only the schema and hide or grey out what `caps` says is missing.

Key decisions (details and reasons below):

| Decision | Choice |
|---|---|
| Language | Stay on Lua 5.1. It is the only runtime present on both routers. |
| HTTP on generic OpenWrt | A private `uhttpd` instance run by procd, calling `api.lua` as CGI. `tcpsvd` is not in stock OpenWrt busybox. |
| HTTP on Airtel | Unchanged: `tcpsvd` + `httpd.lua`. |
| Config | UCI `/etc/config/jiospidown`; the same UCI syntax in a plain file for firmware without usable UCI. |
| Wi-Fi baseline | `iw` (always installed with cfg80211), enriched by `hostapd` ubus. `iwinfo` is not guaranteed on 25.12. |
| Device list | All LAN hosts (Wi-Fi and wired), not only Wi-Fi stations as today. |
| Byte accuracy | Measured at runtime (conntrack vs interface counters), not assumed from the chipset. |
| Source tree | Keep `router/` as the source root so the Airtel build and deploy path does not move. |
| Naming | `jiospidown` only, everywhere, including the Airtel install. The `netdash` name is removed by a one-time, reversible rename in phase 1 (section 12.2). |
| First run | A setup wizard (browser or `jiospidown setup`) driven by one detection engine. Nothing is recorded until it is finished. Section 16. |
| First-run login | A one-time setup code printed by the installer, or a LuCI admin session. |
| Public defaults | Per-device site lists off, cloud sync off, capture off. USB storage preferred when present. |
| Supported versions | OpenWrt 24.10 and 25.12. |
| Licence | MIT, with attribution for the geo data. Brand logos ship in the main package; coloured initials only for apps without a logo. |
| Remote access | Guided Tailscale and Cloudflare Tunnel set-up from Settings, after setup. A tunnel is not marked configured until a check shows Cloudflare Access in front of it. Section 17. |
| Cloud sync | One queue, pluggable destinations: libSQL (Turso or self-hosted), signed webhook, Prometheus `/metrics`. Three privacy levels; default is totals only. |

Twelve phases, about 64 working days in total. The first public preview is the end of phase 9 (53 days); phases 10 and 11 are the next release. Airtel keeps working after every phase, and phases 0 to 4 need no new hardware.

## 1. What was checked, and what was not

Checked against OpenWrt source on 2026-12-07 (branch `openwrt-25.12` unless noted):

| Fact | Source |
|---|---|
| `v25.12.6` is the newest tag. | openwrt/openwrt tags |
| JioRouter AX6000 JIDU6101 is a supported device in 25.12 (not in 24.10). Packages: `kmod-usb3 kmod-mt7915e kmod-mt7986-firmware mt7986-wo-firmware`. Kernel 6.12. | `target/linux/mediatek/image/filogic.mk`, `dts/mt7986a-jiorouter-ax6000-jidu6101.dts` |
| A ramoops patch for MT7986A exists, so `/sys/fs/pstore` should work on the Jio. | `patches-6.12/194-dts-mt7968a-add-ramoops.patch` |
| Stock busybox has no `tcpsvd`, no `httpd`, no `nohup`. It has `nc`, `awk`, `du`, `flock`, `setsid`, `nice`, `ping`. | `package/utils/busybox/Config-defaults.in` |
| `lua` (5.1), `luci-lib-nixio` and `luci-lib-jsonc` are still packaged for 25.12. So are `libubus-lua`, `libuci-lua`, `libiwinfo-lua`. | openwrt `package/utils`, luci `libs/` |
| A default LuCI install (`luci-light`) pulls `uhttpd`, `uhttpd-mod-ubus`, `rpcd-mod-rrdns`, and no Lua. | luci `collections/luci-light/Makefile` |
| `uhttpd-mod-lua` and `uhttpd-mod-ucode` exist as packages. | `package/network/services/uhttpd/Makefile` |
| `ucode` exists as a package in upstream 22.03. | `package/utils/ucode/Makefile@openwrt-22.03` |
| The fw4 flowtable is declared with `counter;`, and with `flags offload;` when `flow_offloading_hw` is set. | firewall4 `templates/ruleset.uc` |
| `nf_conntrack_acct=1` is the default. | `package/kernel/linux/files/sysctl-nf-conntrack.conf` |
| dnsmasq UCI: `logqueries` becomes `--log-queries=extra`; a `logfacility` file path is created and mounted read-write into the dnsmasq jail; `addnhosts` and `addnmount` lists exist; `confdir` defaults to `/tmp/dnsmasq.<cfg>.d`. | `dnsmasq.init` |
| `kmod-cfg80211` depends on `iw`. `iwinfo` is only pulled when the ucode Wi-Fi scripts are not used. | `package/kernel/mac80211/Makefile` |
| ubus `iwinfo`: `devices info scan assoclist freqlist txpowerlist countrylist survey phyname`. Assoc entries carry bytes, packets, retries, signal, noise, rate, inactive, connected time. | rpcd `iwinfo.c` |
| ubus `hostapd.<ifname>`: `get_clients` (bytes, packets, rate, signal, airtime), `get_status`, `del_client`, `list_bans`. | hostapd `ubus.c` |
| ubus `luci-rpc`: `getNetworkDevices getWirelessDevices getHostHints getDUIDHints getBoardJSON getDHCPLeases`; ubus `luci`: `getConntrackList getRealtimeStats getFeatures getMountPoints`. | luci `rpcd-mod-luci`, `luci-base` |
| `nlbwmon` is in the 25.12 packages feed. | openwrt/packages `net/nlbwmon` |
| AdGuard Home `GET /control/querylog` takes `older_than`, `limit`, `search`; items have `time`, `client`, `question`, `answer`, `reason`, `status`, `cached`, `upstream`, `rules`, `elapsedMs`. | AdGuardHome `openapi/openapi.yaml` |

Not checked. Each needs a look on a real device before the phase that depends on it:

- **Airtel firmware:** whether `uci`, `ubus`, `ucode`, `nft` and `iw dev` (listing form) exist, and whether `/etc/config` is usable. `install.sh` writes `/etc/rc.local` and `/etc/cf-dns.sh` and both survive reboots, so `/etc` is writable in some form. Read-only check to run: `which uci ubus ucode nft conntrack tcpdump; ls /etc/config; iw dev; ubus list`.
- **Hardware offload byte counts on MT7986:** whether conntrack counters, `pppoe-wan` counters and per-station counters stay correct with hardware flow offload and WED turned on. I believe PPE flow accounting feeds conntrack on kernel 6.12, but I did not confirm it. Section 8 makes this a runtime measurement so the answer does not have to be known in advance.
- **`uclient-fetch` POST support** (`--post-file`, `--header`) for the Turso upload on generic routers. The Airtel path (`openssl s_client`) stays as the fallback.
- **luci.jsonc null handling** (whether a null sentinel exists). The schema avoids depending on it.
- **`kmod-mac80211-hwsim` on x86 images** for the QEMU Wi-Fi test.
- **Stock Jio interface names** (`phy0-ap0`, `br-lan`, `wan` or `pppoe-wan`). The names come from current OpenWrt conventions; the probes discover names instead of assuming them.

## 2. Architecture

```
                    ┌──────────────────────── jiospidownd.lua (main loop) ───────────────────────┐
 /proc, ubus, iw,   │  probes/*  ──raw──▶  normalize.lua  ──schema v2──▶  analytics/*          │
 UCI, dnsmasq log,  │     ▲                     ▲                             │                │
 AdGuard API, ...   │  caps.lua (detect once, re-check every 5 min)           ▼                │
                    │  profiles/* (pick probes, vendor extras)        store.lua (RAM/flash/USB)│
                    └────────────────────────────────────────────────────────┬─────────────────┘
                                                                             ▼
 browser ──▶ uhttpd (generic) or tcpsvd+httpd.lua (Airtel) ──▶ api.lua ──▶ run_dir/state.json
                                            actions ──▶ run_dir/cmd/*.json ──▶ jiospidownd (root)
```

Rules that keep the layers honest:

- A probe returns plain Lua tables in the shapes of section 4. It never touches history, names, events or JSON output.
- Analytics never call `io.popen`, read `/proc`, or mention an interface name. They receive a `sample` table per tick.
- Only `sys.lua` may `require "nixio"` or `"luci.jsonc"`. Everything else goes through it. This is what makes a later port (ucode, or Lua with libubox) a one-file job, and what lets tests run on a Mac.
- Nothing outside `profiles/airtel_aot5222zy.lua` and `vendor/airtel/` may contain the strings `ppp111`, `br0`, `192.168.1.`, `ccctest`, `rtk_wifi6`, `wlan0`, `RTW`, `Airtel`, `/tmp/app`. A CI grep enforces it.

### 2.1 Directory layout

`router/` stays the source root. On Airtel it unpacks to `/tmp/app/jiospidown` (renamed from `/tmp/app/netdash` in phase 1). The OpenWrt package installs the same files to `/usr/lib/jiospidown` and `/usr/share/jiospidown/www`.

```
router/
  jiospidownd.lua                 main loop: config, caps, tick, save, stop  (collector.lua becomes a 5-line shim)
  api.lua                      CGI-style API (both servers call it)
  httpd.lua                    tcpsvd handler (vendor installs only)
  probe.lua adblock.sh turso-send.sh       unchanged helpers, paths from config
  lib/jiospidown/
    sys.lua                    readf, writef, sh, now, sleep, stat, dir, json, ubus(), uci(), replay hooks
    config.lua                 load + validate config, auto-detect defaults
    caps.lua                   probe selection; the runtime `caps` object (a reduction of the doctor report)
    doctor.lua  doctor_text.lua   detection engine and its wording (section 16.3)
    setup.lua                  draft validation, plan, apply; used by the wizard, the CLI and Settings
    migrate.lua                config and data version migrations
    health.lua                 baseline comparison, `state.health[]`
    schema.lua                 SCHEMA = 2, field defaults, light runtime validator (debug builds)
    normalize.lua              probe output -> schema v2 objects
    store.lua                  storage tiers, atomic writes, write accounting
    probes/
      system_proc.lua  system_ubus.lua
      net_ubus.lua     net_proc.lua
      wifi_iw.lua      wifi_hostapd.lua   wifi_iwinfo.lua
      hosts_neigh.lua  hosts_leases.lua   hosts_fdb.lua
      flows_procfs.lua flows_nlbwmon.lua
      dns_dnsmasq.lua  dns_adguard.lua    dns_none.lua
      adblock_hosts.lua adblock_adguard.lua
      fw_iptables.lua  fw_nft.lua
      crash_pstore.lua
      replay.lua                           plays recorded command output (tests, UI dev)
    analytics/
      apps.lua        APPMAP, appof(), background()          (collector.lua 368-494)
      dnsstate.lua    per-IP lookups, ip->name, decay        (495-519, 545-628)
      using.lua       "using now" from flows + lookups       (630-682 analysis half, 1420-1448)
      devices.lua     per-device rates, events, offline      (1363-1508)
      history.lua     h1/d1/w1/m1 buckets, today             (42-78, 1205-1241)
      days.lua        days/*.json                            (520-544)
      events.lua      event ring
      insights.lua    outages, ping, time in apps            (706-835)
      geo.lua geoprobe.lua                                   (836-1203)
      mdns.lua cast.lua                                      (1243-1333, 1470-1498)
      blackbox.lua    ring + flush policy                    (1335-1362, 157-198)
    sync/
      queue.lua levels.lua sink_libsql.lua sink_webhook.lua metrics.lua sha256.lua    (collector.lua 80-129, generalised; section 17.5)
    remote/
      tailscale.lua cloudflare.lua verify.lua pins.lua                               (section 17.2-17.4)
    profiles/
      generic.lua
      airtel_aot5222zy.lua
    vendor/airtel/
      sshguard.lua  rebootlog.lua  klog.lua  cf-dns.sh
  www/                         UI; gains model.js (the only file that knows the schema) setup.js (the wizard) and remote.js (Settings → Remote access)
packaging/
  openwrt/jiospidown/             Makefile, files/{jiospidown.init,jiospidown.config,jiospidown.defaults,jiospidown.keep}
  openwrt/luci-app-jiospidown/    menu entry, ACL
  tarball/                     install.sh start.sh stop.sh uninstall.sh (today's scripts, parameterised), rename-from-netdash.sh
tests/
  run.lua  unit/*.lua  fixtures/<device>/...  golden/
docs/
  schema.md  schema/state.v2.schema.json  profiles.md  hardware.md
dev/
  mock.py  fixtures/  capture.sh  gen-hardware.lua
.github/
  ISSUE_TEMPLATE/router-report.yml  pull_request_template.md
LICENSE                        MIT
```

Lua 5.1's 200-local and 60-upvalue limits, which the current file works around with the `insx` table and split `step()`, stop mattering once the code is in modules.

## 3. Language and HTTP server

### 3.1 Lua or ucode

| | Lua 5.1 + nixio + jsonc | ucode |
|---|---|---|
| Airtel (vendor 22.03) | Present, in use today. | Unknown. Upstream 22.03 has it as a package, but the root filesystem is full and read-only, so if the vendor left it out it cannot be added. |
| OpenWrt 25.12 | Not installed by default. Three small packages, all still in the feeds. | Installed by default, with `ubus`, `uci`, `fs`, `nl80211`, `rtnl` modules. |
| Existing code | 2,100 lines work today. | Full rewrite, including the binary geo lookup and mDNS parser. |
| Long-term risk | LuCI no longer needs Lua, so `luci-lib-nixio` could be dropped in a future release. | None; it is where OpenWrt is going. |

**Recommendation: stay on Lua 5.1.** A rewrite would stall the project for weeks and could strand the Airtel install. The long-term risk is contained by the `sys.lua` rule: nixio is used for about ten things (time, sleep, stat, dir, poll, UDP and TCP sockets, non-blocking `/dev/kmsg`, kill, getpid). If nixio disappears, `sys.lua` gets a second backend. When `libubus-lua` and `libuci-lua` are installed, `sys.ubus()` and `sys.uci()` use them; otherwise they shell out to `ubus call` and `uci show`, cached per tick.

Package dependencies on generic OpenWrt: `lua luci-lib-nixio luci-lib-jsonc`. Recommended, not required: `libubus-lua libuci-lua`. Optional by feature: `tcpdump-mini` (capture), `nlbwmon` (accounting fallback), `ca-bundle` (downloads, usually present).

### 3.2 HTTP serving

| Option | Verdict |
|---|---|
| Keep `tcpsvd` + `httpd.lua` everywhere | Not possible. Stock busybox is built without `tcpsvd`. |
| **Private `uhttpd` instance, `api.lua` as CGI** | **Recommended for generic.** `uhttpd` is already installed with LuCI. No extra package. `api.lua` is already written CGI-style (`Status:` header, `QUERY_STRING`, `REMOTE_ADDR`). The URL stays `/api/x?op=...`. |
| Same instance with `uhttpd-mod-lua` | Later optimisation. Saves a process start per request; costs one more package. |
| Routes inside the main LuCI uhttpd | Offered as an option (`option server 'luci'`): UI at `/jiospidown/`, API at `/cgi-bin/jiospidown`. Gives HTTPS and port 80 for free, but ties jiospidown to LuCI's port and makes a non-root API impossible. |
| rpcd plugin / pure LuCI app | Rejected as the main path. The dashboard would only work inside LuCI's login, and the UI would need a rewrite to LuCI's JS framework. |

The procd service starts two instances: `jiospidownd` and `uhttpd -f -h /usr/share/jiospidown/www -x /api -p <lan-ip>:<port> -T 30 -n 8`, with `www/api/x` a three-line Lua script that runs `api.lua`. On Airtel nothing changes; `httpd.lua` keeps its `/proc/net/tcp` trick for the client address.

`api.lua` gets the client address from `REMOTE_ADDR` on both servers. The index-page script versioning that `httpd.lua` does (`?v=<mtime>`) moves into a build step for the package (`build.sh` stamps the file names), so both servers serve the same HTML.

## 4. Probe interfaces

Every probe module exports `detect(ctx)` and `new(ctx)`. `detect` returns a score (0 = unusable) and a short reason. `caps.lua` picks the highest score per domain unless the config pins one. `ctx` holds `cfg`, `sys` and the already-chosen probes.

All functions return `nil, reason` on failure and never raise; the main loop also wraps each in `pcall`.

```lua
-- system
sys_p:board()        -> { model, vendor, firmware, openwrt, target, soc, kernel, hostname }
sys_p:sample()       -> { cpu_total, cpu_idle, mem_total, mem_avail, load1, uptime, temp_c }   -- jiffies, bytes, s
sys_p:storage(paths) -> { [path] = { total, used, free } }                                     -- bytes

-- network
net_p:topology()     -> { wan = { ifname, l3_ifname, phys_ifname, proto, up, since, ip4, ip6, prefix6, gateway, peer, dns = {} },
                          segments = { { id, ifname, role, ip4, cidr4, prefixes6 = {} } } }
net_p:counters()     -> { [ifname] = { rx_bytes, tx_bytes, rx_packets, tx_packets } }

-- Wi-Fi
wifi_p:radios()      -> { { id, phy, band, channel, freq_mhz, width_mhz, txpower_dbm, noise_dbm, standard,
                            bss = { { ifname, ssid, bssid, segment, hidden } } } }
wifi_p:stations()    -> { [mac] = { ifname, radio, ssid, band, signal, signal_avg, noise, rx_bytes, tx_bytes,
                                    tx_packets, tx_retries, tx_failed, rx_rate, tx_rate, inactive_ms, connected_s,
                                    standard, nss, links = nil } }                             -- rates in bits/s
wifi_p:station(mac)  -> one entry, fresh (for the coverage page)
wifi_p:kick(mac)     -> true | nil, reason

-- hosts
hosts_p:neighbours() -> { { mac, ip, family, ifname, state } }          -- ARP + IPv6 neighbours, all segments
hosts_p:leases()     -> { { mac, ip, hostname, expires, duid, source } } -- dnsmasq, odhcpd, /etc/hosts, AdGuard
hosts_p:ports()      -> { [mac] = port_ifname }                          -- bridge FDB; nil when not a DSA switch

-- flows
flows_p:scan(fn)     -- calls fn{ proto, src, sport, dst, dport, bytes_out, bytes_in, offloaded } per conntrack entry
flows_p:limits()     -> { count, max }
flows_p:offload()    -> { software, hardware, wed }                       -- booleans or nil = unknown
flows_p:host_bytes() -> { [mac] = { rx_bytes, tx_bytes } } | nil          -- nlbwmon only

-- DNS (returns only events newer than the last call)
dns_p:poll()         -> { { ts, kind, client, name, qtype, value, id } }
                        -- kind: query | answer | cname | blocked | cached | forwarded | failed
dns_p:status()       -> { logging, source, covers_all_clients, note }
dns_p:setup(on)      -> true | nil, reason, needs_restart                 -- never restarts DNS on its own

-- ad block
ab_p:status()        -> { on, count, updated, busy, msg, allow = {}, managed }   -- managed=false: read-only (AdGuard)
ab_p:set(on)  ab_p:update()  ab_p:allow(domain, bool)

-- firewall (device block)
fw_p:sync(macs)      -- make the block set equal to this list (startup, reload)
fw_p:block(mac)  fw_p:unblock(mac)

-- crash
crash_p:reboots(since) -> { { ts, kind, text } }       -- kind: crash | power | reboot | restart
crash_p:last_crash()   -> { text, module, fn, raw_path } | nil
crash_p:klog(msg)      -> keep(bool), disconnect(bool) -- which kernel lines go in the black box

-- vendor extras (optional, from the profile)
vendor:tick(t, sample) -> { [name] = table }           -- appears under state.vendor
vendor:events()        -> extra event sources
```

Which probe covers which platform:

| Domain | Generic OpenWrt (first choice, then fallback) | Airtel |
|---|---|---|
| system | `system_ubus` (`ubus call system board/info`), then `system_proc` | `system_proc` + profile board strings |
| network | `net_ubus` (`network.interface dump`, `network.device status`), then `net_proc` (default route, `ip addr`) | `net_proc` with profile hints (`ppp111`, `br0`) |
| Wi-Fi | `wifi_hostapd` (ubus `hostapd.*`, discovery via `network.wireless status`) with `wifi_iw` filling gaps; `wifi_iwinfo` if present | `wifi_iw` with profile ifnames |
| hosts | `hosts_neigh` + `hosts_leases` (`/tmp/dhcp.leases`, `ubus call dhcp ipv6leases`, `luci-rpc getHostHints`) + `hosts_fdb` | `hosts_neigh` + `/etc/hosts` reader |
| flows | `flows_procfs`; `flows_nlbwmon` as optional per-host byte source | `flows_procfs`, bytes marked unusable |
| DNS | `dns_dnsmasq` (UCI-managed), `dns_adguard`, or `dns_none` | `dns_dnsmasq` with `vendor/airtel/cf-dns.sh` owning the config file |
| ad block | `adblock_hosts` (UCI `addnhosts`), or `adblock_adguard` | `adblock_hosts` (file kept in place by `cf-dns.sh`) |
| firewall | `fw_nft` (own `table inet jiospidown`, untouched by fw4 reloads) | `fw_iptables` (`JIOSPIDOWN_BLOCK` chain; renamed in place from `NETDASH_BLOCK`) |
| crash | `crash_pstore`, boot-time gap detection | `crash_pstore` + `rebootlog` + `klog` |

`flows_procfs` needs `/proc/net/nf_conntrack`. If a firmware lacks it, the probe scores 0 and the UI loses "Live connections" and connection-based "using now"; a `conntrack -L` probe can be added later.

## 5. The normalized schema (v2)

Full reference will live in `docs/schema.md` with a JSON Schema file next to it. This section fixes the shape.

### 5.1 Conventions

- `schema` is an integer. Adding a field does not change it. Renaming, removing or changing the meaning or unit of a field does.
- **Units are in the name:** `_bps` bits per second, `_bytes`, `_ms`, `_s`, `_dbm`, `_mhz`, `_pct` (0 to 100), `_c`. Times named `ts`, `since`, `first_seen`, `last_seen`, `updated` are Unix seconds, UTC, integers.
- **Unknown is `null` or absent, never `0` or `""`.** The UI treats absent and `null` the same. `0` always means a measured zero.
- MAC addresses are lower-case, colon-separated. A device's identity is its MAC (the MLD address for multi-link devices).
- Bands are the strings `"2.4"`, `"5"`, `"6"`.
- Lua encodes an empty table as either `[]` or `{}`. Consumers must accept both for any collection. The validator normalises before checking.
- Direction is always from the device's point of view: `down_bps` is toward the device, `up_bps` away from it. For the WAN, `down` is from the internet.
- Compact tuple arrays (history series, events, flows) keep today's layout to save bytes, and are documented per field.

### 5.2 Example

```json
{
  "schema": 2,
  "ts": 1796812345,
  "interval_s": 2,
  "you": { "ip": "192.168.1.15", "mac": "7e:29:99:fd:af:e5" },

  "caps": {
    "profile": "generic",
    "wifi":      { "ok": true,  "src": "hostapd+iw" },
    "wifi_retries": { "ok": true, "src": "iw" },
    "wired_hosts":  { "ok": true, "src": "neigh+fdb" },
    "host_rates":   { "ok": true, "src": "station,port", "wired": "port" },
    "flows":     { "ok": true,  "src": "procfs" },
    "flow_bytes":   { "ok": true, "coverage_pct": 97, "offload": { "software": true, "hardware": false, "wed": false } },
    "dns":       { "ok": true,  "src": "dnsmasq", "all_clients": true },
    "dns_blocked":  { "ok": true },
    "adblock":   { "ok": true,  "src": "hosts", "managed": true },
    "block":     { "ok": true,  "src": "nft" },
    "capture":   { "ok": false, "why": "tcpdump_missing" },
    "crash":     { "ok": true,  "src": "pstore" },
    "mdns":      { "ok": true },
    "geo":       { "ok": false, "why": "geo_db_missing" },
    "sync":      { "ok": false, "why": "not_configured" },
    "ipv6":      { "ok": true },
    "vendor":    []
  },

  "router": {
    "model": "JioRouter AX6000 (JIDU6101)", "soc": "MediaTek MT7986A", "firmware": "OpenWrt 25.12.6",
    "kernel": "6.12.x", "hostname": "OpenWrt", "uptime_s": 86400,
    "cpu_pct": 3.1, "load1": 0.08, "temp_c": 48.5,
    "mem_total_bytes": 520093696, "mem_avail_bytes": 401604608,
    "conntrack": { "count": 812, "max": 16384 },
    "cpu_hist": [3.1, 2.8], "mem_hist": [22.8, 22.8],
    "storage": [
      { "role": "data", "path": "/srv/jiospidown", "tier": "flash", "total_bytes": 146800640, "free_bytes": 120000000 },
      { "role": "run",  "path": "/tmp/jiospidown", "tier": "ram",   "total_bytes": 260046848, "free_bytes": 255000000 }
    ],
    "self": { "collector_rss_bytes": 9400000, "httpd_rss_bytes": 1200000,
              "data_bytes": 4100000, "run_bytes": 600000, "written_today_bytes": 2300000 }
  },

  "wan": {
    "ifname": "pppoe-wan", "phys_ifname": "wan", "proto": "pppoe", "up": true, "since": 1796726000,
    "ip4": "203.0.113.7", "ip6": "2001:db8::7", "prefix6": "2001:db8:1200::/56", "peer": "203.0.113.1",
    "isp": "Example Fibre",
    "down_bps": 18400000, "up_bps": 920000,
    "today_rx_bytes": 9123456789, "today_tx_bytes": 812345678,
    "spark_down_mbps": [18.4, 12.0],
    "latency_ms": { "cloudflare": 4.2, "google": 5.9, "isp": 1.8 }
  },

  "lan": {
    "segments": [
      { "id": "lan",   "ifname": "br-lan",   "role": "lan",   "ip4": "192.168.1.1", "cidr4": "192.168.1.0/24" },
      { "id": "guest", "ifname": "br-guest", "role": "guest", "ip4": "192.168.5.1", "cidr4": "192.168.5.0/24" }
    ]
  },

  "radios": [
    { "id": "radio1", "phy": "phy1", "band": "5", "channel": 36, "freq_mhz": 5180, "width_mhz": 160,
      "txpower_dbm": 23, "noise_dbm": -92, "standard": "ax", "wifi_tx_bps": 21000000,
      "bss": [ { "ifname": "phy1-ap0", "ssid": "Home", "bssid": "aa:bb:cc:00:00:01", "segment": "lan", "stations": 7 },
               { "ifname": "phy1-ap1", "ssid": "Home-guest", "bssid": "aa:bb:cc:00:00:02", "segment": "guest", "stations": 1 } ] }
  ],

  "devices": [
    { "mac": "7e:29:99:fd:af:e5", "ip4": "192.168.1.15", "ip6": ["2001:db8:1200::a1"],
      "host": "Pixel-9", "name": "Rohit's phone", "segment": "lan",
      "first_seen": 1796000000, "blocked": false,
      "link": { "type": "wifi", "radio": "radio1", "ifname": "phy1-ap0", "ssid": "Home", "band": "5", "channel": 36,
                "signal_dbm": -54, "noise_dbm": -92, "tx_rate_bps": 1201000000, "rx_rate_bps": 960000000,
                "retry_pct": 4.5, "inactive_ms": 20, "connected_s": 5400, "standard": "ax" },
      "down_bps": 2100000, "up_bps": 180000, "rate_src": "station",
      "spark_down_mbps": [2.1, 1.9],
      "act": [0.4, 1.2], "sig_hist": [-55, -54],
      "dns": { "domains": [["i.instagram.com", 60]], "apps": [["Instagram", 60]], "blocked_today": 12 },
      "flows": [["i.instagram.com", "tcp", 443, 182000, "Instagram"]],
      "using": { "apps": [["Instagram", 3, 1796812340, 0]], "sites": [], "ips": 2, "p2p": null, "cast": null, "castto": null },
      "mdns": null },
    { "mac": "f8:ab:05:93:25:3c", "ip4": "192.168.1.11", "host": "desktop", "segment": "lan",
      "link": { "type": "wired", "port": "lan2", "speed_mbps": 1000 },
      "down_bps": 190000000, "up_bps": 4000000, "rate_src": "port" }
  ],
  "offline": [ { "mac": "…", "last_seen": 1796800000, "name": null, "ip4": "192.168.1.7", "blocked": false } ],

  "wifi_health": { "retry_hist": { "5": [0,0,0,1,2,3,9], "2.4": [0,0,0,0,1,1,2] } },

  "dns": { "source": "dnsmasq", "logging": true, "today": { "queries": 48211, "cached": 20111, "forwarded": 26000, "failed": 12, "blocked": 2088 },
           "apps": [["YouTube", 311]] },
  "adblock": { "on": true, "managed": true, "count": 79812, "updated": 1796780000, "busy": false, "msg": null,
               "allow": ["example.com"], "blocked_today": 2088, "top": [["doubleclick.net", 140]] },

  "feed": [[1796812340, "192.168.1.15", "i.instagram.com", "tcp", 443, 1820]],
  "history": { "h1": {"d":[],"u":[],"w":[],"c":[]}, "d1": {}, "w1": {}, "m1": {},
               "totals": { "h1": { "rx_bytes": 0, "tx_bytes": 0, "wifi_bytes": 0, "span_s": 3600 } } },
  "days": ["2026-12-06", "2026-12-07"],
  "events": [[1796812000, "7e:29:99:fd:af:e5", "join", "Connected to Home at -54 dBm on channel 36."]],
  "sync": { "sinks": [] },
  "setup": { "state": "complete", "topology": "router", "tier": "full" },
  "health": [ { "id": "offload_hides", "level": "warn", "since": 1796800000,
                "text": "Hardware offload is hiding traffic from the counters. Per-app data is estimated.",
                "fix": "Settings → Health", "action": null } ],
  "vendor": {}
}
```

On Airtel the same document has `caps.profile = "airtel-aot5222zy"`, `caps.flow_bytes = { ok: false, why: "hw_fastpath" }`, `caps.wired_hosts.ok = true` (new for Airtel too), `caps.vendor = ["ssh_guard", "reboot_log"]`, and `vendor.ssh_guard = { ok, listening, iface, type, port, firmware, checked }` (today's `router.ssh`).

### 5.3 Field table (top level and the parts that change)

| Field | Type | Meaning | v1 name |
|---|---|---|---|
| `schema` | int | Schema version, 2. | `v` |
| `interval_s` | number | Sampling interval in effect when this was built. | new |
| `you` | object or null | Requesting client's IP and MAC, added by `api.lua`. | `you` (string) |
| `caps.<feature>.ok` | bool | Whether the feature has data on this router. | new |
| `caps.<feature>.src` | string | Which probe supplies it. Shown in Settings. | new |
| `caps.<feature>.why` | string | Machine-readable reason when `ok` is false. The UI maps it to a sentence. | new |
| `caps.flow_bytes.coverage_pct` | number or null | Share of WAN bytes that conntrack counted over the last 5 minutes. | new |
| `router.firmware` | string | Firmware name and version. | `router.fw` |
| `router.mem_*_bytes` | int | Was kB. | `mem_total`, `mem_avail` |
| `router.storage[]` | array | One entry per directory jiospidown writes to, with its tier. | `flash`, `ramdisk` (kB) |
| `router.self.written_today_bytes` | int | Bytes jiospidown wrote to durable storage today. | new |
| `wan.phys_ifname` | string or null | Device under a PPPoE or VLAN interface; counters are read here when offload is on. | new |
| `wan.isp` | string or null | Config value, else the owner of the WAN address from the geo table. | hard-coded "Airtel Fiber" |
| `wan.latency_ms` | object | Keys `cloudflare`, `google`, `isp`. | `wan.lat.{cf,g,isp}` |
| `lan.segments[]` | array | Every local bridge or interface that has clients. | hard-coded `192.168.1.*` |
| `radios[].bss[]` | array | One entry per SSID on the radio. | one SSID per radio |
| `devices[].link.type` | `"wifi"`, `"wired"`, `"unknown"` | How the device is attached. | Wi-Fi only |
| `devices[].link.*` | object | Wi-Fi fields moved here; rates in bits/s (were Mbps). | `band, channel, ssid, sig, link_tx, link_rx, retry, inactive, conn` |
| `devices[].rate_src` | `"station"`, `"port"`, `"flows"`, `"nlbwmon"`, null | Where `down_bps`/`up_bps` came from. Null means no rate is available. | new |
| `devices[].ip6` | array | Current IPv6 addresses. | new |
| `devices[].segment` | string | `lan.segments[].id`. | new |
| `devices[].dns` | object | `domains`, `apps`, `blocked_today`. | `doms`, `apps`, `blk` |
| `devices[].mdns` | object or null | `name`, `model`, `maker`, `services`. | `md {n,m,mf,s}` |
| `wifi_health.retry_hist` | object by band | Seven-bin histogram, any band key. | `retry` |
| `dns.today` | object | Counters grouped. | flat `today, cached, fwd, fail` |
| `history.totals.*` | object | `rx_bytes`, `tx_bytes`, `wifi_bytes`, `span_s`. | `hist.tot.{rx,tx,w,span}` |
| `wans[]` | array | One entry per WAN-role interface, same shape as `wan`. `wan` is the primary one. Omitted with a single WAN. | new |
| `setup` | object | Setup state, topology (`router`, `ap`, `unknown`) and hardware tier. | new |
| `health[]` | array | Things that regressed since setup; drives the banner. Section 16.8. | new |
| `devices[].dns.domains` | array or absent | Absent when per-device site lists are off (the public default). App totals remain. | `doms` |
| `vendor` | object | Free-form per profile; the UI renders only keys it knows. | `router.ssh` |

Unchanged in shape: `feed`, `events`, `days`, `history.{h1,d1,w1,m1}`, `using`, `adblock`, `sync`. The on-disk files (`hist.json`, `days/*.json`, `ins.json`) and the Turso tables keep their current formats; they are internal, and changing them would break history on Airtel for no gain. `ins.json` gets `home_org` (the ISP name) so the map stops comparing against the literal "Airtel".

## 6. Configuration

### 6.1 Load order

1. Environment (`JIOSPIDOWN_BASE`, `JIOSPIDOWN_WAN`, `JIOSPIDOWN_ONESHOT`, ...; the `ND_*` names are gone): tests and one-off runs.
2. UCI `/etc/config/jiospidown` when `uci` works.
3. `<base>/jiospidown.conf`, the same UCI syntax, read by a small parser in `config.lua` (about 50 lines; `config`, `option`, `list` only).
4. Profile defaults.
5. Auto-detection for anything still `auto`.

The effective config, with where each value came from, is written to `run_dir/config.json` and shown in Settings. `jiospidown config` prints it on the command line.

Settings changed from the UI are written with `uci set` + `uci commit` when UCI is the source, otherwise by rewriting `jiospidown.conf`. Either way the collector re-reads on its existing `reload` signal.

### 6.2 Example `/etc/config/jiospidown`

```
config jiospidown 'main'
	option enabled '1'
	option config_version '1'
	option router_id ''                # random id made at setup; labels this router in cloud sync
	option profile 'auto'              # auto | generic | airtel-aot5222zy | <file in profiles/>
	option data_dir '/srv/jiospidown'     # durable history; setup prefers a USB mount when one is present
	option run_dir '/tmp/jiospidown'
	option tick_active '2'             # seconds, dashboard open
	option tick_idle '10'              # seconds, nobody watching
	option low_memory 'auto'           # auto: on under 128 MB RAM (no geo map, smaller rings)

config setup 'setup'                   # written by the wizard; see section 16.9
	option state 'new'                 # new | in_progress | complete
	option topology 'router'           # router | ap | unknown
	option tier 'full'                 # full | standard | light

config network 'network'
	option isp_name ''                 # empty = look up the WAN address owner

# One section per interface the user confirmed or added. With none, roles are detected on every start.
config interface
	option name 'wan'                  # netifd logical name, or kernel device when kind is 'device'
	option kind 'logical'
	option role 'wan'                  # wan | lan | guest | uplink | ignore
	option primary '1'

config interface
	option name 'lan'
	option kind 'logical'
	option role 'lan'

config wifi 'wifi'
	option source 'auto'               # auto | hostapd | iwinfo | iw | none
	list ifname ''                     # only for firmware where discovery fails

config dns 'dns'
	option source 'auto'               # auto | dnsmasq | adguard | none
	option manage_dnsmasq '0'          # 1 = jiospidown sets logqueries/logfacility in /etc/config/dhcp
	option adguard_url 'http://127.0.0.1:3000'
	option adguard_user ''
	option adguard_pass_file '/etc/jiospidown/adguard.pass'

config adblock 'adblock'
	option enabled '0'
	option engine 'auto'               # auto | hosts | adguard (read-only status)
	list url 'https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts'
	option refresh_hour '4'

config history 'history'
	option days '31'
	option insights_days '35'
	option events '400'
	option save_minutes '30'

config storage 'storage'
	option mode 'auto'                 # auto | flash | usb | ram
	option write_budget_mb '25'        # per day on flash; over budget, flushes slow down
	option ram_snapshot_hours '6'      # ram mode only
	option blackbox_seconds '300'
	option blackbox_min_seconds '10'

config server 'server'
	option server 'own'                # own (private uhttpd / tcpsvd) | luci (routes in the main uhttpd)
	option port '9080'
	list listen 'lan'                  # segment ids or addresses; never the WAN unless written here
	option auth 'key'                  # key | luci | none (none only with listen on 127.0.0.1)
	option key_file '/etc/jiospidown/key'

config sync 'sync'                     # shared queue; destinations are 'config sink' sections (section 17.7)
	option queue_mb '4'
	option queue_persist '0'
	option history_source 'auto'

config sink
	option id 'turso'
	option type 'libsql'               # libsql | webhook | metrics
	option enabled '0'
	option url ''
	option token_file '/etc/jiospidown/sink-turso.token'
	option level 'aggregate'           # aggregate | devices | full
	option interval '3600'

# 'config remote' sections for Tailscale and Cloudflare Tunnel: section 17.7

config features 'features'
	option mdns '1'
	option geo_map '1'
	option insights '1'
	option blackbox '1'
	option block_devices '1'
	option capture '0'                 # packet capture is off unless switched on here
	option per_device_domains '0'      # off by default: only app totals, no per-device site lists
```

### 6.3 Auto-detected defaults

| Setting | Detection, in order |
|---|---|
| WAN | `ubus call network.interface dump`: the interface holding the default route. Else `ip route show default`. `phys_ifname` from `network.device status` (lower device of a PPPoE or VLAN interface). |
| LAN segments | Logical interfaces that are not the WAN and have an IPv4 address with a DHCP section. Else every bridge with a private address. |
| Wi-Fi interfaces | `ubus call network.wireless status`. Else `iw dev` (all AP-type interfaces). Else the profile's list. |
| DNS source | AdGuard Home answering on its configured URL and owning port 53: `adguard`. Else dnsmasq running: `dnsmasq`. Else `none`. |
| Firewall | `nft` present and `fw4` in use: `fw_nft`. Else `iptables`. |
| Storage mode | A USB or SD filesystem that mounts at boot: `usb` (preferred). NAND/UBIFS or ext4 overlay with 30 MB free: `flash`. Otherwise `ram`. Full rules in section 16.5. |
| Profile | `/tmp/sysinfo/board_name` or `ubus call system board`; a profile's `match()` claims it, else `generic`. |

## 7. Profiles

A profile is a Lua file returning a table:

```lua
return {
  id = "airtel-aot5222zy",
  match = function(sys) ... end,            -- true if this firmware is ours
  defaults = { ... },                       -- config defaults (paths, interface names, server)
  probes = { wifi = "wifi_iw", fw = "fw_iptables", ... },   -- pins; unpinned domains auto-detect
  board = { model = "AOT5222ZY", soc = "Realtek RTL9607F" },
  quirks = { flow_bytes = false, hostname_ignore = { "^Unknown_", "^wlan%d$" } },
  vendor = { "vendor.airtel.sshguard", "vendor.airtel.rebootlog", "vendor.airtel.klog" },
}
```

**`generic`**: no pins, no vendor modules, everything auto-detected.

**`airtel-aot5222zy`**: holds everything that is true only of this router.

| Vendor-only piece | Where it goes | Notes |
|---|---|---|
| SSH guard (`ccctest`, dropbear restart, host-key copy, firmware-change event) | `vendor/airtel/sshguard.lua` | Unchanged logic. Appears as `vendor.ssh_guard`; the Settings card renders only when the key exists. |
| `/tmp/app/rebootHistory` parsing and reboot reasons | `vendor/airtel/rebootlog.lua` | Feeds `crash_p:reboots()`. |
| `rtk_wifi6` crash wording and `RTW` kernel-line filter | `vendor/airtel/klog.lua` | Generic `crash_pstore` reports "kernel crash in module X, function Y"; the profile adds the friendly name. Generic klog filter keeps `Oops`, `panic`, and hostapd/mt76 disconnect lines. |
| `cf-dns.sh` (rewrites `/var/fyi/sys/dnsmasq.conf`, pins Cloudflare upstream) | `vendor/airtel/cf-dns.sh` | Stays a vendor script; `dns_dnsmasq:setup()` on Airtel delegates to it. |
| `tcpsvd` + `httpd.lua`, peer address from `/proc/net/tcp` | `router/httpd.lua` | Used when `server.server = own` and `tcpsvd` exists but `uhttpd` does not. |
| Turso upload over `openssl s_client` | `turso-send.sh` | Becomes the fallback transport; `uclient-fetch` first where it supports POST. |
| Connection-count "using now" (no byte counters) | `analytics/using.lua` | Not vendor code: it is the mode used whenever `caps.flow_bytes.ok` is false, on any router. |
| Paths | profile defaults | `/tmp/app/jiospidown` (persistent) and `/tmp/jiospidown` (RAM) after the phase 1 rename. Only the location is vendor-specific; the name is not. |

Profiles also carry registry metadata (match rules, tested firmware, per-feature status); the format and the contributor workflow are in section 16.11.

**Adding a profile** (documented in `docs/profiles.md`):

1. Run `dev/capture.sh` on the router. It runs only read-only commands and writes a fixture folder.
2. Run `jiospidownd --oneshot --replay <folder>` on a laptop. The `caps` object in the output shows what the generic profile gets.
3. If something is missing, add a profile file that pins a probe, supplies interface names, or adds a vendor module. Add the fixture folder to `tests/fixtures/` so it is tested from then on.

## 8. Data accuracy

### 8.1 Flow offload

Software and hardware offload move packets past the normal forwarding path. What each counter then sees differs by chipset and kernel, so jiospidown measures it:

- **Detect:** `flows_p:offload()` reads `firewall.@defaults[0].flow_offloading` and `flow_offloading_hw`, `nft list flowtables`, and for MediaTek the WED module parameter. Result goes to `caps.flow_bytes.offload`.
- **Measure:** every 5 minutes, compare the sum of conntrack byte growth for WAN-bound flows with the WAN counter growth. `coverage_pct` ≥ 90 means conntrack bytes are usable; 30 to 90 partial; under 30 unusable. Skipped when the WAN moved less than 5 MB in the window.
- **Use:** with usable bytes, per-app and per-destination figures use real byte deltas (new, not possible on Airtel). Otherwise analytics stay on today's method (open connections, new connections and recent lookups), and the UI says "estimated" as it does now.
- **Warn:** the Settings page shows the offload state, the coverage figure, and what it costs ("per-app data is estimated because hardware offload hides traffic from the router's counters").
- **WAN totals:** logical interfaces such as `pppoe-wan` count in software and may miss offloaded packets. When hardware offload is on and `wan.phys_ifname` exists, WAN rates come from the physical port's counters. A startup check compares the two and logs which one was chosen.
- **Per-device totals:** Wi-Fi station counters first (`rate_src: station`). Wired devices: switch-port counters when one MAC sits behind the port (`port`), else conntrack deltas if coverage is good (`flows`), else `nlbwmon` if installed (`nlbwmon`), else null and the UI shows "no rate for wired devices on this router".
- **nlbwmon:** optional. It reads the same conntrack accounting, so it does not fix offload undercounting; its value is long-term per-host totals without jiospidown scanning. Treated as a fallback source, not a dependency.

On the Jio, phase 5 includes a one-off comparison with `iperf3` across software offload, hardware offload and WED, recording which counters hold. The result becomes a row in `docs/hardware.md`.

### 8.2 Radios, SSIDs, multi-link

- Radios are discovered, not listed. Any number, any band, including 6 GHz.
- A radio has `bss[]`. A station belongs to one BSS; SSID and segment come from it. Band totals in the UI sum over `radios[]` by band; the retry histogram is keyed by band string, not by the two fixed keys used today.
- Multi-link (Wi-Fi 7): a station keyed by MLD address may carry `links[]` (per-link band, signal, rates). `link.band` is the link with the most traffic. Not needed on either current router; the schema leaves room and the normalizer passes it through when a probe supplies it.
- `api.lua` `op=wifi` (coverage page) and the block action's "kick from Wi-Fi" call `wifi_p:station()` and `wifi_p:kick()` instead of looping over `wlan0`/`wlan1`.

### 8.3 Guest networks and VLANs

- "Is this address local?" is answered from `lan.segments[]` (IPv4 CIDRs and IPv6 prefixes), replacing the `^192%.168%.1%.` pattern in `ctscan`, `arp`, `api.lua` capture validation, and `mdns_tick`'s bind address.
- Neighbours are read on every segment interface. Each device carries `segment`. The UI gets a segment filter and a "Guest" badge.
- mDNS queries go out once per segment that has the feature on; guest segments are skipped by default.
- Traffic between segments is local, not internet traffic, and is excluded from flows the same way LAN-to-LAN is today.

### 8.4 IPv6

- Devices keep `ip6[]` from the neighbour table of each segment (today: `br0` only) plus DHCPv6 leases from odhcpd.
- WAN reports `ip6` and the delegated `prefix6`; addresses inside the delegated prefix count as local.
- DNS counting today ignores everything except `A` queries. v2 counts `A`, `AAAA` and `HTTPS` queries, de-duplicated per client and name within 2 seconds, so IPv6-only lookups are not lost and dual-stack lookups are not counted twice.
- Device blocking uses MAC match in both families (already true for iptables; the nft table is `inet`).

### 8.5 DNS sources

| | dnsmasq log (Airtel, 2.84) | dnsmasq `log-queries=extra` (OpenWrt) | AdGuard Home API |
|---|---|---|---|
| Client per query | yes | yes | yes, if clients reach AdGuard directly |
| Client per answer | guessed (last asker) | exact (serial and client on every line) | exact |
| Answers (name to address map) | yes | yes | yes (`answer[]`) |
| Blocked detection | `adblock.hosts ... is 0.0.0.0` | same | `reason` starts with `Filtered` |
| Cache statistics | yes | yes | `cached` flag |
| Turning it on | vendor config file, restart | UCI + dnsmasq restart (about 1 s without DNS) | already on if the query log is enabled |

- The dnsmasq parser handles both line formats; fixtures for each.
- AdGuard polling: `GET /control/querylog?limit=500&older_than=` every tick while watched, every 10 s idle, tracking the newest timestamp seen. Basic auth from the password file.
- If dnsmasq forwards to AdGuard (dnsmasq on 53, AdGuard behind it), AdGuard sees one client: the router. `dns_p:status()` detects this (all queries from a local address of the router) and sets `caps.dns.all_clients = false` with a note explaining the fix (let clients use AdGuard directly, or keep `dnsmasq` as jiospidown's source).
- With AdGuard as the engine, jiospidown's own ad blocker is off and the card becomes read-only status (`adblock.managed = false`) with a link to AdGuard. Driving AdGuard through its API is left for later (owner's decision).
- The owner's Jio will have clients query AdGuard Home directly on port 53, so the per-client view works through the AdGuard source and no dnsmasq restart is needed there.
- Devices using encrypted DNS (browser DoH, iCloud Private Relay) are invisible to any router-side source. Stated once in the DNS card; not solvable here.
- `dns_p:setup(true)` never restarts dnsmasq by itself. It returns `needs_restart`, and the installer or UI asks first.

## 9. Persistence and flash wear

### 9.1 Tiers

| Tier | Location | Contents | Lost on |
|---|---|---|---|
| 0 RAM | `run_dir` | `state.json`, DNS log, live rings, Turso queue, captures, working copy of `ins.json` | reboot |
| 1 durable | `data_dir` (flash or USB) | `hist.json`, `days/`, `ins.json`, `blackbox.json`, `crashes/`, `geoprobe.txt`, ad block list, `geo.bin` | never (flash), unplug (USB) |
| 2 precious | `/etc/jiospidown` (generic) or `data_dir` (Airtel) | key, `names.json`, `blocked.json`, `wifi.json`, secrets, config | never; kept across sysupgrade via `/lib/upgrade/keep.d/jiospidown` |
| 3 cloud | Turso | row tables, daily summaries | n/a |

### 9.2 Modes

- **flash:** as today.
- **usb:** `data_dir` is on a mounted USB filesystem. At start and before each save, `store.lua` checks that the path is a mount point. If the stick is gone it switches to `ram` mode, raises an event, and never writes into the empty mount directory on the root filesystem.
- **ram:** tier 1 lives in `run_dir`; a compressed snapshot goes to flash every `ram_snapshot_hours` and on clean stop. A power cut loses up to that many hours. This is the mode for small NOR-flash routers.

### 9.3 Write budget

All durable writes go through `store.write(path, data, class)`, which writes to a temp file, renames, and adds the size to a per-day counter (`router.self.written_today_bytes`).

| Write | Interval now | Planned | Rough size |
|---|---|---|---|
| `hist.json` + today's `days/*.json` | 30 min, clean stop | same (`save_minutes`) | to be measured on Airtel in phase 0 |
| `ins.json` to flash | existing schedule | same | same |
| `blackbox.json` | 5 min, or 10 s after a disconnect | **kept exactly** (`blackbox_seconds`, `blackbox_min_seconds`) | tens of kB |
| heartbeat `hb` | 2 min | same; folded into the black-box write when both fall in the same tick | bytes |
| crash archive | per crash | same | per crash |
| ad block list | daily | same; skipped when the download is byte-identical | about 1.5 MB |
| geo probe table | 6 h | same | small |

If the day's total passes `write_budget_mb`, periodic saves stretch to twice their interval and an event is logged once. Black-box flushes after a disconnect and clean-stop saves are never skipped; they are the reason the data exists.

Phase 0 measures the real figure on Airtel for a day. For scale: 25 MB a day onto a 140 MB wear-levelled NAND volume is about one full pass every six days; SLC NAND is typically rated for tens of thousands of erase cycles (typical figure, not checked for this part).

### 9.4 geo.bin

- 5 MB, rebuilt monthly, not in git. Today the whole file is read into the collector's memory.
- **Shipping:** not inside the main package. A CI job builds it monthly and attaches it to a GitHub release. `jiospidown geo update` downloads it to `data_dir/geo.bin` (checksum verified) and the collector reloads it. The installer offers this once; the map page shows "Location data not installed" with a button when `caps.geo.ok` is false. An optional `jiospidown-geo` package wraps the same file for people who want it through the package manager.
- **Where it lives:** `data_dir` (flash or USB). Not RAM by default, since that would mean a 5 MB download on every boot.
- **Memory:** phase 8 changes `geo.lua` to keep the file open and binary-search with `seek` plus a small cache, instead of holding 5 MB in memory. Until then `low_memory` turns the map off under 128 MB RAM.
- The database sources (DB-IP Lite, iptoasn) have attribution terms. The release carries the attribution in the README, in the map page footer and next to the download (owner's decision: MIT licence for the code, attribution for the data).

## 10. Security

- **Binding:** the server listens only on the addresses of the segments in `server.listen` (default: the main LAN). The service re-resolves them on interface events (procd `netdev` trigger). No firewall rule is added. Listening on the WAN requires writing an explicit address.
- **Auth modes:**
  - `key` (default): as today, with changes. Login becomes a POST that sets an `HttpOnly; SameSite=Strict` cookie, compared in constant time, with a short delay after failures. The key file is created by `uci-defaults` with mode 600 and printed once by `jiospidown key`.
  - `luci`: the request must carry a valid LuCI session cookie. `api.lua` checks it with `ubus call session access` against an ACL shipped in `luci-app-jiospidown` (`read` for viewing, `write` for actions).
  - `none`: accepted only when listening on `127.0.0.1`, for a reverse proxy or a tunnel that does its own login (the current cloudflared + Access setup can keep `key`, or move to this).
- **Cross-site requests:** every POST must carry an `X-Jiospidown: 1` header in addition to the cookie.
- **Privileges:** the collector runs as root; it needs conntrack, `/dev/kmsg`, the firewall and tcpdump. The API stops running privileged commands itself. Each action (block, unblock, kick, capture, ad block on/off/update/allow, rename, settings) is written as a small JSON file into `run_dir/cmd/`, and the collector validates and executes it from a fixed list. This extends the `reload` file the code already uses. With that in place the generic package runs the web server as an unprivileged `jiospidown` user with read access to `run_dir` and `data_dir`. Airtel can stay root (vendor busybox limits).
- **First run:** until setup is complete the API serves only `/api/setup/*`, guarded by a one-time setup code or a LuCI admin session (section 16.2).
- **Privacy defaults for new installs:** nothing is recorded before setup finishes; cloud sync off; packet capture off; per-device site lists off (app totals only) with one switch to turn them on; device blocking on but behind `write` permission; mDNS queries on for the main LAN only. DNS logging is enabled only with explicit consent, because it needs a dnsmasq restart and records every lookup.
- **Remote access:** guided set-up for Tailscale and Cloudflare Tunnel (section 17). The dashboard password is still required over either; requests arriving from loopback get no special trust; a tunnel is marked configured only after the check shows Cloudflare Access in front of it; quick tunnels are not offered; tokens are mode-600 files that the API never returns.
- **Cloud sync:** nothing leaves the router until a destination is added. The privacy level is applied before any destination sees a row, the default is totals only, and the set-up screen previews the exact batch. `/metrics` has its own bearer token and never carries domains.
- **Input checks kept:** MAC, domain and date validation in `api.lua`; capture limited to addresses inside `lan.segments`; static path traversal guard (uhttpd does its own).
- **Secrets:** key, sink tokens, webhook secret, tunnel token and AdGuard password are files with mode 600 in tier 2, never in the bundle, never in `state.json`.

## 11. Packaging and install

### 11.1 OpenWrt package

`packaging/openwrt/jiospidown/Makefile`: architecture `all` (scripts only), built with the OpenWrt SDK. The same Makefile produces `.apk` with the 25.12 SDK and `.ipk` with the 24.10 SDK.

| File | Installed to |
|---|---|
| `jiospidownd.lua`, `api.lua`, `lib/jiospidown/**`, helpers | `/usr/lib/jiospidown/` |
| `www/**` | `/usr/share/jiospidown/www/` |
| `jiospidown` (CLI wrapper: `status`, `config`, `key`, `doctor`, `setup`, `geo update`, `oneshot`) | `/usr/bin/jiospidown` |
| `jiospidown.init` | `/etc/init.d/jiospidown` (procd, `USE_PROCD=1`, two instances, `respawn`, `nice 10`, reload trigger on `jiospidown` config, stop signal handled as today's clean stop) |
| `jiospidown.config` | `/etc/config/jiospidown` (conffile) |
| `jiospidown.defaults` | `/etc/uci-defaults/90-jiospidown` (create `/etc/jiospidown`, the one-time setup code and `setup.state = new`; pick a port if 9080 is taken; nothing that touches DNS or the firewall) |
| `jiospidown.keep` | `/lib/upgrade/keep.d/jiospidown` |

Depends: `lua luci-lib-nixio luci-lib-jsonc uhttpd`. Nothing else is required. `tailscale` and `cloudflared` are never dependencies; the remote-access page installs them from the feeds on request (section 17). The package also ships `/etc/init.d/jiospidown-tunnel` (disabled until a tunnel is set up) and adds `/etc/tailscale/` to its keep list.

Brand logos for known apps and providers (`www/icons.js`) are part of the main package (owner's decision, revised in 18.1); the UI draws a coloured initial only for an app with no logo. The package description carries the trademark note.

Post-install prints the URL, the setup code and the alternative `jiospidown setup`. The service starts in setup mode and records nothing until the wizard (browser or CLI) is finished. The intrusive choices live there: turning on DNS logging (states the 1 s DNS restart, asks) and the downloads. Section 16 has the full flow.

Clean stop: procd sends SIGTERM. `jiospidownd` cannot trap signals with plain Lua, so the init script's `stop_service` writes the `stop` file and waits up to 8 s, exactly like `stop.sh`, before procd kills it.

**`luci-app-jiospidown`** (optional, separate package): a menu entry under Status that opens the dashboard (or the wizard on first run) and the rpcd ACL file for `auth luci`. No settings page inside LuCI in the first release (owner's decision); settings live in jiospidown's own UI.

**Distribution:** release assets on GitHub (`apk add --allow-untrusted ./jiospidown_*.apk`, or `opkg install ./jiospidown_*.ipk`). A signed package feed can come later. Building in CI uses the `openwrt/gh-action-sdk` action.

### 11.2 Tarball install (locked vendor firmware)

Today's scripts move to `packaging/tarball/` and read the profile for paths, interface names and the boot hook. `install.sh` also creates and prints the setup code. `build.sh` gains a profile argument (`./build.sh airtel-aot5222zy` gives `dist/jiospidown.tgz`, the bundle that used to be `dist/netdash.tgz`). For other firmware with a writable directory and `rc.local`, `./build.sh generic-tarball` produces a bundle with `jiospidown.conf` and a `start.sh` that uses `uhttpd` if present and `tcpsvd` otherwise.

`jiospidown doctor` (also in the tarball) prints what was detected, which probes were chosen, and what is missing, in plain sentences. It is the first thing to ask for in a bug report.

## 12. Migration phases

Rules for every phase: Airtel keeps running the previous version until the owner approves a deploy; each deploy is the existing clean stop and start (about 1 s without the dashboard, no network effect); nothing in a phase restarts dnsmasq, Wi-Fi or the firewall on Airtel. The Airtel behaviour is pinned by a golden test from phase 0 on.

| # | Phase | What ships | Airtel risk | Days |
|---|---|---|---|---|
| 0 | Safety net | `dev/capture.sh`; Airtel fixtures (one read-only capture run, approved, to be done when the owner is home); `tests/run.lua`; golden v1 output from replay; measure flash writes per day and file sizes (inputs to the storage estimate); answer the Airtel unknowns from section 1 | none (read-only) | 2 |
| 1 | `sys.lua`, `config.lua`, profile file, rename | All constants (`BASE`, `WAN`, `LAN4`, `wlan0/1`, `br0`, `192.168.1.1`) read from config; Airtel profile supplies today's values; `replay` hook in `sys.lua`; **`netdash` renamed to `jiospidown` in every file, path, variable and key, plus the one-time Airtel migration of section 12.2** | low to medium; golden output identical. The migration is one approved deploy with a tested rollback and no network effect. | 4 |
| 2 | Split the collector | `collector.lua` becomes modules under `lib/jiospidown/` (order: apps, dnsstate, history+days, events, mdns, geo+geoprobe, insights, blackbox, sync, devices, then vendor/airtel). One module per commit, golden test after each. Still emits v1. | low; mechanical, golden-tested | 5 |
| 3 | Probes, normalizer, doctor core | Probe interfaces for the existing sources (`system_proc`, `net_proc`, `wifi_iw`, `hosts_neigh`, `flows_procfs`, `dns_dnsmasq`, `adblock_hosts`, `fw_iptables`, `crash_pstore`); `normalize.lua`; `doctor.lua` with the check result shape and `caps` derived from it; collector writes `state.json` in v2; `api.lua` serves v2 and, for one release, v1 on `op=state&v=1` built from v2 | medium; first behaviour change. Deploy with the old bundle kept on the router for rollback. | 6 |
| 4 | UI on the schema | `www/model.js` is the only reader of the raw state; views use it; features hide or grey by `caps`; "Airtel" strings come from `wan.isp`; wired devices appear; per-device site lists become a switch; `dev/mock.py` and `fixture.json` move to v2; JSON Schema check in CI; v1 output removed | low on the router (static files) | 5 |
| 5 | Generic probes | `system_ubus`, `net_ubus`, `wifi_hostapd`, `hosts_leases`, `hosts_fdb`, `fw_nft`, dnsmasq via UCI, multi-segment and IPv6 handling, multi-WAN and WAN kinds, AP-mode detection, storage candidates, generic crash and klog. Built against QEMU and fixtures first, then on the Jio; offload comparison run | none (new code paths not selected on Airtel) | 7 |
| 6 | Packaging | Makefile, init script, UCI config, `uci-defaults`, `jiospidown` CLI with `doctor`, uhttpd instance, command spool and non-root web server, CI builds of `.apk` and `.ipk`, tarball scripts parameterised, MIT `LICENSE` | low; tarball path re-tested on Airtel | 4 |
| 7 | Onboarding | Setup mode and setup-code login; `setup.lua` (draft, plan, apply, consents); `/api/setup/*`; wizard UI (`www/setup.js`, seven steps, phone layout); `jiospidown setup` interactive, `--auto`, `--answers`; `migrate.lua` and config versions; baseline, `state.health[]` and the banner; Settings sections mirroring the wizard; Health page; mock switches for every wizard state | low; the existing install is migrated to "complete" and never sees the wizard. It gains the Health page. | 8 |
| 8 | Pluggable sources and storage | `dns_adguard`, `adblock_adguard` (read-only), `flows_nlbwmon`, byte-coverage measurement and byte-based app figures, storage modes with USB guard and write budget, seek-based geo lookup, `geo update`, `router` column in the Turso tables and Worker queries | low; Airtel gains the write counter and the `router` column (one `ALTER TABLE` per table, old rows get the Airtel id) | 6 |
| 9 | Registry, LuCI link, docs, **public preview** | Registry metadata on profiles, `doctor --report` with redaction, issue and PR templates, `dev/gen-hardware.lua`; `luci-app-jiospidown` (menu link + shared login only), HttpOnly login; brand logos in the main package (the `jiospidown-icons` split was reverted, 18.1); README rewrite, `docs/schema.md`, `docs/profiles.md`, generated `docs/hardware.md`; remote-access guides (Cloudflare Tunnel, Tailscale) and read-only status cards for existing installs; Worker packaged as a deploy-your-own template (Wrangler config, README, `JIOSPIDOWN_ROUTER`); first tagged preview | low | 6 |
| 10 | Guided remote access | `remote/*.lua`, `/api/remote/*`, `www/remote.js`; Tailscale flow (install, options, sign-in link and polling, optional firewall zone); Cloudflare Tunnel flow (token, install or pinned static binary, `jiospidown-tunnel` service, Access verification check, daily re-check); status, logs, disconnect, remove; Health items; tested on the Jio | none; on Airtel the page shows the existing cloudflared as "set up outside jiospidown" | 6 |
| 11 | Sync sinks | `sync/queue.lua` with per-sink cursors, limits and backoff; privacy levels; `sink_libsql` (Turso and self-hosted), `sink_webhook` with HMAC, `/metrics`; test, preview and volume estimate; router-side history read-back; config migration from `turso.env` | low; the existing Turso sync is migrated at level `full` and keeps sending the same rows | 5 |

Total: about 64 days of focused work. History of the estimate: 40 originally; +11 for onboarding (the wizard phase, the doctor core, extra detection, registry tooling); +1 for the rename; +1 for the Worker template and status cards; +11 for guided remote access and sync sinks. The owner was told 4 to 5 days for remote access and sync. I do not think that is enough: two installers, a sign-in flow, a firewall zone, the exposure check and three sinks with preview come to about 11 days. If 5 days is the limit, the cut I would make is: Cloudflare Tunnel guided with the verification check (3 days), sinks limited to the queue refactor, libSQL and privacy levels (2 days); Tailscale stays a written guide and webhook and `/metrics` wait.

Phases 0 to 4 (22 days) need only the Airtel router and are worth doing even if the Jio never arrives. The first public preview is the end of phase 9: everything through onboarding, with remote access as guides and cloud sync as Turso only. Phases 10 and 11 are the release after it.

Since the Airtel router will be retired once the Jio takes over, Airtel re-testing from phase 8 on is limited to "still starts and serves", and `vendor/airtel/` then stays in the tree as the worked example of a vendor profile.

### 12.1 Mock and replay

Two tools, both fed by the same fixture folders:

- **Replay probe (backend).** `JIOSPIDOWN_REPLAY=<dir>` makes `sys.readf`, `sys.sh` and `sys.ubus` answer from files (`proc_net_dev.txt`, `iw_dev_wlan0_station_dump.txt`, `ubus_network.interface_dump.json`, ...). A folder may hold several numbered frames so counters advance between ticks. With this the real probes, normalizer and analytics run on a laptop or in CI: `lua router/jiospidownd.lua --oneshot --replay tests/fixtures/airtel-22.03/`.
- **`dev/mock.py` (UI).** Stays the UI dev server. From phase 4 its base snapshot is the replay output for a chosen fixture (`python3 dev/mock.py --device jio-25.12`), with the existing synthetic history, flows and insights layered on top. Extra switches force capability states (`--no-wifi`, `--no-dns`, `--no-flow-bytes`, `--wired-only`) so every greyed-out state can be seen and screenshotted. From phase 7 it also serves `/api/setup/*` with scripted scenarios (`--setup new`, `--setup ap-mode`, `--setup ram-only`, `--setup unknown-router`, `--setup apply-fails`) so every wizard screen and error state can be built without a router.

Running Lua on the Mac needs `lua5.1`; `sys.lua` falls back to a pure-Lua JSON module and `os.time` when nixio and jsonc are absent. That fallback is for tests only.

### 12.2 One-time rename on Airtel: `netdash` becomes `jiospidown`

Owner's decision: one name everywhere. This is part of phase 1.

**In the repository** (no router involved):

| Old | New |
|---|---|
| `/tmp/app/netdash`, `/tmp/netdash` | `/tmp/app/jiospidown`, `/tmp/jiospidown` |
| `dist/netdash.tgz` | `dist/jiospidown.tgz` |
| `ND_BASE`, `ND_WAN`, `ND_RUN`, `ND_NOHUP`, `ND_SYNCTEST`, `ONESHOT` | `JIOSPIDOWN_BASE`, `JIOSPIDOWN_WAN`, `JIOSPIDOWN_RUN`, `JIOSPIDOWN_NOHUP`, `JIOSPIDOWN_SYNCTEST`, `JIOSPIDOWN_ONESHOT` |
| `# BEGIN_NETDASH` / `# END_NETDASH` in `/etc/rc.local` | `# BEGIN_JIOSPIDOWN` / `# END_JIOSPIDOWN` |
| iptables chain `NETDASH_BLOCK` | `JIOSPIDOWN_BLOCK` |
| cookie `nd_key`; localStorage `nd_ui`, `nd_ins` and any other `nd_*` key | `jiospidown_key`; `jiospidown_ui`, `jiospidown_ins`, ... |
| JS globals `ND_APPS`, `ND_WORLD`, `ND_BRAND`, ...; CSS or DOM names starting `nd_` | `JIOSPIDOWN_*` / `jiospidown_*` |
| `logger -t netdash`, stderr prefix `netdash:`, `/etc/cf-dns.sh.pre-netdash` | `jiospidown` equivalents |
| geo file magic `NDGEO1` | `LKGEO1`; `dev/build-geodb.py` writes the new one, the reader accepts both until the next monthly rebuild |
| Comments, README, docs, mock, Worker comments | `jiospidown` |

A CI grep for `netdash`, `NETDASH`, `nd_` and `ND_` (outside the migration script and the three shims below) keeps the name from coming back.

**In the browser.** On first load the page copies each old `nd_*` localStorage value to its new key and deletes the old one. The API accepts the `nd_key` cookie for one release and answers with a `jiospidown_key` cookie, so nobody has to sign in again.

**On the router: `rename-from-netdash.sh`.** Run once, by hand, after the owner's approval. Before the run the owner gets the usual statement: bundle size, and the impact, which is the dashboard and data collection pausing for about 10 seconds. The script does not restart or reconfigure the network, dnsmasq, Wi-Fi, the firewall service, SSH or cloudflared.

| Step | Action | Check before moving on |
|---|---|---|
| 0 | Preconditions: old install present, new one absent, 16 MB free in `/tmp/app` (the bundle is staged, then copied: about 12 MB at the peak), a second SSH session open. Copy `/etc/rc.local` to `/tmp/app/rc.local.pre-jiospidown`. Record the checksum of the cloudflared block and of `hist.json`. | all true |
| 1 | Unpack the new bundle to `/tmp/app/jiospidown.new` (code only). | files present |
| 2 | Clean stop: `touch /tmp/netdash/stop`, wait up to 8 s, then stop the web server. | both processes gone, `hist.json` just written |
| 3 | `mv /tmp/app/netdash /tmp/app/jiospidown`. Same filesystem, so it is a rename: instant, no copy, nothing can be half-moved. `data/` goes with it: `hist.json`, `days/`, `ins.json`, `blackbox.json`, `crashes/`, `geoprobe.txt`, `turso.env`, `key`, `names.json`, `blocked.json`, `wifi.json`, `adblock.*`, `ssh.rsa.bak`, `mdns.off`. | `hist.json` checksum unchanged |
| 4 | Copy the new code over it from `jiospidown.new`; keep the old code as `/tmp/app/jiospidown/.old-code/` for rollback. | — |
| 5 | `mv /tmp/netdash /tmp/jiospidown`, then `ln -s /tmp/jiospidown /tmp/netdash`. dnsmasq keeps writing its query log through the file it already has open and keeps finding the block list through the link. | `dns.log` still growing |
| 6 | `iptables -E NETDASH_BLOCK JIOSPIDOWN_BLOCK` and the same for `ip6tables`. A rename in place: rules and the jump from `FORWARD` are kept, blocked devices stay blocked throughout. | chain listed under the new name |
| 7 | Rewrite `/etc/rc.local` into a temp file: the `BEGIN_NETDASH`…`END_NETDASH` block is replaced where it stands by the `BEGIN_JIOSPIDOWN` block. Verify the temp file: the cloudflared block's checksum is unchanged, `exit 0` is still the last line, the new block is above it, `sh -n` passes. Only then move it into place. | all four checks |
| 8 | Install the new `/etc/cf-dns.sh` and restart only that watcher script. The new watcher accepts either the old or the new paths in `dnsmasq.conf` as correct, so it does not rewrite the file and does not restart dnsmasq. | dnsmasq PID unchanged |
| 9 | Start (`/tmp/app/jiospidown/start.sh`). | collector PID alive; `state.json` fresh within 15 s; `http://192.168.1.1:9080/` answers; key accepted; device count within 2 of before; port 22 listening; cloudflared PID unchanged; dnsmasq PID unchanged |
| 10 | Report what was done. Leave the rollback material in place. | — |

**Rollback** (`rename-from-netdash.sh --rollback`, also run automatically if step 9's checks fail): stop; remove the link and move `/tmp/jiospidown` back; rename the chain back; move `/tmp/app/jiospidown` back to `/tmp/app/netdash` and restore `.old-code`; restore `rc.local` and the old `cf-dns.sh` from their copies; start the old version. Every step is a rename or a file restore, so rollback is as quick as the migration. Steps 0 to 2 change nothing that needs undoing.

**Compatibility shims, and when each goes away.** Three are needed, all because of the rule that dnsmasq is not restarted and nobody is signed out:

1. The `/tmp/netdash` → `/tmp/jiospidown` link. dnsmasq's running configuration names the old paths. `start.sh` recreates the link at boot only while `dnsmasq.conf` still mentions the old path. After the next reboot the vendor firmware regenerates `dnsmasq.conf`, the watcher writes the new paths as part of its normal boot-time rewrite (the one dnsmasq restart that happens on every boot anyway), and the link is no longer created.
2. The watcher accepting old paths: removed one release later.
3. The `nd_key` cookie and `nd_*` localStorage migration: removed one release later.

Nothing else keeps the old name. The Turso tables and the Worker (`jiospidown-history`) never used it. The cloudflared tunnel points at `192.168.1.1:9080`, which does not change.

## 13. Testing

| Layer | What | How |
|---|---|---|
| Parsers | Every probe function against recorded output from both routers: `/proc/net/dev`, `/proc/net/arp`, `ip -6 neigh`, `iw dev`, `iw station dump` (Realtek and mt76 variants), hostapd `get_clients`, `network.interface dump`, conntrack lines (IPv4, IPv6, offloaded flag), dnsmasq log in both formats, AdGuard query log, pstore dumps, DHCP leases | `tests/unit/*.lua` with `tests/run.lua` (plain Lua, no framework), fixtures in `tests/fixtures/<device>/` |
| Analytics | `appof`, time-in-apps picker, bucket roll-over, day roll-over, outage detection, mDNS packet parser, geo lookup | unit tests with synthetic samples and a fake clock |
| Golden | Airtel replay output equals the stored v1 document (phases 1 to 2) and the stored v2 document (from phase 3), ignoring timestamps | `tests/golden/` |
| Schema | Replay output for every fixture, and `mock.py` output in every forced state, validate against `docs/schema/state.v2.schema.json` | Python `jsonschema` in CI |
| Onboarding | `setup.plan` and `setup.apply` against each fixture (expected draft per device); consent rules (no dnsmasq restart without `dns_restart`); setup-code rate limit; config migrations from every earlier version; storage classification from recorded `/proc/mounts` samples (tmpfs, ubifs, jffs2, ext4 USB, exfat USB, extroot); redaction leaves no MAC tail, SSID or public IP in `doctor --report` | unit tests; the QEMU run does a full `jiospidown setup --answers` install |
| Rename | `rename-from-netdash.sh` forward and rollback against a copy of the Airtel layout in a temp directory (a fake `rc.local` containing a cloudflared block, a fake data directory): data checksums equal, cloudflared block byte-identical, `exit 0` last; localStorage and cookie migration in the UI | shell test in CI; one dry run on the router with `--check` (preconditions only) before the real run |
| Remote access | Parsers for `tailscale status --json` in each state and for the cloudflared metrics text; the verification classifier (Access redirect, exposed, unreachable, unknown); pinned-checksum refusal; secrets never present in API responses or masked logs; loopback clients still need the password | unit tests with recorded outputs; install and status (no sign-in) in the QEMU run; full flows by hand on the Jio |
| Sync | Golden batch per sink; level filter proven by asserting no MAC, IP, name or domain appears at `aggregate`, and no domain at `devices`; HMAC against published test vectors; queue limits, cursors and backoff with a fake clock; table upgrade from the current Turso layout | unit tests; CI runs the libSQL sink against a libsql-server container and the webhook sink against a local receiver that checks the signature |
| Hard-code guard | No Airtel-specific strings outside the profile and vendor folder | CI grep |
| Integration | Package installs and runs on stock OpenWrt | CI: boot the x86-64 25.12 image in QEMU with user networking, install the built `.apk`, start the service, fetch `op=state`, validate against the schema, stop, check files were saved. Repeat with the 24.10 image and the `.ipk`. Wi-Fi coverage via `mac80211_hwsim` if the kmod is available (unverified); otherwise the run asserts `caps.wifi.ok = false` and a UI that copes. |
| On-device smoke | `jiospidown doctor` and `jiospidown oneshot` | Read-only; safe on Airtel at any time. Checklist per release: service starts after reboot, dashboard loads, a device joins and leaves, DNS counts move, block and unblock, clean stop saves, memory and CPU within limits (collector under 15 MB RSS and 3 % of a core while watched). |
| Offload accuracy (Jio, once) | `iperf3` through the router under each offload setting; compare WAN, station, conntrack and jiospidown's reported totals | manual, result recorded in `docs/hardware.md` |
| Soak | 48 h on each router, watching RSS, flash bytes written and the error log | manual before a release |

## 14. Documentation changes

- **README:** lead with "runs on OpenWrt routers"; install becomes three paths (package for OpenWrt 24.10 and 25.12; tarball for locked vendor firmware; the Airtel walk-through moved to `docs/airtel.md`). "Firmware quirks" becomes a short "what depends on your router" table driven by capabilities. The footnote that the project is internally called `netdash` is deleted, because it no longer is.
- **Licence:** MIT `LICENSE` file; geo data attribution in the README and the map footer.
- **Getting started:** a short page that follows the wizard step by step, with the storage and privacy explanations in full.
- **`docs/hardware.md`:** supported-hardware matrix, generated from the profile registry (section 16.11). First version:

  | Router | Firmware | Install | Wi-Fi | Wired | Per-app data | Crash info | Status |
  |---|---|---|---|---|---|---|---|
  | Airtel AOT5222ZY | vendor 22.03 | tarball | yes | list only | estimated | yes + vendor log | daily use |
  | JioRouter AX6000 JIDU6101 | OpenWrt 25.12 | apk | expected | expected | to be measured | expected | untested |
  | x86-64 (QEMU) | OpenWrt 24.10, 25.12 | apk, ipk | no radios | yes | yes | no | CI |

- **Minimum requirements (to be confirmed by measurement in phases 0 and 5):** OpenWrt-based firmware with Lua 5.1, nixio and jsonc available; 128 MB RAM for everything, 64 MB with the map and insights off; about 1 MB of flash for the program, plus 10 to 30 MB for a month of history (or a USB stick, or RAM mode); a dual-core CPU is comfortable, a single 580 MHz MIPS core should run with `tick_active` raised to 5 s.
- **`docs/schema.md`**, **`docs/profiles.md`** as described above. `docs/schema.md` is the contract for anyone writing another front end or exporter.

## 15. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| `luci-lib-nixio` or Lua dropped from a future OpenWrt | Package cannot install | All use behind `sys.lua`; second backend is a contained job; watch the luci repo |
| Phase 3 changes live output on Airtel | Dashboard breaks at home | Golden tests, v1 compatibility output for one release, previous bundle kept on the router, deploy at an agreed time |
| Generic probes written before the Jio arrives | Wrong assumptions about ubus output | QEMU + fixtures first; `capture.sh` on the Jio on day one; probes discover rather than assume |
| Offload hides more than expected on MT7986 | Per-app and per-wired-device numbers unavailable | Runtime measurement, honest `caps`, connection-count mode already exists |
| Conntrack scan cost on busy networks (tens of thousands of entries parsed in Lua) | CPU spikes | Time budget per scan, adaptive interval, skip when idle and unwatched |
| Enabling DNS logging restarts dnsmasq on generic routers | 1 s DNS gap, surprise for users | Only through `jiospidown setup` or a UI confirmation; never from package scripts |
| Two install paths | Double maintenance | Same files, same config syntax; only the lifecycle scripts differ; tarball tested on Airtel each release |
| Vendor forks behave unlike both test routers | Bug reports that cannot be reproduced | `jiospidown doctor` and `capture.sh` output become fixtures |
| Public release of a tool that logs household browsing | Misuse, privacy complaints | Local-only by default, sync off, capture off, clear README section, one switch for per-device site lists |
| App logos in a public package | Trademark questions | Decided (revised 2026-12-07): logos ship in the main package with a trademark note; nominative use only, to label services |
| The wizard grows into a second product | Phase 7 overruns | Seven fixed steps, one draft object, no per-step server state; Settings reuses the same code |
| A LAN client claims a fresh install before the owner does | Stranger sets the password | Setup code or LuCI session required; nothing is recorded in setup mode; `jiospidown setup --reset` from a root shell |
| Detection is wrong on an unusual router and the user trusts it | Wrong WAN, empty dashboard | Live counters beside every interface, the first-data checklist, Health banner, manual override for every role |
| Scope: twelve phases | Stalls halfway | Phases 0 to 4 stand alone; the preview is phase 9; 10 and 11 are a separate release |
| The Airtel rename goes wrong | Dashboard down, history misplaced | Renames only (no copies), checks after every step, automatic rollback, CI test of both directions, link keeps dnsmasq's paths valid; no network service is touched |
| A user exposes the dashboard through a tunnel with no Access in front | Login page public on the internet | Verification before "configured", daily re-check, error-level Health item, password always required, no quick tunnels |
| Guided install of third-party daemons | jiospidown blamed for their memory use or breakage; packages vanish on sysupgrade | Sizes and memory shown before consent; refuse under 64 MB RAM; never touch installs jiospidown did not make; `remote_missing` Health item; documented |
| Firewall zone for Tailscale | A reload at a bad moment | Needed only for subnet routing or the router's own SSH server; separate consent; `tailscale serve` path needs none |
| Sync leaks more than the user meant | Browsing data in a third-party database | Levels enforced in the queue, default totals only, exact preview, `full` unavailable while site lists are off, tests assert the filters |
| Unverified Tailscale and cloudflared behaviour on OpenWrt (section 17.1) | Rework in phase 10 | Each item has a fallback named in the design; checked on the Jio at the start of the phase |

## 16. First-run onboarding

jiospidown is now meant for people who did not write it. A new install must explain what it found on the router, ask before it records anything, and say plainly what will not work. This section designs that flow. It adds one engine (the doctor), one API family (`/api/setup/*`), one UI module (`www/setup.js`), one CLI command (`jiospidown setup`), and a registry of known routers.

### 16.1 Principles

- **Nothing is recorded before setup is finished.** After install the service runs in *setup mode*: the web server is up, the collector answers detection requests, and no sampling, DNS logging, history or mDNS queries happen.
- **Detect first, ask second.** Every question comes with the detected answer already filled in. A user with a supported router can press Continue six times.
- **One code path.** The wizard, `jiospidown setup`, an answers file and the Settings page all build the same *draft* object and hand it to `setup.apply(draft, consents)`.
- **No network service is touched without a named consent.** Applying the config restarts only jiospidown. The one step that can blip the network (a dnsmasq restart to turn on query logging, about 1 s without DNS) is a separate, explicit choice with "do it later" as an option.
- **Say what is lost.** Each unavailable capability is shown with the reason, what the dashboard loses, and the fix if there is one.

### 16.2 Entry points

| Entry | What happens |
|---|---|
| Package install (`apk add`, `opkg install`) | `uci-defaults` creates `/etc/jiospidown`, a 128-bit setup token (`/etc/jiospidown/setup-token`, mode 600) and `setup.state = 'new'`. The service starts in setup mode. Post-install prints: the URL, the token, and "or run `jiospidown setup`". It changes nothing else. |
| Tarball `install.sh` | Same: token file in the data directory, printed at the end. |
| First browser visit | The page asks `GET /api/setup/status` before anything else. If `state` is not `complete`, it shows the wizard instead of the dashboard. |
| LuCI (when `luci-app-jiospidown` is installed) | The menu entry opens the wizard. A logged-in LuCI admin needs no token: the session is checked against the app's `write` ACL. |
| CLI | `jiospidown setup` asks the same questions as text prompts. `jiospidown setup --auto` accepts every detected default and gives no consents (so no dnsmasq restart, no downloads). `jiospidown setup --answers file.json [--consent dns_restart,download_geo]` is fully scripted; the file is the draft object of 16.9. `jiospidown setup --print-defaults` writes the detected draft to stdout for editing. `jiospidown setup --show-token` and `--reset` do what they say. |
| Later | Settings mirrors the wizard sections one to one, and has "Run setup again", which reopens the wizard pre-filled with the current config. |
| Existing Airtel install | Never sees the wizard. The first config migration (16.8) builds a config from today's values, marks setup complete and keeps the existing key. (The install has already been renamed to `jiospidown` in phase 1.) |

**First-run authentication.** Without it, any device on the LAN could open the page first and set the password.

- While `state` is not `complete`, the API serves only `/api/setup/*`, and every call except `status` needs proof of router access: the setup token, or a LuCI admin session.
- The token is entered on the first wizard screen, or carried in the URL fragment (`http://router:9080/#setup=<token>`), which is never sent to the server in a request line or a referrer. `POST /api/setup/claim` exchanges it for an `HttpOnly; SameSite=Strict` setup cookie.
- Wrong tokens are rate-limited (5 a minute, then a 60 s pause). The token has no time limit, because a router with no clock battery may not know the time yet.
- On apply, the token file is deleted and the password chosen in the wizard becomes the credential. The browser that ran setup is signed in.
- `jiospidown setup --reset` (root shell on the router) creates a new token and returns to setup mode with the old config as the draft. This is also the "I forgot the password" path.

### 16.3 The doctor engine

One module, `lib/jiospidown/doctor.lua`, used by the wizard's detection step, `jiospidown doctor`, Settings → Health, and the runtime `caps` object. It runs the `detect()` of every probe (section 4), adds router identity and resource checks, and returns one report. Wording lives in `doctor_text.lua`, keyed by check id and reason code, so the text can be reviewed and later translated without touching logic.

Because several probes need root (`nft list`, conntrack, `/dev/kmsg`), the collector runs the doctor and writes `run_dir/doctor.json`; the web server only reads it. A full run is budgeted at 5 s; results are streamed to the file check by check so the UI can show them arriving.

**Router identity.** Read, in order: `ubus call system board`, `/etc/openwrt_release`, `/tmp/sysinfo/board_name`, `/tmp/sysinfo/model`, `/proc/device-tree/model`, `/proc/cpuinfo`. Match against the registry (16.11):

| Confidence | Meaning | Shown as |
|---|---|---|
| `exact` | Board name and firmware family match a tested entry. | "Supported router detected: JioRouter AX6000 (JIDU6101), OpenWrt 25.12. Tested with jiospidown 1.0." |
| `family` | Same board on an untested firmware version, or same SoC family and OpenWrt target. | "Looks like a MediaTek Filogic router on OpenWrt 25.12. Similar routers work. Not tested on this exact model." |
| `generic` | OpenWrt 24.10 or newer, board unknown. | "Unknown router, using generic mode. Everything below was detected on this router directly." |
| `unsupported` | Older OpenWrt or a vendor fork with no profile. | "This firmware is not supported. jiospidown will try; expect gaps. You can send a report to get it added." |

**Checks.** Each has a status of `ok`, `degraded` or `unavailable`.

| Group | Check id | What it looks at | Example of a non-ok result and fix |
|---|---|---|---|
| Internet | `wan.detect` | Default route, netifd interfaces, protocol | unavailable: "No internet connection found on this router. It may be an access point." → topology step |
| | `wan.counters` | Counters move; physical device found under PPPoE | degraded: "Counting on pppoe-wan only; hardware offload may hide some traffic." |
| Local network | `lan.segments` | Bridges, VLANs, guest networks with addresses | degraded: "Found br-lan only. Add other networks manually if you have them." |
| | `hosts.neigh`, `hosts.leases` | ARP and IPv6 neighbours; lease file or DHCP ubus | degraded: "This router is not the DHCP server, so device names come from mDNS only." |
| | `hosts.ports` | Bridge forwarding table, per-port counters | unavailable: "Wired devices are listed but have no speed figure." |
| Wi-Fi | `wifi.radios` | `network.wireless status`, `iw dev` | unavailable: "No Wi-Fi radios (wired-only router)." |
| | `wifi.stations` | hostapd ubus, `iw station dump`, fields present | unavailable: "`iw` is missing. Install it: `apk add iw`." |
| Connections | `flows.table` | `/proc/net/nf_conntrack` readable, accounting on | unavailable: "Connection tracking is not readable. Live connections and 'using now' are off." |
| | `flows.offload` | fw4 offload settings, flowtable, WED | degraded: "Hardware offload is on. Per-app data will be estimated until jiospidown has measured how much the counters see." |
| DNS | `dns.source` | dnsmasq on 53 and its log; AdGuard Home API; neither | degraded: "dnsmasq is running but query logging is off. Turning it on restarts dnsmasq (about 1 s without DNS)." |
| | `dns.clients` | Do queries arrive from many clients or one | degraded: "All lookups come from the router itself; another DNS server sits in front." |
| Ad block | `adblock.engine` | dnsmasq hosts file possible; AdGuard present | info: "AdGuard Home found. jiospidown shows its status and leaves blocking to it." |
| Actions | `fw.block` | `nft` with fw4, or iptables | unavailable: "No firewall tool found, so 'block internet' is off." |
| | `capture.tool` | `tcpdump` | unavailable: "Install `tcpdump-mini` to capture packets: `apk add tcpdump-mini`." |
| Discovery | `mdns.socket` | Can bind a UDP socket on each LAN address | degraded: "avahi/umdns already answers mDNS; jiospidown will only listen." |
| Crash info | `crash.pstore` | `/sys/fs/pstore` mounted, ramoops present | unavailable: "This router keeps no crash record across restarts." |
| System | `sys.ram`, `sys.cpu` | MemTotal, MemAvailable, cores, a 200 ms Lua timing loop | degraded: "64 MB RAM: light mode recommended." |
| | `sys.clock` | Time is after the firmware build date; NTP state | degraded: "The clock is not set yet. History starts when the time is known." |
| | `sys.runtime` | Lua modules, `uclient-fetch`, TLS certificates | degraded: "No CA certificates: downloads (block list, map data) will fail. `apk add ca-bundle`." |
| Storage | `storage.candidates` | See 16.5 | degraded: "Only RAM is available. History is wiped on reboot." |
| Web | `server.port`, `server.bind` | Port free, LAN address resolvable | degraded: "Port 9080 is used by another service; using 9081." |

**Hardware tier**, from RAM and the timing loop, sets the defaults in the features step:

| Tier | Rule | Defaults |
|---|---|---|
| `full` | 256 MB RAM or more, 2 or more cores | Everything on that the user consents to; 2 s live interval |
| `standard` | 128 to 255 MB | Map off until asked; 2 s live interval |
| `light` | under 128 MB, or a single slow core | Map and insights off, 5 s live interval, 7 days of history, smaller rings, mDNS listen-only |

### 16.4 Step: interfaces

The detection result is a proposal; the user confirms it, changes it or adds to it.

**WAN detection.** All netifd interfaces holding a default route (any metric) are candidates, ranked by metric. Recognised kinds, each labelled in the UI: Ethernet (DHCP or static), PPPoE, VLAN-tagged fibre, mobile modem (`wwan0`, protocols `qmi`, `mbim`, `ncm`, `modemmanager`), USB tethering (`usb0` or an `rndis`/`cdc_ether` device), Wi-Fi client uplink, and tunnels (DS-Lite, 6in4, WireGuard default route). With more than one (mwan3 or a failover), all get the `wan` role and one is primary. With none, the wizard asks the topology question of 16.12.

**LAN detection.** Every bridge or interface with an address and clients: main LAN, guest, IoT VLANs. Role is guessed from the firewall zone name and whether a DHCP pool exists.

**Wi-Fi mapping.** Each AP interface is shown with band, channel, SSID and the segment it bridges into.

**Identify by traffic.** "Add manually" opens a list of every network device on the router with live rates, refreshed every second (`GET /api/setup/netdevs`). The user starts a download or unplugs a cable and sees which row moves. Loopback and jiospidown-irrelevant devices (`ifb*`, `dummy*`, `teql*`) are hidden behind "show all".

**What is stored.** Roles are saved against the netifd logical name where there is one (`wan`, `lan`, `guest`), not the kernel device name, so a firmware upgrade that renames `eth1` to `wan` does not break the config. Manually added devices are saved by device name and flagged `manual`. If a saved interface cannot be found at start, jiospidown falls back to detection for that role and raises a Health item (16.8).

### 16.5 Step: storage

**Candidates.** Built from `/proc/mounts`, `df`, and `block info` where available:

| Kind | How it is recognised | Survives reboot | Notes shown |
|---|---|---|---|
| RAM | `tmpfs` or `ramfs` (`/tmp`) | no | "History is wiped on every reboot or power cut." |
| Internal flash, NAND | `/overlay` on `ubifs` | yes | Write estimate and wear note |
| Internal flash, NOR | `/overlay` on `jffs2` | yes | "Small flash with limited rewrites. Not recommended for history." |
| Internal eMMC/SD | `/overlay` on `ext4` or `f2fs` backed by `mmcblk*` | yes | Write estimate |
| extroot | `/overlay` backed by `sd*` or `mmcblk*` external device | yes | "Your root filesystem is already on external storage." |
| USB or SD, good filesystem | `ext4`, `f2fs`, `btrfs` under `/mnt/*` | yes, if it mounts at boot | Recommended when present |
| USB, FAT family | `vfat`, `exfat`, `ntfs` | yes, if it mounts at boot | "Works, but can corrupt on power loss and cannot protect files by permission. Secrets stay on the router." |
| Vendor persistent area | profile-declared (Airtel `/tmp/app`) | yes | from the profile |
| Read-only | `squashfs`, `ro` mounts | n/a | not offered |

"Mounts at boot" is checked against `/etc/config/fstab` (block-mount). A stick that is mounted now but has no enabled fstab entry gets: "Mounted now, but will not be mounted after a reboot. Fix: enable it under System → Mount Points, or `apk add block-mount`." Each candidate also gets a write test (create, rename, delete a small file) before it can be chosen.

**Recommendation order** (owner's preference recorded): USB or SD with a good filesystem, then internal NAND or eMMC with at least 30 MB free, then RAM with snapshots to flash, then RAM only.

**Write estimate.** `POST /api/setup/estimate` returns megabytes per day for the chosen location, retention and features: (history saves per day × history size) + (black-box flushes × size) + daily files + block-list refresh. Sizes scale with the number of devices seen; the constants come from the phase 0 measurement on Airtel and are re-measured on the Jio. The UI shows the figure, the space a full retention period will take, and for internal flash: "about X MB a day; the whole storage area is rewritten roughly every N days".

**Retention presets**, limited by free space:

| Preset | History | Insights | Rough space | Offered when |
|---|---|---|---|---|
| Short | 7 days | 7 days | a few MB | always; default for light tier and RAM |
| Standard | 31 days | 35 days | tens of MB (to be measured) | 30 MB free |
| Long | 90 days | 90 days | about three times Standard | USB or 150 MB free |

**If the USB stick disappears later.** Covered by section 9.2: jiospidown switches to RAM mode, keeps running, logs an event, shows a banner ("History storage is missing. New history is kept in memory and will be lost on reboot."), and merges back when the same filesystem (matched by UUID) returns.

### 16.6 Step: features, with costs

Costs are shown next to each switch. The numbers below are placeholders to be replaced by measurements in phases 0 and 5.

| Feature | Default (public) | RAM | CPU | Flash writes | Note shown |
|---|---|---|---|---|---|
| Traffic, devices, Wi-Fi health | on (core) | low | low | history saves | — |
| DNS activity (app usage, lookup counts) | on if a source exists; logging needs consent | low | low | none (log is in RAM) | "Records which apps are used on the network." |
| Per-device site lists | **off** | medium | low | larger daily files | "Stores the sites each device looked up. Anyone with the dashboard password can read them." |
| Ad blocker | off | medium (block list) | brief on reload | about 1.5 MB per refresh | Engine: dnsmasq hosts file. Hidden when AdGuard Home is detected; replaced by a read-only status card. |
| Data map | off; on for full tier if the download is accepted | 5 MB until the seek-based reader lands | low | 5 MB a month | "Downloads a 5 MB location table to <data dir>." |
| Device discovery (mDNS) | on, main LAN only | low | none | none | "Asks devices for their name and model every 15 minutes." |
| Insights (outages, latency, time in apps) | on, except light tier | low | low | small | — |
| Crash black box | on when `crash.pstore` is ok | low | low | every 5 min | "Keeps the last minute of Wi-Fi activity so a crash can be explained." |
| Device blocking | on | none | none | none | Needs `fw.block`. |
| Packet capture | off | up to 8 MB while capturing | medium while capturing | none | "Lets a signed-in user record 30 s of a device's traffic." |
| Cloud sync | off | low | per interval | none | Opens the add-a-destination form (section 17.5), Turso preselected in the preview release. Default level sends totals only. |
| Remote access | not a switch | — | — | — | "Set up later in Settings → Remote access." Guides in the preview release, guided set-up after it (section 17). |

Features whose check is `unavailable` are shown greyed with the reason, not hidden, so the user learns what a package or setting would add.

### 16.7 Steps: privacy and security, review and apply

**Privacy and security.**

- Dashboard password: required, 10 characters or more, or "generate one". Stored as today's key file. With `luci-app-jiospidown`, the alternative "use the router's admin login" sets `auth luci`.
- Where it listens: main LAN only by default; other segments by tick box; guest segments carry a warning; WAN is not offered in the wizard.
- Who sees what: one password, one role in the first release (owner's decision; a read-only role comes later). The step states it: "Everyone who has this password can see every device's activity."
- Retention statement, generated from the choices: "jiospidown will keep 31 days of history on the USB stick, nothing leaves this router, per-device site lists are off."
- A short notice that people using the network should be told it is monitored, with a link to a README section.

**Review and apply.** One screen listing every choice, every unavailable capability, and the actions apply will take, each with its effect:

| Action | Effect | Needs consent id |
|---|---|---|
| Write `/etc/config/jiospidown` (or `jiospidown.conf`) | none outside jiospidown | — |
| Create data directory, write test | none | — |
| Set password, delete setup token | none | — |
| Restart the jiospidown collector | dashboard pauses about 1 s | — |
| Add jiospidown's own nft table (device blocking) | none until a device is blocked | `fw_table` |
| Download block list / map data | uses about 1.5 MB / 5 MB of data | `download_adblock`, `download_geo` |
| Turn on dnsmasq query logging | **DNS stops for about 1 s** | `dns_restart` (choices: now, at 4 AM, I will do it myself) |

`POST /api/setup/plan` produces this list as a dry run; `POST /api/setup/apply` executes it and reports progress per action. A failed action does not undo the earlier ones; the screen shows what succeeded, what failed and a retry button. Network, firewall and Wi-Fi services are never restarted. If `dns_restart` is declined, the DNS card later shows "Query logging is off" with the same choice.

**First data.** After apply the wizard shows a checklist that fills in live (`GET /api/setup/firstdata`): internet counters moving, N devices seen, Wi-Fi stations read, first DNS lookup seen (or "waiting for logging to be turned on"), storage write verified, history file saved. "Open dashboard" is enabled once the first two are done. Items that stay empty for 60 s show a hint and link to Health.

### 16.8 Ongoing: Settings, Health, migrations

- **Settings** has the same sections as the wizard (Router, Interfaces, Storage, Features, Privacy and security). Each section edits the draft and uses the same plan and apply calls, so consent rules are identical after day one.
- **Health page** (Settings → Health) is the doctor report: every check with status, reason and fix, plus "Run checks again" and "Copy report".
- **Regressions.** At apply time the doctor report is saved as the baseline (`/etc/jiospidown/baseline.json`). Every 5 minutes a cheap re-check compares against it. Differences become `state.health[]` items and a banner across the dashboard:

| Item | Trigger | Banner |
|---|---|---|
| `storage_missing` | data directory no longer a mount point or not writable | "History storage is missing. New history is in memory only." |
| `storage_full` | under 5 MB free | "Storage is almost full. Oldest history will be trimmed." |
| `iface_missing` | a saved interface is not found (typical after a firmware upgrade) | "Internet interface 'eth1' no longer exists. Using 'wan' instead. Confirm in Settings." |
| `iface_new` | a new bridge or AP interface with clients appears | "A new network 'guest' was found. Add it?" |
| `dns_silent` | traffic flows but no DNS lines for 10 minutes | "No DNS lookups are arriving. Logging may have been turned off." |
| `offload_hides` | byte coverage fell below 30 % | "Hardware offload is hiding traffic from the counters. Per-app data is estimated." |
| `clock_unset` | time is before the build date | "The router's clock is not set. History is paused." |
| `firmware_changed` | board or release string differs from the baseline | "Firmware changed. Checks were run again." |
| `low_memory` | MemAvailable under 10 MB for a minute | "The router is short of memory. Consider light mode." |

  Items can be dismissed; a dismissed item returns only if it clears and happens again.
- **Config and data versions.** `jiospidown.main.config_version` is an integer. `lib/jiospidown/migrate.lua` holds ordered steps (`[1] = function(cfg) ... end`). At start the collector backs up the config to `/etc/jiospidown/backup/jiospidown.v<N>`, runs the missing steps and commits. A config newer than the code (a downgrade) is not rewritten: jiospidown runs with it read-only and shows a banner. `data_dir/VERSION` does the same for on-disk formats. New features added by an upgrade arrive switched off, with a one-line "New in this version" card linking to their setting; the wizard is not shown again.
- **Sysupgrade.** `/lib/upgrade/keep.d/jiospidown` lists `/etc/config/jiospidown`, `/etc/jiospidown/`. History under `/srv/jiospidown` sits on the overlay and is wiped by a sysupgrade that does not keep settings; the docs say so and recommend USB for anyone who wants history to outlive upgrades. After an upgrade the packages themselves are gone (standard OpenWrt behaviour), so the README covers reinstalling; the kept config means no wizard on reinstall.

### 16.9 Data model and API

**Config additions** (section 6.2 is updated to match):

```
config jiospidown 'main'
	option config_version '1'
	option router_id 'a1b2c3d4'          # random, made at setup; labels this router in cloud sync
	...

config setup 'setup'
	option state 'complete'              # new | in_progress | complete
	option completed '1796812345'
	option wizard_version '1'
	option topology 'router'             # router | ap | unknown
	option tier 'full'                   # full | standard | light (detected; user may override)
	option profile_confidence 'exact'

config interface
	option name 'wan'                    # netifd logical name, or kernel device when manual
	option kind 'logical'                # logical | device
	option role 'wan'                    # wan | lan | guest | uplink | ignore
	option primary '1'
	option label 'Fibre'
	option origin 'detected'             # detected | manual

config interface
	option name 'guest'
	option kind 'logical'
	option role 'guest'
	option mdns '0'
	option origin 'detected'

config wifi_iface
	option name 'phy1-ap1'
	option role 'guest'                  # follows its segment unless overridden
	option ignore '0'
```

With no `config interface` sections, everything is auto-detected on every start; this is what `--auto` leaves.

**State additions** (schema v2): `setup: { state, topology, tier }`, `health: [ { id, level, since, text, fix, action } ]` with `level` one of `info`, `warn`, `error`, and `wans[]` (one entry per WAN-role interface, same shape as `wan`; `wan` stays as the primary one).

**Endpoints.** On uhttpd these are CGI path-info calls to one script; `httpd.lua` gets a matching prefix route. All POST bodies and responses are JSON. Auth: setup cookie or LuCI session while in setup mode; the normal dashboard login afterwards.

| Method and path | Request | Response |
|---|---|---|
| `GET /api/setup/status` (no auth) | — | `{ state, wizard_version, auth: { token: true, luci: false }, version }` |
| `POST /api/setup/claim` | `{ token }` | `{ ok }` + cookie; `429` with `retry_s` when rate-limited |
| `GET /api/setup/detect?refresh=1` | — | doctor report (below); `running: true` with partial `checks` while in progress |
| `GET /api/setup/netdevs` | — | `{ ts, devs: [ { name, kind, up, carrier, speed_mbps, master, addrs, rx_bps, tx_bps, rx_bytes, tx_bytes, guess } ] }` |
| `GET /api/setup/storage` | — | `{ candidates: [ { path, kind, fstype, device, uuid, total_bytes, free_bytes, persistent, boot_mounted, writable, recommended, warnings: [] } ] }` |
| `POST /api/setup/estimate` | draft | `{ flash_mb_day, space_mb, days_fit, ram_mb, rewrite_days, notes: [] }` |
| `POST /api/setup/test` | `{ kind, ... }` with `kind` in `adguard`, `turso`, `storage`, `interface`, `download` | `{ ok, detail, why }` |
| `POST /api/setup/plan` | draft | `{ valid, errors: [ { field, why } ], actions: [ { id, text, impact, consent } ], config_preview }` |
| `POST /api/setup/apply` | `{ draft, consents: [ ... ] }` | `{ job }`; then `GET /api/setup/apply?job=` → `{ done, steps: [ { id, status, detail } ] }` |
| `GET /api/setup/firstdata` | — | `{ wan, devices, wifi, dns, storage, history }` each `{ ok, value, hint }` |
| `POST /api/setup/reset` (dashboard login) | `{ keep_config: true }` | `{ ok }`; reopens the wizard with the current config as the draft |

The draft:

```json
{
  "wizard_version": 1,
  "topology": "router",
  "interfaces": [ { "name": "wan", "kind": "logical", "role": "wan", "primary": true, "label": "Fibre" },
                  { "name": "lan", "kind": "logical", "role": "lan" } ],
  "wifi": [ { "name": "phy1-ap1", "ignore": false } ],
  "storage": { "mode": "usb", "data_dir": "/mnt/sda1/jiospidown", "preset": "standard" },
  "dns": { "source": "adguard", "adguard_url": "http://127.0.0.1:3000", "adguard_user": "admin", "adguard_pass": "…" },
  "features": { "per_device_domains": false, "adblock": false, "geo_map": true, "mdns": true, "insights": true,
                "blackbox": true, "block_devices": true, "capture": false },
  "sync": { "enabled": false },
  "server": { "port": 9080, "listen": ["lan"], "auth": "key", "password": "…" },
  "tier": "full"
}
```

The doctor report:

```json
{
  "v": 1, "ts": 1796812345, "running": false, "duration_ms": 2100,
  "router": { "board_name": "jiorouter,ax6000-jidu6101", "model": "JioRouter AX6000 JIDU6101",
              "release": "OpenWrt 25.12.6", "target": "mediatek/filogic", "kernel": "6.12.x",
              "ram_bytes": 520093696, "cpus": 4,
              "profile": { "id": "jiorouter-ax6000-jidu6101", "name": "JioRouter AX6000 (JIDU6101)",
                           "confidence": "exact", "matched_by": "board_name", "tested": ["OpenWrt 25.12.6"] } },
  "topology": "router", "tier": "full",
  "checks": [
    { "id": "wifi.stations", "group": "wifi", "status": "ok", "src": "hostapd+iw",
      "summary": "Reading 9 devices on 2 radios.", "affects": ["Devices", "Radios"] },
    { "id": "dns.source", "group": "dns", "status": "degraded", "src": "dnsmasq", "why": "logging_off",
      "summary": "dnsmasq is running but query logging is off.",
      "fix": { "text": "Turn on query logging. This restarts dnsmasq (about 1 s without DNS).", "consent": "dns_restart", "doc": "dns" },
      "affects": ["Using now", "DNS", "Insights"] },
    { "id": "capture.tool", "group": "actions", "status": "unavailable", "why": "tcpdump_missing",
      "summary": "Packet capture needs tcpdump.", "fix": { "text": "Install it.", "cmd": "apk add tcpdump-mini" },
      "affects": ["Device page: Capture"] }
  ],
  "proposal": { "…": "a complete draft built from the detections above" }
}
```

`caps` in the state document (section 5) is this report reduced to `ok`/`src`/`why` per feature, so the two can never disagree.

**UI construction.** The wizard is one new file, `www/setup.js`, loaded only when `status.state` is not `complete` (and on demand from Settings). No framework and no new visual language: it uses the existing tokens (`--page`, `--line`, `--t1`, `--r-card`, `--ok`) and components from `views.css` (`.card.pad`, `.field`, `.btn2`, the existing switches and status dots), and the centred-card layout of the current access-key dialog (`.keybox`). A small `setup` block is added to `views.css` for the stepper and the sticky action bar.

- Layout: a stepper on the left on wide screens (seven items with done/current/todo states); on phones it collapses to "Step 3 of 7" with a progress bar, single column, and a sticky bottom bar holding Back and Continue.
- Every step has: loading (skeleton rows; detection rows appear as each check finishes), ready, validation error (inline under the field, focus moved to it), and request failure (retry, plus "the router did not answer").
- Empty states are written per step, for example "No Wi-Fi radios found. That is fine on a wired-only router."
- Keyboard and screen-reader behaviour matches the dashboard: real buttons and inputs, `aria-current="step"`, live region for detection progress, no colour-only status (icon and word with every dot).
- The draft is kept in memory and mirrored to `sessionStorage`, so a reload does not lose answers. Nothing is sent to the router until Review.
- Redact mode works in the wizard too, so people can screenshot it for bug reports.

### 16.10 Wireframes

```
 Step 0  Claim (only without a LuCI session)
 ┌────────────────────────────────────────────────────────────┐
 │  jiospidown                                                   │
 │  Set up this router's dashboard                            │
 │                                                            │
 │  Enter the setup code that the installer printed.          │
 │  Lost it? On the router run:  jiospidown setup --show-token   │
 │                                                            │
 │  Setup code  [ ________________________________ ]          │
 │                                             [ Continue ]   │
 └────────────────────────────────────────────────────────────┘

 Step 1  Your router
 ┌ 1 Router ● ─ 2 Interfaces ─ 3 Storage ─ 4 Features ─ 5 Privacy ─ 6 Review ┐
 │  ✓ Supported router detected                                             │
 │    JioRouter AX6000 (JIDU6101) · OpenWrt 25.12.6 · 512 MB · 4 cores       │
 │    Tested with jiospidown 1.0                                                │
 │                                                                           │
 │  What jiospidown can see here                         [ Run checks again ]   │
 │   ✓ Internet      PPPoE on wan                                            │
 │   ✓ Local network br-lan, guest                                           │
 │   ✓ Wi-Fi         2 radios, 3 networks, 9 devices                         │
 │   ✓ Connections   812 open                                                │
 │   ! DNS           dnsmasq found, query logging is off        [ Details ]  │
 │   ! Offload       hardware offload on; per-app data estimated [ Details ] │
 │   – Capture       tcpdump not installed    apk add tcpdump-mini  [copy]   │
 │   ✓ Storage       USB stick, 28 GB free                                   │
 │                                                          [ Continue ]     │
 └───────────────────────────────────────────────────────────────────────────┘

 Step 2  Interfaces
 │  Internet                                                                 │
 │   (•) wan       PPPoE · 203.0.113.7       ↓ 18.4 Mb/s ↑ 0.9   [ Rename ]  │
 │   ( ) wwan      LTE modem · no carrier    ↓ 0        ↑ 0                  │
 │  Local networks                                                           │
 │   [✓] lan       br-lan · 192.168.1.0/24 · 14 devices     Main   ▾         │
 │   [✓] guest     br-guest · 192.168.5.0/24 · 1 device     Guest  ▾         │
 │  Wi-Fi                                                                    │
 │   [✓] Home        5 GHz  ch 36   phy1-ap0 → lan                           │
 │   [✓] Home        2.4 GHz ch 11  phy0-ap0 → lan                           │
 │   [✓] Home-guest  5 GHz  ch 36   phy1-ap1 → guest                         │
 │  [ + Add an interface manually ]                                          │
 │  ┌ All network devices (live) ────────────────────────────────┐           │
 │  │ eth0    up  1000 Mb/s   ↓ 18.5 Mb/s  ↑ 0.9    looks like WAN│           │
 │  │ lan2    up  1000 Mb/s   ↓ 0.1        ↑ 17.9   in br-lan     │           │
 │  │ lan3    down                                    [ Use as ▾ ]│           │
 │  └─────────────────────────────────────────────────────────────┘           │
 │                                              [ Back ]  [ Continue ]       │

 Step 3  Storage
 │  Where should history be kept?                                            │
 │   (•) USB stick  /mnt/sda1  ext4 · 28 GB free           Recommended       │
 │        Survives reboots. No wear on the router's own flash.               │
 │   ( ) Router flash  /srv/jiospidown  NAND · 121 MB free                      │
 │        Survives reboots. Writes about 9 MB a day to internal flash.       │
 │   ( ) Memory only  /tmp/jiospidown                                           │
 │        ! History is wiped on every reboot or power cut.                   │
 │  How much history?   ( ) 7 days   (•) 31 days ≈ 40 MB   ( ) 90 days       │
 │  ⓘ If the USB stick is removed, jiospidown keeps running from memory         │
 │     and tells you.                                                        │
 │                                              [ Back ]  [ Continue ]       │

 Step 4  Features
 │  DNS activity          [on ]  Which apps are in use. Needs query logging. │
 │  Per-device site lists [off]  Stores sites each device looked up.         │
 │  Ad blocker            [off]  ~80k domains · ~6 MB RAM                    │
 │  Data map              [on ]  Downloads 5 MB to /mnt/sda1/jiospidown         │
 │  Device discovery      [on ]  Asks devices for name and model             │
 │  Insights              [on ]                                              │
 │  Crash black box       [on ]                                              │
 │  Device blocking       [on ]                                              │
 │  Packet capture        [off]  Needs tcpdump (not installed)       greyed  │
 │  Cloud sync            [off]  [ Set up… ]                                 │
 │  Remote access         Set up later in Settings → Remote access           │
 │                                              [ Back ]  [ Continue ]       │

 Step 5  Privacy and security
 │  Dashboard password   [ ______________ ]  [ Generate ]                    │
 │  ( ) Use the router's admin login instead        (needs luci-app-jiospidown) │
 │  Reachable from   [✓] Main network   [ ] Guest network                    │
 │  ⓘ Everyone with this password can see every device's activity.           │
 │  What will be kept: 31 days on the USB stick. Nothing leaves the router.  │
 │  Per-device site lists are off.                                           │
 │                                              [ Back ]  [ Continue ]       │

 Step 6  Review
 │  Router      JioRouter AX6000 · generic profile, tested                   │
 │  Internet    wan (PPPoE)                                       [ Edit ]   │
 │  Networks    lan, guest · 3 Wi-Fi networks                     [ Edit ]   │
 │  Storage     USB stick, 31 days                                [ Edit ]   │
 │  Features    7 on, 3 off                                       [ Edit ]   │
 │  Not available here: packet capture (tcpdump missing)                     │
 │  jiospidown will now                                                         │
 │   • save its settings and restart itself (nothing else restarts)          │
 │   • download map data (5 MB)                                              │
 │  Needs your OK                                                            │
 │   Turn on DNS logging — DNS stops for about 1 second                      │
 │   (•) Now   ( ) Tonight at 4 AM   ( ) Not now                             │
 │                                              [ Back ]  [ Apply ]          │

 Step 7  First data
 │  ✓ Settings saved                     ✓ Internet: 18.4 Mb/s down          │
 │  ✓ 14 devices found                   ✓ Wi-Fi: 9 devices on 2 radios      │
 │  … Waiting for the first DNS lookup   ✓ History saved to USB stick        │
 │                                                    [ Open dashboard ]     │

 Health banner (dashboard, any page)
 ┌───────────────────────────────────────────────────────────────────────────┐
 │ ! History storage is missing. New history is in memory only.  [Fix] [✕]  │
 └───────────────────────────────────────────────────────────────────────────┘

 Phone (any step)
 ┌──────────────────────┐
 │ Step 3 of 7  ▓▓▓░░░░ │
 │ Storage              │
 │ (•) USB stick        │
 │     28 GB free       │
 │     Recommended      │
 │ ( ) Router flash     │
 │ ( ) Memory only      │
 │     ! wiped on reboot│
 ├──────────────────────┤
 │ [ Back ] [ Continue ]│
 └──────────────────────┘
```

### 16.11 Supported-router registry

The profile files of section 7 double as the registry. A profile may be data only (no probe pins, no vendor code): that is how a router that works in generic mode gets listed as tested.

```lua
return {
  id = "jiorouter-ax6000-jidu6101",
  name = "JioRouter AX6000 (JIDU6101)",
  vendor = "JioRouter", soc = "MediaTek MT7986A",
  match = {                                   -- declarative; any rule set may match
    { board_name = "jiorouter,ax6000-jidu6101" },
    { model = "^JioRouter AX6000" },
  },
  family = { target = "mediatek/filogic" },   -- gives "family" confidence to untested siblings
  firmware = { openwrt = ">=25.12" },
  extends = "generic",
  defaults = {}, probes = {}, quirks = {},    -- same meaning as section 7
  tested = {
    { firmware = "OpenWrt 25.12.6", jiospidown = "1.0.0", date = "2027-01", by = "owner", status = "works" },
  },
  features = { wifi = "ok", wired = "ok", flow_bytes = "ok-sw-offload", crash = "ok", usb = "ok" },
  notes = "Hardware offload: per-app data estimated.",
}
```

A `match` function is still allowed for vendor firmware that needs code to recognise (Airtel).

**Contributing a router.**

1. Run `jiospidown doctor --report > report.json` on the router. It contains the doctor report plus the raw command outputs the probes read. Redaction is on by default: MAC addresses keep the vendor prefix and get a salted hash for the rest; public IPs, SSIDs, host names, serial numbers and domains are replaced by salted hashes (the same value maps to the same token within one report, so structure survives); private address ranges are kept. `--no-redact` exists for the owner's own debugging and prints a warning.
2. Open an issue with the "Router report" template (`.github/ISSUE_TEMPLATE/router-report.yml`): model, firmware, what works, what does not, the attached file. The wizard's `generic` and `unsupported` screens link here, and Health has "Copy report".
3. A maintainer or the reporter turns the report into `tests/fixtures/<id>/` (it replays directly) and a profile file. The pull-request template has a checklist: fixture added, `tests/run.lua` passes, `tested` entry filled, no vendor strings outside the profile.

jiospidown never sends a report by itself. There is no telemetry.

**Hardware matrix.** `dev/gen-hardware.lua` reads every profile and writes the table in `docs/hardware.md` (model, SoC, firmware tested, install method, per-feature status, notes). CI fails if the file is out of date. The hand-written table in section 14 becomes this generated one.

### 16.12 Edge cases

| Situation | How it is detected | What onboarding does |
|---|---|---|
| **Access point or bridge mode** (no NAT; another router does DHCP and DNS) | No WAN-zone interface with a default route; default route goes out through the LAN bridge; no DHCP pool | Sets `topology = ap`. First release (owner's decision): detect and explain only. Wi-Fi, wired ports and device lists work; there is no internet throughput figure. A later release adds the uplink-port question ("Which port goes to your main router?") and the `uplink` role. Connections, DNS, ad block, device blocking and the map are shown as unavailable with "these run on the router that connects to the internet; install jiospidown there". Device names come from mDNS and reverse DNS only. |
| **Behind another router** (double NAT) | WAN address is private or CGNAT (`10/8`, `172.16/12`, `192.168/16`, `100.64/10`) | Works normally. Notes: "This router is behind another one. Only devices connected here are visible." ISP name comes from config or is left blank; the "ISP hop" ping targets the upstream router and is labelled so. |
| **Mesh node or repeater** (802.11s, WDS, vendor mesh) | A mesh-point or WDS/station interface in the LAN bridge | Treated as AP mode. Devices on other nodes appear behind the backhaul link and are marked "via mesh"; their signal figures are not shown. States that each node needs its own install for per-node Wi-Fi detail. |
| **No Wi-Fi** (x86, wired router) | `wifi.radios` unavailable | Radios page and Wi-Fi cards hidden; devices rely on neighbours, ports and conntrack. |
| **Multi-WAN** | More than one default route / mwan3 present | All uplinks get the WAN role; history sums them; one is primary for the headline figure. |
| **Mobile or tethered WAN** | `wwan*`, `usb0`, modem protocols | Works as a WAN. A note that the data map and block-list downloads use metered data, with both left off by default. |
| **Low RAM** (under 128 MB) | `sys.ram` | Light tier defaults; a warning before any feature marked medium RAM is switched on. Under 64 MB the wizard says jiospidown is unlikely to be stable and asks for confirmation. |
| **Read-only root, vendor firmware** (Airtel-like) | `/etc/config` not writable, or no `uci` | Config goes to `jiospidown.conf` in the data directory; the token is printed by `install.sh`; storage step offers the vendor's persistent area from the profile; fix commands that need a package manager are replaced by "not possible on this firmware". |
| **Clock not set** | Time earlier than the firmware build date | Setup can finish, but history and events wait until the time is known; first-data screen says so. |
| **Port in use** | `server.port` | Next free port chosen and shown; URL printed again. |
| **AdGuard Home on port 53** (the owner's Jio layout) | AdGuard API answers and owns port 53; dnsmasq on another port or DNS disabled | DNS source set to AdGuard; asks for its login and tests it; no dnsmasq restart needed; ad-block card is the read-only AdGuard status. DHCP names still come from dnsmasq's lease file. |
| **Reinstall or upgrade with config kept** | `setup.state = complete` already present | No wizard. Migrations run; Health re-checks against the baseline. |
| **Sysupgrade without keeping settings** | no config | Wizard again. History on USB is found at the old path and offered: "Existing history found on the USB stick. Keep using it?" |
| **Two installs writing one USB folder** | `data_dir/VERSION` holds a different `router_id` | Refuses to share; offers a subfolder named after this router. |

## 17. Remote access and cloud sync

Both are optional and both come after setup. The wizard only points at them (Settings → Remote access, Settings → Cloud sync). Neither is a dependency of the package: nothing is installed until the user asks for it.

What ships when:

| Release | Remote access | Cloud sync | Long-term history |
|---|---|---|---|
| First public preview (through phase 9) | Two written guides (Cloudflare Tunnel + Access; Tailscale). The Settings page detects an existing `tailscaled` or `cloudflared` and shows read-only status. | Turso only, set up by URL and token with "Test connection"; `router` column | Worker template with deploy steps |
| Next release (phases 10 and 11) | Guided set-up for both, with the verification check | Sinks: libSQL (Turso or self-hosted), webhook, `/metrics`; privacy levels; preview; volume estimate | Optional read-back through the router (no Worker needed) |

### 17.1 Facts checked for this section

| Fact | Source |
|---|---|
| `tailscale` is in the packages feed: 1.80.3 on 24.10, 1.104.6 on 25.12. It depends on `kmod-tun` and `ca-bundle`. Its UCI config has `port`, `state_file` (`/etc/tailscale/tailscaled.state`) and `fw_mode` (default `nftables`). | openwrt/packages `net/tailscale` |
| `cloudflared` is in the packages feed: 2025.5.0 on 24.10, 2026.10.6 on 25.12. Its UCI config has `enabled`, `token`, `protocol`, `metrics`, `logfile`; its init script always passes `--no-autoupdate` and passes the token as `--token` on the command line. | openwrt/packages `net/cloudflared` |
| `luci-app-cloudflared` and `luci-app-tailscale-community` exist in the LuCI feed. | openwrt/luci `applications/` |
| The existing Worker reads `days` rows over `POST <url>/v2/pipeline` with a bearer token, and checks the Access JWT (`Cf-Access-Jwt-Assertion`) against the team's keys. It is built with a pre-release `cf` CLI and Vite plugin. | `worker/src/index.ts`, `worker/package.json` |

Not checked; each is confirmed on the Jio or in CI in phase 10 or 11 before the feature relies on it:

- `tailscale serve` handling traffic inside `tailscaled` without a firewall rule on OpenWrt, and Tailscale SSH (`--ssh`) working with OpenWrt's shell and no PAM.
- `tailscale status --json` field names (`BackendState`, `AuthURL`, `Self.DNSName`, `TailscaleIPs`) on the packaged versions.
- Whether userspace-networking mode can act as a subnet router.
- Installed size and memory use of both daemons on arm64. The only measured figure is the owner's: cloudflared about 34 MB RSS with `GOMEMLIMIT=32MiB`.
- cloudflared reading the token from a file or the `TUNNEL_TOKEN` environment variable on the packaged versions (needed to keep it off the command line).
- Which architectures have official static cloudflared binaries (I believe arm, arm64, x86 and x86-64, and no MIPS).
- Self-hosted libSQL server (`sqld`) accepting the same `/v2/pipeline` requests as Turso. It is the same server software, so it should; CI will test against the libsql-server container.
- The "Deploy to Cloudflare" button accepting a subdirectory of a repository.
- `uclient-fetch` being able to report a redirect without following it.
- `fw4 reload` after adding a zone leaving existing connections alone. It replaces the rule set in one step and does not flush connection tracking, so it should.

### 17.2 Remote access: common rules

- **The dashboard password is still required** over any remote path. Remote access adds a second lock; it never replaces the first. `auth none` (section 10) cannot be chosen while a remote path managed by jiospidown is on.
- **Loopback is not trusted.** Both tools deliver requests from `127.0.0.1`. The API treats a loopback client like any other: password, rate limit, the lot. The "You" badge and the Wi-Fi coverage page do not work remotely, as today.
- **jiospidown does not take over what it did not install.** If `tailscaled` or `cloudflared` is already running, the card shows "set up outside jiospidown", gives status and the verification check, and offers nothing that changes it. This is the case on the owner's Airtel router.
- **Installing is a consented action** in the same plan/apply style as setup: the screen names the package, its download and installed size (from the package manager's own dry run), the expected memory use, and whether anything restarts. Commands run through the root command spool (section 10) from a fixed list; no user text reaches a shell.
- **Capability checks** join the doctor (`remote.tailscale`, `remote.cloudflare`): package manager present and working, package available in the feeds, free flash, free RAM (warn under 128 MB total, refuse under 64 MB), `/dev/net/tun` or `kmod-tun`, time set (both need a correct clock for TLS), internet reachable.
- **Reboot and upgrade.** Both run as procd services and start at boot. Tokens and state are kept across sysupgrade: `/etc/jiospidown/` (already in keep.d) plus `/etc/tailscale/` added to jiospidown's keep list. A sysupgrade still removes the packages themselves, so remote access is gone until they are reinstalled; the page says this before set-up and the Health check `remote_missing` says it after. The docs recommend an upgrade method that keeps packages (attended sysupgrade) for anyone who depends on remote access.
- **Turning off and removing** are separate: "Disconnect" stops and disables the service and keeps state; "Remove" also logs out, deletes tokens and state, removes the firewall zone if jiospidown added it, and offers to uninstall the package.
- **Logs.** Each card has the last 50 lines from `logread -e tailscaled` / `-e cloudflared`, with tokens and keys masked.
- **Health items:** `remote_down` (service not running or not connected for 10 minutes), `remote_missing` (configured but binary gone), `remote_exposed` (17.4), `remote_low_memory`.

### 17.3 Tailscale, guided

1. **Check.** Doctor result for `remote.tailscale`. Without a TUN device: offer userspace mode with its limits spelled out (the dashboard and Tailscale SSH are reachable from the tailnet; the router itself cannot open connections to other tailnet devices; subnet routing is not offered in this mode until confirmed). Vendor firmware with no package manager (Airtel): "Not available on this firmware: no TUN device and no way to install packages." A static build in userspace mode might run there, but it is untested and not planned, since that router is being retired.
2. **Choose what to expose.**
   - *Dashboard* (default on): reachable at `https://<name>.<tailnet>.ts.net/` through `tailscale serve`, which forwards to `http://127.0.0.1:<port>`. The dashboard server gains a loopback listener. No firewall change. If `serve` proves unusable on OpenWrt, the fallback is to listen on the Tailscale address and add the firewall zone below.
   - *SSH* (off): Tailscale SSH (`--ssh`), which needs no firewall change, or "reach the router's own SSH server over Tailscale", which needs the firewall zone.
   - *Home network* (off): `--advertise-routes=<LAN CIDRs from lan.segments>`. The screen explains that the route must also be approved in the Tailscale admin console, and that it makes every device at home reachable from the tailnet. Needs the firewall zone.
   - DNS: always `--accept-dns=false`, so Tailscale never changes the router's resolver.
3. **Consent and install.** `apk add tailscale` (or `opkg install tailscale`). If the feed has no package for this architecture, the page links to Tailscale's static builds and its OpenWrt instructions and stops; jiospidown does not install unpackaged binaries for Tailscale.
4. **Firewall zone, only if step 2 needs it.** A network interface `tailscale` (unmanaged, device `tailscale0`) and a firewall zone `tailscale` with input accept and forwarding to `lan`. This is a second consent: "Adds a firewall zone and reloads the firewall. Existing connections are expected to continue."
5. **Sign in.** jiospidown starts `tailscale up` with the chosen flags in the background and polls `tailscale status --json`. While the state is "needs login" the page shows the sign-in link and a QR code of it, and keeps polling every 2 s for up to 10 minutes. An "I have an auth key" option takes a pre-made key instead (stored nowhere; passed once).
6. **Done.** The card shows the device name, the `100.x` address, the MagicDNS name, the dashboard link, which options are on, the approval state of advertised routes, and memory use.

### 17.4 Cloudflare Tunnel, guided

The user creates the tunnel in the Zero Trust dashboard (a remotely managed tunnel) and pastes its token. jiospidown never asks for Cloudflare account credentials or an API token.

1. **Check.** Doctor result for `remote.cloudflare`.
2. **Checklist for the Cloudflare side**, shown with the exact values to copy:
   - Create a tunnel; copy its token.
   - Public hostname → service `http://127.0.0.1:<port>`.
   - Create an Access application for that hostname with a policy that allows only your email.
   - In the hostname's settings, turn on "Protect with Access" so the tunnel itself refuses requests without a valid Access token.
3. **Paste the token and the hostname.** The token is checked for shape only, then written to `/etc/jiospidown/cloudflared.token` (mode 600). It is never returned by the API again.
4. **Consent and install.** The feed package first. Where the feed has none, an official static binary for arm, arm64, x86 or x86-64, downloaded from the project's releases and checked against a SHA-256 pinned in jiospidown for that version (`remote/pins.lua`, updated with each jiospidown release). No match, no install.
5. **Service.** jiospidown runs the binary under its own procd service (`jiospidown-tunnel`) and leaves the package's service disabled. Reasons: a memory limit (`GOMEMLIMIT`, default 32 MiB), the token kept off the command line, and status that jiospidown owns. Flags: `tunnel --no-autoupdate --protocol http2 --metrics 127.0.0.1:20241 run`, the values the owner's install has run with. All are config options.
6. **Verify. Nothing is marked configured until this passes.** The router requests `https://<hostname>/` without following redirects and classifies the answer:

   | Answer | Meaning | Result |
   |---|---|---|
   | Redirect to a `*.cloudflareaccess.com` login address | Access is in front | Verified |
   | 200, or any response carrying jiospidown's own marker header | The dashboard is reachable from the internet with only its password | **Red warning: "Anyone on the internet can reach your dashboard's login page. Add an Access application for this hostname."** Not marked configured. |
   | Cloudflare error page (tunnel not connected), DNS failure, timeout | Not ready yet | "Not reachable yet", retry |
   | Anything else | Unknown | Shown as is, not marked configured |

   Every dashboard response gets an `X-Jiospidown: 1` header so the second row is recognisable. The check runs again daily and on every Health run; a later failure raises `remote_exposed` at error level.
7. **Done.** The card shows connected or not and the number of edge connections (from the metrics endpoint), the hostname, verification state and time, and memory use.

**Checking the Access token at the dashboard itself** is not planned: verifying an RS256 token in Lua needs key conversion and an `openssl` call per request. "Protect with Access" at the tunnel does the same job with no code, and the verification check proves that Access is in front.

**Quick tunnels (`trycloudflare.com`) are not offered.** They have no Access in front and a public address.

### 17.5 Cloud sync sinks

Today one module queues SQL for Turso. The plan puts a neutral queue in the middle and makes the destination a plug-in.

```
 analytics ──rows──▶ sync/queue.lua ──batches──▶ sync/sink_libsql.lua   (Turso, self-hosted libSQL)
                     (levels, limits,            sync/sink_webhook.lua  (any HTTPS endpoint)
                      per-sink cursor)
 state sample ───────────────────────────────▶   sync/metrics.lua       (pull: GET /metrics)
```

**Queue.** Rows are stored as table name, column list and values, not as SQL. Batches are numbered. Each enabled sink keeps its own cursor, so one failing destination does not block another. Limits: `queue_mb` in RAM (default 4); when full, the oldest batch is dropped, a counter goes up and the Health item `sync_backlog` appears. Writing the queue to flash is off by default, to protect flash. Retry uses exponential backoff from 1 minute to 1 hour with jitter. The transport is `uclient-fetch` where it can POST, with the current `openssl s_client` sender as fallback; plain `http://` is allowed only for private addresses.

**Privacy levels.** Filtering happens in the queue, before a sink sees a row.

| Level | Sent | Not sent |
|---|---|---|
| `aggregate` (default for new sinks) | Router stats (WAN bytes, CPU, memory, connection and client counts), router events (restarts, outages), daily totals, network-wide app totals | Any MAC, IP, device name or domain |
| `devices` | Also the device list (MAC, name, host name, IP), per-device traffic and signal, device events, per-device app totals | Domains and destinations |
| `full` | Also every DNS lookup and connection per device | — |

`full` can be chosen only when per-device site lists are switched on. The owner's existing Turso sync is migrated as `full`, since that is what it sends today. Long-term Insights needs `devices` or higher for its per-device parts; at `aggregate` those panels show the reason.

**Sinks.**

| Sink | Config | Notes |
|---|---|---|
| `libsql` | URL, token file | Turso and self-hosted libSQL server through the same `/v2/pipeline` requests as now. Creates and upgrades its tables itself. |
| `webhook` | URL, secret file, optional extra header | `POST` of one JSON batch: `{ router_id, schema, seq, sent_at, level, tables: { <name>: { cols: [], rows: [[]] } } }`. Headers `X-Jiospidown-Timestamp` and `X-Jiospidown-Signature: sha256=<hex>`, an HMAC-SHA256 of `timestamp + "." + body`. Success is any 2xx; 4xx other than 408 and 429 drops the batch after three tries and reports it. SHA-256 is implemented in Lua on `nixio.bit` so the secret never appears on a command line; its speed on a router is to be measured. |
| `metrics` | bearer token file | Not a push sink: `GET /metrics` on the dashboard port in Prometheus text format, for people who already run Prometheus and Grafana at home. Gauges and counters only (WAN bytes and rates, CPU, memory, connections, clients, per-radio figures, latency, jiospidown's own memory and writes). Per-device series (labelled by MAC and name) only at level `devices`. Never domains. No queue, no retries, no outbound secret. |

**Evaluation of the "later" options.** A pull `/metrics` endpoint is the cheapest way to reach Grafana and is included. Prometheus remote-write needs protobuf and Snappy, which is not reasonable in Lua; rejected. InfluxDB line protocol is plain text over POST and can be added later as a second body format of the webhook sink; not in these phases.

**Set-up screen, per sink:**

- **Test connection.** libSQL: a `SELECT 1`, then a report of whether the tables exist and which layout they have. Webhook: a signed, empty test batch. Metrics: shows the scrape configuration to paste into Prometheus.
- **Preview.** Exactly what would be sent at the chosen level, serialised the way this sink sends it: the first rows of each table from the live queue, with the columns that the level removes shown struck out.
- **Volume.** Rows and megabytes per day, measured from the last 24 hours at that level, or estimated from the device count on a new install.
- **Status.** Queued batches, last success, last error, dropped count.

**Existing Turso tables.** Every table gains `router TEXT`. Three tables have a primary key that must include it (`devices`: router + MAC; `router`: router + timestamp; `days`: router + day), and SQLite cannot change a primary key in place, so those three are rebuilt: create the new table, copy the rows with the current `router_id`, swap the names, all in one transaction. A `meta` table records the layout version. "Test connection" reports an old layout and asks before upgrading it. Phase 8 already adds the column; the rebuild and the `meta` table are the same piece of work and stay there.

### 17.6 Long-term history

Two ways to read old days back, and the dashboard decides which to use:

1. **Through the router (new, no Worker).** `api.lua op=history&from=` asks the libSQL sink for `days` rows for this `router_id` and returns them, cached in `run_dir` for an hour. It works on the LAN, over Tailscale and through the tunnel alike, because the router already holds the token. Cost: an HTTPS request and a few hundred kilobytes of JSON through Lua per uncached view. Off on the light tier.
2. **Worker template (existing code, packaged).** For people on a Cloudflare hostname who prefer the read to happen at the edge. `worker/` becomes a deploy-your-own template:
   - A standard Wrangler configuration next to the current `cf` one, so it deploys with the released toolchain.
   - Configuration by environment only, as now: `JIOSPIDOWN_HOST`, `JIOSPIDOWN_ZONE`, `JIOSPIDOWN_ACCESS_TEAM`, `JIOSPIDOWN_ACCESS_AUD`, secrets `TURSO_URL` and `TURSO_TOKEN`; new `JIOSPIDOWN_ROUTER` to pick the router id (default: the only one present).
   - Queries gain `WHERE router = ?`; `/lt/hello` also returns the router ids found.
   - `worker/README.md` with the steps, and a "Deploy to Cloudflare" button if it accepts a subdirectory.
   - The Access check in the Worker stays mandatory; the template refuses to start without the two Access values.

The dashboard asks `/lt/hello` on its own origin first (the Worker, when the page is served through that hostname). If that is absent and `history_source` allows it, it uses the router read-back. Settings → Cloud sync shows which path is active and how far back it reaches.

### 17.7 Config, API and layout additions

```
config remote 'tailscale'
	option enabled '0'
	option managed '1'                 # 0 = found already set up; status only
	option expose 'serve'              # serve | bind
	option ssh '0'                     # Tailscale SSH
	list advertise_routes ''           # empty = none
	option userspace 'auto'            # auto | 0 | 1

config remote 'cloudflare'
	option enabled '0'
	option managed '1'
	option hostname ''
	option token_file '/etc/jiospidown/cloudflared.token'
	option protocol 'http2'
	option mem_limit_mb '32'
	option metrics '127.0.0.1:20241'
	option verified '0'
	option verified_at ''

config sync 'sync'                     # shared queue settings
	option queue_mb '4'
	option queue_persist '0'
	option history_source 'auto'       # auto | worker | router | off

config sink                            # one section per destination
	option id 'turso'
	option type 'libsql'               # libsql | webhook | metrics
	option enabled '0'
	option url ''
	option token_file '/etc/jiospidown/sink-turso.token'
	option level 'aggregate'           # aggregate | devices | full
	option interval '3600'
```

Config migration 2 turns today's `turso.env` into a `libsql` sink at level `full`.

State: `sync` becomes `{ sinks: [ { id, type, on, level, queued, last_ok, err, dropped } ] }`. Remote status is not in the 2-second state document; the Settings page fetches it.

| Method and path | Request | Response |
|---|---|---|
| `GET /api/remote/status` | — | `{ tailscale: { installed, managed, state, name, ip4, dns_name, url, ssh, routes: [ { cidr, approved } ], rss_bytes, version }, cloudflare: { installed, managed, state, connections, hostname, verified, verified_at, rss_bytes, version } }` with `state` one of `absent`, `stopped`, `needs_login`, `running`, `error` |
| `GET /api/remote/check?kind=` | — | the doctor check for that tool, plus `{ download_bytes, installed_bytes, source: "feed" or "static" }` |
| `POST /api/remote/plan` | `{ kind, options }` | `{ actions: [ { id, text, impact, consent } ] }` |
| `POST /api/remote/apply` | `{ kind, options, consents, token? }` | `{ job }`; `GET ?job=` → `{ done, steps: [], auth_url? }` |
| `POST /api/remote/verify` | `{ kind: "cloudflare" }` | `{ result: "verified" / "exposed" / "unreachable" / "unknown", status, location_host }` |
| `GET /api/remote/logs?kind=` | — | `{ lines: [] }` (secrets masked) |
| `POST /api/remote/disable`, `POST /api/remote/remove` | `{ kind, uninstall? }` | `{ ok }` |
| `GET /api/sync/sinks` | — | `{ sinks: [ ...config without secrets, status... ] }` |
| `POST /api/sync/test` | sink draft | `{ ok, detail, layout: "none" / "old" / "current" }` |
| `POST /api/sync/preview` | sink draft | `{ level, tables: { <name>: { cols, removed_cols, rows } }, body_sample }` |
| `POST /api/sync/estimate` | sink draft | `{ rows_day, mb_day, basis: "measured" / "estimated" }` |
| `POST /api/sync/apply` | `{ sink, consents }` (consent `sync_migrate` for a table rebuild) | `{ ok }` |
| `POST /api/sync/remove` | `{ id, forget_queue }` | `{ ok }` |
| `GET /metrics` | `Authorization: Bearer <token>` | Prometheus text |
| `GET /api/x?op=history&from=` | — | same shape as the Worker's `/lt/days` |

All of these need the normal dashboard login, except `/metrics`, which takes only its own bearer token and exposes nothing but the metrics.

New files: `lib/jiospidown/remote/{tailscale,cloudflare,verify,pins}.lua`, `lib/jiospidown/sync/{queue,levels,sink_libsql,sink_webhook,metrics,sha256}.lua` (replacing `analytics/sync_turso.lua`), `www/remote.js`, `packaging/openwrt/jiospidown/files/jiospidown-tunnel.init`, `worker/wrangler.jsonc`, `worker/README.md`, `docs/remote-access.md`, `docs/cloud-sync.md`.

### 17.8 Wireframes

```
 Settings → Remote access
 ┌ Tailscale ──────────────────────────────┐ ┌ Cloudflare Tunnel ─────────────────────┐
 │ Private access from your own devices.   │ │ A web address protected by a Cloudflare │
 │ Not set up                              │ │ login. Not set up                       │
 │ ✓ Can be installed (11 MB download)     │ │ ✓ Can be installed (14 MB download)     │
 │ ✓ TUN available   ✓ 512 MB RAM          │ │ ✓ 512 MB RAM                            │
 │ Uses about 40 MB of memory              │ │ Uses about 35 MB of memory              │
 │                          [ Set up ]     │ │                          [ Set up ]     │
 └─────────────────────────────────────────┘ └─────────────────────────────────────────┘
 ⓘ Your dashboard password is still needed over either path.

 Tailscale · choose
 │  [✓] Dashboard     https://<this-router>.<your-tailnet>.ts.net                    │
 │  [ ] SSH           ( ) Tailscale SSH   ( ) Router's SSH server (adds a firewall   │
 │                                            zone)                                  │
 │  [ ] Home network  192.168.1.0/24 · every device at home becomes reachable from   │
 │                    your tailnet. You must also approve it in the Tailscale        │
 │                    admin console. Adds a firewall zone.                           │
 │  jiospidown will: install tailscale (11 MB, uses about 28 MB of flash) · start it    │
 │  Nothing else restarts.                              [ Cancel ]  [ Install ]      │

 Tailscale · sign in
 │  ✓ Installed   ✓ Started   … Waiting for you to sign in                           │
 │  Open this link on any device:   https://login.tailscale.com/a/1a2b3c   [ Copy ]  │
 │  ▒▒ QR ▒▒      or  [ I have an auth key ]                                         │

 Tailscale · running
 │ ● Connected as  home-router   100.101.102.103                                     │
 │ Dashboard  https://home-router.example.ts.net                 [ Open ] [ Copy ]   │
 │ SSH on · Home network: 192.168.1.0/24  ! waiting for approval in the console      │
 │ Memory 41 MB        [ Logs ]  [ Disconnect ]  [ Remove ]                          │

 Cloudflare Tunnel · set up
 │  1  In Cloudflare Zero Trust, create a tunnel and copy its token.     [ Guide ]   │
 │  2  Add a public hostname  →  http://127.0.0.1:9080          [ Copy address ]     │
 │  3  Add an Access application for that hostname. Allow only your email.           │
 │  4  Turn on "Protect with Access" for the hostname.                               │
 │  Tunnel token  [ ______________________________ ]   Hostname [ dash.example.com ] │
 │  jiospidown will: install cloudflared (14 MB) · start it with a 32 MB memory limit   │
 │                                                    [ Cancel ]  [ Install ]        │

 Cloudflare Tunnel · verification failed
 ┌───────────────────────────────────────────────────────────────────────────────────┐
 │ ✕ Anyone on the internet can reach your dashboard's login page.                  │
 │   dash.example.com answered without a Cloudflare login.                          │
 │   Add an Access application for this hostname, then check again.                 │
 │                                   [ Check again ]  [ Stop the tunnel ]           │
 └───────────────────────────────────────────────────────────────────────────────────┘

 Cloudflare Tunnel · running
 │ ● Connected (4 connections)   dash.example.com                        [ Open ]    │
 │ ✓ Protected by Cloudflare Access · checked 2 h ago            [ Check again ]     │
 │ Memory 34 MB        [ Logs ]  [ Disconnect ]  [ Remove ]                          │

 Settings → Cloud sync · add a destination
 │  Type      (•) Turso / libSQL   ( ) Webhook   ( ) Prometheus (/metrics)           │
 │  URL       [ https://mydb.turso.io          ]   Token [ ••••••••• ]   [ Test ]    │
 │            ✓ Connected. Tables use the old layout.  [ Upgrade tables ]            │
 │  What to send                                                                     │
 │   (•) Totals only         no devices, no sites              ≈ 0.1 MB a day        │
 │   ( ) Per device          names, MACs, traffic, apps        ≈ 0.8 MB a day        │
 │   ( ) Per device + sites  every lookup and connection       ≈ 6 MB a day          │
 │       (needs per-device site lists, which are off)                     greyed     │
 │  Preview of the next batch                                                        │
 │   router   ts, wan_rx, wan_tx, cpu, mem, conns, clients           12 rows         │
 │   events   ts, ~~mac~~, kind, text                                 2 rows         │
 │   traffic  not sent at this level                                                 │
 │                                                    [ Cancel ]  [ Save ]           │

 Settings → Cloud sync · status
 │ ● turso     libSQL · totals only · last sent 12 min ago · 0 queued                │
 │ ! backup    webhook · per device · failing since 14:02 (HTTP 502) · 31 queued     │
 │ Long-term history: through the router · reaches back to 2026-08-01                │
```

In the wizard, the Features step row for remote access now reads "Set up later in Settings → Remote access", and the Cloud sync row opens the same add-a-destination form with Turso preselected.

## 18. Decisions and open questions

### 18.1 Decided by the owner (2026-12-07)

First round:

| # | Question | Answer | Where it lands |
|---|---|---|---|
| 1 | Read-only capture on Airtel | Yes, when the owner is home | Phase 0 |
| 2 | Naming | **`jiospidown` only, everywhere, including Airtel; `netdash` removed** (this replaces the earlier answer that Airtel would keep the old name) | Section 12.2, phase 1 |
| 3 | Data directories | `/srv/jiospidown` + `/etc/jiospidown`; prefer USB when present | Sections 6, 9, 16.5 |
| 4 | AdGuard layout on the Jio | Clients query AdGuard Home directly on port 53 | Sections 8.5, 16.12 |
| 5 | Ad blocker with AdGuard | Read-only card first | Section 8.5, phase 8 |
| 6 | Per-device site lists | Off by default in the public version | Sections 6.2, 10, 16.6 |
| 7 | OpenWrt versions | 24.10 and 25.12 only | Sections 11, 13 |
| 8 | Licence | MIT, with geo attribution | Phases 6 and 9 |
| 9 | Turso with several routers | Add a `router` column | Phase 8, section 17.5 |
| 10 | Remote access | Keep cloudflared + Access; add Tailscale for SSH | Section 17 |
| 11 | LuCI depth | Menu link + shared login only in the first release | Section 11.1, phase 9 |
| 12 | Airtel's future | Retired once the Jio is in service | Section 12 |

Onboarding round:

| # | Question | Answer | Where it lands |
|---|---|---|---|
| 1 | Which box routes | The Jio routes; the Airtel unit becomes the bridge. The plan applies as written. | — |
| 2 | Brand logos | ~~Separate optional icon pack; coloured initials by default~~ Revised 2026-12-07: no optional icon pack. Logos ship in `jiospidown` (and both tarballs); coloured initials only for apps or devices with no logo | Section 11.1, phase 9 |
| 3 | Before setup | Record nothing | Section 16.1 |
| 4 | First login | Printed setup code (works on locked firmware without LuCI) | Section 16.2 |
| 5 | Passwords | One in the first release; a read-only role later | Section 16.7 |
| 6 | AP mode | Detect and explain in the first release; full support later | Section 16.12 |
| 7 | Retention | 31 days on flash or USB, 7 on RAM or light tier | Section 16.5 |
| 8 | Remote access | Guided, after setup, not in the wizard | Section 17, phase 10 |
| 9 | Router reports | Public, redacted | Section 16.11 |
| 10 | Language | English only at first | Section 16.3 |
| 11 | Mesh | Multi-node is not a goal for the first release | Section 16.12 |

Also approved: guided remote access and pluggable cloud sync (section 17).

### 18.2 Still open

1. **Estimate for remote access and sync.** The plan says about 11 days (phases 10 and 11) plus 1 day in phase 9, against the 4 to 5 the owner was told. Accept 11, or take the 5-day cut described under the phase table (Cloudflare guided, libSQL and privacy levels only; Tailscale as a guide; webhook and `/metrics` later)?
2. **How Tailscale exposes the dashboard.** `tailscale serve` (HTTPS address, no firewall change, dashboard on loopback) is proposed, with listening on the Tailscale address plus a firewall zone as the fallback. `serve` on OpenWrt is unverified. Is a firewall zone acceptable if it turns out to be needed?
3. **SSH over Tailscale.** Tailscale SSH (no firewall change, logins governed by the tailnet's rules) or the router's own SSH server reached over Tailscale (needs the zone, keeps today's keys)? Given the "never lose SSH" rule, the second leaves the existing SSH untouched and only adds a path to it.
4. **When the check finds a tunnel hostname public.** Warn loudly and leave the tunnel running (proposed, because the password still guards the dashboard and stopping it could strand a remote user), or stop the tunnel automatically?
5. **Who runs cloudflared.** jiospidown's own procd service (memory limit, token off the command line) is proposed over the feed package's service. Agreed?
6. **Default sync level.** Totals only for new destinations, and the owner's existing Turso sync migrated as "per device + sites" so nothing changes for it. Agreed?
7. **Rebuilding three Turso tables.** `devices`, `router` and `days` need the router id in their primary key, which means a one-time rebuild inside a transaction on the owner's database. OK to do in phase 8, after a manual export?
8. **Long-term history without a Worker.** Adopt the router-side read-back as the default and keep the Worker as an optional template, or keep the Worker as the only path?
9. **Worker tooling.** The Worker builds with a pre-release `cf` CLI. For a public template, add a standard Wrangler configuration beside it (proposed), or keep `cf` only?
10. **`/metrics`.** Include it in phase 11 as designed, or leave it out until someone asks?
11. **Timing of the Airtel rename.** It needs one approved run of about 10 seconds of dashboard downtime, with the owner at home and a second SSH session open. Do it at the end of phase 1, or batch it with the first deploy that changes behaviour (phase 3) so there is one visit to the router instead of two?
12. **Geo file magic.** Renaming `NDGEO1` to `LKGEO1` means the reader accepts both until the next monthly rebuild. Fine, or leave that one internal marker alone?
