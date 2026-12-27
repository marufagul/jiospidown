-- probes/modem_probe: detects cellular/USB tethering modems (MM/QMI/MBIM/NCM/RNDIS) & passive Starlink route.
local sys = require "jiospidown.sys"
local M = {}

function M.probe()
  local ifs = sys.ls and sys.ls("/sys/class/net") or {}
  local has_usb = false
  for _, n in ipairs(ifs) do
    if n:match("^usb%d+$") or n:match("^wwan%d+$") or n:match("^enx") then has_usb = true; break end
  end
  local mm = sys.has_bin and sys.has_bin("mmcli") or false
  local qmi = sys.has_bin and sys.has_bin("uqmi") or false
  local mbim = sys.has_bin and sys.has_bin("umbim") or false
  local proto = mm and "modemmanager" or (mbim and "mbim" or (qmi and "qmi" or (has_usb and "ncm_rndis" or "none")))
  local routes = sys.run_for and (sys.run_for("ip -4 route show 2>/dev/null", 1) or "") or ""
  local starlink = routes:find("192.168.100.1", 1, true) ~= nil
  if not has_usb and not mm and not qmi and not mbim and not starlink then
    return { status = "unsupported", confidence = 0, why = "no_modem_or_tether", subcaps = { proto = "none" }, signals = {} }
  end
  return {
    status = (has_usb or mm) and "native" or "degraded",
    src = proto,
    provider = "modem_probe",
    signals = {
      { key = "usb_net", source = "sysfs", weight = 0.6, present = has_usb },
      { key = "modem_cli", source = "path", weight = 0.4, present = mm or qmi or mbim },
    },
    subcaps = { proto = proto, usb_net = has_usb, starlink_route = starlink },
  }
end

return M
