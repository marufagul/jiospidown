-- analytics/blackbox: the last ~30 cycles of every Wi-Fi device (signal, idle time, traffic)
-- and the Wi-Fi driver's kernel messages (who disconnected and why). Kept in RAM and written to
-- <data>/blackbox.json right after a disconnect (at most every 10 s), otherwise every 5 min, so
-- it survives a crash without steady flash writes. After a crash, archive() copies the kernel
-- dump and the black box to <data>/crashes/ and summary() says what the Wi-Fi was doing. After
-- a reboot with no new dump (a hang the watchdog reset leaves none), keep_prev() keeps the last
-- file as <data>/blackbox-prev.json before the first write after boot replaces it.
-- Public:
--   init(L)
--   BB                      { snaps, klog, last, dirty, kfd }
--   keep(msg)               kernel line worth keeping (profile quirks klog_keep / klog_drop)
--   kmsg()                  read new kernel lines (non-blocking)
--   push(t, snap)           add one cycle; writes the file when due
--   summary(bb)             " Just before: ..." or nil
--   archive(crash_ts, boot) copy a new crash dump (newest 10 kept); returns summary or "" or nil
--   keep_prev(boot)         the file from before this boot -> <data>/blackbox-prev.json; returns it or nil
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local CP = require "jiospidown.probes.crash_pstore"
local json = sys.json
local now, readf, writef = sys.now, sys.readf, sys.writef
local ring = U.ring

local M = {}
local L, cfg, P, DATA, CRASHD
function M.init(L_) L, cfg, P = L_, L_.cfg, L_.P; DATA = cfg.data_dir; CRASHD = DATA .. "/crashes" end

local BB_EVERY, BB_MIN = 300, 10
-- kernel lines worth keeping, and whether one says a station left: the crash probe's klog()
-- (crash_pstore: any of the profile's keep words, none of its drop words; crash_ramoops adds
-- the generic driver/panic lines)
local function klog(msg)
  local p = L.probes and L.probes.crash
  if p and p.klog then local keep, disc = p:klog(msg); return keep, disc end
  local keep = CP.klog_keep(cfg.quirks, msg)
  return keep, keep and (msg:find("Disassoc") or msg:find("DeAuth") or msg:find("Keep alive")) ~= nil
end
local function klog_keep(msg) return (klog(msg)) end
local BB = { snaps = {}, klog = {}, last = 0, dirty = false }
local function bb_kmsg()
  if BB.kfd == nil then
    local fd = sys.kmsg()
    if not fd then BB.kfd = false; return end
    BB.kfd = fd
  end
  if not BB.kfd then return end
  for _ = 1, 300 do
    local rec = BB.kfd:read(4096)
    if not rec or rec == "" then break end
    local msg = rec:match(";([^\n]*)") or rec
    local keep, disc = klog(msg)
    if keep then
      ring(BB.klog, { math.floor(now()), msg:sub(1, 200) }, 80)
      if disc then BB.dirty = true end
    end
  end
end
local function bb_push(t, snap)
  pcall(bb_kmsg)
  ring(BB.snaps, { math.floor(t), snap }, 30)
  local since = t - BB.last
  -- after a disconnect: always (the reason the file exists); the periodic flush stretches over budget
  if (BB.dirty and since >= BB_MIN) or since >= require("jiospidown.store").every(BB_EVERY) then
    BB.dirty = false; BB.last = t
    writef(DATA .. "/blackbox.json", json.stringify({ saved = math.floor(t), snaps = BB.snaps, klog = BB.klog }))
  end
end
local function bb_summary(bb)
  if type(bb) ~= "table" or type(bb.snaps) ~= "table" or #bb.snaps == 0 then return nil end
  local function nm(mac) return L.names[mac] or mac end
  local parts, gone = {}, {}
  local cut = (bb.saved or 0) - 60
  for _, k in ipairs(bb.klog or {}) do
    local mac = k[1] >= cut and L.vcall("disconnect_mac", k[2])   -- kernel line naming who disconnected (driver-specific)
    if mac and not gone[mac:lower()] then gone[mac:lower()] = true; parts[#parts + 1] = nm(mac:lower()) .. " disconnected" end
  end
  local last, before = bb.snaps[#bb.snaps], bb.snaps[#bb.snaps - 1]
  if before then
    local now_ = {}
    for _, x in ipairs(last[2]) do now_[x[1]] = true end
    for _, x in ipairs(before[2]) do if not now_[x[1]] and not gone[x[1]] then gone[x[1]] = true; parts[#parts + 1] = nm(x[1]) .. " left" end end
  end
  local worst
  for _, x in ipairs(last[2]) do if (x[4] or 0) >= 3000 or (x[3] ~= 0 and x[3] <= -80) then if not worst or (x[4] or 0) > (worst[4] or 0) then worst = x end end end
  if worst and not gone[worst[1]] then parts[#parts + 1] = string.format("%s at %d dBm, quiet for %.0f s", nm(worst[1]), worst[3], (worst[4] or 0) / 1000) end
  if #parts == 0 then return nil end
  return " Just before: " .. table.concat(parts, "; ") .. "."
end
local function crash_archive(crash_ts, boot)
  local p = L.probes and L.probes.crash
  local d
  if p and p.dump then d = p:dump() else d = CP.dump() end
  if not d then return nil end
  local sig = CP.signature(d)
  if sig == P.crash_sig then return nil end
  P.crash_sig = sig
  sys.exec("mkdir -p " .. CRASHD)
  local tag = sys.date("%Y%m%d-%H%M%S", crash_ts or boot)
  writef(CRASHD .. "/" .. tag .. "-kernel.txt", d)
  local bbraw = readf(DATA .. "/blackbox.json")
  local bb = bbraw and json.parse(bbraw)
  local summary
  if type(bb) == "table" and (bb.saved or 0) < boot then
    writef(CRASHD .. "/" .. tag .. "-blackbox.json", bbraw); summary = bb_summary(bb)
  end
  local files = {}
  for _, f in ipairs(sys.ls(CRASHD)) do f = f:match("^(%d+%-%d+)%-kernel%.txt$"); if f then files[#files + 1] = f end end
  table.sort(files)
  for i = 1, #files - 10 do sys.remove(CRASHD .. "/" .. files[i] .. "-kernel.txt"); sys.remove(CRASHD .. "/" .. files[i] .. "-blackbox.json") end
  return summary or ""
end
-- at startup, before the first push: the black box written before this boot
local function keep_prev(boot)
  local raw = readf(DATA .. "/blackbox.json")
  local bb = raw and json.parse(raw)
  if type(bb) ~= "table" or not tonumber(bb.saved) or bb.saved >= boot then return nil end
  writef(DATA .. "/blackbox-prev.json", raw)
  return bb
end
M.BB, M.keep, M.kmsg, M.push, M.summary, M.archive = BB, klog_keep, bb_kmsg, bb_push, bb_summary, crash_archive
M.keep_prev = keep_prev

return M
