-- probes/system_proc: CPU, memory, storage, uptime and load from /proc and df.
-- Probe interface (plan section 4): detect(ctx) -> score, reason; new(ctx) -> sys_p with
--   sys_p:board()        -> { model, vendor, firmware, openwrt, target, soc, kernel, hostname, board_name }
--   sys_p:sample()       -> { cpu_total, cpu_idle, mem_total, mem_avail, load1, uptime, temp_c }  jiffies, bytes, s
--   sys_p:storage(paths) -> { [path] = { total, used, free } }                                  bytes
-- Unknown values are nil, never 0 (plan 5.1). The plain functions below are the parsers the
-- object uses (and tests pin):
--   cpu()          -> total jiffies, idle jiffies
--   meminfo()      -> MemTotal kB, MemAvailable kB (0 when unknown)
--   df(path)       -> { total, used, free } kB (0 when unknown)
--   rss(pid)       -> VmRSS kB of a process ("self" for us), 0 if unknown
--   uptime()       -> seconds since boot, or nil
--   loadavg()      -> 1-minute load as text, or nil
--   temp()         -> highest valid thermal zone in degrees C, or nil
--   cpus()         -> number of processors in /proc/cpuinfo, or nil
local sys = require "jiospidown.sys"
local readf, sh = sys.readf, sys.sh

local M = { DOMAIN = "system", SRC = "proc" }

-- /proc/stat columns 1..8 (user..steal); col 9+ are guest/guest_nice already counted in user/nice
function M.cpu()
  local l = (readf("/proc/stat") or ""):match("^cpu%s+([^\n]+)")
  local f = {}; for n in (l or ""):gmatch("%d+") do f[#f + 1] = tonumber(n) end
  local idle = (f[4] or 0) + (f[5] or 0); local tot = 0
  for i = 1, math.min(#f, 8) do tot = tot + f[i] end
  return tot, idle
end

function M.meminfo()
  local m = readf("/proc/meminfo") or ""
  return tonumber(m:match("MemTotal:%s*(%d+)")) or 0, tonumber(m:match("MemAvailable:%s*(%d+)")) or 0
end

function M.df(path)
  local o = sh("df -k " .. path)
  local tot, used, avail = o:match("\n%S+%s+(%d+)%s+(%d+)%s+(%d+)")
  return { total = tonumber(tot) or 0, used = tonumber(used) or 0, free = tonumber(avail) or 0 }
end

function M.rss(pid)
  local st = pid and readf("/proc/" .. pid .. "/status")
  return st and tonumber(st:match("VmRSS:%s*(%d+)")) or 0
end

function M.uptime() return tonumber((readf("/proc/uptime") or ""):match("^(%S+)")) end

function M.loadavg() return (readf("/proc/loadavg") or ""):match("^(%S+)") end

function M.temp()
  local best
  local zones = {}
  for _, z in ipairs(sys.ls("/sys/class/thermal")) do
    if z:match("^thermal_zone%d+$") then zones[#zones + 1] = "/sys/class/thermal/" .. z .. "/temp" end
  end
  if #zones == 0 then
    for i = 0, 15 do zones[#zones + 1] = "/sys/class/thermal/thermal_zone" .. i .. "/temp" end
  end
  for _, p in ipairs(zones) do
    local v = tonumber((readf(p) or ""):match("^%s*(%-?%d+)") or "")
    if v and v > -40000 and v < 150000 then
      local c = math.floor(v / 100 + 0.5) / 10
      if not best or c > best then best = c end
    end
  end
  return best
end

function M.cpus()
  local n = 0
  for line in (readf("/proc/cpuinfo") or ""):gmatch("[^\n]+") do if line:match("^processor%s*:") then n = n + 1 end end
  return n > 0 and n or nil
end

local function trim(s) s = s and s:match("^%s*(.-)%s*$"); return s ~= "" and s or nil end

------------------------------------------------------------------ probe interface
local P = {}
P.__index = P

function M.detect()
  if not readf("/proc/stat") then return 0, "no_proc_stat" end
  if not readf("/proc/meminfo") then return 5, "no_meminfo" end
  return 10, "proc"
end

function M.new(ctx) return setmetatable({ cfg = ctx.cfg }, P) end

-- identity strings: the profile's board values win on a vendor profile (they are what the
-- vendor firmware calls itself); on the generic profile what the router reports wins
function P:board()
  local cfg = self.cfg
  local rel = readf("/etc/openwrt_release") or ""
  local cpu = readf("/proc/cpuinfo") or ""
  local b = {
    model = trim(readf("/tmp/sysinfo/model")) or trim((readf("/proc/device-tree/model") or ""):gsub("%z", "")),
    board_name = trim(readf("/tmp/sysinfo/board_name")),
    openwrt = rel:match("DISTRIB_RELEASE='([^']*)'"),
    target = rel:match("DISTRIB_TARGET='([^']*)'"),
    firmware = rel:match("DISTRIB_DESCRIPTION='([^']*)'"),
    kernel = (readf("/proc/version") or ""):match("^Linux version (%S+)"),
    hostname = trim(readf("/proc/sys/kernel/hostname")),
    soc = trim(cpu:match("\nHardware%s*:%s*([^\n]+)") or cpu:match("system type%s*:%s*([^\n]+)") or cpu:match("model name%s*:%s*([^\n]+)")),
  }
  local pb = cfg.board or {}
  local vendor_profile = cfg.P and cfg.P.id ~= "generic"
  if vendor_profile then
    b.model, b.soc, b.firmware = pb.model or b.model, (pb.soc ~= "" and pb.soc) or b.soc, pb.fw or b.firmware
  else
    b.model = b.model or pb.model
    b.soc = b.soc or ((pb.soc ~= "" and pb.soc) or nil)
    b.firmware = b.firmware or (b.openwrt and ("OpenWrt " .. b.openwrt)) or pb.fw
  end
  b.vendor = pb.vendor
  return b
end

function P:sample()
  local tot, idle = M.cpu()
  local mt, ma = M.meminfo()
  return { cpu_total = tot > 0 and tot or nil, cpu_idle = tot > 0 and idle or nil,
           mem_total = mt > 0 and mt * 1024 or nil, mem_avail = mt > 0 and ma * 1024 or nil,
           load1 = tonumber(M.loadavg() or ""), uptime = M.uptime(), temp_c = M.temp() }
end

function P:storage(paths)
  local out = {}
  for _, p in ipairs(paths or {}) do
    local st = sys.statvfs(p)
    if st and (st.total or 0) > 0 then out[p] = st
    else
      local d = M.df(p)
      if d.total > 0 then out[p] = { total = d.total * 1024, used = d.used * 1024, free = d.free * 1024 } end
    end
  end
  return out
end

return M
