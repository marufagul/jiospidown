-- Phase 8, pluggable sources and storage: the AdGuard Home probes (dns_adguard, adblock_adguard),
-- flows_nlbwmon, byte-coverage measurement, storage modes (store.lua) and the seek-based geo lookup.
-- Replay against tests/fixtures/generic/jio-adguard (synthetic, dev/fixtures/gen_phase8.py).
local T = ...
local sys = require "jiospidown.sys"
local json = require "luci.jsonc"
local G = "generic/"

local function replay(fixture, fn)
  local tmp = T.tmpdir()
  sys.setup({ replay = T.fixture(fixture), own = { RUN = tmp } })
  require("jiospidown.probes.adguard").reset()
  local ok, err = pcall(fn, tmp)
  sys.setup({})
  os.execute("rm -rf " .. tmp)
  if not ok then error(err, 0) end
end

------------------------------------------------------------------ AdGuard Home (pure)
T.test("adguard: RFC 3339 times with fractions and offsets; basic auth encoding", function()
  local A = require "jiospidown.probes.adguard"
  T.eq(A.parse_time("1970-01-01T00:00:00Z"), 0)
  T.eq(A.parse_time("2026-12-04T11:20:48.123456Z"), 1796383248.123456)
  T.eq(A.parse_time("2026-12-04T16:50:48+05:30"), 1796383248)
  T.eq(A.parse_time("2026-12-04T05:50:48-05:30"), 1796383248)
  T.eq(A.parse_time("2000-02-29T00:00:00Z"), 951782400)
  T.eq(A.parse_time("yesterday"), nil); T.eq(A.parse_time(nil), nil)
  T.eq(A.b64("admin:secret"), "YWRtaW46c2VjcmV0"); T.eq(A.b64("a"), "YQ=="); T.eq(A.b64("ab"), "YWI=")
end)

T.test("adguard: a query log entry becomes the events dnsmasq would have logged", function()
  local A = require "jiospidown.probes.adguard"
  local ev = A.events({ question = { name = "WWW.YouTube.com.", type = "A" }, client = "192.168.1.21", status = "NOERROR",
    reason = "NotFilteredNotFound", cached = false, upstream = "https://dns10.quad9.net:443/dns-query",
    answer = { { type = "CNAME", value = "x.google.com." }, { type = "A", value = "142.250.183.14" }, { type = "A", value = "142.250.183.15" } } }, 100)
  T.same(ev, {
    { ts = 100, kind = "query", client = "192.168.1.21", name = "www.youtube.com", qtype = "A" },
    { ts = 100, kind = "forwarded" },
    { ts = 100, kind = "answer", name = "www.youtube.com", value = "142.250.183.14" },
    { ts = 100, kind = "answer", name = "www.youtube.com", value = "142.250.183.15" } })
  local c = A.events({ question = { name = "a.com" }, cached = true, upstream = "", answer = { { type = "A", value = "1.2.3.4" } } }, 5)
  T.eq(#c, 2); T.eq(c[2].cached, true)
  local b = A.events({ question = { name = "ads.x.com" }, client = "c", reason = "FilteredBlackList", answer = { { type = "A", value = "0.0.0.0" } } }, 5)
  T.same(b[2], { ts = 5, kind = "blocked", name = "ads.x.com", value = "0.0.0.0", client = "c" })
  T.eq(A.events({ question = { name = "s.com" }, status = "SERVFAIL", reason = "NotFilteredError" }, 5)[2].kind, "failed")
  T.same(A.events({ question = {} }, 5), {})
end)

T.test("adguard: filtering status -> rule count of enabled lists, newest update, allow rules", function()
  local A = require "jiospidown.probes.adguard"
  local f = A.filtering({ enabled = true, filters = {
    { enabled = true, rules_count = 100, last_updated = "2026-12-04T06:00:00+05:30" },
    { enabled = false, rules_count = 999, last_updated = "2026-12-05T06:00:00+05:30" },
    { enabled = true, rules_count = 20, last_updated = "2026-12-03T00:00:00Z" } },
    user_rules = { "@@||Shop.Example.com^", "||ads.com^", "@@||b.org", "# c" } })
  T.same(f, { on = true, count = 120, updated = 1796344200, allow = { "shop.example.com", "b.org" } })
  T.same(A.filtering(nil), { on = true, count = 0, allow = {} })
end)

------------------------------------------------------------------ AdGuard Home (replay)
T.test("dns_adguard: detect 90 on the Jio AdGuard fixture; seed returns the log oldest first", function()
  local D = require "jiospidown.probes.dns_adguard"
  replay(G .. "jio-adguard", function()
    local s, why = D.detect({ cfg = {} })
    T.eq(s, 90); T.eq(why, "adguard")
    local p = D.new({ cfg = { lan_ip = "192.168.1.1" } })
    local ev = p:seed()
    T.eq(ev[1].kind, "query"); T.eq(ev[1].name, "www.youtube.com"); T.eq(ev[1].qtype, "AAAA")
    local kinds = {}
    for _, e in ipairs(ev) do kinds[e.kind] = (kinds[e.kind] or 0) + 1 end
    T.same(kinds, { query = 5, forwarded = 2, answer = 3, blocked = 1, failed = 1 })
    T.eq(p.last, 1796488848.123456)
    T.same(p:poll(), {}, "nothing newer than the seed")
    T.same(p:status(), { logging = true, source = "adguard", covers_all_clients = true })
    local _, e = p:setup(true); T.eq(e, "managed_in_adguard")
  end)
end)

T.test("dns_adguard: no AdGuard, wrong port, query log off, only the router as client", function()
  local D = require "jiospidown.probes.dns_adguard"
  local A = require "jiospidown.probes.adguard"
  replay(G .. "jio-pppoe", function()
    T.same({ D.detect({ cfg = {} }) }, { 0, "no_adguard" })
  end)
  replay(G .. "jio-adguard", function()
    local real = A.get
    A.get = function(cfg, path)
      local v, why = real(cfg, path)
      if path == "/control/status" then v.dns_port = 5353 end
      if path == "/control/querylog/config" and cfg.off then v.enabled = false end
      return v, why
    end
    local ok, err = pcall(function()
      T.same({ D.detect({ cfg = {} }) }, { 8, "adguard_not_on_53" })
      A.reset(); T.same({ D.detect({ cfg = { off = true } }) }, { 3, "querylog_off" })
      A.reset()
      local p = D.new({ cfg = { lan_ip = "192.168.1.1" } })
      p.clients = { ["127.0.0.1"] = true }
      T.same(p:status(), { logging = true, source = "adguard", covers_all_clients = false, note = "adguard_not_on_53" })
    end)
    A.get = real
    if not ok then error(err, 0) end
  end)
end)

T.test("adblock_adguard: read-only status from AdGuard; actions refused", function()
  local B = require "jiospidown.probes.adblock_adguard"
  replay(G .. "jio-adguard", function()
    T.same({ B.detect({ cfg = {}, probes = { dns = { SRC = "adguard" } } }) }, { 90, "adguard" })
    T.same({ B.detect({ cfg = {}, probes = { dns = { SRC = "dnsmasq" } } }) }, { 20, "adguard_present" })
    local p = B.new({ cfg = { lan_ip = "192.168.1.1" } })
    T.eq(p.read_only, true)
    T.same(p:status(), { on = true, count = 61534, updated = 1796344200, busy = false, allow = { "cdn.example-shop.com" },
      managed = false, link = "http://192.168.1.1:3000" })
    T.same({ p:set(true) }, { nil, "read_only" }); T.same({ p:update() }, { nil, "read_only" })
  end)
  replay(G .. "jio-pppoe", function() T.same({ B.detect({ cfg = {} }) }, { 0, "no_adguard" }) end)
end)

T.test("actions: a read-only ad blocker refuses the ad block actions", function()
  local tmp = T.tmpdir()
  local H = require("jiospidown.actions").new({ data = tmp, run = tmp, base = tmp, scriptenv = "", adblock = { read_only = true } })
  for _, a in ipairs({ "adblock", "adblock_update", "adblock_allow" }) do
    local r, e = H[a]({ on = true, domain = "x.com" })
    T.eq(r, nil); T.match(e, "managed by AdGuard Home")
  end
  T.eq(T.readf(tmp .. "/adblock.on"), nil, "nothing written")
  os.execute("rm -rf " .. tmp)
end)

------------------------------------------------------------------ nlbwmon
T.test("flows_nlbwmon: nlbw JSON by column name; MACs merged across families; detect", function()
  local N = require "jiospidown.probes.flows_nlbwmon"
  local r = N.parse('{"columns":["mac","rx_bytes","ip","tx_bytes"],"data":[["02:00:5E:00:00:01",10,"192.168.1.5",1],["02:00:5e:00:00:01",5,"fd00::5",2],["00:00:00:00:00:00",1,"x",1],["bad",1,"y",1]]}')
  T.same(r, { ["02:00:5e:00:00:01"] = { rx_bytes = 15, tx_bytes = 3, ip = "192.168.1.5" } })
  T.eq(N.parse("not json"), nil); T.eq(N.parse('{"columns":["ip"],"data":[]}'), nil)
  replay(G .. "jio-adguard", function()
    T.same({ N.detect() }, { 15, "nlbwmon" })
    local p = N.new({ cfg = {} })
    local hb = p:host_bytes()
    T.same(hb["02:00:5e:20:00:30"], { rx_bytes = 52428800 + 1048576, tx_bytes = 3145728 + 65536, ip = "192.168.1.30" })
    local n = 0
    T.ok(p:scan(function() n = n + 1 end) ~= nil); T.eq(n, 3, "conntrack through flows_procfs")
  end)
  replay(G .. "jio-pppoe", function() T.same({ N.detect() }, { 0, "nlbwmon_missing" }) end)
end)

T.test("caps.select: the AdGuard fixture picks adguard for dns and adblock, nlbwmon for flows", function()
  local C = require "jiospidown.caps"
  replay(G .. "jio-adguard", function()
    local sel = C.select({ cfg = {} })
    T.eq(sel.dns.SRC, "adguard"); T.eq(sel.adblock.SRC, "adguard"); T.eq(sel.flows.SRC, "procfs+nlbwmon")
  end)
end)

------------------------------------------------------------------ byte coverage
T.test("coverage: windows of WAN vs conntrack growth; baseline, quiet windows, no accounting", function()
  local COV = dofile(T.ROOT .. "/router/lib/jiospidown/analytics/coverage.lua")
  COV.init({ cfg = {} })
  T.eq(COV.after_scan(0), false, "first scan is the baseline"); T.eq(COV.state(), nil)
  COV.wan(10e6); COV.flows(9.5e6, true)
  T.eq(COV.after_scan(100), false, "window not over")
  T.eq(COV.after_scan(300), true)
  T.same(COV.state(), { pct = 95, at = 300, wan_bytes = 10000000, flow_bytes = 9500000, acct = true }); T.eq(COV.good(), true)
  COV.wan(1e6); COV.flows(0, true)
  T.eq(COV.after_scan(600), false, "quiet window keeps the last result"); T.eq(COV.state().pct, 95)
  COV.wan(20e6); COV.flows(4e6, true); COV.after_scan(900)
  T.eq(COV.state().pct, 20); T.eq(COV.good(), false)
  COV.wan(20e6); COV.flows(0, false); COV.after_scan(1200)
  T.same(COV.state(), { pct = 0, at = 1200, wan_bytes = 20000000, flow_bytes = 0, acct = false })
  COV.init({ cfg = { quirks = { flow_bytes = false } } })
  COV.after_scan(0); COV.wan(1e9); COV.flows(1e9, true)
  T.eq(COV.after_scan(1000), false, "quirk: never measured"); T.eq(COV.state(), nil)
end)

T.test("doctor + caps: flow_bytes usable only when measured at >= 90 %", function()
  local DOC = require "jiospidown.doctor"
  local C = require "jiospidown.caps"
  local function report(cov)
    local fo = DOC.coverage({ id = "flows.offload", status = "degraded", why = "hw_offload", offload = { hardware = true } }, cov)
    return C.reduce({ checks = { { id = "flows.table", status = "ok", src = "procfs" }, fo } }).flow_bytes, fo
  end
  local fb, fo = report({ pct = 96, at = 300, acct = true })
  T.eq(fo.status, "ok"); T.eq(fo.why, "measured_ok"); T.eq(fb.ok, true); T.eq(fb.coverage_pct, 96); T.eq(fb.measured, 300)
  fb, fo = report({ pct = 60, at = 300, acct = true })
  T.eq(fo.why, "partial_coverage"); T.eq(fb.ok, false); T.eq(fb.why, "partial_coverage"); T.eq(fb.coverage_pct, 60)
  fb, fo = report({ pct = 5, at = 300, acct = true }); T.eq(fb.why, "low_coverage")
  fb, fo = report({ pct = 0, at = 300, acct = false }); T.eq(fb.why, "acct_off"); T.eq(fb.coverage_pct, nil)
  fb = report(nil); T.eq(fb.ok, false); T.eq(fb.why, "hw_offload", "unmeasured: the offload reason stands")
  T.match(DOC.coverage({ id = "flows.offload", status = "ok" }, { pct = 50, at = 1, acct = true }).summary, "50")
end)

------------------------------------------------------------------ storage modes
local function fake_mounts(text, fn)
  local real = sys.readf
  sys.readf = function(p, ...) if p == "/proc/mounts" then return text end; return real(p, ...) end
  local ok, err = pcall(fn)
  sys.readf = real
  if not ok then error(err, 0) end
end

T.test("store: mount_of picks the longest mount point, unescapes, reads ro", function()
  local ST = require "jiospidown.store"
  local m = "/dev/root /rom squashfs ro 0 0\noverlayfs:/overlay / overlay rw 0 0\ntmpfs /tmp tmpfs rw 0 0\n" ..
            "/dev/sda1 /mnt/usb\\040stick ext4 rw,noatime 0 0\n/dev/sdb1 /mnt/ro vfat ro,relatime 0 0\n"
  T.same(ST.mount_of("/mnt/usb stick/jiospidown", m), { point = "/mnt/usb stick", device = "/dev/sda1", fstype = "ext4", ro = false })
  T.eq(ST.mount_of("/tmp/jiospidown", m).fstype, "tmpfs")
  T.eq(ST.mount_of("/etc/jiospidown", m).point, "/")
  T.eq(ST.mount_of("/mnt/ro/x", m).ro, true)
  T.eq(ST.mount_of("/x", ""), nil)
end)

T.test("store: auto mode; retention 31 / 7 days; write budget stretches saves", function()
  local ST = require "jiospidown.store"
  local tmp = T.tmpdir()
  fake_mounts("overlayfs:/overlay / overlay rw 0 0\ntmpfs /tmp tmpfs rw 0 0\n", function()
    local cfg = { data_dir = "/etc/jiospidown/data", run_dir = tmp .. "/run", storage_mode = "auto" }
    T.eq(ST.setup(cfg).mode, "flash")
    T.eq(ST.days(), 31); T.eq(ST.insights_days(), 35)
    ST.state.tier = "light"; T.eq(ST.days(), 7); T.eq(ST.insights_days(), 7)
    cfg.history_days = 14; T.eq(ST.days(), 14)
    T.eq(ST.setup({ data_dir = tmp .. "/d", run_dir = tmp .. "/run" }).mode, "ram", "a data dir on tmpfs")
    T.eq(ST.days(), 7)
    -- budget: 1 MB a day
    ST.setup({ data_dir = "/etc/jiospidown/data", run_dir = tmp .. "/run", storage_mode = "flash", write_budget_mb = 1 })
    sys.written = 0
    T.eq(ST.every(600), 600); T.same(ST.health(), {})
    sys.written = 2 * 1048576
    T.eq(ST.every(600), 1200)
    local ev = {}
    ST.budget_tick(1796488850, function(...) ev[#ev + 1] = { ... } end)
    ST.budget_tick(1796488900, function(...) ev[#ev + 1] = { ... } end)
    T.eq(#ev, 1, "one event a day"); T.match(ev[1][3], "write budget %(1 MB%)")
    local h = ST.health()
    T.eq(#h, 1); T.eq(h[1].id, "write_budget"); T.eq(h[1].level, "warn")
    sys.written = 0
  end)
  os.execute("rm -rf " .. tmp)
end)

T.test("store: USB stick removed -> RAM + health item; the same stick back -> moved back", function()
  local ST = require "jiospidown.store"
  local tmp = T.tmpdir()
  local usb = tmp .. "/mnt/usb"
  os.execute("mkdir -p " .. usb .. "/jiospidown " .. tmp .. "/run")
  local data = usb .. "/jiospidown"
  local plugged = "overlayfs:/overlay / overlay rw 0 0\n/dev/sda1 " .. usb .. " ext4 rw 0 0\n"
  local gone = "overlayfs:/overlay / overlay rw 0 0\n"
  local cfg = { data_dir = data, run_dir = tmp .. "/run", storage_mode = "usb", router_id = "r1" }
  local ok, err = pcall(function()
    fake_mounts(plugged, function()
      T.eq(ST.setup(cfg).mode, "usb"); T.eq(ST.state.fallback, nil)
      T.eq(T.readf(data .. "/.jiospidown-store"), "r1\n", "marker written")
      T.eq(ST.check(100), nil)
    end)
    fake_mounts(gone, function()
      T.eq(ST.check(200), "lost")
      T.eq(ST.state.fallback, true)
      sys.writef(data .. "/hist.json", "{}")
      T.eq(T.readf(tmp .. "/run/data-usb-missing/hist.json"), "{}", "written to RAM")
      T.eq(T.readf(data .. "/hist.json"), nil, "nothing written to the empty mount point")
      T.eq(sys.readf(data .. "/hist.json"), "{}", "reads follow the redirect")
      local h = ST.health()
      T.eq(h[1].id, "storage_missing"); T.eq(h[1].level, "error"); T.eq(h[1].since, 200)
      local st = json.parse(T.readf(tmp .. "/run/store.json"))
      T.eq(st.fallback, true); T.eq(st.redirect_to, tmp .. "/run/data-usb-missing")
      T.eq(ST.check(250), nil, "still gone")
    end)
    -- a different stick at the same place: stays in RAM
    T.writef(data .. "/.jiospidown-store", "other\n")
    fake_mounts(plugged, function()
      T.eq(ST.check(300), nil); T.eq(ST.state.wrong, true)
      T.match(ST.health()[1].text, "different USB stick")
    end)
    T.writef(data .. "/.jiospidown-store", "r1\n")
    fake_mounts(plugged, function()
      T.eq(ST.check(400), "back")
      T.eq(T.readf(data .. "/hist.json"), "{}", "RAM copy moved back")
      T.eq(sys.redirected(), nil); T.same(ST.health(), {})
    end)
  end)
  sys.redirect(nil)
  os.execute("rm -rf " .. tmp)
  if not ok then error(err, 0) end
end)

T.test("store: ram mode keeps history in the run dir and snapshots to the data dir", function()
  local ST = require "jiospidown.store"
  local tmp = T.tmpdir()
  local ok, err = pcall(function()
    fake_mounts("overlayfs:/overlay / overlay rw 0 0\n", function()
      local cfg = { data_dir = tmp .. "/flash", run_dir = tmp .. "/run", storage_mode = "ram", ram_snapshot_hours = 1 }
      ST.setup(cfg)
      T.eq(cfg.data_dir, tmp .. "/run/data"); T.eq(cfg.snapshot_dir, tmp .. "/flash")
      T.eq(sys.acct_root, tmp .. "/flash", "only snapshots count as flash writes")
      T.writef(tmp .. "/run/data/hist.json", "[1]")
      T.eq(ST.snapshot(1000), false, "first call starts the clock")
      T.eq(ST.snapshot(2000), false)
      T.eq(ST.snapshot(4700), true)
      T.ok(sys.exists(tmp .. "/flash/snapshot.tar.gz"))
      -- a reboot: RAM is empty, the snapshot is unpacked
      os.execute("rm -rf " .. tmp .. "/run/data")
      ST.setup({ data_dir = tmp .. "/flash", run_dir = tmp .. "/run", storage_mode = "ram" })
      T.eq(T.readf(tmp .. "/run/data/hist.json"), "[1]")
    end)
  end)
  sys.acct_root = nil
  os.execute("rm -rf " .. tmp)
  if not ok then error(err, 0) end
end)

------------------------------------------------------------------ geo: seek-based lookup
-- a geo.bin in the LKGEO1 layout (dev/build-geodb.py), built here from random ranges, checked
-- against a linear search for many addresses
local function R32() return math.random(0, 65535) * 65536 + math.random(0, 65535) end
local function be(n, w) local t = {}; for i = w, 1, -1 do t[i] = string.char(n % 256); n = math.floor(n / 256) end; return table.concat(t) end
T.test("geo: seek + page cache answers like a full scan; home country from the WAN address", function()
  local tmp = T.tmpdir()
  math.randomseed(8)
  local ccs = { "IN", "US", "DE", "SG", "JP" }
  local orgs = { "", "Google", "Meta", "Akamai" }
  local secs = {}
  for k = 1, 4 do
    local n = k <= 2 and 3000 or 1500
    local starts, used = {}, {}
    while #starts < n do
      local hi = R32()
      local lo = k > 2 and R32() or 0
      local key = hi .. ":" .. lo
      if not used[key] then used[key] = true; starts[#starts + 1] = { hi, lo } end
    end
    table.sort(starts, function(a, b) return a[1] < b[1] or (a[1] == b[1] and a[2] < b[2]) end)
    for _, s in ipairs(starts) do s[3] = math.random(0, k % 2 == 1 and #ccs - 1 or #orgs - 1) end
    secs[k] = starts
  end
  local out = { "LKGEO1\n", be(#ccs, 2) }
  for _, c in ipairs(ccs) do out[#out + 1] = c end
  out[#out + 1] = be(#orgs, 2)
  for _, o in ipairs(orgs) do out[#out + 1] = string.char(#o) .. o end
  for k = 1, 4 do
    local s = secs[k]
    out[#out + 1] = be(#s, 4)
    for _, x in ipairs(s) do out[#out + 1] = be(x[1], 4) .. (k > 2 and be(x[2], 4) or "") end
    for _, x in ipairs(s) do out[#out + 1] = string.char(x[3]) end
  end
  T.writef(tmp .. "/geo.bin", table.concat(out))
  local function ref(k, hi, lo)
    local v = 0
    for _, x in ipairs(secs[k]) do
      if x[1] < hi or (x[1] == hi and x[2] <= lo) then v = x[3] else break end
    end
    return v
  end
  local GEO = require "jiospidown.analytics.geo"
  local I = require "jiospidown.analytics.insights"
  local saved = { I.INS, I.q }
  I.INS, I.q = I.INS or {}, I.q or {}
  local L = { cfg = { data_dir = tmp, base = tmp } }
  GEO.init(L)
  local PAGES = GEO.PAGES
  GEO.PAGES = 3   -- force page cache evictions
  GEO.geoinit()
  T.ok(I.q.geo ~= nil, "opened"); T.eq(I.q.geo.path, tmp .. "/geo.bin")
  local bad = 0
  for i = 1, 400 do
    local v = R32()
    local ip = string.format("%d.%d.%d.%d", math.floor(v / 16777216), math.floor(v / 65536) % 256, math.floor(v / 256) % 256, v % 256)
    local cc, og = GEO.where(ip)
    if cc ~= ccs[ref(1, v, 0) + 1] or og ~= orgs[ref(2, v, 0) + 1] then bad = bad + 1 end
  end
  for i = 1, 200 do
    local h = {}
    for j = 1, 8 do h[j] = string.format("%04x", math.random(0, 65535)) end
    local hi = tonumber(h[1], 16) * 65536 + tonumber(h[2], 16)
    local lo = tonumber(h[3], 16) * 65536 + tonumber(h[4], 16)
    local cc, og = GEO.where(table.concat(h, ":"))
    if cc ~= ccs[ref(3, hi, lo) + 1] or og ~= orgs[ref(4, hi, lo) + 1] then bad = bad + 1 end
  end
  T.eq(bad, 0, "lookups that differ from a full scan")
  T.ok(I.q.geo.npages <= 3, "page cache bounded")
  -- every exact range start answers its own value
  local x = secs[1][1500]
  local ip = string.format("%d.%d.%d.%d", math.floor(x[1] / 16777216), math.floor(x[1] / 65536) % 256, math.floor(x[1] / 256) % 256, x[1] % 256)
  T.eq((GEO.where(ip)), ccs[x[3] + 1])
  -- home: a CGNAT WAN address is skipped; config wins
  local pub = secs[1][10]
  local pip = string.format("%d.%d.%d.%d", math.floor(pub[1] / 16777216), math.floor(pub[1] / 65536) % 256, math.floor(pub[1] / 256) % 256, pub[1] % 256)
  local want = ccs[pub[3] + 1]
  local a = tonumber(pip:match("^(%d+)"))
  if a ~= 10 and a ~= 127 and a ~= 100 and a ~= 172 and a ~= 192 and a ~= 169 then
    T.eq(GEO.sethome({ ip4 = pip }), want); T.eq(L.home_cc, want)
  end
  L.home_cc = nil
  T.eq(GEO.sethome({ ip4 = "100.64.1.2" }), nil, "CGNAT: unknown")
  L.cfg.home_cc = "NP"; T.eq(GEO.sethome({ ip4 = pip }), "NP"); L.cfg.home_cc = nil
  GEO.PAGES = PAGES
  pcall(I.q.geo.f.close, I.q.geo.f); I.q.geo = nil
  I.INS, I.q = saved[1], saved[2]
  os.execute("rm -rf " .. tmp)
end)

T.test("geo: path finds geo.bin next to the program when the data dir has none and no snapshot dir is set", function()
  local tmp = T.tmpdir()
  os.execute("mkdir -p " .. tmp .. "/base " .. tmp .. "/data")
  T.writef(tmp .. "/base/geo.bin", "x")
  local GEO = require "jiospidown.analytics.geo"
  T.eq(GEO.path({ data_dir = tmp .. "/data", base = tmp .. "/base" }), tmp .. "/base/geo.bin")   -- fallback geo.bin beside base
  T.writef(tmp .. "/data/geo.bin", "y")
  T.eq(GEO.path({ data_dir = tmp .. "/data", base = tmp .. "/base" }), tmp .. "/data/geo.bin")   -- `jiospidown geo update` wins
  os.execute("rm -rf " .. tmp)
end)
