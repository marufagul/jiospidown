-- analytics/history: the traffic graphs (h1 60 x 1 min, d1 144 x 10 min, w1 168 x 1 h, m1 120 x 6 h),
-- exact bytes per bar, today's totals, and the persistent table P (data/hist.json) that also
-- holds per-device activity, the event list and "last seen" times.
-- Public:
--   load(data_dir) -> P      read hist.json and fill in missing parts (once, at startup)
--   tick(t, drx, dtx, dwl, conns)   add one cycle's WAN/Wi-Fi bytes and connection count; closes bars
--   totals(t)                data moved per graph range (state.hist.tot)
--   minute                   per-minute accumulator (devices/router add to it); replaced each minute
--   SPECS, acc               bucket specs and the bars being filled
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local Q = require "jiospidown.sync.queue"
local I = require "jiospidown.analytics.insights"
local ring, r1 = U.ring, U.r1
local now, loadjson = sys.now, sys.loadjson

local M = {}
local P
local SPECS = { { k = "h1", sec = 60, n = 60 }, { k = "d1", sec = 600, n = 144 }, { k = "w1", sec = 3600, n = 168 }, { k = "m1", sec = 21600, n = 120 } }
local acc = {}
M.SPECS, M.acc = SPECS, acc

function M.load(DATA)
  P = loadjson(DATA .. "/hist.json", {})
  P.h1 = P.h1 or { d = {}, u = {}, w = {}, c = {} }       -- 60 x 1 min
  P.d1 = P.d1 or { d = {}, u = {}, w = {}, c = {} }       -- 144 x 10 min
  P.w1 = P.w1 or { d = {}, u = {}, w = {}, c = {} }       -- 168 x 1 h
  local m1new = P.m1 == nil
  P.m1 = P.m1 or { d = {}, u = {}, w = {}, c = {} }       -- 120 x 6 h (30 days)
  P.dev = P.dev or {}                                     -- mac -> {act={},sig={},first=ts}
  P.events = P.events or {}
  P.today = P.today or { day = sys.date("%Y-%m-%d"), rx = 0, tx = 0, dns = 0, cached = 0, fwd = 0, fail = 0 }
  P.seen = P.seen or {}                                   -- mac -> last seen ts (for "offline" list)

  -- exact bytes per graph bar (the d/u/w series are rounded Mbps, too coarse to add up)
  P.hb = P.hb or {}
  for _, s in ipairs(SPECS) do P.hb[s.k] = P.hb[s.k] or { r = {}, t = {}, w = {} } end
  for _, s in ipairs(SPECS) do acc[s.k] = { start = math.floor(now() / s.sec) * s.sec, rx = 0, tx = 0, w = 0, c = 0, cn = 0 } end
  -- first run with the 1-month view: build it from the week of hourly bars already saved
  if m1new and #P.w1.d > 0 then
    local w, n = P.w1, #P.w1.d
    local cur = math.floor((math.floor(now() / 3600) * 3600 - acc.m1.start) / 3600)  -- hours already in the current 6 h bar
    local function hb(a, i) return (a[i] or 0) * 1e6 / 8 * 3600 end                 -- Mbps over an hour -> bytes
    for i = n - cur + 1, n do
      if i >= 1 then local a = acc.m1; a.rx = a.rx + hb(w.d, i); a.tx = a.tx + hb(w.u, i); a.w = a.w + hb(w.w, i); a.c = a.c + (w.c[i] or 0); a.cn = a.cn + 1 end
    end
    local last = n - cur; local first = last - math.floor(last / 6) * 6 + 1
    for i = first, last, 6 do
      local d, u, ww, c = 0, 0, 0, 0
      for j = i, i + 5 do d = d + (w.d[j] or 0); u = u + (w.u[j] or 0); ww = ww + (w.w[j] or 0); c = c + (w.c[j] or 0) end
      ring(P.m1.d, r1(d / 6), 120); ring(P.m1.u, r1(u / 6), 120); ring(P.m1.w, r1(ww / 6), 120); ring(P.m1.c, math.floor(c / 6), 120)
    end
  end
  M.P = P
  return P
end

M.minute = { dev = {}, cpu = 0, mem = 0, n = 0, clients = 0 }
local function bucket_push(spec, a)
  if spec.k == "h1" then
    local idd, ih = I.day(a.start)
    for mac, m in pairs(M.minute.dev) do
      Q.uprow("traffic", math.floor(a.start), mac, math.floor(m.d), math.floor(m.u), m.sig)
      if (m.a or 0) >= 20 and m.d + m.u > 150e3 then local v = I.dev(idd, mac); v.h[ih] = v.h[ih] + 1 end  -- an "online" minute
    end
    Q.uprow("router", math.floor(a.start), math.floor(a.rx), math.floor(a.tx), M.minute.n > 0 and r1(M.minute.cpu / M.minute.n) or nil,
       M.minute.n > 0 and r1(M.minute.mem / M.minute.n) or nil, a.cn > 0 and math.floor(a.c / a.cn) or 0, M.minute.clients)
    M.minute = { dev = {}, cpu = 0, mem = 0, n = 0, clients = 0 }
  end
  local h = P[spec.k]
  local secs = spec.sec
  ring(h.d, r1(a.rx * 8 / secs / 1e6), spec.n)
  ring(h.u, r1(a.tx * 8 / secs / 1e6), spec.n)
  ring(h.w, r1(a.w * 8 / secs / 1e6), spec.n)
  ring(h.c, a.cn > 0 and math.floor(a.c / a.cn) or 0, spec.n)
  local hb = P.hb[spec.k]
  ring(hb.r, math.floor(a.rx), spec.n); ring(hb.t, math.floor(a.tx), spec.n); ring(hb.w, math.floor(a.w), spec.n)
end
-- data moved in each graph range, including the bar still filling; bars from before the
-- byte counts existed are estimated from their average speed
local function hist_totals(t)
  local o = {}
  for _, sp in ipairs(SPECS) do
    local h, hb, a = P[sp.k], P.hb[sp.k], acc[sp.k]
    local n, nb = #h.d, #hb.r
    local rx, tx, w, k = a.rx, a.tx, a.w, sp.sec * 1e6 / 8
    for i = 1, n - nb do rx = rx + (h.d[i] or 0) * k; tx = tx + (h.u[i] or 0) * k; w = w + (h.w[i] or 0) * k end
    for i = 1, nb do rx = rx + hb.r[i]; tx = tx + (hb.t[i] or 0); w = w + (hb.w[i] or 0) end
    o[sp.k] = { rx = math.floor(rx), tx = math.floor(tx), w = math.floor(w), span = math.floor(n * sp.sec + t - a.start) }
  end
  return o
end
M.bucket_push, M.totals = bucket_push, hist_totals

-- one cycle: add the WAN / Wi-Fi bytes to every bar being filled; a finished bar is pushed
function M.tick(t, drx, dtx, dwl, conns)
  for _, s in ipairs(SPECS) do
    local a = acc[s.k]
    local b = math.floor(t / s.sec) * s.sec
    if b ~= a.start then bucket_push(s, a); acc[s.k] = { start = b, rx = 0, tx = 0, w = 0, c = 0, cn = 0 }; a = acc[s.k] end
    a.rx = a.rx + drx; a.tx = a.tx + dtx; a.w = a.w + dwl; a.c = a.c + conns; a.cn = a.cn + 1
  end
end

return M
