-- probes/wifi_caps: detects bands (incl. 6 GHz), Wi-Fi 7 EHT320/MLO, 802.11s mesh, k/v/r & wpad variant.
local sys = require "jiospidown.sys"
local M = {}

function M.parse_iw_list(text)
  text = tostring(text or "")
  local bands, seen = {}, {}
  local function add_b(b) if not seen[b] then seen[b] = true; bands[#bands + 1] = b end end
  for mhz in text:gmatch("%*%s+(%d+)%s+MHz") do
    local n = tonumber(mhz)
    if n then
      if n >= 2400 and n < 2500 then add_b("2.4")
      elseif n >= 5925 and n < 7200 then add_b("6")
      elseif n >= 4900 and n < 5925 then add_b("5") end
    end
  end
  local max_std = "n"
  if text:find("EHT", 1, true) then max_std = "be"
  elseif text:find("HE Capabilities", 1, true) or text:find("HE Iftypes", 1, true) then max_std = "ax"
  elseif text:find("VHT Capabilities", 1, true) then max_std = "ac" end
  local max_w = 40
  if text:find("320 MHz", 1, true) then max_w = 320
  elseif text:find("160 MHz", 1, true) then max_w = 160
  elseif max_std == "ac" or max_std == "ax" then max_w = 80 end
  local mesh = text:find("mesh point", 1, true) ~= nil
  local ap_scan = text:find("AP mode scan", 1, true) ~= nil or text:find("AP_SCAN", 1, true) ~= nil
  local sae = text:find("SAE", 1, true) ~= nil
  return {
    bands = bands, band_6g = seen["6"] == true, max_std = max_std,
    max_width_mhz = max_w, mesh_11s = mesh, ap_scan = ap_scan, sae_wpa3 = sae,
    mlo = max_std == "be",
  }
end

function M.probe(ctx)
  local w = ctx.results and ctx.results.wifi
  if w and w.status == "unsupported" then
    return { status = "unsupported", confidence = 0, why = "no_radios", subcaps = {}, signals = {} }
  end
  local has_iw = sys.has_bin and sys.has_bin("iw") or false
  local out = has_iw and (sys.run_for and sys.run_for("iw list 2>/dev/null", 4) or "") or ""
  local caps = M.parse_iw_list(out)
  local ubus_h = sys.run_for and (sys.run_for("ubus -v list 'hostapd.*' 2>/dev/null", 2) or "") or ""
  caps.rrm_11k = ubus_h:find("rrm_nr_get_own", 1, true) ~= nil
  caps.wnm_11v = ubus_h:find("bss_transition_request", 1, true) ~= nil
  caps.ft_11r = (sys.uci_show and (sys.uci_show("wireless") or ""):find("ieee80211r='1'", 1, true) ~= nil) or false
  return {
    status = has_iw and "native" or "degraded",
    src = has_iw and "iw+hostapd" or "uci",
    provider = "wifi_caps",
    signals = {
      { key = "iw_list", source = "iw", weight = 0.6, present = out ~= "" },
      { key = "hostapd_methods", source = "ubus", weight = 0.4, present = ubus_h ~= "" },
    },
    subcaps = caps,
  }
end

return M
