# jiospidown state schema

**Version: schema 2** (introduced in phase 3 of `docs/plan-generic-openwrt.md`, 2026-12-07).

`jiospidownd.lua` writes this document to `<run_dir>/state.json` every cycle (one-shot mode prints
it on stdout). `api.lua` serves it on `GET /api?op=state`, with `you` added. For one release
`op=state&v=1` serves the old schema 1 document, built from this one (`lib/jiospidown/v1.lua`).

- JSON Schema: [`docs/schema/state.v2.schema.json`](schema/state.v2.schema.json) (draft 2020-12).
- Produced by `lib/jiospidown/normalize.lua`; `caps` comes from the doctor report through
  `caps.reduce` (`lib/jiospidown/caps.lua`), nothing else decides it.
- Validated in the tests (`tests/unit/schema_test.lua`, validator `tests/lib/jsonschema.lua`)
  against the golden v2 documents (`tests/golden/airtel-v2/`) and jiospidownd runs on every generic
  fixture; `dev/check-schema.py` (run by `dev/test.sh`) checks the same plus `dev/fixture.json`
  and `dev/mock.py`'s output.

## Deviations from the plan

What phase 3 shipped differs from plan sections 4, 5 and 16.3 in these points. Phases 6 to 8
should read this list rather than assume the plan text. Items marked **Resolved** were closed
when phases 3, 4 and 5 were integrated (see "Integration notes" in `docs/dev-notes.md`).

**Schema (section 5)**

1. `sync` keeps the v1 shape `{ on, queued, last_ok, err }`. The plan's example shows
   `sync: { sinks: [] }` (section 17.5), but its field table lists `sync` as unchanged; sinks
   arrive with phase 8.
2. `setup` has `topology` and `tier` only. `setup.state` (`complete`, ...) needs the onboarding
   wizard (phase 7) and is absent until then (the schema already lists its values).
3. `health` is `[]` unless the storage layer (phase 8, `store.lua`) has something to say:
   `storage_missing` (error: the USB stick holding history is gone, history goes to RAM) and
   `write_budget` (warn: more than the daily write budget written). The rest arrives with phase 7.
4. **Resolved.** `wans[]` is emitted when the net probe sees more than one WAN (`net_ubus`);
   `wan` is the primary one, and both share the schema's `wan` definition. `wan.kind` and
   `wan.gateway` are filled when the probe knows them.
5. **Resolved (phase 8).** `caps.flow_bytes.coverage_pct` is measured every 5 minutes
   (`analytics/coverage.lua`: growth of conntrack bytes on internet-bound connections against
   growth of the WAN counters over the same scans; a window where the WAN moved less than 5 MB is
   skipped). `ok` is true only at 90 % or more; then top-level `app_bytes`, `devices[].app_bytes`
   and `rate_src: "flows"` appear. Below that `why` is `partial_coverage` (30–89 %),
   `low_coverage` or `acct_off` (`nf_conntrack_acct` off); before the first measurement it stays
   the offload reason or `not_measured`. A profile whose quirks say the counters are stale
   (`flow_bytes = false`, Airtel) is never measured and keeps `why: "hw_fastpath"`.
6. **Resolved** where a bridge FDB exists. Devices that are not Wi-Fi stations of this router
   come from the neighbour table. With `hosts_fdb`, one on a wired bridge port is
   `link = { type: "wired", port }`, with the port's rates (`rate_src: "port"`) when it is alone
   on the port, and `caps.wired_hosts.src` ends in `+fdb`. Without an FDB (Airtel) the type is
   still `"unknown"` with no rate, and a MAC seen on this router's Wi-Fi in the last 24 hours is
   not listed again. They are listed only when `caps.wired_hosts.ok`.
7. `caps.mdns`, `caps.ipv6` carry a `src` too (`jiospidown`, `neigh`); the plan's example has none.
8. Fields added beyond the plan's example: `router.storage[].used_bytes`,
   `router.openwrt`, `router.target`, `devices[].link.channel` (the plan has the channel on
   radios only), `radios[].bss[].stations`.
9. Radios read with `iw` have no `phy`, `noise_dbm`, `standard` or `wifi_tx_bps`: unknown, so
   absent. `bss[].hidden` is absent likewise. (`wifi_hostapd`, phase 5, fills `phy`, `noise_dbm`,
   `standard` and `hidden`; `radios[].id` is then the OpenWrt radio name, `radio0`.)
10. `wan.since`, `wan.proto`, `wan.phys_ifname`, `wan.ip6`, `wan.prefix6` are absent on Airtel
    (`net_proc` cannot tell). **Resolved** on stock OpenWrt: `net_ubus` fills them.
11. `dns.today.queries` still counts A queries only, as v1 did (AAAA and other types are seen but
    not counted), so v1 built from v2 stays byte-identical.
12. `router.cpu_pct` is an integer percentage, as in v1 (`load1` is a number with two decimals).

**Probe interface (section 4)**

13. `ctx` is `{ cfg, vcall, vendor, base, scriptenv, probes }`. There is no `ctx.sys`: modules
    `require "jiospidown.sys"` themselves (plan section 2 keeps OS access in one module, and replay
    is switched there).
14. `dns_p:poll()` event kinds are `query | answer | cname | blocked | failed | forwarded | other`.
    `cached` is a boolean on `answer`/`cname`/`failed` events (a cached reply is still an
    answer), not a kind of its own. `other` covers lines jiospidown does not use.
15. `dns_p:seed()` is an extra method: the last part of the existing log, read once at start-up so
    the domain -> IP map is warm (the v1 collector did this).
16. `hosts_p:neighbours{ family, ifname }` takes an optional filter; without one it returns every
    family on every interface as the plan says. **Resolved:** `hosts_p:ports()` is `hosts_fdb`'s
    map (composed in by `caps.select`), still `nil, "no_fdb"` without a bridge FDB.
17. Not every probe method is wrapped in `pcall` by the main loop yet; `detect` is (in
    `caps.select`), and the main `step()` is as a whole.
18. Vendor modules keep their phase 1 interface `init(ctx)`, `tick(t)`, `state()`,
    `firmware()`; `vendor.<cap>` in the state is `state()` of the module whose `cap` is that
    name. The plan's `vendor:tick(t, sample) -> { [name] = table }` was not needed.
19. Probe selection: when no candidate scores above 0 the domain's fallback module is used anyway
    (`caps.FALLBACK`), so the analytics always have an object; the doctor reports the domain
    unavailable with the fallback's own reason. `caps.select` is the only selector (phase 5's
    `probes/select.lua` was folded into it); optional domains (`leases`, `ports`, `dns_setup`,
    `storage`) have no fallback, and a profile can pin a domain to `"none"`.

**Doctor (section 16.3)**

20. There is no 200 ms timing loop: `tier` comes from RAM and CPU count only
    (`full` >= 256 MB and >= 2 CPUs, `standard` >= 128 MB, else `light`).
21. Checks not implemented yet: `storage.*` (the storage step), `server.*` (uhttpd / tcpsvd),
    `dns.clients` (whether every client uses the router for DNS). `sys.runtime` checks only for
    CA certificates.
22. `doctor.json` is written to the run dir at start-up and every 300 s, but not in one-shot or
    replay runs (the golden files pin every file the collector writes; the report is pinned
    separately as `tests/golden/airtel-v2/doctor.json`).
23. `caps.capture` is `true` on Airtel: the real capture (2026-12-07) found `/usr/sbin/tcpdump`, so
    the packet-capture action the pre-refactor dashboard always offered stays available. (Phase 3
    had it `false` because the synthetic fixture lacked the file.) Fixes with a package command
    show none on vendor firmware ("This firmware cannot install packages.").

**Files and process**

24. **Resolved.** The JSON Schema file is `docs/schema/state.v2.schema.json` as the plan names
    it, and it is the only one: phase 4's stricter `docs/schema/state-v2.json` was merged into it
    and deleted.
25. **Resolved.** The dashboard reads v2 through `www/model.js` (phase 4).

**Added at integration**

26. `features` (top level): `{ per_device_domains: bool }`, the run-time switches, set with
    `POST op=features` (authenticated like the other writes) and applied on the next tick.
27. `segments[].role` is one of `lan`, `guest`, `vpn`, `uplink`, `other`; probe roles outside
    that set (a firewall zone name) are reported as `other`.
28. `adblock` is not required by the JSON Schema. jiospidownd always writes it, but
    `dev/mock.py --no-adblock` (and future ad blockers jiospidown cannot drive) leave it out.

## Conventions

- `schema` is an integer. Adding a field does not change it. Renaming or removing a field, or
  changing its meaning or unit, does.
- **Units are in the name:** `_bps` bits per second, `_bytes`, `_ms`, `_s`, `_dbm`, `_mhz`,
  `_pct` (0 to 100), `_c` (degrees Celsius), `_mbps` (megabits per second, only in sparkline and
  history series kept compact). Times named `ts`, `since`, `first_seen`, `last_seen`, `updated`,
  `checked`, `last_ok` are Unix seconds, UTC, integers.
- **Unknown is `null` or absent, never `0` or `""`.** Consumers treat both the same. `0` is a
  measured zero. (The collector writes absent: Lua has no `null` inside tables.)
- MAC addresses are lower-case, colon-separated. A device's identity is its MAC.
- Bands are the strings `"2.4"`, `"5"`, `"6"`.
- Lua encodes an empty table as `[]` (luci.jsonc). Consumers must accept `[]` and `{}` for any
  collection; `vendor` on a router without vendor modules is `[]`.
- Direction is from the device's point of view: `down_bps` is toward the device. For the WAN,
  `down` is from the internet.
- Compact tuple arrays (history series, events, feed, flows, app counts) keep the v1 layout to
  save bytes; each is documented below.
- Key order carries no meaning.

## Top-level keys

Emitted by the collector, in no particular order:

`schema`, `ts`, `interval_s`, `caps`, `router`, `wan`, `lan`, `radios`, `devices`, `offline`,
`wifi_health`, `dns`, `adblock`, `feed`, `history`, `days`, `events`, `sync`, `setup`,
`health`, `vendor`, `features`, and `wans` when there is more than one WAN. `api.lua` adds `you`.

| Field | Type | Meaning | v1 name |
|---|---|---|---|
| `schema` | int | 2. | `v` (1) |
| `ts` | int | When the document was built. | `ts` |
| `interval_s` | number | Sampling interval in effect (2 with a viewer, 10 idle by default). | new |
| `you` | object | `{ ip, mac }` of the requesting client; added by `api.lua`, `mac` absent when not in the ARP table. | `you` (IP string) |
| `caps` | object | What works on this router, see below. | new |
| `router` | object | The router itself. | `router` |
| `wan` | object | The internet connection (the primary one). | `wan` |
| `wans` | array | Every WAN, primary first, same shape as `wan`; only with more than one. | new |
| `features` | object | Run-time switches: `{ per_device_domains }` (see "Per-device site lists"). | new |
| `lan` | object | `{ segments: [...] }`. | `router.lan_ip` |
| `radios` | array | Wi-Fi radios. | `radios` |
| `devices` | array | Devices online now. | `devices` (Wi-Fi only) |
| `offline` | array | Devices seen in the last 7 days, not online now. | `offline` |
| `wifi_health` | object | `{ retry_hist: { <band>: [7 ints] } }`. | `retry` |
| `dns` | object | DNS source and today's counters. | `dns` + top-level counters |
| `adblock` | object | Ad blocker state. | `adblock` + `ab` |
| `feed` | array | Recent connections. | `feed` |
| `history` | object | Traffic series and totals. | `hist` |
| `days` | array | Days with a per-day record (`YYYY-MM-DD`), oldest first; today last. | `days` |
| `events` | array | Recent events. | `events` |
| `sync` | object | Cloud sync status. | `sync` |
| `setup` | object | `{ topology, tier }`. | new |
| `health` | array | Always `[]` for now. | new |
| `vendor` | object | Per-profile extras, keyed by capability name. | `router.ssh` |

### `caps`

`caps.profile` is the profile id (`generic`, `airtel-aot5222zy`). `caps.vendor` lists the
vendor capability names present (`["ssh_guard", "reboot_log"]` on Airtel). Every other member is
a feature `{ ok, src?, why? }`: `ok` whether the feature has data on this router, `src` which
probe supplies it, `why` a machine-readable reason when `ok` is false (or when it works in a
degraded way). The doctor check each one comes from:

| Feature | From check | Extra fields | Typical `why` |
|---|---|---|---|
| `wifi` | `wifi.stations` | | `no_wifi_ifaces`, `iw_no_answer` |
| `wifi_retries` | `wifi.stations` (`retries`) | | `not_reported` |
| `wired_hosts` | `hosts.neigh` | | `no_proc_net_arp` |
| `host_rates` | `wifi.stations`, `hosts.ports` | `wired` (`"port"` or absent) | `no_rate_source` |
| `flows` | `flows.table` | | `conntrack_unreadable` |
| `flow_bytes` | `flows.offload` | `coverage_pct` (absent: not measured), `measured` (ts), `offload { software, hardware, wed }` | `hw_fastpath`, `not_measured`, `no_flows`, `partial_coverage`, `low_coverage`, `acct_off` |
| `dns` | `dns.source` | `all_clients` (absent: unknown; false: AdGuard sees only the router, or anonymises clients) | `no_dns_source`, `no_dnsmasq`, `logging_off`, `no_adguard`, `adguard_auth`, `querylog_off`, `adguard_not_on_53` |
| `dns_blocked` | `dns` and `adblock` | | `no_dns`, `no_adblock` |
| `adblock` | `adblock.engine` | `managed` (false: read-only, AdGuard Home) | `needs_dnsmasq`, `no_adguard` |
| `block` | `fw.block` | | `iptables_missing` |
| `capture` | `capture.tool` | | `tcpdump_missing` |
| `crash` | `crash.pstore` | | `no_pstore`, `pstore_not_mounted` (degraded) |
| `mdns` | `mdns.socket` | | `off` |
| `geo` | `geo.db` | | `geo_db_missing` |
| `sync` | `sync.config` | | `not_configured` |
| `ipv6` | `net.ipv6` | | `no_ipv6` |

### `router`

| Field | Type | Meaning | v1 name |
|---|---|---|---|
| `model`, `vendor`, `soc`, `kernel`, `hostname` | string | Board identity (profile strings on vendor firmware). | `model`, `soc` |
| `firmware` | string | Firmware version (vendor hook, else the OpenWrt release). | `fw` |
| `openwrt`, `target` | string | OpenWrt release and target, when OpenWrt. | new |
| `uptime_s` | int | | `uptime` |
| `cpu_pct` | int | CPU use over the last interval. | `cpu` |
| `load1` | number | 1-minute load average. | `load` (string) |
| `temp_c` | number | SoC temperature, when a thermal zone exists. | new |
| `mem_total_bytes`, `mem_avail_bytes` | int | | `mem_total`, `mem_avail` (kB) |
| `conntrack` | object | `{ count, max }` connection-tracking entries. | `conntrack`, `conntrack_max` |
| `cpu_hist`, `mem_hist` | number[] | Recent samples, percent. | `cpu_hist`, `mem_hist` |
| `storage[]` | array | `{ role: "data" \| "run", path, tier, total_bytes, used_bytes, free_bytes }`; `tier` from config (`flash`, `ram`, ...), absent when unknown. The `data` entry has `mode` (`flash` \| `usb` \| `ram`, phase 8 `store.lua`) and `fallback: true` while a missing USB stick has sent history to RAM. | `flash`, `ramdisk` (kB) |
| `self` | object | `{ collector_rss_bytes, httpd_rss_bytes, data_bytes, run_bytes, written_today_bytes, write_budget_bytes }`. `written_today_bytes` counts writes that reach the storage (in RAM mode only the snapshots); `write_budget_bytes` is the daily budget (`storage.write_budget_mb`). | `nd { collector_kb, httpd_kb, data_kb, tmp_kb }` (rename-shim: v1 name) |

### `wan`

| Field | Type | Meaning | v1 name |
|---|---|---|---|
| `ifname` | string | Configured WAN interface. | `ifname` |
| `l3_ifname` | string | Interface carrying the IP (PPP device etc.). | new |
| `phys_ifname`, `proto`, `since`, `ip6`, `prefix6` | | Absent until `net_ubus` (phase 5). | new |
| `up` | bool | | new |
| `ip4`, `peer` | string | WAN address and the PPP peer / gateway. | `ip`, `peer` |
| `isp` | string | `isp_name` from config or profile. | hard-coded in the UI |
| `home_cc` | string | Home country, ISO 3166 alpha-2: config `home_cc`, else the `geo.bin` country of the WAN's public IPv4 address (not private or CGNAT), else of its global IPv6 address; absent when unknown. The data map's "home". | hard-coded `IN` in the map |
| `down_bps`, `up_bps` | int | Current rate. | `down`, `up` (Mbps) |
| `today_rx_bytes`, `today_tx_bytes` | int | Since local midnight. | `today_rx`, `today_tx` |
| `spark_down_mbps` | number[] | Recent samples, Mbps. | `spark` |
| `latency_ms` | object | `{ cloudflare, google, isp }`; a member is absent when the ping failed. | `lat { cf, g, isp }` |

### `lan`, `radios`

`lan.segments[]`: `{ id, ifname, role, ip4, cidr4, prefixes6 }`, `role` one of `lan`, `guest`,
`vpn`, `uplink`, `other`. From the net probe's topology (`net_ubus`: every LAN-side interface);
with `net_proc` (Airtel) one segment, `id` and `role` `"lan"`, from `cfg.lan` / `cfg.lan_ip`.

`radios[]`: `{ id, band, channel, freq_mhz, width_mhz, txpower_dbm, bss[] }` (plus `phy`,
`noise_dbm`, `standard` when a probe knows them). `id` is the AP interface with `iw`, the
OpenWrt radio name (`radio0`) with `wifi_hostapd`.
`bss[]`: `{ ifname, ssid, bssid, segment, stations }`; `stations` is how many devices are on it.

### `devices[]` and `offline[]`

| Field | Type | Meaning | v1 name |
|---|---|---|---|
| `mac` | string | Identity. | `mac` |
| `ip4` | string | | `ip` |
| `ip6` | string[] | IPv6 addresses seen for it in the neighbour table. | new |
| `host`, `name` | string | Hostname from DHCP / hosts; the owner's name for it. | `host`, `name` |
| `segment` | string | `lan.segments[].id`. | new |
| `first_seen` | int | | `first` |
| `blocked` | bool | Internet blocked by jiospidown. | `blocked` |
| `link` | object | `type` `"wifi"` \| `"wired"` \| `"unknown"`. Wi-Fi: `radio, ifname, ssid, band, channel, signal_dbm, tx_rate_bps, rx_rate_bps, retry_pct, inactive_ms, connected_s, standard`. Wired (phase 5): `port, speed_mbps`. | `band, channel, ssid, sig, link_tx, link_rx (Mbps), retry, inactive, conn` |
| `down_bps`, `up_bps` | int | Current rate. | `down`, `up` (Mbps) |
| `rate_src` | string | `station` \| `port` \| `flows` \| `nlbwmon`; absent: no rate. | new |
| `spark_down_mbps` | number[] | | `spark` |
| `act` | number[] | Recent activity samples. | `act` |
| `sig_hist` | int[] | Signal samples, dBm. | `sigh` |
| `dns` | object | `domains` `[[domain, lookups]]` (top 10; **absent when per-device site lists are off**, the public default), `apps` `[[app, lookups]]`, `blocked_today`. | `doms`, `apps`, `blk` |
| `flows` | array | `[[destination, proto, port, bytes, app?]]`, current connections. | `flows` |
| `using` | object | `apps` `[[app, conns, last_ts, 0]]`, `sites`, `ips`, `p2p` `[port, peers]`, `cast { from, kind }`, `castto { to, kind }`. | `using`, `cast`, `castto` |
| `mdns` | object | `{ name, model, maker, services[] }` from mDNS answers. | `md { n, m, mf, s }` |
| `app_bytes` | array | `[[app, bytes]]` today, at most 10, from per-connection byte deltas. Only while `caps.flow_bytes.ok`. | new (phase 8) |

`offline[]`: `{ mac, last_seen, name, ip4, blocked, mdns }` (v1 `last`, `ip`, `md`).

Per-device site lists: config `option per_device_domains '1'` in the `jiospidown` section, or the
`features` section. Off by default; the Airtel profile turns it on. `POST op=features` with
`{"per_device_domains": true|false}` (same key auth as the other writes; anything but a known
key with a boolean is a 400) stores it (`uci jiospidown.features`, else `<base>/jiospidown.conf`) and
jiospidownd applies it on its next tick; the document's `features` shows the value in effect.

### `dns`, `adblock`

`dns`: `{ source, logging, all_clients, today: { queries, cached, forwarded, failed, blocked },
apps: [[app, lookups]] }`. `source` is the DNS probe's `src` (`dnsmasq`, `adguard`, `none`).

`adblock`: `{ on, managed, count, updated, busy, msg, allow[], blocked_today, top: [[domain, hits]], link }`.
With AdGuard Home (`managed: false`) the card is read-only: `count` is the rules in AdGuard's
enabled lists, `allow` its `@@||domain^` user rules, `link` its web interface (127.0.0.1 replaced
by the router's LAN address); the ad block writes answer 400.

`app_bytes` (top level, phase 8): `[[app, bytes]]` today, biggest first, at most 20. Present only
while `caps.flow_bytes.ok`; otherwise per-app figures stay the estimated shares of `insights`.

### `feed`, `history`, `days`, `events`

- `feed`: `[[ts, client_ip, destination, proto, port, bytes]]`, newest first.
- `history.h1 | d1 | w1 | m1`: `{ d, u, w, c }`, one bar per bucket of the range (hour, day,
  week, month): `d` down Mbps, `u` up Mbps, `w` Wi-Fi Mbps, `c` connections. Same layout as v1
  `hist`.
- `history.totals.<range>`: `{ rx_bytes, tx_bytes, wifi_bytes, span_s }`.
- `events`: `[[ts, mac or "router", kind, text]]`, newest last.

### `sync`, `setup`, `health`, `vendor`

- `sync`: `{ on, queued, last_ok, err }` (v1 shape, see deviation 1).
- `setup`: `{ topology: "router" | "ap" | "unknown", tier: "full" | "standard" | "light" }`.
- `health`: `[{ id, level: info|warn|error, since, text, fix }]`. Phase 8 raises `storage_missing`
  and `write_budget`; phase 7 adds the rest and `action`.
- `vendor`: `{ <cap>: table }`. Airtel: `ssh_guard { ok, listening, iface, type, port, firmware, checked }`.

## Schema 1 compatibility (`op=state&v=1`)

`lib/jiospidown/v1.lua` builds the v1 document from v2 (`from_v2(doc)`); `api.lua` serves it on
`op=state&v=1` and puts `"you":"<ip>"` first, as before. For the Airtel profile the output is
byte-identical to the pre-refactor collector (`tests/unit/golden_test.lua`, oneshot and 9-tick
loop, and `api_test.lua` through the CGI). v1 lists Wi-Fi devices only. A v1 file left by an
old collector is passed through unchanged. Removed after the dashboard moves to v2 (phase 4).

## The doctor report (`op=doctor`)

`jiospidownd.lua` runs `lib/jiospidown/doctor.lua` at start-up and every 300 s and writes
`<run_dir>/doctor.json`; `api.lua` serves it on `op=doctor` (404 before the first run).
`tests/harness/doctor.lua` prints it for a fixture (phase 6's `jiospidown doctor` CLI calls
`doctor.run` and `doctor.text` the same way).

```
{ v: 1, ts, running: false, duration_ms,
  router: { board_name, model, release, release_version, target, kernel, hostname, ram_bytes, cpus,
            profile: { id, name, confidence: exact|family|generic|unsupported,
                       matched_by: config|match|<matching field>, tested[] } },   (absent = unknown)
  topology, tier, probes: { <domain>: <module> }, detections: [ { domain, name, score, why, pinned, chosen } ],
  checks: [ { id, group, status: ok|degraded|unavailable, src, why, summary, fix: { text, cmd, consent }, affects[] } ],
  vendor: [ <cap> ] }
```

Check ids: `wan.detect wan.counters lan.segments hosts.neigh hosts.leases hosts.ports wifi.radios
wifi.stations flows.table flows.offload dns.source adblock.engine fw.block capture.tool
mdns.socket crash.pstore geo.db sync.config net.ipv6 sys.ram sys.cpu sys.clock sys.runtime`.

## Reading jiospidown from another program

This file is the contract for another front end or exporter. Everything goes through one CGI
endpoint, `/api/x?op=<op>` on the dashboard's port (`jiospidown url` prints the address).

**Signing in.** Send `POST /api/x?op=login` with the header `X-Jiospidown: 1` and the body
`{"key":"<access key>"}` (`jiospidown key` prints it). The answer sets the cookie `jiospidown_key`
(`HttpOnly; SameSite=Strict; Path=/`, a year; `Secure` when the request came through an https
proxy that sets `X-Forwarded-Proto: https`). Send that cookie with every call. A wrong key
answers 401 after a one-second delay. `POST op=logout` clears the cookie. Every `POST` needs
`X-Jiospidown: 1`, or it is refused with 403 before anything else is looked at. Scripts on the router
itself can read the key file instead of storing the key elsewhere.

**LuCI hand-off.** `jiospidown _handoff` (root; `luci-app-jiospidown` calls it through rpcd as
`ubus call jiospidown handoff`) prints `{ port, code }`: a 32-hex code valid for 60 seconds and one
use. `POST op=login {"handoff":"<code>"}` signs in with it. While setup is unfinished it prints
`{ setup: true, port, code }` with the setup code instead.

| Op | Method | Answer |
|---|---|---|
| `state` | GET | this document, with `you: { ip, mac }` (`&v=1`: schema 1, one release) |
| `doctor` | GET | the doctor report (below) |
| `remote` | GET | remote access found on the router (below) |
| `day&date=YYYY-MM-DD` | GET | one stored day (`days/<date>.json`) |
| `ins` | GET | insights rollups (`&map=1` from the map page) |
| `wifi` | GET | saved coverage rooms and the asking device's link |
| `pcap&mac=` | GET | the last capture, as a `.pcap` file |
| `login`, `logout` | POST | see above |
| `rename`, `block`, `unblock`, `capture` | POST | `{ mac, ... }` → `{ ok }` |
| `adblock`, `adblock_update`, `adblock_allow` | POST | ad blocker switch, list update, allowlist |
| `features` | POST | `{ per_device_domains }` |
| `wifi_save`, `wifi_del` | POST | coverage rooms |
| `chan_set` | POST | `{ band, ch?, width?, restore? }`: a radio's channel and width (Channels, below) |

Errors are `{ "error": "<text>" }` with a 4xx or 5xx status. `503 {"error":"collector not running"}`
means the collector has not written `state.json` (setup unfinished, or stopped).

### Remote access (`op=remote`)

Read only: Tailscale and a Cloudflare Tunnel that were set up outside jiospidown
(`lib/jiospidown/remote_status.lua`). Command lines, tokens, auth URLs and the tailnet owner are never
included.

```
{ managed: false,
  tailscale:  { installed, running, state?: Running|NeedsLogin|NeedsMachineAuth|Stopped|Starting|NoState,
                name?, ip4?, ip6?, version?, rss_kb? },
  cloudflare: { installed, running, connections?, version?, rss_kb? } }
```

`connections` is cloudflared's open links to Cloudflare's edge (normally 4), from its metrics
endpoint (`127.0.0.1:20241` to `:20245`); absent when that endpoint is off.

### Wi-Fi channels (`op=channels`)

The Channels page's document ([schema/channels.v1.schema.json](schema/channels.v1.schema.json)),
built by `lib/jiospidown/wifienv.lua`. The collector rebuilds `<run>/channels.json` at most once a
minute (every 15 s for 5 min after a change), and only while this op keeps being asked; the
first ask waits up to 3 s for it. Building it scans nothing and changes nothing.

```
{ v: 1, t, unsupported?: true, pending?: true, error?, can_change?: true,
  change?: { at, radio, band, ch, width?, restore?: true, eta_s },
  radios: [ { id, band: "2.4"|"5"|"6", ssid?, channel, width_mhz, width_set_mhz?, channel_set?: <ch>|"auto",
              allowed: [ { ch, dfs?: true, barred?: true } ],
              busy: { "<ch>": <% of time busy> }, busy_src?: "survey"|"chan_info",
              nets: [ { bssid, ssid?, ch, width_mhz, below?: true, signal_dbm, gen?: 4|5|6|7 } ],
              scanned_at? } ],
  radar_week: [ { at, radio, ch? } ] }
```

- `width_set_mhz` wider than `width_mhz`: on 5 GHz the radio heard radar and narrowed (many
  drivers stay narrow until the radio restarts); on 2.4 GHz neighbours forced 20/40 MHz
  coexistence.
- Sources: a profile's own module (`wifi_env`; the Airtel AOT5222ZY reads its Realtek driver's
  proc files: `busy` is 100 minus the driver's per-channel clear score; a score of 0 is no reading,
  as after a reboot), else `iw` scan and survey
  dumps, `iw phy` and hostapd's `DFS-RADAR-DETECTED` log lines. A router whose driver must not be
  surveyed (`quirks.wifi_survey = false`) and has no module of its own answers `unsupported`.
- Radar heard is logged to `<data>/radar.json` (a month, at most 100 events) about once a minute
  whatever the page is doing; `radar_week` is the last 7 days of it.
- `nets` is what the driver holds from its own last scan, and many radios only scan when they
  start (hostapd with auto channel, or 2.4 GHz coexistence). An empty `nets` with no `scanned_at`
  may mean no scan, so the page never calls the band clear from it.
- A channel missing from `busy` has no reading. The page lists that choice without a number and
  recommends no move while the channels in use have none.
- Empty lists can arrive as `{}` (Lua cannot tell an empty list from an empty object).

**Changing a channel** (`POST op=chan_set { band, ch?, width?, restore? }`, when `can_change`):
moves a radio to `ch` at `width` (5 GHz: the set width when left out; 2.4 GHz: left alone), or
with `restore: true` back to its set channel and width (the cure for a radio narrowed by radar).
`wifienv.plan` checks it against the last document: every 20 MHz channel of the block must be
allowed and not `barred`, a radar channel is refused for 30 min after radar on that radio
(`radar`), one change per 90 s (`busy`), and a document older than 10 min is `stale`. The answer
`{ ok, ch, width?, restore?, eta_s }` comes back before the radio goes down (the change starts
2 s later in the background); `change` in the document then says it is under way, and that radio
is missing from `radios` while it restarts. Devices on that band lose Wi-Fi for about `eta_s`.
The Airtel AOT5222ZY changes it through the vendor settings service (`ccctest`, auto channel off).
Its Wi-Fi daemon ignores a request that rewrites the same values, so a restore there moves the
primary to another non-radar channel of the same block (36 <-> 40 for 36-64): one restart of that
radio only (checked on the router 2026-12-08: 80 -> 160 MHz, the 2.4 GHz radio kept running).
The router reset itself (watchdog) 3.5 min after that restore, so its profile sets
`wifi_change = false`: no `can_change`, and `chan_set` answers `unsupported`.
Stock OpenWrt changes it through UCI `wireless` and `wifi down/up <radio>`.

### The router report (`jiospidown doctor --report`)

A file people attach to a GitHub issue so a maintainer can add their router
([docs/profiles.md](profiles.md)). Version 1:

```
{ jiospidown_report: 1, jiospidown: "<version>", generated: "YYYY-MM-DD", redacted: true,
  redaction: { macs, ipv4, ipv6, names, ssids, domains, secrets },   (counts of replaced values)
  doctor: <the doctor report, redacted>,
  inputs: { "cmd/<command, as a replay file name>": "<output>", "fs/<path>": "<contents>", "fs/<dir>/": "" },
  dropped?: <items left out over the 1 MB limit> }
```

`inputs` uses the replay fixture layout (`lib/jiospidown/replay.lua`), so
`dev/report-to-fixture.lua` unpacks it into `tests/fixtures/<id>/`. jiospidown's own files
(key, setup code, tokens, device names, DNS logs) and `/etc/shadow`, `/etc/passwd`,
`/etc/dropbear` are never read into it.

## Example

The Airtel fixture after a 9-tick loop (`tests/golden/airtel-v2/loop/run/state.json`), arrays
cut to two entries and number series to four, keys reordered for reading, `you` added as
`api.lua` does:

```json
{
  "schema": 2,
  "ts": 1796488866,
  "interval_s": 2,
  "you": {"mac": "02:00:5e:10:00:02", "ip": "192.168.1.12"},
  "caps": {
    "dns": {"ok": true, "src": "dnsmasq"},
    "adblock": {"ok": true, "src": "hosts", "managed": true},
    "sync": {"ok": true, "src": "turso"},
    "vendor": ["ssh_guard", "reboot_log"],
    "profile": "airtel-aot5222zy",
    "wifi": {"ok": true, "src": "iw"},
    "wifi_retries": {"ok": true, "src": "iw"},
    "wired_hosts": {"ok": true, "src": "neigh"},
    "host_rates": {"ok": true, "src": "station"},
    "flows": {"ok": true, "src": "procfs"},
    "flow_bytes": {"ok": false, "why": "hw_fastpath", "offload": {"hardware": true}},
    "dns_blocked": {"ok": true},
    "block": {"ok": true, "src": "iptables"},
    "capture": {"ok": true, "src": "tcpdump"},
    "crash": {"ok": true, "src": "pstore"},
    "mdns": {"ok": true, "src": "jiospidown"},
    "geo": {"ok": false, "why": "geo_db_missing"},
    "ipv6": {"ok": true, "src": "neigh"}
  },
  "router": {
    "vendor": "Airtel",
    "model": "AOT5222ZY",
    "soc": "Realtek RTL9607F",
    "firmware": "AOT5222ZY_V1.0.9",
    "kernel": "5.10.138",
    "uptime_s": 400,
    "cpu_pct": 38,
    "load1": 5.05,
    "mem_total_bytes": 488062976,
    "mem_avail_bytes": 219037696,
    "conntrack": {"count": 34, "max": 30000},
    "cpu_hist": [0, 38, 38, 38],
    "mem_hist": [55.1, 55.1, 55.1, 55.1],
    "storage": [
      {
        "role": "data",
        "path": "/tmp/app/jiospidown",
        "tier": "flash",
        "total_bytes": 173600768,
        "used_bytes": 19865600,
        "free_bytes": 148783104
      },
      {
        "role": "run",
        "path": "/tmp",
        "tier": "ram",
        "total_bytes": 244031488,
        "used_bytes": 9433088,
        "free_bytes": 234598400
      }
    ],
    "self": {"collector_rss_bytes": 6266880, "data_bytes": 21504, "run_bytes": 4096, "written_today_bytes": 34113}
  },
  "wan": {
    "ifname": "ppp111",
    "l3_ifname": "ppp111",
    "up": true,
    "ip4": "100.64.0.77",
    "peer": "198.51.100.1",
    "isp": "Airtel Fiber",
    "down_bps": 128000000,
    "up_bps": 4480000,
    "today_rx_bytes": 80626349199,
    "today_tx_bytes": 13016607558,
    "spark_down_mbps": [0, 128, 128, 128],
    "latency_ms": {"isp": 2.931, "cloudflare": 4.054, "google": 6.212}
  },
  "lan": {
    "segments": [
      {
        "role": "lan",
        "ifname": "br0",
        "ip4": "192.168.1.1",
        "id": "lan",
        "cidr4": "192.168.1.0/24",
        "prefixes6": []
      }
    ]
  },
  "radios": [
    {
      "id": "wlan0",
      "band": "5",
      "channel": 36,
      "freq_mhz": 5180,
      "width_mhz": 160,
      "txpower_dbm": 12,
      "bss": [{"ifname": "wlan0", "ssid": "ExampleNet-5G", "bssid": "02:00:5e:00:00:f0", "segment": "lan", "stations": 5}]
    },
    {
      "id": "wlan1",
      "band": "2.4",
      "channel": 11,
      "freq_mhz": 2462,
      "width_mhz": 20,
      "txpower_dbm": 12,
      "bss": [{"ifname": "wlan1", "ssid": "ExampleNet-2G", "bssid": "02:00:5e:00:00:f1", "segment": "lan", "stations": 1}]
    }
  ],
  "devices": [
    {
      "dns": {"domains": [["music.youtube.com", 1], ["i.ytimg.com", 1]], "apps": [["YouTube", 2]], "blocked_today": 3},
      "flows": [
        ["rr3---sn-ci5gup-qxa6.googlevideo.com", "tcp", 443, 81290555, "YouTube"],
        ["rr3---sn-ci5gup-qxa6.googlevideo.com", "udp", 443, 21240555, "YouTube"]
      ],
      "ip4": "192.168.1.11",
      "ip6": ["2001:db8:1c30:16fd:82cc:5eff:fe10:1", "fe80::0:5eff:fe10:1"],
      "down_bps": 112000000,
      "up_bps": 3600000,
      "spark_down_mbps": [0, 112, 112, 112],
      "segment": "lan",
      "mac": "02:00:5e:10:00:01",
      "host": "Phone-A",
      "first_seen": 1796402850,
      "blocked": false,
      "link": {
        "ifname": "wlan0",
        "band": "5",
        "channel": 36,
        "ssid": "ExampleNet-5G",
        "type": "wifi",
        "radio": "wlan0",
        "signal_dbm": -52,
        "tx_rate_bps": 600400000,
        "rx_rate_bps": 720600000,
        "retry_pct": 13.5,
        "inactive_ms": 130,
        "standard": "ax"
      },
      "rate_src": "station",
      "act": [0.5, 1.2, 3.4, 0],
      "sig_hist": [-52, -51, -50, -53],
      "using": {"apps": [["YouTube", 4, 1796488866, 0], ["WhatsApp", 1, 1796488866, 0]], "sites": [], "ips": 0}
    },
    {
      "dns": {
        "domains": [["api.github.com", 1], ["cdn.steamcontent.com", 1]],
        "apps": [["GitHub", 1], ["Steam", 1]],
        "blocked_today": 0
      },
      "flows": [["cdn.steamcontent.com", "tcp", 443, 52300000, "Steam"], ["claude.ai", "tcp", 443, 153000, "Claude"]],
      "ip4": "192.168.1.12",
      "ip6": ["2001:db8:1c30:16fd:82cc:5eff:fe10:2", "fe80::0:5eff:fe10:2"],
      "down_bps": 2080000,
      "up_bps": 328000,
      "spark_down_mbps": [0, 2.08, 2.08, 2.08],
      "segment": "lan",
      "mac": "02:00:5e:10:00:02",
      "host": "Laptop-B",
      "first_seen": 1796488850,
      "blocked": false,
      "link": {
        "ifname": "wlan0",
        "band": "5",
        "channel": 36,
        "ssid": "ExampleNet-5G",
        "type": "wifi",
        "radio": "wlan0",
        "signal_dbm": -47,
        "tx_rate_bps": 433300000,
        "rx_rate_bps": 780000000,
        "retry_pct": 13.5,
        "inactive_ms": 1200,
        "standard": "ac"
      },
      "rate_src": "station",
      "act": [],
      "sig_hist": [],
      "using": {
        "apps": [["Claude", 1, 1796488866, 0], ["GitHub", 1, 1796488866, 0]],
        "sites": [],
        "ips": 16,
        "p2p": [6881, 16]
      }
    }
  ],
  "offline": [
    {"ip4": "192.168.1.16", "mac": "02:00:5e:10:00:06", "last_seen": 1796488852, "blocked": false},
    {"ip4": "192.168.1.18", "mac": "02:00:5e:10:00:08", "last_seen": 1796481650, "blocked": true}
  ],
  "wifi_health": {"retry_hist": {"2.4": [0, 0, 0, 0], "5": [0, 0, 0, 0]}},
  "dns": {
    "apps": [["YouTube", 2], ["Netflix", 1]],
    "source": "dnsmasq",
    "logging": true,
    "today": {"blocked": 78, "queries": 4107, "cached": 1203, "forwarded": 2803, "failed": 12}
  },
  "adblock": {
    "managed": true,
    "count": 81234,
    "blocked_today": 78,
    "on": true,
    "updated": 1796480000,
    "busy": false,
    "allow": ["allowed.example.com"],
    "top": [["ads.example.net", 40], ["tracker.example.net", 38]]
  },
  "feed": [
    [1796488860, "192.168.1.12", "cdn.steamcontent.com", "tcp", 443, 52300000],
    [1796488860, "192.168.1.17", "gateway.icloud.com", "tcp", 443, 11000]
  ],
  "history": {
    "totals": {"h1": {"rx_bytes": 32782099389, "tx_bytes": 10199357748, "wifi_bytes": 10026960190, "span_s": 2466}},
    "h1": {
      "d": [12, 13.3, 14.6, 15.9],
      "u": [0.8, 0.9, 1, 1.1],
      "w": [30.1, 32.1, 34.1, 36.1],
      "c": [900, 901, 902, 903]
    },
    "d1": {"d": [9, 9.9, 10.8, 11.7], "u": [0.6, 0.7, 0.8, 0.9], "w": [22, 23.5, 25, 26.5], "c": [850, 851, 852, 853]},
    "w1": {"d": [6, 6.7, 7.4, 8.1], "u": [0.4, 0.5, 0.5, 0.6], "w": [15, 16, 17, 18], "c": [700, 701, 702, 703]},
    "m1": {"d": [8.1, 8.2, 8.3, 8.5], "u": [0.6, 0.6, 0.6, 0.6], "w": [18, 18.2, 18.3, 18.5], "c": [706, 712, 718, 724]}
  },
  "days": ["2026-11-20", "2026-12-04", "2026-12-05"],
  "events": [
    [1795911185, "router", "reboot", "Router restarted remotely by the internet provider."],
    [1795997880, "router", "reboot", "Router restarted after a power cut or a press of the power button."]
  ],
  "sync": {"on": true, "last_ok": 1796485000, "queued": 37},
  "setup": {"tier": "full", "topology": "router"},
  "health": [],
  "vendor": {
    "ssh_guard": {
      "ok": true,
      "firmware": "AOT5222ZY_V1.0.9",
      "type": "all",
      "listening": true,
      "iface": "LAN",
      "port": 22,
      "checked": 1796488850
    }
  }
}
```

## Version history

| Schema | Phase | Change |
|---|---|---|
| 1 | before the refactor | Airtel-only document (`v: 1`); still served on `op=state&v=1`. |
| 2 | 3 (2026-12-07) | This document. |
| 2 | 3 + 5 integration (2026-12-07) | Fields added, no version change: `features`, `wans[]`, wired `link.port` with `rate_src: "port"`, segment roles. |
| 2 | 8 (2026-12-07) | Fields added, no version change: `wan.home_cc`, `app_bytes`, `devices[].app_bytes`, `router.storage[].mode` / `fallback`, `router.self.write_budget_bytes`, `caps.flow_bytes.measured`, `adblock.link`, `health` items `storage_missing` and `write_budget`, `dns.source` `adguard`, `rate_src` `flows` / `nlbwmon` in use. |
| 2 | 9 (2026-12-07) | No change to the state document. API: `op=login`, `op=logout`, `op=remote`, `X-Jiospidown: 1` on every POST; router report version 1. |
| 2 | Channels (2026-12-08) | No change to the state document. API: `op=channels` (channels document version 1) and `POST op=chan_set`. |
