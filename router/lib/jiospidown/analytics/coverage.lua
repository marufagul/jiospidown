-- analytics/coverage: how much of the internet traffic the connection counters see (plan 8.1).
-- Flow offload (software, hardware, WED) moves packets past the path that updates conntrack's
-- byte counters, so per-connection bytes can be anything from complete to useless. Every
-- WINDOW seconds this compares the growth of conntrack bytes on internet-bound flows
-- (analytics/using.lua, per scan) with the growth of the WAN counters over the same scans:
--   coverage_pct >= 90  usable: per-app and per-destination figures use real byte deltas,
--                       wired devices without a switch port get rate_src "flows"
--   30 .. 89            partial; under 30 unusable: figures stay estimated
-- A window in which the WAN moved less than MIN_WAN bytes is skipped (keeps the last result).
-- No byte accounting at all (nf_conntrack_acct = 0: flows carry no bytes) is reported as
-- acct = false. Profiles whose quirks say the counters are stale (flow_bytes = false: the
-- vendor hardware fast path of some ISP firmware) are never measured.
-- Public:
--   init(L); OK = 90; PARTIAL = 30; WINDOW = 300; MIN_WAN = 5e6
--   wan(bytes)                 WAN rx + tx growth this tick (jiospidownd)
--   flows(bytes, acct)         conntrack growth of internet-bound flows in one scan (using.lua)
--   after_scan(t) -> true when a new measurement was made
--   state() -> { pct, at, wan_bytes, flow_bytes, acct } | nil (nothing measured yet)
--   good() -> true when the last measurement says the counters are usable
local M = { OK = 90, PARTIAL = 30, WINDOW = 300, MIN_WAN = 5e6 }

local off, win, last
function M.init(L)
  local q = L.cfg.quirks or {}
  off = q.flow_bytes == false
  win, last = nil, nil
  M.L = L
end

function M.wan(bytes) if win then win.wan = win.wan + (bytes or 0) end end
function M.flows(bytes, acct)
  if off then return end
  if not win then return end
  win.flows = win.flows + (bytes or 0)
  if acct then win.acct = true end
end

function M.after_scan(t)
  if off then return false end
  if not win then win = { t0 = t, wan = 0, flows = 0, acct = false }; return false end   -- first scan: baseline
  if t - win.t0 < M.WINDOW then return false end
  local w = win
  win = { t0 = t, wan = 0, flows = 0, acct = false }
  if w.wan < M.MIN_WAN then return false end
  local pct = w.acct and math.min(100, math.floor(100 * w.flows / w.wan + 0.5)) or 0
  last = { pct = pct, at = math.floor(t), wan_bytes = math.floor(w.wan), flow_bytes = math.floor(w.flows), acct = w.acct }
  return true
end

function M.state() return last end
function M.good() return last ~= nil and last.acct and last.pct >= M.OK end

return M
