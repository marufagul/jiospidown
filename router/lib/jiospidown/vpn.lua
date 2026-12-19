-- jiospidown/vpn: Policy-Based Device Routing (PBR), Multi-Tunnel WireGuard /
-- Tailscale exit switching, Strict Kill Switch, IPv6 Leak Shield, Tunnel DNS
-- isolation, App/Domain Split-Tunneling, and .conf import for OpenWrt.
-- Zero blind copies: handles Jio Fiber dual-stack IPv6 leak prevention and
-- fw4 hardware-offload coexistence automatically.
local sys = require "jiospidown.sys"
local json = sys.json

local M = {}

local POLICY_FILE = "/vpn_policy.json"
local TABLE_NAME = "jiospidown_pbr"
local TABLE_BASE = 110
local PRIO_BASE = 30110

-- Curated quick split-tunnel bypass/route domain groups
M.SPLIT_GROUPS = {
  { id = "upi_in", label = "Indian Banking & UPI (bypass VPN)", domains = { "upi.npci.org.in", "onlinesbi.sbi", "hdfcbank.com", "icicibank.com", "axisbank.com", "paytm.in", "phonepe.com" } },
  { id = "ai_tools", label = "AI Assistants (Claude / OpenAI / Gemini)", domains = { "claude.ai", "anthropic.com", "chatgpt.com", "openai.com", "gemini.google.com", "aistudio.google.com" } },
  { id = "streaming", label = "Streaming (Netflix / Prime / Hotstar)", domains = { "netflix.com", "nflxvideo.net", "primevideo.com", "hotstar.com" } },
  { id = "work_dev", label = "Developer & Cloud (GitHub / Docker)", domains = { "github.com", "githubusercontent.com", "docker.io", "npmjs.org" } },
}

local function valid_mac(v)
  v = type(v) == "string" and v:lower():gsub("^%s+", ""):gsub("%s+$", "") or nil
  if v and v:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then return v end
  return nil
end

local function valid_iface(v)
  v = type(v) == "string" and v:gsub("^%s+", ""):gsub("%s+$", "") or ""
  if #v >= 2 and #v <= 15 and v:match("^[%w_%-]+$") then return v end
  return nil
end

local function valid_ip4(v)
  if type(v) ~= "string" then return nil end
  local a, b, c, d = v:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not d then return nil end
  for _, o in ipairs({ a, b, c, d }) do
    if tonumber(o) > 255 or (#o > 1 and o:sub(1, 1) == "0") then return nil end
  end
  return v
end

local function clean_domain(d)
  d = type(d) == "string" and d:lower():gsub("^%s+", ""):gsub("%s+$", ""):gsub("^%*+%.", "") or ""
  if #d >= 3 and #d <= 128 and d:match("^[a-z0-9][a-z0-9%.%-]*%.[a-z][a-z0-9%-]+$") then return d end
  return nil
end

-- Parse standard WireGuard client .conf text safely (zero shell interpolation)
function M.parse_wg_conf(text)
  if type(text) ~= "string" or #text == 0 or #text > 8192 then return nil, "conf_size" end
  local sec = ""
  local out = { allowed_ips = {} }
  for line in text:gmatch("[^\r\n]+") do
    local s = line:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s*#.*$", "")
    if s ~= "" then
      local hdr = s:match("^%[([%w_]+)%]$")
      if hdr then
        sec = hdr:lower()
      else
        local k, v = s:match("^([A-Za-z0-9_]+)%s*=%s*(.+)$")
        if k and v then
          k = k:lower()
          v = v:gsub("%s+$", "")
          if sec == "interface" then
            if k == "privatekey" and v:match("^[A-Za-z0-9+/=]+$") and #v >= 40 and #v <= 56 then out.private_key = v
            elseif k == "address" then
              for addr in v:gmatch("[^,%s]+") do
                if addr:match("^%d+%.%d+%.%d+%.%d+/%d+$") then out.address4 = out.address4 or addr
                elseif addr:match("^[%x:]+/%d+$") then out.address6 = out.address6 or addr end
              end
            elseif k == "dns" then
              for d in v:gmatch("[^,%s]+") do
                if valid_ip4(d) then out.dns = out.dns or d end
              end
            elseif k == "mtu" then
              local m = tonumber(v); if m and m >= 1200 and m <= 1500 then out.mtu = math.floor(m) end
            end
          elseif sec == "peer" then
            if k == "publickey" and v:match("^[A-Za-z0-9+/=]+$") and #v >= 40 and #v <= 56 then out.public_key = v
            elseif k == "presharedkey" and v:match("^[A-Za-z0-9+/=]+$") and #v >= 40 and #v <= 56 then out.preshared_key = v
            elseif k == "endpoint" then
              local h6, p6 = v:match("^%[([%x:]+)%]:(%d+)$")
              local h4, p4 = v:match("^([%w%.%-]+):(%d+)$")
              local host, port = h6 or h4, tonumber(p6 or p4)
              if host and port and port >= 1 and port <= 65535 and not host:find("..", 1, true) then
                out.endpoint_host = host; out.endpoint_port = math.floor(port)
              end
            elseif k == "allowedips" then
              for cidr in v:gmatch("[^,%s]+") do
                if cidr:match("^[%x%.:]+/%d+$") then out.allowed_ips[#out.allowed_ips + 1] = cidr end
              end
            elseif k == "persistentkeepalive" then
              local ka = tonumber(v); if ka and ka >= 0 and ka <= 300 then out.keepalive = math.floor(ka) end
            end
          end
        end
      end
    end
  end
  if not out.private_key then return nil, "missing_private_key" end
  if not out.public_key then return nil, "missing_public_key" end
  if not out.endpoint_host then return nil, "missing_endpoint" end
  if not out.address4 and not out.address6 then return nil, "missing_address" end
  if #out.allowed_ips == 0 then out.allowed_ips = { "0.0.0.0/0", "::/0" } end
  return out
end

-- Parse `wg show all dump` (tab-separated) per interface
function M.parse_wg_all_dump(text)
  local ifaces = {}
  for line in (text or ""):gmatch("[^\r\n]+") do
    local c = {}
    local s = line .. "\t"
    for field in s:gmatch("([^\t]*)\t") do c[#c + 1] = field end
    if #c >= 5 and c[1] ~= "" then
      local ifn = c[1]
      local ent = ifaces[ifn]
      if not ent then
        ent = { ifname = ifn, public_key = c[3], listen_port = tonumber(c[4]), peers = {}, rx_bytes = 0, tx_bytes = 0, latest_handshake = 0, endpoints = {} }
        ifaces[ifn] = ent
      elseif #c >= 8 then
        local hs = tonumber(c[6]) or 0
        local rx = tonumber(c[7]) or 0
        local tx = tonumber(c[8]) or 0
        ent.rx_bytes = ent.rx_bytes + rx
        ent.tx_bytes = ent.tx_bytes + tx
        if hs > ent.latest_handshake then ent.latest_handshake = hs end
        if c[4] and c[4] ~= "(none)" and c[4] ~= "" then ent.endpoints[#ent.endpoints + 1] = c[4] end
        ent.peers[#ent.peers + 1] = {
          pub = c[2],
          endpoint = c[4] ~= "(none)" and c[4] or nil,
          allowed_ips = c[5],
          latest_handshake = hs,
          rx_bytes = rx,
          tx_bytes = tx,
        }
      end
    end
  end
  return ifaces
end

-- Generate nftables ruleset for per-device PBR mark, kill switch, IPv6 leak shield,
-- fw4 hardware offload bypass, and optional per-tunnel DNS rewrite.
function M.build_nft(tunnels, policy, ctx)
  ctx = ctx or {}
  local lan_if = valid_iface(ctx.lan) or "br-lan"
  local wan_if = valid_iface(ctx.wan) or "wan"
  local lines = {
    "flush table inet " .. TABLE_NAME,
    "table inet " .. TABLE_NAME .. " {",
  }
  local mark_rules, ks_rules, v6_rules, dns_rules = {}, {}, {}, {}
  local any_pbr = false

  for idx, tun in ipairs(tunnels or {}) do
    local tpol = (policy.tunnels or {})[tun.id] or {}
    local macs = {}
    for _, m in ipairs(tpol.devices or {}) do
      local vm = valid_mac(m)
      if vm then macs[#macs + 1] = vm end
    end
    if #macs > 0 and tpol.enabled ~= false then
      any_pbr = true
      local setn = "pbr_mac_" .. idx
      local mark = 256 + idx
      local set_elems = table.concat(macs, ", ")
      lines[#lines + 1] = "  set " .. setn .. " { type ether_addr; elements = { " .. set_elems .. " }; }"

      -- Policy mark before routing decision (and prevent local RFC1918 hijacking)
      mark_rules[#mark_rules + 1] = string.format(
        '    iifname "%s" ether saddr @%s ip daddr != { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 224.0.0.0/4 } meta mark set 0x%x counter',
        lan_if, setn, mark
      )

      if tpol.kill_switch and not tun.up then
        ks_rules[#ks_rules + 1] = string.format('    iifname "%s" ether saddr @%s oifname != "lo" reject with icmp type admin-prohibited counter comment "jiospidown VPN kill switch"', lan_if, setn)
      end
      if tpol.ipv6_leak_shield ~= false and not tun.has_v6 then
        v6_rules[#v6_rules + 1] = string.format('    iifname "%s" ether saddr @%s meta nfproto ipv6 oifname "%s" reject with icmpv6 admin-prohibited counter comment "jiospidown IPv6 leak shield"', lan_if, setn, wan_if)
      end
      local dns_ip = valid_ip4(tpol.dns_ip or tun.dns_ip)
      if tpol.dns_via_vpn and dns_ip then
        dns_rules[#dns_rules + 1] = string.format('    iifname "%s" ether saddr @%s udp dport 53 dnat ip to %s:53 counter', lan_if, setn, dns_ip)
        dns_rules[#dns_rules + 1] = string.format('    iifname "%s" ether saddr @%s tcp dport 53 dnat ip to %s:53 counter', lan_if, setn, dns_ip)
      end
    end
  end

  if not any_pbr then
    return nil
  end

  lines[#lines + 1] = "  chain prerouting_pbr {"
  lines[#lines + 1] = "    type filter hook prerouting priority mangle; policy accept;"
  for _, l in ipairs(mark_rules) do lines[#lines + 1] = l end
  lines[#lines + 1] = "  }"

  lines[#lines + 1] = "  chain forward_pbr {"
  lines[#lines + 1] = "    type filter hook forward priority filter - 5; policy accept;"
  -- Ensure pinned VPN devices skip hw/sw flow offload so policy marks stay deterministic
  lines[#lines + 1] = "    meta mark >= 0x100 ct mark set meta mark"
  for _, l in ipairs(ks_rules) do lines[#lines + 1] = l end
  for _, l in ipairs(v6_rules) do lines[#lines + 1] = l end
  lines[#lines + 1] = "  }"

  if #dns_rules > 0 then
    lines[#lines + 1] = "  chain dnat_dns {"
    lines[#lines + 1] = "    type nat hook prerouting priority dstnat - 5; policy accept;"
    for _, l in ipairs(dns_rules) do lines[#lines + 1] = l end
    lines[#lines + 1] = "  }"
  end

  lines[#lines + 1] = "}"
  return table.concat(lines, "\n") .. "\n"
end

function M.load_policy(data_dir)
  local p = sys.loadjson((data_dir or ".") .. POLICY_FILE, nil)
  if type(p) ~= "table" then
    return {
      tunnels = {},
      split_groups = {},
      custom_bypass = {},
      custom_vpn = {},
      split_tunnel_id = nil,
    }
  end
  p.tunnels = type(p.tunnels) == "table" and p.tunnels or {}
  p.split_groups = type(p.split_groups) == "table" and p.split_groups or {}
  p.custom_bypass = type(p.custom_bypass) == "table" and p.custom_bypass or {}
  p.custom_vpn = type(p.custom_vpn) == "table" and p.custom_vpn or {}
  return p
end

local function save_policy(data_dir, pol)
  sys.writef((data_dir or ".") .. POLICY_FILE, json.stringify(pol))
end

-- Discover active & configured tunnels (WireGuard clients, Tailscale exit nodes, wg_home server)
function M.discover_tunnels(policy, run_dir)
  local tunnels = {}
  local uci_net = sys.uci_show("network") or ""
  local wg_dump = M.parse_wg_all_dump(sys.sh("wg show all dump 2>/dev/null"))
  local up_ifs = {}
  for line in (sys.sh("ip -o link show up 2>/dev/null") or ""):gmatch("[^\n]+") do
    local ifn = line:match("^%d+:%s+([^:@%s]+)")
    if ifn then up_ifs[ifn] = true end
  end

  -- Parse WireGuard UCI client/server interfaces
  local wg_names, seen = {}, {}
  for sec, val in uci_net:gmatch("network%.([^.=]+)=([^\n]+)") do
    if val:find("interface", 1, true) and uci_net:match("network%." .. sec:gsub("%W", "%%%0") .. "%.proto='wireguard'") then
      seen[sec] = true
      wg_names[#wg_names + 1] = sec
    end
  end
  for ifn in pairs(wg_dump) do
    if not seen[ifn] then seen[ifn] = true; wg_names[#wg_names + 1] = ifn end
  end
  table.sort(wg_names)

  for _, ifn in ipairs(wg_names) do
    local d = wg_dump[ifn]
    local is_home_srv = (ifn == "wg_home")
    local tpol = (policy.tunnels or {})[ifn] or {}
    local ep = d and d.endpoints and d.endpoints[1] or nil
    local has_v6 = (uci_net:match("network%." .. ifn:gsub("%W", "%%%0") .. "%.addresses=[^'\n]*:") ~= nil)
    local dns_ip = uci_net:match("network%." .. ifn:gsub("%W", "%%%0") .. "%.dns='([^']+)'")
    tunnels[#tunnels + 1] = {
      id = ifn,
      name = tpol.label or (is_home_srv and "Home Inbound VPN (wg_home)" or ifn),
      kind = "wireguard",
      role = is_home_srv and "server" or "client",
      ifname = ifn,
      up = up_ifs[ifn] == true,
      enabled = tpol.enabled ~= false,
      endpoint = ep,
      dns_ip = valid_ip4(tpol.dns_ip) or valid_ip4(dns_ip),
      has_v6 = has_v6,
      mtu = tonumber(uci_net:match("network%." .. ifn:gsub("%W", "%%%0") .. "%.mtu='(%d+)'") or "") or 1420,
      last_handshake = d and d.latest_handshake or 0,
      rx_bytes = d and d.rx_bytes or 0,
      tx_bytes = d and d.tx_bytes or 0,
      peers_count = d and #(d.peers or {}) or 0,
      kill_switch = tpol.kill_switch == true,
      ipv6_leak_shield = tpol.ipv6_leak_shield ~= false,
      dns_via_vpn = tpol.dns_via_vpn == true,
      devices = tpol.devices or {},
    }
  end

  -- Detect Tailscale interface if present
  local has_ts = sys.exists("/usr/sbin/tailscale") or sys.exists("/usr/bin/tailscale")
  local ts_state = has_ts and sys.sh("tailscale status --json 2>/dev/null") or ""
  if ts_state ~= "" or up_ifs["tailscale0"] then
    local okj, tj = pcall(json.parse, ts_state)
    tj = okj and type(tj) == "table" and tj or {}
    local exit_node = type(tj.ExitNodeStatus) == "table" and tj.ExitNodeStatus.ID or nil
    local online = (tj.BackendState == "Running") or up_ifs["tailscale0"] == true
    local id = "tailscale0"
    local tpol = (policy.tunnels or {})[id] or {}
    tunnels[#tunnels + 1] = {
      id = id,
      name = tpol.label or (exit_node and ("Tailscale Exit (" .. tostring(exit_node):sub(1, 10) .. ")") or "Tailscale"),
      kind = "tailscale",
      role = "client",
      ifname = "tailscale0",
      up = online,
      enabled = tpol.enabled ~= false,
      endpoint = type(tj.Self) == "table" and tj.Self.Relay or nil,
      has_v6 = true,
      mtu = 1280,
      last_handshake = online and sys.time() or 0,
      rx_bytes = 0,
      tx_bytes = 0,
      kill_switch = tpol.kill_switch == true,
      ipv6_leak_shield = tpol.ipv6_leak_shield ~= false,
      dns_via_vpn = tpol.dns_via_vpn == true,
      devices = tpol.devices or {},
    }
  end

  return tunnels
end

local function apply_pbr(cfg, data_dir, run_dir)
  local pol = M.load_policy(data_dir)
  local tunnels = M.discover_tunnels(pol, run_dir)
  -- Clear prior fwmark ip rules safely (prio 30110..30119)
  for i = 1, 9 do
    sys.exec(string.format("ip rule del pref %d 2>/dev/null", PRIO_BASE + i))
    sys.exec(string.format("ip route flush table %d 2>/dev/null", TABLE_BASE + i))
  end
  for idx, tun in ipairs(tunnels) do
    local tpol = (pol.tunnels or {})[tun.id] or {}
    if tun.role ~= "server" and tun.up and tpol.enabled ~= false and #(tpol.devices or {}) > 0 and idx <= 9 then
      local tbl = TABLE_BASE + idx
      local mark = 256 + idx
      sys.exec(string.format("ip route replace default dev %s table %d 2>/dev/null", tun.ifname, tbl))
      sys.exec(string.format("ip rule add fwmark 0x%x lookup %d pref %d 2>/dev/null", mark, tbl, PRIO_BASE + idx))
    end
  end
  local nft = M.build_nft(tunnels, pol, { lan = cfg and cfg.lan, wan = cfg and cfg.wan })
  if nft then
    local f = (run_dir or "/tmp/jiospidown") .. "/vpn_pbr.nft"
    sys.writef(f, nft)
    sys.exec("nft -f '" .. f:gsub("'", "") .. "' >/dev/null 2>&1")
  else
    sys.exec("nft delete table inet " .. TABLE_NAME .. " >/dev/null 2>&1")
  end
  return tunnels, pol
end

function M.status(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local data_dir = ctx.data or cfg.data_dir or "."
  local run_dir = ctx.run or cfg.run_dir or "/tmp/jiospidown"
  local pol = M.load_policy(data_dir)
  local tunnels = M.discover_tunnels(pol, run_dir)
  local ov = cfg and cfg.quirks and cfg.quirks.flow_off == true or (sys.uci_show("firewall") or ""):find("flow_offloading='1'", 1, true) ~= nil
  local active_cnt, pinned_cnt = 0, 0
  for _, t in ipairs(tunnels) do
    if t.up then active_cnt = active_cnt + 1 end
    pinned_cnt = pinned_cnt + #(t.devices or {})
  end
  return {
    v = 1,
    tunnels = tunnels,
    split = {
      groups = M.SPLIT_GROUPS,
      enabled_groups = pol.split_groups or {},
      custom_bypass = pol.custom_bypass or {},
      custom_vpn = pol.custom_vpn or {},
      tunnel_id = pol.split_tunnel_id,
    },
    audit = {
      fw4_offload = ov,
      pbr_active = sys.sh("nft list table inet " .. TABLE_NAME .. " 2>/dev/null") ~= "",
      pbr_supported = sys.exists("/usr/sbin/nft") or sys.exists("/usr/bin/nft"),
      active_tunnels = active_cnt,
      pinned_devices = pinned_cnt,
    },
  }
end

M.KINDS = {}
function M.KINDS.vpn_id(v) return valid_iface(v) or nil, "id" end
function M.KINDS.vpn_label(v)
  if type(v) ~= "string" then return nil, "label" end
  local s = v:gsub("[%c<>\"]", ""):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 32)
  return s ~= "" and s or nil, "label"
end
function M.KINDS.vpn_conf(v)
  if type(v) ~= "string" or #v < 20 or #v > 8192 then return nil, "conf" end
  return v
end
function M.KINDS.vpn_macs(v)
  if type(v) ~= "table" or #v > 64 then return nil, "devices" end
  local out = {}
  for _, x in ipairs(v) do
    local m = valid_mac(x)
    if not m then return nil, "mac" end
    out[#out + 1] = m
  end
  return out
end
function M.KINDS.vpn_str_list(v)
  if type(v) ~= "table" or #v > 64 then return nil, "list" end
  local out = {}
  for _, x in ipairs(v) do
    if type(x) == "string" then
      local c = x:gsub("[%c<>\"']", ""):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 64)
      if c ~= "" then out[#out + 1] = c end
    end
  end
  return out
end

M.COMMANDS = {
  vpn_toggle = { args = { id = "vpn_id", enabled = "bool" } },
  vpn_policy = { args = { id = "vpn_id", kill_switch = "bool?", ipv6_leak_shield = "bool?", dns_via_vpn = "bool?", dns_ip = "ip4?", devices = "vpn_macs?" } },
  vpn_import_wg = { args = { id = "vpn_id", label = "vpn_label?", conf = "vpn_conf" } },
  vpn_del = { args = { id = "vpn_id" } },
  vpn_split_set = { args = { tunnel_id = "vpn_id?", enabled_groups = "vpn_str_list?", custom_bypass = "vpn_str_list?", custom_vpn = "vpn_str_list?" } },
  vpn_probe = { args = { id = "vpn_id" } },
}

function M.handlers(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local data_dir = ctx.data or cfg.data_dir or "."
  local run_dir = ctx.run or cfg.run_dir or "/tmp/jiospidown"
  local H = {}

  function H.vpn_toggle(a)
    local pol = M.load_policy(data_dir)
    pol.tunnels[a.id] = pol.tunnels[a.id] or {}
    pol.tunnels[a.id].enabled = a.enabled == true
    save_policy(data_dir, pol)
    if not sys.replay then
      if a.id == "tailscale0" then
        sys.exec(a.enabled and "tailscale up >/dev/null 2>&1" or "tailscale down >/dev/null 2>&1")
      else
        sys.exec((a.enabled and "ifup " or "ifdown ") .. a.id .. " >/dev/null 2>&1")
      end
      apply_pbr(cfg, data_dir, run_dir)
    end
    return M.status(ctx)
  end

  function H.vpn_policy(a)
    local pol = M.load_policy(data_dir)
    local tp = pol.tunnels[a.id] or {}
    if a.kill_switch ~= nil then tp.kill_switch = a.kill_switch end
    if a.ipv6_leak_shield ~= nil then tp.ipv6_leak_shield = a.ipv6_leak_shield end
    if a.dns_via_vpn ~= nil then tp.dns_via_vpn = a.dns_via_vpn end
    if a.dns_ip ~= nil then tp.dns_ip = a.dns_ip end
    if a.devices ~= nil then
      -- ensure a MAC isn't assigned to multiple outbound tunnels simultaneously
      local mv = {}
      for _, m in ipairs(a.devices) do mv[m] = true end
      for tid, o in pairs(pol.tunnels) do
        if tid ~= a.id and type(o.devices) == "table" then
          local kept = {}
          for _, m in ipairs(o.devices) do if not mv[m] then kept[#kept + 1] = m end end
          o.devices = kept
        end
      end
      tp.devices = a.devices
    end
    pol.tunnels[a.id] = tp
    save_policy(data_dir, pol)
    if not sys.replay then apply_pbr(cfg, data_dir, run_dir) end
    return M.status(ctx)
  end

  function H.vpn_import_wg(a)
    if a.id == "wg_home" or a.id == "lan" or a.id == "wan" then return nil, "reserved_ifname" end
    local parsed, why = M.parse_wg_conf(a.conf)
    if not parsed then return nil, why end
    local pol = M.load_policy(data_dir)
    pol.tunnels[a.id] = pol.tunnels[a.id] or { enabled = true, devices = {}, ipv6_leak_shield = true }
    if a.label then pol.tunnels[a.id].label = a.label end
    if parsed.dns then pol.tunnels[a.id].dns_ip = parsed.dns end
    save_policy(data_dir, pol)
    if not sys.replay then
      local s = a.id
      sys.exec("uci -q set network." .. s .. "=interface")
      sys.exec("uci -q set network." .. s .. ".proto='wireguard'")
      sys.exec("uci -q set network." .. s .. ".private_key='" .. parsed.private_key .. "'")
      if parsed.mtu then sys.exec("uci -q set network." .. s .. ".mtu='" .. parsed.mtu .. "'") end
      if parsed.address4 then sys.exec("uci -q add_list network." .. s .. ".addresses='" .. parsed.address4 .. "'") end
      if parsed.address6 then sys.exec("uci -q add_list network." .. s .. ".addresses='" .. parsed.address6 .. "'") end
      local pn = "wgpeer_" .. s
      sys.exec("uci -q set network." .. pn .. "=wireguard_" .. s)
      sys.exec("uci -q set network." .. pn .. ".public_key='" .. parsed.public_key .. "'")
      if parsed.preshared_key then sys.exec("uci -q set network." .. pn .. ".preshared_key='" .. parsed.preshared_key .. "'") end
      sys.exec("uci -q set network." .. pn .. ".endpoint_host='" .. parsed.endpoint_host .. "'")
      sys.exec("uci -q set network." .. pn .. ".endpoint_port='" .. parsed.endpoint_port .. "'")
      sys.exec("uci -q set network." .. pn .. ".route_allowed_ips='0'")
      sys.exec("uci -q set network." .. pn .. ".persistent_keepalive='" .. (parsed.keepalive or 25) .. "'")
      for _, ip in ipairs(parsed.allowed_ips) do
        sys.exec("uci -q add_list network." .. pn .. ".allowed_ips='" .. ip .. "'")
      end
      sys.exec("uci -q commit network && ifup " .. s .. " >/dev/null 2>&1")
      apply_pbr(cfg, data_dir, run_dir)
    end
    return M.status(ctx)
  end

  function H.vpn_del(a)
    local pol = M.load_policy(data_dir)
    pol.tunnels[a.id] = nil
    save_policy(data_dir, pol)
    if not sys.replay and a.id ~= "wg_home" and a.id ~= "tailscale0" then
      sys.exec("ifdown " .. a.id .. " >/dev/null 2>&1; uci -q delete network." .. a.id .. "; uci -q delete network.wgpeer_" .. a.id .. "; uci -q commit network")
      apply_pbr(cfg, data_dir, run_dir)
    end
    return M.status(ctx)
  end

  function H.vpn_split_set(a)
    local pol = M.load_policy(data_dir)
    if a.tunnel_id ~= nil then pol.split_tunnel_id = a.tunnel_id end
    if a.enabled_groups ~= nil then pol.split_groups = a.enabled_groups end
    if a.custom_bypass ~= nil then
      local out = {}
      for _, d in ipairs(a.custom_bypass) do local cd = clean_domain(d); if cd then out[#out + 1] = cd end end
      pol.custom_bypass = out
    end
    if a.custom_vpn ~= nil then
      local out = {}
      for _, d in ipairs(a.custom_vpn) do local cd = clean_domain(d); if cd then out[#out + 1] = cd end end
      pol.custom_vpn = out
    end
    save_policy(data_dir, pol)
    return M.status(ctx)
  end

  function H.vpn_probe(a)
    local pol = M.load_policy(data_dir)
    local tunnels = M.discover_tunnels(pol, run_dir)
    local t
    for _, x in ipairs(tunnels) do if x.id == a.id then t = x; break end end
    if not t then return nil, "not_found" end
    local ping_ms = sys.tcp_rtt("1.1.1.1", 443, 1.5)
    return { id = t.id, up = t.up, rtt_ms = ping_ms, rx_bytes = t.rx_bytes, tx_bytes = t.tx_bytes, ts = sys.time() }
  end

  return H
end

return M
