#!/usr/bin/lua
-- jiospidownd: samples Wi-Fi, WAN, DNS and conntrack every 2 s and writes <run_dir>/state.json
-- for the dashboard. Read-only on the system; the only things it writes are its own files
-- under the run dir (RAM) and the data dir (history, names, events). Vendor modules of the
-- active profile may do more (see profiles/ and vendor/, e.g. an SSH guard).
--
-- This file is the main loop only: configuration, start-up, one cycle (step), clean stop.
-- The work lives in lib/jiospidown/: doctor.lua (with caps.lua) picks the probes and says what
-- this router can report, probes/ read the system, analytics/ keep the state, normalize.lua
-- builds the schema v2 document, sync/queue.lua buffers cloud rows. docs/dev-notes.md has the map.
-- Every system access goes through lib/jiospidown/sys.lua; every router-specific value comes
-- from lib/jiospidown/config.lua (environment, UCI, jiospidown.conf, profile, auto-detection).
--   lua jiospidownd.lua                      run (start.sh starts it in the background)
--   JIOSPIDOWN_ONESHOT=1 lua jiospidownd.lua    two samples, print the state document (schema v2), exit
--   JIOSPIDOWN_REPLAY=<fixture dir>          answer reads and commands from a recorded fixture
--   JIOSPIDOWN_TICKS=<n>                     run n cycles, then stop cleanly (tests)
do  -- find lib/jiospidown next to this file
  local here = (arg and arg[0] or ""):match("^(.*)/[^/]*$") or "."
  package.path = here .. "/lib/?.lua;" .. package.path
end
local sys = require "jiospidown.sys"
local json = sys.json
local cfg
do
  local base = sys.getenv("JIOSPIDOWN_BASE")
  local run = sys.getenv("JIOSPIDOWN_RUN")
  if not base then base = (arg and arg[0] or ""):match("^(.*)/[^/]*$") or "." end
  base = base:gsub("/+$", "")
  sys.setup({ own = { BASE = base, RUN = run } })
  cfg = require("jiospidown.config").load({ base = base })
  if cfg.run_dir ~= run then sys.add_own("RUN", cfg.run_dir) end
  -- storage mode (store.lua): ram mode moves the data dir into the run dir; the USB guard
  -- redirects it to RAM when the stick is missing, before anything creates the directory
  require("jiospidown.store").setup(cfg)
  if cfg.data_dir:sub(1, #base + 1) ~= base .. "/" then sys.add_own("DATA", cfg.data_dir) end
  if cfg.snapshot_dir and cfg.snapshot_dir:sub(1, #base + 1) ~= base .. "/" then sys.add_own("SNAP", cfg.snapshot_dir) end
  local lm = cfg.low_mem
  if lm == nil then lm = cfg.low_memory end
  local low_mem = lm == true or lm == "1" or lm == "true" or lm == "yes" or lm == "on"
  collectgarbage("setpause", low_mem and 110 or 125)
  if not low_mem then collectgarbage("setstepmul", 400) end
end
-- vendor modules, their hooks, the helper-script environment, the doctor (runtime.lua)
local RUNTIME = require("jiospidown.runtime").open(cfg.base, { cfg = cfg })

-- start over in place (same pid: procd and the tarball's pid file keep following it), after setup
local function restart_self() return sys.reexec(arg and arg[-1] or "lua", arg and arg[0] or (cfg.base .. "/jiospidownd.lua")) end

-- Phase 7 (plan 16): settings file versions first (migrate.lua; an install from before setup
-- existed is marked complete there and never sees the wizard). Then, until setup is complete,
-- jiospidownd records nothing: setupd.serve only answers the wizard through the command spool, and
-- starts jiospidownd over once the wizard's last step is done. Never in replay or one-shot mode.
local SETUPD = require "jiospidown.setupd"
local HEALTH = require "jiospidown.health"
local MIGRATED
if not sys.replay and not cfg.oneshot then
  local p = SETUPD.paths(cfg)
  local ok, r = pcall(require("jiospidown.migrate").run, cfg.base, { data_dir = cfg.data_dir, key_file = cfg.key_file, backup_dir = p.backup, web_group = p.web_group, cfg = cfg })
  MIGRATED = ok and r or { status = "failed", why = tostring(r) }
  if MIGRATED.status == "failed" then io.stderr:write("jiospidown: settings migration failed: " .. tostring(MIGRATED.why) .. "\n") end
  for _, n in ipairs(MIGRATED.notes or {}) do io.stderr:write("jiospidown: settings: " .. n .. "\n") end
  if not require("jiospidown.config").setup_complete(cfg) then
    local res = SETUPD.serve({ cfg = cfg, base = cfg.base, run = cfg.run_dir, ticks = cfg.ticks, doctor = function()
      local okd, rep, pr = pcall(RUNTIME.doctor, RUNTIME)
      if okd then return rep, pr end
      io.stderr:write("jiospidown: doctor: " .. tostring(rep) .. "\n")
    end })
    if res == "restart" then restart_self() end
    return
  end
end

local BASE    = cfg.base
local DATA    = cfg.data_dir
local RUN     = cfg.run_dir
local WAN     = cfg.wan or "wan"
local LAN4    = cfg.lan4 or "^192%.168%."
local ONESHOT = cfg.oneshot
local TICK    = cfg.tick_active   -- seconds per cycle while someone has the dashboard open
local IDLE    = cfg.tick_idle     -- seconds per cycle when nobody is looking (history, DNS and logs keep going)
local VIEWF   = RUN .. "/viewer"  -- api.lua touches this on every dashboard poll
local RTVIEWF = RUN .. "/rtview"  -- api.lua op=rt touches this for 1s live metrics sampling (tmpfs only)
-- vendor modules of the profile (hooks: init, tick, reboots, crash_where, disconnect_mac)
local VENDOR, vcall = RUNTIME.vendor, RUNTIME.vcall
local CONFIG = require "jiospidown.config"
-- the environment the helper scripts (adblock.sh, turso-send.sh) need when paths are not the defaults
local SCRIPTENV = RUNTIME.scriptenv

local now, readf, writef, loadjson, sleep = sys.now, sys.readf, sys.writef, sys.loadjson, sys.sleep
local function viewing() local st = sys.stat(VIEWF); return st ~= nil and sys.time() - st.mtime < 30 end
local function rt_viewing() local st = sys.stat(RTVIEWF); return st ~= nil and sys.time() - st.mtime < 15 end

sys.exec("mkdir -p " .. RUN .. " " .. DATA)
if not sys.replay and not ONESHOT then writef(RUN .. "/config.json", json.stringify(require("jiospidown.config").public(cfg))) end

---------------------------------------------------------------- modules
local U    = require "jiospidown.util"
local Q    = require "jiospidown.sync.queue"
local E    = require "jiospidown.analytics.events"
local H    = require "jiospidown.analytics.history"
local Days = require "jiospidown.analytics.days"
local DNS  = require "jiospidown.analytics.dnsstate"
local US   = require "jiospidown.analytics.using"
local I    = require "jiospidown.analytics.insights"
local GP   = require "jiospidown.analytics.geoprobe"
local G    = require "jiospidown.analytics.geo"
local MD   = require "jiospidown.analytics.mdns"
local BX   = require "jiospidown.analytics.blackbox"
local RB   = require "jiospidown.analytics.reboots"
local DV   = require "jiospidown.analytics.devices"
local AB   = require "jiospidown.analytics.adblock"
local RT   = require "jiospidown.analytics.router"
local N    = require "jiospidown.normalize"
local DOC  = require "jiospidown.doctor"
local CAPS = require "jiospidown.caps"
local ST   = require "jiospidown.store"
local COV  = require "jiospidown.analytics.coverage"
local TEL  = require "jiospidown.probes.telemetry"
local OUI  = require "jiospidown.analytics.oui"
local DNSG = require "jiospidown.analytics.dnsguard"
local LAT  = require "jiospidown.analytics.latency"
local RTOOLS = require "jiospidown.routertools"
local NETT = require "jiospidown.nettools"
local full6 = U.full6
local dns, ct = DNS.dns, US.ct

-- State shared by the modules. Fields that are replaced (not just changed) during a run live
-- here, so every module sees the current table: names/blocked (reload), the address maps
-- (every cycle), rad, prev, tickn.
local L = { cfg = cfg, SCRIPTENV = SCRIPTENV, vcall = vcall, VENDOR = VENDOR, perdom = N.truthy(cfg.per_device_domains) }

-- the doctor picks one probe per domain (plan section 4) and says what this router can report;
-- caps in the state document is its report reduced (caps.lua). Written to <run>/doctor.json
-- for the web server and `jiospidown doctor` (not in one-shot mode, not in replay: like config.json). Re-checked every 5 minutes;
-- the probes chosen at start stay (a different choice needs a restart).
local PR
local function run_doctor()
  local ok, rep, probes = pcall(RUNTIME.doctor, RUNTIME, { coverage = COV.state() })
  if not ok then io.stderr:write("jiospidown: doctor: " .. tostring(rep) .. "\n"); return end
  L.report, L.caps = rep, CAPS.reduce(rep)
  ST.state.tier = rep.tier
  if not PR then PR = probes; L.probes = probes end
  L.board = L.probes.system:board()
  -- storage candidates (probes/storage.lua): what kind of storage the data dir is on
  if L.probes.storage then local ok2, c = pcall(L.probes.storage.candidates, L.probes.storage); L.storage = ok2 and c or nil end
  if not sys.replay and not ONESHOT then
    writef(RUN .. "/doctor.json", json.stringify(rep))
    -- banner items: what changed since setup (setupd.health against the report saved at setup)
    local okh, h = pcall(SETUPD.health, rep, loadjson(SETUPD.paths(cfg).baseline, nil), { migrate = MIGRATED, setup_state = cfg.setup_state })
    HEALTH.register("setup", function() return okh and h or {} end)
  end
end
run_doctor()
local SP, NP, WIFI, HN, FW = PR.system, PR.net, PR.wifi, PR.hosts, PR.fw
local FP = PR.flows
local TL = TEL.new({ cfg = cfg, probes = PR })
local lastdoc, last_rt, last_dg, last_pc = now(), 0, 0, 0
local oui_cache, oui_n, oui_ready = {}, 0, false
L.oui = function(mac)
  if not oui_ready or not mac then return nil end
  local v = oui_cache[mac]
  if v ~= nil then return v ~= false and v or nil end
  local r = OUI.lookup(RUN, mac)
  if oui_n >= 512 then oui_cache, oui_n = {}, 0 end
  oui_cache[mac] = r.vendor or false; oui_n = oui_n + 1
  return r.vendor
end
local function tick_rt(allow_procs)
  if sys.replay and not rt_viewing() then return nil end
  local t = now()
  local snap = TL:step({
    t = t, dt = t - (TL.prev_t or L.prev.t),
    cpu_pct = L.rsys.cpuh and L.rsys.cpuh[#L.rsys.cpuh] or nil,
    ct_count = US.ct.count, ct_max = US.ct.max, ct_offload = US.ct.offload,
    flows_probe = FP, offload = L.caps and L.caps.flow_bytes and L.caps.flow_bytes.offload or nil,
    top_procs = allow_procs ~= false,
  })
  L.swap = snap and snap.memory and { total_bytes = snap.memory.swap_total_bytes, used_bytes = snap.memory.swap_used_bytes } or L.swap
  last_rt = t
  if not ONESHOT then writef(RUN .. "/rt.json", json.stringify(snap)) end
  return snap
end
L.names   = loadjson(DATA .. "/names.json", {})     -- mac -> custom name
L.devtypes = loadjson(DATA .. "/devtypes.json", {}) -- mac -> custom device type
L.blocked = loadjson(DATA .. "/blocked.json", {})   -- mac -> true
local P = H.load(DATA)                              -- data/hist.json
L.P = P

-- Start-up order matters for the commands run (tests/golden compares them): queue dir,
-- firewall chain, days dir.
Q.init(L)
E.init(L)
if not ONESHOT then local l = {}; for mac in pairs(L.blocked) do l[#l + 1] = mac end; FW:sync(l) end   -- re-apply blocks after a reboot
Days.init(L)
DNS.init(L)
US.init(L)
COV.init(L)

L.prev = { t = now() }
L.rad, L.ip2name, L.v6map, L.mac2ip, L.ip2mac = {}, {}, {}, {}, {}
L.lat = {}
L.lat_st = { cf = {}, g = {}, isp = {} }
L.isp_peer = (NP:topology().wan or {}).peer
L.v6nb = {}
L.live = { spark = {}, devspark = {}, sigwarn = {}, heavy = {}, present = {}, lastip = {}, retry = {} }
L.tickn = 0
L.rsys = { cpuh = {}, memh = {}, flash = {}, ramdisk = {}, data_kb = 0 }   -- router status for state.router
local live, lat = L.live, L.lat
local sync_state = { on = false }
local lastsave = now()
local lastct, lastping = 0, 0

I.init(L)
GP.init(L)
G.init(L)
MD.init(L)
BX.init(L)
RB.init(L)
DV.init(L)
AB.init(L)
RT.init(L)

---------------------------------------------------------------- one cycle
local function tail_step(t, devs)
  if Q.OBS and L.tickn % 300 == 2 then
    for _, d in ipairs(devs) do Q.uprow("devices", d.mac, d.name, d.host, d.ip, d.first, math.floor(t)) end
  end
  -- the queue spills at 2000 rows, starts each sink's sender at its interval (the old hourly
  -- upload for a router migrated from turso.env), retries with backoff, writes <run>/sync.json
  Q.tick(t)
  sync_state = Q.state()
  if not ONESHOT and t - lastsave > ST.every(1800) then
    writef(DATA .. "/hist.json", json.stringify(P)); Days.save(); lastsave = t
  end
  if not ONESHOT then ST.snapshot(t) end
end

-- USB guard (store.lua): every minute, and the stick's state changes are events
local lastguard = 0
local function guard(t)
  if t - lastguard < 60 then return end
  lastguard = t
  local ev = ST.check(t)
  if ev == "lost" then
    -- the precious files are in memory: give the RAM copy of the data dir what reload() reads
    writef(DATA .. "/names.json", json.stringify(L.names)); writef(DATA .. "/blocked.json", json.stringify(L.blocked))
    E.event("router", "storage", "History storage (" .. tostring(ST.state.path) .. ") is missing. New history is kept in memory until it is back.")
  elseif ev == "back" then
    E.event("router", "storage", "History storage is back; what was kept in memory has been moved to it.")
  end
end

-- the measured byte coverage changes the flows.offload check and caps.flow_bytes (doctor.coverage)
local function apply_coverage()
  for _, c in ipairs(L.report and L.report.checks or {}) do
    if c.id == "flows.offload" then DOC.coverage(c, COV.state()); L.caps = CAPS.reduce(L.report) end
  end
end

-- per-device rates and today's per-app bytes from the conntrack byte deltas of the last scan,
-- only while the counters are known to be usable (coverage >= 90 %)
local function flow_bytes(t)
  L.flowrate = {}
  if not COV.good() or not ct.dt or ct.dt <= 0 then return end
  for ip, b in pairs(ct.dbytes or {}) do L.flowrate[ip] = { down = b.down * 8 / ct.dt, up = b.up * 8 / ct.dt } end
  local day = Days.DAY
  day.ab = day.ab or {}
  for ip, apps in pairs(ct.appbytes or {}) do
    local mac = L.ip2mac[ip]
    local dd = mac and Days.daydev(mac)
    for app, n in pairs(apps) do
      day.ab[app] = (day.ab[app] or 0) + n
      if dd then dd.ab = dd.ab or {}; dd.ab[app] = (dd.ab[app] or 0) + n end
    end
  end
end

-- nlbwmon (flows_nlbwmon): per-host byte totals -> rates, for devices with no other rate source
local function nlbw_rates(t)
  local F = L.probes.flows
  if not F.host_bytes or F.NAME ~= "flows_nlbwmon" then return end
  local ok, cur = pcall(F.host_bytes, F)
  if not ok or type(cur) ~= "table" then return end
  local prev, dt, r = L.nlbw, L.nlbw_t and (t - L.nlbw_t) or 0, {}
  if prev and dt > 0 then
    for mac, b in pairs(cur) do
      local p = prev[mac]
      if p and b.rx_bytes >= p.rx_bytes and b.tx_bytes >= p.tx_bytes then   -- a new accounting period starts from 0
        r[mac] = { down = (b.rx_bytes - p.rx_bytes) * 8 / dt, up = (b.tx_bytes - p.tx_bytes) * 8 / dt }
      end
    end
  end
  L.nlbw, L.nlbw_t, L.nlbwrate = cur, t, r
end

-- the Channels page (wifienv.lua): radar heard is logged about once a minute (every 5 minutes when
-- idle) whatever the page is doing; <run>/channels.json is rebuilt at most once a minute, and only
-- while api.lua's op=channels keeps touching <run>/channels.want
local WENV = require "jiospidown.wifienv"
local WSRC = WENV.source(cfg)
local wenv_last = -1e9
local function wifi_env(t, tickn)
  if not WSRC or ONESHOT then return end
  local ctx = { cfg = cfg, now = math.floor(t) }
  local want = sys.stat(RUN .. "/channels.want")
  -- every minute while the page is open; every 15 s for 5 min after a change, to show it land
  local ch = sys.stat(RUN .. "/chan.last")
  local every = (ch and t - ch.mtime < WENV.CHANGE_S) and 15 or 60
  if want and t - want.mtime < 30 and t - wenv_last >= every then
    wenv_last = t
    local ok, doc = pcall(WENV.build, ctx, DATA, WSRC)
    if ok then writef(RUN .. "/channels.json", json.stringify(doc)) else io.stderr:write("jiospidown: channels: " .. tostring(doc) .. "\n") end
  elseif tickn % 30 == 5 then
    local ok, err = pcall(WENV.radar_tick, ctx, DATA, WSRC)
    if not ok then io.stderr:write("jiospidown: radar: " .. tostring(err) .. "\n") end
  end
end

local function count_entries(tbl)
  local n = 0
  if type(tbl) == "table" then for _ in pairs(tbl) do n = n + 1 end end
  return n
end
local function enrich_memdump()
  local p = RUN .. "/memdump.json"
  if not sys.exists(p) then return end
  local md = loadjson(p, nil)
  if type(md) ~= "table" then return end
  local geo_n = I.q and I.q.geo and (I.q.geo.nc or count_entries(I.q.geo.cache)) or 0
  local pfx_n = I.q and (I.q.npb or count_entries(I.q.pb)) or 0
  local rec_n = 0
  for _, apps in pairs(dns.recent or {}) do rec_n = rec_n + count_entries(apps) end
  for _, apps in pairs(dns.recentfg or {}) do rec_n = rec_n + count_entries(apps) end
  md.geo_cache = geo_n
  md.map_prefixes = pfx_n
  md.dns_recent = rec_n
  writef(p, json.stringify(md))
end

local function step()
  local t = now()
  local dt = t - L.prev.t
  local live_ = ONESHOT or viewing()
  L.tickn = L.tickn + 1
  local tickn = L.tickn
  Days.roll()

  if tickn % 30 == 1 then
    local ip2name, v6 = {}, {}
    for _, h in ipairs(HN:leases() or {}) do
      if h.hostname and h.ip then if h.ip:find(":") then v6[h.ip] = h.hostname else ip2name[h.ip] = h.hostname end end
    end
    L.ip2name, L.v6map = ip2name, v6
  end
  -- after a reboot or Wi-Fi restart one radio can come up later than the collector; re-check every 3 cycles until both are there
  if tickn % 30 == 1 or #L.rad == 0 or (#L.rad < 2 and tickn % 3 == 0) then
    L.rad = WIFI:radios() or {}
    if not L.isp_peer then L.isp_peer = (NP:topology().wan or {}).peer end
    if tickn % 30 == 1 then pcall(G.sethome, NP:topology().wan) end
  end
  local mac2ip, ip2mac, arp_state = {}, {}, {}
  for _, n in ipairs(HN:neighbours({ family = 4 }) or {}) do
    if n.ifname == cfg.lan and n.ip:match(LAN4) then
      mac2ip[n.mac] = n.ip; ip2mac[n.ip] = n.mac; arp_state[n.mac] = n.state
    end
  end
  L.mac2ip, L.ip2mac, L.arp_state = mac2ip, ip2mac, arp_state
  -- bridge forwarding table (hosts_fdb): which port each MAC sits behind; tells wired hosts from
  -- Wi-Fi ones. Every 5 cycles; nil on routers without one (hosts_neigh: no FDB)
  if tickn % 5 == 1 then
    L.ports, L.portmeta = HN:ports(); nlbw_rates(t)
    local ps = {}
    if type(L.ports) == "table" then
      for _, port in pairs(L.ports) do
        if ps[port] == nil then
          local sp = tonumber((readf("/sys/class/net/" .. port .. "/speed") or ""):match("%-?%d+"))
          ps[port] = (sp and sp > 0) and sp or false
        end
      end
    end
    L.port_speeds = ps
  end
  local v6dev = {}
  for v6, n in pairs(L.v6map) do for ip, n4 in pairs(L.ip2name) do if n4 == n then v6dev[full6(v6)] = ip end end end

  local nd = NP:counters() or {}
  local st = WIFI:stations() or {}
  local smp = SP:sample() or {}
  local ctot, cidle = smp.cpu_total or 0, smp.cpu_idle or 0
  local mt, ma = (smp.mem_total or 0) / 1024, (smp.mem_avail or 0) / 1024

  -- WAN + Wi-Fi totals
  local prev = L.prev
  local wc = nd[WAN]
  local wan = { rx = wc and wc.rx_bytes or 0, tx = wc and wc.tx_bytes or 0 }
  local wl = 0; for _, i in ipairs(cfg.wifi or {}) do wl = wl + (nd[i] and nd[i].tx_bytes or 0) end
  -- per-port rates for wired devices: a port with exactly one MAC behind it is that device
  -- (tx at the port = toward the device = down)
  local prates, pcount = {}, nil
  if L.ports then
    local per = {}
    for _, port in pairs(L.ports) do per[port] = (per[port] or 0) + 1 end
    pcount = {}
    for port, n in pairs(per) do
      local c = nd[port]
      if c then
        pcount[port] = { rx = c.rx_bytes or 0, tx = c.tx_bytes or 0 }
        local p = prev.ports and prev.ports[port]
        if n == 1 and p and dt > 0 then
          prates[port] = { down = math.max(0, pcount[port].tx - p.tx) * 8 / dt, up = math.max(0, pcount[port].rx - p.rx) * 8 / dt }
        end
      end
    end
  end
  local drx, dtx, dwl = 0, 0, 0
  if prev.wan and dt > 0 then
    drx = math.max(0, wan.rx - prev.wan.rx); dtx = math.max(0, wan.tx - prev.wan.tx); dwl = math.max(0, wl - (prev.wl or wl))
    P.today.rx = P.today.rx + drx; P.today.tx = P.today.tx + dtx
    COV.wan(drx + dtx)
  end
  I.tick(t, nd)
  local down_bps = dt > 0 and drx * 8 / dt or 0
  local up_bps = dt > 0 and dtx * 8 / dt or 0
  U.ring(live.spark, U.r1(down_bps / 1e6), 60)

  H.tick(t, drx, dtx, dwl, ct.count)

  -- conntrack + DNS
  DNS.read()
  if t - lastct >= (live_ and 10 or 30) then
    lastct = t
    -- phones, Macs and TVs use several rotating IPv6 addresses that aren't in /etc/hosts;
    -- the neighbour table maps each one to a MAC, and the MAC to the device's IPv4 address
    local nb = {}
    for _, x in ipairs(HN:neighbours({ family = 6, ifname = cfg.lan }) or {}) do
      local a, m = x.ip, x.mac
      if mac2ip[m] then v6dev[full6(a)] = mac2ip[m]; nb[a] = mac2ip[m] end
    end
    L.v6nb = nb
    US.scan(v6dev)
    if COV.after_scan(t) then apply_coverage() end
    flow_bytes(t)
    I.screen(t); G.step(t)
  end
  pcall(GP.probe, t)   -- every tick; paces itself (one server per 5 s, only while the map is open)
  if not sys.replay and not ONESHOT and cfg.dnsguard == true and t - last_dg >= 15 then
    last_dg = t; pcall(DNSG.watchdog_step, t, cfg, E.event)
  end
  if not sys.replay and not ONESHOT and t - last_pc >= 60 then
    last_pc = t; pcall(RTOOLS.tick_schedules, t, DATA, RUN, mac2ip)
  end
  if tickn % 300 == 0 then DNS.decay() end
  if not sys.replay and not ONESHOT and tickn % 30 == 1 then pcall(enrich_memdump) end
  if tickn % 3 == 1 then AB.tick(t) end
  wifi_env(t, tickn)
  -- every 2 min (30 s while watched); every 15 s while the internet looks down, to time the outage
  if t - lastping >= I.pingevery(live_) then lastping = t
    if sys.replay or ONESHOT then
      lat.cf = NP:ping("1.1.1.1"); lat.g = NP:ping("8.8.8.8"); if L.isp_peer then lat.isp = NP:ping(L.isp_peer) end
    else
      local pf = function(h) return NP:ping(h) end
      lat.cf = LAT.probe_host("1.1.1.1", pf, L.lat_st.cf)
      lat.g = LAT.probe_host("8.8.8.8", pf, L.lat_st.g)
      if L.isp_peer then lat.isp = LAT.probe_host(L.isp_peer, pf, L.lat_st.isp) end
    end
    I.ping(t, lat.cf, lat.g, lat.isp)
  end

  live.wanup = up_bps
  local devs, offline, apps, retryhist = DV.step(t, dt, st)
  local cpu_pct, up_s = RT.step(st, ctot, cidle, mt, ma, smp.uptime)
  if not ONESHOT and (rt_viewing() or (not sys.replay and (tickn % 10 == 1))) then pcall(tick_rt, rt_viewing()) end

  -- nobody looking: skip building state.json (shell-outs + a big JSON encode)
  if live_ then
    local topo = NP:topology()
    local nat4 = topo and topo.wan and NETT.nat4_state(topo.wan.ip4) or nil
    local okj, jio_s = pcall(function() return require("jiospidown.jio.init").read({ cfg = cfg, probes = L.probes, storage_cands = L.storage, topo = topo }) end)
    local state = N.build(L, { t = t, interval_s = live_ and TICK or IDLE, up_s = up_s, cpu_pct = cpu_pct, sample = smp, swap = L.swap, nat4 = nat4,
                               down_bps = down_bps, up_bps = up_bps, devs = devs, offline = offline, apps = apps,
                               retryhist = retryhist, sync_state = sync_state, stations = st,
                               topo = topo, dns_status = L.probes.dns:status(),
                               ports = L.ports, portmeta = L.portmeta, port_rates = prates, port_speeds = L.port_speeds, jio = okj and jio_s or nil })
    if ONESHOT then
      if prev.st then io.write(json.stringify(state)); if Q.SYNC then tail_step(t, devs) end; return true end
    else
      writef(RUN .. "/state.json", json.stringify(state))
    end
  end
  L.prev = { t = t, wan = { rx = wan.rx, tx = wan.tx }, wl = wl, st = st, ctot = ctot, cidle = cidle, ports = pcount }

  tail_step(t, devs)
  if not ONESHOT then guard(t); ST.budget_tick(t, E.event) end
  I.save(t, live_)
  if t - lastdoc >= 300 then lastdoc = t; run_doctor() end
end

local function warn(what, err) io.stderr:write("jiospidown: " .. what .. tostring(err) .. "\n") end

-- remote access (remote/handlers.lua): its spool handlers join the others below; the tick keeps
-- the remote-access Health items and the tunnel's daily check (not in one-shot or replay mode)
local REMOTE
HEALTH.register("remote", function() return REMOTE and REMOTE.health or {} end)
local function remote_tick()
  if not REMOTE then return end
  local ok, err = pcall(REMOTE.tick, now())
  if not ok then warn("remote: ", err) end
end

-- reload names/blocks and the Settings switches (api.lua op=features) when the API touches them
local function reload()
  -- `jiospidown geo update` installed a new location database
  if readf(RUN .. "/geo.reload") then sys.remove(RUN .. "/geo.reload"); local ok, err = pcall(G.geoinit); if not ok then warn("geo: ", err) end end
  -- Settings → Cloud sync or `jiospidown sync` changed the destinations
  if readf(RUN .. "/sync.reload") then sys.remove(RUN .. "/sync.reload"); local ok, err = pcall(Q.reload, L); if not ok then warn("sync: ", err) end end
  if readf(RUN .. "/reload") then
    sys.remove(RUN .. "/reload")
    L.names = loadjson(DATA .. "/names.json", {}); L.devtypes = loadjson(DATA .. "/devtypes.json", {}); L.blocked = loadjson(DATA .. "/blocked.json", {})
    local ok, f = pcall(CONFIG.read_features, BASE)
    if ok and f.per_device_domains ~= nil and f.per_device_domains ~= N.truthy(cfg.per_device_domains) then
      cfg.per_device_domains = f.per_device_domains; cfg.src.per_device_domains = "api"
      L.perdom = f.per_device_domains
      if not sys.replay then writef(RUN .. "/config.json", json.stringify(CONFIG.public(cfg))) end
    end
  end
end

---------------------------------------------------------------- start
-- vendor modules get the shared state once; they may add events and status (ssh guard)
for _, v in ipairs(VENDOR) do
  if v.init then v.init({ cfg = cfg, P = P, status = L.rsys, event = E.event, save_hist = function() writef(DATA .. "/hist.json", json.stringify(P)) end }) end
end

if ONESHOT then
  step(); sleep(TICK); step()
  if Q.SYNC then Q.flush() end
  return
end

local PIDF = RUN .. "/collector.pid"
local op = tonumber(readf(PIDF) or "")
-- another collector is running (not this one: start.sh writes the pid of the one it starts)
if op and op ~= sys.getpid() and sys.kill(op, 0) then return end
writef(PIDF, tostring(sys.getpid()))
-- names learned before a restart (kept in RAM only), so long-running streams keep their app
do local o = loadjson(RUN .. "/ipdom.json", nil); if type(o) == "table" then dns.old = o end; sys.remove(RUN .. "/ipdom.json") end
do
  local okO, resO = pcall(OUI.ensure, cfg, RUN)
  if okO and resO then oui_ready = true; collectgarbage()
  elseif not okO then warn("oui: ", resO) end
end
DNS.seed()
do local ok, err = pcall(RB.check); if not ok then warn("reboot log: ", err) end end
do local ok, err = pcall(G.geoinit); if not ok then warn("geo: ", err) end; pcall(G.sethome, NP:topology().wan) end
do local ok, err = pcall(GP.hintsinit); if ok then ok, err = pcall(GP.prload) end; if not ok then warn("geohints: ", err) end end
do local ok, err = pcall(I.boot); if not ok then warn("insights boot: ", err) end end

-- the command spool (spool.lua, plan 10): every feature's root actions (commands.lua: the
-- dashboard's, cloud sync's, the setup wizard's steps, remote access's), queued by api.lua when it
-- runs unprivileged (package install). A name two features claim stops the merge (a code bug).
-- (not in replay: the golden traces stay as they were)
local SPOOL = require "jiospidown.spool"
local SPATHS, HANDLERS, START
if not sys.replay then
  SPATHS = SETUPD.paths(cfg)
  -- the slow ones (spec.background: cloud sync's network calls, setup's steps) run in command-job.lua
  START = SPOOL.starter({ run = RUN, base = BASE, scriptenv = SCRIPTENV })
  -- remote access: long work starts as remote-job.lua in the background; its tick needs the same object
  local okR, r = pcall(function() return require("jiospidown.remote.handlers").new({ cfg = cfg, base = BASE, data = DATA, run = RUN, scriptenv = SCRIPTENV }) end)
  if okR then REMOTE = r else warn("remote: ", r) end
  local okH, H, errs = pcall(require("jiospidown.commands").handlers,
    { cfg = cfg, base = BASE, data = DATA, run = RUN, scriptenv = SCRIPTENV, probe = function(dom) return PR[dom] end,
      refresh = run_doctor, report = function() return L.report or {} end, probes = function() return L.probes or {} end },
    { ["jiospidown.remote.handlers"] = REMOTE and REMOTE.handlers or {} })
  if okH then HANDLERS = H; for _, e in ipairs(errs) do warn("commands: ", e) end else HANDLERS = {}; warn("commands: ", H) end
  if not sys.lstat(RUN .. "/" .. SPOOL.CMD) then sys.mkdir(RUN .. "/" .. SPOOL.CMD) end
end

local loops = 0
while true do
  local ok, err = pcall(step)
  if not ok then warn("", err) end
  for _, v in ipairs(VENDOR) do
    if v.tick then ok, err = pcall(v.tick, now()); if not ok then warn((v.name or "vendor") .. ": ", err) end end
  end
  -- the spool before reload(): a rename or block queued from the dashboard shows in this cycle
  if not sys.replay then
    ok, err = pcall(SPOOL.process, RUN, HANDLERS, { start = START }); if not ok then warn("spool: ", err) end
    SETUPD.restart_asked(SPATHS)
  end
  remote_tick()
  reload()
  if not sys.replay then
    ok, err = pcall(SETUPD.due, SPATHS, L.probes, sys.time()); if not ok then warn("scheduled: ", err) end
  end
  loops = loops + 1
  -- clean stop (stop.sh touches this, or JIOSPIDOWN_TICKS cycles are done): save history and
  -- queued rows, then exit
  if readf(RUN .. "/stop") or (cfg.ticks and loops >= cfg.ticks) or SETUPD.restart_wanted then
    sys.remove(RUN .. "/stop"); writef(DATA .. "/hist.json", json.stringify(P)); Days.save(); I.save(now(), false, true)
    if not ONESHOT then local m = {}; for k, v in pairs(dns.old) do m[k] = v end; for k, v in pairs(dns.ip2dom) do m[k] = v end; writef(RUN .. "/ipdom.json", json.stringify(m)) end
    if not ONESHOT and I.q.floor then pcall(GP.prsave, DATA .. "/geoprobe.txt") end
    Q.stop()   -- rows still pending: one last batch for every sink, senders started
    pcall(ST.snapshot, now(), true)
    sys.remove(PIDF)
    if SETUPD.restart_wanted then restart_self() end   -- "Run setup again" finished: start over with the new settings
    break
  end
  if sys.replay or ONESHOT then
    if viewing() then sleep(TICK)
    else for _ = 1, IDLE do sleep(1); if viewing() then break end end end
  elseif viewing() then
    for s = 1, TICK do
      sleep(1)
      if s < TICK and rt_viewing() then pcall(tick_rt, true) end
    end
  else
    for _ = 1, IDLE do sleep(1); if viewing() then break end end  -- wake within 1 s when someone opens it
  end
end
