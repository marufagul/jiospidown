-- analytics/geo: "Where your data goes". geo.bin (dev/build-geodb.py) maps an address to a
-- registry country and, for a curated list, the network that owns it; step() splits each
-- device's bytes over the servers it has open and adds them up per country / owner / app.
-- Where a server really is comes from geoprobe.lua.
-- Public:
--   init(L)
--   path(cfg) -> where geo.bin is (data dir, else next to the program) | nil
--   geoinit()              open geo.bin (LKGEO1, or NDGEO1 from before the rename), read its header
--   where(ip) -> cc, owner pfx(ip) -> /24 or /48 key   (seek-based binary search, small caches)
--   sethome(wan) -> cc     home country: cfg.home_cc, else the WAN address's country
--   step(t)                after each conntrack scan (uses insights.q.gb, the bytes per device)
--   wadd(G, ...) wfix(G)   bytes waiting for a server to be placed, moved once it is
local sys = require "jiospidown.sys"
local I = require "jiospidown.analytics.insights"
local GP = require "jiospidown.analytics.geoprobe"
local DNS = require "jiospidown.analytics.dnsstate"
local US = require "jiospidown.analytics.using"
local dns, ct = DNS.dns, US.ct

local M = {}
local L, cfg, INS, insq
function M.init(L_) L, cfg = L_, L_.cfg; INS, insq = I.INS, I.q; if cfg.home_cc and cfg.home_cc ~= "" then L.home_cc = cfg.home_cc end end

-- "Where your data goes". geo.bin (dev/build-geodb.py, DB-IP Lite + iptoasn) maps an address to
-- a country and, for a curated list, the network that owns it. Each device's bytes in an
-- interval (from the Wi-Fi counters; per-connection bytes are not counted by the hardware
-- fast path) are split evenly across the services it has open, then evenly across each
-- service's connections, so 100 idle tabs to one site weigh no more than one stream.
-- Per day: geo = { v = 2, c = {cc=bytes}, o = {owner=bytes}, ca = {cc={app=bytes}}, dg = {mac={c,o}},
--   sr = {how placed=bytes}, ai = bytes served from inside the ISP (cfg.isp_org) };
-- INS.now holds the same for the last interval only.
-- The file is not loaded: geoinit() reads the header (country and owner names, where each
-- section starts) and keeps the file open; gfind() binary-searches a section with seek + read
-- through a small page cache (PAGES pages of PAGE bytes), and where() caches answers per address.
-- About 40 small reads per uncached lookup instead of 5 MB held in the collector (plan 9.4).
M.PAGE, M.PAGES, M.CACHE = 4096, 64, 4096
M.PB_CAP, M.PB_LOW = 3000, 500

local function is_low_mem()
  if not cfg then return false end
  local v = cfg.low_mem
  if v == nil then v = cfg.low_memory end
  return v == true or v == "1" or v == "true" or v == "yes" or v == "on"
end

function M.pb_cap() return is_low_mem() and M.PB_LOW or M.PB_CAP end

-- pack two 8-bit geo.bin table indices (cc, org) into one integer to avoid per-IP tables
function M.cache_pack(cc, og) return (cc or 0) * 256 + (og or 0) end
function M.cache_unpack(v) return math.floor(v / 256), v % 256 end

-- rebuild insq.pb fresh so Lua shrinks the hash table; drop prefixes idle > 1800 s
-- (backwards clock jump clamps the entry timestamp instead of dropping active prefixes)
function M.pbsweep(t)
  local q = I.q or insq
  if not q or type(q.pb) ~= "table" then return 0 end
  local fresh, n = {}, 0
  for k, pb in pairs(q.pb) do
    local last = pb[3] or 0
    if last > t then pb[3] = t; last = t end
    if t - last <= 1800 then
      fresh[k] = pb
      n = n + 1
    end
  end
  q.pb, q.npb = fresh, n
  return n
end

-- evict prefixes idle > 300 s, then drop the lowest-traffic half when still at/above cap
function M.pbtrim(t, cap)
  local q = I.q or insq
  if not q or type(q.pb) ~= "table" then return 0 end
  cap = cap or M.pb_cap()
  local fresh, n = {}, 0
  for k, pb in pairs(q.pb) do
    local last = pb[3] or 0
    if last > t then pb[3] = t; last = t end
    if t - last <= 300 then
      fresh[k] = pb
      n = n + 1
    end
  end
  if n >= cap then
    local list = {}
    for k, pb in pairs(fresh) do list[#list + 1] = { k, pb[2] or 0 } end
    table.sort(list, function(a, b) return a[2] > b[2] end)
    local keep = math.min(math.floor(n / 2), math.max(0, cap))
    local trimmed = {}
    for i = 1, keep do
      local k = list[i][1]
      trimmed[k] = fresh[k]
    end
    fresh, n = trimmed, keep
  end
  q.pb, q.npb = fresh, n
  return n
end

-- where geo.bin is: the data dir (`jiospidown geo update` puts it there), else next to the program
-- (installs from before phase 8). nil when neither exists.
function M.path(c)
  c = c or cfg
  for _, d in ipairs({ c.data_dir or false, c.snapshot_dir or false, c.base or false }) do   -- false, not nil: ipairs stops at a hole
    if d then local p = d .. "/geo.bin"; if sys.exists(p) then return p end end
  end
  return nil
end

local function u16s(b) local a, c = b:byte(1, 2); return a * 256 + c end
local function u32s(b, i) i = i or 1; local a, c, d, e = b:byte(i, i + 3); return ((a * 256 + c) * 256 + d) * 256 + e end

-- n bytes at file offset off (0-based), through the page cache
local function read_at(g, off, n)
  local out, need = {}, n
  while need > 0 do
    local pg = math.floor(off / M.PAGE)
    local page = g.pages[pg]
    if not page then
      if g.npages >= M.PAGES then g.pages, g.npages = {}, 0 end
      if not g.f:seek("set", pg * M.PAGE) then return nil end
      page = g.f:read(M.PAGE) or ""
      g.pages[pg] = page; g.npages = g.npages + 1
    end
    local i = off - pg * M.PAGE + 1
    local chunk = page:sub(i, i + need - 1)
    if chunk == "" then return nil end
    out[#out + 1] = chunk
    need, off = need - #chunk, off + #chunk
  end
  return table.concat(out)
end
M.read_at = read_at

function M.geoinit()
  if insq.geo and insq.geo.f then pcall(insq.geo.f.close, insq.geo.f) end
  insq.geo = nil
  local path = M.path(cfg); if not path then return end
  local f = sys.open(path, "rb"); if not f then return end
  local magic = f:read(7)
  if magic ~= "LKGEO1\n" and magic ~= "NDGEO1\n" then f:close(); return end   -- NDGEO1: files built before the rename
  local g = { f = f, path = path, cc = {}, org = {}, sec = {}, cache = {}, nc = 0, pages = {}, npages = 0 }
  local function rd(n) local b = f:read(n); if not b or #b < n then error("geo.bin is cut short") end; return b end
  local n = u16s(rd(2))
  local ccs = n > 0 and rd(n * 2) or ""
  for i = 0, n - 1 do g.cc[i] = ccs:sub(i * 2 + 1, i * 2 + 2) end
  n = u16s(rd(2))
  for i = 0, n - 1 do local l = rd(1):byte(); g.org[i] = l > 0 and rd(l) or "" end
  for k = 1, 4 do
    local w = k <= 2 and 4 or 8
    n = u32s(rd(4))
    local st = f:seek("cur")
    g.sec[k] = { n = n, st = st, w = w, va = st + n * w }
    if not f:seek("set", st + n * w + n) then error("geo.bin is cut short") end
  end
  g.size = f:seek("end")
  insq.geo = g
end
-- last start <= (hi, lo) in section k; returns the value byte
function M.gfind(k, hi, lo)
  local g = insq.geo; local x = g.sec[k]; local a, b = 1, x.n
  if b < 1 then return 0 end
  local function rec(m)
    local r = read_at(g, x.st + (m - 1) * x.w, x.w); if not r then return nil end
    return u32s(r, 1), x.w == 8 and u32s(r, 5) or 0
  end
  while a < b do
    local m = math.floor((a + b + 1) / 2)
    local h, l = rec(m); if not h then return 0 end
    local le = h < hi or (h == hi and (x.w == 4 or l <= lo))
    if le then a = m else b = m - 1 end
  end
  local h, l = rec(a); if not h then return 0 end
  if h > hi or (h == hi and x.w == 8 and l > lo) then return 0 end
  local v = read_at(g, x.va + a - 1, 1)
  return v and v:byte() or 0
end
function M.where(ip)
  local g = insq.geo; if not g then return nil end
  local packed = g.cache[ip]
  if packed ~= nil then
    local cci, ogi = M.cache_unpack(packed)
    return g.cc[cci] or "--", g.org[ogi] or ""
  end
  local cc, og
  local a, b, c3, d = ip:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if a then
    local v = ((tonumber(a) * 256 + tonumber(b)) * 256 + tonumber(c3)) * 256 + tonumber(d)
    cc, og = M.gfind(1, v, 0), M.gfind(2, v, 0)
  elseif #ip == 39 then
    -- 16-bit halves: this Lua's tonumber(x, 16) saturates above 2^31
    local h1, h2, h3, h4 = tonumber(ip:sub(1, 4), 16), tonumber(ip:sub(6, 9), 16), tonumber(ip:sub(11, 14), 16), tonumber(ip:sub(16, 19), 16)
    if not (h1 and h2 and h3 and h4) then return nil end
    local hi, lo = h1 * 65536 + h2, h3 * 65536 + h4
    cc, og = M.gfind(3, hi, lo), M.gfind(4, hi, lo)
  else return nil end
  if g.nc >= M.CACHE then g.cache, g.nc = {}, 0 end
  g.cache[ip] = M.cache_pack(cc, og); g.nc = g.nc + 1
  return g.cc[cc] or "--", g.org[og] or ""
end

-- the home country: config (home_cc), else the registry country of the WAN's public address
-- (IPv4 unless it is private or CGNAT, else the global IPv6 address). Sets insq.home (server
-- placement) and L.home_cc (state wan.home_cc, the data map's "home").
local function public4(ip)
  local a, b = ip:match("^(%d+)%.(%d+)%.")
  a, b = tonumber(a), tonumber(b)
  if not a then return false end
  return not (a == 10 or a == 127 or (a == 172 and b >= 16 and b < 32) or (a == 192 and b == 168) or (a == 100 and b >= 64 and b < 128) or (a == 169 and b == 254))
end
function M.sethome(wan)
  local cc = cfg.home_cc
  if (not cc or cc == "") and insq.geo and type(wan) == "table" then
    local ip = type(wan.ip4) == "string" and wan.ip4:match("^[%d%.]+$") and public4(wan.ip4) and wan.ip4 or nil
    local c
    if ip then c = M.where(ip) end
    if (not c or c == "--") and type(wan.ip6) == "string" and wan.ip6:match("^[23]") then c = M.where(require("jiospidown.util").full6(wan.ip6)) end
    if c and c ~= "--" then cc = c end
  end
  if cc and cc ~= "" then insq.home = cc; L.home_cc = cc end
  return L.home_cc
end
function M.pfx(ip) return ip:match("^(%d+%.%d+%.%d+)%.") or ip:sub(1, 14) end
-- Traffic counted while its server was still unchecked goes to "Couldn't place" (?M). G.w keeps,
-- per server prefix, how much that was (in total, per device and per app) so that once the server
-- is placed the bytes move to the right country. Today only, at most 300 servers.
function M.wadd(G, pf, og, mac, app, v)
  local W = G.w; if not W then W = {}; G.w = W end
  local w = W[pf]
  if not w then
    if (insq.wcount or 0) >= 300 then return end
    w = { o = og, b = 0, d = {}, a = {} }; W[pf] = w; insq.wcount = (insq.wcount or 0) + 1
  end
  w.b = w.b + v; w.d[mac] = (w.d[mac] or 0) + v
  if app then w.a[app] = (w.a[app] or 0) + v end
end
function M.wfix(G)
  local W = G.w; if not W then insq.wcount = 0; return end
  local function mv(mf, kf, mt, kt, v)
    if not mf or not mt then return end
    local x = (mf[kf] or 0) - v; mf[kf] = x > 0.5 and x or nil; mt[kt] = (mt[kt] or 0) + v
  end
  local n = 0
  for pf, w in pairs(W) do
    local e = insq.pr[pf]
    if e and e.cc then
      local cc, b, air = e.cc, w.b or 0, w.o == cfg.isp_org and e.cc == insq.home
      mv(G.c, "?M", G.c, cc, b); mv(G.sr, "wait", G.sr, e.src, b)
      if air then G.ai = (G.ai or 0) + b end
      for mac, v in pairs(w.d or {}) do local dg = G.dg[mac]
        if dg then mv(dg.c, "?M", dg.c, cc, v); if air then dg.ai = (dg.ai or 0) + v end end end
      local from = G.ca["?M"]
      if from then
        G.ca[cc] = G.ca[cc] or {}
        for app, v in pairs(w.a or {}) do mv(from, app, G.ca[cc], app, v) end
        if next(from) == nil then G.ca["?M"] = nil end
      end
      W[pf] = nil
    else n = n + 1 end
  end
  insq.wcount = n
end
function M.step(t)
  local b = insq.gb; insq.gb = nil
  if not insq.geo or not b or not ct.dl then return end
  if not insq.pbsw or t < insq.pbsw or t - insq.pbsw >= 300 then
    insq.pbsw = t
    M.pbsweep(t)
  end
  local cap = M.pb_cap()
  local d = I.day(t)
  local G = d.geo; if not G or G.v ~= 2 then G = { v = 2, c = {}, o = {}, ca = {}, dg = {}, sr = {} }; d.geo = G end
  local N = { c = {}, o = {}, ca = {}, dg = {}, sr = {}, t = math.floor(t) }
  local function add(m, k, v) m[k] = (m[k] or 0) + v end
  local tp, tx = {}, {}
  for mac, n in pairs(b) do
    local l = n >= 1000 and ct.dl[L.mac2ip[mac] or ""]
    if l and #l > 0 then
      local grp, ng = {}, 0
      for _, x in ipairs(l) do local q = grp[x[2]]; if not q then q = {}; grp[x[2]] = q; ng = ng + 1 end; q[#q + 1] = x end
      local dg = G.dg[mac] or { c = {}, o = {} }; G.dg[mac] = dg
      local ng2 = N.dg[mac] or { c = {}, o = {} }; N.dg[mac] = ng2
      for _, q in pairs(grp) do
        local share = n / ng / #q
        for _, x in ipairs(q) do
          local cc, og = M.where(x[1])
          if cc then
            local pf = M.pfx(x[1]); local pb = insq.pb[pf]
            if pb then pb[2] = pb[2] + share; pb[3] = t
            else
              if (insq.npb or 0) >= cap then M.pbtrim(t, cap) end
              insq.pb[pf] = { x[1], share, t }; insq.npb = (insq.npb or 0) + 1
            end
            local src; cc, src = GP.place(pf, cc, og)
            tp[pf] = (tp[pf] or 0) + share; if not tx[pf] or x[3] then tx[pf] = x end
            add(G.sr, src, share); add(N.sr, src, share)
            if src == "wait" then M.wadd(G, pf, og, mac, x[3], share) end
            if og == cfg.isp_org and cc == insq.home then add(G, "ai", share); add(N, "ai", share); add(dg, "ai", share); add(ng2, "ai", share) end
            og = og ~= "" and og or "~"
            add(G.c, cc, share); add(G.o, og, share); add(dg.c, cc, share); add(dg.o, og, share)
            add(N.c, cc, share); add(N.o, og, share); add(ng2.c, cc, share); add(ng2.o, og, share)
            if x[3] then
              local ca = G.ca[cc] or {}; G.ca[cc] = ca; add(ca, x[3], share)
              local cn = N.ca[cc] or {}; N.ca[cc] = cn; add(cn, x[3], share)
            end
          end
        end
      end
    end
  end
  M.wfix(G)
  local function rnd(m) for k, v in pairs(m) do if type(v) == "table" then rnd(v) elseif type(v) == "number" and k ~= "t" and k ~= "v" then m[k] = math.floor(v + 0.5) end end end
  -- the busiest servers right now, with how each was placed, so the page can show its work
  local l = {}; for pf, v in pairs(tp) do l[#l + 1] = { pf, v } end
  table.sort(l, function(a, c) return a[2] > c[2] end)
  N.top = {}
  for x = 1, math.min(12, #l) do
    local pf, e, y = l[x][1], insq.pr[l[x][1]], tx[l[x][1]]
    local reg, og = M.where(y[1])
    local cc, src = GP.place(pf, reg or "--", og or "")
    N.top[x] = { d = dns.name(y[1]) or y[1], a = y[3], s = l[x][2], cc = cc, h = src, ms = e and e.mm and math.floor(e.mm * 10 + .5) / 10,
      k = e and (e.hcc and e.hcode or e.rcc and e.rcode) or nil, o = og ~= "" and og or nil }
  end
  rnd(G); rnd(N)
  INS.now = N
end
M.geostep = M.step

return M
