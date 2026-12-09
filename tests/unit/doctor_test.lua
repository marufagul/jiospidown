-- doctor.lua (plan section 16.3): the report on both fixtures, its statuses, the router
-- identity and profile confidence, and caps derived from it (caps.reduce). The full Airtel
-- report is pinned byte for byte by golden_test (tests/golden/airtel-v2/doctor.json).
local T = ...
local json = require "luci.jsonc"
local G2 = require "golden2"
local caps = require "jiospidown.caps"

local STATUS = { ok = true, degraded = true, unavailable = true }
local IDS = { "wan.detect", "wan.counters", "lan.segments", "hosts.neigh", "hosts.leases", "hosts.ports", "wifi.radios",
              "wifi.stations", "flows.table", "flows.offload", "dns.source", "adblock.engine", "fw.block", "capture.tool",
              "mdns.socket", "crash.pstore", "geo.db", "sync.config", "net.ipv6", "sys.ram", "sys.cpu", "sys.clock", "sys.runtime" }

local function report(fixture, env)
  local out, err = G2.doctor(T.fixture(fixture), env)
  T.eq(err, "", "stderr")
  local r = json.parse(out)
  T.ok(type(r) == "table", "doctor prints JSON: " .. out:sub(1, 200))
  return r
end

local function shape(r)
  T.eq(r.v, 1); T.ok(type(r.ts) == "number", "ts"); T.eq(r.running, false)
  T.ok(r.tier == "full" or r.tier == "standard" or r.tier == "light", "tier " .. tostring(r.tier))
  T.ok(r.topology == "router" or r.topology == "ap" or r.topology == "unknown", "topology")
  local seen = {}
  for _, c in ipairs(r.checks) do
    T.ok(STATUS[c.status], c.id .. ": status " .. tostring(c.status))
    T.ok(type(c.summary) == "string" and c.summary ~= "", c.id .. ": summary")
    if c.status ~= "ok" then T.ok(c.why, c.id .. ": a reason when not ok") end
    if c.fix and c.fix.cmd then T.ok(c.fix.cmd ~= "", c.id .. ": no empty fix command") end
    seen[c.id] = c
  end
  for _, id in ipairs(IDS) do T.ok(seen[id], "check " .. id) end
  return seen
end

T.test("doctor: generic fixture, JioRouter AX6000 profile, apk fixes on 25.12", function()
  local r = report("generic-synthetic")
  local c = shape(r)
  T.eq(r.router.profile.id, "jiorouter-ax6000")
  T.eq(r.router.profile.confidence, "exact")
  T.eq(r.router.profile.matched_by, "board_name")
  T.eq(c["dns.source"].status, "ok"); T.eq(c["dns.source"].src, "dnsmasq")
  T.eq(c["fw.block"].status, "unavailable"); T.eq(c["fw.block"].why, "iptables_missing")
  T.eq(c["crash.pstore"].status, "unavailable")
  T.eq(c["capture.tool"].fix.cmd, "apk add tcpdump-mini")
  T.eq(r.probes.dns, "dns_dnsmasq")
end)

T.test("doctor: caps.reduce derives caps from the checks", function()
  local g = caps.reduce(report("generic-synthetic"))
  T.eq(g.profile, "jiorouter-ax6000")
  T.same(g.dns, { ok = true, src = "dnsmasq" })
  T.same(g.block, { ok = false, why = "iptables_missing" })
  T.eq(g.crash.ok, false)
  T.same(g.vendor, {})
  -- every feature is { ok, src | why }
  for _, f in ipairs(caps.FEATURES) do
    local x = g[f[1]]
    T.ok(type(x) == "table" and type(x.ok) == "boolean", f[1] .. ".ok")
    if not x.ok then T.ok(type(x.why) == "string", f[1] .. ".why") end
  end
end)

T.test("doctor: text rendering", function()
  local out = G2.doctor(T.fixture("generic-synthetic"), { JIOSPIDOWN_DOCTOR_TEXT = "1" })
  T.match(out, "Supported router detected: JioRouter AX6000")
  T.match(out, "%[ok  %] wan%.detect")
  T.match(out, "fix: Install it%.  apk add tcpdump%-mini")
  T.match(G2.doctor(T.fixture("generic/container-25.12.6"), { JIOSPIDOWN_DOCTOR_TEXT = "1" }), "Unknown router, using generic mode")
end)
