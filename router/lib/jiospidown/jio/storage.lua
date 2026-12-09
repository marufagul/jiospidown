-- jio/storage: USB NAS mounts (/mnt/sd*), Samba/Ksmbd shares, MiniDLNA status,
-- and whether jiospidown's history DB lives on USB storage instead of flash. Read-only.
local sys = require "jiospidown.sys"
local U = require "jiospidown.probes.putil"

local M = {}

function M.from(cands, cfg, uci_smb, smb_kind, uci_dlna, pids)
  local usb_mounts = {}
  for _, c in ipairs(cands or {}) do
    if (c.kind == "usb" or c.kind == "usb_fat") and c.path then
      usb_mounts[#usb_mounts + 1] = {
        path = c.path,
        fstype = c.fstype,
        total_bytes = c.total,
        free_bytes = c.free,
        at_boot = c.at_boot,
      }
    end
  end

  local smb_secs = U.uci(uci_smb or "")
  local has_pid = function(k, legacy)
    if type(pids) == "table" then return tostring(pids[k] or ""):match("%d+") ~= nil end
    return tostring(pids or ""):find(legacy, 1, true) ~= nil
  end
  local smb
  if #smb_secs > 0 then
    local shares = U.all(smb_secs, "share")
    local running = (smb_kind == "samba4" and has_pid("smbd", "smbd"))
                 or (smb_kind == "ksmbd" and has_pid("ksmbd", "ksmbd"))
    smb = { kind = smb_kind, shares = #shares, running = running }
  end

  local dl_secs = U.uci(uci_dlna or "")
  local dlna
  if #dl_secs > 0 then
    local d = U.find(dl_secs, "minidlna")
    if d then
      dlna = {
        enabled = d.o.enabled ~= "0",
        running = has_pid("minidlna", "minidlnad"),
        port = tonumber(d.o.port) or 8200,
        name = d.o.friendly_name or "DLNA Media",
        media_dirs = U.list(d.o.media_dir),
      }
    end
  end

  local data_dir = tostring((cfg and cfg.data_dir) or "")
  local db_on_usb = false
  for _, m in ipairs(usb_mounts) do
    if data_dir == m.path or data_dir:sub(1, #m.path + 1) == m.path .. "/" then db_on_usb = true; break end
  end

  if #usb_mounts == 0 and not smb and not dlna and not db_on_usb then return nil end
  return { usb_mounts = usb_mounts, smb = smb, dlna = dlna, db_on_usb = db_on_usb }
end

function M.read(ctx)
  local cfg = ctx.cfg or {}
  local cands = ctx.storage_cands
  if not cands and ctx.probes and ctx.probes.storage then
    local ok, res = pcall(ctx.probes.storage.candidates, ctx.probes.storage)
    cands = ok and res or {}
  end
  local uci_s4 = sys.uci_show("samba4")
  local uci_ks = (not uci_s4 or uci_s4 == "") and sys.uci_show("ksmbd") or ""
  local smb_kind = (uci_s4 and uci_s4 ~= "") and "samba4" or ((uci_ks and uci_ks ~= "") and "ksmbd" or nil)
  local uci_dlna = sys.uci_show("minidlna")
  local pids = { smbd = sys.sh("pidof smbd"), ksmbd = sys.sh("pidof ksmbd.mountd"), minidlna = sys.sh("pidof minidlnad") }
  return M.from(cands, cfg, smb_kind == "samba4" and uci_s4 or uci_ks, smb_kind, uci_dlna, pids)
end

return M
