# Router profiles and the supported-router registry

A profile is a Lua file in `router/lib/jiospidown/profiles/` that says what is true of one router
model or firmware. Most routers need none: the `generic` profile detects interfaces, Wi-Fi, DNS
and the rest on the router itself. A profile exists for two reasons:

1. **Registry entry.** The router works in generic mode and someone has run jiospidown on it. The
   profile is data only: name, how to recognise it, what was tested and what works. `jiospidown
   doctor` then names the router, and [docs/hardware.md](hardware.md) lists it.
2. **Vendor / Brand integrations.** Model-specific extensions or stock-router web adapters:
   - On OpenWrt routers, `router/lib/jiospidown/profiles/jiorouter_ax6000.lua` and `router/lib/jiospidown/jio/` (VLAN/464XLAT/WED, Stubby DoT, USB SMB/DLNA, SIP/printer/tunnel probes) provide the worked example.
   - On non-rooted stock routers (`universal` branch), `agent/adapters/vendors.mjs` fingerprints routers via HTTP headers, `<title>` tags, UPnP XML, SNMP `sysDescr`, and gateway MAC OUI (`Reliance Jio`, `TP-Link`, `ASUS`, `Nokia/Airtel`, `Huawei`, `ZTE`, `MikroTik`, `Ubiquiti`, `NETGEAR`, `D-Link`, `Tenda`, `GL.iNet`, `OpenWrt LuCI`) and polls optional HTTP/REST APIs without SSH or firmware mods.

## Registry entry (data only)

```lua
-- router/lib/jiospidown/profiles/jiorouter_ax6000_jidu6101.lua
return {
  id = "jiorouter-ax6000-jidu6101",        -- file name: id with every non-alphanumeric as "_"
  name = "JioRouter AX6000 (JIDU6101)",
  vendor_name = "JioRouter", soc = "MediaTek MT7986A",
  match = {                                -- any rule set may match; in a set, every key must
    { board_name = "jiorouter,ax6000-jidu6101" },   -- exact (/tmp/sysinfo/board_name)
    { model = "^JioRouter AX6000" },                -- a Lua pattern (/tmp/sysinfo/model)
  },
  family = { target = "mediatek/filogic" }, -- untested routers on this target get "family" confidence
  firmware = { openwrt = ">=25.12" },
  extends = "generic",                      -- everything not set here comes from generic
  install = { "apk" },                      -- apk, ipk, tarball
  tested = {
    { firmware = "OpenWrt 25.12.6", jiospidown = "0.9.0", date = "2027-01", by = "your-github-name", status = "works" },
  },
  features = { wifi = "ok", wired = "ok", flow_bytes = "ok-sw-offload", crash = "ok", usb = "ok" },
  status = "works",
  notes = "Hardware offload: per-app data estimated.",
}
```

| Field | Meaning |
|---|---|
| `id` | Unique, lowercase, `vendor-model`. The file name is the id with `-` written as `_`. |
| `name`, `vendor_name`, `soc` | Shown by the doctor and in the hardware table. (`vendor` is taken: it lists vendor Lua modules.) |
| `match` | A list of rule sets. Keys: `board_name` (exact), `model`, `target` (Lua patterns). A vendor profile may use a function `match(sys)` instead. An empty list means "listed, never detected". |
| `family.target` | OpenWrt target (`mediatek/filogic`). Generic routers on the same target are reported as "similar routers work". |
| `firmware` | `{ openwrt = ">=24.10" }` for OpenWrt; `{ vendor = "..." }` for vendor firmware (no package manager: the doctor offers no `apk add` fixes). |
| `extends` | Normally `"generic"`. `defaults`, `probes`, `quirks` and `board` are merged key by key. |
| `tested` | One entry per firmware version tried: `firmware`, `jiospidown` version, `date` (YYYY-MM), `by`, `status` (`works`, `partial`, `broken`). |
| `features` | `wifi`, `wired`, `flow_bytes`, `crash`, `usb`: `ok`, `ok-sw-offload`, `estimated`, `list-only`, `expected`, `to-measure`, `none`, `auto`. |
| `status`, `notes` | One word for the table, one paragraph for the notes. |

The doctor's confidence (plan section 16.3):

| Confidence | When |
|---|---|
| `exact` | The profile matched and a `tested` entry with status `works` has the same OpenWrt major.minor (any entry, for vendor firmware). |
| `family` | The profile matched but this firmware is untested, or a generic router on a target a profile claims. |
| `generic` | OpenWrt 24.10 or newer, board not in the registry. |
| `unsupported` | Older OpenWrt or vendor firmware without a profile. |

## Adding your router

1. Install jiospidown and finish setup. Check that the dashboard shows what you expect.
2. On the router: `jiospidown doctor --report > report.json`. The report holds the doctor's result
   and the raw output of the commands and files the probes read. It is **redacted by default**:
   - MAC addresses keep their vendor prefix only (`a4:83:e7:00:00:01`); random ones are replaced whole.
   - Public IPv4 addresses become `198.18.x.y`, CGNAT ones `100.127.x.y`, every IPv6 unicast address
     `2001:db8:0:ffff::n` (`fe80::n` link-local). Private ranges (192.168/16, 10/8, 172.16/12) are kept.
   - SSIDs become `SSID-n`, device and router host names `Host-n`, wherever they appear.
   - Domains become `domain-n.example`.
   - Any field named like a key, password, PSK, token, secret, private key or serial number is
     replaced by `<redacted>`, and so is any long token-like string.
   - jiospidown's own data (access key, setup code, sync tokens, device names, DNS logs) is never
     read into the report, and the connection table is cut to its first 20 lines.

   The same value always becomes the same token within one report, so the structure (which
   device is on which port) survives. Read the file before you share it.
   `--no-redact` exists for debugging your own router; do not post that output.
3. Open an issue with the **Router report** template and attach the file. jiospidown never sends
   anything by itself; there is no telemetry.
4. A maintainer (or you, in a pull request) turns it into a fixture and a profile:
   ```
   docker run --rm -v "$PWD":/src -w /src jiospidown-test:25.12.6 \
     lua dev/report-to-fixture.lua report.json tests/fixtures/<id>
   ```
   writes the replay fixture (`cmd/`, `fs/`) plus `report-doctor.json`. Then add
   `router/lib/jiospidown/profiles/<id>.lua`, list the id in `M.PROFILES` in
   `router/lib/jiospidown/config.lua`, and regenerate the hardware table:
   ```
   docker run --rm -v "$PWD":/src -w /src jiospidown-test:25.12.6 lua dev/gen-hardware.lua
   ```
5. `dev/test.sh` must pass. The pull-request template has the checklist.

## Vendor profile (code)

For firmware that generic mode cannot read, a profile can also:

- set `defaults` (interface names, paths, `run_dir`, `data_tier`, ISP name),
- pin probes per domain (`probes = { wifi = "wifi_iw", fw = "fw_iptables" }`, `"none"` to turn a
  domain off),
- add `quirks` (`flow_bytes = false` when a fast path hides bytes, `hostname_ignore`,
  `klog_keep`, `klog_drop`),
- load vendor modules (`vendor = { "jiospidown.vendor.<name>.<module>" }`), which answer hooks such
  as crash wording or extra Settings cards.

Strings that are true of one vendor's firmware (interface names, paths, product names) may only
appear in that profile and its `vendor/<name>/` folder: `dev/check-names.sh` guards legacy and
vendor-specific strings. `router/lib/jiospidown/profiles/jiorouter_ax6000.lua` is the complete
device profile example; see [docs/hardware.md](hardware.md) for the generated compatibility matrix.

## Testing a profile without the router

```
docker run --rm -v "$PWD":/src -w /src jiospidown-test:25.12.6 \
  sh -c 'mkdir -p /tmp/b/data /tmp/r; JIOSPIDOWN_REPLAY=tests/fixtures/<id> JIOSPIDOWN_BASE=/tmp/b JIOSPIDOWN_RUN=/tmp/r JIOSPIDOWN_DOCTOR_TEXT=1 lua tests/harness/doctor.lua'
docker run --rm -v "$PWD":/src -w /src jiospidown-test:25.12.6 sh dev/oneshot.sh tests/fixtures/<id>   # the state document
```
