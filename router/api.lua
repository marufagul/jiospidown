#!/usr/bin/lua
-- jiospidown API. uhttpd runs this as a CGI program for /api/x, /api/setup/<name> and
-- /api/remote/<name>; httpd.lua (firmware without uhttpd) loads it as a module and calls the
-- returned handler. The HTTP plumbing (request, response, cookies, the body limit, the
-- cross-site rule) is lib/jiospidown/edge.lua; every privileged action goes through
-- lib/jiospidown/commands.lua, which runs it here as root (tarball installs) or queues it for the
-- root collector and waits for the outcome (package installs: uhttpd runs this as `jiospidown`).
--
-- /api/setup/<name> is the setup wizard's (lib/jiospidown/setup_api.lua), /api/remote/<name> guided
-- remote access (lib/jiospidown/remote/api.lua; probe needs no sign-in). /api/x?op=<op> is the
-- dashboard: OPS below is the whole list. Every op needs the access key in the jiospidown_key cookie,
-- except login and logout (open) and metrics (the metrics sink's bearer token, never the cookie),
-- and until setup is complete the dashboard ops answer 403 { error = "setup" }.
-- Sign-in (plan 10): POST op=login { key } or { handoff } sets jiospidown_key as an HttpOnly,
-- SameSite=Strict cookie (compared in constant time, 1 s delay after a wrong key); POST op=logout
-- clears it. A handoff is a one-time code (60 s) that `jiospidown _handoff` makes for a LuCI admin
-- (luci-app-jiospidown): the shared login. Every POST must carry X-Jiospidown: 1 or a JSON content type.
-- op=channels serves the Channels page's document (<run>/channels.json, lib/jiospidown/wifienv.lua);
-- POST op=chan_set { band, ch?, width?, restore? } changes a radio (wifienv.plan checks it).
-- op=state serves the schema v2 document (docs/schema.md) with "you": { ip, mac } added;
-- op=state&v=1 serves the old v1 document, built from v2 by lib/jiospidown/v1.lua (one release).
-- Device blocking, Wi-Fi kicks, the coverage reading and the ad blocker go through the probes
-- the collector's doctor chose (<run>/doctor.json "probes"; the profile pin or caps.FALLBACK
-- when the collector has not written it yet). A queued action not done within the wait answers
-- 202 { queued = id }; the page asks op=result&id= until the collector has run it.
-- Loaded as a module: ("module", { base, spool, wait }) -> handler(req) -> res (edge.lua).
local MODE, OPT = ...
OPT = type(OPT) == "table" and OPT or {}
local HERE = (debug.getinfo(1, "S").source:match("^@(.*)/api%.lua$")) or "."
local BASE = OPT.base or os.getenv("JIOSPIDOWN_BASE") or HERE
if not package.path:find(HERE .. "/lib/?.lua", 1, true) then package.path = HERE .. "/lib/?.lua;" .. package.path end
local sys = require "jiospidown.sys"
local EDGE = require "jiospidown.edge"
local AUTH = require "jiospidown.auth"
local jsonc = sys.json
local CONFIG = require "jiospidown.config"
local RUNTIME = require("jiospidown.runtime").open(BASE, { quick = true })
local cfg = RUNTIME.cfg
require("jiospidown.store").attach(cfg)   -- the collector's storage mode: RAM data dir, or a missing USB stick's redirect
local DATA = cfg.data_dir
local RUN = cfg.run_dir
-- helper scripts need the paths when they are not the defaults (as in jiospidownd.lua)
local SCRIPTENV = RUNTIME.scriptenv
local readf = sys.readf
local function keyfile() return CONFIG.key_path(cfg) end
local function thekey() return (readf(keyfile()) or ""):gsub("%s", "") end

-- the probe object the collector chose for a domain (plan section 4)
local function probe(dom) return RUNTIME:probe(dom) end

-- privileged actions: run here as root; unprivileged, queued for the root collector.
-- JIOSPIDOWN_API_SPOOL=1 forces the queue and JIOSPIDOWN_API_WAIT the wait (tests); a request cannot set them.
local SPOOLED = OPT.spool or os.getenv("JIOSPIDOWN_API_SPOOL") == "1" or sys.getuid() ~= 0
local D = require("jiospidown.commands").new({ run = RUN, sys = sys, root = not SPOOLED,
  wait = OPT.wait or tonumber(os.getenv("JIOSPIDOWN_API_WAIT") or ""),
  ctx = { cfg = cfg, base = BASE, data = DATA, run = RUN, scriptenv = SCRIPTENV, probe = probe, sys = sys } })

local function res(status, json, o)
  o = o or {}
  o.status, o.json = status, json
  return o
end
-- MAC of a LAN address from the neighbour table
local function mac_of(ip)
  local arp = readf("/proc/net/arp") or ""
  return arp:match("\n" .. ip:gsub("%.", "%%.") .. "%s+%S+%s+%S+%s+(%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)")
end
local function validmac(m) return m and m:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") and m:lower() end
local function you(req) return (req.remote_addr or ""):match("^%d+%.%d+%.%d+%.%d+$") end
local function key_cookie(req, v, age) return EDGE.cookie("jiospidown_key", v, age, req.secure) end

------------------------------------------------------------------ ops
local function auth_info()
  local mode, uname = AUTH.read_mode(BASE)
  return res("200 OK", {
    mode = mode,
    has_user = uname ~= nil and uname ~= "",
    username = uname or "",
    router_login = AUTH.router_available(sys),
    luci = sys.exists("/usr/share/luci/menu.d/luci-app-jiospidown.json"),
  })
end

local function login(req)
  local key, body = thekey(), req.body
  local mode, uname = AUTH.read_mode(BASE)
  local ok = false
  local fail_err = "key"
  if type(body.handoff) == "string" and body.handoff:match("^%x+$") and #body.handoff == 32 then
    -- one-time code from `jiospidown _handoff` (root, for a LuCI admin): valid for 60 s, used once
    if key == "" then return res("503 Service Unavailable", { error = "no key yet" }) end
    local f = RUN .. "/handoff/" .. body.handoff
    local st = sys.lstat(f)
    if st and st.type == "reg" then
      ok = sys.time() - st.mtime <= 60
      sys.remove(f)
    end
  elseif mode == "router" and body.key == nil then
    if not AUTH.router_available(sys) then return res("503 Service Unavailable", { error = "router_auth_unavailable" }) end
    if key == "" then return res("503 Service Unavailable", { error = "no key yet" }) end
    local vok, why = AUTH.verify_router(sys, tostring(body.username or ""), tostring(body.password or ""))
    if vok == nil then return res("503 Service Unavailable", { error = "router_auth_unavailable", detail = why }) end
    ok = vok == true
    fail_err = "credentials"
  else
    if key == "" then return res("503 Service Unavailable", { error = "no key yet" }) end
    local pass = body.key ~= nil and tostring(body.key) or tostring(body.password or "")
    local pass_ok = EDGE.same(pass:gsub("%s", ""), key)
    if body.key == nil and uname and uname ~= "" then
      ok = pass_ok and EDGE.same(tostring(body.username or ""), uname)
      fail_err = "credentials"
    else
      ok = pass_ok
    end
  end
  if not ok then sys.sleep(1); return res("401 Unauthorized", { error = fail_err }) end
  return res("200 OK", { ok = true }, { cookies = { key_cookie(req, key, 31536000) } })
end

local function logout(req) return res("200 OK", { ok = true }, { cookies = { key_cookie(req, "", 0) } }) end

-- Prometheus metrics (plan 17.5): only the metrics sink's own bearer token, never the cookie
local function metrics(req)
  local MET = require "jiospidown.sync.metrics"
  local ok, st, why = MET.check(cfg, req.auth)
  if not ok then if st:match("^401") then sys.sleep(1) end; return res(st, { error = why }) end
  local state = sys.loadjson(RUN .. "/state.json", nil)
  return res("200 OK", MET.render(state, sys.loadjson(RUN .. "/sync.json", nil), { router_id = require("jiospidown.ident").router_id(cfg) }, sys.loadjson(RUN .. "/rt.json", nil)), { ctype = MET.CONTENT_TYPE })
end

-- Real-time 1s router telemetry (router/lib/jiospidown/probes/telemetry.lua): <run>/rt.json
-- updated only in RAM while <run>/rtview stays fresh (< 15s), zero flash writes.
local function rt_view()
  sys.touch(RUN .. "/viewer"); sys.touch(RUN .. "/rtview")
  local st = sys.stat(RUN .. "/rt.json")
  if (not st or sys.time() - st.mtime > 5) and not sys.replay then
    for _ = 1, 25 do sys.sleep(0.1); local n = sys.stat(RUN .. "/rt.json"); if n and (not st or n.mtime ~= st.mtime) then break end end
  end
  local s = readf(RUN .. "/rt.json")
  if not s then return res("503 Service Unavailable", { error = "collector not running" }) end
  return res("200 OK", s)
end

local function state(req)
  -- mark that someone is watching; the collector speeds up from 10 s to 2 s cycles and
  -- writes fresh state within about a second, so wait briefly instead of serving old data
  sys.touch(RUN .. "/viewer")
  local st = sys.stat(RUN .. "/state.json")
  if st and sys.time() - st.mtime > 4 then
    for _ = 1, 25 do sys.sleep(0.1); local n = sys.stat(RUN .. "/state.json"); if n and n.mtime ~= st.mtime then break end end
  end
  local s = readf(RUN .. "/state.json")
  if not s then return res("503 Service Unavailable", { error = "collector not running" }) end
  -- tell the page which device is looking at it, so it can mark "You"
  local ip = you(req)
  if req.q("v") == "1" then return res("400 Bad Request", { error = "v1 removed" }) end
  if ip then
    local mac = mac_of(ip)
    s = s:gsub("^{", '{"you":' .. jsonc.stringify({ ip = ip, mac = mac and mac:lower() or nil }) .. ',', 1)
  end
  return res("200 OK", s)
end

local function day(req)
  local d = req.q("date") or ""
  if not d:match("^%d%d%d%d%-%d%d%-%d%d$") then return res("400 Bad Request", { error = "date" }) end
  local s = readf(DATA .. "/days/" .. d .. ".json")
  if not s then return res("404 Not Found", { error = "no data for that day" }) end
  return res("200 OK", s)
end

-- the collector's doctor report (plan 16.3): checks with status, reason and fix
local function doctor()
  local s = readf(RUN .. "/doctor.json")
  if not s then return res("404 Not Found", { error = "no doctor report yet" }) end
  return res("200 OK", s)
end

-- Insights rollups (see "insights" in jiospidownd.lua): the /tmp copy is the freshest
local function ins(req)
  local s = readf(RUN .. "/ins.json") or readf(DATA .. "/ins.json")
  if not s then return res("404 Not Found", { error = "no insights yet" }) end
  -- the map page asks with map=1: the collector measures server locations only while it's open
  if req.q("map") == "1" then
    sys.touch(RUN .. "/mapview")
    local pq = readf(RUN .. "/probe.json")
    if pq and pq:match("^{[%w\":,]*}$") then s = s:gsub("^{", '{"pq":' .. pq .. ',', 1) end
  end
  -- the configured home country for the map (www/map.js); without one the map uses wan.home_cc
  if type(cfg.home_cc) == "string" and cfg.home_cc:match("^%u%u$") then s = s:gsub("^{", '{"home_cc":"' .. cfg.home_cc .. '",', 1) end
  return res("200 OK", s)
end

-- Wi-Fi coverage (www/wifi.js): the saved rooms plus the requesting device's link as the router
-- hears it (one reading; the page takes ten, a second apart, and keeps the median). Only works
-- on the home LAN, where the router can tell which device is asking.
local function wifi(req)
  local W = sys.loadjson(DATA .. "/wifi.json", {}); if type(W.rooms) ~= "table" then W.rooms = {} end
  local r = { rooms = W.rooms }
  local ip = you(req)
  if ip then
    r.ip = ip
    local mac = validmac(mac_of(ip))
    if mac then
      r.mac = mac
      local e = probe("wifi"):station(mac)   -- wifi_p:station(): one fresh reading (plan 8.2)
      if e and e.signal then
        r.sta = { sig = e.signal, avg = e.signal_avg, band = e.band or "2.4", ssid = e.ssid,
                  link = e.tx_rate and e.tx_rate / 1e6, rx = e.rx_rate and e.rx_rate / 1e6,
                  txp = e.tx_packets, txr = e.tx_retries, idle = e.inactive_ms }
      end
    end
  end
  return res("200 OK", r)
end

local function pcap(req)
  local m = validmac(req.q("mac")); if not m then return res("400 Bad Request", { error = "mac" }) end
  local id = m:gsub(":", "")
  local d = readf(RUN .. "/cap-" .. id .. ".pcap")
  if not d then return res("404 Not Found", { error = "no capture" }) end
  return res("200 OK", nil, { raw = d, ctype = "application/vnd.tcpdump.pcap", headers = { ["Content-Disposition"] = 'attachment; filename="' .. id .. '.pcap"' } })
end

-- remote access: the older read-only answer (lib/jiospidown/remote_status.lua)
local function remote_status() return res("200 OK", require("jiospidown.remote_status").read(sys, {})) end
local function voice_status()
  return res("200 OK", require("jiospidown.voice").status({ sys = sys, cfg = cfg, base = BASE }))
end
local function zapret_status()
  return res("200 OK", require("jiospidown.zapret").status({ cfg = cfg, base = BASE, data = DATA, run = RUN }))
end
local function speedtest_status()
  return res("200 OK", require("jiospidown.analytics.speedtest").status({ cfg = cfg, base = BASE, data = DATA, run = RUN }))
end
local function tools_status()
  return res("200 OK", require("jiospidown.routertools").status({ cfg = cfg, base = BASE, data = DATA, run = RUN }))
end
local function vpn_status()
  return res("200 OK", require("jiospidown.vpn").status({ cfg = cfg, base = BASE, data = DATA, run = RUN }))
end
local function update_status()
  return res("200 OK", require("jiospidown.update").view({ cfg = cfg, base = BASE, data = DATA, run = RUN }))
end
local function mesh_status()
  return res("200 OK", require("jiospidown.mesh").status({ cfg = cfg, base = BASE, data = DATA, run = RUN }))
end
local function voice_rec(req)
  local fname = req.q("file") or ""
  local p, why = require("jiospidown.voice").rec_file_path({ sys = sys, cfg = cfg, base = BASE }, fname)
  if not p then return res(why == "file" and "400 Bad Request" or "404 Not Found", { error = why or "not_found" }) end
  local d = readf(p)
  if not d then return res("404 Not Found", { error = "not_found" }) end
  return res("200 OK", nil, { raw = d, ctype = "audio/wav", headers = { ["Content-Disposition"] = 'inline; filename="' .. fname .. '"' } })
end

-- the outcome of a queued action (202 { queued } while the collector has not run it yet)
local function result(req) return res(D.result(req.q("id") or "")) end

-- Settings → Cloud sync (plan 17.7; lib/jiospidown/sync/admin.lua): sync lists the sinks; preview
-- and estimate only read. history_hello / history&from= read old days back through the router
-- (the Worker's answers): the collector's copy of the last answer (an hour) when it may be
-- served, else the sync_history action (it reads the token).
local function ADM() return require "jiospidown.sync.admin" end
local function sync_view() return res("200 OK", ADM().view(cfg)) end
local function history(req)
  local from = req.q("op") == "history" and (req.q("from") or "") or nil
  if from and not from:match("^%d%d%d%d%-%d%d%-%d%d$") then return res("400 Bad Request", { error = "from=YYYY-MM-DD" }) end
  if SPOOLED then local v = ADM().peek(cfg, from); if v then return res("200 OK", v) end end
  return res(D.dispatch("sync_history", { from = from }))
end
local function reader(fn)
  return function(req)
    local ok, r = pcall(fn, cfg, req.body.sink)
    if not ok then return res("500 Internal Server Error", { error = tostring(r):sub(1, 200) }) end
    return res("200 OK", r)
  end
end

-- the Channels page (lib/jiospidown/wifienv.lua): <run>/channels.json, which the collector rebuilds
-- about once a minute while this keeps <run>/channels.want fresh. The first ask waits up to 3 s.
local function channels(req)
  if not require("jiospidown.wifienv").source(cfg) then return res("200 OK", { v = 1, unsupported = true, radios = {} }) end
  sys.touch(RUN .. "/viewer"); sys.touch(RUN .. "/channels.want")
  local st = sys.stat(RUN .. "/channels.json")
  if not st or sys.time() - st.mtime > 90 then   -- none yet, or from an earlier visit: wait for a fresh one
    for _ = 1, 30 do sys.sleep(0.1); local n = sys.stat(RUN .. "/channels.json"); if n and (not st or n.mtime ~= st.mtime) then break end end
  end
  local s = readf(RUN .. "/channels.json")
  if not s then return res("200 OK", { v = 1, pending = true, radios = {} }) end
  return res("200 OK", s)
end

-- The op table: op -> { method (when only one is accepted), auth ("open", "bearer"; default the
-- key cookie), run(req) -> res | action (commands.lua) with args(req) (default the JSON body) }
local function features(req) return { set = req.body } end
local OPS = {
  auth_info = { auth = "open", run = auth_info },
  login = { method = "POST", why = "POST", auth = "open", run = login },
  logout = { method = "POST", why = "POST", auth = "open", run = logout },
  metrics = { auth = "bearer", run = metrics },
  state = { run = state }, rt = { run = rt_view }, day = { run = day }, doctor = { run = doctor }, ins = { run = ins },
  wifi = { run = wifi }, channels = { run = channels }, pcap = { run = pcap }, remote = { run = remote_status }, result = { run = result },
  sync = { run = sync_view }, history = { run = history }, history_hello = { run = history },
  sync_preview = { method = "POST", run = reader(function(c, s) return ADM().preview(c, s) end) },
  sync_estimate = { method = "POST", run = reader(function(c, s) return ADM().estimate(c, s) end) },
  -- privileged: Settings switches (stored in UCI, else jiospidown.conf), cloud sync destinations,
  -- names, blocks, capture, the ad blocker, Wi-Fi coverage rooms, a radio's channel (Channels page)
  features = { method = "POST", action = "features", args = features },
  sync_apply = { method = "POST", action = "sync_apply" }, sync_remove = { method = "POST", action = "sync_remove" },
  sync_test = { method = "POST", action = "sync_test" },
  rename = { method = "POST", action = "rename" }, block = { method = "POST", action = "block" },
  unblock = { method = "POST", action = "unblock" }, kick = { method = "POST", action = "kick" },
  wake = { method = "POST", action = "wake" }, capture = { method = "POST", action = "capture" },
  adblock = { method = "POST", action = "adblock" }, adblock_update = { method = "POST", action = "adblock_update" },
  adblock_allow = { method = "POST", action = "adblock_allow" },
  wifi_save = { method = "POST", action = "wifi_save" }, wifi_rename = { method = "POST", action = "wifi_rename" }, wifi_del = { method = "POST", action = "wifi_del" },
  chan_set = { method = "POST", action = "chan_set" },
  chan_scan = { method = "POST", action = "chan_scan" },
  dot_preset = { method = "POST", action = "dot_preset" },
  auth_set = { method = "POST", action = "auth_set" },
  voice_status = { run = voice_status },
  voice_rec = { run = voice_rec },
  voice_ext_add = { method = "POST", action = "voice_ext_add" },
  voice_ext_del = { method = "POST", action = "voice_ext_del" },
  voice_ext_reveal = { method = "POST", action = "voice_ext_reveal" },
  voice_prefs = { method = "POST", action = "voice_prefs" },
  voice_trunk = { method = "POST", action = "voice_trunk" },
  voice_core_ctl = { method = "POST", action = "voice_core_ctl" },
  voice_ai = { method = "POST", action = "voice_ai" },
  voice_record = { method = "POST", action = "voice_record" },
  voice_webhook = { method = "POST", action = "voice_webhook" },
  voice_rec_del = { method = "POST", action = "voice_rec_del" },
  zapret_status = { run = zapret_status },
  zapret_set = { method = "POST", action = "zapret_set" },
  zapret_find = { method = "POST", action = "zapret_find" },
  speedtest_status = { run = speedtest_status },
  speedtest_start = { method = "POST", action = "speedtest_start" },
  tools_status = { run = tools_status },
  parental_save = { method = "POST", action = "parental_save" },
  parental_del = { method = "POST", action = "parental_del" },
  portspeed_set = { method = "POST", action = "portspeed_set" },
  mtu_probe = { method = "POST", action = "mtu_probe" },
  leds_set = { method = "POST", action = "leds_set" },
  share_ctl = { method = "POST", action = "share_ctl" },
  dlna_rescan = { method = "POST", action = "dlna_rescan" },
  wan_dad_set = { method = "POST", action = "wan_dad_set" },
  vpn_status = { run = vpn_status },
  vpn_toggle = { method = "POST", action = "vpn_toggle" },
  vpn_policy = { method = "POST", action = "vpn_policy" },
  vpn_import_wg = { method = "POST", action = "vpn_import_wg" },
  vpn_import_awg = { method = "POST", action = "vpn_import_awg" },
  vpn_import_ovpn = { method = "POST", action = "vpn_import_ovpn" },
  vpn_del = { method = "POST", action = "vpn_del" },
  vpn_split_set = { method = "POST", action = "vpn_split_set" },
  vpn_probe = { method = "POST", action = "vpn_probe" },
  vpn_leak_test = { method = "POST", action = "vpn_leak_test" },
  update_status = { run = update_status },
  update_check = { method = "POST", action = "update_check" },
  update_install = { method = "POST", action = "update_install" },
  spectrum_status = { run = function() return res("200 OK", require("jiospidown.spectrum").status({ cfg = cfg, base = BASE, data = DATA, run = RUN })) end },
  spectrum_install = { method = "POST", action = "spectrum_install" },
  mesh_status = { run = mesh_status },
  mesh_add = { method = "POST", action = "mesh_add" },
  mesh_del = { method = "POST", action = "mesh_del" },
  mesh_probe = { method = "POST", action = "mesh_probe" },
  shield_status = { run = function() return res("200 OK", require("jiospidown.netguard").status({ cfg = cfg, data = DATA, run = RUN })) end },
  shield_set = { method = "POST", action = "shield_set" },
  sweep_v6_routes = { method = "POST", action = "sweep_v6_routes" },
  pppoe_padt = { method = "POST", action = "pppoe_padt" },
  keeplist_sync = { method = "POST", action = "keeplist_sync" },
  reset_epoch_bump = { method = "POST", action = "reset_epoch_bump" },
  ddns_status = { run = function() return res("200 OK", require("jiospidown.ddns").status({ cfg = cfg, data = DATA, run = RUN })) end },
  ddns_save = { method = "POST", action = "ddns_save" },
  ddns_del = { method = "POST", action = "ddns_del" },
  ddns_sync = { method = "POST", action = "ddns_sync" },
  uplinks_status = { run = function() return res("200 OK", require("jiospidown.uplinks").status({ cfg = cfg, data = DATA, run = RUN })) end },
  uplink_label = { method = "POST", action = "uplink_label" },
  ont_scan_set = { method = "POST", action = "ont_scan_set" },
  ont_probe = { method = "POST", action = "ont_probe" },
  usb_pin_mac = { method = "POST", action = "usb_pin_mac" },
  sqm_status = { run = function() return res("200 OK", require("jiospidown.sqm").status({ cfg = cfg, data = DATA, run = RUN })) end },
  sqm_apply = { method = "POST", action = "sqm_apply" },
  sqm_disable = { method = "POST", action = "sqm_disable" },
  sqm_undo = { method = "POST", action = "sqm_undo" },
  sqm_probe = { method = "POST", action = "sqm_probe" },
  mcp_status = { run = function() return res("200 OK", require("jiospidown.mcp").status({ sys = sys, cfg = cfg, base = BASE, data = DATA, run = RUN })) end },
  mcp_enable = { method = "POST", action = "mcp_enable" },
  mcp_rotate = { method = "POST", action = "mcp_rotate" },
  mcp_disable = { method = "POST", action = "mcp_disable" },
}

------------------------------------------------------------------ routes
-- the key cookie (and the setup gate) in front of fn; returns fn's answer
local function signed_in(req, fn)
  -- until setup is complete the dashboard has nothing to show (the collector records nothing):
  -- app.js sends the browser to setup.html. Read from the settings file itself: the quick config
  -- (run_dir/config.json) is the collector's last copy and can be older than `jiospidown setup --reset`.
  local S = require "jiospidown.settings"
  if S.setup_state(S.load(BASE)) ~= "complete" then return res("403 Forbidden", { error = "setup" }) end
  local key = thekey()
  local ck = req.cookie("jiospidown_key")
  if not EDGE.same(ck, key) then
    if ck and ck ~= "" then sys.sleep(1) end   -- a wrong key: slow down guessing
    return res("401 Unauthorized", { error = "key" })
  end
  return fn()
end

local ROUTES = {}
function ROUTES.x(req)
  local op = req.q("op") or "state"
  local o = OPS[op]
  local function call()
    if not o then return res("400 Bad Request", { error = "op" }) end
    if o.method and req.method ~= o.method then return res("405 Method Not Allowed", { error = o.why or "POST required" }) end
    if op == "block" and not (req.body and req.body.force == true) then
      local ip = you(req); local me = ip and mac_of(ip)
      if not require("jiospidown.nettools").check_lockout(me, req.body and req.body.mac, false) then
        return res("409 Conflict", { error = "self_lockout", detail = "Blocking this browser's own device would lock you out." })
      end
    end
    if o.action then return res(D.dispatch(o.action, o.args and o.args(req) or req.body)) end
    return o.run(req)
  end
  if o and (o.auth == "open" or o.auth == "bearer") then return call() end
  return signed_in(req, call)
end
function ROUTES.setup(req)
  return require("jiospidown.setup_api").handle(req, { cfg = cfg, base = BASE, key = thekey(), keyfile = keyfile, commands = D })
end
function ROUTES.remote(req)
  local RA = require "jiospidown.remote.api"
  local ctx = { sys = sys, cfg = cfg, base = BASE, run = RUN, commands = D }
  -- the Cloudflare Tunnel check (remote/verify.lua) asks for this as an anonymous visitor from
  -- the internet: it answers only a nonce the running check wrote, and reveals nothing
  if req.name == "probe" then return res(RA.probe(require("jiospidown.remote.common").env(ctx), req.q("n"))) end
  if not req.name then return res("404 Not Found", { error = "not found" }) end
  return signed_in(req, function() return RA.handle(req, ctx) end)
end

function ROUTES.mcp(req)
  if req.method ~= "POST" then return res("405 Method Not Allowed", { error = "POST required" }) end
  local MCP = require "jiospidown.mcp"
  local path = MCP.auth_path(cfg, BASE, sys)
  local ok, gset_or_why = MCP.verify_bearer(req.auth, path, sys)
  if not ok then
    if gset_or_why == "disabled" then return res("404 Not Found", { error = "mcp_disabled" }) end
    sys.sleep(1)
    return res("401 Unauthorized", { error = "token" })
  end
  local reply = MCP.handle_rpc(req.body, { sys = sys, cfg = cfg, base = BASE, data = DATA, run = RUN, auth_path = path }, gset_or_why)
  if reply == nil then return { status = "202 Accepted", raw = "", ctype = "application/json" } end
  return res("200 OK", reply)
end

if MODE == "module" then return function(req) return EDGE.serve(req, ROUTES) end end
EDGE.cgi(ROUTES)
