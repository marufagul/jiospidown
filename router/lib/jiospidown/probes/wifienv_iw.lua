-- probes/wifienv_iw: the channel picture (lib/jiospidown/wifienv.lua) on stock OpenWrt, from iw's
-- caches and hostapd's log. `scan dump` and `survey dump` print what the driver already holds
-- from its last scan (hostapd scans when the radio starts); nothing here scans.
--   radios(ctx) -> { radio }   one per phy: the first AP interface of cfg.wifi on it names it
--   radar(ctx)  -> { radio_id = { events = { { at, ch } } } }   DFS-RADAR-DETECTED in the system log
--   apply(ctx, plan)           the Channels page's change: UCI wireless, then `wifi down/up <radio>`
-- Plain parsers (pinned by tests):
--   parse_info(text)   `iw dev <if> info`     -> { ssid, channel, freq, width, phy }
--   parse_scan(text)   `iw dev <if> scan dump` -> { { band, bssid, ssid, ch, width_mhz, below, signal_dbm, gen, seen_ms } }
--   parse_survey(text) `iw dev <if> survey dump` -> { [ch] = busy % }
--   parse_phy(text, band) `iw phy <phy> info`  -> { { ch, dfs } }   channels this router may use on that band
--   uci_radio(status, ifname) network.wireless status -> { channel_set, width_set_mhz }
--   uci_section(status, ifname) -> section, htmode;  change_cmd(section, htmode, plan) -> shell line
local sys = require "jiospidown.sys"
local W = require "jiospidown.wifienv"

local M = { SRC = "iw" }

function M.parse_info(t)
  t = t or ""
  local ch, f, w = t:match("channel (%d+) %((%d+) MHz%), width: (%d+)")
  if not ch then return nil end
  return { ssid = t:match("\n%s*ssid ([^\n]+)"), channel = tonumber(ch), freq = tonumber(f), width = tonumber(w),
           phy = t:match("wiphy (%d+)") and ("phy" .. t:match("wiphy (%d+)")) or nil }
end

local function width_of(b)
  local w = 20
  if b.ht_off == "above" or b.ht_off == "below" then
    if not b.ht_sta or b.ht_sta:find("any", 1, true) then w = 40 end
  end
  if b.vht_w == 1 then
    w = 80
    if b.seg2 and b.seg2 > 0 and b.seg1 then w = 160 end   -- 160 (|seg2 - seg1| = 8) or 80+80
  elseif b.vht_w == 2 or b.vht_w == 3 then
    w = 160
  end
  return w
end

function M.parse_scan(t)
  local out, b = {}, nil
  local function close()
    if not b or not b.freq then return end
    local ch, band = W.freq_ch(b.freq)
    if not ch then return end
    out[#out + 1] = { band = band, bssid = b.bssid, ssid = b.ssid ~= "" and b.ssid or nil, ch = ch, width_mhz = width_of(b),
                      below = b.ht_off == "below" or nil, signal_dbm = b.sig, gen = b.gen, seen_ms = b.seen }
  end
  for line in (t or ""):gmatch("[^\n]+") do
    local mac = line:match("^BSS (%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)")
    if mac then close(); b = { bssid = mac:lower(), ssid = "" }
    elseif b then
      local s = line:match("^%s*(.-)%s*$")
      local v
      v = s:match("^freq: (%d+)"); if v then b.freq = tonumber(v) end
      v = s:match("^signal: (%-?[%d%.]+) dBm"); if v then b.sig = math.floor(tonumber(v) + 0.5) end
      v = s:match("^last seen: (%d+) ms ago"); if v then b.seen = tonumber(v) end
      if s:match("^SSID:") then b.ssid = line:match("SSID: ?(.*)$") or "" end
      v = s:match("^%* secondary channel offset: (.+)$"); if v then b.ht_off = v end
      v = s:match("^%* STA channel width: (.+)$"); if v then b.ht_sta = v end
      v = s:match("^%* channel width: (%d+)"); if v then b.vht_w = tonumber(v) end
      v = s:match("^%* center freq segment 1: (%d+)"); if v then b.seg1 = tonumber(v) end
      v = s:match("^%* center freq segment 2: (%d+)"); if v then b.seg2 = tonumber(v) end
      local g = (s:match("^EHT capabilities") and 7) or (s:match("^HE capabilities") and 6)
             or (s:match("^VHT capabilities") and 5) or (s:match("^HT capabilities") and 4)
      if g and (b.gen or 0) < g then b.gen = g end
    end
  end
  close()
  return out
end

function M.parse_survey(t)
  local out, f, act = {}, nil, nil
  for line in (t or ""):gmatch("[^\n]+") do
    local v = line:match("frequency:%s*(%d+)")
    if v then f, act = tonumber(v), nil end
    v = line:match("channel active time:%s*(%d+)"); if v then act = tonumber(v) end
    v = line:match("channel busy time:%s*(%d+)")
    if v and f and act and act > 0 then
      local ch = W.freq_ch(f)
      if ch then out[ch] = math.min(100, math.floor(tonumber(v) * 100 / act + 0.5)) end
    end
  end
  return out
end

function M.parse_phy(t, band)
  local out = {}
  for line in (t or ""):gmatch("[^\n]+") do
    local f, ch, rest = line:match("%* (%d+)[%.%d]* MHz %[(%d+)%](.*)$")
    if f then
      local _, b = W.freq_ch(tonumber(f))
      if b == band and not rest:find("disabled", 1, true) then
        out[#out + 1] = { ch = tonumber(ch), dfs = rest:find("radar detection", 1, true) and true or nil }
      end
    end
  end
  return out
end

function M.uci_radio(st, ifn)
  if type(st) ~= "table" then return {} end
  for _, r in pairs(st) do
    if type(r) == "table" and type(r.interfaces) == "table" then
      for _, i in ipairs(r.interfaces) do
        if type(i) == "table" and i.ifname == ifn then
          local c = type(r.config) == "table" and r.config or {}
          local ch = tonumber(c.channel)
          return { channel_set = ch or (c.channel == "auto" and "auto") or nil, width_set_mhz = W.htmode_width(c.htmode) }
        end
      end
    end
  end
  return {}
end

-- the UCI wifi-device section that holds an interface, and its htmode
function M.uci_section(st, ifn)
  if type(st) ~= "table" then return nil end
  for name, r in pairs(st) do
    if type(r) == "table" and type(r.interfaces) == "table" then
      for _, i in ipairs(r.interfaces) do
        if type(i) == "table" and i.ifname == ifn and tostring(name):match("^[%w_]+$") then
          return name, type(r.config) == "table" and r.config.htmode or nil
        end
      end
    end
  end
end

-- the shell line for a change (plan: wifienv.plan): set the channel and width in UCI, then take
-- only that radio down and up; a restore only takes it down and up. htmode keeps its family
-- (HT, VHT, HE, EHT) and changes the number.
function M.change_cmd(sec, htmode, p)
  if not sec or not tostring(sec):match("^[%w_]+$") then return nil end
  local t = {}
  if not p.restore then
    local ch = tonumber(p.ch)
    if not ch or ch ~= math.floor(ch) then return nil end
    t[#t + 1] = "uci set wireless." .. sec .. ".channel=" .. ch
    local w = tonumber(p.width)
    if w then
      local fam = (htmode or ""):match("^(%a+)%d") or (p.band == "2.4" and "HT" or "VHT")
      if not fam:match("^[A-Z]+$") then return nil end
      t[#t + 1] = "uci set wireless." .. sec .. ".htmode=" .. fam .. math.floor(w)
    end
    t[#t + 1] = "uci commit wireless"
  end
  t[#t + 1] = "wifi down " .. sec
  t[#t + 1] = "wifi up " .. sec
  return table.concat(t, "; ")
end

function M.has_ap_scan(phy_text)
  if type(phy_text) ~= "string" then return false end
  return phy_text:find("AP mode scan", 1, true) ~= nil or phy_text:find("AP_SCAN", 1, true) ~= nil
end

function M.ch_freq(band, ch)
  ch = tonumber(ch); if not ch then return nil end
  if band == "2.4" then return ch == 14 and 2484 or (2407 + 5 * ch) end
  if band == "5" then return 5000 + 5 * ch end
  if band == "6" then return 5950 + 5 * ch end
  return nil
end

function M.csa_args(band, ch)
  local freq = M.ch_freq(band, ch)
  if not freq then return nil end
  return { freq = freq, bcn_count = 10, count = 10 }
end

function M.survey_tx_ms(text, freq)
  local f, tx = nil, nil
  for line in (text or ""):gmatch("[^\n]+") do
    local v = line:match("frequency:%s*(%d+)")
    if v then f = tonumber(v) end
    if f == tonumber(freq) then
      local t = line:match("channel transmit time:%s*(%d+)")
      if t then return tonumber(t) end
    end
  end
  return tx
end

local scan_unsup = {}

function M.apply(ctx, p)
  local sec, htmode = M.uci_section(sys.ubus("network.wireless", "status"), p.radio)
  if not p.restore and p.radio and p.ch then
    -- prefer seamless hostapd switch_channel CSA when same width (no Wi-Fi drop)
    local cur_w = htmode and W.htmode_width(htmode)
    if (not p.width or p.width == cur_w) and not p.dfs then
      local args = M.csa_args(p.band, p.ch)
      if args then
        local last_uci = sys.loadjson(((ctx.run or "/tmp/jiospidown") .. "/chan_uci.last"), nil)
        local ok_csa = sys.ubus("hostapd." .. p.radio, "switch_channel", args)
        if ok_csa ~= nil then
          if sec and (not last_uci or (ctx.now or 0) - (last_uci.at or 0) >= 600 or p.manual) then
            sys.exec("uci set wireless." .. sec .. ".channel=" .. math.floor(p.ch) .. " && uci commit wireless >/dev/null 2>&1")
            sys.writef((ctx.run or "/tmp/jiospidown") .. "/chan_uci.last", sys.json.stringify({ at = ctx.now or sys.time() }))
          end
          return true
        end
      end
    end
  end
  local c = M.change_cmd(sec, htmode, p)
  if not c then return nil, "no_uci" end
  sys.exec("(sleep 2; " .. c .. ") </dev/null >/dev/null 2>&1 &")
  return true
end

-- the AP interfaces, one per phy
local function aps(ctx)
  local out, seen = {}, {}
  for _, ifn in ipairs(ctx.cfg.wifi or {}) do
    if type(ifn) == "string" and ifn:match("^[%w%.%-_]+$") then
      local i = M.parse_info(sys.sh("iw dev " .. ifn .. " info"))
      if i and not seen[i.phy or ifn] then seen[i.phy or ifn] = true; i.id = ifn; out[#out + 1] = i end
    end
  end
  return out
end

function M.radios(ctx)
  local out, wl = {}, sys.ubus("network.wireless", "status")
  for _, i in ipairs(aps(ctx)) do
    local ch, band = W.freq_ch(i.freq)
    local u = M.uci_radio(wl, i.id)
    local nets, newest = {}, nil
    for _, n in ipairs(M.parse_scan(sys.sh("iw dev " .. i.id .. " scan dump"))) do
      if n.band == band then
        if n.seen_ms and (not newest or n.seen_ms < newest) then newest = n.seen_ms end
        n.seen_ms, n.band = nil, nil; nets[#nets + 1] = n
      end
    end
    local busy = M.parse_survey(sys.sh("iw dev " .. i.id .. " survey dump"))
    out[#out + 1] = { id = i.id, band = band, ssid = i.ssid, channel = ch or i.channel, width_mhz = i.width,
                      width_set_mhz = u.width_set_mhz, channel_set = u.channel_set,
                      allowed = i.phy and M.parse_phy(sys.sh("iw phy " .. i.phy .. " info"), band) or {},
                      busy = busy, busy_src = next(busy) and "survey" or nil, nets = nets,
                      scanned_at = newest and math.floor(ctx.now - newest / 1000) or nil }
  end
  return out
end

function M.scan(ctx, band)
  local n = 0
  for _, i in ipairs(aps(ctx)) do
    local _, b = W.freq_ch(i.freq)
    if (not band or b == band) and not (i.phy and scan_unsup[i.phy]) then
      if i.phy and not M.has_ap_scan(sys.sh("iw phy " .. i.phy .. " info")) then
        scan_unsup[i.phy] = true
      else
        local out = sys.sh("iw dev " .. i.id .. " scan ap-force 2>&1")
        if out:find("Not supported", 1, true) or out:find("Operation not supported", 1, true) then
          if i.phy then scan_unsup[i.phy] = true end
        else
          n = n + 1
        end
      end
    end
  end
  if n == 0 then return nil, band and "band" or "unsupported" end
  return true
end

function M.radar(ctx)
  local a = aps(ctx)
  local by, out = {}, {}
  for _, i in ipairs(a) do by[i.id] = i.id; if i.phy then by[i.phy] = i.id end end
  for _, e in ipairs(W.log_events(sys.sh("logread -e DFS-RADAR-DETECTED 2>/dev/null | tail -n 50"))) do
    local id = e.ifname and (by[e.ifname] or by[e.ifname:match("^(phy%d+)") or ""])
    if not id then for _, i in ipairs(a) do local _, b = W.freq_ch(i.freq); if b == "5" then id = i.id end end end
    if id then
      out[id] = out[id] or { events = {} }
      table.insert(out[id].events, { at = e.at, ch = e.ch })
    end
  end
  return out
end

return M
