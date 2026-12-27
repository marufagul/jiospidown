-- Unit tests for cap_graph.lua: weighted multi-signal scoring, negative/hard_req suppression,
-- Kahn topo sort + cycle detection, apk/opkg hints, circuit breaker, cache invalidation, and UI manifest.
local T = ...
local CG = require "jiospidown.cap_graph"
local DS = require "jiospidown.probes.distro_id"
local SW = require "jiospidown.probes.switch_topo"
local WC = require "jiospidown.probes.wifi_caps"
local WI = require "jiospidown.probes.wifi_iwinfo"

T.test("cap_graph: score_signals handles positive, negative, and hard_req signals", function()
  -- iptables-nft false positive suppression on fw4
  T.eq(CG.score_signals({
    { key = "ipt_bin", weight = 0.5, present = true },
    { key = "ipt_nft_wrap", weight = -0.45, present = true },
    { key = "fw4_table", weight = -0.5, present = true },
  }), 0)
  -- hard_req missing caps confidence at 0
  T.eq(CG.score_signals({
    { key = "phy", weight = 0.8, present = false, hard_req = true },
    { key = "iw", weight = 0.2, present = true },
  }), 0)
  -- native partial match
  T.eq(CG.score_signals({
    { key = "hostapd", weight = 0.55, present = true },
    { key = "iw", weight = 0.25, present = true },
    { key = "uci", weight = 0.20, present = false },
  }), 0.8)
end)

T.test("cap_graph: topo_sort orders DAG and detects cycles", function()
  local ord, err = CG.topo_sort({
    { id = "wifi_caps", deps = { "wifi", "pkg_mgr" } },
    { id = "wifi", deps = { "runtime" } },
    { id = "pkg_mgr", deps = { "runtime" } },
    { id = "runtime", deps = {} },
  })
  T.eq(err, nil)
  T.eq(ord[1].id, "runtime")
  T.eq(ord[4].id, "wifi_caps")

  local bad, cerr = CG.topo_sort({
    { id = "a", deps = { "b" } },
    { id = "b", deps = { "a" } },
  })
  T.eq(bad, nil)
  T.eq(cerr, "cycle_detected")
end)

T.test("cap_graph: circuit breaker trips after 3 fails and recovers on half_open", function()
  local cb = CG.cb_record(nil, false, 100)
  cb = CG.cb_record(cb, false, 101)
  T.eq(cb.state, "closed")
  cb = CG.cb_record(cb, false, 102)
  T.eq(cb.state, "open")
  local ok1 = CG.cb_allow(cb, 120)
  T.eq(ok1, false)
  local ok2, st2 = CG.cb_allow(cb, 170)
  T.eq(ok2, true)
  T.eq(st2, "half_open")
  cb = CG.cb_record(cb, true, 171)
  T.eq(cb.state, "closed")
  T.eq(cb.fails, 0)
end)

T.test("cap_graph: install_hint respects apk vs opkg and none + low flash", function()
  local h_apk = CG.install_hint("tcpdump", { manager = "apk", writable = true, free_bytes = 20 * 1024 * 1024 })
  T.eq(h_apk.cmd, "apk add tcpdump-mini")
  T.match(h_apk.safety_note, "apk upgrade")
  local h_opkg = CG.install_hint("tcpdump", { manager = "opkg", writable = true, free_bytes = 1024 * 1024 })
  T.eq(h_opkg.cmd, "opkg install tcpdump-mini")
  T.eq(h_opkg.blocked_reason, "low_flash")
  T.eq(CG.install_hint("tcpdump", { manager = "none" }), nil)
end)

T.test("cap_graph: cache invalidation & fnv1a stability", function()
  T.eq(#CG.fnv1a("hello"), 8)
  T.eq(CG.fnv1a("hello"), CG.fnv1a("hello"))
  local e = { boot_id = "b1", pkg_db_mtime = 10, cfg_hash = "aa", usb_sig = "bb", ts = 100, ttl_s = 300, invalidated_by = { pkg = true, cfg = true } }
  T.eq(CG.cache_valid(e, { boot_id = "b1", pkg_db_mtime = 10, cfg_hash = "aa", usb_sig = "cc" }, 200), true)
  T.eq(CG.cache_valid(e, { boot_id = "b2", pkg_db_mtime = 10, cfg_hash = "aa", usb_sig = "bb" }, 200), false)
  T.eq(CG.cache_valid(e, { boot_id = "b1", pkg_db_mtime = 11, cfg_hash = "aa", usb_sig = "bb" }, 200), false)
  T.eq(CG.cache_valid(e, { boot_id = "b1", pkg_db_mtime = 10, cfg_hash = "aa", usb_sig = "bb" }, 500), false)
end)

T.test("probes: distro_id, switch_topo, wifi_caps 6GHz/MLO, and wifi_iwinfo parsers", function()
  local kv = DS.parse_kv('DISTRIB_ID="ImmortalWrt"\nDISTRIB_RELEASE=\'24.10.2\'\nDISTRIB_TARGET="mediatek/filogic"\n')
  T.eq(kv.DISTRIB_ID, "ImmortalWrt")
  T.eq(kv.DISTRIB_RELEASE, "24.10.2")
  T.eq(DS.identify_fork(kv, {}, false, false, ""), "immortalwrt")

  local swp = SW.parse_swconfig_show("port:0 link:up speed:1000baseT\nport:1 link:down\n")
  T.eq(#swp, 2)
  T.eq(swp[1].up, true)
  T.eq(swp[1].speed_mbps, 1000)
  T.eq(SW.classify({ "eth0", "eth1" }, false, {}, false), "multi_nic")
  T.eq(SW.classify({ "eth0" }, true, {}, false), "dsa")

  local wc = WC.parse_iw_list("* 2412 MHz\n* 5180 MHz\n* 5955 MHz\nEHT Capabilities\n320 MHz\nmesh point\n")
  T.eq(wc.band_6g, true)
  T.eq(wc.max_std, "be")
  T.eq(wc.max_width_mhz, 320)
  T.eq(wc.mesh_11s, true)

  local rads = WI.parse_iwinfo_list('phy2-ap0 ESSID: "Home6G"\n   Channel: 5 (5.975 GHz)\n   Tx-Power: 18 dBm\n')
  T.eq(rads[1].band, "6")
  T.eq(rads[1].channel, 5)
end)

T.test("cap_graph: build_ui_manifest hides Radios on zero-WiFi x86 router", function()
  local ui = CG.build_ui_manifest({
    wifi = { status = "unsupported", subcaps = {} },
    wifi_caps = { status = "unsupported", subcaps = {} },
    vpn = { status = "missing", subcaps = {} },
    mesh = { status = "unsupported", subcaps = {} },
    voice = { status = "unsupported", subcaps = {} },
    geo = { status = "missing", subcaps = {} },
    sensors = { status = "native", subcaps = { thermal_zones = true, fans = true, psi = true } },
    storage = { status = "native", subcaps = { zram = false } },
    fw = { status = "native", subcaps = { block_mac = true } },
    switch = { status = "native", subcaps = { arch = "multi_nic" } },
    tools = { status = "native", subcaps = { capture_tcpdump = false } },
  }, { top_procs = true })
  local by_id = {}
  for _, n in ipairs(ui.nav) do by_id[n.id] = n end
  T.eq(by_id.radios.mode, "hide")
  T.eq(by_id.voice.mode, "hide")
  T.eq(by_id.mesh.mode, "hide")
  T.eq(by_id.map.mode, "cta")
  local act = {}
  for _, a in ipairs(ui.device_actions) do act[a.id] = a end
  T.eq(act.kick.mode, "hide")
  T.eq(act.capture.mode, "cta")
  T.eq(act.block.mode, "show")
end)
