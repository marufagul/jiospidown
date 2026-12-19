-- normalize: probe output and analytics state -> the schema v2 state document (plan section 5,
-- docs/schema.md, docs/schema/state.v2.schema.json). The only place that knows the v2 layout on
-- the router side; v1.lua turns a v2 document back into v1 for `api.lua?op=state&v=1`.
--
-- Rules (plan 5.1): units in the field names; unknown is nil (absent), never 0 or ""; MACs
-- lower-case; bands "2.4" / "5" / "6"; direction from the device's point of view.
--
-- Public:
--   SCHEMA = 2
--   build(L, x) -> state table
--     L  jiospidownd's shared state (cfg, P, rsys, rad, isp_peer, lat, live, names, blocked, mac2ip,
--        ip2name, caps, board, VENDOR, vcall, v6nb, v6map)
--     x  this cycle: t, interval_s, up_s, cpu_pct, sample, down_bps, up_bps, devs, offline, apps,
--        retryhist, sync_state, topo (net_p:topology()), dns_status, stations, ports (hosts_p:ports()
--        mac -> port), portmeta, port_rates (port -> { down, up } bit/s, ports with one MAC)
--     L.storage: storage_p:candidates() (data dir tier when the config does not set one)
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local H = require "jiospidown.analytics.history"
local Days = require "jiospidown.analytics.days"
local US = require "jiospidown.analytics.using"
local AB = require "jiospidown.analytics.adblock"
local DNS = require "jiospidown.analytics.dnsstate"
local ST = require "jiospidown.store"
local floor = math.floor

local M = { SCHEMA = 2 }

local function bandstr(b) return b == 5 and "5" or b == 2.4 and "2.4" or b and tostring(b) or nil end
local function bps(mbit) return mbit and floor(mbit * 1e6 + 0.5) or nil end
local function kb2b(kb) return (kb and kb > 0) and kb * 1024 or nil end
local function nz(s) return (s ~= nil and s ~= "") and s or nil end
local function truthy(v) return v == true or v == "1" or v == 1 or v == "true" or v == "yes" or v == "on" end
M.truthy = truthy

-- storage probe kind -> schema tier
local TIER = { ram = "ram", flash_nand = "flash", flash_nor = "flash", emmc = "flash", extroot = "flash", vendor = "flash",
               usb = "usb", usb_fat = "usb" }
-- the tier of the storage a path is on: the candidate mount with the longest matching prefix
-- (the overlay's upper directory for paths in the root file system)
local function tier_of(cands, path)
  local best, over
  for _, c in ipairs(cands or {}) do
    local p = c.path or ""
    if p == "/overlay" then over = c end
    if (path == p or path:sub(1, #p + 1) == p .. "/" or p == "/") and (not best or #p > #best.path) then best = c end
  end
  best = best or over
  return best and (TIER[best.kind] or "other") or nil
end

local function mdns(md)
  if not md then return nil end
  return { name = md.n, model = md.m, maker = md.mf, services = md.s }
end

-- IPv6 addresses of a device (IPv4 key) from /etc/hosts names and the last neighbour scan
local function ip6_of(L, ip4)
  if not ip4 then return nil end
  local l = {}
  for a, v4 in pairs(L.v6nb or {}) do if v4 == ip4 then l[#l + 1] = a end end
  table.sort(l)
  return #l > 0 and l or nil
end

-- [[app, bytes]] biggest first, at most n (Days app -> bytes maps)
local function topbytes(m, n)
  if type(m) ~= "table" then return nil end
  local l = {}
  for k, v in pairs(m) do l[#l + 1] = { k, floor(v) } end
  table.sort(l, function(a, b) if a[2] ~= b[2] then return a[2] > b[2] end; return a[1] < b[1] end)
  while #l > n do table.remove(l) end
  return #l > 0 and l or nil
end
M.topbytes = topbytes
local function flow_bytes_ok(L) return L.caps and L.caps.flow_bytes and L.caps.flow_bytes.ok end
local function dev_app_bytes(L, mac)
  if not flow_bytes_ok(L) then return nil end
  local dd = Days.DAY.dev and Days.DAY.dev[mac]
  return dd and topbytes(dd.ab, 10) or nil
end

local function using_of(u)
  return { apps = u.apps, sites = u.sites, ips = u.ips, p2p = u.p2p,
           cast = u.cast and { from = u.cast.from, kind = u.cast.kind } or nil,
           castto = u.castto and { to = u.castto.to, kind = u.castto.kind } or nil }
end

local function wifi_device(L, d, perdom)
  return {
    mac = d.mac, ip4 = d.ip, ip6 = ip6_of(L, d.ip), host = d.host, name = d.name, vendor = L.oui and L.oui(d.mac) or nil,
    dtype = L.devtypes and L.devtypes[d.mac] or nil, segment = "lan",
    first_seen = d.first, blocked = d.blocked,
    link = { type = "wifi", radio = d.radio, ifname = d.ifname, ssid = nz(d.ssid), band = bandstr(d.band), channel = d.channel,
             signal_dbm = d.sig, tx_rate_bps = d.ltx_bps or bps(d.link_tx), rx_rate_bps = d.lrx_bps or bps(d.link_rx),
             retry_pct = d.retry, inactive_ms = d.inactive, connected_s = d.conn, standard = d.standard,
             nss = d.nss, airtime_pct = d.airtime_pct },
    down_bps = d.down, up_bps = d.up, rate_src = "station",
    spark_down_mbps = d.spark, act = d.act, sig_hist = d.sigh,
    dns = { domains = perdom and d.doms or nil, apps = d.apps, blocked_today = d.blk },
    flows = d.flows, using = using_of(d.using), mdns = mdns(d.md), app_bytes = dev_app_bytes(L, d.mac),
  }
end

-- the bridge port a MAC sits behind, when it is a wired port (hosts_fdb); nil otherwise
local function wired_port(L, x, mac)
  local port = x.ports and x.ports[mac]
  if not port then return nil end
  local meta = x.portmeta or {}
  if meta.wifi and meta.wifi[port] then return nil end
  for _, i in ipairs(L.cfg.wifi or {}) do if i == port then return nil end end
  for _, r in ipairs(L.rad or {}) do for _, b in ipairs(r.bss or {}) do if b.ifname == port then return nil end end end
  if require("jiospidown.probes.hosts_fdb").is_wifi(port) then return nil end
  return port
end

-- LAN hosts that are not Wi-Fi stations of this router: from the neighbour table. With a bridge
-- forwarding table (hosts_fdb) a host behind a wired port is "wired", with that port's rate when
-- it is alone on the port. Without one, the type is "unknown" (wired, or behind another access
-- point), and anything seen on our Wi-Fi in the last 24 h is left out (an ARP entry outlives a
-- Wi-Fi device that just left).
local function other_devices(L, x, perdom, MD)
  local out, macs, ports = {}, {}, {}
  local st = x.stations or {}
  for mac in pairs(L.mac2ip or {}) do
    if not st[mac] then
      ports[mac] = wired_port(L, x, mac)
      local alive = ports[mac] or not (L.arp_state and L.arp_state[mac] == "incomplete")
      if alive and (ports[mac] or not (L.P.seen and L.P.seen[mac])) then macs[#macs + 1] = mac end
    end
  end
  table.sort(macs)
  local ct, dns = US.ct, DNS.dns
  for _, mac in ipairs(macs) do
    local ip = L.mac2ip[mac]
    local hn = ip and L.ip2name[ip]
    if hn then for _, pat in ipairs(L.cfg.quirks.hostname_ignore or {}) do if hn:match(pat) then hn = nil; break end end end
    local cu = ip and ct.using[ip] or {}
    local ua = {}
    for _, a in ipairs(cu.apps or {}) do ua[#ua + 1] = { a[1], a[2], floor(x.t), 0 } end
    local dq = ip and dns.byip[ip]
    local doms, apps = {}, {}
    if dq then
      for k, v in pairs(dq) do
        if k:sub(1, 1) == "@" then apps[#apps + 1] = { k:sub(2), floor(v + 0.5) } else doms[#doms + 1] = { k, floor(v + 0.5) } end
      end
      table.sort(doms, function(a, b) return a[2] > b[2] end); while #doms > 10 do table.remove(doms) end
      table.sort(apps, function(a, b) return a[2] > b[2] end)
    end
    local dd = Days.DAY.dev and Days.DAY.dev[mac]
    local d = {
      mac = mac, ip4 = ip, ip6 = ip6_of(L, ip), host = hn, name = L.names[mac], vendor = L.oui and L.oui(mac) or nil,
      dtype = L.devtypes and L.devtypes[mac] or nil, segment = "lan", blocked = L.blocked[mac] or false,
      link = { type = "unknown" }, rate_src = nil,
      dns = { domains = perdom and doms or nil, apps = apps, blocked_today = dd and dd.blk or 0 },
      flows = ip and ct.byip[ip] or {}, using = { apps = ua, sites = cu.sites or {}, ips = cu.ips or 0, p2p = cu.p2p },
      mdns = mdns(MD.info(ip)),
    }
    local port = ports[mac]
    if port then
      local sp = x.port_speeds and x.port_speeds[port]
      if sp == nil then sp = tonumber((sys.readf("/sys/class/net/" .. port .. "/speed") or ""):match("%-?%d+")) end
      d.link = { type = "wired", port = port, speed_mbps = (type(sp) == "number" and sp > 0) and sp or nil }
      local r = x.port_rates and x.port_rates[port]
      if r then d.down_bps, d.up_bps, d.rate_src = floor(r.down), floor(r.up), "port" end
    end
    -- no port of its own: conntrack byte deltas when they are usable, else nlbwmon (plan 8.1)
    if not d.rate_src then
      local r = ip and flow_bytes_ok(L) and L.flowrate and L.flowrate[ip]
      if r then d.down_bps, d.up_bps, d.rate_src = floor(r.down), floor(r.up), "flows"
      else
        r = L.nlbwrate and L.nlbwrate[mac]
        if r then d.down_bps, d.up_bps, d.rate_src = floor(r.down), floor(r.up), "nlbwmon" end
      end
    end
    d.app_bytes = dev_app_bytes(L, mac)
    out[#out + 1] = d
  end
  return out
end

-- lan.segments: the plan's fields only (net_ubus adds zone, dhcp, bridge, members ...);
-- roles outside the schema's list become "other"
local ROLE = { lan = "lan", guest = "guest", iot = "iot", vpn = "vpn", uplink = "uplink" }
local function segments(topo)
  local out = {}
  for _, g in ipairs(topo and topo.segments or {}) do
    out[#out + 1] = { id = g.id, ifname = g.ifname, role = ROLE[g.role] or "other", ip4 = g.ip4, cidr4 = g.cidr4, prefixes6 = g.prefixes6 or {} }
  end
  return out
end

function M.build(L, x)
  local MD = require "jiospidown.analytics.mdns"
  local cfg, P, rsys, live, ct = L.cfg, L.P, L.rsys, L.live, US.ct
  local t = x.t
  local b = L.board or {}
  local sample = x.sample or {}
  local perdom = truthy(cfg.per_device_domains)

  -- router
  local stor, BASE = rsys.storage or {}, cfg.base
  local data_tier = cfg.data_tier or tier_of(L.storage, BASE)
  local sd, sr = stor[BASE] or {}, stor["/tmp"] or {}
  local router = {
    model = b.model, vendor = b.vendor, soc = b.soc, firmware = L.vcall("firmware") or b.firmware, openwrt = b.openwrt,
    target = b.target, kernel = b.kernel, hostname = b.hostname,
    uptime_s = floor(x.up_s), cpu_pct = U.r1(x.cpu_pct), load1 = sample.load1, temp_c = sample.temp_c,
    mem_total_bytes = sample.mem_total, mem_avail_bytes = sample.mem_avail,
    swap_total_bytes = x.swap and x.swap.total_bytes or nil, swap_used_bytes = x.swap and x.swap.used_bytes or nil,
    conntrack = { count = ct.count, max = (ct.max or 0) > 0 and ct.max or nil,
                  hw = ct.offload and ct.offload.hw or nil, sw = ct.offload and ct.offload.sw or nil },
    cpu_hist = rsys.cpuh, mem_hist = rsys.memh,
    storage = {
      { role = "data", path = BASE, tier = data_tier, total_bytes = sd.total, used_bytes = sd.used, free_bytes = sd.free },
      { role = "run", path = "/tmp", tier = "ram", total_bytes = sr.total, used_bytes = sr.used, free_bytes = sr.free },
    },
    self = { collector_rss_bytes = kb2b(rsys.self_kb), httpd_rss_bytes = kb2b(rsys.httpd_kb),
             data_bytes = rsys.data_kb and rsys.data_kb * 1024 or nil, run_bytes = rsys.tmp_kb and rsys.tmp_kb * 1024 or nil,
             written_today_bytes = sys.written },
  }
  -- storage mode (store.lua) and the day's write budget (plan 9.2, 9.3)
  router.storage[1].mode = ST.state.mode
  if ST.state.fallback then router.storage[1].fallback = true end
  router.self.write_budget_bytes = ST.budget_bytes()

  -- WAN
  local tw = x.topo and x.topo.wan or {}
  local lat = L.lat or {}
  local wan = {
    ifname = cfg.wan, l3_ifname = tw.l3_ifname, phys_ifname = tw.phys_ifname, proto = tw.proto or cfg.wan_proto, up = tw.up, since = tw.since,
    ip4 = tw.ip4, ip6 = tw.ip6, prefix6 = tw.prefix6, peer = L.isp_peer, isp = nz(cfg.isp_name),
    down_bps = floor(x.down_bps), up_bps = floor(x.up_bps), today_rx_bytes = P.today.rx, today_tx_bytes = P.today.tx,
    spark_down_mbps = live.spark, latency_ms = { cloudflare = lat.cf, google = lat.g, isp = lat.isp },
  }
  -- the home country for the data map: config, else the WAN address's geo lookup (geoprobe.lua)
  wan.home_cc = L.home_cc

  -- radios (copies: the probe's list is reused between refreshes)
  local nsta = {}
  for _, d in ipairs(x.devs) do if d.ifname then nsta[d.ifname] = (nsta[d.ifname] or 0) + 1 end end
  local radios = {}
  for _, r in ipairs(L.rad or {}) do
    local bss = {}
    for _, s in ipairs(r.bss or {}) do
      bss[#bss + 1] = { ifname = s.ifname, ssid = s.ssid, bssid = s.bssid, segment = s.segment, hidden = s.hidden, stations = nsta[s.ifname] or 0 }
    end
    radios[#radios + 1] = { id = r.id, phy = r.phy, band = r.band, channel = r.channel, freq_mhz = r.freq_mhz, width_mhz = r.width_mhz,
                            txpower_dbm = r.txpower_dbm, noise_dbm = r.noise_dbm, standard = r.standard, bss = bss }
  end

  -- devices: Wi-Fi stations, then other LAN hosts
  local devices = {}
  for _, d in ipairs(x.devs) do devices[#devices + 1] = wifi_device(L, d, perdom) end
  if L.caps and L.caps.wired_hosts and L.caps.wired_hosts.ok then
    for _, d in ipairs(other_devices(L, x, perdom, MD)) do devices[#devices + 1] = d end
  end
  local offline = {}
  for _, o in ipairs(x.offline) do
    offline[#offline + 1] = { mac = o.mac, last_seen = o.last, name = o.name, vendor = L.oui and L.oui(o.mac) or nil,
                              dtype = L.devtypes and L.devtypes[o.mac] or nil, ip4 = o.ip, blocked = o.blocked, mdns = mdns(o.md) }
  end

  local rh = {}
  for k, v in pairs(x.retryhist) do rh[bandstr(k)] = v end

  local ds = x.dns_status or {}
  local st = AB.st or {}
  local tot = {}
  for k, v in pairs(H.totals(t)) do tot[k] = { rx_bytes = v.rx, tx_bytes = v.tx, wifi_bytes = v.w, span_s = v.span } end
  local ss = x.sync_state or {}

  local vendor = {}
  for _, v in ipairs(L.VENDOR or {}) do
    if v.cap and v.state then local ok, s = pcall(v.state); if ok and s ~= nil then vendor[v.cap] = s end end
  end
  local setup = L.report and { topology = L.report.topology, tier = L.report.tier } or nil

  if tw.kind then wan.kind = tw.kind end
  if tw.gateway then wan.gateway = tw.gateway end
  if x.nat4 then wan.nat4 = x.nat4 end

  -- health items (health.lua: storage, setup, remote access, cloud sync)
  local health = require("jiospidown.health").items({ data_free = sd.free })
  local doc = {
    schema = M.SCHEMA, ts = floor(t), interval_s = x.interval_s,
    caps = L.caps,
    router = router, wan = wan, lan = { segments = segments(x.topo) },
    radios = radios, devices = devices, offline = offline,
    wifi_health = { retry_hist = rh },
    dns = { source = ds.source, logging = ds.logging, all_clients = ds.covers_all_clients,
            today = { queries = P.today.dns, cached = P.today.cached, forwarded = P.today.fwd, failed = P.today.fail, blocked = P.today.blocked },
            apps = x.apps },
    adblock = { on = st.on, managed = st.managed, count = st.count, updated = st.updated, busy = st.busy, msg = st.msg, allow = st.allow,
                blocked_today = AB.ab.today, top = AB.ab.top, link = st.link },
    feed = ct.feed,
    history = { h1 = P.h1, d1 = P.d1, w1 = P.w1, m1 = P.m1, totals = tot },
    days = Days.list(), events = P.events,
    sync = { on = ss.on, queued = ss.queued, last_ok = ss.last_ok, err = ss.err },
    setup = setup, health = health, vendor = vendor,
  }
  -- per-app bytes today, measured from connection byte deltas; only while caps.flow_bytes.ok
  -- (otherwise app figures are the estimated ones: lookups and open connections)
  if flow_bytes_ok(L) then doc.app_bytes = topbytes(Days.DAY.ab, 20) or {} end
  -- Settings switches as in effect (the UI's switch state; api.lua op=features changes them)
  doc.features = { per_device_domains = perdom }
  if x.jio then doc.jio = x.jio end
  -- every WAN, when there is more than one (net_ubus); wan is the primary one
  local tws = x.topo and x.topo.wans
  if type(tws) == "table" and #tws > 1 then
    local l = {}
    for _, w in ipairs(tws) do
      l[#l + 1] = { id = w.id, ifname = w.ifname, l3_ifname = w.l3_ifname, phys_ifname = w.phys_ifname, proto = w.proto, kind = w.kind,
                    up = w.up, since = w.since, ip4 = w.ip4, ip6 = w.ip6, prefix6 = w.prefix6, gateway = w.gateway, peer = w.peer,
                    metric = w.metric, primary = w.primary }
    end
    doc.wans = l
  end
  return doc
end

return M
