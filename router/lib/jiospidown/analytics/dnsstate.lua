-- analytics/dnsstate: what the DNS log says. Per-IP lookups (decaying), the address -> name map
-- that names conntrack destinations, apps looked up recently ("using now"), today's counters
-- and the per-day domain lists. Events come from the DNS probe (L.probes.dns: poll / seed).
-- Public:
--   init(L)
--   dns                     the state table: byip, apps, ip2dom/old (two generations), lastq,
--                           recent/recentfg (ip -> app -> ts), cn/cnip (CNAME chain)
--   dns.put(name, answer)   one answer line; dns.name(ip) -> name or nil
--   read()                  new log lines since the last call (every tick)
--   seed()                  at startup: learn addresses from the existing log without counting
--   decay()                 ~37 min half-life for the per-IP and per-app counts
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local Q = require "jiospidown.sync.queue"
local A = require "jiospidown.analytics.apps"
local Days = require "jiospidown.analytics.days"
local full6, now = U.full6, sys.now

local M = {}
local L, P, D
function M.init(L_) L, P = L_, L_.P; D = L.probes.dns end

local dns = { off = 0, byip = {}, apps = {}, ip2dom = {}, old = {}, ndom = 0, lastq = {}, nlq = 0, recent = {}, recentfg = {}, cn = nil, cnip = false,
              -- apps that keep connections open in the background; they never count as time in apps
              sys = A.SYSTEM }
M.dns = dns
-- one dnsmasq answer line. An alias is logged as "reply www.x.com is <CNAME>" and the
-- addresses that follow belong to the name the device asked for, not to the CDN name at
-- the end of the chain (d123.cloudfront.net, x.l.google.com). Never let a system or
-- unknown name overwrite an address already known to belong to an app.
function dns.put(d2, ans)
  d2 = d2:lower()
  if ans == "<CNAME>" then
    if not dns.cn or dns.cnip then dns.cn = d2 end
    dns.cnip = false
    return
  end
  if not (ans:match("^%d+%.%d+%.%d+%.%d+$") or ans:find(":")) then return end
  ans = full6(ans)
  local name = dns.cn or d2
  dns.cnip = dns.cn ~= nil
  local had = dns.ip2dom[ans] or dns.old[ans]
  if had and had ~= name then
    local a0 = A.appof(had)
    if a0 and not dns.sys[a0] then local a1 = A.appof(name); if not a1 or dns.sys[a1] then return end end
  end
  if not dns.ip2dom[ans] then dns.ndom = dns.ndom + 1 end
  dns.ip2dom[ans] = name
end
function dns.name(ip) local n = dns.ip2dom[ip]; if n then return n end
  n = dns.old[ip]; if n then dns.ip2dom[ip] = n; dns.ndom = dns.ndom + 1 end; return n end

-- one poll of the DNS probe (L.probes.dns: dns_p:poll() events, plan section 4)
local function dnsread()
  local evs = D:poll()
  local perdom = L.perdom
  for _, e in ipairs(evs) do
    local kind = e.kind
    if kind == "query" then
      dns.cn = nil
      local dom, ip = e.name, e.client
      local ipv6_new = (e.qtype == "AAAA" or e.qtype == "HTTPS") and ip and not (dns.byip[ip] and dns.byip[ip][dom])
      if (e.qtype == "A" or ipv6_new) and ip and dom ~= "localhost" then
        if e.qtype == "A" then P.today.dns = P.today.dns + 1 end
        if not dns.lastq[dom] then dns.nlq = dns.nlq + 1 end; dns.lastq[dom] = ip  -- who asked, for ad block counts
        local t = dns.byip[ip]; if not t then t = {}; dns.byip[ip] = t end
        t[dom] = (t[dom] or 0) + 1
        local app = A.appof(dom)
        if app then  -- for "using now"
          local r = dns.recent[ip] or {}; dns.recent[ip] = r; r[app] = now()
          if not A.background(dom) then local rf = dns.recentfg[ip] or {}; dns.recentfg[ip] = rf; rf[app] = now() end
        end
        local mac = L.ip2mac[ip]
        Q.uprow("dns", math.floor(now()), mac, ip, dom, app)
        if mac then
          local dd = Days.daydev(mac); if e.qtype == "A" then dd.q = dd.q + 1 end
          if perdom then   -- per-device site lists (cfg.per_device_domains)
            if dd.dom[dom] then dd.dom[dom] = dd.dom[dom] + 1
            elseif dd.nd < 400 then dd.dom[dom] = 1; dd.nd = dd.nd + 1
            else dd.dom["(other)"] = (dd.dom["(other)"] or 0) + 1 end
          end
          if app then dd.app[app] = (dd.app[app] or 0) + 1 end
        end
        if app then Days.DAY.apps[app] = (Days.DAY.apps[app] or 0) + 1 end
        if app then
          dns.apps[app] = (dns.apps[app] or 0) + 1
          local ta = t["@" .. app]; t["@" .. app] = (ta or 0) + 1
        end
      end
    elseif kind == "blocked" then  -- answered from the ad block list
      local bd = e.name
      P.today.blocked = (P.today.blocked or 0) + 1; Days.DAY.blocked = (Days.DAY.blocked or 0) + 1
      local bk = Days.DAY.blk or {}; Days.DAY.blk = bk
      if bk[bd] then bk[bd] = bk[bd] + 1 elseif (Days.DAY.nblk or 0) < 300 then bk[bd] = 1; Days.DAY.nblk = (Days.DAY.nblk or 0) + 1 end
      local mac = L.ip2mac[dns.lastq[bd] or ""]
      if mac then local dd = Days.daydev(mac); dd.blk = (dd.blk or 0) + 1 end
    elseif kind == "answer" or kind == "cname" or kind == "failed" then
      if e.cached then P.today.cached = P.today.cached + 1 end
      if kind == "failed" then P.today.fail = P.today.fail + 1 else dns.put(e.name, e.value) end
    else
      dns.cn = nil
      if kind == "forwarded" then P.today.fwd = P.today.fwd + 1 end
    end
  end
  -- two generations, so a long stream whose address was learned an hour ago keeps its name
  if dns.ndom > 8000 then dns.old = dns.ip2dom; dns.ip2dom = {}; dns.ndom = 0 end
  if dns.nlq > 4000 then dns.lastq = {}; dns.nlq = 0 end
end

-- on start, read the existing log only to learn which IP belongs to which name; counting it
-- again would double today's lookups, re-send rows to Turso and mark every app "just looked up"
local function dnsseed()
  for _, e in ipairs(D:seed()) do
    if e.kind == "answer" or e.kind == "cname" or e.kind == "failed" then dns.put(e.name, e.value) else dns.cn = nil end
  end
end

local function prune_recent(tbl, t)
  for ip, apps in pairs(tbl) do
    if type(apps) == "table" then
      local any = false
      for app, ts in pairs(apps) do
        if type(ts) == "number" then
          if ts > t then apps[app] = t; ts = t end
          if t - ts > 600 then apps[app] = nil else any = true end
        else
          apps[app] = nil
        end
      end
      if not any then tbl[ip] = nil end
    else
      tbl[ip] = nil
    end
  end
end

local function dnsdecay(t) -- ~37 min half-life so "recent" means roughly the last hour; recent/recentfg prune > 600 s
  t = t or now()
  for ip, tmap in pairs(dns.byip) do
    local any = false
    for k, v in pairs(tmap) do v = v * 0.83; if v < 0.5 then tmap[k] = nil else tmap[k] = v; any = true end end
    if not any then dns.byip[ip] = nil end
  end
  for k, v in pairs(dns.apps) do v = v * 0.83; if v < 0.5 then dns.apps[k] = nil else dns.apps[k] = v end end
  prune_recent(dns.recent, t)
  prune_recent(dns.recentfg, t)
end
M.read, M.seed, M.decay = dnsread, dnsseed, dnsdecay

return M
