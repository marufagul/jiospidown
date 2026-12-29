-- SQM / CAKE Bufferbloat Lab unit tests (sqm.lua):
-- grade_bufferbloat thresholds, recommend (incl. voice_priority diffserv4 + cellular 5G),
-- detect_offload_conflict (sw/hw flow offload & WED), build_uci sanitization & bounds rejection,
-- and /sqm_backup.json snapshot + sqm_undo restoration.
local T = ...
local sys = require "jiospidown.sys"
local SQM = require "jiospidown.sqm"

T.test("sqm: grade_bufferbloat covers A+ through F thresholds and jitter clamp", function()
  local ap = SQM.grade_bufferbloat(12, 14.5, 16.9)
  T.eq(ap.grade, "A+")
  T.eq(ap.down_delta_ms, 2.5)
  T.eq(ap.up_delta_ms, 4.9)
  T.eq(ap.worst_delta_ms, 4.9)

  T.eq(SQM.grade_bufferbloat(10, 15, 12).grade, "A")
  T.eq(SQM.grade_bufferbloat(10, 24.9, 10).grade, "A")
  T.eq(SQM.grade_bufferbloat(10, 25, 12).grade, "B")
  T.eq(SQM.grade_bufferbloat(10, 39.9, 12).grade, "B")
  T.eq(SQM.grade_bufferbloat(10, 40, 12).grade, "C")
  T.eq(SQM.grade_bufferbloat(10, 69.9, 12).grade, "C")
  T.eq(SQM.grade_bufferbloat(10, 70, 12).grade, "D")
  T.eq(SQM.grade_bufferbloat(10, 209.9, 12).grade, "D")
  T.eq(SQM.grade_bufferbloat(10, 210, 12).grade, "F")

  local clamp = SQM.grade_bufferbloat(15, 12, 14)
  T.eq(clamp.grade, "A+")
  T.eq(clamp.worst_delta_ms, 0)

  T.eq(SQM.grade_bufferbloat(-1, 10, 10), nil)
  T.eq(SQM.grade_bufferbloat(10, nil, nil), nil)
end)

T.test("sqm: recommend calculates 90-95% kbit/s, presets and voice_priority diffserv4", function()
  local r1 = SQM.recommend(100, 50, "pppoe_vlan")
  T.eq(r1.preset, "pppoe_vlan")
  T.eq(r1.overhead, 44)
  T.eq(r1.mpu, 84)
  T.eq(r1.linklayer, "ethernet")
  T.eq(r1.qdisc, "cake")
  T.eq(r1.script, "piece_of_cake.qos")
  T.ok(r1.down_kbit >= 90000 and r1.down_kbit <= 95000, "down kbit in 90-95% range")
  T.ok(r1.up_kbit >= 45000 and r1.up_kbit <= 47500, "up kbit in 90-95% range")
  T.eq(r1.squash_dscp, 1)

  local rv = SQM.recommend(300, 300, "ipoe_dhcp", { voice_priority = true })
  T.eq(rv.script, "layer_cake.qos")
  T.eq(rv.diffserv, "diffserv4")
  T.eq(rv.overhead, 22)
  T.eq(rv.mpu, 64)
  T.eq(rv.squash_dscp, 0)
  T.eq(rv.squash_ingress, 0)
  T.match(rv.eqdisc_opts, "diffserv4")
  T.match(rv.eqdisc_opts, "nat")
  T.match(rv.eqdisc_opts, "dual%-srchost")
  T.match(rv.iqdisc_opts, "diffserv4")
  T.match(rv.iqdisc_opts, "dual%-dsthost")

  local r5g = SQM.recommend(200, 40, "cellular_5g")
  T.eq(r5g.autorate_hint, true)
  T.eq(r5g.down_kbit, 180000)
  T.eq(r5g.up_kbit, 36000)
  T.ok(r5g.autorate_note ~= nil, "cellular 5G provides autorate note")

  T.eq(SQM.recommend(0, 50, "ipoe_dhcp"), nil)
  T.eq(SQM.recommend(100, 50, "bogus_preset"), nil)
  T.eq(SQM.recommend(100, 20000, "ipoe_dhcp"), nil)
end)

T.test("sqm: detect_offload_conflict flags sw/hw offload and WED when SQM enabled", function()
  local fw_on = "firewall.@defaults[0].flow_offloading='1'\nfirewall.@defaults[0].flow_offloading_hw='1'\n"
  local c1 = SQM.detect_offload_conflict(fw_on, true, true)
  T.eq(c1.conflict, true)
  T.eq(c1.sw_offload, true)
  T.eq(c1.hw_offload, true)
  T.eq(c1.wed_active, true)
  T.match(c1.remediation, "flow_offloading='0'")
  T.match(c1.remediation, "wed_enable=0")

  local c2 = SQM.detect_offload_conflict(fw_on, false, false)
  T.eq(c2.conflict, false)
  T.eq(c2.would_conflict, true)

  local fw_off = "firewall.@defaults[0].flow_offloading='0'\nfirewall.@defaults[0].flow_offloading_hw='0'\n"
  local c3 = SQM.detect_offload_conflict(fw_off, false, true)
  T.eq(c3.conflict, false)
  T.eq(c3.would_conflict, false)
  T.eq(c3.remediation, nil)
end)

T.test("sqm: build_uci validates interface, options and numeric bounds", function()
  local rec = SQM.recommend(100, 40, "pppoe_vlan", { voice_priority = true })
  local cmds, why = SQM.build_uci("pppoe-wan", rec)
  T.eq(why, nil)
  local joined = table.concat(cmds, "\n")
  T.match(joined, "uci set sqm%.jiospidown=queue")
  T.match(joined, "sqm%.jiospidown%.interface='pppoe%-wan'")
  T.match(joined, "sqm%.jiospidown%.script='layer_cake%.qos'")
  T.match(joined, "sqm%.jiospidown%.overhead='44'")
  T.match(joined, "sqm%.jiospidown%.tcMPU='84'")
  T.match(joined, "diffserv4")

  T.eq(SQM.build_uci("wan;reboot", rec), nil)
  T.eq(SQM.build_uci("wan'$(id)", rec), nil)
  T.eq(SQM.build_uci("-eth0", rec), nil)
  T.eq(SQM.build_uci("a", rec), nil)

  local bad_rate = {}
  for k, v in pairs(rec) do bad_rate[k] = v end
  bad_rate.down_kbit = 50
  T.eq(SQM.build_uci("wan", bad_rate), nil)

  local bad_ov = {}
  for k, v in pairs(rec) do bad_ov[k] = v end
  bad_ov.overhead = 512
  T.eq(SQM.build_uci("wan", bad_ov), nil)

  local bad_opt = {}
  for k, v in pairs(rec) do bad_opt[k] = v end
  bad_opt.eqdisc_opts = "diffserv4;id"
  T.eq(SQM.build_uci("wan", bad_opt), nil)
end)

T.test("sqm: apply saves /sqm_backup.json and undo restores cleanly", function()
  local tmp = T.tmpdir()
  local old_replay = sys.replay
  local old_uci = sys.uci_show
  local old_readf = sys.readf
  local old_exists = sys.exists
  local old_exec = sys.exec
  local old_remove = sys.remove

  local execs = {}
  local uci_state = "sqm.jiospidown=queue\nsqm.jiospidown.enabled='1'\nsqm.jiospidown.interface='wan'\nsqm.jiospidown.download='80000'\nsqm.jiospidown.upload='40000'\nsqm.jiospidown.script='piece_of_cake.qos'\n"

  sys.replay = true
  sys.uci_show = function(cfg)
    if cfg == "sqm" then return uci_state end
    if cfg == "firewall" then return "firewall.@defaults[0].flow_offloading='0'\n" end
    return ""
  end
  sys.readf = function(p)
    if p == SQM.CONFIG_PATH then return "" end
    return old_readf(p)
  end
  sys.exists = function(p)
    if p == SQM.INIT_PATH then return true end
    return old_exists(p)
  end
  sys.exec = function(c)
    execs[#execs + 1] = c
    return 0
  end

  local ctx = { data = tmp, cfg = { wan = "wan" } }
  local H = SQM.handlers(ctx)

  local ok_run, run_err = pcall(function()
    local ok_apply, aerr = H.sqm_apply({
      ifname = "pppoe-wan",
      down_mbps = 100,
      up_mbps = 50,
      preset = "pppoe_vlan",
      voice_priority = true,
    })
    T.eq(aerr, nil)
    T.eq(ok_apply.has_backup, true)
    T.eq(ok_apply.voice_priority, true)
    T.eq(ok_apply.preset, "pppoe_vlan")

    local bk = SQM.load_backup(tmp)
    T.ok(bk ~= nil, "backup snapshot written")
    T.eq(bk.had_section, true)
    T.eq(bk.section_enabled, true)
    T.eq(bk.section_options.download, "80000")
    T.eq(bk.section_options.interface, "wan")

    local rcmds = SQM.build_restore_uci(bk)
    local rjoined = table.concat(rcmds, "\n")
    T.match(rjoined, "uci %-q delete sqm%.jiospidown")
    T.match(rjoined, "sqm%.jiospidown%.download='80000'")
    T.match(rjoined, "sqm%.jiospidown%.interface='wan'")

    local ok_undo, uerr = H.sqm_undo({})
    T.eq(uerr, nil)
    T.eq(ok_undo.has_backup, false)
    T.eq(SQM.load_backup(tmp), nil)

    local again, again_err = H.sqm_undo({})
    T.eq(again, nil)
    T.eq(again_err, "no_backup")
  end)

  sys.replay = old_replay
  sys.uci_show = old_uci
  sys.readf = old_readf
  sys.exists = old_exists
  sys.exec = old_exec
  sys.remove = old_remove
  os.execute("rm -rf " .. tmp)
  if not ok_run then error(run_err, 0) end
end)
