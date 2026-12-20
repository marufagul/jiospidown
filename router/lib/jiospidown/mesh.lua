-- jiospidown/mesh: Multi-AP, 802.11s Mesh, WDS/Repeater, LLDP, relayd unrelaying,
-- 802.11k/v/r fast-transition parity audit, and mesh-aware channel overlap advisor.
-- Original implementation surpassing basic HTTP-ubus polling:
--   - Parses real 802.11s `iw dev <mesh> station dump` & `mpath dump`
--   - Parses optional LLDP neighbors (`lldpcli`)
--   - Unrelays `relayd` repeaters sharing one MAC across DHCP-leased IPs
--   - Audits 802.11r (FT mobility domain), 802.11k (RRM), 802.11v (BSS-TM) parity
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local json = sys.json

local M = {
  FILE = "/mesh.json",
  MAX_NODES = 16,
  MODES = { ["80211s"] = true, wds = true, wired_ap = true, relayd = true, ping = true },
  BAND_SPANS = {
    [20] = 20, [40] = 40, [80] = 80, [160] = 160,
  },
  SUGGEST_5 = { 36, 52, 100, 116, 132, 149 },
  SUGGEST_24 = { 1, 6, 11 },
  AP_HOSTS = {
    "openwrt", "deco", "archer", "zenwifi", "orbi", "unifi", "uap", "u6",
    "eap", "velop", "cudy", "gl%-", "mikrotik", "ax3000", "repeater", "mesh", "extender", "ap%d",
  },
}

local function valid_ip4(v)
  if type(v) ~= "string" then return nil end
  local a, b, c, d = v:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not d then return nil end
  for _, o in ipairs({ a, b, c, d }) do
    if tonumber(o) > 255 or (#o > 1 and o:sub(1, 1) == "0") then return nil end
  end
  return v
end

local function valid_id(v)
  v = type(v) == "string" and v:lower():gsub("^%s+", ""):gsub("%s+$", "") or ""
  if #v >= 2 and #v <= 24 and v:match("^[a-z0-9_%-]+$") then return v end
  return nil
end

-- Parse `iw dev <mesh> station dump` into 802.11s peer records
function M.parse_mesh_dump(text)
  if type(text) ~= "string" or text == "" then return {} end
  local peers, cur = {}, nil
  for line in text:gmatch("[^\r\n]+") do
    local mac = line:match("^Station%s+([%x:]+)")
    if mac then
      cur = { mac = U.mac(mac) or mac:lower(), plink = "UNKNOWN" }
      peers[#peers + 1] = cur
    elseif cur then
      local sig = line:match("signal:%s*([%-]?%d+)")
      if sig and not cur.signal_dbm then cur.signal_dbm = tonumber(sig) end
      local sigavg = line:match("signal avg:%s*([%-]?%d+)")
      if sigavg then cur.signal_avg_dbm = tonumber(sigavg) end
      local tx = line:match("tx bitrate:%s*([%d%.]+)%s*MBit/s")
      if tx then cur.tx_mbps = tonumber(tx) end
      local rx = line:match("rx bitrate:%s*([%d%.]+)%s*MBit/s")
      if rx then cur.rx_mbps = tonumber(rx) end
      local exp = line:match("expected throughput:%s*([%d%.]+)Mbps")
      if exp then cur.expected_mbps = tonumber(exp) end
      local pl = line:match("mesh plink:%s*(%S+)")
      if pl then cur.plink = pl end
      local inact = line:match("inactive time:%s*(%d+)%s*ms")
      if inact then cur.inactive_ms = tonumber(inact) end
    end
  end
  return peers
end

-- Parse `iw dev <mesh> mpath dump` for multi-hop next-hop and metric
function M.parse_mesh_mpath(text)
  if type(text) ~= "string" or text == "" then return {} end
  local out = {}
  for line in text:gmatch("[^\r\n]+") do
    local dst, nexthop, iface, sn, metric = line:match("^([%x:]+)%s+([%x:]+)%s+(%S+)%s+(%d+)%s+(%d+)")
    if dst and nexthop and dst:find(":", 1, true) then
      out[#out + 1] = {
        dest = dst:lower(), next_hop = nexthop:lower(), iface = iface,
        sn = tonumber(sn), metric = tonumber(metric),
        direct = (dst:lower() == nexthop:lower()),
      }
    end
  end
  return out
end

-- Parse `lldpcli show neighbors -f keyvalue` (optional wired switch/AP discovery)
function M.parse_lldp(text)
  if type(text) ~= "string" or text == "" then return {} end
  local map, order = {}, {}
  for line in text:gmatch("[^\r\n]+") do
    local ifn, field, val = line:match("^lldp%.([^.]+)%.(.+)=(.*)$")
    if ifn then
      if not map[ifn] then map[ifn] = { port = ifn }; order[#order + 1] = ifn end
      if field == "chassis.name" then map[ifn].name = val
      elseif field == "chassis.mac" then map[ifn].mac = U.mac(val) or val:lower()
      elseif field == "chassis.descr" then map[ifn].descr = val
      elseif field == "chassis.mgmt-ip" then map[ifn].ip4 = valid_ip4(val) or val
      elseif field == "port.ifname" then map[ifn].remote_port = val end
    end
  end
  local out = {}
  for _, ifn in ipairs(order) do out[#out + 1] = map[ifn] end
  return out
end

-- Unrelay `relayd` entries sharing one repeater MAC across multiple DHCP-leased IPs
function M.unrelay_hosts(hosts, leases_by_ip)
  local mac_ips = {}
  for _, h in ipairs(hosts or {}) do
    local m = U.mac(h.mac)
    if m and h.ip4 then
      mac_ips[m] = mac_ips[m] or {}
      mac_ips[m][h.ip4] = true
    end
  end
  local relay_macs = {}
  for m, ips in pairs(mac_ips) do
    local n = 0; for _ in pairs(ips) do n = n + 1 end
    if n >= 2 then relay_macs[m] = true end
  end
  local out, unrelayed = {}, 0
  for _, h in ipairs(hosts or {}) do
    local row = {}
    for k, v in pairs(h) do row[k] = v end
    local m = U.mac(h.mac)
    local lmac = h.ip4 and leases_by_ip and U.mac(leases_by_ip[h.ip4]) or nil
    if m and relay_macs[m] and lmac and lmac ~= m then
      row.mac = lmac
      row.relayed = true
      row.relay_mac = m
      unrelayed = unrelayed + 1
    end
    out[#out + 1] = row
  end
  return out, unrelayed, relay_macs
end

-- Audit 802.11r (FT), 802.11k (RRM), and 802.11v (BSS-TM) parity across nodes
function M.audit_roaming(nodes)
  local issues, matrix = {}, {}
  local ref = nil
  for _, n in ipairs(nodes or {}) do
    local r = n.roam_caps or {}
    matrix[#matrix + 1] = {
      id = n.id, name = n.name,
      ft_r = r.ft_r == true, md = r.mobility_domain,
      rrm_k = r.rrm_k == true, bss_v = r.bss_v == true,
      ssid = r.ssid, wpa = r.wpa, steering = r.steering,
    }
    if n.self then ref = matrix[#matrix] end
  end
  if not ref and #matrix > 0 then ref = matrix[1] end
  if ref and #matrix >= 2 then
    for _, row in ipairs(matrix) do
      if row.id ~= ref.id then
        if row.ft_r ~= ref.ft_r then
          issues[#issues + 1] = {
            level = "warn", node = row.id,
            title = row.name .. ": 802.11r mismatch",
            detail = string.format("%s has Fast Transition (802.11r) %s while %s has it %s.", row.name, row.ft_r and "ON" or "OFF", ref.name, ref.ft_r and "ON" or "OFF"),
          }
        elseif row.ft_r and ref.md and row.md and row.md ~= ref.md then
          issues[#issues + 1] = {
            level = "warn", node = row.id,
            title = row.name .. ": Mobility Domain mismatch",
            detail = string.format("MD %s differs from %s (%s) — roaming calls may drop.", tostring(row.md), ref.name, tostring(ref.md)),
          }
        end
        if row.rrm_k ~= ref.rrm_k or row.bss_v ~= ref.bss_v then
          issues[#issues + 1] = {
            level = "info", node = row.id,
            title = row.name .. ": 802.11k/v asymmetry",
            detail = "Enable both 802.11k and 802.11v across all APs for smoother band steering.",
          }
        end
      end
    end
  end
  return { matrix = matrix, issues = issues }
end

-- Mesh-aware channel overlap advisor (skips pairs where BOTH radios share mesh=true)
function M.channel_advice(nodes)
  local by_band = { ["2.4"] = {}, ["5"] = {}, ["6"] = {} }
  for _, n in ipairs(nodes or {}) do
    for _, rad in ipairs(n.radios or {}) do
      local b = tostring(rad.band or "")
      if by_band[b] and rad.channel then
        by_band[b][#by_band[b] + 1] = {
          node = n.id, name = n.name, ch = tonumber(rad.channel),
          width = tonumber(rad.width_mhz) or (b == "2.4" and 20 or 80),
          mesh = rad.mesh == true,
        }
      end
    end
  end
  local advice = {}
  for band, list in pairs(by_band) do
    for i = 1, #list do
      for j = i + 1, #list do
        local a, b = list[i], list[j]
        if not (a.mesh and b.mesh) then
          local sep = math.abs((a.ch or 0) - (b.ch or 0))
          local hit = (band == "2.4" and sep < 5) or (band == "5" and sep < ((a.width + b.width) / 10))
          if hit then
            local pool = band == "2.4" and M.SUGGEST_24 or M.SUGGEST_5
            local used = {}
            for _, x in ipairs(list) do used[x.ch] = true end
            local rec
            for _, c in ipairs(pool) do if not used[c] then rec = c; break end end
            advice[#advice + 1] = {
              band = band, nodes = { a.name, b.name }, channels = { a.ch, b.ch },
              suggest = rec,
              detail = string.format("%s (Ch %d) overlaps %s (Ch %d) on %s GHz%s.", a.name, a.ch, b.name, b.ch, band, rec and (" — try Ch " .. rec) or ""),
            }
          end
        end
      end
    end
  end
  return advice
end

-- Identify likely AP / mesh repeater candidates from LAN devices
function M.ap_candidates(devices, existing)
  local known = {}
  for _, n in ipairs(existing or {}) do
    if n.mac then known[U.mac(n.mac) or n.mac] = true end
    if n.ip4 then known[n.ip4] = true end
  end
  local out = {}
  for _, d in ipairs(devices or {}) do
    local mac = U.mac(d.mac)
    if mac and not known[mac] and not (d.ip4 and known[d.ip4]) then
      local txt = (tostring(d.name or "") .. " " .. tostring(d.host or "") .. " " .. tostring(d.vendor or "")):lower()
      local matched = false
      for _, pat in ipairs(M.AP_HOSTS) do
        if txt:find(pat) then matched = true; break end
      end
      if matched then
        out[#out + 1] = { mac = mac, ip4 = d.ip4, name = d.name or d.host or mac, vendor = d.vendor }
      end
    end
  end
  return out
end

function M.load_nodes(data_dir)
  local d = sys.loadjson((data_dir or ".") .. M.FILE, {})
  if type(d) ~= "table" or type(d.nodes) ~= "table" then return {} end
  return d.nodes
end

local function save_nodes(data_dir, nodes)
  sys.writef((data_dir or ".") .. M.FILE, json.stringify({ v = 1, nodes = nodes }))
end

local function read_local_roam_caps()
  local w = sys.uci_show("wireless") or ""
  local ft = w:find("ieee80211r='1'", 1, true) ~= nil
  local md = w:match("mobility_domain='([^']+)'")
  local rrm = w:find("ieee80211k='1'", 1, true) ~= nil
  local bss = w:find("ieee80211v='1'", 1, true) ~= nil or w:find("bss_transition='1'", 1, true) ~= nil
  local ssid = w:match("ssid='([^']+)'")
  local wpa = w:match("encryption='([^']+)'")
  local steering = (sys.exists("/etc/init.d/usteer") and ((sys.sh("pidof usteerd") or ""):match("%d+") ~= nil)) and "usteer"
    or (sys.exists("/etc/init.d/dawn") and ((sys.sh("pidof dawn") or ""):match("%d+") ~= nil)) and "dawn"
    or "off"
  return { ft_r = ft, mobility_domain = md, rrm_k = rrm, bss_v = bss, ssid = ssid, wpa = wpa, steering = steering }
end

function M.status(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local data_dir = ctx.data or cfg.data_dir or "."
  local configured = M.load_nodes(data_dir)
  local mesh_peers, mesh_mpath = {}, {}
  for _, dev in ipairs(sys.ls("/sys/class/net")) do
    if dev:find("mesh", 1, true) then
      local dump = sys.sh("iw dev " .. dev .. " station dump 2>/dev/null")
      for _, p in ipairs(M.parse_mesh_dump(dump)) do p.iface = dev; mesh_peers[#mesh_peers + 1] = p end
      local mp = sys.sh("iw dev " .. dev .. " mpath dump 2>/dev/null")
      for _, m in ipairs(M.parse_mesh_mpath(mp)) do mesh_mpath[#mesh_mpath + 1] = m end
    end
  end
  local lldp = sys.exists("/usr/sbin/lldpcli") and M.parse_lldp(sys.sh("lldpcli show neighbors -f keyvalue 2>/dev/null")) or {}
  local self_node = {
    id = "self", self = true, kind = "router", name = cfg.hostname or "Main Router",
    model = cfg.model or "OpenWrt Router", ip4 = cfg.lan_ip or "192.168.1.1",
    state = "ok", mode = "router", radios = {}, clients = 0, weak_clients = 0,
    roam_caps = read_local_roam_caps(),
  }
  local nodes = { self_node }
  for _, c in ipairs(configured) do
    local up = (not sys.replay and c.ip4) and (sys.tcp_rtt(c.ip4, c.port or 80, 0.8) ~= nil) or false
    nodes[#nodes + 1] = {
      id = c.id, self = false, kind = "ap", name = c.name or c.id,
      model = c.model or "Satellite AP", ip4 = c.ip4, mac = c.mac,
      parent = c.parent or "self", mode = c.mode or "wired_ap",
      state = c.state or (up and "ok" or "unknown"),
      backhaul = c.backhaul or { kind = c.mode or "wired_ap", speed_mbps = c.mode == "wired_ap" and 1000 or nil },
      radios = c.radios or {}, clients = c.clients or 0, weak_clients = c.weak_clients or 0,
      roam_caps = c.roam_caps or {},
    }
  end
  local audit = M.audit_roaming(nodes)
  return {
    v = 1,
    nodes = nodes,
    mesh_peers = mesh_peers,
    mesh_mpath = mesh_mpath,
    lldp = lldp,
    roaming_audit = audit,
    channel_advice = M.channel_advice(nodes),
    candidates = {},
    ping_pong = {},
    relayed_count = 0,
  }
end

M.KINDS = {
  mesh_id = function(v) return valid_id(v) or nil, "id" end,
  mesh_name = function(v)
    if type(v) ~= "string" then return nil, "name" end
    local s = v:gsub("[%c<>\"]", ""):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 32)
    return s ~= "" and s or nil, "name"
  end,
  mesh_mode = function(v) return M.MODES[v] and v or nil, "mode" end,
}

M.COMMANDS = {
  mesh_add = { args = { id = "mesh_id", name = "mesh_name", ip4 = "ip4", mac = "mac?", mode = "mesh_mode", parent = "mesh_id?" } },
  mesh_del = { args = { id = "mesh_id" } },
  mesh_probe = { args = { ip4 = "ip4" } },
}

function M.handlers(ctx)
  ctx = ctx or {}
  local data_dir = ctx.data or (ctx.cfg and ctx.cfg.data_dir) or "."
  local H = {}
  function H.mesh_add(a)
    local nodes = M.load_nodes(data_dir)
    if #nodes >= M.MAX_NODES then return nil, "limit" end
    local kept = {}
    for _, n in ipairs(nodes) do if n.id ~= a.id then kept[#kept + 1] = n end end
    kept[#kept + 1] = {
      id = a.id, name = a.name, ip4 = a.ip4, mac = a.mac,
      mode = a.mode, parent = a.parent or "self",
      backhaul = { kind = a.mode },
    }
    save_nodes(data_dir, kept)
    return M.status(ctx)
  end
  function H.mesh_del(a)
    local nodes = M.load_nodes(data_dir)
    local kept = {}
    for _, n in ipairs(nodes) do if n.id ~= a.id then kept[#kept + 1] = n end end
    save_nodes(data_dir, kept)
    return M.status(ctx)
  end
  function H.mesh_probe(a)
    local rtt = sys.tcp_rtt(a.ip4, 80, 1.0) or sys.tcp_rtt(a.ip4, 22, 1.0)
    local runs = sys.tcp_rtt(a.ip4, 80, 0.8) and "openwrt_http" or (sys.tcp_rtt(a.ip4, 443, 0.8) and "https_only" or (sys.tcp_rtt(a.ip4, 22, 0.8) and "ssh_only" or "unreachable"))
    return { ip4 = a.ip4, reachable = (rtt ~= nil), rtt_ms = rtt, runs = runs }
  end
  return H
end

return M
