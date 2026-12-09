-- probes/wifi_wl: Broadcom `wl` radio & station probe for Asuswrt-Merlin, FreshTomato, and DD-WRT
-- routers that use Broadcom proprietary drivers without nl80211 (`iw`) or OpenWrt `iwinfo`.
local sys = require "jiospidown.sys"
local U = require "jiospidown.probes.putil"
local sh = sys.sh

local M = { DOMAIN = "wifi", SRC = "wl", RETRIES = true }

local function trim(s) s = s and s:match("^%s*(.-)%s*$"); return s ~= "" and s or nil end

function M.parse_status(ifn, text)
  if not text or text == "" then return nil end
  local ssid = trim(text:match('SSID:%s*"([^"]*)"'))
  local bssid = U.mac(text:match("BSSID:%s*([%x:]+)"))
  local chspec = text:match("Chanspec:%s*([^\n]+)") or ""
  local band_str, ch, bw = chspec:match("^([%d%.]+)GHz%s+channel%s+(%d+)%s+(%d+)MHz")
  if not ch then
    ch = text:match("Channel:%s*(%d+)") or text:match("channel%s+(%d+)")
    bw = chspec:match("(%d+)MHz") or text:match("/(%d+)")
  end
  ch = tonumber(ch); bw = tonumber(bw)
  if not ch and not bssid then return nil end
  local band = band_str == "5" and "5" or band_str == "2.4" and "2.4" or (ch and ch > 14 and "5" or "2.4")
  local freq = band == "5" and (5000 + (ch or 36) * 5) or (2407 + (ch or 1) * 5)
  local noise = tonumber(text:match("noise:%s*(%-?%d+)"))
  return { ifname = ifn, ssid = ssid, bssid = bssid, band = band, channel = ch,
           freq_mhz = ch and freq or nil, width_mhz = bw or 20, noise_dbm = noise }
end

function M.parse_sta_info(text)
  if not text or text == "" then return nil end
  local sig = tonumber(text:match("smoothed rssi:%s*(%-?%d+)") or text:match("rssi:%s*(%-?%d+)") or text:match("RSSI:%s*(%-?%d+)"))
  local tx_mbps = tonumber(text:match("rate of last tx pkt:%s*([%d%.]+)%s*Mbps") or text:match("tx rate:%s*([%d%.]+)"))
  local rx_mbps = tonumber(text:match("rate of last rx pkt:%s*([%d%.]+)%s*Mbps") or text:match("rx rate:%s*([%d%.]+)"))
  local conn = tonumber(text:match("in network%s+(%d+)%s*sec") or text:match("connected:%s*(%d+)"))
  local idle = tonumber(text:match("idle%s+(%d+)%s*sec"))
  local rxb = tonumber(text:match("rx data bytes:%s*(%d+)"))
  local txb = tonumber(text:match("tx data bytes:%s*(%d+)"))
  local txp = tonumber(text:match("tx total pkts:%s*(%d+)"))
  local txr = tonumber(text:match("tx pkts retries:%s*(%d+)"))
  local txf = tonumber(text:match("tx failures:%s*(%d+)"))
  local std = (text:find("HE", 1, true) and "ax") or (text:find("VHT", 1, true) and "ac") or (text:find("HT", 1, true) and "n") or nil
  local nss = tonumber(text:match("NSS%s*(%d+)") or text:match("(%d+)x%d+"))
  return {
    signal = sig,
    rx_rate = rx_mbps and math.floor(rx_mbps * 1e6 + 0.5) or nil,
    tx_rate = tx_mbps and math.floor(tx_mbps * 1e6 + 0.5) or nil,
    connected_s = conn,
    inactive_ms = idle and (idle * 1000) or nil,
    rx_bytes = rxb, tx_bytes = txb, tx_packets = txp, tx_retries = txr, tx_failed = txf,
    standard = std, nss = nss,
  }
end

function M.detect(ctx)
  local ifs = ctx.cfg.wifi or {}
  if #ifs == 0 then return 0, "no_wifi_ifaces" end
  for _, ifn in ipairs(ifs) do
    local s = sh("wl -i " .. ifn .. " status 2>/dev/null")
    if M.parse_status(ifn, s) then return 8, "wl" end
  end
  return 0, "wl_no_answer"
end

local P = {}
P.__index = P

function M.new(ctx) return setmetatable({ cfg = ctx.cfg, rad = {} }, P) end

function P:radios()
  local rad, out = {}, {}
  for _, ifn in ipairs(self.cfg.wifi or {}) do
    local r = M.parse_status(ifn, sh("wl -i " .. ifn .. " status 2>/dev/null"))
    if r then
      rad[#rad + 1] = r
      out[#out + 1] = {
        id = r.ifname, band = r.band, channel = r.channel, freq_mhz = r.freq_mhz,
        width_mhz = r.width_mhz, noise_dbm = r.noise_dbm,
        bss = { { ifname = r.ifname, ssid = r.ssid, bssid = r.bssid, segment = "lan" } },
      }
    end
  end
  self.rad = rad
  return out
end

function P:stations()
  local out = {}
  for _, r in ipairs(self.rad) do
    local list = sh("wl -i " .. r.ifname .. " assoclist 2>/dev/null") or ""
    for mac_raw in list:gmatch("assoclist%s+([%x:]+)") do
      local mac = U.mac(mac_raw)
      if mac then
        local st = M.parse_sta_info(sh("wl -i " .. r.ifname .. " sta_info " .. mac .. " 2>/dev/null")) or {}
        st.ifname = r.ifname; st.radio = r.ifname; st.ssid = r.ssid; st.band = r.band; st.channel = r.channel
        out[mac] = st
      end
    end
  end
  return out
end

function P:station(mac)
  local m = U.mac(mac); if not m then return nil, "bad_mac" end
  for _, ifn in ipairs(self.cfg.wifi or {}) do
    local st = M.parse_sta_info(sh("wl -i " .. ifn .. " sta_info " .. m .. " 2>/dev/null"))
    if st and (st.signal or st.connected_s) then
      local r = M.parse_status(ifn, sh("wl -i " .. ifn .. " status 2>/dev/null")) or {}
      st.ifname = ifn; st.radio = ifn; st.ssid = r.ssid; st.band = r.band; st.channel = r.channel
      return st
    end
  end
  return nil, "not_associated"
end

function P:kick(mac)
  local m = U.mac(mac); if not m then return false end
  for _, ifn in ipairs(self.cfg.wifi or {}) do sys.exec("wl -i " .. ifn .. " deauthenticate " .. m .. " 2>/dev/null") end
  return true
end

return M
