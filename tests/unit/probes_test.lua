-- The probe interface (plan section 4): every probe module has detect(ctx) -> score, why and
-- new(ctx) -> object; caps.select picks one per domain. Run in replay on both fixtures, plus
-- the method shapes the analytics rely on and the dnsmasq line classifier.
local T = ...
local sys = require "jiospidown.sys"
local caps = require "jiospidown.caps"

-- fn(ctx) with sys replaying a fixture and the config loaded from it
local function on(fixture, fn, env, norun)
  local tmp = T.tmpdir()
  os.execute("mkdir -p " .. tmp .. "/base/data " .. tmp .. "/run")
  if not norun then os.execute("cp -R '" .. T.fixture(fixture) .. "'/run/. " .. tmp .. "/run/ 2>/dev/null") end
  local getenv = sys.getenv
  sys.getenv = function(k)
    if k == "JIOSPIDOWN_RUN" then return tmp .. "/run" end
    if env and env[k] ~= nil then return env[k] end
    if k:match("^JIOSPIDOWN_") then return nil end
    return getenv(k)
  end
  sys.setup({ replay = T.fixture(fixture), own = { BASE = tmp .. "/base", RUN = tmp .. "/run" } })
  local ok, err = pcall(function()
    local cfg = require("jiospidown.config").load({ base = tmp .. "/base" })
    fn({ cfg = cfg, vcall = function() end, vendor = {}, base = tmp .. "/base", scriptenv = "", probes = {} })
  end)
  sys.getenv = getenv
  sys.setup({})
  os.execute("rm -rf " .. tmp)
  if not ok then error(err, 0) end
end

local PROBES = { "system_proc", "net_proc", "wifi_iw", "hosts_neigh", "flows_procfs", "dns_dnsmasq", "dns_none",
                 "adblock_hosts", "fw_iptables", "crash_pstore",
                 "system_ubus", "net_ubus", "wifi_hostapd", "hosts_leases", "hosts_fdb", "fw_nft", "dnsmasq_uci", "storage", "crash_ramoops" }

T.test("probes: every module has detect/new, SRC and DOMAIN", function()
  for _, n in ipairs(PROBES) do
    local m = caps.load(n)
    T.ok(m, n .. " loads as a probe")
    T.ok(type(m.SRC) == "string" and m.SRC ~= "", n .. ".SRC")
    T.ok(caps.CANDIDATES[m.DOMAIN], n .. ".DOMAIN is a domain")
    local found = false
    for _, c in ipairs(caps.CANDIDATES[m.DOMAIN]) do if c == n then found = true end end
    T.ok(found, n .. " is a candidate of its domain")
  end
end)

-- generic-synthetic is a stock 25.12 router: hostapd's ubus objects (85) beat iw (10). hostapd
-- has the authoritative client list, per-client bytes and del_client for kicks; iw fills in
-- width, retries and inactive time (src "hostapd+iw"). netifd answers, so net_ubus (80) wins.
T.test("caps.select on the generic fixture without a query log: dns_none", function()
  on("generic-synthetic", function(ctx)
    local chosen, det, names = caps.select(ctx)
    T.eq(names.wifi, "wifi_hostapd"); T.eq(names.dns, "dns_none"); T.eq(names.net, "net_ubus"); T.eq(names.system, "system_ubus")
    T.eq(names.ports, "hosts_fdb"); T.eq(names.leases, "hosts_leases")
    T.eq(chosen.wifi.SRC, "hostapd+iw"); T.eq(chosen.wifi.RETRIES, true)
    local st = chosen.wifi:stations()
    T.eq(st["02:00:5e:20:00:01"].channel, 36, "stations carry the channel (join events)")
    T.eq(st["02:00:5e:20:00:01"].band, "5")
    T.eq(chosen.hosts:ports()["02:00:5e:20:00:30"], "lan2", "hosts_p:ports() from the bridge FDB")
    T.ok(#chosen.hosts:leases() >= 3, "hosts_p:leases() includes the DHCP leases")
    T.ok(chosen.net:ping("1.1.1.1"), "net_ubus:ping()")
    T.same(chosen.dns:poll(), {}); T.same(chosen.dns:seed(), {})
    local why
    for _, d in ipairs(det) do if d.name == "dns_dnsmasq" then why = d.why end end
    T.eq(why, "no_dnsmasq")
    T.eq(chosen.net:topology().wan.ifname, "pppoe-wan")
    local r = chosen.wifi:radios()
    T.eq(r[1].id, "radio0"); T.eq(r[1].bss[1].ifname, "phy0-ap0")
    T.eq(chosen.wifi:radios()[1].id, "radio0", "radios() again (a table field once shadowed the method)")
  end, nil, true)
end)

T.test("caps.select: a config pin wins whatever its score", function()
  on("generic-synthetic", function(ctx)
    ctx.cfg.probe_dns = "dns_dnsmasq"
    local _, det, names = caps.select(ctx)
    T.eq(names.dns, "dns_dnsmasq")
    local n = 0
    for _, d in ipairs(det) do
      if d.domain == "dns" and d.pinned then n = n + 1; T.eq(d.name, "dns_dnsmasq"); T.eq(d.score, 0); T.eq(d.chosen, true) end
      if d.domain == "dns" and not d.pinned then T.eq(d.chosen, nil, d.name .. " not chosen") end
    end
    T.eq(n, 1, "one pinned dns detection")
  end, nil, true)
end)

T.test("dns_dnsmasq.parse_line: every kind", function()
  local D = require "jiospidown.probes.dns_dnsmasq"
  local function k(l) return D.parse_line(l) end
  local q = k("Dec  5 22:09:00 dnsmasq[1]: query[A] WWW.YouTube.com from 192.168.1.11")
  T.same(q, { kind = "query", qtype = "A", name = "www.youtube.com", client = "192.168.1.11" })
  T.eq(k("Dec  5 22:09:00 dnsmasq[1]: 17 192.168.1.11/5353 query[AAAA] a.example from 192.168.1.11").id, 17)
  T.same(k("dnsmasq[1]: reply a.example is <CNAME>"), { kind = "cname", name = "a.example", value = "<CNAME>", cached = false })
  T.same(k("dnsmasq[1]: cached b.example is 192.0.2.1"), { kind = "answer", name = "b.example", value = "192.0.2.1", cached = true })
  T.eq(k("dnsmasq[1]: reply c.example is SERVFAIL").kind, "failed")
  T.same(k("dnsmasq[1]: /tmp/jiospidown/adblock.hosts Ads.Example is 0.0.0.0"), { kind = "blocked", name = "ads.example", value = "0.0.0.0" })
  T.eq(k("dnsmasq[1]: forwarded a.example to 1.1.1.1").kind, "forwarded")
  T.eq(k("dnsmasq[1]: query[A] broken").kind, "other")
  T.eq(k("dnsmasq[1]: started, version 2.90").kind, "other")
end)
