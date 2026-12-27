-- probes/wifi_iwinfo: universal iwinfo fallback probe + capability-graph radio detection.
-- Handles drivers where hostapd ubus is absent (e.g. brcmfmac, older OpenWrt, USB adapters).
local sys = require "jiospidown.sys"
local putil = require "jiospidown.probes.putil"

local M = { DOMAIN = "wifi", SRC = "iwinfo", RETRIES = false }

function M.parse_iwinfo_list(text)
  local radios = {}
  local cur
  for line in (text or ""):gmatch("[^\r\n]+") do
    local ifn = line:match("^([%w%-%.]+)%s+ESSID:")
    if ifn then
      cur = { id = ifn, ssid = line:match('ESSID:%s*"([^"]*)"'), band = nil, channel = nil, freq_mhz = nil }
      radios[#radios + 1] = cur
    elseif cur then
      local ch = tonumber(line:match("Channel:%s*(%d+)"))
      local ghz = tonumber(line:match("%(([%d%.]+)%s*GHz%)"))
      if ch then cur.channel = ch end
      if ghz then
        local mhz = math.floor(ghz * 1000 + 0.5)
        cur.freq_mhz = mhz
        cur.band = putil.band(mhz)
      end
      local txp = tonumber(line:match("Tx%-Power:%s*(%d+)"))
      if txp then cur.txpower_dbm = txp end
    end
  end
  return radios
end

function M.detect()
  if not (sys.has_bin and sys.has_bin("iwinfo")) then return 0, "iwinfo_missing" end
  local out = sys.run_for and sys.run_for("iwinfo 2>/dev/null", 3) or ""
  local rads = M.parse_iwinfo_list(out)
  if #rads == 0 then return 0, "no_radios" end
  return 15, "iwinfo"
end

function M.new()
  return {
    radios = function()
      local out = sys.run_for and sys.run_for("iwinfo 2>/dev/null", 3) or ""
      return M.parse_iwinfo_list(out)
    end,
    stations = function() return {} end,
    station = function() return nil end,
    kick = function() return false end,
  }
end

-- Capability graph entrypoint (distinguishes unsupported zero-Wi-Fi routers cleanly!)
function M.probe()
  local phys = sys.ls and sys.ls("/sys/class/ieee80211") or {}
  local has_wl = sys.has_bin and sys.has_bin("wl") or false
  if #phys == 0 and not has_wl then
    return {
      status = "unsupported", confidence = 0, src = nil, provider = "wifi_iwinfo",
      why = "no_radios", why_text = "No wireless radios detected on this router.",
      signals = { { key = "phy_present", source = "sysfs", weight = 1.0, present = false, hard_req = true } },
      subcaps = { radios_count = 0, bands = {}, drivers = {} },
    }
  end
  local has_hostapd = sys.run_for and ((sys.run_for("ubus list hostapd.* 2>/dev/null", 2) or "") ~= "") or false
  local has_iw = sys.has_bin and sys.has_bin("iw") or false
  local has_iwinfo = sys.has_bin and sys.has_bin("iwinfo") or false
  local drivers = {}
  local seen = {}
  for _, phy in ipairs(phys) do
    local ue = sys.readf("/sys/class/ieee80211/" .. phy .. "/device/uevent") or ""
    local drv = ue:match("DRIVER=([^\r\n]+)")
    if drv and not seen[drv] then seen[drv] = true; drivers[#drivers + 1] = drv end
  end
  local status = has_hostapd and "native" or ((has_iw or has_iwinfo or has_wl) and "fallback" or "missing")
  local src = has_hostapd and "hostapd+iw" or (has_iw and "iw" or (has_iwinfo and "iwinfo" or (has_wl and "wl" or nil)))
  return {
    status = status, src = src, provider = has_hostapd and "wifi_hostapd" or (has_iw and "wifi_iw" or "wifi_iwinfo"),
    why = status == "missing" and "wifi_tools_missing" or nil,
    signals = {
      { key = "phy_present", source = "sysfs", weight = 0.4, present = #phys > 0 or has_wl, hard_req = true },
      { key = "hostapd_ubus", source = "ubus", weight = 0.35, present = has_hostapd },
      { key = "iw_or_iwinfo", source = "path", weight = 0.25, present = has_iw or has_iwinfo or has_wl },
    },
    subcaps = { radios_count = #phys, drivers = drivers, kick = has_hostapd, retries = has_hostapd or has_iw },
  }
end

return M
