-- jiospidownd.lua on the synthetic stock-OpenWrt fixture: the Jio/generic profile with everything
-- auto-detected produces a sane schema v2 document.
local T = ...
local G = require "golden"
local json = require "luci.jsonc"

T.test("jiospidownd --oneshot on generic-synthetic (v2, and v1 built from it)", function()
  local r = G.run("native", "oneshot", T.fixture("generic-synthetic"))
  local out = T.readf(r.tmp .. "/stdout") or ""
  G.cleanup(r)
  T.eq(r.stderr, "", "stderr")
  local s = json.parse(out)
  T.ok(type(s) == "table", "state document is JSON: " .. out:sub(1, 200))
  T.eq(s.schema, 2)
  T.eq(s.v, nil, "no v1 version field in v2")
  T.eq(s.wan.ifname, "pppoe-wan")
  T.eq(s.lan.segments[1].role, "lan")
  T.eq(s.lan.segments[1].ip4, "192.168.1.1")
  T.eq(#s.radios, 2)
  T.eq(s.radios[1].id, "radio0"); T.eq(s.radios[1].bss[1].ifname, "phy0-ap0")
  T.eq(s.caps.profile, "jiorouter-ax6000")   -- Jio profile match: generic behaviour + jio block
  T.eq(s.caps.wifi.ok, true); T.eq(s.caps.wifi.src, "hostapd+iw")
  T.eq(s.wan.kind, "pppoe"); T.eq(s.wan.phys_ifname, "wan")
  T.eq(s.features.per_device_domains, false)
  -- the bridge FDB (hosts_fdb): the NAS alone behind DSA port lan2 is wired, with that port's rate
  T.same(s.caps.wired_hosts, { ok = true, src = "neigh+fdb" })
  T.eq(s.caps.host_rates.wired, "port")
  local nas
  for _, d in ipairs(s.devices) do if d.mac == "02:00:5e:20:00:30" then nas = d end end
  T.ok(nas, "wired NAS listed")
  T.same(nas.link, { type = "wired", port = "lan2" })
  T.eq(nas.rate_src, "port"); T.eq(nas.down_bps, 6000000); T.eq(nas.up_bps, 1000000)
  T.ok(type(s.health) == "table" and #s.health == 0, "health[] placeholder")
  local wifi = 0
  for _, d in ipairs(s.devices) do
    T.ok(d.ip4 == nil or d.ip4:match("^192%.168%.1%."), "device ip in the LAN")
    T.ok(d.link and d.link.type, "every device has link.type")
    if d.link.type == "wifi" then wifi = wifi + 1 end
    -- public default: no per-device site lists (config per_device_domains)
    T.eq(d.dns and d.dns.domains, nil, "no per-device domains by default")
  end
  T.ok(wifi >= 2, "stations seen")
end)
