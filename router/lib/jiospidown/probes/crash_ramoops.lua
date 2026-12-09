-- probes/crash_ramoops: kernel crashes kept across a reboot by pstore/ramoops, on any OpenWrt
-- target (ARM64, ARM32, MIPS, x86 oops formats), and the generic kernel-log filter for the black
-- box. Vendor profiles may keep crash_pstore + their vendor hooks; this is the generic crash_p of
-- plan section 4 (reboots, last_crash, klog). MT7986A has a ramoops reservation in 25.12
-- (patches-6.12/194-dts-mt7968a-add-ramoops.patch), so /sys/fs/pstore should hold the dump there.
--
--   detect(ctx) -> score, reason   70 records present, 60 pstore mounted and empty, 0 no pstore
--   new(ctx) -> crash_p
--     crash_p:records() -> { { name, path, ts, kind, text } }   dmesg-ramoops-N first, newest first
--     crash_p:last_crash() -> { text, module, fn, reason, kind, arch, ts, raw_path } | nil
--        text: the few lines that say what happened; kind "panic" | "oops" | "bug" | "watchdog"
--     crash_p:reboots(since) -> { { ts, kind = "crash", text } }    pstore records newer than since
--        (power cuts and clean reboots are told apart by the heartbeat in analytics/reboots.lua)
--     crash_p:dump() -> raw text of the newest dmesg record, or nil (archived by analytics/blackbox.lua)
--     crash_p:klog(msg) -> keep, disconnect, mac     for one /dev/kmsg record
--   pure (tests): parse_crash(text) klog_class(msg, quirks) mounted(proc_mounts_text)
local sys = require "jiospidown.sys"

local M = { DOMAIN = "crash", SRC = "ramoops", DIR = "/sys/fs/pstore",
            NAMES = { "dmesg-ramoops-0", "dmesg-ramoops-1", "dmesg-ramoops-2", "dmesg-ramoops-3",
                      "console-ramoops-0", "pmsg-ramoops-0" } }

local PC = {
  { "arm64",  "pc : ([%w_%.]+)%+0x%x+/0x%x+ %[([%w_]+)%]", "pc : ([%w_%.]+)%+0x%x+/0x%x+" },
  { "arm",    "PC is at ([%w_%.]+)%+0x%x+/0x%x+ %[([%w_]+)%]", "PC is at ([%w_%.]+)%+0x%x+/0x%x+" },
  { "mips",   "epc%s*:%s*%x+%s+([%w_%.]+)%+0x%x+/0x%x+ %[([%w_]+)%]", "epc%s*:%s*%x+%s+([%w_%.]+)%+0x%x+/0x%x+" },
  { "x86",    "RIP: %x+:([%w_%.]+)%+0x%x+/0x%x+ %[([%w_]+)%]", "RIP: %x+:([%w_%.]+)%+0x%x+/0x%x+" },
}

function M.parse_crash(d)
  if type(d) ~= "string" or d == "" then return nil end
  local reason = d:match("Kernel panic %- not syncing: ([^\n]+)")
  local unable = d:match("(Unable to handle kernel [^\n]-) at virtual address") or d:match("(BUG: unable to handle [^\n]+)")
  local bug = d:match("(BUG: [^\n]+)") or d:match("(kernel BUG at [^\n]+)")
  local wd = d:match("(Watchdog detected hard LOCKUP[^\n]*)") or d:match("(watchdog: BUG: soft lockup[^\n]*)") or d:match("(hung_task[^\n]*)")
  local internal = d:match("(Internal error: [^\n]+)")
  local header = d:match("^(%a+)#%d+ Part%d+")
  if not (reason or unable or bug or wd or internal or header == "Panic" or header == "Oops") then return nil end
  local fn, mod, arch
  for _, p in ipairs(PC) do
    fn, mod = d:match(p[2])
    if not fn then fn = d:match(p[3]) end
    if fn then arch = p[1]; break end
  end
  local kind = wd and "watchdog" or (header == "Panic" or reason) and "panic" or (unable or internal or header == "Oops") and "oops" or "bug"
  local lines = {}
  for _, l in ipairs({ unable, internal, bug ~= unable and bug or nil, wd, reason and ("Kernel panic: " .. reason) or nil }) do
    if l then lines[#lines + 1] = (l:gsub("%s+$", "")) end
  end
  if fn then lines[#lines + 1] = "in " .. fn .. (mod and (" [" .. mod .. "]") or "") end
  return { kind = kind, reason = reason, fn = fn, module = mod, arch = arch, text = table.concat(lines, "\n") }
end

function M.mounted(mounts)
  return (mounts or ""):find("%s/sys/fs/pstore%s+pstore%s") ~= nil
end

-- generic kernel-line filter. keep: the line belongs in the black box; disconnect: a station left
local KEEP = { "Oops", "[Pp]anic", "Internal error", "Unable to handle", "BUG:", "WARNING:", "Call trace", "watchdog",
               "hung_task", "Out of memory", "oom%-kill", "UBIFS error", "ubi%d+ error", "mt79%d%d", "mt76", "mt7915",
               "mt7996", "firmware", "[Tt]imeout", "Link is [Dd]own", "link down", "deauth", "disassoc", "beacon loss",
               "hardware restart", "mtk_ppe", "mtk_wed", "mtk_soc_eth" }
function M.klog_class(msg, quirks)
  if type(msg) ~= "string" then return false, false end
  local text = msg:match("^[^;]*;(.*)$") or msg
  for _, p in ipairs(quirks and quirks.klog_drop or {}) do if text:find(p) then return false, false end end
  local keep = false
  for _, p in ipairs(KEEP) do if text:find(p) then keep = true; break end end
  if not keep then for _, p in ipairs(quirks and quirks.klog_keep or {}) do if text:find(p) then keep = true; break end end end
  local mac = text:match("(%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)")
  local disconnect = mac ~= nil and (text:find("[Dd]isassoc") or text:find("[Dd]e[Aa]uth") or text:find("left") or text:find("removed")) ~= nil
  return keep or disconnect, disconnect, disconnect and mac:lower() or nil
end

function M.detect()
  local any = false
  for _, n in ipairs(M.NAMES) do if sys.exists(M.DIR .. "/" .. n) then any = true; break end end
  if any then return 70, "pstore records present" end
  if M.mounted(sys.readf("/proc/mounts")) then return 60, "pstore mounted, no crash kept" end
  return 0, "no pstore (no ramoops area on this router)"
end

function M.new(ctx)
  local quirks = ctx and ctx.cfg and ctx.cfg.quirks or nil
  local o = {}
  function o:records()
    local out = {}
    for _, n in ipairs(M.NAMES) do
      local p = M.DIR .. "/" .. n
      local d = sys.readf(p)
      if d and d ~= "" then
        local st = sys.stat(p)
        out[#out + 1] = { name = n, path = p, ts = st and st.mtime or nil, kind = n:match("^(%a+)%-"), text = d }
      end
    end
    table.sort(out, function(a, b)
      if (a.kind == "dmesg") ~= (b.kind == "dmesg") then return a.kind == "dmesg" end
      if (a.ts or 0) ~= (b.ts or 0) then return (a.ts or 0) > (b.ts or 0) end
      return a.name < b.name
    end)
    return out
  end
  function o:last_crash()
    for _, r in ipairs(self:records()) do
      if r.kind == "dmesg" then
        local c = M.parse_crash(r.text)
        if c then c.ts = r.ts; c.raw_path = r.path; return c end
      end
    end
    return nil
  end
  function o:reboots(since)
    local out = {}
    for _, r in ipairs(self:records()) do
      if r.kind == "dmesg" and (not since or (r.ts or 0) >= since) then
        local c = M.parse_crash(r.text)
        if c then out[#out + 1] = { ts = r.ts, kind = "crash", text = c.text } end
      end
    end
    return out
  end
  function o:dump()
    for _, r in ipairs(self:records()) do if r.kind == "dmesg" then return r.text end end
    return nil
  end
  function o:klog(msg) return M.klog_class(msg, quirks) end
  return o
end

return M
