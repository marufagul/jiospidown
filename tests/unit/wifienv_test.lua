-- The Channels page's data (lib/jiospidown/wifienv.lua): the shared helpers, the radar log, the
-- generic iw source and the Airtel Realtek source, on text in the formats those tools print.
local T = ...
local sys = require "jiospidown.sys"
local W = require "jiospidown.wifienv"
local IW = require "jiospidown.probes.wifienv_iw"

-- swap sys.readf / sys.sh for a table of answers while fn runs
local function with(files, cmds, fn)
  local rf, sh = sys.readf, sys.sh
  sys.readf = function(p) return files[p] end
  sys.sh = function(c) for k, v in pairs(cmds or {}) do if c:find(k, 1, true) then return v end end; return "" end
  local ok, err = pcall(fn)
  sys.readf, sys.sh = rf, sh
  if not ok then error(err, 0) end
end

T.test("wifienv: channel numbers, generations, widths", function()
  T.same({ W.freq_ch(2412) }, { 1, "2.4" }); T.same({ W.freq_ch(2462) }, { 11, "2.4" }); T.same({ W.freq_ch(2484) }, { 14, "2.4" })
  T.same({ W.freq_ch(5180) }, { 36, "5" }); T.same({ W.freq_ch(5805) }, { 161, "5" }); T.same({ W.freq_ch(5955) }, { 1, "6" })
  T.eq(W.freq_ch(900), nil)
  T.eq(W.gen("A/N/AC/AX"), 6); T.eq(W.gen("B/G/N"), 4); T.eq(W.gen("A/N/AC"), 5); T.eq(W.gen("B/G"), nil)
  T.eq(W.htmode_width("HE160"), 160); T.eq(W.htmode_width("HT40"), 40); T.eq(W.htmode_width("EHT320"), 320); T.eq(W.htmode_width(nil), nil)
  local a = "interface=wlan0\nhw_mode=a\nchannel=36\nieee80211n=1\nieee80211ac=1\nieee80211ax=1\nvht_oper_chwidth=2\nhe_oper_chwidth=2\n"
  T.eq(W.conf_width(a), 160)
  T.eq(W.conf_width(a:gsub("=2\n", "=1\n")), 80)
  T.eq(W.conf_width("hw_mode=g\nchannel=11\nieee80211n=1\nht_capab=[HT40-][SHORT-GI-20]\n"), 40)
  T.eq(W.conf_width("hw_mode=g\nieee80211n=1\nht_capab=[SHORT-GI-20]\n"), 20)
  T.eq(W.conf_width(""), nil)
end)

T.test("wifienv: radar log lines and the radar log", function()
  local ev = W.log_events("Mon Dec  7 20:46:31 2026 daemon.notice hostapd: phy1-ap0: DFS-RADAR-DETECTED freq=5260 ht_enabled=1 chan_offset=0 chan_width=5 cf1=5250 cf2=0\n"
    .. "Mon Dec  7 20:46:32 2026 daemon.notice hostapd: phy1-ap0: DFS-NEW-CHANNEL freq=5180 chan=36 sec_chan=1\n")
  T.eq(#ev, 1); T.eq(ev[1].ch, 52); T.eq(ev[1].ifname, "phy1-ap0")
  T.eq(os.date("*t", ev[1].at).hour, 20)
  local log, n = W.merge_radar(nil, 1000000, { r5 = { events = { { at = 999000, ch = 52 } } } })
  T.eq(n, 1); T.eq(#log.events, 1); T.eq(log.events[1].radio, "r5")
  log, n = W.merge_radar(log, 1000000, { r5 = { events = { { at = 999000, ch = 52 } } } })   -- the same event again
  T.eq(n, 0); T.eq(#log.events, 1)
  log, n = W.merge_radar(log, 1000000 + 31 * 86400, { r5 = { events = { { at = 1000000 + 31 * 86400 - 10 } } } })
  T.eq(n, 1); T.eq(#log.events, 1, "the month-old event fell off")
end)

T.test("wifienv: a counter source logs only when the counter goes up", function()
  local boot, log, n = 900000
  -- first look after an install: the one radar this boot is logged
  log, n = W.merge_radar(nil, 1000000, { wlan0 = { count = 1, boot = boot, events = { { at = 950000 } } } })
  T.eq(#log.events, 1); T.ok(n > 0)
  -- the radio changed channel later (not radar): same count, new time: nothing logged
  log, n = W.merge_radar(log, 1000100, { wlan0 = { count = 1, boot = boot + 3, events = { { at = 1000050 } } } })
  T.eq(#log.events, 1); T.eq(n, 0)
  -- radar again
  log = W.merge_radar(log, 1000200, { wlan0 = { count = 2, boot = boot, events = { { at = 1000150 } } } })
  T.eq(#log.events, 2)
  -- after a reboot the counter starts again at 0
  log = W.merge_radar(log, 1100000, { wlan0 = { count = 0, boot = 1090000, events = {} } })
  T.eq(#log.events, 2); T.eq(log.seen.wlan0.count, 0)
end)

T.test("wifienv: source choice", function()
  T.eq(W.source({ P = {}, quirks = { wifi_survey = false } }), nil, "a driver that must not be surveyed and no module of its own")
  T.eq(W.source({ P = {}, quirks = {} }), IW)
  T.eq(W.source({ P = { wifi_env = "none" } }), nil)
end)

------------------------------------------------------------------ stock OpenWrt (iw)
local SCAN = [[
BSS 02:00:00:00:0a:01(on phy1-ap0)
	last seen: 351.120s [boottime]
	TSF: 1234 usec (0d, 00:00:00)
	freq: 5180.0
	beacon interval: 100 TUs
	capability: ESS Privacy SpectrumMgmt (0x0111)
	signal: -73.00 dBm
	last seen: 2400 ms ago
	SSID: Fiber_2.5_5G
	HT capabilities:
		Capabilities: 0x9ef
	HT operation:
		 * primary channel: 36
		 * secondary channel offset: above
		 * STA channel width: any
	VHT capabilities:
		VHT Capabilities (0x339b79fa):
	VHT operation:
		 * channel width: 1 (80 MHz)
		 * center freq segment 1: 42
		 * center freq segment 2: 50
	HE capabilities:
		HE MAC Capabilities (0x000801185018):
BSS 02:00:00:00:0b:01(on phy1-ap0)
	freq: 5805
	signal: -77.00 dBm
	last seen: 9000 ms ago
	SSID:
	HT operation:
		 * primary channel: 161
		 * secondary channel offset: below
		 * STA channel width: any
	VHT operation:
		 * channel width: 1 (80 MHz)
		 * center freq segment 1: 155
		 * center freq segment 2: 0
BSS 02:00:00:00:0c:01(on phy1-ap0)
	freq: 2437
	signal: -61.00 dBm
	SSID: Flat302
	HT capabilities:
	HT operation:
		 * primary channel: 6
		 * secondary channel offset: no secondary
		 * STA channel width: 20 MHz
]]
local SURVEY = [[
Survey data from phy1-ap0
	frequency:			5180 MHz [in use]
	noise:				-92 dBm
	channel active time:		10000 ms
	channel busy time:		620 ms
	channel transmit time:		120 ms
Survey data from phy1-ap0
	frequency:			5200 MHz
	channel active time:		100 ms
	channel busy time:		4 ms
Survey data from phy1-ap0
	frequency:			5220 MHz
]]
local PHY = [[
Wiphy phy1
	Band 2:
		Frequencies:
			* 5180.0 MHz [36] (23.0 dBm)
			* 5260.0 MHz [52] (23.0 dBm) (radar detection)
			* 5500.0 MHz [100] (disabled)
			* 5745.0 MHz [149] (30.0 dBm)
	Band 1:
		Frequencies:
			* 2412.0 MHz [1] (20.0 dBm)
]]

T.test("iw wifienv: parsers", function()
  local s = IW.parse_scan(SCAN)
  T.eq(#s, 3)
  T.same(s[1], { band = "5", bssid = "02:00:00:00:0a:01", ssid = "Fiber_2.5_5G", ch = 36, width_mhz = 160, signal_dbm = -73, gen = 6, seen_ms = 2400 })
  T.eq(s[2].ssid, nil); T.eq(s[2].width_mhz, 80); T.eq(s[2].below, true); T.eq(s[2].gen, nil)
  T.eq(s[3].band, "2.4"); T.eq(s[3].width_mhz, 20); T.eq(s[3].gen, 4)
  T.same(IW.parse_survey(SURVEY), { [36] = 6, [40] = 4 })
  T.same(IW.parse_phy(PHY, "5"), { { ch = 36 }, { ch = 52, dfs = true }, { ch = 149 } })
  T.same(IW.parse_phy(PHY, "2.4"), { { ch = 1 } })
  T.same(IW.parse_info("Interface phy1-ap0\n\tifindex 9\n\taddr 02:00:00:00:00:01\n\tssid home-5G\n\ttype AP\n\twiphy 1\n\tchannel 36 (5180 MHz), width: 80 MHz, center1: 5210 MHz\n"),
         { ssid = "home-5G", channel = 36, freq = 5180, width = 80, phy = "phy1" })
  T.same(IW.uci_radio({ radio1 = { config = { channel = "auto", htmode = "HE160" }, interfaces = { { ifname = "phy1-ap0" } } } }, "phy1-ap0"),
         { channel_set = "auto", width_set_mhz = 160 })
end)

T.test("iw wifienv: radios and radar", function()
  local info = "Interface phy1-ap0\n\tssid home-5G\n\ttype AP\n\twiphy 1\n\tchannel 36 (5180 MHz), width: 80 MHz, center1: 5210 MHz\n"
  local ub = sys.ubus
  sys.ubus = function() return { radio1 = { config = { channel = "36", htmode = "HE160" }, interfaces = { { ifname = "phy1-ap0" } } } } end
  local ok, err = pcall(with, {}, { ["dev phy1-ap0 info"] = info, ["scan dump"] = SCAN, ["survey dump"] = SURVEY, ["phy phy1 info"] = PHY,
    ["logread"] = "Mon Dec  7 20:46:31 2026 daemon.notice hostapd: phy1-ap0: DFS-RADAR-DETECTED freq=5260 chan_width=5\n" }, function()
    local ctx = { cfg = { wifi = { "phy1-ap0" } }, now = 2000000 }
    local r = IW.radios(ctx)
    T.eq(#r, 1); r = r[1]
    T.eq(r.id, "phy1-ap0"); T.eq(r.band, "5"); T.eq(r.width_mhz, 80); T.eq(r.width_set_mhz, 160); T.eq(r.channel_set, 36)
    T.eq(#r.nets, 2, "the 2.4 GHz network is left out"); T.eq(r.nets[1].band, nil)
    T.eq(r.scanned_at, 2000000 - 3); T.eq(r.busy[36], 6); T.eq(#r.allowed, 3)
    local rd = IW.radar(ctx)
    T.eq(#rd["phy1-ap0"].events, 1); T.eq(rd["phy1-ap0"].events[1].ch, 52)
  end)
  sys.ubus = ub
  if not ok then error(err, 0) end
end)

T.test("wifienv: build writes the radar log once and lists the week", function()
  local tmp = T.tmpdir()
  local now = os.time()
  local S = { radios = function() return { { id = "r", band = "5", nets = {} } } end,
              radar = function() return { r = { events = { { at = now - 3600, ch = 52 }, { at = now - 8 * 86400 } } } } end }
  local doc = W.build({ cfg = {}, now = now }, tmp, S)
  T.eq(#doc.radios, 1); T.eq(#doc.radar_week, 1); T.eq(doc.radar_week[1].ch, 52)
  local d2 = W.build({ cfg = {}, now = now }, tmp, { radios = function() return { { id = "r", busy = { [36] = 6, [149] = 3 } } } end })
  T.same(d2.radios[1].busy, { ["36"] = 6, ["149"] = 3 })
  T.match(sys.json.stringify(d2), '"36":6')
  local log = sys.loadjson(tmp .. "/radar.json", {})
  T.eq(#log.events, 2)
  doc = W.build({ cfg = {}, now = now + 60 }, tmp, { radios = function() error("boom") end, radar = S.radar })
  T.eq(#doc.radios, 0); T.ok(doc.error); T.eq(#doc.radar_week, 1)
  os.execute("rm -rf " .. tmp)
end)

------------------------------------------------------------------ changes (chan_set)
local function doc5(now, radar_at)
  local al = {}
  for _, c in ipairs({ 36, 40, 44, 48 }) do al[#al + 1] = { ch = c } end
  for _, c in ipairs({ 52, 56, 60, 64 }) do al[#al + 1] = { ch = c, dfs = true } end
  for _, c in ipairs({ 149, 153, 157, 161 }) do al[#al + 1] = { ch = c } end
  local al24 = {}
  for c = 1, 11 do al24[#al24 + 1] = { ch = c } end
  return { v = 1, t = now, radios = {
    { id = "wlan0", band = "5", channel = 36, width_mhz = 80, width_set_mhz = 160, channel_set = 36, allowed = al },
    { id = "wlan1", band = "2.4", channel = 11, width_mhz = 20, width_set_mhz = 40, channel_set = 11, allowed = al24 } },
    radar_week = radar_at and { { at = radar_at, radio = "wlan0" } } or {} }
end

T.test("wifienv: channel blocks", function()
  T.same(W.block("5", 36, 160), { 36, 40, 44, 48, 52, 56, 60, 64 })
  T.same(W.block("5", 44, 80), { 36, 40, 44, 48 })
  T.same(W.block("5", 157, 80), { 149, 153, 157, 161 })
  T.same(W.block("5", 60, 40), { 60, 64 })
  T.same(W.block("5", 149, 20), { 149 })
  T.eq(W.block("5", 132, 160), nil)
  T.eq(W.block("5", 37, 80), nil)
  T.same(W.block("2.4", 6, 40), { 6 })
end)

T.test("wifienv: plan checks a change against the page's document", function()
  local now = 1000000
  local d = doc5(now, now - 3 * 3600)
  -- restore: the set channel and width again
  local p = W.plan(d, { band = "5", restore = true }, now)
  T.same(p, { radio = "wlan0", band = "5", ch = 36, width = 160, restore = true, dfs = true, eta_s = 90, cs = { 36, 40, 44, 48 } })
  -- a quiet non-radar block
  p = W.plan(d, { band = "5", ch = 149, width = 80 }, now)
  T.eq(p.ch, 149); T.eq(p.width, 80); T.eq(p.dfs, nil); T.eq(p.eta_s, 30); T.eq(p.restore, nil)
  -- 5 GHz without a width keeps the set width; 2.4 GHz without one leaves it alone
  T.eq(W.plan(d, { band = "5", ch = 36 }, now).width, 160)
  p = W.plan(d, { band = "2.4", ch = 6 }, now); T.eq(p.ch, 6); T.eq(p.width, nil); T.eq(p.radio, "wlan1")
  -- refusals
  T.same({ W.plan(d, { band = "5", ch = 149, width = 160 }, now) }, { nil, "channel" })   -- 165-177 not allowed here
  T.same({ W.plan(d, { band = "5", ch = 100, width = 80 }, now) }, { nil, "channel" })
  T.same({ W.plan(d, { band = "5", ch = 36, width = 60 }, now) }, { nil, "width" })
  T.same({ W.plan(d, { band = "2.4", ch = 6, width = 80 }, now) }, { nil, "width" })
  T.same({ W.plan(d, { band = "2.4", ch = 13 }, now) }, { nil, "channel" })
  T.same({ W.plan(d, { band = "6", ch = 1 }, now) }, { nil, "band" })
  T.same({ W.plan(d, { band = "5" }, now) }, { nil, "channel" })
  T.same({ W.plan(d, { band = "2.4" }, now) }, { nil, "channel" })
  -- one change at a time
  T.same({ W.plan(d, { band = "5", ch = 149, width = 80 }, now, { at = now - 30 }) }, { nil, "busy" })
  T.ok(W.plan(d, { band = "5", ch = 149, width = 80 }, now, { at = now - 120 }))
  -- radar in the last 30 min bars the radar channels, not the others
  local r = doc5(now, now - 600)
  T.same({ W.plan(r, { band = "5", restore = true }, now) }, { nil, "radar" })
  T.same({ W.plan(r, { band = "5", ch = 52, width = 80 }, now) }, { nil, "radar" })
  T.ok(W.plan(r, { band = "5", ch = 36, width = 80 }, now))
  -- and the driver's own ban (barred) does too
  r = doc5(now); r.radios[1].allowed[5].barred = true
  T.same({ W.plan(r, { band = "5", ch = 52, width = 80 }, now) }, { nil, "radar" })
end)

T.test("iw wifienv: a change is UCI and one radio down and up", function()
  local st = { radio1 = { config = { htmode = "HE80", channel = "36" }, interfaces = { { ifname = "phy1-ap0" } } },
               radio0 = { config = { htmode = "HT20" }, interfaces = { { ifname = "phy0-ap0" } } } }
  T.same({ IW.uci_section(st, "phy1-ap0") }, { "radio1", "HE80" })
  T.eq(IW.uci_section(st, "nope"), nil)
  T.eq(IW.change_cmd("radio1", "HE80", { band = "5", ch = 149, width = 80 }),
    "uci set wireless.radio1.channel=149; uci set wireless.radio1.htmode=HE80; uci commit wireless; wifi down radio1; wifi up radio1")
  T.eq(IW.change_cmd("radio1", "HE80", { band = "5", ch = 36, width = 160, restore = true }), "wifi down radio1; wifi up radio1")
  T.eq(IW.change_cmd("radio0", "HT20", { band = "2.4", ch = 6 }), "uci set wireless.radio0.channel=6; uci commit wireless; wifi down radio0; wifi up radio0")
  T.eq(IW.change_cmd("radio0", nil, { band = "2.4", ch = 6, width = 40 }):match("htmode=(%w+)"), "HT40")
  T.eq(IW.change_cmd("radio0; reboot", "HT20", { band = "2.4", ch = 6 }), nil)
  T.eq(IW.change_cmd("radio0", "HT20", { band = "2.4", ch = "6; reboot" }), nil)
end)

T.test("wifienv: chan_set checks, applies once and reports the change", function()
  local tmp = T.tmpdir()
  local now = os.time()
  local applied = {}
  package.loaded["test.wenv_src"] = { radios = function() return {} end, apply = function(_, p) applied[#applied + 1] = p; return true end }
  local cfg = { run_dir = tmp, P = { wifi_env = "test.wenv_src" } }
  local H = W.handlers({ cfg = cfg })
  T.same({ H.chan_set({ band = "5", ch = 149, width = 80 }) }, { nil, "stale" })   -- no document yet
  sys.writef(tmp .. "/channels.json", sys.json.stringify(doc5(now, now - 7200)))
  local r = H.chan_set({ band = "5", ch = 149, width = 80 })
  T.same(r, { ok = true, ch = 149, width = 80, eta_s = 30 })
  T.eq(#applied, 1); T.eq(applied[1].radio, "wlan0")
  T.same({ H.chan_set({ band = "5", restore = true }) }, { nil, "busy" })
  T.eq(#applied, 1)
  local last = sys.loadjson(tmp .. "/chan.last", {})
  T.eq(last.ch, 149); T.ok(math.abs(last.at - now) < 5)
  -- the document says a change is under way, and that this router can change channels
  local doc = W.build({ cfg = cfg, now = now + 10 }, tmp)
  T.eq(doc.can_change, true); T.eq(doc.change.ch, 149); T.eq(doc.change.eta_s, 30)
  T.eq(W.build({ cfg = cfg, now = now + W.CHANGE_S + 5 }, tmp).change, nil)
  -- a source without apply: no button, and the action says so
  package.loaded["test.wenv_ro"] = { radios = function() return {} end }
  local cro = { run_dir = tmp, P = { wifi_env = "test.wenv_ro" } }
  T.eq(W.build({ cfg = cro, now = now }, tmp).can_change, nil)
  T.same({ W.handlers({ cfg = cro }).chan_set({ band = "5", restore = true }) }, { nil, "unsupported" })
  -- a profile that turns the buttons off (wifi_change = false): the same, though the source could
  local coff = { run_dir = tmp, P = { wifi_env = "test.wenv_src", wifi_change = false } }
  T.eq(W.build({ cfg = coff, now = now }, tmp).can_change, nil)
  T.same({ W.handlers({ cfg = coff }).chan_set({ band = "5", restore = true }) }, { nil, "unsupported" })
  T.eq(#applied, 1)
  package.loaded["test.wenv_src"], package.loaded["test.wenv_ro"] = nil, nil
  os.execute("rm -rf " .. tmp)
end)
