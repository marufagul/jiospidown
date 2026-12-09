-- probes/net_ubus: WAN(s), local segments and interface counters on stock OpenWrt, from netifd
-- (`ubus call network.interface dump`, `ubus call network.device status`), the firewall zones
-- and DHCP pools in UCI, and /proc/net/dev. Plan section 4 "network", 6.3, 16.4, 16.12.
--
--   detect(ctx) -> score, reason       80 when the interface dump answers, else 0
--   new(ctx) -> net_p
--     net_p:topology() -> {
--       mode = "router" | "ap",          ap: no WAN-zone uplink (access point, bridge, mesh node)
--       why = nil | "wan_down" | "via_lan" | "no_wan",
--       wan = <wan> | nil,               the primary WAN (a copy of wans[1]); nil in AP mode
--       wans = { <wan>, ... },           every WAN-role interface, ranked by route metric
--       uplink = <wan> | nil,            AP mode: the LAN interface holding the default route
--       segments = { <segment>, ... } }  local networks, main LAN first
--     <wan> = { id, ifname, l3_ifname, phys_ifname, proto, kind, vlan, up, since, ip4, mask4, ip6,
--               prefix6, gateway, gateway6, peer, dns = {}, metric, zone, id6, primary }
--       id = netifd name ("wan"), ifname = l3_ifname = device holding the address ("pppoe-wan"),
--       phys_ifname = lowest device below it ("wan" under PPPoE, "eth1" under "eth1.100"),
--       kind = "pppoe" | "dhcp" | "static" | "vlan" | "mobile" | "usb" | "wifi" | "tunnel" | "dhcpv6" | <proto>
--       vlan = VLAN id when the WAN rides on a tagged device, id6 = the merged IPv6 sibling ("wan6")
--     <segment> = { id, ifname, role, zone, up, ip4, mask4, cidr4, ip6, prefixes6 = {}, dhcp, bridge, members }
--       role = "lan" | "guest" | "vpn" | <zone name>; dhcp = true/false when UCI says, nil when unknown
--     net_p:counters() -> { [ifname] = { rx_bytes, tx_bytes, rx_packets, tx_packets } }   /proc/net/dev
--     net_p:ping(host) -> ms | nil   (net_proc.ping)
--     topology() is cached for TTL seconds (jiospidownd asks every cycle); read_topology() always reads
--   pure (tests): build(dump, devstatus, fw_secs, dhcp_secs, sta_ifnames, now) -> topology
--     classify(iface, byname, dev, sta) -> kind, vlan;  phys(iface, byname, dev) -> phys_ifname, vlan
--     rank(ifaces) -> default-route holders, best first;  parse_netdev(text) -> counters
local sys = require "jiospidown.sys"
local U = require "jiospidown.probes.putil"

local M = { DOMAIN = "net", SRC = "ubus", TTL = 5 }

local MOBILE = { qmi = true, mbim = true, ncm = true, modemmanager = true, ["3g"] = true, wwan = true, directip = true, hnet = false }
local TUNNEL = { wireguard = true, dslite = true, ["6in4"] = true, ["6rd"] = true, ["6to4"] = true, map = true, gre = true,
                 gretap = true, grev6 = true, grev6tap = true, ipip = true, vti = true, vti6 = true, xfrm = true, openvpn = true,
                 l2tp = true, pptp = true, vxlan = true, vxlan6 = true, sstp = true, ["464xlat"] = true, relay = false }
local PPP = { pppoe = true, pppoa = true, ppp = true }

------------------------------------------------------------------ helpers
local function first_addr(l) return type(l) == "table" and type(l[1]) == "table" and l[1] or nil end

-- default routes of an interface: has4, has6, lowest metric (nil if none)
local function defaults(i)
  local has4, has6, metric = false, false, nil
  for _, r in ipairs(type(i.route) == "table" and i.route or {}) do
    if tonumber(r.mask) == 0 and (r.target == "0.0.0.0" or r.target == "::") then
      if r.target == "::" then has6 = true else has4 = true end
      local m = tonumber(r.metric) or tonumber(i.metric) or 0
      if not metric or m < metric then metric = m end
    end
  end
  return has4, has6, metric
end
M.defaults = defaults

-- the parent of a dynamic child interface (qmi/mbim/ncm create "wwan_4" / "wwan_6")
local function parent_of(i, byname)
  if not i.dynamic then return nil end
  local base = (i.interface or ""):match("^(.+)_[46]$")
  return base and byname[base] or nil
end

-- device below an interface: resolves "@alias", VLAN devices and qmi's "/dev/cdc-wdm0"
function M.phys(i, byname, dev)
  dev = dev or {}
  local d = i.device
  if type(d) == "string" and d:sub(1, 1) == "@" then
    local a = byname[d:sub(2)]
    d = a and (a.device or a.l3_device) or nil
    if type(d) == "string" and d:sub(1, 1) == "@" then d = nil end
  end
  if type(d) ~= "string" or d:sub(1, 1) == "/" or d == "" then d = i.l3_device end
  if type(d) ~= "string" then return nil, nil end
  local vlan
  for _ = 1, 3 do
    local st = dev[d] or {}
    local t = tostring(st.type or "")
    local parent, vid = d:match("^(.+)%.(%d+)$")
    if t == "8021q" or t == "8021ad" or t == "VLAN" or st.devtype == "vlan" or parent then
      vlan = vlan or tonumber(st.vid) or tonumber(vid)
      d = st.parent or parent or d
      if not (st.parent or parent) then break end
    else break end
  end
  return d, vlan
end

function M.classify(i, byname, dev, sta)
  dev = dev or {}
  local p = parent_of(i, byname or {})
  local proto = tostring((p and p.proto) or i.proto or "")
  local l3 = tostring(i.l3_device or i.device or "")
  local phys, vlan = M.phys(i, byname or {}, dev)
  local devtype = (dev[l3] or {}).devtype
  if PPP[proto] then return "pppoe", vlan end
  if MOBILE[proto] then return "mobile", vlan end
  if TUNNEL[proto] then return "tunnel", vlan end
  if l3:match("^wwan%d") or devtype == "wwan" then return "mobile", vlan end
  if l3:match("^usb%d") or l3:match("^rndis%d") then return "usb", vlan end
  if devtype == "wlan" or l3:match("^phy%d+%-sta%d+$") or (sta and sta[l3]) then return "wifi", vlan end
  if vlan and (proto == "dhcp" or proto == "static") then return "vlan", vlan end
  if proto == "dhcp" or proto == "static" or proto == "dhcpv6" then return proto, vlan end
  return proto ~= "" and proto or "unknown", vlan
end

-- interfaces holding a default route, best first (metric, then IPv4 before IPv6-only, then name)
function M.rank(ifs)
  local c = {}
  for _, i in ipairs(ifs or {}) do
    if i.up and i.l3_device ~= "lo" then
      local h4, h6, m = defaults(i)
      if h4 or h6 then c[#c + 1] = { i = i, h4 = h4, h6 = h6, m = m } end
    end
  end
  table.sort(c, function(a, b)
    if a.m ~= b.m then return a.m < b.m end
    if a.h4 ~= b.h4 then return a.h4 end
    return tostring(a.i.interface) < tostring(b.i.interface)
  end)
  return c
end

-- firewall: network name -> zone name; set of zones that masquerade (WAN-like)
local function zones(fw)
  local of, wanz = {}, {}
  for _, z in ipairs(U.all(fw, "zone")) do
    local name = z.o.name
    if name then
      for _, n in ipairs(U.list(z.o.network)) do of[n] = name end
      if z.o.masq == "1" or name == "wan" then wanz[name] = true end
    end
  end
  return of, wanz
end

-- DHCP pool per logical interface: true (serving), false (ignore / disabled), absent = unknown
local function pools(dhcp)
  local p = {}
  for _, s in ipairs(U.all(dhcp, "dhcp")) do
    local ifn = s.o.interface or s.name
    if ifn then p[ifn] = not (s.o.ignore == "1" or s.o.dhcpv4 == "disabled") end
  end
  return p
end

local function v6info(i)
  local a = first_addr(i["ipv6-address"])
  local pf = first_addr(i["ipv6-prefix"])
  local gw6
  for _, r in ipairs(type(i.route) == "table" and i.route or {}) do
    if r.target == "::" and tonumber(r.mask) == 0 then gw6 = r.nexthop end
  end
  return a and a.address, pf and pf.address and (pf.address .. "/" .. tostring(pf.mask)) or nil, gw6
end

local function wan_entry(i, byname, dev, sta, zone_of, now)
  local a = first_addr(i["ipv4-address"])
  local gw
  for _, r in ipairs(type(i.route) == "table" and i.route or {}) do
    if r.target == "0.0.0.0" and tonumber(r.mask) == 0 then gw = r.nexthop; break end
  end
  local kind, vlan = M.classify(i, byname, dev, sta)
  local phys = M.phys(i, byname, dev)
  local ip6, prefix6, gw6 = v6info(i)
  local p = parent_of(i, byname)
  local dns = {}
  for _, d in ipairs(type(i["dns-server"]) == "table" and i["dns-server"] or {}) do dns[#dns + 1] = d end
  local _, _, metric = defaults(i)
  return {
    id = i.interface, ifname = i.l3_device or i.device, l3_ifname = i.l3_device, phys_ifname = phys,
    proto = (p and p.proto) or i.proto, kind = kind, vlan = vlan, up = i.up == true,
    since = (i.up and tonumber(i.uptime)) and (now - tonumber(i.uptime)) or nil,
    ip4 = a and a.address, mask4 = a and tonumber(a.mask), ip6 = ip6, prefix6 = prefix6,
    gateway = gw, gateway6 = gw6, peer = a and a.ptpaddress or nil, dns = dns, metric = metric,
    zone = zone_of[i.interface] or (p and zone_of[p.interface]) or nil,
  }
end

-- fold an IPv6 sibling ("wan6", same l3 device or "@wan") into a WAN entry
local function merge6(w, i)
  local ip6, prefix6, gw6 = v6info(i)
  w.ip6 = w.ip6 or ip6; w.prefix6 = w.prefix6 or prefix6; w.gateway6 = w.gateway6 or gw6
  w.id6 = w.id6 or i.interface
  for _, d in ipairs(type(i["dns-server"]) == "table" and i["dns-server"] or {}) do
    local seen = false
    for _, x in ipairs(w.dns) do if x == d then seen = true end end
    if not seen then w.dns[#w.dns + 1] = d end
  end
end

local function segment(i, zone_of, pool, dev)
  local a = first_addr(i["ipv4-address"])
  local pf6 = {}
  for _, p in ipairs(type(i["ipv6-prefix-assignment"]) == "table" and i["ipv6-prefix-assignment"] or {}) do
    if p.address then pf6[#pf6 + 1] = p.address .. "/" .. tostring(p.mask) end
  end
  local la
  local pa = first_addr(i["ipv6-prefix-assignment"])
  if pa and type(pa["local-address"]) == "table" then la = pa["local-address"].address end
  local zone = zone_of[i.interface]
  local id = i.interface
  local role
  if TUNNEL[i.proto or ""] then role = "vpn"
  elseif zone == "lan" or (not zone and id == "lan") then role = "lan"
  elseif (zone or id):lower():find("guest", 1, true) then role = "guest"
  else role = zone or id end
  local l3 = i.l3_device or i.device
  local st = dev[l3] or {}
  local members
  if type(st["bridge-members"]) == "table" then members = {}; for _, m in ipairs(st["bridge-members"]) do members[#members + 1] = m end end
  return {
    id = id, ifname = l3, role = role, zone = zone, up = i.up == true,
    ip4 = a and a.address, mask4 = a and tonumber(a.mask), cidr4 = a and U.cidr4(a.address, a.mask) or nil,
    ip6 = la, prefixes6 = pf6, dhcp = pool[id],
    bridge = st.type == "bridge" or (type(l3) == "string" and l3:match("^br%-") ~= nil) or nil, members = members,
  }
end

------------------------------------------------------------------ the topology
-- dump: `network.interface dump` (table with .interface); dev: `network.device status`;
-- fw, dhcp: parsed `uci show firewall/dhcp`; sta: set of Wi-Fi client ifnames; now: Unix time
function M.build(dump, dev, fw, dhcp, sta, now)
  local ifs = type(dump) == "table" and (dump.interface or dump) or {}
  dev = type(dev) == "table" and dev or {}
  now = now or 0
  local byname = {}
  for _, i in ipairs(ifs) do if i.interface then byname[i.interface] = i end end
  local zone_of, wanz = zones(fw)
  local pool = pools(dhcp)
  local have_fw = next(zone_of) ~= nil

  -- is this default-route holder really a WAN, or the LAN bridge of an access point?
  local function lan_side(i)
    local p = parent_of(i, byname)
    local z = zone_of[i.interface] or (p and zone_of[p.interface])
    if have_fw and z then return not wanz[z] end
    local l3 = i.l3_device or ""
    local bridge = (dev[l3] or {}).type == "bridge" or l3:match("^br%-") ~= nil
    return bridge and pool[i.interface] ~= true
  end

  local t = { mode = "router", wans = {}, segments = {} }
  local used = {}       -- interface name -> true once it belongs to a WAN
  local byl3 = {}       -- l3 device -> WAN entry (to merge IPv6 siblings)
  local uplink
  for _, c in ipairs(M.rank(ifs)) do
    local i = c.i
    if lan_side(i) then
      uplink = uplink or i
    else
      local l3 = i.l3_device or i.device
      local w = byl3[l3]
      if w then merge6(w, i)
      else
        w = wan_entry(i, byname, dev, sta, zone_of, now)
        t.wans[#t.wans + 1] = w; byl3[l3] = w
      end
      used[i.interface] = true
    end
  end
  if #t.wans == 0 then
    -- a WAN-zone (or "wan"-named) interface that is down: a router whose uplink is down
    local down
    for _, i in ipairs(ifs) do
      local z = zone_of[i.interface]
      if not down and i.interface ~= "loopback" and i.proto ~= "dhcpv6" and type(i.device) == "string" and i.device:sub(1, 1) ~= "@"
         and ((z and wanz[z]) or (not have_fw and i.interface == "wan")) then down = i end
    end
    if down then
      local w = wan_entry(down, byname, dev, sta, zone_of, now)
      w.up = false; w.since = nil
      t.wans[1] = w; used[down.interface] = true; byl3[down.l3_device or down.device or ""] = w
      t.why = "wan_down"
    else
      t.mode = "ap"
      t.why = uplink and "via_lan" or "no_wan"
      if uplink then t.uplink = wan_entry(uplink, byname, dev, sta, zone_of, now); used[uplink.interface] = false end
    end
  end
  -- IPv6 siblings without a default route of their own, and aliases ("@wan")
  for _, i in ipairs(ifs) do
    if not used[i.interface] and i.up then
      local l3 = i.l3_device or i.device
      local alias = type(i.device) == "string" and i.device:sub(1, 1) == "@" and byname[i.device:sub(2)]
      local w = byl3[l3] or (alias and byl3[alias.l3_device or ""])
      if w and (i.proto == "dhcpv6" or alias or (zone_of[i.interface] and wanz[zone_of[i.interface]])) then
        merge6(w, i); used[i.interface] = true
      end
    end
  end

  for n, w in ipairs(t.wans) do w.primary = n == 1 end
  -- a copy, not the same table: luci.jsonc writes a table met twice as null
  if t.wans[1] then
    local w = U.copy(t.wans[1]); w.dns = U.copy(w.dns); t.wan = w
  end

  for _, i in ipairs(ifs) do
    if not used[i.interface] and i.interface ~= "loopback" and i.l3_device ~= "lo" and not parent_of(i, byname) then
      local s = segment(i, zone_of, pool, dev)
      if s.ip4 or #s.prefixes6 > 0 then t.segments[#t.segments + 1] = s end
    end
  end
  local rank = { lan = 1, guest = 2, vpn = 4 }
  table.sort(t.segments, function(a, b)
    if (a.id == "lan") ~= (b.id == "lan") then return a.id == "lan" end
    local ra, rb = rank[a.role] or 3, rank[b.role] or 3
    if ra ~= rb then return ra < rb end
    return tostring(a.id) < tostring(b.id)
  end)
  return t
end

------------------------------------------------------------------ counters
function M.parse_netdev(text)
  local t = {}
  for line in (text or ""):gmatch("[^\n]+") do
    local ifn, rest = line:match("^%s*([%w%._%-@]+):%s*(.*)$")
    if ifn then
      local f = {}
      for n in rest:gmatch("%d+") do f[#f + 1] = tonumber(n) end
      if #f >= 10 then t[ifn] = { rx_bytes = f[1], rx_packets = f[2], tx_bytes = f[9], tx_packets = f[10] } end
    end
  end
  return t
end

------------------------------------------------------------------ probe
function M.detect()
  local d = sys.ubus("network.interface", "dump")
  if type(d) == "table" and type(d.interface) == "table" then return 80, "netifd interface dump" end
  return 0, "no netifd on ubus"
end

-- Wi-Fi client (sta) interfaces from `network.wireless status`, as a set
function M.sta_ifnames(w)
  local s = {}
  for _, r in pairs(type(w) == "table" and w or {}) do
    for _, i in ipairs(type(r) == "table" and type(r.interfaces) == "table" and r.interfaces or {}) do
      local c = type(i.config) == "table" and i.config or {}
      if i.ifname and c.mode == "sta" then s[i.ifname] = true end
    end
  end
  return s
end

function M.new()
  local o = {}
  -- jiospidownd asks every cycle; netifd state is re-read at most every TTL seconds
  local cache, at
  function o:topology()
    local now = sys.time()
    if cache and at and now - at >= 0 and now - at < M.TTL then return cache end
    local t, err = self:read_topology()
    if t then cache, at = t, now end
    return t, err
  end
  function o:read_topology()
    local dump = sys.ubus("network.interface", "dump")
    if type(dump) ~= "table" then return nil, "network.interface dump failed" end
    local dev = sys.ubus("network.device", "status")
    local fw = U.uci(sys.uci_show("firewall"))
    local dhcp = U.uci(sys.uci_show("dhcp"))
    -- the wireless status is only needed to recognise a Wi-Fi client uplink
    local sta
    for _, c in ipairs(M.rank(dump.interface)) do
      local l3 = c.i.l3_device or ""
      local dt = type(dev) == "table" and dev[l3] and dev[l3].devtype
      if (c.i.proto == "dhcp" or c.i.proto == "static") and dt ~= "ethernet" and dt ~= "dsa" and dt ~= "vlan" and dt ~= "bridge" then
        sta = M.sta_ifnames(sys.ubus("network.wireless", "status")); break
      end
    end
    return M.build(dump, dev, fw, dhcp, sta, sys.time())
  end
  function o:counters()
    local d = sys.readf("/proc/net/dev")
    if not d then return nil, "no /proc/net/dev" end
    return M.parse_netdev(d)
  end
  -- round-trip time in ms (same as net_proc: busybox ping)
  function o:ping(host) return require("jiospidown.probes.net_proc").ping(host) end
  return o
end

return M
