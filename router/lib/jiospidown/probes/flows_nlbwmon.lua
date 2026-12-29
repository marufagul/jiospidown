-- probes/flows_nlbwmon: connection tracking (as flows_procfs) plus per-host byte totals from
-- nlbwmon, the OpenWrt bandwidth accounting daemon (package nlbwmon). Optional (plan 8.1): it
-- reads the same conntrack accounting, so it does not fix offload undercounting; its value is a
-- per-host total that needs no scanning by jiospidown, used for wired devices that have no switch
-- port of their own (rate_src "nlbwmon").
-- Probe interface (plan section 4):
--   flows_p:scan(fn) / limits() / offload()   delegated to flows_procfs (nil, reason without conntrack)
--   flows_p:host_bytes() -> { [mac] = { rx_bytes, tx_bytes, ip } } | nil, reason
--     rx = toward the host (nlbwmon's "download"), tx = from it; totals of nlbwmon's current
--     accounting period (they drop back to 0 when a new period starts)
-- Source: `nlbw -c json -g ip,mac` (nlbwmon client.c): { "columns": [names], "data": [[row], ...] }.
-- Rows are read by column name, so the order (and extra columns such as layer7) do not matter.
-- detect():
--   15 nlbw answers and /proc/net/nf_conntrack is readable (a superset of flows_procfs, 10)
--    6 nlbw answers but conntrack is not readable (host totals only: no live connections)
--    0 nlbw missing or the daemon does not answer
local sys = require "jiospidown.sys"
local PF = require "jiospidown.probes.flows_procfs"
local json = sys.json

local M = {
  DOMAIN = "flows",
  SRC = "procfs+nlbwmon",
  CMD = "nlbw -c json -g ip,mac",
  TIMEOUT_S = 10,
  RESTART_AFTER = 2,
  RESTART_COOLDOWN = 300,
  state = { fails = 0, last_restart = nil },
}
local P = {}
P.__index = P

function M.reset_guard()
  M.state.fails = 0
  M.state.last_restart = nil
end

-- nlbw JSON -> { [mac] = { rx_bytes, tx_bytes, ip } }; nil for anything else
function M.parse(text)
  if type(text) ~= "string" or text == "" then return nil end
  local ok, v = pcall(json.parse, text)
  if not ok or type(v) ~= "table" or type(v.columns) ~= "table" or type(v.data) ~= "table" then return nil end
  local col = {}
  for i, n in ipairs(v.columns) do if type(n) == "string" then col[n] = i end end
  if not (col.mac and col.rx_bytes and col.tx_bytes) then return nil end
  local out = {}
  for _, r in ipairs(v.data) do
    if type(r) == "table" then
      local mac = type(r[col.mac]) == "string" and r[col.mac]:lower() or nil
      if mac and mac:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") and mac ~= "00:00:00:00:00:00" then
        local e = out[mac]
        if not e then e = { rx_bytes = 0, tx_bytes = 0 }; out[mac] = e end
        e.rx_bytes = e.rx_bytes + (tonumber(r[col.rx_bytes]) or 0)
        e.tx_bytes = e.tx_bytes + (tonumber(r[col.tx_bytes]) or 0)
        local ip = col.ip and r[col.ip]
        if type(ip) == "string" and not e.ip and not ip:find(":") then e.ip = ip end
      end
    end
  end
  return out
end

local function read(now_ts)
  local out, why = sys.run_for(M.CMD, M.TIMEOUT_S)
  if why == "timeout" then
    local st = M.state
    st.fails = st.fails + 1
    local t = now_ts or sys.time()
    if st.last_restart and t < st.last_restart then st.last_restart = t end
    if not sys.replay and st.fails >= M.RESTART_AFTER then
      if not st.last_restart or t - st.last_restart >= M.RESTART_COOLDOWN then
        st.last_restart = t
        sys.exec("/etc/init.d/nlbwmon restart >/dev/null 2>&1 &")
      end
    end
    return nil, "nlbwmon_timeout"
  end
  M.state.fails = 0
  return M.parse(out)
end
M.read = read

function M.detect()
  if not (sys.exists("/usr/sbin/nlbw") or sys.exists("/usr/bin/nlbw")) then return 0, "nlbwmon_missing" end
  local r, err = read()
  if not r then return 0, err or "nlbwmon_not_running" end
  if PF.detect() > 0 then return 15, "nlbwmon" end
  return 6, "nlbwmon_no_conntrack"
end

function M.new(ctx) return setmetatable({ cfg = ctx.cfg or {}, pf = PF.new(ctx) }, P) end

function P:scan(fn) return self.pf:scan(fn) end
function P:limits() return self.pf:limits() end
function P:offload() return self.pf:offload() end
function P:host_bytes()
  local r, err = read()
  if not r then return nil, err or "nlbwmon_no_answer" end
  return r
end

return M
