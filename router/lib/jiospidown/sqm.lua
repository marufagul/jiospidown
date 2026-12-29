-- jiospidown/sqm: SQM / CAKE Bufferbloat Lab.
-- Clean-room OpenWrt shaping helper covering:
--   1. Link-layer overhead presets (Ethernet/IPoE/464XLAT, Fiber PPPoE+VLAN, VDSL PPPoE+PTM, 5G/FWA)
--   2. Bufferbloat grading (A+ through F) from idle vs loaded download/upload latency
--   3. CAKE kbit/s recommendation (90%-95% ceiling) with optional VoIP/SIP Voice Hub diffserv4 mode
--   4. Hardware/software flow offload and WED conflict detection with exact remediation
--   5. Strict UCI builder for sqm.jiospidown (allowlisted interface, tokens, and numeric bounds)
--   6. Snapshot/rollback via /sqm_backup.json so sqm_undo restores the prior UCI state cleanly
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local platform = require "jiospidown.platform"
local json = sys.json

local M = {
  STATE_FILE = "/sqm_state.json",
  BACKUP_FILE = "/sqm_backup.json",
  SECTION = "jiospidown",
  CONFIG_PATH = "/etc/config/sqm",
  INIT_PATH = "/etc/init.d/sqm",
  AUTORATE_PATHS = {
    "/etc/init.d/cake-autorate",
    "/root/cake-autorate/cake-autorate.sh",
    "/usr/share/cake-autorate/cake-autorate.sh",
  },
  WED_PARAM_PATHS = {
    "/sys/module/mt7915e/parameters/wed_enable",
    "/sys/module/mt7996e/parameters/wed_enable",
    "/sys/module/mt76_connac_lib/parameters/wed_enable",
  },
  PRESET_ORDER = { "ipoe_dhcp", "pppoe_vlan", "vdsl_pppoe", "cellular_5g" },
  OVERHEAD_PRESETS = {
    ipoe_dhcp = { label = "Ethernet / IPoE / 464XLAT", overhead = 22, mpu = 64 },
    pppoe_vlan = { label = "Fiber PPPoE + VLAN", overhead = 44, mpu = 84 },
    vdsl_pppoe = { label = "VDSL PPPoE + PTM", overhead = 34, mpu = 64 },
    cellular_5g = { label = "5G / FWA (variable rate)", overhead = 44, mpu = 84, autorate_hint = true },
  },
}

local VALID_SCRIPTS = {
  ["piece_of_cake.qos"] = true,
  ["layer_cake.qos"] = true,
}

local VALID_LINKLAYERS = {
  ethernet = true,
  atm = true,
  none = true,
}

local VALID_CAKE_TOKENS = {
  diffserv3 = true,
  diffserv4 = true,
  diffserv8 = true,
  besteffort = true,
  nat = true,
  ["dual-dsthost"] = true,
  ["dual-srchost"] = true,
  ["triple-isolate"] = true,
  ingress = true,
  wash = true,
  ["ack-filter"] = true,
  ["no-ack-filter"] = true,
  ["split-gso"] = true,
  ["no-split-gso"] = true,
}

local RESTORE_ALLOWED_KEYS = {
  enabled = true,
  interface = true,
  download = true,
  upload = true,
  qdisc = true,
  script = true,
  linklayer = true,
  overhead = true,
  linklayer_advanced = true,
  tcMPU = true,
  qdisc_advanced = true,
  squash_dscp = true,
  squash_ingress = true,
  ingress_ecn = true,
  egress_ecn = true,
  iqdisc_opts = true,
  eqdisc_opts = true,
  debug_logging = true,
  verbosity = true,
}

local function is_finite(n)
  return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
end

local function safe_if(v)
  if type(v) ~= "string" then return nil end
  local s = v:gsub("^%s+", ""):gsub("%s+$", "")
  if #s >= 2 and #s <= 15 and s:match("^[%w%.%-_]+$") and not s:match("^%-") then
    return s
  end
  return nil
end

local function safe_note(v)
  if v == nil or v == "" then return "" end
  if type(v) ~= "string" then return nil end
  local s = v:gsub("[%c<>\"]", ""):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 160)
  return s
end

local function safe_host(v)
  if v == nil or v == "" then return "1.1.1.1" end
  if type(v) ~= "string" then return nil end
  local s = v:gsub("^%s+", ""):gsub("%s+$", "")
  if #s >= 3 and #s <= 128 and s:match("^[%w%.%-:]+$") and not s:match("^%-") then
    return s
  end
  return nil
end

local function valid_cake_opts(opts)
  if opts == nil or opts == "" then return "" end
  if type(opts) ~= "string" or #opts > 120 or not opts:match("^[%w%- ]+$") then
    return nil
  end
  local cleaned = {}
  for tok in opts:gmatch("%S+") do
    if not VALID_CAKE_TOKENS[tok] then return nil end
    cleaned[#cleaned + 1] = tok
  end
  return table.concat(cleaned, " ")
end

local function median(nums)
  if type(nums) ~= "table" or #nums == 0 then return nil end
  local copy = {}
  for i = 1, #nums do copy[i] = nums[i] end
  table.sort(copy)
  local mid = math.floor((#copy + 1) / 2)
  if #copy % 2 == 1 then
    return U.r1(copy[mid])
  end
  return U.r1((copy[mid] + copy[mid + 1]) / 2)
end

local function uci_flag_on(text, key)
  if type(text) ~= "string" or text == "" then return false end
  for line in text:gmatch("[^\r\n]+") do
    local s = line:gsub("^%s+", ""):gsub("%s+$", "")
    if s ~= "" and s:sub(1, 1) ~= "#" then
      if s:match("%." .. key .. "='1'$") or s:match("%." .. key .. "=\"1\"$") or s:match("%." .. key .. "=1$") then
        return true
      end
      if s:match("^option%s+" .. key .. "%s+'1'$") or s:match("^option%s+" .. key .. "%s+\"1\"$") or s:match("^option%s+" .. key .. "%s+1$") then
        return true
      end
    end
  end
  return false
end

local function detect_wed_active()
  for _, p in ipairs(M.WED_PARAM_PATHS) do
    local v = (sys.readf(p) or ""):gsub("%s+$", ""):lower()
    if v == "y" or v == "1" then return true end
  end
  local bind = sys.readf("/sys/kernel/debug/ppe0/bind") or ""
  if bind:match("%S") then return true end
  return false
end

local function detect_autorate()
  for _, p in ipairs(M.AUTORATE_PATHS) do
    if sys.exists(p) then return true end
  end
  return false
end

local function preset_list()
  local out = {}
  for _, id in ipairs(M.PRESET_ORDER) do
    local p = M.OVERHEAD_PRESETS[id]
    if p then
      out[#out + 1] = {
        id = id,
        label = p.label,
        overhead = p.overhead,
        mpu = p.mpu,
        autorate_hint = p.autorate_hint == true,
      }
    end
  end
  return out
end

-- Grade bufferbloat from idle vs loaded download/upload latency (ms).
-- Thresholds: <5 A+, <15 A, <30 B, <60 C, <200 D, >=200 F.
function M.grade_bufferbloat(idle_ms, loaded_down_ms, loaded_up_ms)
  local idle = tonumber(idle_ms)
  local ldown = loaded_down_ms ~= nil and tonumber(loaded_down_ms) or nil
  local lup = loaded_up_ms ~= nil and tonumber(loaded_up_ms) or nil
  if not is_finite(idle) or idle < 0 then return nil, "bad_idle" end
  if ldown ~= nil and (not is_finite(ldown) or ldown < 0) then return nil, "bad_down" end
  if lup ~= nil and (not is_finite(lup) or lup < 0) then return nil, "bad_up" end
  if ldown == nil and lup == nil then return nil, "missing_loaded" end

  local down_d = ldown ~= nil and math.max(0, U.r1(ldown - idle)) or nil
  local up_d = lup ~= nil and math.max(0, U.r1(lup - idle)) or nil
  local worst
  if down_d ~= nil and up_d ~= nil then
    worst = math.max(down_d, up_d)
  else
    worst = down_d ~= nil and down_d or up_d
  end

  local grade, label
  if worst < 5 then
    grade, label = "A+", "Minimal latency increase under load"
  elseif worst < 15 then
    grade, label = "A", "Low latency increase under load"
  elseif worst < 30 then
    grade, label = "B", "Moderate latency increase under load"
  elseif worst < 60 then
    grade, label = "C", "Noticeable latency increase under load"
  elseif worst < 200 then
    grade, label = "D", "High latency spike under load"
  else
    grade, label = "F", "Severe bufferbloat under load"
  end

  return {
    grade = grade,
    down_delta_ms = down_d,
    up_delta_ms = up_d,
    worst_delta_ms = worst,
    summary = string.format("%s (+%.1f ms worst)", label, worst),
  }
end

-- Compute CAKE shaping parameters in kbit/s (90%-95% of measured Mbps).
function M.recommend(down_mbps, up_mbps, preset_id, opts)
  local dn = tonumber(down_mbps)
  local up = tonumber(up_mbps)
  if not is_finite(dn) or dn < 0.1 or dn > 10000 then return nil, "bad_down_mbps" end
  if not is_finite(up) or up < 0.1 or up > 10000 then return nil, "bad_up_mbps" end

  local pid = (preset_id == nil or preset_id == "") and "ipoe_dhcp" or tostring(preset_id)
  local preset = M.OVERHEAD_PRESETS[pid]
  if not preset then return nil, "unknown_preset" end

  opts = type(opts) == "table" and opts or {}
  local factor = preset.autorate_hint and 0.90 or 0.92
  if opts.factor ~= nil then
    local f = tonumber(opts.factor)
    if is_finite(f) then
      if f >= 90 and f <= 95 then f = f / 100 end
      if f >= 0.90 and f <= 0.95 then factor = f end
    end
  end

  local voice = opts.voice_priority == true
  local script = voice and "layer_cake.qos" or "piece_of_cake.qos"
  local eqdisc_opts = voice and "diffserv4 nat dual-srchost" or "besteffort nat dual-srchost"
  local iqdisc_opts = voice and "diffserv4 nat dual-dsthost ingress" or "besteffort nat dual-dsthost ingress"

  local note = safe_note(opts.autorate_note)
  if (note == nil or note == "") and preset.autorate_hint then
    note = "Variable link rate: consider pairing with cake-autorate to track changing throughput."
  end

  return {
    preset = pid,
    preset_label = preset.label,
    down_mbps = dn,
    up_mbps = up,
    factor = factor,
    down_kbit = math.floor(dn * 1000 * factor),
    up_kbit = math.floor(up * 1000 * factor),
    linklayer = "ethernet",
    overhead = preset.overhead,
    mpu = preset.mpu,
    qdisc = "cake",
    script = script,
    voice_priority = voice,
    diffserv = voice and "diffserv4" or "besteffort",
    eqdisc_opts = eqdisc_opts,
    iqdisc_opts = iqdisc_opts,
    squash_dscp = voice and 0 or 1,
    squash_ingress = voice and 0 or 1,
    autorate_hint = preset.autorate_hint == true,
    autorate_note = note ~= "" and note or nil,
  }
end

-- Flag flow offload or WED enabled alongside SQM (offloaded flows bypass CAKE).
function M.detect_offload_conflict(fw_uci, wed_active, sqm_enabled)
  local sw = uci_flag_on(fw_uci, "flow_offloading")
  local hw = uci_flag_on(fw_uci, "flow_offloading_hw")
  local wed = wed_active == true
  local enabled = sqm_enabled == true

  local active = {}
  if sw then active[#active + 1] = "software flow offloading" end
  if hw then active[#active + 1] = "hardware flow offloading" end
  if wed then active[#active + 1] = "WED wireless offload" end

  local has_offload = #active > 0
  local conflict = enabled and has_offload

  local steps = {}
  if sw or hw then
    steps[#steps + 1] = "uci set firewall.@defaults[0].flow_offloading='0'; uci set firewall.@defaults[0].flow_offloading_hw='0'; uci commit firewall; /etc/init.d/firewall restart"
  end
  if wed then
    steps[#steps + 1] = "Disable WED (set wed_enable=0 in the wireless driver module options under /etc/modules.d/ and reboot)"
  end

  local remediation = (#steps > 0) and table.concat(steps, " | ") or nil
  local summary = nil
  if conflict then
    summary = "Offloaded traffic bypasses CAKE shaping (" .. table.concat(active, ", ") .. ")."
  elseif has_offload then
    summary = "Offloading is active (" .. table.concat(active, ", ") .. "); disable it before turning on CAKE."
  end

  return {
    conflict = conflict,
    would_conflict = has_offload,
    sw_offload = sw,
    hw_offload = hw,
    wed_active = wed,
    active_offloads = active,
    summary = summary,
    remediation = remediation,
  }
end

-- Build strictly validated UCI commands for sqm.jiospidown.
function M.build_uci(ifname, rec)
  local ifn = safe_if(ifname)
  if not ifn then return nil, "bad_ifname" end
  if type(rec) ~= "table" then return nil, "bad_rec" end

  local down = tonumber(rec.down_kbit)
  local up = tonumber(rec.up_kbit)
  if not is_finite(down) or math.floor(down) ~= down or down < 100 or down > 10000000 then
    return nil, "bad_down_kbit"
  end
  if not is_finite(up) or math.floor(up) ~= up or up < 100 or up > 10000000 then
    return nil, "bad_up_kbit"
  end

  local ov = tonumber(rec.overhead)
  if not is_finite(ov) or math.floor(ov) ~= ov or ov < 0 or ov > 256 then
    return nil, "bad_overhead"
  end
  local mpu = tonumber(rec.mpu)
  if not is_finite(mpu) or math.floor(mpu) ~= mpu or mpu < 0 or mpu > 256 then
    return nil, "bad_mpu"
  end

  local qdisc = rec.qdisc or "cake"
  if qdisc ~= "cake" then return nil, "bad_qdisc" end
  local script = rec.script or "piece_of_cake.qos"
  if not VALID_SCRIPTS[script] then return nil, "bad_script" end
  local linklayer = rec.linklayer or "ethernet"
  if not VALID_LINKLAYERS[linklayer] then return nil, "bad_linklayer" end

  local eq = valid_cake_opts(rec.eqdisc_opts)
  local iq = valid_cake_opts(rec.iqdisc_opts)
  if eq == nil or iq == nil then return nil, "bad_qdisc_opts" end

  local sq_dscp = (rec.squash_dscp == 0 or rec.squash_dscp == false) and "0" or "1"
  local sq_in = (rec.squash_ingress == 0 or rec.squash_ingress == false) and "0" or "1"
  local sec = "sqm." .. M.SECTION

  local cmds = {
    "uci set " .. sec .. "=queue",
    "uci set " .. sec .. ".enabled='1'",
    "uci set " .. sec .. ".interface='" .. ifn .. "'",
    "uci set " .. sec .. ".download='" .. string.format("%d", down) .. "'",
    "uci set " .. sec .. ".upload='" .. string.format("%d", up) .. "'",
    "uci set " .. sec .. ".qdisc='" .. qdisc .. "'",
    "uci set " .. sec .. ".script='" .. script .. "'",
    "uci set " .. sec .. ".linklayer='" .. linklayer .. "'",
    "uci set " .. sec .. ".overhead='" .. string.format("%d", ov) .. "'",
    "uci set " .. sec .. ".linklayer_advanced='1'",
    "uci set " .. sec .. ".tcMPU='" .. string.format("%d", mpu) .. "'",
    "uci set " .. sec .. ".qdisc_advanced='1'",
    "uci set " .. sec .. ".squash_dscp='" .. sq_dscp .. "'",
    "uci set " .. sec .. ".squash_ingress='" .. sq_in .. "'",
    "uci set " .. sec .. ".ingress_ecn='ECN'",
    "uci set " .. sec .. ".egress_ecn='NOECN'",
    "uci set " .. sec .. ".debug_logging='0'",
    "uci set " .. sec .. ".verbosity='5'",
  }
  if eq ~= "" then
    cmds[#cmds + 1] = "uci set " .. sec .. ".eqdisc_opts='" .. eq .. "'"
  end
  if iq ~= "" then
    cmds[#cmds + 1] = "uci set " .. sec .. ".iqdisc_opts='" .. iq .. "'"
  end
  return cmds
end

-- Parse sqm.jiospidown (and detect any other enabled queues) from `uci show sqm` or /etc/config/sqm.
function M.parse_sqm_config(uci_text, file_text)
  local opts = {}
  local exists = false
  local other_enabled = false
  local sec_prefix = "sqm." .. M.SECTION

  if type(uci_text) == "string" and uci_text ~= "" then
    for line in uci_text:gmatch("[^\r\n]+") do
      local s = line:gsub("^%s+", ""):gsub("%s+$", "")
      if s == sec_prefix .. "=queue" then
        exists = true
      else
        local k, v = s:match("^sqm%." .. M.SECTION .. "%.([%w_]+)='([^']*)'$")
        if not k then k, v = s:match("^sqm%." .. M.SECTION .. "%.([%w_]+)=\"([^\"]*)\"$") end
        if not k then k, v = s:match("^sqm%." .. M.SECTION .. "%.([%w_]+)=([^%s]+)$") end
        if k then
          exists = true
          opts[k] = v
        else
          local other_sec, ov = s:match("^sqm%.([%w_]+)%.enabled='?([^'%s\"]+)'?$")
          if other_sec and other_sec ~= M.SECTION and ov == "1" then
            other_enabled = true
          end
        end
      end
    end
  elseif type(file_text) == "string" and file_text ~= "" then
    local cur = nil
    for line in file_text:gmatch("[^\r\n]+") do
      local s = line:gsub("^%s+", ""):gsub("%s+$", "")
      if s ~= "" and s:sub(1, 1) ~= "#" then
        local csec = s:match("^config%s+queue%s+'?([%w_]+)'?$") or s:match("^config%s+queue%s+\"([%w_]+)\"$")
        if s:match("^config%s+queue") then
          cur = csec or ""
          if cur == M.SECTION then exists = true end
        else
          local k, v = s:match("^option%s+([%w_]+)%s+'([^']*)'$")
          if not k then k, v = s:match("^option%s+([%w_]+)%s+\"([^\"]*)\"$") end
          if not k then k, v = s:match("^option%s+([%w_]+)%s+([^%s]+)$") end
          if k and cur == M.SECTION then
            exists = true
            opts[k] = v
          elseif k == "enabled" and v == "1" and cur ~= M.SECTION then
            other_enabled = true
          end
        end
      end
    end
  end

  local enabled = exists and opts.enabled == "1"
  return {
    exists = exists,
    enabled = enabled,
    other_enabled = other_enabled,
    any_enabled = enabled or other_enabled,
    options = opts,
    interface = opts.interface,
    download = tonumber(opts.download),
    upload = tonumber(opts.upload),
    qdisc = opts.qdisc,
    script = opts.script,
    overhead = tonumber(opts.overhead),
    mpu = tonumber(opts.tcMPU),
    iqdisc_opts = opts.iqdisc_opts,
    eqdisc_opts = opts.eqdisc_opts,
  }
end

-- Build safe UCI commands to restore a snapshot saved in /sqm_backup.json.
function M.build_restore_uci(snap)
  if type(snap) ~= "table" then return nil, "bad_snapshot" end
  local sec = "sqm." .. M.SECTION
  local cmds = { "uci -q delete " .. sec }
  if snap.had_section == true and type(snap.section_options) == "table" then
    cmds[#cmds + 1] = "uci set " .. sec .. "=queue"
    local keys = {}
    for k in pairs(snap.section_options) do
      if RESTORE_ALLOWED_KEYS[k] then keys[#keys + 1] = k end
    end
    table.sort(keys)
    for _, k in ipairs(keys) do
      local v = tostring(snap.section_options[k] or "")
      if v:match("^[%w%.%-_ ]*$") and #v <= 120 then
        cmds[#cmds + 1] = "uci set " .. sec .. "." .. k .. "='" .. v .. "'"
      end
    end
  end
  return cmds
end

function M.load_state(data_dir)
  local d = sys.loadjson((data_dir or ".") .. M.STATE_FILE, nil)
  if type(d) ~= "table" then return {} end
  return d
end

local function save_state(data_dir, st)
  return sys.writef((data_dir or ".") .. M.STATE_FILE, json.stringify(st))
end

function M.load_backup(data_dir)
  local b = sys.loadjson((data_dir or ".") .. M.BACKUP_FILE, nil)
  if type(b) ~= "table" then return nil end
  return b
end

local function save_backup(data_dir, parsed, uci_text, prev_state)
  local opts = {}
  for k, v in pairs(parsed and parsed.options or {}) do
    if RESTORE_ALLOWED_KEYS[k] then opts[k] = v end
  end
  local snap = {
    v = 1,
    ts = sys.time(),
    had_section = parsed and parsed.exists == true or false,
    section_enabled = parsed and parsed.enabled == true or false,
    section_options = opts,
    uci_show = type(uci_text) == "string" and uci_text or "",
    prev_state = type(prev_state) == "table" and prev_state or {},
  }
  return sys.writef((data_dir or ".") .. M.BACKUP_FILE, json.stringify(snap))
end

local function parse_ping_rtts(out)
  local samples = {}
  for v in (out or ""):gmatch("time=([%d%.]+)%s*ms") do
    local n = tonumber(v)
    if is_finite(n) and n >= 0 then samples[#samples + 1] = n end
  end
  return samples
end

function M.status(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local data_dir = ctx.data or cfg.data_dir or "."
  local plat = platform.open({ sys = sys, cfg = cfg })

  local raw_cfg = sys.readf(M.CONFIG_PATH) or ""
  local uci_sqm = sys.uci_show("sqm") or ""
  local parsed = M.parse_sqm_config(uci_sqm, raw_cfg)
  local fw_uci = sys.uci_show("firewall") or ""
  local wed = detect_wed_active()
  local conflict = M.detect_offload_conflict(fw_uci, wed, parsed.any_enabled)
  local init_exists = sys.exists(M.INIT_PATH)
  local st = M.load_state(data_dir)
  local bk = M.load_backup(data_dir)
  local default_if = safe_if(parsed.interface) or safe_if(st.ifname) or safe_if(cfg.wan) or "wan"

  local install_hint = nil
  if not init_exists then
    install_hint = plat:install_cmd({ "sqm-scripts", "kmod-sched-cake" })
  end

  return {
    v = 1,
    installed = init_exists,
    manager = plat.manager,
    firmware = plat.firmware,
    install_hint = install_hint,
    autorate_installed = detect_autorate(),
    enabled = parsed.enabled,
    any_enabled = parsed.any_enabled,
    config = {
      exists = parsed.exists,
      enabled = parsed.enabled,
      interface = parsed.interface,
      download = parsed.download,
      upload = parsed.upload,
      qdisc = parsed.qdisc,
      script = parsed.script,
      overhead = parsed.overhead,
      mpu = parsed.mpu,
      iqdisc_opts = parsed.iqdisc_opts,
      eqdisc_opts = parsed.eqdisc_opts,
    },
    default_ifname = default_if,
    preset = st.preset or "ipoe_dhcp",
    down_mbps = st.down_mbps,
    up_mbps = st.up_mbps,
    voice_priority = st.voice_priority == true,
    autorate_note = st.autorate_note,
    presets = preset_list(),
    offload = conflict,
    has_backup = bk ~= nil,
    backup_ts = bk and bk.ts or nil,
    last_test = type(st.last_test) == "table" and st.last_test or nil,
  }
end

M.KINDS = {
  sqm_ifname = function(v)
    local s = safe_if(v)
    if s then return s end
    return nil, "ifname"
  end,
  sqm_mbps = function(v)
    local n = tonumber(v)
    if is_finite(n) and n >= 0.1 and n <= 10000 then return n end
    return nil, "mbps"
  end,
  sqm_preset = function(v)
    if type(v) == "string" and M.OVERHEAD_PRESETS[v] then return v end
    return nil, "preset"
  end,
  sqm_note = function(v)
    local s = safe_note(v)
    if s ~= nil then return s end
    return nil, "autorate_note"
  end,
  sqm_host = function(v)
    local s = safe_host(v)
    if s ~= nil then return s end
    return nil, "host"
  end,
}

M.COMMANDS = {
  sqm_apply = {
    args = {
      ifname = "sqm_ifname",
      down_mbps = "sqm_mbps",
      up_mbps = "sqm_mbps",
      preset = "sqm_preset",
      voice_priority = "bool?",
      autorate_note = "sqm_note?",
    },
  },
  sqm_disable = { args = {} },
  sqm_undo = { args = {} },
  sqm_probe = { args = { host = "sqm_host?" } },
}

function M.handlers(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local data_dir = ctx.data or cfg.data_dir or "."
  local H = {}

  function H.sqm_apply(a)
    local rec, why = M.recommend(a.down_mbps, a.up_mbps, a.preset, {
      voice_priority = a.voice_priority == true,
      autorate_note = a.autorate_note,
    })
    if not rec then return nil, why end

    local cmds, cwhy = M.build_uci(a.ifname, rec)
    if not cmds then return nil, cwhy end

    if not sys.replay and not sys.exists(M.INIT_PATH) then
      return nil, "sqm_not_installed"
    end

    local uci_sqm = sys.uci_show("sqm") or ""
    local raw_cfg = sys.readf(M.CONFIG_PATH) or ""
    local prev_parsed = M.parse_sqm_config(uci_sqm, raw_cfg)
    local prev_state = M.load_state(data_dir)

    save_backup(data_dir, prev_parsed, uci_sqm, prev_state)

    if not sys.replay then
      sys.exec("uci -q delete sqm." .. M.SECTION)
      for _, cmd in ipairs(cmds) do
        local rc = sys.exec(cmd .. " >/dev/null 2>&1")
        if rc ~= 0 then
          local restore = M.build_restore_uci(M.load_backup(data_dir))
          if restore then
            for _, rcmd in ipairs(restore) do sys.exec(rcmd .. " >/dev/null 2>&1") end
            sys.exec("uci -q commit sqm")
          end
          return nil, "uci_failed"
        end
      end
      sys.exec("uci -q commit sqm")
      sys.exec(M.INIT_PATH .. " enable >/dev/null 2>&1; " .. M.INIT_PATH .. " restart >/dev/null 2>&1")
    end

    local next_state = {
      ifname = a.ifname,
      down_mbps = rec.down_mbps,
      up_mbps = rec.up_mbps,
      preset = rec.preset,
      voice_priority = rec.voice_priority,
      autorate_note = rec.autorate_note,
      last_test = prev_state.last_test,
    }
    save_state(data_dir, next_state)
    return M.status(ctx)
  end

  function H.sqm_disable()
    local uci_sqm = sys.uci_show("sqm") or ""
    local raw_cfg = sys.readf(M.CONFIG_PATH) or ""
    local prev_parsed = M.parse_sqm_config(uci_sqm, raw_cfg)
    local prev_state = M.load_state(data_dir)

    save_backup(data_dir, prev_parsed, uci_sqm, prev_state)

    if not sys.replay then
      if prev_parsed.exists then
        sys.exec("uci -q set sqm." .. M.SECTION .. ".enabled='0'")
        sys.exec("uci -q commit sqm")
      end
      if sys.exists(M.INIT_PATH) and not prev_parsed.other_enabled then
        sys.exec(M.INIT_PATH .. " stop >/dev/null 2>&1; " .. M.INIT_PATH .. " disable >/dev/null 2>&1")
      end
    end
    return M.status(ctx)
  end

  function H.sqm_undo()
    local snap = M.load_backup(data_dir)
    if not snap then return nil, "no_backup" end

    local cmds, why = M.build_restore_uci(snap)
    if not cmds then return nil, why end

    if not sys.replay then
      for _, cmd in ipairs(cmds) do
        sys.exec(cmd .. " >/dev/null 2>&1")
      end
      sys.exec("uci -q commit sqm")
      if sys.exists(M.INIT_PATH) then
        if snap.had_section and snap.section_enabled then
          sys.exec(M.INIT_PATH .. " enable >/dev/null 2>&1; " .. M.INIT_PATH .. " restart >/dev/null 2>&1")
        else
          local after = M.parse_sqm_config(sys.uci_show("sqm") or "", sys.readf(M.CONFIG_PATH) or "")
          if not after.any_enabled then
            sys.exec(M.INIT_PATH .. " stop >/dev/null 2>&1; " .. M.INIT_PATH .. " disable >/dev/null 2>&1")
          end
        end
      end
    end

    local cur_state = M.load_state(data_dir)
    if type(snap.prev_state) == "table" then
      local restored = {}
      for k, v in pairs(snap.prev_state) do restored[k] = v end
      if cur_state.last_test ~= nil then restored.last_test = cur_state.last_test end
      save_state(data_dir, restored)
    end
    sys.remove(data_dir .. M.BACKUP_FILE)
    return M.status(ctx)
  end

  function H.sqm_probe(a)
    local host = safe_host(a and a.host) or "1.1.1.1"
    if sys.replay then
      return {
        ok = true,
        replay = true,
        host = host,
        note = "Probe skipped in replay mode.",
      }
    end

    local idle_samples = {}
    for _ = 1, 5 do
      local rtt = sys.tcp_rtt(host, 443, 1.0) or sys.tcp_rtt(host, 80, 1.0)
      if rtt then idle_samples[#idle_samples + 1] = rtt end
    end
    local idle_ms = median(idle_samples)
    if idle_ms == nil then return nil, "probe_unreachable" end

    local burst_samples = {}
    local method = "tcp_idle_icmp_burst"
    local ping_out = sys.run_for("ping -n -c 6 -i 0.15 -W 1 -s 1400 " .. host .. " 2>/dev/null", 4)
    burst_samples = parse_ping_rtts(ping_out)
    if #burst_samples == 0 then
      method = "tcp_idle_burst"
      for _ = 1, 5 do
        local rtt = sys.tcp_rtt(host, 443, 1.0) or sys.tcp_rtt(host, 80, 1.0)
        if rtt then burst_samples[#burst_samples + 1] = rtt end
      end
    end
    local burst_ms = median(burst_samples) or idle_ms
    local grade, gwhy = M.grade_bufferbloat(idle_ms, burst_ms, burst_ms)
    if not grade then return nil, gwhy end

    local record = {
      host = host,
      method = method,
      idle_ms = idle_ms,
      loaded_down_ms = burst_ms,
      loaded_up_ms = burst_ms,
      grade = grade.grade,
      down_delta_ms = grade.down_delta_ms,
      up_delta_ms = grade.up_delta_ms,
      worst_delta_ms = grade.worst_delta_ms,
      summary = grade.summary,
      samples = { idle = #idle_samples, burst = #burst_samples },
      ts = sys.time(),
    }

    local st = M.load_state(data_dir)
    st.last_test = record
    save_state(data_dir, st)
    return {
      ok = true,
      host = record.host,
      method = record.method,
      idle_ms = record.idle_ms,
      loaded_down_ms = record.loaded_down_ms,
      loaded_up_ms = record.loaded_up_ms,
      grade = grade,
      samples = record.samples,
      ts = record.ts,
    }
  end

  return H
end

return M
