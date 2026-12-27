-- jiospidown/uplinks: friendly WAN labels, drop history, opt-in 2-hop ONT/modem finder,
-- USB modem/phone persistent MAC pinning, and low-power / IPv6 relay helpers.
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local json = sys.json

local M = {
  FILE = "/uplinks.json",
  ONT_CANDIDATES = { "192.168.1.1", "192.168.0.1", "192.168.29.1", "192.168.100.1", "192.168.2.1" },
  MAX_DROPS = 40,
}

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
  local raw_dmesg = sys.run_for and (sys.run_for("dmesg 2>/dev/null", 2) or "") or (sys.sh("dmesg 2>/dev/null") or "")
  local lines = {}
  for l in raw_dmesg:gmatch("[^\r\n]+") do lines[#lines + 1] = l end
  local start_i = math.max(1, #lines - 119)
  local tail_lines = {}
  for i = start_i, #lines do tail_lines[#tail_lines + 1] = lines[i] end
  local pwr_warns = M.parse_usb_power_warn(table.concat(tail_lines, "\n"))
  return {
    v = 1,
    labels = st.labels,
    ont_scan_enabled = st.ont_scan_enabled == true,
    last_ont = st.last_ont,
    usb_modems = usb,
    usb_pins = st.usb_pins,
    usb_power_warnings = pwr_warns,
    drops = st.drops,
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
