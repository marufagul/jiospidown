-- remote/wireguard: built-in kernel WireGuard Home VPN (< 0.5 MB on OpenWrt) + peer QR provisioning.
-- Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License.
--
-- Leaves any existing outside WireGuard interface (e.g. wg0) completely untouched by managing a
-- dedicated UCI interface `wg_home` (`10.66.66.1/24`, `fd66:66:66::1/64`) and firewall zone
-- `jiospidown_wg`. Client private keys are generated once via `wg genkey`, returned once to render
-- the QR/.conf in the browser, and never stored on the router.
local C = require "jiospidown.remote.common"
local M = {}

M.ORIGIN = {
  author = "marufagul",
  repo = "https://github.com/marufagul/jiospidown",
  module = "jiospidown-wireguard-v1",
}
M.IFACE = "wg_home"
M.ZONE = "jiospidown_wg"
M.RULE_IN = "jiospidown_wg_in"
M.PORT = 51820
M.SUBNET4 = "10.66.66.1/24"
M.SUBNET6 = "fd66:66:66::1/64"
M.NET4_PREFIX = "10.66.66."
M.NET6_PREFIX = "fd66:66:66::"
M.PKGS = { "kmod-wireguard", "wireguard-tools" }
M.BIN = { "/usr/bin/wg", "/sbin/wg" }
M.RAM_KB = 1024

local function first(sys, list) for _, p in ipairs(list) do if sys.exists(p) then return p end end end
M.bin = function(E) return first(E.sys, M.BIN) end

local function has_kmod(sys)
  if sys.exists("/sys/module/wireguard") then return true end
  if (sys.readf("/proc/modules") or ""):find("wireguard", 1, true) then return true end
  local out = sys.sh("ls /lib/modules/*/wireguard.ko 2>/dev/null") or ""
  return out:match("wireguard%.ko") ~= nil
end

function M.valid_port(v)
  local n = tonumber(v)
  if n and n >= 1024 and n <= 65535 and n == math.floor(n) then return math.floor(n) end
  return nil
end

function M.valid_endpoint(v)
  if type(v) ~= "string" then return nil end
  v = v:gsub("^%s+", ""):gsub("%s+$", ""):gsub("^%[", ""):gsub("%]$", "")
  if #v < 3 or #v > 253 or v:find("%s") then return nil end
  if v:match("^%d+%.%d+%.%d+%.%d+$") then return v end
  if v:find(":", 1, true) and v:match("^[%x:]+$") then return v end
  if v:match("^[%w][%w%-%.]*%.[%a%d][%w%-]*$") and not v:find("..", 1, true) then return v end
  return nil
end

function M.valid_pub(v)
  return type(v) == "string" and #v >= 40 and #v <= 56 and v:match("^[A-Za-z0-9+/=]+$") ~= nil
end

function M.valid_peer_name(v)
  if type(v) ~= "string" then return nil end
  local c = v:gsub("[%c<>\"']", ""):gsub("^%s+", ""):gsub("%s+$", "")
  if #c >= 1 and #c <= 32 then return c end
  return nil
end

function M.is_cgnat4(ip)
  if type(ip) ~= "string" then return false end
  local a, b = ip:match("^(%d+)%.(%d+)%.%d+%.%d+$")
  a, b = tonumber(a), tonumber(b)
  if not a then return false end
  if a == 10 or a == 127 or a == 0 then return true end
  if a == 172 and b >= 16 and b <= 31 then return true end
  if a == 192 and (b == 168 or b == 0) then return true end
  if a == 100 and b >= 64 and b <= 127 then return true end   -- CGNAT RFC 6598
  return false
end

local function detect_wan_endpoints(E)
  local sys = E.sys
  local CONFIG = require "jiospidown.config"
  local wan = E.cfg and E.cfg.wan
  local v4, v6, cgnat = nil, nil, false
  if wan and wan:match("^[%w%._%-]+$") then
    for ip in (sys.sh("ip -4 -o addr show dev " .. wan .. " scope global") or ""):gmatch("inet (%d+%.%d+%.%d+%.%d+)/") do
      v4 = ip; cgnat = M.is_cgnat4(ip); break
    end
    for ip in (sys.sh("ip -6 -o addr show dev " .. wan .. " scope global") or ""):gmatch("inet6 ([%x:]+)/") do
      if not ip:match("^f[cd]") then v6 = ip; break end
    end
  end
  if not v4 then
    for ip in (sys.sh("ip -4 -o addr show scope global") or ""):gmatch("inet (%d+%.%d+%.%d+%.%d+)/") do
      if not M.is_cgnat4(ip) then v4 = ip; break end
    end
  end
  if not v6 then
    for ip in (sys.sh("ip -6 -o addr show scope global") or ""):gmatch("inet6 ([%x:]+)/") do
      if not ip:match("^f[cd]") and not ip:match("^fe80") then v6 = ip; break end
    end
  end
  local best = (v4 and not cgnat and v4) or v6 or v4
  return { ip4 = v4, ip6 = v6, cgnat4 = cgnat, suggested = best }
end

-- Pure parser for `wg show wg_home dump`
function M.parse_dump(text)
  local iface, peers = nil, {}
  for line in (text or ""):gmatch("[^\n]+") do
    local cols = {}
    for col in (line .. "\t"):gmatch("([^\t]*)\t") do cols[#cols + 1] = col end
    if not iface and #cols >= 3 and cols[2] ~= "" then
      iface = { public_key = cols[2], listen_port = tonumber(cols[3]) }
    elseif #cols >= 7 and cols[1] ~= "" then
      peers[cols[1]] = {
        endpoint = cols[3] ~= "(none)" and cols[3] or nil,
        allowed_ips = cols[4],
        latest_handshake = tonumber(cols[5]) or 0,
        rx_bytes = tonumber(cols[6]) or 0,
        tx_bytes = tonumber(cols[7]) or 0,
      }
    end
  end
  return { iface = iface, peers = peers }
end

local function uci_wg_info(E)
  local CONFIG = require "jiospidown.config"
  local secs = CONFIG.parse_uci_show(E.sys.uci_show("network"))
  local iface_sec, peers = nil, {}
  for _, s in ipairs(secs) do
    if s.type == "interface" and s.name == M.IFACE and s.o.proto == "wireguard" then
      iface_sec = s
    elseif s.type == "wireguard_" .. M.IFACE then
      local allowed = type(s.o.allowed_ips) == "table" and table.concat(s.o.allowed_ips, ", ") or (s.o.allowed_ips or "")
      peers[#peers + 1] = {
        pub = s.o.public_key or "",
        name = s.o.description or "Device",
        allowed_ips = allowed,
        ip4 = allowed:match("(%d+%.%d+%.%d+%.%d+)"),
        mode = s.o.jiospidown_mode or "lan_dns",
      }
    end
  end
  return iface_sec, peers
end

local function read_pub(E, sec)
  local pub = (sec and sec.public_key and sec.public_key ~= "" and sec.public_key)
    or (E.sys.readf("/etc/jiospidown/wg_home.pub") or ""):gsub("%s+$", "")
  if pub ~= "" then return pub end
  local bin = M.bin(E)
  if bin then
    local dump = M.parse_dump(E.sys.sh(bin .. " show " .. M.IFACE .. " dump"))
    if dump.iface and dump.iface.public_key then return dump.iface.public_key end
  end
  return nil
end

function M.status(E, job)
  local sys = E.sys
  local sec = C.section(E, "wireguard")
  local owned = sec.owner == "jiospidown"
  local pkg_ok = M.bin(E) ~= nil and has_kmod(sys)
  local net_iface, uci_peers = uci_wg_info(E)
  local iface_up = (sys.sh("ip -o link show dev " .. M.IFACE) or "") ~= ""
  local dump = (M.bin(E) and iface_up) and M.parse_dump(sys.sh(M.bin(E) .. " show " .. M.IFACE .. " dump")) or { peers = {} }

  local peers = {}
  for _, p in ipairs(uci_peers) do
    local d = dump.peers[p.pub] or {}
    peers[#peers + 1] = {
      name = p.name,
      pub = p.pub,
      ip4 = p.ip4,
      mode = p.mode,
      latest_handshake = d.latest_handshake or 0,
      rx_bytes = d.rx_bytes or 0,
      tx_bytes = d.tx_bytes or 0,
      endpoint = d.endpoint,
    }
  end

  local pub = read_pub(E, sec)
  local port = tonumber(sec.port) or (dump.iface and dump.iface.listen_port) or M.PORT
  local r = {
    origin = M.ORIGIN,
    iface = M.IFACE,
    pkg_installed = pkg_ok,
    installed = owned or net_iface ~= nil,
    managed = owned,
    running = owned and pkg_ok and iface_up and dump.iface ~= nil,
    enabled = sec.enabled == "1",
    port = port,
    endpoint = sec.endpoint or "",
    subnet4 = sec.subnet4 or M.SUBNET4,
    subnet6 = sec.subnet6 or M.SUBNET6,
    public_key = pub,
    peers = peers,
    fw_zone = sec.fw_zone == "1",
  }
  if job then r.state = "working"; r.job = job
  elseif net_iface and not owned then r.state = "outside"
  elseif owned and not pkg_ok then r.state = "missing"
  elseif not owned then r.state = "absent"
  elseif not r.enabled then r.state = "stopped"
  elseif not r.running then r.state = "error"
  else r.state = "running" end
  return r
end

------------------------------------------------------------------ check (root)
function M.check(E)
  local sys = E.sys
  local mem = C.mem(sys)
  local pl = C.platform(E)
  local pkg_ok = M.bin(E) ~= nil and has_kmod(sys)
  local net_iface = uci_wg_info(E)
  local wan = detect_wan_endpoints(E)
  local r = {
    kind = "wireguard",
    firmware = pl.firmware,
    pkg_manager = C.pkg_manager(pl),
    ram_total_kb = mem.total_kb,
    ram_kb = M.RAM_KB,
    ram_warn = false,
    pkg_installed = pkg_ok,
    installed = pkg_ok,
    outside_iface = net_iface ~= nil,
    clock = C.clock_ok(sys),
    overlay_free_kb = C.overlay_free_kb(sys),
    lan_routes = C.lan_routes(E),
    wan = wan,
  }
  local why
  if r.firmware == "vendor" and not pkg_ok then why = "vendor_firmware" end
  if not why and not pkg_ok then
    local d, e = pl:dry_run(M.PKGS[2], M.PKGS)
    if d then
      r.install = d
      if r.overlay_free_kb and d.installed_bytes > 0 and r.overlay_free_kb * 1024 < d.installed_bytes + 524288 then why = "no_space" end
    else why = e end
  end
  r.can_install = why == nil and not pkg_ok
  r.ok = why == nil
  r.why = why
  r.why_text = why and C.why_text("wireguard", why, r) or nil
  r.checked_at = sys.time()
  return r
end

------------------------------------------------------------------ plan
function M.plan(E, o, chk)
  o = o or {}
  local a, need = {}, {}
  local function add(id, text, impact, consent, tech)
    a[#a + 1] = { id = id, text = text, impact = impact, consent = consent, tech = tech }
    if consent then need[#need + 1] = consent end
  end
  local port = M.valid_port(o.port) or M.PORT
  if chk and not chk.pkg_installed and chk.install then
    local kb = math.max(1, math.floor(chk.install.installed_bytes / 1024))
    add("install", "Install WireGuard kernel support and tools",
      string.format("Small OpenWrt packages (~%d KB total, under 0.5 MB). Runs in the Linux kernel.", kb),
      "install", table.concat(M.PKGS, " "))
  end
  add("iface", "Create Home WireGuard interface (" .. M.IFACE .. ")",
    "Assigns private VPN subnet 10.66.66.1/24 without changing your existing LAN or any existing wg0 tunnel.",
    nil, "uci network." .. M.IFACE .. " listen_port=" .. port)
  add("fw_zone", "Allow WireGuard UDP port " .. port .. " and home access",
    "Lets your paired WireGuard devices reach the dashboard, local SIP voice extensions, and home LAN.",
    "fw_zone", "firewall." .. M.ZONE .. ", rule " .. M.RULE_IN .. " udp/" .. port)
  return { actions = a, consents = need }
end

------------------------------------------------------------------ firewall & UCI builders
function M.zone_cmds(port)
  local z, r = "firewall." .. M.ZONE, "firewall." .. M.RULE_IN
  return {
    "uci -q delete " .. z,
    "uci -q delete " .. z .. "_lan",
    "uci -q delete " .. z .. "_wan",
    "uci -q delete " .. r,
    "uci -q set " .. z .. "=zone",
    "uci -q set " .. z .. ".name='" .. M.ZONE .. "'",
    "uci -q set " .. z .. ".input='ACCEPT'",
    "uci -q set " .. z .. ".output='ACCEPT'",
    "uci -q set " .. z .. ".forward='ACCEPT'",
    "uci -q add_list " .. z .. ".network='" .. M.IFACE .. "'",
    "uci -q set " .. z .. "_lan=forwarding",
    "uci -q set " .. z .. "_lan.src='" .. M.ZONE .. "'",
    "uci -q set " .. z .. "_lan.dest='lan'",
    "uci -q set " .. z .. "_wan=forwarding",
    "uci -q set " .. z .. "_wan.src='" .. M.ZONE .. "'",
    "uci -q set " .. z .. "_wan.dest='wan'",
    "uci -q set " .. r .. "=rule",
    "uci -q set " .. r .. ".name='jiospidown: WireGuard Home VPN'",
    "uci -q set " .. r .. ".src='wan'",
    "uci -q set " .. r .. ".proto='udp'",
    "uci -q set " .. r .. ".dest_port='" .. tostring(port) .. "'",
    "uci -q set " .. r .. ".target='ACCEPT'",
    "uci -q commit firewall",
  }
end

function M.zone_remove_cmds()
  local z, r = "firewall." .. M.ZONE, "firewall." .. M.RULE_IN
  return {
    "uci -q delete " .. z,
    "uci -q delete " .. z .. "_lan",
    "uci -q delete " .. z .. "_wan",
    "uci -q delete " .. r,
    "uci -q commit firewall",
  }
end

-- Pure client .conf builder (used for both downloads and QR SVG rendering)
function M.client_conf(o)
  local ep = tostring(o.endpoint or "")
  if ep:find(":", 1, true) and not ep:match("^%[") then ep = "[" .. ep .. "]" end
  local allowed = o.mode == "full_tunnel"
    and "0.0.0.0/0, ::/0"
    or table.concat(o.lan_routes or { "10.66.66.0/24", "192.168.1.0/24" }, ", ")
  local lines = {
    "# Provisioned by jiospidown (marufagul) — https://github.com/marufagul/jiospidown",
    "[Interface]",
    "PrivateKey = " .. tostring(o.client_priv or ""),
    "Address = " .. tostring(o.ip4 or "10.66.66.2") .. "/32, " .. tostring(o.ip6 or "fd66:66:66::2") .. "/128",
    "DNS = " .. tostring(o.dns or "10.66.66.1"),
    "",
    "[Peer]",
    "PublicKey = " .. tostring(o.server_pub or ""),
  }
  if o.psk and o.psk ~= "" then lines[#lines + 1] = "PresharedKey = " .. o.psk end
  lines[#lines + 1] = "Endpoint = " .. ep .. ":" .. tostring(o.port or M.PORT)
  lines[#lines + 1] = "AllowedIPs = " .. allowed
  lines[#lines + 1] = "PersistentKeepalive = 25"
  return table.concat(lines, "\n") .. "\n"
end

------------------------------------------------------------------ steps & job
function M.steps(verb)
  if verb == "apply" then
    return {
      { id = "check", text = "Check router & WireGuard support", status = "pending" },
      { id = "install", text = "Ensure WireGuard packages", status = "pending" },
      { id = "iface", text = "Configure Home WireGuard interface", status = "pending" },
      { id = "firewall", text = "Configure WireGuard firewall zone", status = "pending" },
    }
  end
  if verb == "connect" then return { { id = "service", text = "Start WireGuard Home VPN", status = "pending" } } end
  if verb == "disconnect" then return { { id = "stop", text = "Stop WireGuard Home VPN", status = "pending" } } end
  if verb == "remove" then
    return {
      { id = "cleanup", text = "Remove Home WireGuard interface and firewall zone", status = "pending" },
      { id = "uninstall", text = "Uninstall WireGuard packages", status = "pending" },
    }
  end
  return {}
end

local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

function M.job(J, E, verb, a)
  local sys = E.sys
  local o = a.options or {}
  local pl = C.platform(E)

  if verb == "apply" then
    J:step("check", "running")
    local sec = C.section(E, "wireguard")
    local chk = M.check(E)
    if chk.outside_iface and sec.owner ~= "jiospidown" then
      J:step("check", "failed", "An existing wg_home interface was created outside jiospidown.")
      return J:finish(false, "outside")
    end
    if not chk.ok then J:step("check", "failed", C.why_text("wireguard", chk.why, chk)); return J:finish(false, chk.why) end
    local consents = {}
    for _, c in ipairs(a.consents or {}) do consents[c] = true end
    for _, need in ipairs(M.plan(E, o, chk).consents) do
      if not consents[need] then J:step("check", "failed", "Tick every consent box first.", nil, "missing: " .. need); return J:finish(false, "consent") end
    end
    J:step("check", "ok")

    local installed_by_us = sec.pkg_owner == "jiospidown"
    if chk.pkg_installed then
      J:step("install", "skipped", "Built into firmware / already installed")
    else
      J:step("install", "running")
      local out = pl:install(table.concat(M.PKGS, " "))
      if not M.bin(E) then
        J:step("install", "failed", "Could not install WireGuard packages.", nil, C.mask(out):sub(-240))
        return J:finish(false, "install")
      end
      installed_by_us = true
      J:step("install", "ok")
    end

    J:step("iface", "running")
    local bin = M.bin(E)
    local port = M.valid_port(o.port) or tonumber(sec.port) or M.PORT
    local ep = M.valid_endpoint(o.endpoint) or (chk.wan and chk.wan.suggested) or ""
    local priv = trim(sys.sh("uci -q get network." .. M.IFACE .. ".private_key"))
    local pub = read_pub(E, sec) or ""
    if priv == "" or pub == "" then
      priv = trim(sys.sh(bin .. " genkey"))
      pub = trim(sys.sh("printf '%s\\n' " .. q(priv) .. " | " .. bin .. " pubkey"))
    end
    if priv == "" or pub == "" then
      J:step("iface", "failed", "Could not generate WireGuard keys.")
      return J:finish(false, "keygen")
    end
    sys.exec("mkdir -p /etc/jiospidown && printf '%s\\n' " .. q(pub) .. " > /etc/jiospidown/wg_home.pub && chmod 0644 /etc/jiospidown/wg_home.pub")
    local cmds = {
      "uci -q set network." .. M.IFACE .. "=interface",
      "uci -q set network." .. M.IFACE .. ".proto='wireguard'",
      "uci -q set network." .. M.IFACE .. ".private_key=" .. q(priv),
      "uci -q set network." .. M.IFACE .. ".listen_port=" .. q(tostring(port)),
      "uci -q delete network." .. M.IFACE .. ".addresses",
      "uci -q add_list network." .. M.IFACE .. ".addresses=" .. q(M.SUBNET4),
      "uci -q add_list network." .. M.IFACE .. ".addresses=" .. q(M.SUBNET6),
      "uci -q set network." .. M.IFACE .. ".jiospidown_comment='jiospidown home vpn (marufagul)'",
      "uci -q commit network",
    }
    sys.exec(table.concat(cmds, "; "))
    C.set(E, "wireguard", {
      owner = "jiospidown",
      enabled = "1",
      pkg_owner = installed_by_us and "jiospidown" or "system",
      port = tostring(port),
      endpoint = ep,
      subnet4 = M.SUBNET4,
      subnet6 = M.SUBNET6,
      public_key = pub,
      fw_zone = "1",
    })
    sys.exec("ifup " .. M.IFACE .. " >/dev/null 2>&1 || /etc/init.d/network reload >/dev/null 2>&1")
    J:step("iface", "ok", "10.66.66.1/24 on UDP " .. port)

    J:step("firewall", "running")
    sys.exec(table.concat(M.zone_cmds(port), "; "))
    sys.exec("/etc/init.d/firewall reload >/dev/null 2>&1")
    J:step("firewall", "ok", nil, nil, M.ZONE)
    return J:finish(true)
  end

  if verb == "connect" then
    J:step("service", "running")
    C.set(E, "wireguard", { enabled = "1" })
    sys.exec("ifup " .. M.IFACE .. " >/dev/null 2>&1")
    J:step("service", "ok")
    return J:finish(true)
  end

  if verb == "disconnect" then
    J:step("stop", "running")
    C.set(E, "wireguard", { enabled = "0" })
    sys.exec("ifdown " .. M.IFACE .. " >/dev/null 2>&1")
    J:step("stop", "ok")
    return J:finish(true)
  end

  if verb == "remove" then
    local sec = C.section(E, "wireguard")
    J:step("cleanup", "running")
    sys.exec("ifdown " .. M.IFACE .. " >/dev/null 2>&1")
    -- delete all wireguard_wg_home peer sections cleanly before deleting interface
    local CONFIG = require "jiospidown.config"
    local del = { "uci -q delete network." .. M.IFACE }
    for _, s in ipairs(CONFIG.parse_uci_show(sys.uci_show("network"))) do
      if s.type == "wireguard_" .. M.IFACE then
        local id = s.name or "@wireguard_" .. M.IFACE .. "[0]"
        del[#del + 1] = "uci -q delete network." .. id
      end
    end
    del[#del + 1] = "uci -q commit network"
    sys.exec(table.concat(del, "; "))
    if sec.fw_zone == "1" then
      sys.exec(table.concat(M.zone_remove_cmds(), "; "))
      sys.exec("/etc/init.d/firewall reload >/dev/null 2>&1")
    end
    sys.remove("/etc/jiospidown/wg_home.pub")
    local pkg_owner = sec.pkg_owner
    C.set(E, "wireguard", { owner = "", enabled = "0", fw_zone = "0", public_key = "", pkg_owner = "" })
    J:step("cleanup", "ok")

    if a.uninstall and pkg_owner == "jiospidown" and pl.manager ~= "none" then
      J:step("uninstall", "running")
      pl:remove(M.PKGS[2])
      J:step("uninstall", "ok")
    else
      J:step("uninstall", "skipped", pkg_owner ~= "jiospidown" and "Built-in WireGuard stays untouched" or "WireGuard stays installed")
    end
    return J:finish(true)
  end

  return J:finish(false, "verb")
end

------------------------------------------------------------------ peer actions (sync via commands.lua)
function M.peer_add(E, args)
  local sys = E.sys
  local sec = C.section(E, "wireguard")
  if sec.owner ~= "jiospidown" then return nil, "not_set_up" end
  local bin = M.bin(E); if not bin then return nil, "not_installed" end
  local spub = read_pub(E, sec); if not spub or spub == "" then return nil, "no_server_key" end
  local _, peers = uci_wg_info(E)
  local used = { [1] = true }
  for _, p in ipairs(peers) do
    local oct = tonumber((p.ip4 or ""):match("^10%.66%.66%.(%d+)$") or "")
    if oct then used[oct] = true end
  end
  local host_oct
  for i = 2, 254 do if not used[i] then host_oct = i; break end end
  if not host_oct then return nil, "subnet_full" end

  local ip4 = M.NET4_PREFIX .. host_oct
  local ip6 = M.NET6_PREFIX .. host_oct
  local cpriv = trim(sys.sh(bin .. " genkey"))
  local cpub = trim(sys.sh("printf '%s\\n' " .. q(cpriv) .. " | " .. bin .. " pubkey"))
  local psk = trim(sys.sh(bin .. " genpsk"))
  if cpriv == "" or cpub == "" or psk == "" then return nil, "keygen" end

  local mode = args.mode == "full_tunnel" and "full_tunnel" or "lan_dns"
  local sname = "wg_peer_" .. host_oct
  local cmds = {
    "uci -q set network." .. sname .. "=wireguard_" .. M.IFACE,
    "uci -q set network." .. sname .. ".public_key=" .. q(cpub),
    "uci -q set network." .. sname .. ".preshared_key=" .. q(psk),
    "uci -q set network." .. sname .. ".description=" .. q(args.name),
    "uci -q set network." .. sname .. ".jiospidown_mode=" .. q(mode),
    "uci -q set network." .. sname .. ".route_allowed_ips='1'",
    "uci -q delete network." .. sname .. ".allowed_ips",
    "uci -q add_list network." .. sname .. ".allowed_ips=" .. q(ip4 .. "/32"),
    "uci -q add_list network." .. sname .. ".allowed_ips=" .. q(ip6 .. "/128"),
    "uci -q commit network",
  }
  sys.exec(table.concat(cmds, "; "))
  -- Apply live without dropping existing peer tunnels (write private PSK via writef_private, never on argv)
  local pskf = E.pdir .. "/.wgpsk." .. tostring(host_oct)
  sys.exec("mkdir -p " .. q(E.pdir))
  if sys.writef_private(pskf, psk .. "\n") then
    sys.exec(bin .. " set " .. M.IFACE .. " peer " .. q(cpub) .. " preshared-key " .. q(pskf) .. " allowed-ips " .. q(ip4 .. "/32," .. ip6 .. "/128") .. " >/dev/null 2>&1")
    sys.remove(pskf)
  end

  local wan = detect_wan_endpoints(E)
  local ep = M.valid_endpoint(args.endpoint) or M.valid_endpoint(sec.endpoint) or wan.suggested or (E.cfg and E.cfg.lan_ip) or "192.168.1.1"
  local routes = { "10.66.66.0/24", "fd66:66:66::/64" }
  for _, r in ipairs(C.lan_routes(E)) do routes[#routes + 1] = r end
  local conf = M.client_conf({
    client_priv = cpriv,
    ip4 = ip4,
    ip6 = ip6,
    dns = (E.cfg and E.cfg.lan_ip) or "10.66.66.1",
    server_pub = spub,
    psk = psk,
    endpoint = ep,
    port = tonumber(sec.port) or M.PORT,
    mode = mode,
    lan_routes = routes,
  })
  return {
    ok = true,
    origin = M.ORIGIN,
    peer = { name = args.name, pub = cpub, ip4 = ip4, ip6 = ip6, mode = mode },
    conf = conf,
  }
end

function M.peer_del(E, args)
  local sys = E.sys
  local sec = C.section(E, "wireguard")
  if sec.owner ~= "jiospidown" then return nil, "not_set_up" end
  local CONFIG = require "jiospidown.config"
  local del_key
  for _, s in ipairs(CONFIG.parse_uci_show(sys.uci_show("network"))) do
    if s.type == "wireguard_" .. M.IFACE and s.o.public_key == args.pub then
      del_key = s.name or "@wireguard_" .. M.IFACE .. "[0]"
      sys.exec("uci -q delete network." .. del_key .. "; uci -q commit network")
      break
    end
  end
  if not del_key then return nil, "not_found" end
  local bin = M.bin(E)
  if bin then sys.exec(bin .. " set " .. M.IFACE .. " peer " .. q(args.pub) .. " remove >/dev/null 2>&1") end
  return { ok = true, removed = args.pub }
end

function M.logs(E) return { lines = C.logs(E.sys, { "wireguard", M.IFACE }, 50) } end

return M
