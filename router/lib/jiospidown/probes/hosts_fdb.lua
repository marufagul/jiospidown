-- probes/hosts_fdb: which bridge port each MAC sits behind (wired port, or a Wi-Fi interface that
-- is a bridge member), from the bridge forwarding table. `bridge fdb show br <br>` (package
-- ip-bridge) when present, else busybox `brctl showmacs <br>` with the port numbers mapped to
-- names through /sys/class/net/<member>/brport/port_no. Plan section 4 hosts_p:ports(), 8.1.
--
--   detect(ctx) -> score, reason   60 when a bridge answers with forwarding entries, else 0
--   new(ctx) -> fdb_p
--     fdb_p:ports() -> { [mac] = port_ifname }, meta
--       meta = { bridges = { "br-lan", ... }, src = "bridge" | "brctl", dsa = bool, wired_ports = n,
--                wifi = { [port] = true } }   bridge members that are Wi-Fi interfaces (is_wifi)
--       Local (the router's own) and permanent entries are left out. The map is returned even without a
--       DSA switch (deviation from plan section 4, which says nil): a Wi-Fi member port still tells
--       wired from wireless; meta.dsa says whether per-port counters can be trusted per device.
--   pure (tests): parse_bridge_fdb(text, br) parse_showmacs(text) bridges(devstatus, segments)
--     is_wifi(port, devstatus_of_port) -> bool
local sys = require "jiospidown.sys"

local M = { DOMAIN = "ports", SRC = "fdb" }

-- `bridge fdb show br <br>`: "<mac> dev <port> [vlan N] master <br> [permanent|static|extern_learn|offload]"
function M.parse_bridge_fdb(text, br)
  local out = {}
  for line in (text or ""):gmatch("[^\n]+") do
    local mac, port = line:match("^(%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)%s+dev%s+(%S+)")
    if mac and port ~= br and line:find(" master ", 1, true) and not line:find("permanent", 1, true) then
      mac = mac:lower()
      if not mac:match("^33:33:") and not mac:match("^01:00:5e:") then out[mac] = port end
    end
  end
  return out
end

-- busybox `brctl showmacs <br>`: "port no\tmac addr\t\tis local?\tageing timer" then "  1\t<mac>\tno\t\t  1.23"
function M.parse_showmacs(text)
  local out = {}
  for line in (text or ""):gmatch("[^\n]+") do
    local no, mac, loc = line:match("^%s*(%d+)%s+(%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)%s+(%a+)")
    if no and loc == "no" then out[mac:lower()] = tonumber(no) end
  end
  return out
end

-- bridge names and their members: from net_p segments when given, else every bridge in `network.device status`
function M.bridges(dev, segments)
  local l, members = {}, {}
  for _, s in ipairs(segments or {}) do
    if s.bridge and s.ifname then l[#l + 1] = s.ifname; members[s.ifname] = s.members end
  end
  if #l == 0 and type(dev) == "table" then
    local names = {}
    for n, d in pairs(dev) do if type(d) == "table" and d.type == "bridge" then names[#names + 1] = n end end
    table.sort(names)
    for _, n in ipairs(names) do l[#l + 1] = n end
  end
  for _, b in ipairs(l) do
    if not members[b] and type(dev) == "table" and type(dev[b]) == "table" and type(dev[b]["bridge-members"]) == "table" then
      members[b] = dev[b]["bridge-members"]
    end
  end
  return l, members
end

local function segments_of(ctx)
  local net = ctx and ctx.probes and ctx.probes.net
  if net and net.topology then
    local ok, t = pcall(net.topology, net)
    if ok and type(t) == "table" then return t.segments end
  end
  local lan = ctx and ctx.cfg and ctx.cfg.lan
  if lan then return { { ifname = lan, bridge = true } } end
  return nil
end

local function read(br, members)
  local fdb = M.parse_bridge_fdb(sys.sh("bridge fdb show br " .. br), br)
  if next(fdb) then return fdb, "bridge" end
  local by = M.parse_showmacs(sys.sh("brctl showmacs " .. br))
  if not next(by) then return {}, nil end
  local name = {}
  for _, m in ipairs(members or {}) do
    local n = tonumber((sys.readf("/sys/class/net/" .. m .. "/brport/port_no") or ""):match("0x(%x+)") or "", 16)
    if n then name[n] = m end
  end
  local out = {}
  for mac, no in pairs(by) do out[mac] = name[no] or ("port" .. no) end
  return out, "brctl"
end

-- a bridge member that is a Wi-Fi interface (netifd devtype, or the usual mac80211 / vendor names)
function M.is_wifi(port, devstatus)
  if type(devstatus) == "table" and devstatus.devtype == "wlan" then return true end
  return (port:match("^phy%d+%-") or port:match("^wlan%d") or port:match("^ra%d") or port:match("^rai%d")) ~= nil
end

function M.detect(ctx)
  local dev = sys.ubus("network.device", "status")
  local brs, members = M.bridges(dev, segments_of(ctx))
  for _, b in ipairs(brs) do
    local _, src = read(b, members[b])
    if src then return 60, "bridge forwarding table of " .. b .. " (" .. src .. ")" end
  end
  return 0, #brs > 0 and "bridge forwarding table empty or unreadable" or "no bridge"
end

function M.new(ctx)
  local o = {}
  function o:ports()
    local dev = sys.ubus("network.device", "status")
    local brs, members = M.bridges(dev, segments_of(ctx))
    if #brs == 0 then return nil, "no bridge" end
    local out, meta = {}, { bridges = brs, dsa = false, wired_ports = 0, wifi = {} }
    for _, b in ipairs(brs) do
      local m, src = read(b, members[b])
      meta.src = meta.src or src
      for mac, port in pairs(m) do out[mac] = port end
      for _, p in ipairs(members[b] or {}) do
        local d = type(dev) == "table" and dev[p] or {}
        if d.devtype == "dsa" then meta.dsa = true end
        if M.is_wifi(p, d) then meta.wifi[p] = true else meta.wired_ports = meta.wired_ports + 1 end
      end
    end
    if not meta.src then return nil, "bridge forwarding table unreadable" end
    return out, meta
  end
  return o
end

return M
