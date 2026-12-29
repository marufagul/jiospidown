-- analytics/insights: small daily rollups for the Insights page (data/ins.json, 35 days):
-- ping per hour, outages, minutes online and time in apps per device, WAN bytes, and the
-- 1-year history queued for the cloud. The data map (geo.lua) and server placement
-- (geoprobe.lua) keep their state in the same tables.
-- Public (all on this table, as in the original single file):
--   init(L)                load ins.json, set up the working state
--   INS, q                 the saved document and the working state (q = insq)
--   day(ts) dev(d, mac) z24() fmin(s)
--   up(t) ping(t, cf, g, isp) boot() pick(...) screen(t) cloud(t) save(t, live, force)
--   tick(t, netdev) pingevery(live)
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local Q = require "jiospidown.sync.queue"
local E = require "jiospidown.analytics.events"
local DNS = require "jiospidown.analytics.dnsstate"
local US = require "jiospidown.analytics.using"
local SP = require "jiospidown.probes.system_proc"
local json = sys.json
local now, readf, writef, loadjson = sys.now, sys.readf, sys.writef, sys.loadjson
local r1 = U.r1
local dns, ct = DNS.dns, US.ct

local L, P, RUN, DATA, WAN, ONESHOT
local INS, insq
-- Small daily rollups for the Insights page, kept 35 days in data/ins.json. The API reads a
-- copy in /tmp, refreshed every minute while someone is looking (every 10 min otherwise).
-- Per day:  p/pn/pl  ping to 1.1.1.1 per hour (sum of ms, answered, lost)
--           i/ia     ping to the ISP's gateway (WAN peer) per hour (sum of ms, answered)
--           dev[mac].h  minutes per hour with traffic;  dev[mac].s  estimated seconds per app
--           rx/tx    bytes through the WAN
-- out:  outages { start, end, kind, how }. kind: drop (internet down while the router was on),
--       power, crash, restart (by the ISP), reboot. down: the outage in progress, if any.
-- Power cuts: data/hb holds a timestamp written every 2 min; after a restart, the gap between
-- it and the boot time is time the router was off.
-- all insights functions live in one table (the original file needed that for Lua 5.1's
-- local and upvalue limits; it is kept so the code reads the same)
local insx = {}
function insx.init(L_)
  L, P = L_, L_.P
  RUN, DATA, WAN, ONESHOT = L.cfg.run_dir, L.cfg.data_dir, L.cfg.wan or "wan", L.cfg.oneshot
  INS = loadjson(RUN .. "/ins.json", nil) or loadjson(DATA .. "/ins.json", {})
  INS.v, INS.days, INS.out = 1, INS.days or {}, INS.out or {}
  insq = { saved_r = 0, saved_d = now(), hb = 0, fails = 0, first_fail = nil, bsince = {}, scan = nil,
           fr = RUN .. "/ins.json", fd = DATA .. "/ins.json", hbf = DATA .. "/hb",
           sys = dns.sys, st = {}, usince = {} }
  -- time in apps, after each conntrack scan. Two questions, answered separately:
  --   is the device in use?  bytes per second from the Wi-Fi counters (a 60 s average too)
  --   which app?             decaying evidence per app: +3 for a foreground lookup since the last
  --                          scan, +1 per new connection (max 4), half-life 3 min. Open connections
  --                          only make an app eligible; their count says nothing (stale tabs).
  -- One app wins each interval and keeps it (sticky) until another shows clearly more activity.
  -- A video app streaming above 40 KB/s holds the time through buffering pauses. Sessions under
  -- 60 s are dropped (background refresh). Big game or package downloads and upload-heavy
  -- backups go to "~bulk", in use with no known app to "~other".
  insq.cls = { YouTube = "v", Netflix = "v", ["Prime Video"] = "v", JioHotstar = "v", ["Disney+"] = "v", SonyLIV = "v",
    ZEE5 = "v", ["Apple TV"] = "v", Twitch = "v", Crunchyroll = "v", Vimeo = "v", ["GeForce NOW"] = "v",
    Spotify = "a", ["Apple Music"] = "a", JioSaavn = "a", SoundCloud = "a",
    Zoom = "c", ["Google Meet"] = "c", Teams = "c",
    Steam = "g", PlayStation = "g", Xbox = "g", ["Epic Games"] = "g", ["Riot Games"] = "g", BGMI = "g", ["Free Fire"] = "g",
    ["Call of Duty"] = "g", ["Battle.net"] = "g", EA = "g", Roblox = "g", Minecraft = "g", Ubisoft = "g", Nintendo = "g",
    Supercell = "g", npm = "b", Docker = "b" }                      -- everything else is "i" (interactive)
  insq.gapok = { v = 120, a = 300, g = 60, c = 30, i = 60, b = 60 }   -- quiet seconds bridged, per class
  insx.INS, insx.q = INS, insq
end
-- compact finished past-day tables (k < today) into JSON strings in RAM; no-op if already frozen
function insx.refreeze(today)
  if not INS or type(INS.days) ~= "table" then return 0 end
  today = today or sys.date("%Y-%m-%d")
  local n = 0
  for k, d in pairs(INS.days) do
    if k < today and type(d) == "table" then
      if d.geo then d.geo.w = nil end
      local ok, s = pcall(json.stringify, d)
      if ok and type(s) == "string" then
        INS.days[k] = s
        n = n + 1
      end
    end
  end
  return n
end
-- encode INS to valid JSON while splicing already-frozen past-day strings directly as objects
function insx.encode()
  local has_frozen = false
  for _, d in pairs(INS.days or {}) do if type(d) == "string" then has_frozen = true; break end end
  if not has_frozen then return json.stringify(INS) end
  local top = {}
  for k, v in pairs(INS) do if k ~= "days" then top[k] = v end end
  local base = json.stringify(top)
  local parts = {}
  for k, d in pairs(INS.days) do
    local dj = type(d) == "string" and d or json.stringify(d)
    parts[#parts + 1] = json.stringify(k) .. ":" .. dj
  end
  local days_json = "{" .. table.concat(parts, ",") .. "}"
  if base == "{}" then return '{"days":' .. days_json .. '}' end
  if base:sub(-1) == "}" then return base:sub(1, -2) .. ',"days":' .. days_json .. '}' end
  return json.stringify(INS)
end
function insx.z24() local a = {}; for i = 1, 24 do a[i] = 0 end; return a end
function insx.day(ts)
  local k = sys.date("%Y-%m-%d", ts)
  local d = INS.days[k]
  if type(d) == "string" then
    local ok, parsed = pcall(json.parse, d)
    if ok and type(parsed) == "table" then d = parsed; INS.days[k] = d else d = nil end
  end
  if not d then
    local z = insx.z24
    d = { p = z(), pn = z(), pl = z(), i = z(), ia = z(), dev = {}, rx = 0, tx = 0 }; INS.days[k] = d
    local keep = {}; for j = 0, require("jiospidown.store").insights_days() do keep[sys.date("%Y-%m-%d", ts - j * 86400)] = true end
    for kk, dd in pairs(INS.days) do if not keep[kk] then INS.days[kk] = nil elseif type(dd) == "table" and dd.geo then dd.geo.w = nil end end
    insx.refreeze(k)
    while #INS.out > 300 do table.remove(INS.out, 1) end
  end
  return d, tonumber(sys.date("%H", ts)) + 1
end
function insx.dev(d, mac) local v = d.dev[mac]; if not v then v = { h = insx.z24(), s = {} }; d.dev[mac] = v end; return v end
function insx.fmin(s) s = math.floor(s / 60 + 0.5); return s >= 60 and string.format("%d h %d min", math.floor(s / 60), s % 60) or s .. " min" end
-- internet back: close the outage in progress (blips under 45 s are ignored)
function insx.up(t)
  local o = INS.down; if not o then return end
  INS.down = nil
  local dur = t - o[1]
  if dur < 45 then return end
  INS.out[#INS.out + 1] = { o[1], math.floor(t), o[2], o[3] }
  if o[2] == "drop" then
    E.event("router", "wan", (o[3] == "line" and "Internet line dropped" or "Internet stopped answering") .. " for " .. insx.fmin(dur) .. ".")
  end
end
function insx.ping(t, cf, g, isp)
  local d, h = insx.day(t)
  if cf then d.p[h] = r1(d.p[h] + cf); d.pn[h] = d.pn[h] + 1 else d.pl[h] = d.pl[h] + 1 end
  if isp then d.i[h] = r1(d.i[h] + isp); d.ia[h] = d.ia[h] + 1 end
  if cf or g then insq.fails, insq.first_fail = 0, nil; insx.up(t)
  else
    insq.fails = insq.fails + 1; insq.first_fail = insq.first_fail or math.floor(t)
    if insq.fails >= 2 and not INS.down then INS.down = { insq.first_fail, "drop", insq.line_down and "line" or "noinet" } end
  end
end
-- once at startup: was the router off or restarting since the last heartbeat?
function insx.boot()
  local up = SP.uptime() or 1e9
  local boot, hb = math.floor(sys.time() - up), tonumber(readf(insq.hbf) or "")
  if not hb or boot <= hb + 30 then return end
  local kind = "reboot"
  for _, e in ipairs(P.events) do
    if e[2] == "router" and e[1] >= hb - 300 and e[1] <= boot + 900 then
      if e[3] == "crash" then kind = "crash"
      elseif (e[4] or ""):find("power cut", 1, true) then kind = "power"
      elseif (e[4] or ""):find("internet provider", 1, true) then kind = "restart" end
    end
  end
  if INS.down then INS.out[#INS.out + 1] = { INS.down[1], hb, INS.down[2], INS.down[3] } end
  INS.down = { math.min(hb + 60, boot), kind, "boot" }  -- closed by the first answered ping
end
function insx.pick(s, u, fg, t0)
  local open, best, bs, vid, vs = {}, nil, 0, nil, -1
  for _, a in ipairs(u.apps or {}) do open[a[1]] = true end
  for a in pairs(open) do if not insq.sys[a] then
    local add = math.min(u.nb and u.nb[a] or 0, 4) + ((fg[a] or 0) > t0 and 3 or 0)
    if add > 0 then s.sc[a] = math.min((s.sc[a] or 0) + add, 20); s.ev = true end
    local sc = s.sc[a] or 0
    if insq.cls[a] == "v" then
      if a == s.cur then vid, vs = a, 99 elseif sc > vs then vid, vs = a, sc end
    elseif sc > bs then best, bs = a, sc end
  end end
  local cur = s.cur and open[s.cur] and s.cur or nil
  if vid and s.e >= 40e3 and bs < 8 and (vid == cur or s.sc[vid] or not best) then return vid end
  if best and bs >= 2 and (not cur or best == cur or bs >= 1.5 * (s.sc[cur] or 0) + 2) then return best end
  if vid and not cur and (s.sc[vid] or 0) >= 2 then return vid end
  return cur
end
function insx.screen(t)
  local t0 = insq.scan; insq.scan = t
  local b, ub = insq.bsince, insq.usince; insq.bsince, insq.usince = {}, {}
  local dtc = t0 and (t - t0) or 0
  insq.gb = b
  if dtc <= 0 or dtc > 120 then insq.st = {}; return end
  local d, decay, k = insx.day(t), 0.5 ^ (dtc / 180), 1 - 0.5 ^ (dtc / 60)
  for mac, n in pairs(b) do
    local ip = L.mac2ip[mac]
    local u, fg = ip and ct.using[ip] or {}, ip and dns.recentfg[ip] or {}
    local s = insq.st[mac]; if not s then s = { e = 0, sc = {}, pend = 0, gap = 0 }; insq.st[mac] = s end
    local r, up = n / dtc, (ub[mac] or 0) / dtc
    s.e = s.e + (r - s.e) * k; s.ev = false
    for a, v in pairs(s.sc) do v = v * decay; s.sc[a] = v > 0.2 and v or nil end
    local app = insx.pick(s, u, fg, t0)
    local c = app and (insq.cls[app] or "i")
    if not (r >= 2000 or s.ev) then app = nil
    elseif (up > 60e3 and up > 2 * (r - up) and c ~= "c") or (s.e > 300e3 and (c == "g" or c == "b")) then app = "~bulk"
    elseif not app and s.ev then app = "~other" end
    if app then
      if app ~= "~bulk" and app ~= "~other" then s.cur = app end
      s.pend = s.pend + dtc + s.gap; s.gap = 0
      if s.live or s.pend >= 60 then
        local v = insx.dev(d, mac); v.s[app] = (v.s[app] or 0) + math.floor(s.pend + 0.5)
        s.pend, s.live = 0, true
      end
    else
      s.gap = s.gap + dtc
      if s.gap > (insq.gapok[insq.cls[s.cur or ""] or "i"]) then s.cur, s.pend, s.gap, s.live = nil, 0, 0, nil end
    end
  end
  for mac in pairs(insq.st) do if not b[mac] then insq.st[mac] = nil end end   -- left the network
end
-- 1-year history: each finished day (the same record the Insights page reads, plus the outages
-- that started that day) is queued once for the cloud "days" table (sync/queue.lua days(); the
-- sinks filter it to their privacy level and send it with their next batch). INS.cs is the last
-- day queued. The Worker in worker/, or the router's own read-back (op=history), serves them back.
function insx.cloud(t)
  local today, ks = sys.date("%Y-%m-%d", t), {}
  for k in pairs(INS.days) do if k < today and k > (INS.cs or "") then ks[#ks + 1] = k end end
  if #ks == 0 then return end
  table.sort(ks)
  local list = {}
  for _, k in ipairs(ks) do
    local d = INS.days[k]
    if type(d) == "string" then
      local ok, parsed = pcall(json.parse, d)
      d = (ok and type(parsed) == "table") and parsed or nil
    end
    if d then
      local c = {}
      for f, v in pairs(d) do c[f] = v end
      if d.geo then local g = {}; for f, v in pairs(d.geo) do if f ~= "w" then g[f] = v end end; c.geo = g end
      local y, m, dd = k:match("^(%d+)-(%d+)-(%d+)$")
      local s0 = os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(dd), hour = 0 })
      local out = {}; for _, o in ipairs(INS.out) do if o[1] >= s0 and o[1] < s0 + 86400 then out[#out + 1] = o end end
      c.out = out
      list[#list + 1] = { day = k, j = json.stringify(c), ts = string.format("%d", sys.time()) }
    end
  end
  Q.days(list)
  INS.cs = ks[#ks]
end
function insx.save(t, live_, force)
  if ONESHOT then return end
  if Q.SYNC and t - (insq.cst or 0) >= 600 then insq.cst = t; pcall(insx.cloud, t) end
  local wr = force or t - insq.saved_r >= (live_ and 60 or 600)
  local wd = force or t - insq.saved_d >= require("jiospidown.store").every(1800)
  if wr or wd then
    local blob = insx.encode()
    if wr then writef(insq.fr, blob); insq.saved_r = t end
    if wd then writef(insq.fd, blob); insq.saved_d = t end
  end
end
function insx.tick(t, nd)
  -- the PPP interface disappears when the line drops (only trusted once it has been seen)
  if nd[WAN] then insq.wanseen = true elseif insq.wanseen and not INS.down then INS.down = { math.floor(t), "drop", "line" } end
  -- distinguish physical link flap vs PPP/ISP session drop via kernel carrier_down_count
  local phys = L and L.cfg and (L.cfg.wan_phys or WAN) or WAN
  if phys and not phys:match("^pppoe%-") and not sys.replay then
    local cdc = tonumber((readf("/sys/class/net/" .. phys .. "/carrier_down_count") or ""):match("%d+") or "")
    local car = (readf("/sys/class/net/" .. phys .. "/carrier") or ""):match("^(%d+)")
    if car == "0" then insq.line_down = true
    elseif cdc and insq.cdc and cdc > insq.cdc then insq.line_down = true
    elseif car == "1" and (not cdc or not insq.cdc or cdc == insq.cdc) then insq.line_down = false end
    if cdc then insq.cdc = cdc end
  end
  local d = insx.day(t); d.rx, d.tx = P.today.rx, P.today.tx
  if not ONESHOT and t - insq.hb >= 120 then writef(insq.hbf, tostring(sys.time())); insq.hb = t end
end
function insx.pingevery(live_) return (INS.down or insq.fails > 0) and 15 or live_ and 30 or 120 end

return insx
