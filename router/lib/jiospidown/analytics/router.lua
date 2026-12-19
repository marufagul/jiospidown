-- analytics/router: router status for state.router: CPU and memory history, flash and RAM
-- disk use, our own memory, the data and run dir sizes, and (RAM only) the flash-write
-- accounting of sys.lua in <run>/writes.json.
-- Public: init(L); step(st, ctot, cidle, mt, ma, up_s) -> cpu_pct, uptime_s   (status in L.rsys;
-- rsys.storage = sys_p:storage{base, "/tmp"} in bytes)
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local H = require "jiospidown.analytics.history"
local SP = require "jiospidown.probes.system_proc"
local json = sys.json
local readf, writef = sys.readf, sys.writef
local ring, r1 = U.ring, U.r1

local M = {}
local L, rsys, BASE, RUN
function M.init(L_) L, rsys = L_, L_.rsys; BASE, RUN = L.cfg.base, L.cfg.run_dir end

local function sys_step(st, ctot, cidle, mt, ma, up_s)
  local cpu_pct = 0
  if L.prev.ctot and ctot > L.prev.ctot then cpu_pct = 100 * (1 - (cidle - L.prev.cidle) / (ctot - L.prev.ctot)) end
  H.minute.cpu = H.minute.cpu + cpu_pct; H.minute.mem = H.minute.mem + (mt > 0 and (mt - ma) / mt * 100 or 0); H.minute.n = H.minute.n + 1
  local ncl = 0; for _ in pairs(st) do ncl = ncl + 1 end; H.minute.clients = math.max(H.minute.clients, ncl)
  ring(rsys.cpuh, r1(cpu_pct), 60); ring(rsys.memh, mt > 0 and r1((mt - ma) / mt * 100) or 0, 60)
  if L.tickn % 30 == 1 then
    rsys.storage = L.probes.system:storage({ BASE, "/tmp" })
    rsys.self_kb = SP.rss("self"); rsys.httpd_kb = SP.rss((readf(RUN .. "/httpd.pid") or ""):match("%d+"))
  end
  if L.tickn % 150 == 1 then rsys.data_kb = sys.dirkb(L.cfg.data_dir or BASE); rsys.tmp_kb = sys.dirkb(RUN) end
  -- flash writes so far today, per data-dir file (plan 9.3); RAM only, never in replay
  if L.tickn % 150 == 2 and not sys.replay then writef(RUN .. "/writes.json", json.stringify({ day = sys.writes_day, bytes = sys.written, files = sys.writes })) end
  return cpu_pct, up_s or 0
end
M.step = sys_step

return M
