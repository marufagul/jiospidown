-- Hardening v1.2.0 unit tests:
--   geo.lua packed cache + PB_CAP/PB_LOW + pbsweep/pbtrim (incl. backwards clock jump)
--   dnsstate.lua dnsdecay pruning recent/recentfg across wired & IPv6 clients
--   insights.lua refreeze compaction & valid JSON encoding (no double-encoding / data loss)
--   flows_nlbwmon.lua M.parse safety checks + run_for timeout/restart/cooldown guard
--   netguard.lua audit_advisories (GHSA-xw5v-mhq7-h2w7 & GHSA-w2jm-pvcf-5gwp)
--   uplinks.lua decode_pppoe_log + parse_vlan_candidates + ISP_VLAN_PRESETS
local T = ...
local sys = require "jiospidown.sys"
local GEO = require "jiospidown.analytics.geo"
local I = require "jiospidown.analytics.insights"
local DNS = require "jiospidown.analytics.dnsstate"
local NLBW = require "jiospidown.probes.flows_nlbwmon"
local NG = require "jiospidown.netguard"
local UL = require "jiospidown.uplinks"

------------------------------------------------------------------ geo
T.test("geo: cache_pack/cache_unpack round-trip and integer cache storage", function()
  local cases = { { 0, 0 }, { 1, 0 }, { 0, 255 }, { 42, 17 }, { 255, 255 } }
  for _, c in ipairs(cases) do
    local packed = GEO.cache_pack(c[1], c[2])
    T.eq(type(packed), "number")
    T.eq(packed, c[1] * 256 + c[2])
    local cc, og = GEO.cache_unpack(packed)
    T.eq(cc, c[1])
    T.eq(og, c[2])
  end
  T.eq(GEO.PB_CAP, 3000)
  T.eq(GEO.PB_LOW, 500)
end)

T.test("geo: where() caches packed integer and returns identical cc, owner", function()
  local saved_ins, saved_q = I.INS, I.q
  local saved_gfind = GEO.gfind
  local ok, err = pcall(function()
    I.INS, I.q = {}, {}
    GEO.init({ cfg = { low_mem = true } })
    T.eq(GEO.pb_cap(), 500)
    GEO.init({ cfg = {} })
    T.eq(GEO.pb_cap(), 3000)
    I.q.geo = {
      cc = { [0] = "--", [1] = "IN", [2] = "US" },
      org = { [0] = "", [3] = "Cloudflare" },
      cache = {},
      nc = 0,
    }
    local calls = 0
    GEO.gfind = function(k)
      calls = calls + 1
      return k == 1 and 1 or 3
    end
    local cc1, og1 = GEO.where("1.1.1.1")
    T.eq(cc1, "IN"); T.eq(og1, "Cloudflare")
    T.eq(calls, 2)
    T.eq(type(I.q.geo.cache["1.1.1.1"]), "number")
    local cc2, og2 = GEO.where("1.1.1.1")
    T.eq(cc2, "IN"); T.eq(og2, "Cloudflare")
    T.eq(calls, 2, "second lookup served from packed cache")
    -- index 0/0 packs to 0 and must still hit cache
    GEO.gfind = function() calls = calls + 1; return 0 end
    local cc3, og3 = GEO.where("2.2.2.2")
    T.eq(cc3, "--"); T.eq(og3, "")
    T.eq(I.q.geo.cache["2.2.2.2"], 0)
    local cc4, og4 = GEO.where("2.2.2.2")
    T.eq(cc4, "--"); T.eq(og4, "")
    T.eq(calls, 4, "packed 0 cache entry hits cleanly")
  end)
  GEO.gfind = saved_gfind
  I.INS, I.q = saved_ins, saved_q
  if not ok then error(err, 0) end
end)

T.test("geo: pbsweep drops idle > 1800s and guards backwards clock jump", function()
  local saved_ins, saved_q = I.INS, I.q
  local ok, err = pcall(function()
    I.INS, I.q = {}, {
      pb = {
        ["1.1.1."] = { "1.1.1.1", 100, 1000 },   -- idle 2000s -> drop
        ["2.2.2."] = { "2.2.2.2", 200, 1200 },   -- idle 1800s -> keep
        ["3.3.3."] = { "3.3.3.3", 300, 2900 },   -- idle 100s  -> keep
        ["4.4.4."] = { "4.4.4.4", 400, 5000 },   -- future ts (clock jumped back) -> keep & clamp
      },
      npb = 4,
    }
    GEO.init({ cfg = {} })
    local old_pb = I.q.pb
    local kept = GEO.pbsweep(3000)
    T.eq(kept, 3)
    T.eq(I.q.npb, 3)
    T.ok(I.q.pb ~= old_pb, "rebuilt fresh table")
    T.eq(I.q.pb["1.1.1."], nil)
    T.ok(I.q.pb["2.2.2."] ~= nil)
    T.ok(I.q.pb["3.3.3."] ~= nil)
    T.ok(I.q.pb["4.4.4."] ~= nil)
    T.eq(I.q.pb["4.4.4."][3], 3000, "future timestamp clamped on backwards clock jump")
  end)
  I.INS, I.q = saved_ins, saved_q
  if not ok then error(err, 0) end
end)

T.test("geo: pbtrim drops idle > 300s then lowest-traffic half when full", function()
  local saved_ins, saved_q = I.INS, I.q
  local ok, err = pcall(function()
    -- Case 1: idle eviction brings count below cap without dropping active prefixes
    I.INS, I.q = {}, {
      pb = {
        ["a"] = { "1.0.0.1", 10, 100 },   -- idle 900s -> drop
        ["b"] = { "1.0.0.2", 20, 699 },   -- idle 301s -> drop
        ["c"] = { "1.0.0.3", 30, 700 },   -- idle 300s -> keep
        ["d"] = { "1.0.0.4", 40, 950 },   -- active -> keep
      },
      npb = 4,
    }
    GEO.init({ cfg = {} })
    T.eq(GEO.pbtrim(1000, 3), 2)
    T.eq(I.q.npb, 2)
    T.ok(I.q.pb["c"] ~= nil and I.q.pb["d"] ~= nil)

    -- Case 2: all active at cap -> drop lowest-traffic half
    I.q.pb = {
      ["p1"] = { "10.0.1.1", 100, 1000 },
      ["p2"] = { "10.0.2.1", 200, 1000 },
      ["p3"] = { "10.0.3.1", 300, 1000 },
      ["p4"] = { "10.0.4.1", 400, 1000 },
      ["p5"] = { "10.0.5.1", 500, 1000 },
      ["p6"] = { "10.0.6.1", 600, 1000 },
    }
    I.q.npb = 6
    T.eq(GEO.pbtrim(1000, 6), 3)
    T.eq(I.q.npb, 3)
    T.ok(I.q.pb["p4"] ~= nil and I.q.pb["p5"] ~= nil and I.q.pb["p6"] ~= nil)
    T.eq(I.q.pb["p1"], nil)
    T.eq(I.q.pb["p2"], nil)
    T.eq(I.q.pb["p3"], nil)
  end)
  I.INS, I.q = saved_ins, saved_q
  if not ok then error(err, 0) end
end)

------------------------------------------------------------------ dnsstate
T.test("dnsstate: decay prunes recent and recentfg > 600s for wired and IPv6 clients", function()
  local d = DNS.dns
  local old_rec, old_fg, old_byip, old_apps = d.recent, d.recentfg, d.byip, d.apps
  local ok, err = pcall(function()
    d.byip = { ["192.168.1.50"] = { ["example.com"] = 0.4 } }
    d.apps = { ["YouTube"] = 2 }
    d.recent = {
      ["192.168.1.10"] = { ["YouTube"] = 100, ["Netflix"] = 500 },            -- wired IPv4: mixed
      ["192.168.1.20"] = { ["Spotify"] = 399 },                               -- wired IPv4: all stale -> drop IP
      ["2409:40d2:0000:0000:0000:0000:0000:000a"] = { ["Steam"] = 200 },      -- IPv6: all stale -> drop IP
      ["2409:40d2:0000:0000:0000:0000:0000:000b"] = { ["Twitch"] = 900, ["Zoom"] = 1500 }, -- IPv6: recent + future ts
    }
    d.recentfg = {
      ["192.168.1.10"] = { ["YouTube"] = 100 },                               -- stale -> drop IP
      ["2409:40d2:0000:0000:0000:0000:0000:000a"] = { ["Steam"] = 450 },      -- fresh (550s old) -> keep
      ["2409:40d2:0000:0000:0000:0000:0000:000c"] = { ["GitHub"] = 300 },     -- stale -> drop IP
    }
    DNS.decay(1000)
    T.eq(d.recent["192.168.1.10"]["YouTube"], nil)
    T.eq(d.recent["192.168.1.10"]["Netflix"], 500)
    T.eq(d.recent["192.168.1.20"], nil, "empty wired IPv4 subtable dropped")
    T.eq(d.recent["2409:40d2:0000:0000:0000:0000:0000:000a"], nil, "empty IPv6 subtable dropped")
    T.eq(d.recent["2409:40d2:0000:0000:0000:0000:0000:000b"]["Twitch"], 900)
    T.eq(d.recent["2409:40d2:0000:0000:0000:0000:0000:000b"]["Zoom"], 1000, "future ts clamped")
    T.eq(d.recentfg["192.168.1.10"], nil)
    T.eq(d.recentfg["2409:40d2:0000:0000:0000:0000:0000:000a"]["Steam"], 450)
    T.eq(d.recentfg["2409:40d2:0000:0000:0000:0000:0000:000c"], nil)
    T.eq(d.byip["192.168.1.50"], nil)
  end)
  d.recent, d.recentfg, d.byip, d.apps = old_rec, old_fg, old_byip, old_apps
  if not ok then error(err, 0) end
end)

------------------------------------------------------------------ insights
T.test("insights: refreeze compacts past days once and encode splices valid objects", function()
  local tmp = T.tmpdir()
  local saved_ins, saved_q = I.INS, I.q
  local ok, err = pcall(function()
    I.init({ cfg = { run_dir = tmp, data_dir = tmp, wan = "wan", oneshot = true }, P = { events = {} } })
    I.INS.days = {
      ["2026-12-25"] = { rx = 111, tx = 222, geo = { v = 2, c = { IN = 111 }, w = { ["1.1.1."] = { b = 5 } } }, dev = { ["aa:bb:cc:dd:ee:01"] = { h = I.z24(), s = { ["100% test"] = 60 } } } },
      ["2026-12-26"] = { rx = 333, tx = 444, dev = {} },
      ["2026-12-27"] = { rx = 555, tx = 666, dev = {} },
    }
    T.eq(I.refreeze("2026-12-27"), 2)
    T.eq(type(I.INS.days["2026-12-25"]), "string")
    T.eq(type(I.INS.days["2026-12-26"]), "string")
    T.eq(type(I.INS.days["2026-12-27"]), "table")
    -- second call is a safe no-op
    T.eq(I.refreeze("2026-12-27"), 0)
    local encoded = I.encode()
    local parsed = sys.json.parse(encoded)
    T.eq(type(parsed.days["2026-12-25"]), "table", "past day encoded as JSON object, not string")
    T.eq(parsed.days["2026-12-25"].rx, 111)
    T.eq(parsed.days["2026-12-25"].tx, 222)
    T.eq(parsed.days["2026-12-25"].geo.w, nil, "pending wait table stripped on freeze")
    T.eq(parsed.days["2026-12-25"].dev["aa:bb:cc:dd:ee:01"].s["100% test"], 60, "percent sign preserved safely")
    T.eq(parsed.days["2026-12-27"].rx, 555)
  end)
  I.INS, I.q = saved_ins, saved_q
  os.execute("rm -rf " .. tmp)
  if not ok then error(err, 0) end
end)

------------------------------------------------------------------ flows_nlbwmon
T.test("flows_nlbwmon: parse safety checks and timeout/restart/cooldown guard", function()
  T.eq(NLBW.parse(nil), nil)
  T.eq(NLBW.parse(""), nil)
  T.eq(NLBW.parse("not json"), nil)
  T.eq(NLBW.parse('{"columns":[123,"mac","rx_bytes","tx_bytes"],"data":[null,"bad",[0,"02:00:5e:00:00:01",100,50]]}')["02:00:5e:00:00:01"].rx_bytes, 100)

  local saved_run_for, saved_exec, saved_replay = sys.run_for, sys.exec, sys.replay
  local ok, err = pcall(function()
    local restarts = {}
    local mode = "timeout"
    local seen_timeout
    sys.replay = false
    sys.run_for = function(cmd, secs)
      seen_timeout = secs
      if mode == "timeout" then return "", "timeout" end
      return '{"columns":["ip","mac","rx_bytes","tx_bytes"],"data":[["192.168.1.9","02:00:5e:00:00:09",10,20]]}', nil
    end
    sys.exec = function(cmd) restarts[#restarts + 1] = cmd; return 0 end

    NLBW.reset_guard()
    local r1, e1 = NLBW.read(1000)
    T.eq(r1, nil); T.eq(e1, "nlbwmon_timeout"); T.eq(seen_timeout, 10)
    T.eq(NLBW.state.fails, 1); T.eq(#restarts, 0, "no restart on first timeout")

    local r2, e2 = NLBW.read(1010)
    T.eq(r2, nil); T.eq(e2, "nlbwmon_timeout")
    T.eq(NLBW.state.fails, 2); T.eq(#restarts, 1, "restart after 2 consecutive timeouts")
    T.match(restarts[1], "/etc/init%.d/nlbwmon restart")

    -- within 300s cooldown: no second restart
    NLBW.read(1200)
    T.eq(#restarts, 1, "cooldown suppresses thrash restart")

    -- after 300s cooldown: allowed again
    NLBW.read(1310)
    T.eq(#restarts, 2, "restart allowed after 300s cooldown")

    -- replay mode never restarts
    sys.replay = true
    NLBW.reset_guard()
    NLBW.read(2000); NLBW.read(2010)
    T.eq(#restarts, 2, "replay mode suppresses restart")

    -- success resets fail counter
    mode = "ok"
    local r_ok = NLBW.read(2020)
    T.eq(NLBW.state.fails, 0)
    T.eq(r_ok["02:00:5e:00:00:09"].tx_bytes, 20)
  end)
  sys.run_for, sys.exec, sys.replay = saved_run_for, saved_exec, saved_replay
  NLBW.reset_guard()
  if not ok then error(err, 0) end
end)

------------------------------------------------------------------ netguard
T.test("netguard: audit_advisories detects GHSA-xw5v-mhq7-h2w7 and GHSA-w2jm-pvcf-5gwp", function()
  local both = NG.audit_advisories("25.12.6", "6.12.40.3.1.20261112-r1")
  T.eq(#both, 2)
  T.eq(both[1].id, "GHSA-xw5v-mhq7-h2w7")
  T.eq(both[1].severity, "high")
  T.eq(both[2].id, "GHSA-w2jm-pvcf-5gwp")
  T.eq(both[2].severity, "medium")

  local patched = NG.audit_advisories("25.12.7", "3.1.20261113-r1")
  T.eq(#patched, 0)

  local newer = NG.audit_advisories("25.12.10", "3.1.20261201")
  T.eq(#newer, 0, "numeric compare handles 25.12.10 > 25.12.7")

  local other_branch = NG.audit_advisories("24.10.4", nil)
  T.eq(#other_branch, 0, "24.10 branch not flagged for 25.12.x ustream-ssl advisory")

  local only_awg = NG.audit_advisories("24.10.4", "3.1.20261112")
  T.eq(#only_awg, 1)
  T.eq(only_awg[1].id, "GHSA-xw5v-mhq7-h2w7")
end)

------------------------------------------------------------------ uplinks
T.test("uplinks: decode_pppoe_log maps all common pppd errors", function()
  local log = table.concat({
    "daemon.warn pppd[1234]: Timeout waiting for PADO packets",
    "daemon.err pppd[1234]: PAP authentication failed",
    "daemon.err pppd[1234]: CHAP authentication failed",
    "daemon.warn pppd[1234]: LCP: timeout sending Config-Requests",
    "daemon.notice pppd[1234]: Modem hangup",
    "daemon.notice pppd[1234]: Peer not responding",
    "daemon.warn pppd[1234]: Timeout waiting for PADO packets",
  }, "\n")
  local errs = UL.decode_pppoe_log(log)
  T.eq(#errs, 6, "deduplicated across repeated lines")
  T.eq(errs[1].code, "pado_timeout")
  T.eq(errs[2].code, "pap_auth_failed")
  T.eq(errs[3].code, "chap_auth_failed")
  T.eq(errs[4].code, "lcp_timeout")
  T.eq(errs[5].code, "modem_hangup")
  T.eq(errs[6].code, "peer_not_responding")
  for _, e in ipairs(errs) do
    T.ok(type(e.cause) == "string" and #e.cause > 10)
    T.ok(type(e.fix) == "string" and #e.fix > 10)
  end
  T.eq(#UL.decode_pppoe_log(""), 0)
end)

T.test("uplinks: parse_vlan_candidates and ISP_VLAN_PRESETS", function()
  local uci = table.concat({
    "network.wan=interface",
    "network.wan.proto='pppoe'",
    "network.wan.device='eth0.1015'",
    "network.wan.mtu='1480'",
    "network.iptv.vid='35'",
  }, "\n")
  local log = "kern.info kernel: eth0.100: entered promiscuous mode\nuser.info netifd: probing VLAN 101 and vid=99999 192.168.1.1"
  local r = UL.parse_vlan_candidates(uci, log)
  T.same(r.active_vlans, { 1015, 35 })
  T.same(r.log_vlans, { 100, 101 })
  T.eq(r.mtu, 1480)
  T.same(r.mtu_candidates, { 1492, 1480 })
  T.eq(r.presets, UL.ISP_VLAN_PRESETS)
  T.eq(#UL.ISP_VLAN_PRESETS, 7)
  -- all preset VLANs appear in candidates (100, 1015, 101, 35, 10, 20, 7) without duplicates
  local seen = {}
  for _, v in ipairs(r.candidates) do
    T.eq(seen[v], nil, "no duplicate VLAN " .. tostring(v))
    seen[v] = true
  end
  for _, want in ipairs({ 100, 1015, 101, 35, 10, 20, 7 }) do
    T.eq(seen[want], true, "preset VLAN present: " .. tostring(want))
  end
  -- default MTU falls back to 1492 when absent
  T.eq(UL.parse_vlan_candidates("", "").mtu, 1492)
end)
