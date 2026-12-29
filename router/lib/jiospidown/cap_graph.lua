-- jiospidown/cap_graph: Multi-signal weighted capability DAG, circuit breaker, self-healing cache,
-- apk/opkg-aware install hints, and dynamic capabilities.v1 UI manifest builder.
-- Strictly Lua 5.1 safe (no \xHH, no goto, no //, no OS calls outside sys.lua).
local sys = require "jiospidown.sys"
local budget = require "jiospidown.budget"
local platform = require "jiospidown.platform"
local json = sys.json

local M = {
  SCHEMA_V = 1,
  CACHE_FILE = "/caps.cache.json",
  GLOBAL_BUDGET_S = 12,
  APK_SAFETY_NOTE = "Never run 'apk upgrade' on OpenWrt 25.12; install single packages or use sysupgrade/owut.",
}

M.PKG_MAP = {
  iw           = { apk = "iw",            opkg = "iw" },
  iwinfo       = { apk = "iwinfo",        opkg = "iwinfo" },
  tcpdump      = { apk = "tcpdump-mini",  opkg = "tcpdump-mini" },
  conntrack    = { apk = "conntrack",     opkg = "conntrack" },
  bridge       = { apk = "ip-bridge",     opkg = "ip-bridge" },
  ethtool      = { apk = "ethtool",       opkg = "ethtool" },
  nlbwmon      = { apk = "nlbwmon",       opkg = "nlbwmon" },
  ca_certs     = { apk = "ca-bundle",     opkg = "ca-bundle" },
  wpad_full    = { apk = "wpad-mbedtls",  opkg = "wpad-mbedtls", replaces = "wpad-basic-mbedtls", warn = "Replaces wpad-basic; avoid bulk apk upgrade." },
  dnsmasq_full = { apk = "dnsmasq-full",  opkg = "dnsmasq-full", replaces = "dnsmasq" },
  sqm          = { apk = "sqm-scripts",   opkg = "sqm-scripts" },
  smartctl     = { apk = "smartmontools", opkg = "smartmontools" },
  lldpd        = { apk = "lldpd",         opkg = "lldpd" },
  wireguard    = { apk = "wireguard-tools", opkg = "wireguard-tools" },
  stubby       = { apk = "stubby",        opkg = "stubby" },
}

-- Pure deterministic Lua 5.1 FNV-1a-like hash (returns 8-hex string without 5.2+ bitwise ops)
function M.fnv1a(s)
  s = tostring(s or "")
  local h = 2166136261
  local bxor = sys.bit and sys.bit.bxor or function(a, b)
    local r, p = 0, 1
    while a > 0 or b > 0 do
      local ba, bb = a % 2, b % 2
      if ba ~= bb then r = r + p end
      a, b, p = math.floor(a / 2), math.floor(b / 2), p * 2
    end
    return r
  end
  for i = 1, #s do
    h = bxor(h, s:byte(i))
    if h < 0 then h = h + 4294967296 end
    -- Multiply mod 2^32 using 16-bit split to stay exact on Lua 5.1 & OpenWrt LNUM
    local lo = math.floor(h) % 65536
    local hi = math.floor(h / 65536) % 65536
    local prod = (lo * 16777619) + ((hi * 16777619) % 65536) * 65536
    h = prod % 4294967296
  end
  return string.format("%04x%04x", math.floor(h / 65536) % 65536, math.floor(h) % 65536)
end

-- Evaluate weighted multi-signal evidence deterministically into [0.0, 1.0]
function M.score_signals(signals)
  if type(signals) ~= "table" or #signals == 0 then return 0.0 end
  local sum_pos, max_pos, sum_neg = 0, 0, 0
  for _, sg in ipairs(signals) do
    local w = tonumber(sg.weight) or 0
    local present = sg.present == true
    if sg.hard_req == true and not present then
      return 0.0
    end
    if w > 0 then
      max_pos = max_pos + w
      if present then sum_pos = sum_pos + w end
    elseif w < 0 and present then
      sum_neg = sum_neg + math.abs(w)
    end
  end
  if max_pos <= 0 then return 0.0 end
  local c = (sum_pos - sum_neg) / max_pos
  if c < 0 then c = 0 elseif c > 1 then c = 1 end
  return math.floor(c * 100 + 0.5) / 100
end

-- Topological sort (Kahn's algorithm) with deterministic alphabetical tie-breaking & cycle guard
function M.topo_sort(nodes)
  local by_id, indeg, adj = {}, {}, {}
  local ids = {}
  for _, n in ipairs(nodes or {}) do
    by_id[n.id] = n
    indeg[n.id] = 0
    adj[n.id] = {}
    ids[#ids + 1] = n.id
  end
  table.sort(ids)
  for _, id in ipairs(ids) do
    for _, dep in ipairs(by_id[id].deps or {}) do
      if by_id[dep] then
        indeg[id] = indeg[id] + 1
        local list = adj[dep]
        list[#list + 1] = id
      end
    end
  end
  local queue, out = {}, {}
  for _, id in ipairs(ids) do
    if indeg[id] == 0 then queue[#queue + 1] = id end
  end
  while #queue > 0 do
    table.sort(queue)
    local cur = table.remove(queue, 1)
    out[#out + 1] = by_id[cur]
    for _, nxt in ipairs(adj[cur]) do
      indeg[nxt] = indeg[nxt] - 1
      if indeg[nxt] == 0 then queue[#queue + 1] = nxt end
    end
  end
  if #out ~= #ids then
    return nil, "cycle_detected"
  end
  return out
end

-- Build package-manager-aware install_hint (never hardcodes opkg vs apk)
function M.install_hint(pkg_key, pkg_mgr)
  local entry = M.PKG_MAP[pkg_key]
  if not entry then return nil end
  local mgr = pkg_mgr and pkg_mgr.manager or "none"
  if mgr == "none" then return nil end
  local pkg_name = entry[mgr]
  if not pkg_name then return nil end
  local blocked = nil
  if pkg_mgr.writable == false then
    blocked = "read_only_fs"
  elseif pkg_mgr.free_bytes and pkg_mgr.free_bytes < 2 * 1024 * 1024 then
    blocked = "low_flash"
  end
  return {
    pkg = pkg_name,
    cmd = platform.install_cmd(mgr, pkg_name),
    manager = mgr,
    consent = "install:" .. pkg_name,
    replaces = entry.replaces,
    blocked_reason = blocked,
    safety_note = mgr == "apk" and M.APK_SAFETY_NOTE or entry.warn,
  }
end

-- Per-probe circuit breaker (3 fails -> open 60s exponential up to 1h -> half_open trial)
function M.cb_allow(cb_entry, now)
  if not cb_entry or cb_entry.state == "closed" then return true, "closed" end
  now = tonumber(now) or 0
  if cb_entry.state == "open" then
    local cd = tonumber(cb_entry.cooldown_s) or 60
    if (now - (tonumber(cb_entry.opened_at) or 0)) >= cd then
      cb_entry.state = "half_open"
      return true, "half_open"
    end
    return false, "open"
  end
  return true, cb_entry.state or "half_open"
end

function M.cb_record(cb_entry, ok, now)
  local e = cb_entry or { state = "closed", fails = 0, opened_at = 0, cooldown_s = 60 }
  now = tonumber(now) or 0
  if ok then
    e.state = "closed"
    e.fails = 0
    e.opened_at = 0
    e.cooldown_s = 60
    return e
  end
  e.fails = (tonumber(e.fails) or 0) + 1
  if e.fails >= 3 then
    local exp = e.fails - 3
    if exp > 6 then exp = 6 end
    e.state = "open"
    e.opened_at = now
    e.cooldown_s = math.min(3600, 60 * (2 ^ exp))
  end
  return e
end

-- Check per-domain cache validity against boot_id, pkg_db_mtime, cfg_hash, usb_sig & TTL
function M.cache_valid(entry, meta, now)
  if type(entry) ~= "table" or type(meta) ~= "table" then return false end
  if entry.boot_id ~= meta.boot_id then return false end
  local inv = entry.invalidated_by or {}
  if inv.pkg and entry.pkg_db_mtime ~= meta.pkg_db_mtime then return false end
  if inv.cfg and entry.cfg_hash ~= meta.cfg_hash then return false end
  if inv.usb and entry.usb_sig ~= meta.usb_sig then return false end
  local ttl = tonumber(entry.ttl_s) or 300
  if ((tonumber(now) or 0) - (tonumber(entry.ts) or 0)) >= ttl then return false end
  return true
end

-- Compute dynamic UI layout manifest from resolved caps + budget (zero dead buttons / empty charts)
function M.build_ui_manifest(caps, bud)
  caps = caps or {}
  bud = bud or {}
  local function st_of(id)
    local c = caps[id]
    return c and c.status or "missing"
  end
  local function mode_for(id, opts)
    opts = opts or {}
    local st = st_of(id)
    if st == "native" then return "show", nil end
    if st == "degraded" then return "degraded", (caps[id] and caps[id].badge) or "Limited" end
    if st == "fallback" then return "degraded", (caps[id] and caps[id].src) or "Fallback" end
    if st == "budget_disabled" then return opts.hide_on_budget and "hide" or "budget_disabled", "Paused (RAM)" end
    if st == "missing" then
      if opts.cta then return "cta", nil end
      return "hide", nil
    end
    return "hide", nil
  end
  local function nav_item(id, label, slot, cap_id, opts)
    local mode, badge = "show", nil
    if cap_id then mode, badge = mode_for(cap_id, opts) end
    local cta = (mode == "cta" and opts and opts.cta) or nil
    return { id = id, label = label, slot = slot, mode = mode, badge = badge, cap = cap_id, cta = cta }
  end

  local nav = {
    nav_item("dash",     "Home",     "primary"),
    nav_item("ins",      "Insights", "primary"),
    nav_item("radios",   "Radios",   "primary", "wifi",     { hide_on_missing = true }),
    nav_item("channels", "Channels", "more",    "wifi_caps",{ hide_on_missing = true }),
    nav_item("clients",  "Devices",  "primary"),
    nav_item("metrics",  "Metrics",  "more",    "sensors"),
    nav_item("topo",     "Topology", "more",    "net"),
    nav_item("flows",    "Live",     "more",    "flows"),
    nav_item("vpn",      "VPN",      "more",    "vpn",      { hide_on_missing = true }),
    nav_item("mesh",     "Mesh",     "more",    "mesh",     { hide_on_missing = true }),
    nav_item("voice",    "Voice",    "more",    "voice",    { hide_on_missing = true }),
    nav_item("map",      "Map",      "more",    "geo",      { cta = "download_geo" }),
    nav_item("logs",     "Logs",     "more"),
    nav_item("settings", "Settings", "footer"),
  }

  local dash_tiles = {
    { id = "cardR",    mode = "show" },
    { id = "cardW",    mode = (mode_for("wifi", { hide_on_missing = true })), cap = "wifi" },
    { id = "cardA",    mode = (mode_for("adblock", { hide_on_budget = false })), cap = "adblock" },
    { id = "cardQos",  mode = (mode_for("qos", { hide_on_missing = true })), cap = "qos" },
    { id = "vpnStrip", mode = (mode_for("vpn", { hide_on_missing = true })), cap = "vpn" },
  }

  local sens = caps.sensors and caps.sensors.subcaps or {}
  local stor = caps.storage and caps.storage.subcaps or {}
  local metrics_sections = {
    { id = "cpu_mem",   mode = "show" },
    { id = "thermal",   mode = (sens.thermal_zones or sens.hwmon_temps) and "show" or "hide", cap = "sensors.thermal_zones" },
    { id = "fans",      mode = sens.fans and "show" or "hide", cap = "sensors.fans" },
    { id = "zram",      mode = stor.zram and "show" or "hide", cap = "storage.zram" },
    { id = "psi",       mode = sens.psi and "show" or "hide", cap = "sensors.psi" },
    { id = "top_procs", mode = bud.top_procs and "show" or "budget_disabled", badge = bud.top_procs and nil or "Paused (RAM)", cap = "budget.top_procs" },
  }

  local settings_cards = {
    { id = "sRouter",  mode = "show" },
    { id = "sRes",     mode = "show" },
    { id = "sSwitch",  mode = (mode_for("switch", { hide_on_missing = true })), cap = "switch" },
    { id = "sShield",  mode = (mode_for("fw")), cap = "fw" },
    { id = "sDdns",    mode = "show", cap = "net" },
    { id = "sUplinks", mode = "show", cap = "net" },
    { id = "sNas",     mode = (mode_for("nas", { hide_on_missing = true })), cap = "nas" },
    { id = "sModem",   mode = (mode_for("modem", { hide_on_missing = true })), cap = "modem" },
    { id = "sAd",      mode = (mode_for("adblock")), cap = "adblock" },
    { id = "sTools",   mode = "show", cap = "tools" },
    { id = "sCaps",    mode = "show" },
  }

  local tools_sc = caps.tools and caps.tools.subcaps or {}
  local fw_sc = caps.fw and caps.fw.subcaps or {}
  local wifi_sc = caps.wifi and caps.wifi.subcaps or {}
  local device_actions = {
    { id = "rename",  mode = "show" },
    { id = "block",   mode = fw_sc.block_mac and "show" or "hide", cap = "fw.block_mac" },
    { id = "kick",    mode = wifi_sc.kick and "show" or "hide", cap = "wifi.kick" },
    { id = "wake",    mode = (st_of("switch") ~= "unsupported") and "show" or "hide", cap = "switch" },
    { id = "capture", mode = tools_sc.capture_tcpdump and "show" or "cta", cap = "tools.capture_tcpdump", cta = (not tools_sc.capture_tcpdump) and "install:tcpdump-mini" or nil },
  }

  return {
    nav = nav,
    dash_tiles = dash_tiles,
    metrics_sections = metrics_sections,
    settings_cards = settings_cards,
    device_actions = device_actions,
  }
end

-- Helper to wrap a probe call with xpcall + circuit breaker + timing
local function run_node(node, ctx, cache, cb, meta, now, force)
  local prev = cache and cache[node.id]
  if not force and M.cache_valid(prev, meta, now) then
    return prev, false
  end
  local cbe = cb[node.id]
  local ok_cb, cb_state = M.cb_allow(cbe, now)
  if not ok_cb then
    return {
      status = "degraded", confidence = 0, src = nil, provider = node.id,
      why = "probe_circuit_open", why_text = "Probe temporarily skipped after repeated failures.",
      deps = node.deps or {}, cost_ms = 0, ram_kb = 0, ttl_s = 60, subcaps = {}, signals = {},
      cb_state = cb_state,
    }, false
  end
  local t0 = sys.now and sys.now() or now
  local ok, res = xpcall(function() return node.probe(ctx) end, function(e) return tostring(e) end)
  local t1 = sys.now and sys.now() or now
  local cost_ms = math.max(0, math.floor((t1 - t0) * 1000 + 0.5))
  local valid = ok and type(res) == "table" and type(res.status) == "string"
  cb[node.id] = M.cb_record(cbe, valid, now)
  if not valid then
    return {
      status = "degraded", confidence = 0, src = nil, provider = node.id,
      why = ok and "bad_probe_return" or "probe_error",
      why_text = tostring(res):sub(1, 160),
      deps = node.deps or {}, cost_ms = cost_ms, ram_kb = 0, ttl_s = 60,
      subcaps = {}, signals = {}, ts = now, boot_id = meta.boot_id,
    }, true
  end
  res.deps = res.deps or node.deps or {}
  res.cost_ms = res.cost_ms or cost_ms
  res.ram_kb = res.ram_kb or 0
  res.ttl_s = res.ttl_s or node.ttl_s or 300
  res.invalidated_by = res.invalidated_by or node.invalidated_by or { pkg = true, cfg = true }
  res.subcaps = type(res.subcaps) == "table" and res.subcaps or {}
  res.signals = type(res.signals) == "table" and res.signals or {}
  if res.confidence == nil then res.confidence = M.score_signals(res.signals) end
  res.ts = now
  res.boot_id = meta.boot_id
  res.pkg_db_mtime = meta.pkg_db_mtime
  res.cfg_hash = meta.cfg_hash
  res.usb_sig = meta.usb_sig
  return res, true
end

local function load_mod(name)
  local ok, m = pcall(require, "jiospidown.probes." .. name)
  if ok and type(m) == "table" then return m end
  return nil
end

local function cfg_fingerprint()
  local files = {
    "/etc/config/network", "/etc/config/wireless", "/etc/config/firewall",
    "/etc/config/dhcp", "/etc/config/sqm", "/etc/config/mwan3", "/etc/config/jiospidown",
  }
  local parts = {}
  for _, p in ipairs(files) do
    local st = sys.stat and sys.stat(p) or nil
    if st then parts[#parts + 1] = p .. ":" .. tostring(st.mtime or 0) .. ":" .. tostring(st.size or 0) end
  end
  return M.fnv1a(table.concat(parts, "|"))
end

local function usb_signature()
  local devs = sys.ls and sys.ls("/sys/bus/usb/devices") or {}
  table.sort(devs)
  local mounts = (sys.readf("/proc/mounts") or ""):match("[^\n]*") or ""
  return M.fnv1a(table.concat(devs, ",") .. "|" .. tostring(#mounts))
end

local function default_nodes()
  local rt = load_mod("runtime_env")
  local ds = load_mod("distro_id")
  local sw = load_mod("switch_topo")
  local wi = load_mod("wifi_iwinfo")
  local wc = load_mod("wifi_caps")
  local qp = load_mod("qos_probe")
  local vp = load_mod("vpn_probe")
  local de = load_mod("dns_extras")
  local mp = load_mod("modem_probe")

  local function safe_wrap(id, deps, mod, ttl, inv)
    return {
      id = id, deps = deps, ttl_s = ttl or 300, invalidated_by = inv or { pkg = true, cfg = true },
      probe = function(ctx)
        if mod and type(mod.probe) == "function" then return mod.probe(ctx) end
        return { status = "missing", confidence = 0, why = "probe_not_installed", subcaps = {}, signals = {} }
      end,
    }
  end

  return {
    safe_wrap("runtime", {}, rt, 3600, {}),
    safe_wrap("distro", { "runtime" }, ds, 3600, {}),
    {
      id = "pkg_mgr", deps = { "runtime", "distro" }, ttl_s = 600, invalidated_by = { pkg = true },
      probe = function(ctx)
        local p = platform.open({ sys = sys, cfg = ctx.cfg })
        local db = p.db_path and sys.stat and sys.stat(p.db_path) or nil
        local sigs = {
          { key = "pkg_bin", source = "path", weight = 1.0, present = p.manager ~= "none", hard_req = true },
        }
        return {
          status = p.manager ~= "none" and "native" or "unsupported",
          src = p.manager, provider = "platform",
          why = p.manager == "none" and "no_pkg_manager" or nil,
          signals = sigs,
          subcaps = {
            manager = p.manager, db_path = p.db_path, db_mtime = db and db.mtime or 0,
            writable = p.writable ~= false, safety_note = p.safety_note,
          },
        }
      end,
    },
    {
      id = "system", deps = { "runtime" }, ttl_s = 600, invalidated_by = {},
      probe = function(ctx)
        local meminfo = sys.readf("/proc/meminfo") or ""
        local tot_kb = tonumber(meminfo:match("MemTotal:%s*(%d+)")) or 0
        local av_kb = tonumber(meminfo:match("MemAvailable:%s*(%d+)")) or tonumber(meminfo:match("MemFree:%s*(%d+)")) or tot_kb
        local cpus = 0
        for _ in (sys.readf("/proc/cpuinfo") or ""):gmatch("processor%s*:") do cpus = cpus + 1 end
        if cpus == 0 then cpus = 1 end
        local model = (sys.readf("/tmp/sysinfo/model") or sys.readf("/proc/device-tree/model") or sys.readf("/sys/class/dmi/id/product_name") or ""):gsub("%z", ""):gsub("^%s+", ""):gsub("%s+$", "")
        local board = (sys.readf("/tmp/sysinfo/board_name") or ""):gsub("^%s+", ""):gsub("%s+$", "")
        local sigs = {
          { key = "proc_meminfo", source = "procfs", weight = 0.6, present = tot_kb > 0, hard_req = true },
          { key = "board_model", source = "sysinfo", weight = 0.4, present = model ~= "" or board ~= "" },
        }
        return {
          status = tot_kb > 0 and "native" or "degraded", src = "procfs", provider = "system",
          signals = sigs,
          subcaps = {
            model = model ~= "" and model or "OpenWrt Router",
            board_name = board ~= "" and board or nil,
            ram_bytes = tot_kb * 1024, mem_avail_bytes = av_kb * 1024, cpus = cpus,
          },
        }
      end,
    },
    {
      id = "storage", deps = { "system" }, ttl_s = 300, invalidated_by = { usb = true },
      probe = function()
        local mounts = sys.readf("/proc/mounts") or ""
        local root_fs = mounts:match("%S+%s+/%s+(%S+)") or "unknown"
        local ov_fs = mounts:match("%S+%s+/overlay%s+(%S+)") or root_fs
        local usb_present = mounts:find("/mnt/", 1, true) ~= nil
        local has_nvme = mounts:find("/dev/nvme", 1, true) ~= nil or mounts:find("/dev/mmcblk", 1, true) ~= nil
        local zram = sys.exists and sys.exists("/dev/zram0") or false
        local st = sys.statvfs and (sys.statvfs("/overlay") or sys.statvfs("/")) or nil
        local wear = budget.wear_class(ov_fs, ov_fs == "tmpfs" or ov_fs == "ramfs", has_nvme)
        return {
          status = "native", src = "procfs", provider = "storage",
          signals = { { key = "proc_mounts", source = "procfs", weight = 1.0, present = mounts ~= "" } },
          subcaps = {
            root_fstype = ov_fs, wear_class = wear, usb_present = usb_present,
            nvme_or_emmc = has_nvme, zram = zram, flash_free_bytes = st and st.free or 0,
          },
        }
      end,
    },
    safe_wrap("switch", { "runtime" }, sw, 600, { cfg = true, usb = true }),
    {
      id = "fw", deps = { "runtime", "pkg_mgr" }, ttl_s = 300, invalidated_by = { pkg = true, cfg = true },
      probe = function(ctx)
        local nft_mod = load_mod("fw_nft")
        local ipt_mod = load_mod("fw_iptables")
        local nft_s, ipt_s = 0, 0
        if nft_mod then local ok_n, v = pcall(nft_mod.detect, ctx); if ok_n then nft_s = tonumber(v) or 0 end end
        if ipt_mod then local ok_i, v = pcall(ipt_mod.detect, ctx); if ok_i then ipt_s = tonumber(v) or 0 end end
        local nft_tables = sys.run_for and (sys.run_for("nft list tables 2>/dev/null", 2) or "") or ""
        local fw4 = nft_tables:find("inet fw4", 1, true) ~= nil
        local backend = (fw4 or nft_s > 0) and (fw4 and "fw4" or "nft") or (ipt_s > 0 and "fw3" or "none")
        local wed = false
        for _, m in ipairs(sys.ls and sys.ls("/sys/module") or {}) do
          local v = sys.readf("/sys/module/" .. m .. "/parameters/wed_enable")
          if v and v:match("^[Yy1]") then wed = true; break end
        end
        local sigs = {
          { key = "nft_fw4", source = "nft", weight = 0.7, present = fw4 or nft_s > 0 },
          { key = "iptables_legacy", source = "path", weight = 0.3, present = not fw4 and ipt_s > 0 },
        }
        return {
          status = backend ~= "none" and "native" or "missing", src = backend, provider = (fw4 or nft_s > 0) and "fw_nft" or "fw_iptables",
          why = backend == "none" and "no_firewall_backend" or nil, signals = sigs,
          subcaps = { backend = backend, wed = wed, block_mac = backend ~= "none" },
        }
      end,
    },
    {
      id = "net", deps = { "system", "runtime" }, ttl_s = 300, invalidated_by = { cfg = true },
      probe = function()
        local ifs = sys.ls and sys.ls("/sys/class/net") or {}
        local has_any = #ifs > 0
        local uci_net = sys.uci_show and (sys.uci_show("network") or "") or ""
        local kinds = {}
        if uci_net:find("proto='pppoe'", 1, true) then kinds[#kinds + 1] = "pppoe" end
        if uci_net:find("proto='dhcp'", 1, true) then kinds[#kinds + 1] = "dhcp" end
        if uci_net:find("proto='dhcpv6'", 1, true) then kinds[#kinds + 1] = "dhcpv6" end
        if uci_net:find("proto='464xlat'", 1, true) or uci_net:find("clat", 1, true) then kinds[#kinds + 1] = "464xlat" end
        if uci_net:find("proto='map'", 1, true) then kinds[#kinds + 1] = "map" end
        if uci_net:find("proto='dslite'", 1, true) then kinds[#kinds + 1] = "dslite" end
        return {
          status = has_any and "native" or "degraded", src = "sysfs+uci", provider = "net",
          signals = { { key = "net_ifaces", source = "sysfs", weight = 1.0, present = has_any } },
          subcaps = { wan_kinds = kinds, if_count = #ifs },
        }
      end,
    },
    safe_wrap("wifi", { "system", "runtime" }, wi, 300, { cfg = true, usb = true }),
    safe_wrap("wifi_caps", { "wifi", "pkg_mgr" }, wc, 600, { pkg = true, cfg = true }),
    safe_wrap("qos", { "fw", "net" }, qp, 300, { pkg = true, cfg = true }),
    safe_wrap("vpn", { "net", "fw" }, vp, 180, { pkg = true, cfg = true }),
    safe_wrap("dns", { "runtime", "pkg_mgr" }, de, 180, { pkg = true, cfg = true }),
    safe_wrap("modem", { "net", "storage" }, mp, 300, { usb = true, cfg = true }),
    {
      id = "sensors", deps = { "system", "storage" }, ttl_s = 300, invalidated_by = {},
      probe = function()
        local tz = #(sys.ls and sys.ls("/sys/class/thermal") or {}) > 0
        local hw = #(sys.ls and sys.ls("/sys/class/hwmon") or {}) > 0
        local fans = false
        for _, h in ipairs(sys.ls and sys.ls("/sys/class/hwmon") or {}) do
          if sys.exists and sys.exists("/sys/class/hwmon/" .. h .. "/fan1_input") then fans = true; break end
        end
        local psi = sys.exists and sys.exists("/proc/pressure/memory") or false
        return {
          status = (tz or hw or psi) and "native" or "degraded", src = "sysfs", provider = "sensors",
          signals = {
            { key = "thermal_zone", source = "sysfs", weight = 0.5, present = tz },
            { key = "hwmon", source = "sysfs", weight = 0.3, present = hw },
            { key = "psi", source = "procfs", weight = 0.2, present = psi },
          },
          subcaps = { thermal_zones = tz, hwmon_temps = hw, fans = fans, psi = psi },
        }
      end,
    },
    {
      id = "nas", deps = { "storage" }, ttl_s = 300, invalidated_by = { usb = true },
      probe = function()
        local mounts = sys.readf("/proc/mounts") or ""
        local usb_drv = mounts:find("/mnt/", 1, true) ~= nil
        local smb = (sys.exists and (sys.exists("/etc/init.d/ksmbd") or sys.exists("/etc/init.d/samba4"))) or false
        local dlna = (sys.exists and sys.exists("/etc/init.d/minidlna")) or false
        if not usb_drv and not smb and not dlna then
          return { status = "unsupported", confidence = 0, why = "no_nas_storage", subcaps = {}, signals = {} }
        end
        return {
          status = usb_drv and "native" or "degraded", src = "procfs", provider = "nas",
          signals = { { key = "usb_mount", source = "procfs", weight = 1.0, present = usb_drv } },
          subcaps = { usb_drives = usb_drv, smb = smb, minidlna = dlna },
        }
      end,
    },
    {
      id = "flows", deps = { "fw", "net" }, ttl_s = 180, invalidated_by = { pkg = true },
      probe = function()
        local ct = sys.exists and sys.exists("/proc/net/nf_conntrack") or false
        local acct = (sys.readf("/proc/sys/net/netfilter/nf_conntrack_acct") or ""):match("^1") ~= nil
        local nlbw = sys.has_bin and sys.has_bin("nlbwmon") or false
        local status = (ct and (acct or nlbw)) and "native" or (ct and "degraded" or "missing")
        return {
          status = status, src = nlbw and "nlbwmon+conntrack" or (ct and "conntrack" or nil),
          why = (ct and not acct and not nlbw) and "acct_off" or (not ct and "no_conntrack" or nil),
          signals = {
            { key = "conntrack", source = "procfs", weight = 0.5, present = ct, hard_req = true },
            { key = "conntrack_acct", source = "sysctl", weight = 0.3, present = acct },
            { key = "nlbwmon", source = "path", weight = 0.2, present = nlbw },
          },
          subcaps = { conntrack_read = ct, conntrack_acct = acct, nlbwmon = nlbw },
        }
      end,
    },
    {
      id = "adblock", deps = { "dns", "fw", "storage" }, ttl_s = 300, invalidated_by = { pkg = true },
      probe = function(ctx)
        local bud = ctx.budget or {}
        if bud.adblock_mode == "budget_disabled" then
          return { status = "budget_disabled", confidence = 0, why = "low_ram_tier", subcaps = {}, signals = {} }
        end
        local ag = (sys.exists and sys.exists("/etc/AdGuardHome.yaml")) or false
        local dm = (sys.has_bin and sys.has_bin("dnsmasq")) or false
        return {
          status = (ag or dm) and "native" or "missing", src = ag and "adguard" or (dm and "dnsmasq" or nil),
          why = (not ag and not dm) and "no_dns_blocker" or nil,
          signals = { { key = "blocker", source = "path", weight = 1.0, present = ag or dm } },
          subcaps = { engine = ag and "adguard" or (dm and "dnsmasq_hosts" or "none"), managed = not ag },
        }
      end,
    },
    {
      id = "mesh", deps = { "wifi_caps", "switch" }, ttl_s = 300, invalidated_by = { cfg = true },
      probe = function(ctx)
        local wc_res = ctx.results and ctx.results.wifi_caps
        local m11s = wc_res and wc_res.subcaps and wc_res.subcaps.mesh_11s == true
        local lldp = sys.has_bin and sys.has_bin("lldpcli") or false
        local w_st = ctx.results and ctx.results.wifi and ctx.results.wifi.status
        if w_st == "unsupported" and not lldp then
          return { status = "unsupported", confidence = 0, why = "no_wifi_or_lldp", subcaps = {}, signals = {} }
        end
        return {
          status = (m11s or lldp) and "native" or "degraded", src = m11s and "802.11s" or (lldp and "lldp" or "ping"),
          signals = {
            { key = "mesh_11s", source = "iw", weight = 0.6, present = m11s },
            { key = "lldp", source = "path", weight = 0.4, present = lldp },
          },
          subcaps = { mesh_11s = m11s, lldp = lldp },
        }
      end,
    },
    {
      id = "voice", deps = { "runtime" }, ttl_s = 600, invalidated_by = {},
      probe = function(ctx)
        local ok_v, V = pcall(require, "jiospidown.voice")
        local bin = ok_v and V.core_bin and V.core_bin(sys, ctx.cfg) or nil
        if not bin then
          return { status = "unsupported", confidence = 0, why = "voice_core_missing", why_text = "Optional jio-voice-core binary not installed.", subcaps = {}, signals = {} }
        end
        return { status = "native", src = "jio-voice-core", signals = { { key = "voice_bin", source = "path", weight = 1.0, present = true } }, subcaps = { binary = bin } }
      end,
    },
    {
      id = "geo", deps = { "storage" }, ttl_s = 600, invalidated_by = { usb = true },
      probe = function(ctx)
        local base = (ctx.cfg and ctx.cfg.base) or "/usr/lib/jiospidown"
        local has_geo = (sys.exists and (sys.exists(base .. "/geo.bin") or sys.exists("/etc/jiospidown/geo.bin"))) or false
        return {
          status = has_geo and "native" or "missing", src = has_geo and "geo.bin" or nil,
          why = not has_geo and "geo_missing" or nil,
          signals = { { key = "geo_bin", source = "path", weight = 1.0, present = has_geo, hard_req = true } },
          subcaps = { present = has_geo },
        }
      end,
    },
    {
      id = "tools", deps = { "runtime", "fw", "switch", "pkg_mgr" }, ttl_s = 300, invalidated_by = { pkg = true },
      probe = function(ctx)
        local cap = sys.has_bin and sys.has_bin("tcpdump") or false
        local eth = sys.has_bin and sys.has_bin("ethtool") or false
        local zp = sys.has_bin and sys.has_bin("nfqws") or false
        local sp = sys.has_bin and sys.has_bin("speedtest") or false
        local pm = ctx.results and ctx.results.pkg_mgr and ctx.results.pkg_mgr.subcaps or nil
        return {
          status = "native", src = "probe",
          signals = { { key = "tools_ok", source = "path", weight = 1.0, present = true } },
          install_hint = (not cap) and M.install_hint("tcpdump", pm) or nil,
          subcaps = { capture_tcpdump = cap, portspeed_ethtool = eth, zapret = zp, speedtest = sp },
        }
      end,
    },
  }
end

-- Execute full DAG, update cache, compute budget + capabilities.v1 manifest
function M.discover(ctx, opts)
  ctx = ctx or {}
  opts = opts or {}
  local now = sys.time and sys.time() or 0
  local run_dir = ctx.run or (ctx.cfg and ctx.cfg.run_dir) or "/tmp/jiospidown"
  local cache_path = run_dir .. M.CACHE_FILE
  local cache_doc = (not opts.force and sys.loadjson and sys.loadjson(cache_path, nil)) or { caps = {}, cb = {} }
  cache_doc.caps = type(cache_doc.caps) == "table" and cache_doc.caps or {}
  cache_doc.cb = type(cache_doc.cb) == "table" and cache_doc.cb or {}

  local bid = sys.boot_id and sys.boot_id() or "nobootid"
  local pm_obj = platform.open({ sys = sys, cfg = ctx.cfg })
  local pm_st = pm_obj.db_path and sys.stat and sys.stat(pm_obj.db_path) or nil
  local meta = {
    boot_id = bid,
    pkg_db_mtime = pm_st and pm_st.mtime or 0,
    cfg_hash = cfg_fingerprint(),
    usb_sig = usb_signature(),
  }

  local nodes = opts.nodes or default_nodes()
  local ordered, err = M.topo_sort(nodes)
  if not ordered then return nil, err end

  local results, dirty = {}, false
  local started = sys.now and sys.now() or now
  ctx.results = results
  for _, node in ipairs(ordered) do
    local elapsed = (sys.now and sys.now() or now) - started
    local entry, ran
    if elapsed >= (opts.budget_s or M.GLOBAL_BUDGET_S) and cache_doc.caps[node.id] then
      entry, ran = cache_doc.caps[node.id], false
      entry.why = entry.why or "scan_budget_exceeded"
    else
      entry, ran = run_node(node, ctx, cache_doc.caps, cache_doc.cb, meta, now, opts.force)
    end
    results[node.id] = entry
    cache_doc.caps[node.id] = entry
    if ran then dirty = true end
    -- Compute preliminary budget once system+storage finish so adblock/etc. see tier
    if node.id == "storage" then
      local sy = results.system and results.system.subcaps or {}
      local st = results.storage and results.storage.subcaps or {}
      ctx.budget = budget.compute({
        ram_bytes = sy.ram_bytes, cpus = sy.cpus,
        root_fstype = st.root_fstype, flash_free_bytes = st.flash_free_bytes,
        has_nvme_or_emmc = st.nvme_or_emmc,
      }, ctx.pressure, ctx.cfg)
    end
  end

  local sy = results.system and results.system.subcaps or {}
  local st = results.storage and results.storage.subcaps or {}
  local rt = results.runtime and results.runtime.subcaps or {}
  local ds = results.distro and results.distro.subcaps or {}
  local pm = results.pkg_mgr and results.pkg_mgr.subcaps or {}
  local sw = results.switch and results.switch.subcaps or {}
  local bud = ctx.budget or budget.compute({ ram_bytes = sy.ram_bytes, cpus = sy.cpus, root_fstype = st.root_fstype }, ctx.pressure, ctx.cfg)
  if dirty and not sys.replay and sys.writef then
    sys.writef(cache_path, json.stringify(cache_doc))
  end

  local manifest = {
    v = M.SCHEMA_V,
    generated_ts = now,
    boot_id = bid,
    ttl_s = 300,
    device = {
      model = sy.model or "OpenWrt Router",
      board_name = sy.board_name,
      arch = rt.arch,
      kernel = rt.kernel_ver,
      distro = ds,
      pkg_mgr = pm,
      ram_bytes = sy.ram_bytes or 0,
      mem_avail_bytes = sy.mem_avail_bytes or 0,
      cpus = sy.cpus or 1,
      switch_arch = sw.arch or "unknown",
      wear_class = st.wear_class or "medium",
    },
    budget = bud,
    caps = results,
    ui = M.build_ui_manifest(results, bud),
  }
  manifest.hash = "fnv:" .. M.fnv1a(json.stringify({ d = manifest.device, b = bud.tier, p = bud.pressure, c = results }))
  return manifest
end

return M
