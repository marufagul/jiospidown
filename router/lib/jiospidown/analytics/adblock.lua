-- analytics/adblock: ad blocker status for the state document, from the ad block probe
-- (L.probes.adblock: ab_p:status() / update(), plan section 4), the day's top blocked
-- domains, and the daily list refresh around 4 AM.
-- Public: init(L); tick(t); st (the probe's status, replaced every tick);
--         ab (st with today's counts: { on, count (0 if unknown), updated, busy, msg, allow, today, top })
local sys = require "jiospidown.sys"
local Days = require "jiospidown.analytics.days"

local M = { ab = { on = false }, st = { on = false } }
local L, P, ONESHOT
function M.init(L_)
  L, P = L_, L_.P
  ONESHOT = L.cfg.oneshot
end

local ab_try = 0
local function adblock_tick(t)
  local s = L.probes.adblock:status() or { on = false, allow = {} }
  local top = {}
  for d, n in pairs(Days.DAY.blk or {}) do top[#top + 1] = { d, n } end
  table.sort(top, function(a, b) return a[2] > b[2] end); while #top > 10 do table.remove(top) end
  local upd = s.updated
  M.st = s
  M.ab = { on = s.on, count = s.count or 0, updated = upd, busy = s.busy,
         msg = s.msg, allow = s.allow, today = P.today.blocked or 0, top = top }
  if M.ab.on and not M.ab.busy and s.managed ~= false and not ONESHOT and t - ab_try > 1800 and
     (not upd or t - upd > 172800 or (t - upd > 72000 and sys.date("%H") == "04")) then
    ab_try = t; L.probes.adblock:update()
  end
end
M.tick = adblock_tick

return M
