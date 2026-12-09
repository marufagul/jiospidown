-- probes/wifi_hostapd: radios, SSIDs and stations on stock OpenWrt from hostapd's ubus objects
-- (`hostapd.<ifname>` get_status / get_clients / del_client), discovery through
-- `network.wireless status`, and `iw` for what hostapd does not report (width, tx power, noise,
-- retries, inactive and connected time, NSS). Plan section 4 "Wi-Fi", 8.2.
--
--   detect(ctx) -> score, reason       85 when `ubus list` has hostapd.<ifname> objects, else 0
--   new(ctx) -> wifi_p
--     wifi_p:radios() -> { { id, phy, band, channel, freq_mhz, width_mhz, txpower_dbm, noise_dbm, standard,
--                            bss = { { ifname, ssid, bssid, segment, hidden, mld } } } }
--       id = UCI radio section ("radio1", or the phy when there is no wireless status); band "2.4"|"5"|"6"
--     wifi_p:stations() -> { [mac] = { ifname, radio, ssid, band, channel, signal, signal_avg, noise, rx_bytes, tx_bytes,
--                                       rx_packets, tx_packets, tx_retries, tx_failed, rx_rate, tx_rate, inactive_ms,
--                                       connected_s, standard, nss, airtime_rx_us, airtime_tx_us, src, links } }
--       bytes and packets are counted at the AP (rx = received from the station); rates in bits/s;
--       src = "hostapd+iw" | "hostapd" | "iw"; links = nil, or per-link { band, signal, rx_rate, tx_rate }
--       when hostapd reports multi-link (MLO) data
--     wifi_p:station(mac) -> one entry, fresh;  wifi_p:kick(mac) -> true | nil, reason
--   pure (tests): parse_iw_stations(text) parse_iw_info(text) parse_survey(text) parse_clients(json)
--     bss_objects(ubus_list_text) build_radios(wireless, statuses, iwinfo, surveys)
local sys = require "jiospidown.sys"
local U = require "jiospidown.probes.putil"

local M = { DOMAIN = "wifi", SRC = "hostapd+iw", RETRIES = true, TTL = 30 }

------------------------------------------------------------------ parsers
-- "866.7 MBit/s VHT-MCS 9 80MHz short GI VHT-NSS 2" -> bits/s, standard, nss
local function bitrate(v)
  local r = tonumber((v or ""):match("^([%d%.]+)"))
  local std = v:find("EHT%-MCS") and "be" or v:find("HE%-MCS") and "ax" or v:find("VHT%-MCS") and "ac" or v:find("^[%d%.]+ MBit/s MCS") and "n" or nil
  local nss = tonumber(v:match("NSS (%d+)"))
  if not nss and std == "n" then local mcs = tonumber(v:match("MCS (%d+)")); nss = mcs and (math.floor(mcs / 8) + 1) end
  return r and math.floor(r * 1e6 + 0.5) or nil, std, nss
end

-- `iw dev <if> station dump` -> { [mac] = {...} } with the section 4 field names
function M.parse_iw_stations(text)
  local st, cur = {}, nil
  for line in (text or ""):gmatch("[^\n]+") do
    local mac = line:match("^Station (%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)")
    if mac then cur = {}; st[mac:lower()] = cur
    elseif cur then
      local k, v = line:match("^%s*([%a][%a %-/]*):%s*(.-)%s*$")
      if k == "rx bytes" then cur.rx_bytes = tonumber(v)
      elseif k == "tx bytes" then cur.tx_bytes = tonumber(v)
      elseif k == "rx packets" then cur.rx_packets = tonumber(v)
      elseif k == "tx packets" then cur.tx_packets = tonumber(v)
      elseif k == "tx retries" then cur.tx_retries = tonumber(v)
      elseif k == "tx failed" then cur.tx_failed = tonumber(v)
      elseif k == "signal" then cur.signal = tonumber(v:match("^(%-?%d+)"))
      elseif k == "signal avg" then cur.signal_avg = tonumber(v:match("^(%-?%d+)"))
      elseif k == "inactive time" then cur.inactive_ms = tonumber(v:match("(%d+)"))
      elseif k == "connected time" then cur.connected_s = tonumber(v:match("(%d+)"))
      elseif k == "tx bitrate" then local r, s, n = bitrate(v); cur.tx_rate = r; cur.standard = s or cur.standard; cur.nss = n or cur.nss
      elseif k == "rx bitrate" then local r, s, n = bitrate(v); cur.rx_rate = r; cur.standard = cur.standard or s; cur.nss = cur.nss or n end
    end
  end
  return st
end

-- `iw dev <if> info` -> { phy, channel, freq_mhz, width_mhz, txpower_dbm, ssid, type }
function M.parse_iw_info(text)
  if type(text) ~= "string" or text == "" then return nil end
  local ch, mhz = text:match("channel (%d+) %((%d+) MHz%)")
  return { phy = (text:match("\n%s*wiphy (%d+)") and ("phy" .. text:match("\n%s*wiphy (%d+)"))) or nil,
           channel = tonumber(ch), freq_mhz = tonumber(mhz), width_mhz = tonumber(text:match("width: (%d+) MHz")),
           txpower_dbm = tonumber(text:match("txpower ([%-%d%.]+) dBm")), ssid = text:match("\n%s*ssid ([^\n]+)"),
           type = text:match("\n%s*type (%S+)") }
end

-- `iw dev <if> survey dump` -> noise of the channel "[in use]", or nil
function M.parse_survey(text)
  -- the noise line that follows the "[in use]" frequency line
  local inuse = false
  for line in (text or ""):gmatch("[^\n]+") do
    if line:match("^Survey data") then inuse = false end
    if line:find("%[in use%]") then inuse = true end
    local n = line:match("noise:%s*(%-?%d+)")
    if inuse and n then return tonumber(n) end
  end
  return nil
end

-- OpenWrt 24.10 hostapd ubus reports rates in kbit/s (<= 1e7, up to 10 Gbps),
-- while OpenWrt 25.12 MT7986/hostapd reports 10-bit/s units (> 1e7 for >= 100 Mbps).
local function rate_to_bps(v)
  local n = tonumber(v)
  if not n or n <= 0 then return nil end
  if n > 10000000 then return n * 10 end
  return n * 1000
end

-- `ubus call hostapd.<if> get_clients` -> { [mac] = {...} }
function M.parse_clients(j)
  local out = {}
  local cl = type(j) == "table" and type(j.clients) == "table" and j.clients or {}
  for mac, c in pairs(cl) do
    local m = U.mac(mac)
    if m and type(c) == "table" then
      local b = type(c.bytes) == "table" and c.bytes or {}
      local p = type(c.packets) == "table" and c.packets or {}
      local r = type(c.rate) == "table" and c.rate or {}
      local a = type(c.airtime) == "table" and c.airtime or {}
      local nss
      local vht = type(c.capabilities) == "table" and type(c.capabilities.vht) == "table"
        and type(c.capabilities.vht.mcs_map) == "table" and c.capabilities.vht.mcs_map.tx
      if type(vht) == "table" then
        for i = 1, 8 do local v = tonumber(vht[i .. "ss"]); if v and v >= 0 then nss = i end end
      end
      local e = {
        rx_bytes = tonumber(b.rx), tx_bytes = tonumber(b.tx), rx_packets = tonumber(p.rx), tx_packets = tonumber(p.tx),
        rx_rate = rate_to_bps(r.rx), tx_rate = rate_to_bps(r.tx),
        signal = tonumber(c.signal), airtime_rx_us = tonumber(a.rx), airtime_tx_us = tonumber(a.tx),
        standard = c.eht and "be" or c.he and "ax" or c.vht and "ac" or c.ht and "n" or nil, nss = nss,
        authorized = c.authorized,
      }
      -- multi-link: accept a "links" list/table of { freq, signal, rate = { rx, tx } } when hostapd sends one
      if type(c.links) == "table" then
        local links = {}
        for _, l in pairs(c.links) do
          if type(l) == "table" then
            local lr = type(l.rate) == "table" and l.rate or {}
            links[#links + 1] = { band = U.band(tonumber(l.freq)), signal = tonumber(l.signal),
                                  rx_rate = rate_to_bps(lr.rx),
                                  tx_rate = rate_to_bps(lr.tx) }
          end
        end
        if #links > 0 then e.links = links end
      end
      out[m] = e
    end
  end
  return out
end

-- `ubus list` -> sorted BSS interface names that have a hostapd.<ifname> object
function M.bss_objects(text)
  local l = {}
  for line in (text or ""):gmatch("[^\n]+") do
    local n = line:match("^hostapd%.(%S+)$")
    if n then l[#l + 1] = n end
  end
  table.sort(l)
  return l
end

local function truthy(v) return v == true or v == "1" or v == 1 end

-- wireless: `network.wireless status`; statuses: ifname -> get_status; iwinfo: ifname -> parse_iw_info;
-- surveys: ifname -> noise; objs: list of hostapd ifnames (used when there is no wireless status)
function M.build_radios(wireless, statuses, iwinfo, surveys, objs)
  statuses, iwinfo, surveys = statuses or {}, iwinfo or {}, surveys or {}
  local radios, byid = {}, {}
  local function radio(id)
    if not byid[id] then byid[id] = { id = id, bss = {} }; radios[#radios + 1] = byid[id] end
    return byid[id]
  end
  local seen = {}
  if type(wireless) == "table" then
    for _, rid in ipairs(U.sorted_keys(wireless)) do
      local r = wireless[rid]
      if type(r) == "table" then
        local c = type(r.config) == "table" and r.config or {}
        local rec = radio(rid)
        rec.band = U.band(c.band) or (c.hwmode == "11g" and "2.4") or nil
        rec.channel = tonumber(c.channel)
        rec.width_mhz = U.htwidth(c.htmode)
        rec.standard = U.htstandard(c.htmode)
        rec.up = r.up
        for _, i in ipairs(type(r.interfaces) == "table" and r.interfaces or {}) do
          local ic = type(i.config) == "table" and i.config or {}
          local mode = ic.mode or "ap"
          if i.ifname and mode == "ap" then
            local st = statuses[i.ifname] or {}
            local net = U.list(ic.network)
            rec.bss[#rec.bss + 1] = { ifname = i.ifname, ssid = st.ssid or ic.ssid, bssid = st.bssid and st.bssid:lower() or nil,
                                      segment = net[1], hidden = truthy(ic.hidden) or nil, mld = truthy(ic.mlo) or nil }
            seen[i.ifname] = true
          end
        end
      end
    end
  end
  -- hostapd objects not listed by the wireless status (no netifd Wi-Fi, or older firmware): group by phy
  for _, ifn in ipairs(objs or {}) do
    if not seen[ifn] then
      local st = statuses[ifn] or {}
      local phy = st.phy or (iwinfo[ifn] or {}).phy or ifn:match("^(phy%d+)%-")
      local rec = radio(phy or ifn)
      rec.bss[#rec.bss + 1] = { ifname = ifn, ssid = st.ssid or (iwinfo[ifn] or {}).ssid, bssid = st.bssid and st.bssid:lower() or nil }
    end
  end
  -- fill each radio from its first BSS that answers: hostapd status, then iw (live values win over UCI)
  for _, rec in ipairs(radios) do
    for _, b in ipairs(rec.bss) do
      local st, iw = statuses[b.ifname], iwinfo[b.ifname]
      if st then
        rec.phy = rec.phy or st.phy
        rec.freq_mhz = rec.freq_mhz or tonumber(st.freq)
        rec.channel = tonumber(st.channel) or rec.channel
      end
      if iw then
        rec.phy = rec.phy or iw.phy
        rec.channel = iw.channel or rec.channel
        rec.freq_mhz = iw.freq_mhz or rec.freq_mhz
        rec.width_mhz = iw.width_mhz or rec.width_mhz
        rec.txpower_dbm = rec.txpower_dbm or iw.txpower_dbm
      end
      rec.noise_dbm = rec.noise_dbm or surveys[b.ifname]
      rec.phy = rec.phy or b.ifname:match("^(phy%d+)%-")
    end
    rec.band = U.band(rec.freq_mhz) or rec.band
  end
  return radios
end

------------------------------------------------------------------ probe
function M.detect()
  local objs = M.bss_objects(sys.sh("ubus list"))
  if #objs > 0 then return 85, #objs .. " hostapd BSS on ubus" end
  return 0, "no hostapd objects on ubus"
end

function M.new(ctx)
  local o = { map = nil, objs = nil, at = nil, last = {} }
  -- quirks.wifi_survey = false: never run `iw ... survey dump` (a driver that crashes on it,
  -- like some vendor Wi-Fi 6 drivers); radios then have no noise figure
  local q = ctx and ctx.cfg and ctx.cfg.quirks or {}
  local survey = q.wifi_survey ~= false

  local function refresh(force)
    local now = sys.time()
    if not force and o.map and o.at and now - o.at < M.TTL then return end
    local objs = M.bss_objects(sys.sh("ubus list"))
    local statuses, iwinfo, surveys = {}, {}, {}
    for _, ifn in ipairs(objs) do
      statuses[ifn] = sys.ubus("hostapd." .. ifn, "get_status")
      iwinfo[ifn] = M.parse_iw_info(sys.sh("iw dev " .. ifn .. " info"))
      if survey then surveys[ifn] = M.parse_survey(sys.sh("iw dev " .. ifn .. " survey dump")) end
    end
    local radios = M.build_radios(sys.ubus("network.wireless", "status"), statuses, iwinfo, surveys, objs)
    local map = {}
    for _, r in ipairs(radios) do
      for _, b in ipairs(r.bss) do map[b.ifname] = { radio = r.id, ssid = b.ssid, band = r.band, channel = r.channel, noise = r.noise_dbm } end
    end
    -- not o.radios: that is the method below
    o.objs, o.map, o.rlist, o.at = objs, map, radios, now
  end

  function o:radios()
    refresh(true)
    if #self.rlist == 0 then return nil, "no access point interfaces" end
    return self.rlist
  end

  function o:stations()
    refresh(false)
    local out = {}
    for _, ifn in ipairs(self.objs) do
      local m = self.map[ifn] or {}
      local hc = M.parse_clients(sys.ubus("hostapd." .. ifn, "get_clients"))
      local iw = M.parse_iw_stations(sys.sh("iw dev " .. ifn .. " station dump"))
      for mac, h in pairs(hc) do
        local e = U.copy(h)
        local w = iw[mac]
        if w then
          for k, v in pairs(w) do if e[k] == nil then e[k] = v end end
          if w.tx_rate and e.tx_rate and e.tx_rate > w.tx_rate * 20 then e.tx_rate = math.floor(e.tx_rate / 100 + 0.5) end
          if w.rx_rate and e.rx_rate and e.rx_rate > w.rx_rate * 20 then e.rx_rate = math.floor(e.rx_rate / 100 + 0.5) end
          e.src = "hostapd+iw"
        else e.src = "hostapd" end
        e.ifname, e.radio, e.ssid, e.band, e.channel, e.noise = ifn, m.radio, m.ssid, m.band, m.channel, m.noise
        e.authorized = nil
        out[mac] = e
      end
      for mac, w in pairs(iw) do
        if not out[mac] then
          local e = U.copy(w)
          e.ifname, e.radio, e.ssid, e.band, e.channel, e.noise, e.src = ifn, m.radio, m.ssid, m.band, m.channel, m.noise, "iw"
          out[mac] = e
        end
      end
    end
    self.last = out
    return out
  end

  function o:station(mac)
    mac = U.mac(mac); if not mac then return nil, "bad mac" end
    local st = self:stations()
    return st[mac] or nil, st[mac] and nil or "not associated"
  end

  function o:kick(mac)
    mac = U.mac(mac); if not mac then return nil, "bad mac" end
    local e = self.last[mac] or self:stations()[mac]
    if not e then return nil, "not associated" end
    local args = sys.json.stringify({ addr = mac, reason = 5, deauth = true, ban_time = 0 })
    local out = sys.run("ubus call hostapd." .. e.ifname .. " del_client '" .. args .. "' 2>&1")
    if out ~= "" then return nil, (out:gsub("%s+$", "")) end
    return true
  end
  return o
end

return M
