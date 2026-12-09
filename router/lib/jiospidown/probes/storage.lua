-- probes/storage: where jiospidown could keep its data (plan sections 9, 16.5). Candidates come from
-- /proc/mounts, sizes from statvfs, "mounts at boot" from /etc/config/fstab (block-mount).
--
--   detect(ctx) -> score, reason   50 whenever /proc/mounts is readable
--   new(ctx) -> storage_p
--     storage_p:candidates() -> { { path, device, fstype, kind, persistent, rw, total, used, free, at_boot,
--                                    suggest, rank, note } }   sorted best first (rank 1 = best)
--       kind: "ram" | "flash_nand" | "flash_nor" | "emmc" (internal eMMC/SD/disk root) | "extroot" | "usb" |
--             "usb_fat" | "vendor"
--       persistent: survives a reboot; at_boot: true/false from fstab (nil = unknown; true for internal
--       flash and RAM); suggest: the data directory jiospidown would use there; sizes in bytes;
--       note: "wiped_on_reboot" | "nor_wear" | "fat_unsafe" | "not_at_boot" | "low_space" | nil
--     storage_p:write_test(dir) -> true | nil, reason    create, rename, delete a small file in dir
--   Read-only and pseudo file systems (squashfs, proc, sysfs, ...) are never offered. Profiles may add
--   vendor areas with `storage = { { path = "...", note = "..." } }` (kind "vendor").
--   pure (tests): parse_mounts(text) classify(mount, fstab_info) at_boot(mount, fstab_secs) rank(c)
local sys = require "jiospidown.sys"
local U = require "jiospidown.probes.putil"

local M = { DOMAIN = "storage", SRC = "mounts", MIN_FLASH_FREE = 30 * 1024 * 1024 }

local PSEUDO = { proc = 1, sysfs = 1, devpts = 1, devtmpfs = 1, cgroup = 1, cgroup2 = 1, debugfs = 1, tracefs = 1, bpf = 1,
                 pstore = 1, securityfs = 1, configfs = 1, mqueue = 1, fusectl = 1, hugetlbfs = 1, autofs = 1, binfmt_misc = 1,
                 squashfs = 1, rootfs = 1, overlay = 1, nsfs = 1, efivarfs = 1, selinuxfs = 1, ramfs = 0, tmpfs = 0 }
local GOOD = { ext4 = 1, ext3 = 1, ext2 = 1, f2fs = 1, btrfs = 1, xfs = 1 }
local FAT = { vfat = 1, exfat = 1, ntfs = 1, ntfs3 = 1, fuseblk = 1, msdos = 1 }

local function unescape(s) return (s:gsub("\\(%d%d%d)", function(o) return string.char(tonumber(o, 8)) end)) end

function M.parse_mounts(text)
  local out = {}
  for line in (text or ""):gmatch("[^\n]+") do
    local dev, path, fs, opts = line:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)")
    if dev then
      local o = {}
      for k in opts:gmatch("[^,]+") do o[k:match("^([^=]+)")] = k:match("=(.*)$") or true end
      out[#out + 1] = { device = unescape(dev), path = unescape(path), fstype = fs, opts = o, rw = o.rw == true and not o.ro }
    end
  end
  return out
end

-- fstab: { mounts = { { target, uuid, device, enabled } }, anon = bool (anon_mount), auto = bool }
local function fstab_info(secs)
  local g = U.find(secs, "global")
  local m = {}
  for _, s in ipairs(U.all(secs, "mount")) do
    m[#m + 1] = { target = s.o.target, uuid = s.o.uuid, device = s.o.device, label = s.o.label, enabled = s.o.enabled ~= "0" }
  end
  return { mounts = m, anon = g and g.o.anon_mount == "1" or false, present = #secs > 0 }
end
M.fstab_info = fstab_info

-- will this mount come back after a reboot? true/false; nil when there is no fstab to tell
function M.at_boot(mt, fi)
  if not fi or not fi.present then return nil end
  for _, f in ipairs(fi.mounts) do
    if f.target == mt.path or (f.device and f.device == mt.device) then return f.enabled end
  end
  if fi.anon and mt.path:match("^/mnt/") then return true end
  return false
end

local function blockdev(d) return d:match("^/dev/(sd%a+)") or d:match("^/dev/(mmcblk%d+)") or d:match("^/dev/(nvme%d+n%d+)") end

-- kind of a mount, or nil when it is not a place for data
function M.classify(mt, fi)
  local fs, d = mt.fstype, mt.device
  if PSEUDO[fs] == 1 or not mt.rw then return nil end
  if fs == "tmpfs" or fs == "ramfs" then
    if mt.path == "/tmp" then return "ram" end
    return nil
  end
  if mt.path == "/overlay" or mt.path == "/" then
    if fs == "ubifs" then return "flash_nand" end
    if fs == "jffs2" then return "flash_nor" end
    local bd = blockdev(d)
    if bd and bd:match("^sd") then return "extroot" end
    for _, f in ipairs(fi and fi.mounts or {}) do if f.target == "/overlay" and f.enabled then return "extroot" end end
    if GOOD[fs] then return "emmc" end   -- eMMC, SD card or disk holding the root file system
    return nil
  end
  if mt.path:match("^/rom") or mt.path:match("^/boot") or mt.path:match("^/sys") or mt.path:match("^/proc") or mt.path:match("^/dev") then return nil end
  if not blockdev(d) and fs ~= "fuseblk" then return nil end
  if GOOD[fs] then return "usb" end
  if FAT[fs] then return "usb_fat" end
  return nil
end

local BASE_RANK = { usb = 1, usb_fat = 2, vendor = 3, flash_nand = 3, emmc = 3, extroot = 3, flash_nor = 5, ram = 6 }

function M.rank(c)
  local r = BASE_RANK[c.kind] or 9
  if (c.kind == "flash_nand" or c.kind == "emmc" or c.kind == "extroot") and c.free and c.free < M.MIN_FLASH_FREE then r = 5 end
  if (c.kind == "usb" or c.kind == "usb_fat") and c.at_boot == false then r = r + 3 end
  return r
end

-- mounts: parse_mounts(); fi: fstab_info(); sizes: path -> statvfs; vendor: profile list
function M.build(mounts, fi, sizes, vendor)
  local out, seen = {}, {}
  for _, mt in ipairs(mounts or {}) do
    local kind = M.classify(mt, fi)
    if kind and not seen[mt.device .. "\0" .. kind] then
      seen[mt.device .. "\0" .. kind] = true
      local sz = sizes and sizes[mt.path] or {}
      local internal = kind == "flash_nand" or kind == "flash_nor" or kind == "emmc" or kind == "extroot"
      local c = { path = mt.path, device = mt.device, fstype = mt.fstype, kind = kind, rw = mt.rw,
                  persistent = kind ~= "ram", total = sz.total, used = sz.used, free = sz.free }
      if kind == "ram" or internal then c.at_boot = true else c.at_boot = M.at_boot(mt, fi) end
      c.suggest = kind == "ram" and "/tmp/jiospidown" or internal and "/srv/jiospidown" or (mt.path:gsub("/+$", "") .. "/jiospidown")
      if kind == "ram" then c.note = "wiped_on_reboot"
      elseif kind == "flash_nor" then c.note = "nor_wear"
      elseif kind == "usb_fat" then c.note = "fat_unsafe" end
      if (kind == "usb" or kind == "usb_fat") and c.at_boot == false then c.note = "not_at_boot" end
      if internal and c.free and c.free < M.MIN_FLASH_FREE then c.note = "low_space" end
      out[#out + 1] = c
    end
  end
  for _, v in ipairs(vendor or {}) do
    if type(v) == "table" and v.path then
      local sz = sizes and sizes[v.path] or {}
      out[#out + 1] = { path = v.path, kind = "vendor", persistent = true, rw = true, at_boot = true, total = sz.total,
                        used = sz.used, free = sz.free, suggest = v.path:gsub("/+$", "") .. "/jiospidown", note = v.note }
    end
  end
  for _, c in ipairs(out) do c.rank = M.rank(c) end
  table.sort(out, function(a, b)
    if a.rank ~= b.rank then return a.rank < b.rank end
    if (a.free or 0) ~= (b.free or 0) then return (a.free or 0) > (b.free or 0) end
    return a.path < b.path
  end)
  return out
end

function M.detect()
  if sys.readf("/proc/mounts") then return 50, "/proc/mounts" end
  return 0, "/proc/mounts unreadable"
end

function M.new(ctx)
  local cfg = ctx and ctx.cfg or {}
  local vendor = cfg.P and cfg.P.storage or nil
  local o = {}
  function o:candidates()
    local mounts = M.parse_mounts(sys.readf("/proc/mounts"))
    if #mounts == 0 then return nil, "/proc/mounts unreadable" end
    local fi = fstab_info(U.uci(sys.uci_show("fstab")))
    local sizes = {}
    for _, mt in ipairs(mounts) do
      if M.classify(mt, fi) then sizes[mt.path] = sys.statvfs(mt.path) end
    end
    for _, v in ipairs(vendor or {}) do if v.path then sizes[v.path] = sys.statvfs(v.path) end end
    return M.build(mounts, fi, sizes, vendor)
  end
  function o:write_test(dir)
    if type(dir) ~= "string" or dir == "" then return nil, "no directory" end
    local a, b = dir .. "/.jiospidown-write-test", dir .. "/.jiospidown-write-test2"
    if not sys.writef(a, "ok\n") then return nil, "cannot create a file" end
    if not sys.rename(a, b) then sys.remove(a); return nil, "cannot rename a file" end
    if not sys.remove(b) then return nil, "cannot delete a file" end
    return true
  end
  return o
end

return M
