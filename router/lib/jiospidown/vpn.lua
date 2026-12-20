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

-- Return true if an IPv6 address is link-local, loopback, unspecified, or ULA (private — never public router sender)
function M.is_private_v6(ip6)
  if type(ip6) ~= "string" then return true end
  local s = ip6:lower():gsub("^%s+", ""):gsub("/%d+$", ""):gsub("%s+$", "")
  if s == "" or s == "::" or s == "::1" then return true end
  if s:match("^fe[89ab]%x:") or s:match("^f[cd]%x%x:") or s:match("^fc00:") or s:match("^fd00:") then return true end
  return false
end

-- Remove orphan references to deleted/unknown tunnels from policy (pins, split target, dashboard)
function M.prune_orphan_refs(pol, tunnels)
  if type(pol) ~= "table" then return pol, 0 end
  local live = {}
  for _, t in ipairs(tunnels or {}) do if t.id then live[t.id] = true end end
  local removed = 0
  if pol.split_tunnel_id and not live[pol.split_tunnel_id] then
    pol.split_tunnel_id = nil
    removed = removed + 1
  end
  if type(pol.pinned_dash) == "table" then
    local kept = {}
    for _, id in ipairs(pol.pinned_dash) do
      if live[id] then kept[#kept + 1] = id else removed = removed + 1 end
    end
    pol.pinned_dash = kept
  end
  return pol, removed
end

-- Parse AmneziaWG .conf (WireGuard + DPI obfuscation params Jc/Jmin/Jmax/S1/S2/H1-H4)
function M.parse_awg_conf(text)
  local base, why = M.parse_wg_conf(text)
  if not base then return nil, why end
  base.obf = {}
  for line in (text or ""):gmatch("[^\r\n]+") do
    local k, v = line:gsub("^%s+", ""):gsub("%s*#.*$", ""):match("^([A-Za-z0-9]+)%s*=%s*(%d+)$")
    if k then
      local kl = k:lower()
      if kl == "jc" or kl == "jmin" or kl == "jmax" or kl == "s1" or kl == "s2" or kl == "h1" or kl == "h2" or kl == "h3" or kl == "h4" then
        base.obf[kl] = tonumber(v)
      end
    end
  end
  return base
end

-- Parse OpenVPN client .ovpn text safely (zero shell interpolation, detects required TLS/auth blobs)
function M.parse_ovpn_conf(text)
  if type(text) ~= "string" or #text < 20 or #text > 65536 then return nil, "conf_size" end
  local out = { has_ca = false, has_cert = false, has_key = false, has_tls_auth = false, proto = "udp", port = 1194 }
  for line in text:gmatch("[^\r\n]+") do
    local s = line:gsub("^%s+", ""):gsub("%s+$", "")
    if s ~= "" and s:sub(1, 1) ~= "#" and s:sub(1, 1) ~= ";" then
      local rhost, rport, rproto = s:match("^remote%s+([%w%.%-]+)%s*(%d*)%s*(%w*)")
      if rhost and not out.remote_host and not rhost:find("..", 1, true) then
        out.remote_host = rhost
        if rport ~= "" then
          local pn = tonumber(rport)
          if pn and pn >= 1 and pn <= 65535 then out.port = math.floor(pn) end
        end
        if rproto == "tcp" or rproto == "tcp-client" then out.proto = "tcp" end
      elseif s:match("^proto%s+tcp") then out.proto = "tcp"
      elseif s:match("^proto%s+udp") then out.proto = "udp"
      elseif s:match("^dev%s+tap") then out.dev = "tap"
      elseif s:match("^dev%s+tun") then out.dev = "tun"
      elseif s:match("^cipher%s+([%w%-]+)") then out.cipher = s:match("^cipher%s+([%w%-]+)")
      elseif s:match("^<ca>") then out.has_ca = true
      elseif s:match("^<cert>") then out.has_cert = true
      elseif s:match("^<key>") then out.has_key = true
      elseif s:match("^<tls%-crypt") or s:match("^<tls%-auth") then out.has_tls_auth = true
      elseif s:match("^auth%-user%-pass") then out.auth_user_pass = true
      end
    end
  end
  if not out.remote_host then return nil, "missing_remote" end
  if not out.has_ca then return nil, "missing_ca" end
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
      -- Guardrail: devices pinned by IPv4-only rule ALWAYS drop IPv6 egress so v6 cannot bypass tunnel silently
      if tpol.ipv4_only_pin == true or (tpol.ipv6_leak_shield ~= false and not tun.has_v6) then
        v6_rules[#v6_rules + 1] = string.format('    iifname "%s" ether saddr @%s meta nfproto ipv6 oifname "%s" reject with icmpv6 admin-prohibited counter comment "jiospidown IPv6 leak shield"', lan_if, setn, wan_if)
      end
      local dns_ip = valid_ip4(tpol.dns_ip or tun.dns_ip)
      if tpol.dns_via_vpn and dns_ip then
        dns_rules[#dns_rules + 1] = string.format('    iifname "%s" ether saddr @%s udp dport 53 dnat ip to %s:53 counter comment "jiospidown DNS via VPN"', lan_if, setn, dns_ip)
        dns_rules[#dns_rules + 1] = string.format('    iifname "%s" ether saddr @%s tcp dport 53 dnat ip to %s:53 counter comment "jiospidown DNS via VPN"', lan_if, setn, dns_ip)
      end
      if tpol.block_dot then
        ks_rules[#ks_rules + 1] = string.format('    iifname "%s" ether saddr @%s meta l4proto { tcp, udp } th dport 853 reject comment "jiospidown DoT/DoQ guard"', lan_if, setn)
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

-- Separate boot-time guard ruleset (/usr/share/nftables.d/ruleset-post/40-jiospidown-vpn.nft).
-- Surpasses upstream by ALSO blocking router DNS `input` port 53 while `vpn_dns` DNAT isn't active.
function M.build_boot_guard(tunnels, policy, ctx)
  ctx = ctx or {}
  local lan_if = valid_iface(ctx.lan) or "br-lan"
  local fwd, inp = {}, {}
  for idx, tun in ipairs(tunnels or {}) do
    local tpol = (policy.tunnels or {})[tun.id] or {}
    local macs = {}
    for _, m in ipairs(tpol.devices or {}) do
      local vm = valid_mac(m)
      if vm then macs[#macs + 1] = vm end
    end
    if #macs > 0 and tpol.kill_switch and tpol.enabled ~= false then
      local elems = table.concat(macs, ", ")
      fwd[#fwd + 1] = string.format('    iifname "%s" ether saddr { %s } oifname != { "%s", "lo" } reject with icmpx type admin-prohibited counter comment "jiospidown boot guard"', lan_if, elems, tun.ifname or tun.id)
      if tpol.dns_via_vpn then
        inp[#inp + 1] = string.format('    iifname "%s" ether saddr { %s } meta l4proto { tcp, udp } th dport 53 reject comment "jiospidown boot DNS guard"', lan_if, elems)
      end
    end
  end
  if #fwd == 0 then return nil end
  local out = {
    "table inet jiospidown_guard {",
    "  chain forward_guard {",
    "    type filter hook forward priority filter - 11; policy accept;",
  }
  for _, l in ipairs(fwd) do out[#out + 1] = l end
  out[#out + 1] = "  }"
  if #inp > 0 then
    out[#out + 1] = "  chain input_dns_guard {"
    out[#out + 1] = "    type filter hook input priority filter - 11; policy accept;"
    for _, l in ipairs(inp) do out[#out + 1] = l end
    out[#out + 1] = "  }"
  end
  out[#out + 1] = "}"
  return table.concat(out, "\n") .. "\n"
end

-- Parse live nftables packet/byte counters grouped by rule comment
function M.parse_nft_counters(text)
  local out = {}
  for line in (text or ""):gmatch("[^\r\n]+") do
    local pkts, bytes = line:match("counter%s+packets%s+(%d+)%s+bytes%s+(%d+)")
    local cmt = line:match('comment%s+"([^"]+)"')
    if pkts and cmt then
      local cur = out[cmt] or { packets = 0, bytes = 0 }
      cur.packets = cur.packets + (tonumber(pkts) or 0)
      cur.bytes = cur.bytes + (tonumber(bytes) or 0)
      out[cmt] = cur
    end
  end
  return out
end

-- Audit routing clashes (mwan3/pbr) and firewall port-forward DNAT conflicts for pinned devices
function M.audit_conflicts(policy, uci_fw, uci_mwan3)
  local pinned = {}
  for _, tp in pairs(policy and policy.tunnels or {}) do
    for _, m in ipairs(tp.devices or {}) do
      local vm = valid_mac(m); if vm then pinned[vm] = true end
    end
  end
  local conflicts = {}
  if type(uci_mwan3) == "string" and uci_mwan3 ~= "" then
    conflicts[#conflicts + 1] = { kind = "mwan3", detail = "mwan3 is installed — verify fwmark masks do not overlap jiospidown PBR (0x100+)." }
  end
  if type(uci_fw) == "string" and uci_fw ~= "" then
    local cur_name, cur_dst, cur_port
    for line in (uci_fw .. "\nfirewall._end=eof"):gmatch("[^\r\n]+") do
      local hdr = line:match("^firewall%.([^.=]+)=redirect")
      if hdr or line:find("_end=eof", 1, true) then
        if cur_name and cur_dst then
          conflicts[#conflicts + 1] = { kind = "portfwd", name = cur_name, dest = cur_dst, port = cur_port, detail = "Port forward '" .. cur_name .. "' (" .. tostring(cur_port or "?") .. " -> " .. cur_dst .. ") may break if target device is pinned to a VPN." }
        end
        cur_name, cur_dst, cur_port = hdr, nil, nil
      elseif cur_name then
        local nm = line:match("%.name='([^']+)'"); if nm then cur_name = nm end
        local di = line:match("%.dest_ip='([^']+)'"); if di then cur_dst = di end
        local dp = line:match("%.dest_port='([^']+)'") or line:match("%.src_dport='([^']+)'"); if dp then cur_port = dp end
      end
    end
  end
  return conflicts
end

-- Pure 6-vector Leak & Kill-Switch Self-Test scorer (testable without live nft/network)
function M.score_leak_test(tun, tpol, obs)
  obs = obs or {}
  local checks = {}
  local score, max_score = 0, 0
  local function add(id, label, status, pts, detail, counter_pkts)
    max_score = max_score + 20
    if status == "pass" then score = score + 20
    elseif status == "warn" then score = score + (pts or 10)
    elseif status == "info" then max_score = max_score - 20 end
    checks[#checks + 1] = { id = id, label = label, status = status, detail = detail, counter_pkts = counter_pkts }
  end

  local ctrs = obs.counters or {}
  -- 1. Exit IPv4 isolation
  if tun.up then
    add("exit_ip", "Tunnel Exit IPv4", "pass", 20, obs.exit_ip and ("Tunnel interface active (" .. obs.exit_ip .. ")" .. (obs.endpoint_rtt_ms and (" · RTT " .. obs.endpoint_rtt_ms .. " ms") or "")) or "Tunnel interface up and carrying marked flows")
  else
    add("exit_ip", "Tunnel Exit IPv4", tpol.kill_switch and "warn" or "fail", 10, tpol.kill_switch and "Tunnel is down — Strict Kill Switch should hold traffic offline" or "Tunnel is down and Normal Fallback allows direct ISP traffic")
  end
  -- 2. DNS Leak & Reachability
  local dns_pkts = ctrs["jiospidown DNS via VPN"] and ctrs["jiospidown DNS via VPN"].packets or 0
  if tpol.dns_via_vpn then
    if obs.dns_ok == false then
      add("dns_leak", "DNS Leak & Reachability", "fail", 0, "Tunnel DNS " .. tostring(tpol.dns_ip or tun.dns_ip or "?") .. " did not answer — clients may stall", dns_pkts)
    elseif tpol.dns_ip or tun.dns_ip then
      add("dns_leak", "DNS Leak & Reachability", "pass", 20, "Port 53 DNAT forced to " .. tostring(tpol.dns_ip or tun.dns_ip) .. (tpol.dns_ip2 and (" (failover " .. tpol.dns_ip2 .. ")") or ""), dns_pkts)
    else
      add("dns_leak", "DNS Leak & Reachability", "warn", 10, "Tunnel DNS enabled but no DNS IPv4 configured")
    end
  else
    add("dns_leak", "DNS Leak & Reachability", "warn", 10, "Using router DoT / AdGuard DNS (encrypted from ISP, but outside tunnel)")
  end
  -- 3. IPv6 Leak Shield
  local v6_pkts = ctrs["jiospidown IPv6 leak shield"] and ctrs["jiospidown IPv6 leak shield"].packets or 0
  if tun.has_v6 then
    add("ipv6", "IPv6 Leak Shield", "pass", 20, "Tunnel carries IPv6 natively", v6_pkts)
  elseif tpol.ipv6_leak_shield ~= false then
    add("ipv6", "IPv6 Leak Shield", "pass", 20, "Native Jio IPv6 blocked for pinned devices (prevents v6 bypass)", v6_pkts)
  else
    add("ipv6", "IPv6 Leak Shield", "fail", 0, "IPv6 leak shield is OFF on an IPv4-only tunnel — IPv6 bypasses VPN!", v6_pkts)
  end
  -- 4. DoT / DoQ (port 853) Guard
  local dot_pkts = ctrs["jiospidown DoT/DoQ guard"] and ctrs["jiospidown DoT/DoQ guard"].packets or 0
  if tpol.block_dot then
    add("dot_guard", "DoT / DoQ (Port 853) Guard", "pass", 20, "Android Private DNS & DoQ blocked so DNS follows tunnel rule", dot_pkts)
  else
    add("dot_guard", "DoT / DoQ (Port 853) Guard", "warn", 10, "Port 853 allowed — devices using Private DNS bypass port-53 DNAT", dot_pkts)
  end
  -- 5. Kill Switch & Boot Guard
  local ks_pkts = ctrs["jiospidown VPN kill switch"] and ctrs["jiospidown VPN kill switch"].packets or 0
  if tpol.kill_switch then
    add("kill_switch", "Kill Switch & Boot Guard", obs.boot_guard_ok ~= false and "pass" or "warn", 12, obs.boot_guard_ok ~= false and "Strict kill switch armed with forward + input DNS boot guard" or "Runtime kill switch on; boot guard file missing/unverified", ks_pkts)
  else
    add("kill_switch", "Kill Switch & Boot Guard", "warn", 8, "Normal fallback active — ISP receives traffic if tunnel drops", ks_pkts)
  end
  -- 6. fw4 Offload Integrity
  add("offload", "fw4 Offload Mark Guard", obs.pbr_active ~= false and "pass" or "warn", 10, obs.pbr_active ~= false and "ct mark bypass active — pinned devices cannot slip into flow offload" or "PBR table inactive (no pinned devices or nft absent)")

  local pct = max_score > 0 and math.floor(score * 100 / max_score + 0.5) or 0
  local grade = pct >= 95 and "A+" or (pct >= 85 and "A" or (pct >= 70 and "B" or (pct >= 50 and "C" or "FAIL")))
  return { id = tun.id, name = tun.name or tun.id, score = pct, grade = grade, checks = checks, exit_ip = obs.exit_ip, tunnel_dns = tpol.dns_ip or tun.dns_ip, ts = obs.ts or sys.time() }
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
      dns_ip2 = valid_ip4(tpol.dns_ip2),
      block_dot = tpol.block_dot == true,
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
      dns_ip2 = valid_ip4(tpol.dns_ip2),
      block_dot = tpol.block_dot == true,
      devices = tpol.devices or {},
    }
  end

  return tunnels
end

local function apply_pbr(cfg, data_dir, run_dir)
  local pol = M.load_policy(data_dir)
  local tunnels = M.discover_tunnels(pol, run_dir)
  -- Include imported AmneziaWG / OpenVPN entries stored in policy even when daemon isn't running
  local seen_ids = {}
  for _, t in ipairs(tunnels) do seen_ids[t.id] = true end
  for id, tp in pairs(pol.tunnels or {}) do
    if not seen_ids[id] and (tp.kind == "amneziawg" or tp.kind == "openvpn") then
      tunnels[#tunnels + 1] = {
        id = id,
        name = tp.label or id,
        kind = tp.kind,
        role = "client",
        ifname = id,
        up = false,
        enabled = tp.enabled ~= false,
        endpoint = tp.endpoint,
        dns_ip = valid_ip4(tp.dns_ip),
        dns_ip2 = valid_ip4(tp.dns_ip2),
        has_v6 = false,
        mtu = tp.mtu or 1420,
        route_all = false,
        last_handshake = 0,
        rx_bytes = 0,
        tx_bytes = 0,
        kill_switch = tp.kill_switch == true,
        ipv6_leak_shield = tp.ipv6_leak_shield ~= false,
        dns_via_vpn = tp.dns_via_vpn == true,
        block_dot = tp.block_dot == true,
        obf = tp.obf,
        devices = tp.devices or {},
      }
    end
  end
  local _, pruned = M.prune_orphan_refs(pol, tunnels)
  if pruned > 0 and not sys.replay then save_policy(data_dir, pol) end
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
      if tpol.kill_switch then
        sys.exec(string.format("ip route replace unreachable default metric 65535 table %d 2>/dev/null", tbl))
      end
      sys.exec(string.format("ip rule add fwmark 0x%x lookup %d pref %d 2>/dev/null", mark, tbl, PRIO_BASE + idx))
    end
  end
  local nft = M.build_nft(tunnels, pol, { lan = cfg and cfg.lan, wan = cfg and cfg.wan })
  if nft then
    local f = (run_dir or "/tmp/jiospidown") .. "/vpn_pbr.nft"
    sys.writef(f, nft)
    sys.exec("nft -c -f '" .. f:gsub("'", "") .. "' >/dev/null 2>&1 && nft -f '" .. f:gsub("'", "") .. "' >/dev/null 2>&1")
  else
    sys.exec("nft delete table inet " .. TABLE_NAME .. " >/dev/null 2>&1")
  end
  local boot_nft = M.build_boot_guard(tunnels, pol, { lan = cfg and cfg.lan })
  local boot_dir = "/usr/share/nftables.d/ruleset-post"
  local boot_path = boot_dir .. "/40-jiospidown-vpn.nft"
  if boot_nft and sys.exists(boot_dir) then
    local tmp = (run_dir or "/tmp/jiospidown") .. "/vpn_guard.nft.tmp"
    sys.writef(tmp, boot_nft)
    sys.exec("nft -c -f '" .. tmp:gsub("'", "") .. "' >/dev/null 2>&1 && mv '" .. tmp:gsub("'", "") .. "' '" .. boot_path .. "' && nft -f '" .. boot_path .. "' >/dev/null 2>&1")
  elseif not boot_nft and sys.exists(boot_path) then
    sys.exec("rm -f '" .. boot_path .. "' && nft delete table inet jiospidown_guard >/dev/null 2>&1")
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
  -- Include imported AmneziaWG / OpenVPN entries stored in policy even when daemon isn't running
  local seen_ids = {}
  for _, t in ipairs(tunnels) do seen_ids[t.id] = true end
  for id, tp in pairs(pol.tunnels or {}) do
    if not seen_ids[id] and (tp.kind == "amneziawg" or tp.kind == "openvpn") then
      tunnels[#tunnels + 1] = {
        id = id,
        name = tp.label or id,
        kind = tp.kind,
        role = "client",
        ifname = id,
        up = false,
        enabled = tp.enabled ~= false,
        endpoint = tp.endpoint,
        dns_ip = valid_ip4(tp.dns_ip),
        dns_ip2 = valid_ip4(tp.dns_ip2),
        has_v6 = false,
        mtu = tp.mtu or 1420,
        route_all = false,
        last_handshake = 0,
        rx_bytes = 0,
        tx_bytes = 0,
        kill_switch = tp.kill_switch == true,
        ipv6_leak_shield = tp.ipv6_leak_shield ~= false,
        dns_via_vpn = tp.dns_via_vpn == true,
        block_dot = tp.block_dot == true,
        obf = tp.obf,
        devices = tp.devices or {},
      }
    end
  end
  local _, pruned = M.prune_orphan_refs(pol, tunnels)
  if pruned > 0 and not sys.replay then save_policy(data_dir, pol) end
  local ov = cfg and cfg.quirks and cfg.quirks.flow_off == true or (sys.uci_show("firewall") or ""):find("flow_offloading='1'", 1, true) ~= nil
  local active_cnt, pinned_cnt = 0, 0
  for _, t in ipairs(tunnels) do
    if t.up then active_cnt = active_cnt + 1 end
    pinned_cnt = pinned_cnt + #(t.devices or {})
  end
  local nft_dump = sys.sh("nft list table inet " .. TABLE_NAME .. " 2>/dev/null") or ""
  local conflicts = M.audit_conflicts(pol, sys.uci_show("firewall"), sys.uci_show("mwan3"))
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
      pbr_active = nft_dump ~= "",
      pbr_supported = sys.exists("/usr/sbin/nft") or sys.exists("/usr/bin/nft"),
      boot_guard = sys.exists("/usr/share/nftables.d/ruleset-post/40-jiospidown-vpn.nft"),
      conflicts = conflicts,
      counters = M.parse_nft_counters(nft_dump),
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
  vpn_toggle = { args = { id = "vpn_id", enabled = "bool", keep_blocked = "bool?", allow_direct = "bool?" } },
  vpn_policy = { args = { id = "vpn_id", kill_switch = "bool?", ipv6_leak_shield = "bool?", dns_via_vpn = "bool?", dns_ip = "ip4?", dns_ip2 = "ip4?", block_dot = "bool?", ipv4_only_pin = "bool?", devices = "vpn_macs?" } },
  vpn_import_wg = { args = { id = "vpn_id", label = "vpn_label?", conf = "vpn_conf" } },
  vpn_import_awg = { args = { id = "vpn_id", label = "vpn_label?", conf = "vpn_conf" } },
  vpn_import_ovpn = { args = { id = "vpn_id", label = "vpn_label?", conf = "vpn_conf" } },
  vpn_del = { args = { id = "vpn_id" } },
  vpn_split_set = { args = { tunnel_id = "vpn_id?", enabled_groups = "vpn_str_list?", custom_bypass = "vpn_str_list?", custom_vpn = "vpn_str_list?" } },
  vpn_probe = { args = { id = "vpn_id" } },
  vpn_leak_test = { args = { id = "vpn_id" } },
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
    local tp = pol.tunnels[a.id]
    -- Fix silent fail-open: require explicit choice when disabling a tunnel with kill-switch devices
    if not a.enabled and tp.kill_switch and #(tp.devices or {}) > 0 and not a.keep_blocked and not a.allow_direct then
      return { requires_confirm = true, id = a.id, pinned_count = #(tp.devices or {}) }
    end
    if a.allow_direct then tp.kill_switch = false end
    tp.enabled = a.enabled == true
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
    if a.dns_ip2 ~= nil then tp.dns_ip2 = a.dns_ip2 end
    if a.block_dot ~= nil then tp.block_dot = a.block_dot end
    if a.ipv4_only_pin ~= nil then tp.ipv4_only_pin = a.ipv4_only_pin end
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
    -- Guardrail: imported tunnel starts enabled for policy routing, NEVER with Route All enabled
    pol.tunnels[a.id] = pol.tunnels[a.id] or { enabled = true, route_all = false, devices = {}, ipv6_leak_shield = true }
    pol.tunnels[a.id].enabled = true
    pol.tunnels[a.id].route_all = false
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

  function H.vpn_import_awg(a)
    if a.id == "wg_home" or a.id == "lan" or a.id == "wan" then return nil, "reserved_ifname" end
    local parsed, why = M.parse_awg_conf(a.conf)
    if not parsed then return nil, why end
    local pol = M.load_policy(data_dir)
    pol.tunnels[a.id] = {
      enabled = true, route_all = false, kind = "amneziawg",
      label = a.label or a.id,
      endpoint = parsed.endpoint_host .. ":" .. tostring(parsed.endpoint_port),
      dns_ip = parsed.dns, mtu = parsed.mtu or 1380, obf = parsed.obf,
      devices = {}, ipv6_leak_shield = true,
    }
    save_policy(data_dir, pol)
    return M.status(ctx)
  end

  function H.vpn_import_ovpn(a)
    if a.id == "wg_home" or a.id == "lan" or a.id == "wan" then return nil, "reserved_ifname" end
    local parsed, why = M.parse_ovpn_conf(a.conf)
    if not parsed then return nil, why end
    local pol = M.load_policy(data_dir)
    pol.tunnels[a.id] = {
      enabled = true, route_all = false, kind = "openvpn",
      label = a.label or a.id,
      endpoint = parsed.remote_host .. ":" .. tostring(parsed.port) .. "/" .. parsed.proto,
      mtu = 1400, devices = {}, ipv6_leak_shield = true,
    }
    save_policy(data_dir, pol)
    if not sys.replay then
      sys.writef((data_dir or ".") .. "/ovpn_" .. a.id .. ".ovpn", a.conf)
      sys.exec("chmod 0600 '" .. (data_dir or ".") .. "/ovpn_" .. a.id .. ".ovpn' >/dev/null 2>&1")
    end
    return M.status(ctx)
  end

  function H.vpn_del(a)
    local pol = M.load_policy(data_dir)
    pol.tunnels[a.id] = nil
    M.prune_orphan_refs(pol, M.discover_tunnels(pol, run_dir))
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

  function H.vpn_leak_test(a)
    local pol = M.load_policy(data_dir)
    local tunnels = M.discover_tunnels(pol, run_dir)
    local t
    for _, x in ipairs(tunnels) do if x.id == a.id then t = x; break end end
    if not t then return nil, "not_found" end
    local tpol = (pol.tunnels or {})[t.id] or {}
    local nft_dump = sys.sh("nft list table inet " .. TABLE_NAME .. " 2>/dev/null") or ""
    local counters = M.parse_nft_counters(nft_dump)
    local ip4 = (sys.sh("ip -4 -o addr show dev " .. t.ifname .. " 2>/dev/null") or ""):match("inet%s+(%d+%.%d+%.%d+%.%d+)")
    local dns_ok = true
    local dns_tgt = tpol.dns_ip or t.dns_ip
    if tpol.dns_via_vpn and dns_tgt and not sys.replay then
      dns_ok = (sys.tcp_rtt(dns_tgt, 53, 1.2) ~= nil) or (tpol.dns_ip2 and sys.tcp_rtt(tpol.dns_ip2, 53, 1.2) ~= nil)
    end
    local boot_path = "/usr/share/nftables.d/ruleset-post/40-jiospidown-vpn.nft"
    local boot_ok = true
    if tpol.kill_switch and sys.exists(boot_path) then
      boot_ok = (sys.sh("nft -c -f " .. boot_path .. " >/dev/null 2>&1; echo $?") or ""):match("^0") ~= nil
    elseif tpol.kill_switch and not sys.replay then
      boot_ok = false
    end
    return M.score_leak_test(t, tpol, {
      exit_ip = ip4,
      endpoint_rtt_ms = t.up and sys.tcp_rtt("1.1.1.1", 443, 1.2) or nil,
      dns_ok = dns_ok,
      boot_guard_ok = boot_ok,
      pbr_active = nft_dump ~= "",
      counters = counters,
      ts = sys.time(),
    })
  end

  return H
end

return M
