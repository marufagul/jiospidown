-- probes/crash_pstore: the last kernel crash, as kept by pstore/ramoops across a reboot, plus
-- the restart history (vendor hook `reboots`) and which kernel lines are worth keeping.
-- Probe interface (plan section 4):
--   crash_p:reboots(since) -> { { ts, kind, text } }   kind: crash | power | reboot | restart
--                             (from the profile's vendor reboot log; {} without one. The
--                             boot-time gap check for other firmware is in analytics/reboots.lua)
--   crash_p:last_crash()   -> { text, module, fn, raw_path } | nil
--   crash_p:dump()         -> the raw dump text, or nil (archived by analytics/blackbox.lua)
--   crash_p:klog(msg)      -> keep, disconnect   (booleans: keep the kernel line in the black
--                             box; it says a station left)
-- Plain functions:
--   dump()             -> the raw dump text, or nil
--   last_crash(text)   -> { fn = function, module = kernel module or nil } for a panic / oops, else nil
--   signature(text)    -> a string that changes when a new crash replaces the old one
--   klog_keep(quirks, msg) -> any of quirks.klog_keep and none of quirks.klog_drop
local sys = require "jiospidown.sys"

local M = { DOMAIN = "crash", SRC = "pstore", PATH = "/sys/fs/pstore/dmesg-ramoops-0" }

function M.dump() return sys.readf(M.PATH) end

function M.last_crash(d)
  if not d or not d:find("Kernel panic") and not d:find("Internal error") then return nil end
  local fn, mod = d:match("pc : ([%w_%.]+)%+0x%x+/0x%x+ %[([%w_]+)%]")
  fn = fn or d:match("pc : ([%w_%.]+)")
  return { fn = fn, module = mod }
end

function M.signature(d)
  return (d:match("(%[%s*[%d%.]+%] Unable to handle[^\n]*)") or d:match("(%[%s*[%d%.]+%] Kernel panic[^\n]*)") or "") .. #d
end

function M.klog_keep(q, msg)
  local keep = false
  for _, w in ipairs(q.klog_keep or {}) do if msg:find(w, 1, true) then keep = true; break end end
  if not keep then return false end
  for _, w in ipairs(q.klog_drop or {}) do if msg:find(w, 1, true) then return false end end
  return true
end

------------------------------------------------------------------ probe interface
local P = {}
P.__index = P

function M.detect()
  if sys.readf(M.PATH) then return 10, "crash_kept" end
  if sys.stat("/sys/fs/pstore") then return 8, "pstore" end
  if (sys.readf("/proc/filesystems") or ""):find("pstore", 1, true) then return 5, "pstore_not_mounted" end
  return 0, "no_pstore"
end

function M.new(ctx) return setmetatable({ cfg = ctx.cfg, vcall = ctx.vcall or function() end }, P) end

function P:reboots(since)
  local out = {}
  for _, e in ipairs(self.vcall("reboots") or {}) do   -- vendor form: { ts, { kind, text } }
    if not since or e[1] > since then out[#out + 1] = { ts = e[1], kind = e[2][1], text = e[2][2] } end
  end
  return out
end

function P:last_crash()
  local d = M.dump()
  local c = M.last_crash(d)
  if not c then return nil end
  return { text = d, module = c.module, fn = c.fn, raw_path = M.PATH }
end

function P:dump() return M.dump() end

function P:klog(msg)
  local keep = M.klog_keep(self.cfg.quirks or {}, msg)
  local disc = (msg:find("Disassoc") or msg:find("DeAuth") or msg:find("Keep alive")) ~= nil
  return keep, keep and disc
end

return M
