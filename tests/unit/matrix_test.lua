-- Unit tests for the 7 simulated OpenWrt hardware/firmware matrix fixtures under tests/fixtures/matrix/.
-- Exercises the real cap_graph.discover(), budget.compute(), platform, and probe modules with a
-- clean, reversible fixture-backed sys wrapper (restoring sys completely after each test).
local T = ...
local sys = require "jiospidown.sys"
local CG = require "jiospidown.cap_graph"
local budget = require "jiospidown.budget"
local REPLAY = require "jiospidown.replay"

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local function read_all(p)
  local f = io.open(p, "rb")
  if not f then return nil end
  local d = f:read("*a")
  f:close()
  return d
end

local function list_contains(list, want)
  for _, v in ipairs(list or {}) do
    if v == want then return true end
  end
  return false
end

local function by_id(list)
  local m = {}
  for _, item in ipairs(list or {}) do m[item.id] = item end
  return m
end

local function with_fixture(name, fn)
  local dir = T.fixture("matrix/" .. name)
  local clock = tonumber((read_all(dir .. "/clock") or ""):match("[%d%.]+")) or 1796488800
  local saved = {
    readf = sys.readf, exists = sys.exists, stat = sys.stat, ls = sys.ls,
    statvfs = sys.statvfs, has_bin = sys.has_bin, boot_id = sys.boot_id,
    time = sys.time, now = sys.now, sh = sys.sh, run = sys.run, run_for = sys.run_for,
    uci_show = sys.uci_show, ubus = sys.ubus, writef = sys.writef, loadjson = sys.loadjson,
    replay = sys.replay,
  }

  local function fs_path(p)
    if type(p) ~= "string" or p:sub(1, 1) ~= "/" then return nil end
    return dir .. "/fs" .. p
  end

  local function cmd_out(cmd)
    local m = REPLAY.mangle(tostring(cmd or ""))
    local d = read_all(dir .. "/cmd/" .. m)
    if not d and m:sub(-1) == "." then
      -- Windows NTFS strips trailing '.' on filenames (e.g. ubus_list_hostapd.)
      d = read_all(dir .. "/cmd/" .. m:gsub("%.$", ""))
    end
    return d or ""
  end

  sys.replay = true
  sys.readf = function(p)
    local fp = fs_path(p)
    return fp and read_all(fp) or nil
  end
  sys.exists = function(p)
    local fp = fs_path(p)
    if not fp then return false end
    local f = io.open(fp, "rb")
    if f then f:close(); return true end
    return false
  end
  sys.stat = function(p)
    local d = sys.readf(p)
    if d == nil then return nil end
    return { mtime = clock, size = #d, type = "file" }
  end
  sys.ls = function(p)
    local fp = fs_path(p)
    if not fp then return {} end
    local out = {}
    local ph = io.popen("ls -1 " .. q(fp) .. " 2>/dev/null")
    if ph then
      for line in (ph:read("*a") or ""):gmatch("[^\r\n]+") do
        if line ~= "" and line:sub(1, 1) ~= "." then out[#out + 1] = line end
      end
      ph:close()
    end
    table.sort(out)
    return out
  end
  sys.sh = function(c) return cmd_out(c .. " 2>/dev/null") end
  sys.run = function(c) return cmd_out(c) end
  sys.run_for = function(c) return cmd_out(c), nil end
  sys.uci_show = function(cfg) return cmd_out("uci -q show " .. tostring(cfg or "")) end
  sys.ubus = function(obj, method)
    local out = cmd_out("ubus call " .. tostring(obj) .. " " .. tostring(method))
    if out == "" then return nil end
    local ok, v = pcall(sys.json.parse, out)
    return ok and v or nil
  end
  sys.has_bin = function(bin)
    if type(bin) ~= "string" or not bin:match("^[%w%.%-_]+$") then return false end
    for _, d in ipairs({ "/usr/sbin", "/usr/bin", "/sbin", "/bin" }) do
      if sys.exists(d .. "/" .. bin) then return true end
    end
    return false
  end
  sys.statvfs = function(p)
    local tot, used, avail = cmd_out("df -k " .. tostring(p or "/")):match("\n%S+%s+(%d+)%s+(%d+)%s+(%d+)")
    if not tot then return nil end
    return { total = tonumber(tot) * 1024, used = tonumber(used) * 1024, free = tonumber(avail) * 1024 }
  end
  sys.boot_id = function()
    local s = sys.readf("/proc/sys/kernel/random/boot_id")
    return s and s:gsub("%s+$", "") or "nobootid"
  end
  sys.time = function() return clock end
  sys.now = function() return clock end
  sys.writef = function() return false end
  sys.loadjson = function(_, def) return def end

  local ok, err = xpcall(function()
    local ctx = { cfg = { run_dir = "/tmp/jiospidown-matrix", data_dir = "/tmp/jiospidown-matrix-data", base = "/usr/lib/jiospidown" } }
    local manifest, derr = CG.discover(ctx, { force = true })
    T.eq(derr, nil, name .. ": discover err")
    T.ok(type(manifest) == "table", name .. ": manifest table")
    local sy = manifest.caps.system.subcaps
    local st = manifest.caps.storage.subcaps
    local bud = budget.compute({
      ram_bytes = sy.ram_bytes, cpus = sy.cpus,
      root_fstype = st.root_fstype, flash_free_bytes = st.flash_free_bytes,
      has_nvme_or_emmc = st.nvme_or_emmc,
    }, nil, ctx.cfg)
    T.eq(manifest.budget.tier, bud.tier, name .. ": budget tier")
    T.eq(manifest.budget.storage_mode, bud.storage_mode, name .. ": storage mode")
    T.same(manifest.ui, CG.build_ui_manifest(manifest.caps, manifest.budget), name .. ": ui manifest matches builder")
    fn(manifest, ctx)
  end, debug.traceback)

  for k, v in pairs(saved) do sys[k] = v end
  if not ok then error(err, 0) end
end

T.test("matrix: mips-64mb-swconfig-fw3 survival mode with missing applets", function()
  with_fixture("mips-64mb-swconfig-fw3", function(m)
    T.eq(m.budget.tier, "T0_survival")
    T.eq(m.budget.storage_mode, "ram_only")
    T.eq(m.device.wear_class, "high")
    T.eq(m.device.switch_arch, "swconfig")
    T.eq(m.caps.switch.status, "degraded")
    T.eq(m.caps.fw.subcaps.backend, "fw3")
    T.eq(m.caps.fw.provider, "fw_iptables")
    T.eq(m.device.pkg_mgr.manager, "opkg")
    T.eq(m.device.distro.eol_warn, true)
    T.eq(m.caps.adblock.status, "budget_disabled")
    T.eq(m.caps.flows.status, "degraded")
    T.eq(m.caps.flows.why, "acct_off")
    local ap = m.caps.runtime.subcaps.applets
    for _, miss in ipairs({ "sort", "head", "tail", "timeout", "ethtool", "bridge" }) do
      T.eq(ap[miss], false, "missing applet " .. miss)
    end
    T.same(m.caps.wifi.subcaps.drivers, { "ath9k" })
    T.eq(m.caps.wifi_caps.subcaps.band_6g, false)
  end)
end)

T.test("matrix: armv7-256mb-dsa-ath10k does not misclassify iptables-nft as fw3", function()
  with_fixture("armv7-256mb-dsa-ath10k", function(m)
    T.eq(m.budget.tier, "T2_standard")
    T.eq(m.budget.storage_mode, "ram")
    T.eq(m.device.wear_class, "medium")
    T.eq(m.device.switch_arch, "dsa")
    T.eq(m.caps.switch.status, "native")
    T.eq(m.caps.fw.subcaps.backend, "fw4")
    T.eq(m.caps.fw.provider, "fw_nft")
    T.eq(m.device.pkg_mgr.manager, "opkg")
    T.eq(m.device.distro.eol_warn, false)
    T.ok(list_contains(m.caps.wifi.subcaps.drivers, "ath10k_pci"), "ath10k_pci driver")
    T.eq(m.caps.wifi_caps.subcaps.max_std, "ac")
    T.eq(m.caps.flows.status, "native")
  end)
end)

T.test("matrix: mt7986-512mb-ax6000-wed detects WED, nlbwmon, apk, and pstore", function()
  with_fixture("mt7986-512mb-ax6000-wed", function(m)
    T.eq(m.budget.tier, "T3_full")
    T.eq(m.budget.storage_mode, "ram")
    T.eq(m.device.wear_class, "medium")
    T.eq(m.device.switch_arch, "dsa")
    T.eq(m.caps.fw.subcaps.backend, "fw4")
    T.eq(m.caps.fw.subcaps.wed, true)
    T.eq(m.caps.flows.status, "native")
    T.eq(m.caps.flows.subcaps.nlbwmon, true)
    T.eq(m.device.pkg_mgr.manager, "apk")
    T.eq(m.caps.storage.subcaps.zram, true)
    T.eq(m.caps.sensors.subcaps.psi, true)
    T.same(m.caps.wifi.subcaps.drivers, { "mt7915e" })
    T.eq(m.caps.wifi_caps.subcaps.max_std, "ax")
    T.eq(m.caps.wifi_caps.subcaps.rrm_11k, true)
    T.eq(m.caps.wifi_caps.subcaps.wnm_11v, true)
    T.eq(m.caps.wifi_caps.subcaps.ft_11r, true)
    T.eq(sys.exists("/sys/fs/pstore/dmesg-ramoops-0"), true)
  end)
end)

T.test("matrix: x86-4gb-nowifi-multinic hides Wi-Fi UI and enables flash + fans", function()
  with_fixture("x86-4gb-nowifi-multinic", function(m)
    T.eq(m.budget.tier, "T4_workstation")
    T.eq(m.budget.storage_mode, "flash")
    T.eq(m.device.wear_class, "low")
    T.eq(m.device.switch_arch, "multi_nic")
    T.eq(m.caps.fw.subcaps.backend, "fw4")
    T.eq(m.device.pkg_mgr.manager, "apk")
    T.eq(m.caps.wifi.status, "unsupported")
    T.eq(m.caps.wifi_caps.status, "unsupported")
    T.eq(m.caps.sensors.subcaps.hwmon_temps, true)
    T.eq(m.caps.sensors.subcaps.fans, true)
    local nav = by_id(m.ui.nav)
    local tiles = by_id(m.ui.dash_tiles)
    local acts = by_id(m.ui.device_actions)
    local mets = by_id(m.ui.metrics_sections)
    T.eq(nav.radios.mode, "hide")
    T.eq(nav.channels.mode, "hide")
    T.eq(tiles.cardW.mode, "hide")
    T.eq(acts.kick.mode, "hide")
    T.eq(mets.fans.mode, "show")
  end)
end)

T.test("matrix: wifi7-triband-6g-mlo detects 6GHz, EHT320, MLO, mesh & k/v/r", function()
  with_fixture("wifi7-triband-6g-mlo", function(m)
    T.eq(m.budget.tier, "T4_workstation")
    T.eq(m.budget.storage_mode, "ram")
    T.eq(m.device.switch_arch, "dsa")
    T.eq(m.caps.fw.subcaps.backend, "fw4")
    T.eq(m.caps.fw.subcaps.wed, true)
    T.eq(m.device.pkg_mgr.manager, "apk")
    T.same(m.caps.wifi.subcaps.drivers, { "mt7996e" })
    local wc = m.caps.wifi_caps.subcaps
    T.eq(wc.band_6g, true)
    T.eq(wc.mlo, true)
    T.eq(wc.max_std, "be")
    T.eq(wc.max_width_mhz, 320)
    T.eq(wc.mesh_11s, true)
    T.eq(wc.rrm_11k, true)
    T.eq(wc.wnm_11v, true)
    T.eq(wc.ft_11r, true)
    T.eq(m.caps.mesh.status, "native")
    T.eq(m.caps.mesh.subcaps.mesh_11s, true)
  end)
end)

T.test("matrix: wwan-5g-mm-glinet detects GL.iNet fork, ModemManager, mwan3 & tailscale", function()
  with_fixture("wwan-5g-mm-glinet", function(m)
    T.eq(m.budget.tier, "T3_full")
    T.eq(m.budget.storage_mode, "ram")
    T.eq(m.device.distro.fork, "glinet")
    T.eq(m.device.distro.id, "glinet")
    T.eq(m.device.switch_arch, "single_nic_vlan")
    T.eq(m.caps.fw.subcaps.backend, "fw4")
    T.eq(m.device.pkg_mgr.manager, "opkg")
    T.eq(m.caps.modem.status, "native")
    T.eq(m.caps.modem.subcaps.proto, "modemmanager")
    T.eq(m.caps.modem.subcaps.usb_net, true)
    T.eq(m.caps.vpn.status, "native")
    T.eq(m.caps.vpn.subcaps.tailscale, true)
    T.eq(m.caps.vpn.subcaps.mwan3, true)
    T.eq(m.caps.vpn.subcaps.wireguard, true)
  end)
end)

T.test("matrix: pppoe-sqm-adguard-conflict flags offload_qos_conflict and acct_off", function()
  with_fixture("pppoe-sqm-adguard-conflict", function(m)
    T.eq(m.budget.tier, "T3_full")
    T.eq(m.budget.storage_mode, "ram")
    T.eq(m.device.switch_arch, "dsa")
    T.eq(m.caps.fw.subcaps.backend, "fw4")
    T.eq(m.device.pkg_mgr.manager, "opkg")
    T.ok(list_contains(m.caps.net.subcaps.wan_kinds, "pppoe"), "pppoe wan kind")
    T.eq(m.caps.qos.status, "degraded")
    T.eq(m.caps.qos.why, "offload_qos_conflict")
    T.eq(m.caps.qos.subcaps.engine, "sqm")
    T.eq(m.caps.qos.subcaps.qdisc, "cake")
    T.eq(m.caps.qos.subcaps.offload_conflict, true)
    T.eq(m.caps.flows.status, "degraded")
    T.eq(m.caps.flows.why, "acct_off")
    T.eq(m.caps.flows.subcaps.conntrack_acct, false)
    local res = m.caps.dns.subcaps.active_resolvers
    T.ok(list_contains(res, "adguard"), "adguard resolver")
    T.ok(list_contains(res, "dnsmasq"), "dnsmasq resolver")
    T.ok(list_contains(res, "unbound"), "unbound resolver")
    T.eq(m.caps.dns.subcaps.banip, true)
    T.eq(m.caps.adblock.src, "adguard")
  end)
end)
