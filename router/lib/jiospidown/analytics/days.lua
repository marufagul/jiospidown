-- analytics/days: the per-day history in <data>/days/YYYY-MM-DD.json (per device: bytes, DNS
-- lookups per domain, app counts, ad block hits; `ab` app -> bytes while the connection counters
-- are usable, analytics/coverage.lua). Kept store.days() days: 31, or 7 in RAM / light tier.
-- Public:
--   init(L)          make the dir, load or start today's record
--   DAY              today's record (replaced at midnight by roll())
--   daydev(mac)      today's record for one device
--   save()           write today's file (not in one-shot mode)
--   roll()           at midnight: save, start a new day, prune old files, reset P.today
--   list()           day names on disk plus today (state.days)
local sys = require "jiospidown.sys"
local json = sys.json
local writef, loadjson = sys.writef, sys.loadjson

local M = {}
local P, DAYS, ONESHOT
-- 7-day history: one small JSON per day in $DATA/days (per device: bytes, DNS
-- lookups per domain, app counts). Today's file is rewritten every 30 min;
-- finished days are written once at midnight; older than 7 days are deleted.
local function newday(day) return { day = day, dev = {}, apps = {}, rx = 0, tx = 0, dns = 0, blocked = 0, blk = {} } end
function M.init(L)
  P, ONESHOT = L.P, L.cfg.oneshot
  DAYS = L.cfg.data_dir .. "/days"
  sys.exec("mkdir -p " .. DAYS)
  M.DIR = DAYS
  M.DAY = loadjson(DAYS .. "/" .. sys.date("%Y-%m-%d") .. ".json", nil) or newday(sys.date("%Y-%m-%d"))
end
local function daydev(mac) local d = M.DAY.dev[mac]; if not d then d = { b = 0, q = 0, dom = {}, nd = 0, app = {} }; M.DAY.dev[mac] = d end; return d end
local function savedays()
  if ONESHOT then return end
  M.DAY.rx, M.DAY.tx, M.DAY.dns = P.today.rx, P.today.tx, P.today.dns
  writef(DAYS .. "/" .. M.DAY.day .. ".json", json.stringify(M.DAY))
end
local function prunedays()
  local keep = {}
  -- 31 days on flash or USB, 7 in RAM mode or on the light tier (store.lua)
  for i = 0, require("jiospidown.store").days() - 1 do keep[sys.date("%Y-%m-%d", sys.time() - i * 86400) .. ".json"] = true end
  for _, f in ipairs(sys.ls(DAYS)) do if not keep[f] then sys.remove(DAYS .. "/" .. f) end end
end

local function today_roll()
  local day = sys.date("%Y-%m-%d")
  if P.today.day ~= day then
    savedays(); M.DAY = newday(day); prunedays()
    P.today = { day = day, rx = 0, tx = 0, dns = 0, cached = 0, fwd = 0, fail = 0 }
  end
end
function M.list() local l = {}; for _, f in ipairs(sys.ls(DAYS)) do f = f:match("([%d%-]+)%.json"); if f then l[#l + 1] = f end end; if not l[1] or l[#l] ~= M.DAY.day then l[#l + 1] = M.DAY.day end; return l end
M.newday, M.daydev, M.save, M.prune, M.roll = newday, daydev, savedays, prunedays, today_roll

return M
