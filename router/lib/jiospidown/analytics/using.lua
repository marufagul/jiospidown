-- analytics/using: the conntrack scan. Per device: the top flows (state.devices[].flows), the
-- live connections feed, and "using now" (open connections per app / site, new ones since
-- the last scan, a P2P guess); destinations per device for the data map (geo.lua).
-- Connections come from the flows probe (L.probes.flows: flows_p:scan / limits, plan section 4).
-- Public:
--   init(L)
--   ct                      { seen, feed, byip, count, max, using, dl }
--   scan(v6map)             one conntrack pass (v6map: IPv6 address -> device IPv4)
--   now_for(ip, t)          -> ua, cu: the "using now" list of one device (apps by open
--                           connections, then recent lookups) and its raw connection summary
-- Byte deltas (phase 8): per internet-bound flow, the growth of its conntrack byte counters since
-- the previous scan. Their sum goes to analytics/coverage.lua (how much of the WAN traffic the
-- counters see); per device and per app they are kept in ct.dbytes / ct.appbytes for the last
-- scan (ct.dt seconds), used only when coverage says the counters are usable.
--   ct.dbytes[ip] = { up, down }   bytes since the last scan (up = original direction)
--   ct.appbytes[ip] = { [app] = bytes }
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local Q = require "jiospidown.sync.queue"
local A = require "jiospidown.analytics.apps"
local DNS = require "jiospidown.analytics.dnsstate"
local COV = require "jiospidown.analytics.coverage"
local ring, now = U.ring, sys.now
local dns = DNS.dns

local M = {}
local L, cfg, LAN4, F, MEASURE
function M.init(L_)
  L, cfg = L_, L_.cfg; LAN4 = cfg.lan4 or "^192%.168%."; F = L.probes.flows
  -- byte deltas are pointless where the profile says the counters are stale (hardware fast path)
  MEASURE = not (cfg.quirks and cfg.quirks.flow_bytes == false)
end

local function non_internet_dst(dst)
  if dst:match("^fe80") or dst:match("^ff") or dst:match("^127%.") or dst == "255.255.255.255" then return true end
  local a = tonumber(dst:match("^(%d+)%."))
  return (a and a >= 224 and a <= 239) or dst:match("%.255$") ~= nil
end

local ct = { seen = {}, feed = {}, byip = {}, count = 0, max = 0, offload = nil, using = {}, dbytes = {}, appbytes = {} }
M.ct = ct
local prevb, lastscan = nil, nil   -- flow key -> { out, in } at the previous scan
local function ctscan(v6map)
  local byip, seen, use, dls = {}, {}, {}, {}
  local nowb, dbytes, appb, total, acct, chw, csw = {}, {}, {}, 0, false, 0, 0
  local n = F:scan(function(e)
    if e.offload_kind == "hw" then chw = chw + 1 elseif e.offload_kind == "sw" then csw = csw + 1 end
    -- ports as the strings conntrack prints (they key tables below); bytes both directions
    local proto, src, dst = e.proto, e.src, e.dst
    local sport, dport = e.sport and tostring(e.sport), e.dport and tostring(e.dport)
    local bytes = (e.bytes_out or 0) + (e.bytes_in or 0)
    local dev = src:match(LAN4) and src or v6map[src]
    if dev and dev ~= cfg.lan_ip and not dst:match(LAN4) and not v6map[dst] and dst ~= cfg.lan_ip and not non_internet_dst(dst) then
      local key = proto .. src .. (sport or "") .. dst .. (dport or "")
      seen[key] = true
      local name = dns.name(dst) or dst
      local app = name ~= dst and A.appof(name) or nil
      -- byte growth since the last scan (flows new since then count from zero)
      if MEASURE and (e.bytes_out or e.bytes_in) then
        acct = true
        local bo, bi = e.bytes_out or 0, e.bytes_in or 0
        nowb[key] = { bo, bi }
        if prevb then
          local p = prevb[key]
          local du, dd = bo - (p and p[1] or 0), bi - (p and p[2] or 0)
          if du < 0 or dd < 0 then du, dd = bo, bi end   -- a reused tuple: a new flow
          if du + dd > 0 then
            total = total + du + dd
            local db = dbytes[dev]; if not db then db = { up = 0, down = 0 }; dbytes[dev] = db end
            db.up, db.down = db.up + du, db.down + dd
            if app then local ab = appb[dev]; if not ab then ab = {}; appb[dev] = ab end; ab[app] = (ab[app] or 0) + du + dd end
          end
        end
      end
      local t = byip[dev]; if not t then t = {}; byip[dev] = t end
      t[#t + 1] = { name, proto, tonumber(dport) or 0, bytes, app }
      -- "using now": open connections per app / site. Byte counters can't be used: the
      -- Realtek hardware fast path forwards most packets without updating conntrack.
      if dport ~= "53" and dport ~= "123" then
        local u = use[dev]; if not u then u = { apps = {}, sites = {}, ips = 0, sp = {}, nb = {} }; use[dev] = u end
        if app and not ct.seen[key] then u.nb[app] = (u.nb[app] or 0) + 1 end  -- new since the last scan
        local dl = dls[dev]; if not dl then dl = {}; dls[dev] = dl end    -- for the data map
        dl[#dl + 1] = { dst, app or (name ~= dst and (name:match("([^%.]+%.[^%.]+)$") or name)) or dst, app }
        if app then u.apps[app] = (u.apps[app] or 0) + 1
        elseif name ~= dst then local site = name:match("([^%.]+%.[^%.]+)$") or name; u.sites[site] = (u.sites[site] or 0) + 1
        else u.ips = u.ips + 1; local sp = sport; if sp then u.sp[sp] = (u.sp[sp] or 0) + 1 end end
      end
      if not ct.seen[key] and next(ct.seen) ~= nil then
        ring(ct.feed, { math.floor(now()), dev, name, proto, tonumber(dport) or 0, bytes }, 80)
        Q.uprow("flows", math.floor(now()), L.ip2mac[dev], dev, name, proto, tonumber(dport) or 0, bytes)
      end
    end
  end)
  if not n then return end
  local tnow = now()
  if prevb then COV.flows(total, acct) end
  ct.dt = lastscan and (tnow - lastscan) or nil
  ct.dbytes, ct.appbytes = prevb and dbytes or {}, prevb and appb or {}
  if MEASURE then prevb, lastscan = nowb, tnow end
  for _, t in pairs(byip) do
    table.sort(t, function(a, b) return a[4] > b[4] end)
    while #t > 20 do table.remove(t) end
  end
  local function top(m, k) local l = {}; for x, c in pairs(m) do l[#l + 1] = { x, c } end
    table.sort(l, function(a, b) return a[2] > b[2] end); while #l > k do table.remove(l) end; return l end
  local using = {}
  for dev, u in pairs(use) do
    local sp, spn = nil, 0; for p, c in pairs(u.sp) do if c > spn then sp, spn = p, c end end
    using[dev] = { apps = top(u.apps, 12), sites = top(u.sites, 6), ips = u.ips, p2p = spn >= 15 and { tonumber(sp), spn } or nil, nb = u.nb }
  end
  ct.byip, ct.seen, ct.count, ct.using, ct.dl = byip, seen, n, using, dls
  ct.offload = { hw = chw, sw = csw, cpu = math.max(0, n - chw - csw) }
  ct.max = (F:limits() or {}).max or 0
end
M.scan = ctscan

-- using now: apps with open connections, then apps looked up in the last 10 minutes
-- lookups with no connection go last; [4] = 1 when they were only background check-ins
function M.now_for(ip, t)
  local cu, rec, ua, useen = ip and ct.using[ip] or {}, ip and dns.recent[ip] or {}, {}, {}
  local recf = ip and dns.recentfg[ip] or {}
  for _, a in ipairs(cu.apps or {}) do ua[#ua + 1] = { a[1], a[2], math.floor(t), 0 }; useen[a[1]] = true end
  for app, ts in pairs(recf) do if t - ts > 600 then recf[app] = nil end end
  for app, ts in pairs(rec) do
    if t - ts > 600 then rec[app] = nil
    elseif not useen[app] then ua[#ua + 1] = { app, 0, math.floor(recf[app] or ts), recf[app] and 0 or 1 } end
  end
  table.sort(ua, function(a, b2) if a[2] ~= b2[2] then return a[2] > b2[2] end; return a[3] > b2[3] end)
  return ua, cu
end

return M
