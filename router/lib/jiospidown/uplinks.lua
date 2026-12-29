-- jiospidown/uplinks: friendly WAN labels, drop history, opt-in 2-hop ONT/modem finder,
-- USB modem/phone persistent MAC pinning, and low-power / IPv6 relay helpers.
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local json = sys.json

local M = {
  FILE = "/uplinks.json",
  ONT_CANDIDATES = { "192.168.1.1", "192.168.0.1", "192.168.29.1", "192.168.100.1", "192.168.2.1" },
  ISP_VLAN_PRESETS = {
    { id = "fiber_100", label = "PPPoE fiber ISP (VLAN 100)", vlan = 100, mtu = 1492, note = "Common FTTH / GPON PPPoE tagging preset." },
    { id = "fiber_1015", label = "PPPoE fiber ISP (VLAN 1015)", vlan = 1015, mtu = 1492, note = "Common dual-stack IPv6-PD fiber VLAN preset." },
    { id = "fiber_101", label = "PPPoE / VDSL ISP (VLAN 101)", vlan = 101, mtu = 1492, note = "Common fiber or bridged VDSL ISP preset." },
    { id = "fiber_35", label = "PPPoE fiber ISP (VLAN 35)", vlan = 35, mtu = 1492, note = "Common FTTH PPPoE tagging preset." },
    { id = "fiber_10", label = "PPPoE fiber ISP (VLAN 10)", vlan = 10, mtu = 1492, note = "Common municipal or regional fiber preset." },
    { id = "fiber_20", label = "PPPoE fiber ISP (VLAN 20)", vlan = 20, mtu = 1480, note = "Common tagged fiber preset with 1480 MTU." },
    { id = "vdsl_7", label = "PPPoE VDSL ISP (VLAN 7)", vlan = 7, mtu = 1492, note = "Common VDSL2 / FTTH tagging preset." },
  },
  MAX_DROPS = 40,
}

local PPPOE_ERRORS = {
  {
    code = "pado_timeout",
    needle = "timeout waiting for pado packets",
    severity = "high",
    cause = "No reply from the ISP access concentrator (PADO timeout).",
    fix = "Check the fiber/ONT patch cable, confirm the ONT is in bridge mode, and verify the WAN VLAN ID against common ISP presets (100, 1015, 101, 35, 10, 20, 7).",
  },
  {
    code = "pap_auth_failed",
    needle = "pap authentication failed",
    severity = "high",
    cause = "ISP rejected the PPPoE username or password during PAP authentication.",
    fix = "Check the PPPoE username and password spelling/case, and confirm whether the ISP binds the line to the previous router MAC address.",
  },
  {
    code = "chap_auth_failed",
    needle = "chap authentication failed",
    severity = "high",
    cause = "ISP rejected the PPPoE username or password during CHAP authentication.",
    fix = "Re-enter the PPPoE credentials, wait 2 minutes for any stale upstream session to expire, or clone the old router MAC if required.",
  },
  {
    code = "lcp_timeout",
    needle = "lcp: timeout sending config-requests",
    severity = "high",
    cause = "Link is up, but PPP LCP negotiation timed out without a response.",
    fix = "Verify the WAN VLAN ID and PPPoE MTU (1492 or 1480), reboot the ONT for 30 seconds, and confirm no stale PPPoE session is stuck upstream.",
  },
  {
    code = "modem_hangup",
    needle = "modem hangup",
    severity = "medium",
    cause = "The ISP peer closed the PPPoE session unexpectedly.",
    fix = "Check optical/line signal levels on the ONT, check for ISP maintenance, and try lowering PPPoE MTU to 1480 if disconnects repeat under load.",
  },
  {
    code = "peer_not_responding",
    needle = "peer not responding",
    severity = "medium",
    cause = "LCP keepalive echoes went unanswered and the PPPoE link dropped.",
    fix = "Inspect the WAN Ethernet cable and ONT power supply, check for packet loss, and test PPPoE MTU 1480 if large frames stall.",
  },
}

-- Decode common pppd errors from logread text into plain-English causes and fixes (pure).
function M.decode_pppoe_log(log_text)
  if type(log_text) ~= "string" or log_text == "" then return {} end
  local out, seen = {}, {}
  for line in log_text:gmatch("[^\r\n]+") do
    local lo = line:lower()
    for _, spec in ipairs(PPPOE_ERRORS) do
      if not seen[spec.code] and lo:find(spec.needle, 1, true) then
        seen[spec.code] = true
        out[#out + 1] = {
          code = spec.code,
          severity = spec.severity,
          cause = spec.cause,
          fix = spec.fix,
          sample = line:gsub("^%s+", ""):sub(1, 160),
        }
      end
    end
  end
  return out
end

-- Extract active/logged VLAN IDs and return deduplicated ISP VLAN presets & MTU options (pure).
function M.parse_vlan_candidates(uci_net, log_text)
  local active, active_seen = {}, {}
  local logged, logged_seen = {}, {}
  local cands, cand_seen = {}, {}
  local function add_id(list, seen, raw)
    local n = tonumber(raw)
    if n and n >= 1 and n <= 4094 and n == math.floor(n) then
      if not seen[n] then seen[n] = true; list[#list + 1] = n end
      if not cand_seen[n] then cand_seen[n] = true; cands[#cands + 1] = n end
    end
  end
  local mtu
  if type(uci_net) == "string" and uci_net ~= "" then
    for line in uci_net:gmatch("[^\r\n]+") do
      local dev = line:match("^network%.[^.]+%.device='([^']+)'")
        or line:match("^network%.[^.]+%.ifname='([^']+)'")
        or line:match("^network%.[^.]+%.name='([^']+)'")
      if dev then
        local v = dev:match("%.([0-9]+)$")
        if v then add_id(active, active_seen, v) end
      end
      local vid = line:match("^network%.[^.]+%.vid='?(%d+)'?$")
      if vid then add_id(active, active_seen, vid) end
      local m = line:match("^network%.[^.]+%.mtu='?(%d+)'?$")
      if m and not mtu then
        local mv = tonumber(m)
        if mv and mv >= 576 and mv <= 1500 then mtu = mv end
      end
    end
  end
  if type(log_text) == "string" and log_text ~= "" then
    for line in log_text:gmatch("[^\r\n]+") do
      for iface, v in line:gmatch("([%a][%w_%-]*)%.(%d+)") do
        local il = iface:lower()
        if il:match("^eth") or il:match("^wan") or il:match("^lan") or il:match("^br%-")
          or il:match("^en[opsx]") or il:match("^sfp") or il:match("^dsl") or il:match("^ptm")
          or il:match("^nas") or il:match("^pon") or il:match("^gpon") or il:match("^xgpon") then
          add_id(logged, logged_seen, v)
        end
      end
      local lo = line:lower()
      for v in lo:gmatch("vlan%s*[:=]?%s*(%d+)") do add_id(logged, logged_seen, v) end
      for v in lo:gmatch("vid%s*[:=]?%s*(%d+)") do add_id(logged, logged_seen, v) end
    end
  end
  for _, p in ipairs(M.ISP_VLAN_PRESETS) do
    if not cand_seen[p.vlan] then cand_seen[p.vlan] = true; cands[#cands + 1] = p.vlan end
  end
  return {
    active_vlans = active,
    log_vlans = logged,
    candidates = cands,
    mtu = mtu or 1492,
    mtu_candidates = { 1492, 1480 },
    presets = M.ISP_VLAN_PRESETS,
  }
end

local function safe_if(v)
  v = type(v) == "string" and v:gsub("^%s+", ""):gsub("%s+$", "") or ""
  if #v >= 2 and #v <= 15 and v:match("^[%w%.%-_]+$") then return v end
  return nil
end

local function safe_label(v)
  if type(v) ~= "string" then return nil end
  local s = v:gsub("[%c<>\"]", ""):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 32)
  return s ~= "" and s or nil
end

-- Parse USB power / under-voltage warnings from kernel dmesg safely
function M.parse_usb_power_warn(dmesg_text)
  if type(dmesg_text) ~= "string" or dmesg_text == "" then return {} end
  local warns, seen = {}, {}
  for line in dmesg_text:gmatch("[^\r\n]+") do
    local lo = line:lower()
    if lo:find("over%-current") or lo:find("under%-voltage") or lo:find("insufficient power") or lo:find("reset high%-speed usb") then
      local key = lo:find("over%-current") and "overcurrent" or (lo:find("under%-voltage") and "undervoltage" or "power_reset")
      if not seen[key] then
        seen[key] = true
        warns[#warns + 1] = {
          kind = key,
          detail = line:gsub("^%s*%[[^%]]+%]%s*", ""):sub(1, 140),
        }
      end
    end
  end
  return warns
end

-- Record a WAN drop event into bounded ring (<= MAX_DROPS)
function M.record_drop(drops, iface, reason, ts)
  drops = type(drops) == "table" and drops or {}
  table.insert(drops, 1, {
    iface = tostring(iface or "wan"),
    reason = tostring(reason or "link_down"),
    ts = ts or sys.time(),
  })
  while #drops > M.MAX_DROPS do table.remove(drops) end
  return drops
end

-- Generate UCI snippet pinning a stable MAC on a USB modem / phone tethering iface
function M.build_usb_pin_uci(ifname, mac, ipv6_relay)
  local ifn = safe_if(ifname)
  local m = U.mac(mac)
  if not ifn or not m then return nil, "bad_args" end
  local lines = {
    "network." .. ifn .. ".macaddr='" .. m .. "'",
  }
  if ipv6_relay then
    lines[#lines + 1] = "dhcp." .. ifn .. ".ra='relay'"
    lines[#lines + 1] = "dhcp." .. ifn .. ".dhcpv6='relay'"
    lines[#lines + 1] = "dhcp." .. ifn .. ".ndp='relay'"
  end
  return lines
end

function M.load(data_dir)
  local d = sys.loadjson((data_dir or ".") .. M.FILE, nil)
  if type(d) ~= "table" then
    return { labels = {}, ont_scan_enabled = false, usb_pins = {}, drops = {}, last_ont = nil }
  end
  d.labels = type(d.labels) == "table" and d.labels or {}
  d.usb_pins = type(d.usb_pins) == "table" and d.usb_pins or {}
  d.drops = type(d.drops) == "table" and d.drops or {}
  return d
end

local function save(data_dir, st)
  sys.writef((data_dir or ".") .. M.FILE, json.stringify(st))
end

local function detect_usb_modems()
  local out = {}
  for _, n in ipairs(sys.ls("/sys/class/net") or {}) do
    if n:match("^usb%d+$") or n:match("^wwan%d+$") or n:match("^enx") then
      local p = "/sys/class/net/" .. n
      local op = (sys.readf(p .. "/operstate") or ""):gsub("%s+$", "")
      local mac = (sys.readf(p .. "/address") or ""):gsub("%s+$", "")
      local sp = tonumber((sys.readf(p .. "/device/../speed") or ""):match("%d+") or "")
      out[#out + 1] = { ifname = n, state = op, mac = mac, usb_speed_mbps = sp }
    end
  end
  table.sort(out, function(a, b) return a.ifname < b.ifname end)
  return out
end

function M.status(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local data_dir = ctx.data or cfg.data_dir or "."
  local st = M.load(data_dir)
  local usb = detect_usb_modems()
  local pwr_warns = M.parse_usb_power_warn(sys.sh("dmesg 2>/dev/null | tail -n 120") or "")
  local log_txt = ctx.log_text
  if log_txt == nil then log_txt = sys.replay and "" or (sys.sh("logread -e pppd 2>/dev/null | tail -n 80") or "") end
  local uci_net = ctx.uci_net
  if uci_net == nil then uci_net = sys.uci_show("network") or "" end
  local vinfo = M.parse_vlan_candidates(uci_net, log_txt)
  return {
    v = 1,
    labels = st.labels,
    ont_scan_enabled = st.ont_scan_enabled == true,
    last_ont = st.last_ont,
    usb_modems = usb,
    usb_pins = st.usb_pins,
    usb_power_warnings = pwr_warns,
    drops = st.drops,
    pppoe_diag = {
      errors = M.decode_pppoe_log(log_txt),
      presets = M.ISP_VLAN_PRESETS,
      active_vlans = vinfo.active_vlans,
      log_vlans = vinfo.log_vlans,
      candidates = vinfo.candidates,
      mtu = vinfo.mtu,
      mtu_candidates = vinfo.mtu_candidates,
    },
  }
end

M.KINDS = {
  up_if = function(v) return safe_if(v) or nil, "iface" end,
  up_label = function(v) return safe_label(v) or nil, "label" end,
}

M.COMMANDS = {
  uplink_label = { args = { ifname = "up_if", label = "up_label" } },
  ont_scan_set = { args = { enabled = "bool" } },
  ont_probe = { args = {} },
  usb_pin_mac = { args = { ifname = "up_if", mac = "mac", ipv6_relay = "bool?" } },
}

function M.handlers(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local data_dir = ctx.data or cfg.data_dir or "."
  local H = {}

  function H.uplink_label(a)
    local st = M.load(data_dir)
    st.labels[a.ifname] = a.label
    save(data_dir, st)
    return M.status(ctx)
  end

  function H.ont_scan_set(a)
    local st = M.load(data_dir)
    st.ont_scan_enabled = a.enabled == true
    save(data_dir, st)
    return M.status(ctx)
  end

  function H.ont_probe()
    local st = M.load(data_dir)
    if not st.ont_scan_enabled then return nil, "scan_disabled" end
    local found = nil
    local lan_ip = cfg.lan_ip or "192.168.1.1"
    for _, ip in ipairs(M.ONT_CANDIDATES) do
      if ip ~= lan_ip then
        local rtt = sys.tcp_rtt(ip, 80, 0.8) or sys.tcp_rtt(ip, 443, 0.8)
        if rtt then
          found = { ip = ip, rtt_ms = rtt, reachable = true, ts = sys.time() }
          break
        end
      end
    end
    st.last_ont = found or { reachable = false, ts = sys.time() }
    save(data_dir, st)
    return st.last_ont
  end

  function H.usb_pin_mac(a)
    local lines, why = M.build_usb_pin_uci(a.ifname, a.mac, a.ipv6_relay == true)
    if not lines then return nil, why end
    local st = M.load(data_dir)
    st.usb_pins[a.ifname] = { mac = U.mac(a.mac), ipv6_relay = a.ipv6_relay == true }
    save(data_dir, st)
    if not sys.replay then
      for _, l in ipairs(lines) do sys.exec("uci -q set " .. l) end
      sys.exec("uci -q commit network dhcp")
    end
    return M.status(ctx)
  end

  return H
end

return M
