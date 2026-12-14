#!/usr/bin/lua
-- jiospidown command line. /usr/bin/jiospidown on a package install (a wrapper that runs this file);
-- `lua <dir>/cli.lua ...` in a tarball install. Plan sections 11 and 16.2.
--
--   jiospidown status                 service, setup state, address, directories
--   jiospidown doctor [--json]        what was detected, what is missing (lib/jiospidown/doctor.lua)
--   jiospidown doctor --report [--no-redact]   the shareable router report (JSON, redacted; plan 16.11)
--   jiospidown setup                  set up without a browser (lib/jiospidown/setup_cli.lua): asks, or
--                                  --auto [--consent a,b] [--password-file F], --answers FILE,
--                                  --print-defaults; without a terminal: the setup state and code
--   jiospidown setup --show-token     print the one-time setup code (xxxxx-xxxxx-xxxxx-xxxxx-xxxxxx)
--   jiospidown setup --reset          new setup code, back to setup mode (also "forgot the password")
--   jiospidown geo update [--url U] [--sha256 HEX | --no-verify]   download geo.bin to the data dir
--   jiospidown geo status             which location database the collector uses
--   jiospidown sync [status]          cloud sync destinations (sinks), their level and queue
--   jiospidown sync test [ID]         reach a destination; libSQL: report its table layout
--   jiospidown sync upgrade [ID] [--yes] [--old-rows-router ID]   libSQL layout 2 (asks first)
--   jiospidown sync migrate [--dry-run]   turso.env -> the sink "turso" in the settings (level full)
--   jiospidown sync preview [ID] [--level L], jiospidown sync estimate [ID]
--   jiospidown logs [-f] [-n N]       the service's log lines
--   jiospidown config                 the effective configuration and where each value came from
--   jiospidown key [--new]            the dashboard access key
--   jiospidown url                    the dashboard address(es)
--   jiospidown oneshot                take two samples and print the state document
--   jiospidown version
-- Internal, for the init script and the tarball's start.sh:
--   jiospidown _listen                one "addr:port" per line (uhttpd -p form) from server.listen
--   jiospidown _get <section>.<opt>   one value from /etc/config/jiospidown or <base>/jiospidown.conf
--   jiospidown _init-token            create the setup code if setup is not complete and none exists
--   jiospidown _handoff               JSON for luci-app-jiospidown's rpcd plugin (root): a one-time sign-in code
--                                  for the dashboard (60 s), or the setup code while setup is not finished
local HERE = (arg and arg[0] or ""):match("^(.*)/[^/]*$") or "."
local BASE = (os.getenv("JIOSPIDOWN_BASE") or HERE):gsub("/+$", "")
package.path = BASE .. "/lib/?.lua;" .. package.path
local sys = require "jiospidown.sys"
local C = require "jiospidown.config"

local GEO_URL = "https://raw.githubusercontent.com/marufagul/jiospidown/dist/geo.bin"   -- the latest release's files (release workflow)
local ETC = "/etc/jiospidown"          -- tier 2 on a package install (plan 9.1)
local WEB_USER = "jiospidown"          -- the unprivileged web server user (plan 10)

local function say(...) io.write(table.concat({ ... }), "\n") end
local function err(...) io.stderr:write("jiospidown: ", table.concat({ ... }), "\n") end
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
-- a program on PATH (minimal vendor busybox sh builds have no `command -v`)
local function have(cmd)
  for d in ((sys.getenv("PATH") or "") .. ":/usr/sbin:/sbin:/usr/bin:/bin"):gmatch("[^:]+") do
    if sys.exists(d .. "/" .. cmd) then return true end
  end
  return false
end
local function okexec(r) return r == 0 or r == true end   -- os.execute: 0 (Lua 5.1) or true

------------------------------------------------------------------ settings (UCI or jiospidown.conf)
-- settings.lua decides where they live and edits them (comments in jiospidown.conf stay)
local S = require "jiospidown.settings"
local S_cache
local function settings() S_cache = S_cache or S.load(BASE); return S_cache end
local function get(sec, opt) return S.get(settings(), sec, opt) end
local function list(sec, opt) return S.list(settings(), sec, opt) end
local function set(sec, typ, opt, val)
  local st = settings()
  S.set(st, sec, typ, opt, val)
  S_cache = nil
  return S.commit(st)
end

local function cfgload() return C.load({ base = BASE }) end
local function setup_state() return S.setup_state(settings()) end
local function version()
  local v = sys.readf(BASE .. "/VERSION")
  return v and v:gsub("%s+$", "") or "dev"
end

------------------------------------------------------------------ listen addresses (plan 10)
local function is4(a) return a:match("^%d+%.%d+%.%d+%.%d+$") ~= nil end
local function present4(ip)
  return sys.sh("ip -o -4 addr show"):find(" inet " .. ip:gsub("%.", "%%.") .. "/", 1) ~= nil
end
-- addresses of one server.listen entry: a literal address, or a segment (netifd interface) id
local function addrs_of(seg)
  if is4(seg) then return { seg } end
  if seg:find(":", 1, true) then return { "[" .. seg:gsub("^%[", ""):gsub("%]$", "") .. "]" } end
  if not seg:match("^[%w_%-%.]+$") then return {} end
  local out = {}
  local s = sys.ubus("network.interface." .. seg, "status")
  for _, a in ipairs(s and s["ipv4-address"] or {}) do if a.address then out[#out + 1] = a.address end end
  if #out == 0 then
    -- netifd not answering (early boot, firmware without ubus): the configured address, but only
    -- if it is actually on an interface, so uhttpd does not fail to bind
    local ip = (sys.sh("uci -q get network." .. seg .. ".ipaddr"):match("(%d+%.%d+%.%d+%.%d+)"))
    if ip and present4(ip) then out[#out + 1] = ip end
  end
  -- a device name (the setup wizard's "Use as" on a port: eth1, br-lan), then br-lan for "lan"
  for _, dev in ipairs({ seg, seg == "lan" and "br-lan" or nil }) do
    if #out > 0 then break end
    if sys.exists("/sys/class/net/" .. dev) then
      for ip in sys.sh("ip -4 addr show dev " .. dev):gmatch("inet (%d+%.%d+%.%d+%.%d+)/") do out[#out + 1] = ip end
    end
  end
  return out
end
local function port() return tonumber(get("server", "port") or "") or 9080 end
local function https_port()
  local v = get("server", "https_port")
  if v == "0" or v == "off" or v == "false" then return 0 end
  local n = tonumber(v or "")
  if n ~= nil then return (n > 0 and n <= 65535) and math.floor(n) or 0 end
  return 9443
end
local function has_uhttpd_tls()
  return sys.exists("/lib/libustream-ssl.so") or sys.exists("/usr/lib/libustream-ssl.so")
end
local function tls_paths()
  local cfg = cfgload()
  local dir = (settings().src == "uci") and ETC or cfg.data_dir
  local crt = get("server", "tls_cert") or (dir .. "/tls.crt")
  local key = get("server", "tls_key") or (dir .. "/tls.key")
  return crt, key
end
local function listen()
  local l = list("server", "listen")
  if #l == 0 then l = { "lan" } end
  local out, seen, missing = {}, {}, {}
  for _, seg in ipairs(l) do
    local a = addrs_of(seg)
    if #a == 0 then missing[#missing + 1] = seg end
    for _, x in ipairs(a) do if not seen[x] then seen[x] = true; out[#out + 1] = x end end
  end
  return out, missing
end
-- is something listening on TCP port p (any address)?
local function listening(p)
  local hex = string.format(":%04X ", p)
  for _, f in ipairs({ "/proc/net/tcp", "/proc/net/tcp6" }) do
    for line in (sys.readf(f) or ""):gmatch("[^\n]+") do
      local la, st = line:match("^%s*%d+:%s+(%x+:%x+)%s+%x+:%x+%s+(%x%x)")
      if la and st == "0A" and (la .. " "):find(hex, 1, true) then return true end
    end
  end
  return false
end
local function urls()
  local a = listen()
  local p, hp = port(), https_port()
  local tls_up = hp > 0 and listening(hp)
  local o = {}
  for _, x in ipairs(a) do
    local host = x
    if x == "0.0.0.0" or x == "[::]" then host = "<router address>" end
    o[#o + 1] = "http://" .. host .. ":" .. p .. "/"
    if tls_up then o[#o + 1] = "https://" .. host .. ":" .. hp .. "/" end
  end
  return o
end

------------------------------------------------------------------ setup code (plan 16.2)
local function token_path(cfg) return require("jiospidown.setupcode").token_path(cfg or cfgload()) end
-- 32 hex characters (LuCI sign-in hand-off codes, the generated access key)
local function newtoken() return require("jiospidown.setupcode").hex(16) end
local function user_exists(u) return ("\n" .. (sys.readf("/etc/passwd") or "")):find("\n" .. u .. ":", 1, true) ~= nil end
-- the setup code: 26 Crockford base32 characters (lib/jiospidown/setupcode.lua), mode 600; the web
-- server checks it, so on a package install it owns the file
local function write_token(p)
  return require("jiospidown.setupcode").write(p, (settings().src == "uci" and user_exists(WEB_USER)) and WEB_USER or nil)
end
local function read_token(p) return require("jiospidown.setupcode").read(p) end
local function pretty(t) return require("jiospidown.setupcode").pretty(t) end

local function restart_service()
  if sys.exists("/etc/init.d/jiospidown") then sys.exec("/etc/init.d/jiospidown restart >/dev/null 2>&1") return "restarted" end
  if sys.exists(BASE .. "/stop.sh") and sys.exists(BASE .. "/start.sh") then
    sys.exec(BASE .. "/stop.sh >/dev/null 2>&1; " .. BASE .. "/start.sh >/dev/null 2>&1"); return "restarted"
  end
  return nil
end

------------------------------------------------------------------ doctor
local function basic_checks()
  local cfg = cfgload()
  local function ok(v, a, b) return v and { "ok", a } or { "missing", b or a } end
  local c = {
    { "lua", ok(_VERSION == "Lua 5.1", _VERSION, _VERSION .. " (jiospidown needs Lua 5.1)") },
    { "luci-lib-jsonc, luci-lib-nixio", { "ok", "loaded" } },
    { "iw", ok(have("iw"), "found", "not found: Wi-Fi details are off (install iw)") },
    { "uhttpd", ok(have("uhttpd"), "found", "not found: no web server for the dashboard") },
    { "uci", ok(have("uci"), "found", "not found: settings come from jiospidown.conf") },
    { "conntrack", ok(sys.exists("/proc/net/nf_conntrack"), "readable", "/proc/net/nf_conntrack missing: live connections are off") },
    { "firewall", ok(have("nft") or have("iptables"), have("nft") and "nft" or "iptables", "neither nft nor iptables: device blocking is off") },
    { "tcpdump", ok(have("tcpdump"), "found", "not found: packet capture is off (optional: tcpdump-mini)") },
    { "downloads", (function()
        local t = require("jiospidown.fetch").tool()
        local ca = sys.exists("/etc/ssl/certs/ca-certificates.crt")
        return ok(t and ca, tostring(t) .. " and CA certificates",
          not t and "no working download tool (uclient-fetch, wget, or a curl that runs)" or "no CA certificates (optional: ca-bundle)")
      end)() },
    { "WAN", ok(cfg.wan, tostring(cfg.wan) .. " (" .. tostring(cfg.src.wan) .. ")", "no default route found") },
    { "LAN", ok(cfg.lan, tostring(cfg.lan) .. " " .. tostring(cfg.lan_ip or ""), "no LAN interface with a private address found") },
    { "Wi-Fi", ok(cfg.wifi and #cfg.wifi > 0, table.concat(cfg.wifi or {}, " "), "no access-point interfaces found") },
    { "profile", { "ok", tostring(cfg.profile) .. " (" .. tostring(cfg.src.profile) .. ")" } },
  }
  local bad = 0
  for _, x in ipairs(c) do
    say(string.format("  %-8s %-32s %s", x[2][1], x[1], x[2][2]))
    if x[2][1] ~= "ok" then bad = bad + 1 end
  end
  return bad
end

local MARK = { ok = "ok", degraded = "degraded", unavailable = "missing", info = "info" }
local function render(rep)
  local r = rep.router or {}
  local p = r.profile or {}
  say("Router:   ", tostring(r.model or r.board_name or "unknown"), r.release and (", " .. r.release) or "", r.target and (" (" .. r.target .. ")") or "")
  if p.id then say("Profile:  ", tostring(p.name or p.id), p.confidence and (" [" .. p.confidence .. "]") or "") end
  if rep.topology or rep.tier then say("Topology: ", tostring(rep.topology or "?"), "   tier: ", tostring(rep.tier or "?")) end
  say("")
  local bad = 0
  for _, c in ipairs(rep.checks or {}) do
    local st = tostring(c.status or "?")
    if st ~= "ok" and st ~= "info" then bad = bad + 1 end
    say(string.format("  %-9s %-20s %s", MARK[st] or st, tostring(c.id or "?"), tostring(c.summary or c.why or "")))
    local fx = type(c.fix) == "table" and c.fix or nil
    if fx and fx.text then say(string.format("  %-9s %-20s fix: %s", "", "", fx.text)) end
    if fx and fx.cmd then say(string.format("  %-9s %-20s     %s", "", "", fx.cmd)) end
  end
  return bad
end

local function doctor(a)
  local ok, D = pcall(require, "jiospidown.doctor")
  if not ok or type(D) ~= "table" then
    if tostring(D):find("module 'jiospidown.doctor' not found", 1, true) then
      err("the detection engine (lib/jiospidown/doctor.lua) is not part of this build yet; showing basic checks only.")
    else
      err("the detection engine failed to load: ", tostring(D):match("[^\n]*"), "; showing basic checks only.")
    end
    say("jiospidown ", version(), " basic checks:")
    return basic_checks() == 0 and 0 or 1
  end
  if type(D.run) ~= "function" then err("lib/jiospidown/doctor.lua has no run() function; showing basic checks only."); return basic_checks() == 0 and 0 or 1 end
  -- --report: record what the probes read while the doctor runs (lib/jiospidown/report.lua)
  local REP, rec
  if a.report then
    REP = require "jiospidown.report"
    rec = REP.record(sys, { base = BASE })
    D = require "jiospidown.doctor"   -- reloaded, so its probes read through the recorder
  end
  local cfg = cfgload()
  if rec then rec.own({ run = cfg.run_dir, data = cfg.data_dir, etc = ETC }); rec.skip(cfg.P and cfg.P.report_skip) end
  -- the same runtime jiospidownd opens at start-up (vendor modules answer vendor-only checks)
  local RT = require("jiospidown.runtime").open(BASE, { cfg = cfg })
  local okr, rep = pcall(RT.doctor, RT)
  if rec then rec.stop() end
  if not okr or type(rep) ~= "table" then err("doctor failed: ", tostring(rep)); return 1 end
  if a.report then
    if a.no_redact then err("warning: --no-redact: this report shows MAC and IP addresses, network and device names. Do not post it publicly.") end
    local doc = REP.build(rec, rep, { version = version(), date = sys.date("%Y-%m-%d"), redact = not a.no_redact })
    say(sys.json.stringify(doc, true))
    if not a.no_redact then
      err("Router report written. Addresses, network and device names are replaced; read it before sharing.")
      err("Attach it to a \"Router report\" issue: https://github.com/marufagul/jiospidown/issues/new?template=router-report.yml")
    end
    return 0
  end
  if a.json then say(sys.json.stringify(rep, true)); return 0 end
  local bad = 0
  if type(D.text) == "function" then
    local t = D.text(rep); io.write(t, t:sub(-1) == "\n" and "" or "\n")
    for _, c in ipairs(rep.checks or {}) do local st = tostring(c.status or "?"); if st ~= "ok" and st ~= "info" then bad = bad + 1 end end
  else bad = render(rep) end
  return bad == 0 and 0 or 1
end

------------------------------------------------------------------ geo update (plan 9.4)
-- uclient-fetch, wget, or a curl that runs (jiospidown/fetch.lua: some vendor curls cannot start)
local function fetch(url, out)
  local F = require "jiospidown.fetch"
  local name, prog = F.tool()
  if not name then return nil, "no working download tool (uclient-fetch, wget, or a curl that runs)" end
  local api, asset = F.github(url)   -- GitHub release links go through the API (fetch.lua says why)
  if api then
    local j = out .. ".release.json"
    local r = sys.exec(F.cmd(name, prog, api, j))
    local u = okexec(r) and F.asset_url(sys.readf(j), asset)
    sys.remove(j)
    if not u then return nil, "could not find " .. asset .. " in the release (" .. api .. ")" end
    return sys.exec(F.cmd(name, prog, u, out, "Accept: application/octet-stream"))
  end
  return sys.exec(F.cmd(name, prog, url, out))
end
local function sha256(p)
  local o = sys.sh("sha256sum " .. q(p)); local h = o:match("^(%x+)")
  if not h then o = sys.sh("openssl dgst -sha256 -r " .. q(p)); h = o:match("^(%x+)") end
  return h and h:lower()
end
local function geo_update(a)
  local cfg = cfgload()
  local url = a.url or get("geo", "url") or GEO_URL
  if not url:match("^https?://[%w%-%._~:/%?#%[%]@!%$&%(%)%*%+,;=%%]+$") then err("not a usable URL: ", url); return 1 end
  local dir = cfg.data_dir
  sys.exec("mkdir -p " .. q(dir))
  local part, dest = dir .. "/geo.bin.part", dir .. "/geo.bin"
  local want = a.sha256 and a.sha256:lower()
  if not want and not a.no_verify then
    local sf = dir .. "/geo.bin.sha256.part"
    local r = fetch(url .. ".sha256", sf)
    want = okexec(r) and (sys.readf(sf) or ""):match("^%s*(%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x)")
    sys.remove(sf)
    if not want then err("no checksum at ", url, ".sha256; pass --sha256 <hex>, or --no-verify to skip the check"); return 1 end
    want = want:lower()
  end
  say("downloading ", url, " ...")
  local r, why = fetch(url, part)
  if not okexec(r) then sys.remove(part); err("download failed", why and (": " .. why) or ""); return 1 end
  local f = sys.open(part, "rb"); local magic = f and f:read(7); if f then f:close() end
  if magic ~= "LKGEO1\n" and magic ~= "NDGEO1\n" then sys.remove(part); err("the file is not a jiospidown geo database"); return 1 end
  if want then
    local got = sha256(part)
    if got ~= want then sys.remove(part); err("checksum mismatch (expected ", want, ", got ", tostring(got), ")"); return 1 end
  end
  sys.rename(part, dest)
  local st = sys.stat(dest)
  say("saved ", dest, " (", tostring(st and st.size or "?"), " bytes", want and ", checksum verified" or "", ")")
  -- the collector reads <data dir>/geo.bin (analytics/geo.lua, phase 8) and reopens it when
  -- <run dir>/geo.reload appears; no restart. (Before phase 8 this linked it next to the program.)
  say("Location data: IP Geolocation by DB-IP (https://db-ip.com, CC BY 4.0) and iptoasn (https://iptoasn.com).")
  if sys.writef(cfg.run_dir .. "/geo.reload", "1") then say("the collector loads it within a few seconds")
  else say("Restart jiospidown to load it: ", sys.exists("/etc/init.d/jiospidown") and "/etc/init.d/jiospidown restart" or (BASE .. "/stop.sh; " .. BASE .. "/start.sh")) end
  return 0
end

-- jiospidown geo status: which file the collector uses, its size, age and magic
local function geo_status()
  local cfg = cfgload()
  local p = require("jiospidown.analytics.geo").path(cfg)
  if not p then say("no location database (", cfg.data_dir, "/geo.bin); `jiospidown geo update` downloads it"); return 1 end
  local st = sys.stat(p)
  local f = sys.open(p, "rb"); local magic = f and f:read(7); if f then f:close() end
  say(p, ": ", tostring(st and st.size or "?"), " bytes, ", st and st.mtime and sys.date("%Y-%m-%d", st.mtime) or "?",
      ", ", (magic == "LKGEO1\n" or magic == "NDGEO1\n") and (magic:sub(1, 6) .. " format") or "NOT a jiospidown geo database")
  if p ~= cfg.data_dir .. "/geo.bin" then say("(found next to the program; `jiospidown geo update` puts the next one in ", cfg.data_dir, ")") end
  return 0
end

------------------------------------------------------------------ cloud sync (plan 17.5-17.7, phases 8 and 11)
-- jiospidown sync status                  every destination: type, level, last upload, queue
-- jiospidown sync test [ID]               reach a destination; for libSQL also its table layout
-- jiospidown sync upgrade [ID] [--yes] [--old-rows-router ID]
--   libSQL layout 2, in one transaction: router column everywhere, devices/router/days rebuilt
--   with the router in the primary key, meta.layout = 2. Asks first (type "upgrade") unless
--   --yes. Rows already in the database get --old-rows-router (default: this router's id).
--   Queued batches are held (the sink's send lock) and rewritten for the new layout.
-- jiospidown sync migrate [--dry-run]     <data>/turso.env -> the libsql sink "turso" (level full)
-- jiospidown sync preview [ID] [--level L]   exactly what the next batch would carry
-- jiospidown sync estimate [ID]           rows and megabytes a day at each level
local function sink_pick(cfg, id, typ)
  local SK = require "jiospidown.sync.sinks"
  for _, s in ipairs(SK.list(cfg)) do
    if (id and s.id == id) or (not id and (not typ or s.type == typ) and s.enabled) then return s end
  end
  if not id then for _, s in ipairs(SK.list(cfg)) do if not typ or s.type == typ then return s end end end
end

local function sync_conn(id)
  local cfg = cfgload()
  local s = sink_pick(cfg, id, "libsql")
  if not s or s.type ~= "libsql" then
    err("no libSQL destination", id and (" named '" .. id .. "'") or "", " (Settings → Cloud sync, or ", cfg.data_dir, "/turso.env)"); return nil
  end
  local SK, LIB = require "jiospidown.sync.sinks", require "jiospidown.sync.sink_libsql"
  local c = LIB.conn(s, SK.read_token(s), cfg.run_dir)
  local o = LIB.new(s, { cfg = cfg, run = cfg.run_dir, data = cfg.data_dir, base = BASE, scriptenv = "", persist = SK.settings(cfg).queue_persist })
  return cfg, require("jiospidown.sync.libsql"), c, o
end

local function layout_text(info)
  if info.layout == 0 then return "empty (`jiospidown sync upgrade` creates the layout 2 tables)" end
  if info.layout >= 2 then return "layout 2 (router column, meta table)" end
  return "layout 1 (before phase 8): no router column in " .. table.concat(info.missing_router, ", ")
end

local function sync_test(id)
  local cfg0 = cfgload()
  local s = sink_pick(cfg0, id)
  if s and s.type ~= "libsql" then
    local r = require("jiospidown.sync.admin").test(cfg0, { id = s.id }, nil)
    say(s.label or s.id, " [", s.id, "]: ", r.detail)
    if r.scrape then say(r.scrape) end
    return r.ok and 0 or 1
  end
  local cfg, LS, c, o = sync_conn(id); if not cfg then return 1 end
  local r, why = LS.execute(c, "SELECT 1")
  if not r then err("cannot reach the database: ", why); return 1 end
  say("connection: ok (", c.url:gsub("^(https?://[^/]+).*$", "%1"), ")")
  local info, w2 = LS.inspect(c)
  if not info then err("cannot read the table layout: ", w2); return 1 end
  say("tables: ", layout_text(info))
  say("this router writes layout ", tostring(o:layout()), "; its id is ", require("jiospidown.ident").router_id(cfg))
  if info.layout <= 1 then say("run `jiospidown sync upgrade` to move to layout 2 (asks before changing anything)")
  elseif info.layout >= 2 and o:layout() < 2 then LS.save_layout(cfg, 2, o.layout_file); say("now writing layout 2 rows") end
  return 0
end

local function hold_send_lock(cfg, lock)
  for _ = 1, 120 do
    local pid = tonumber((sys.readf(lock) or ""):match("%d+") or "")
    if not pid or not sys.kill(pid, 0) then sys.exec("mkdir -p " .. q(cfg.run_dir)); sys.writef(lock, tostring(sys.getpid())); return lock end
    sys.sleep(1)
  end
  return nil
end

local function sync_upgrade(a)
  local cfg, LS, c, o = sync_conn(a[2]); if not cfg then return 1 end
  local ID = require "jiospidown.ident"
  local old = a.old_rows_router or ID.router_id(cfg)
  if not ID.valid(old) then err("not a usable router id: ", tostring(old)); return 2 end
  local info, why = LS.inspect(c)
  if not info then err("cannot read the table layout: ", why); return 1 end
  say("tables: ", layout_text(info))
  if info.layout >= 2 then LS.save_layout(cfg, 2, o.layout_file); say("nothing to do") return 0 end
  local p = info.layout == 0 and { summary = { "create every table in layout 2" } } or LS.plan(info, old)
  say("The upgrade will, in one transaction:")
  for _, l in ipairs(p.summary) do say("  - ", l) end
  say("  - record layout 2 in a new meta table")
  if info.layout == 1 then
    say("Export the database first (for Turso: turso db shell <db> .dump > jiospidown-backup.sql).")
    say("Rows already in the database are labelled '", old, "'. If they came from another router, stop and pass --old-rows-router <its id>.")
  end
  if not a.yes then
    io.write("Type upgrade to continue: "); io.flush()
    local ans = io.read("*l")
    if ans ~= "upgrade" then say("nothing changed"); return 1 end
  end
  local lock = hold_send_lock(cfg, o.lock)
  if not lock then err("an upload is still running; try again in a minute"); return 1 end
  local ok, res = LS.upgrade(c, cfg, old, o.layout_file)
  if not ok then sys.remove(lock); err("upgrade failed, nothing was changed (the transaction was rolled back): ", res); return 1 end
  local n = LS.convert_queue(o.outbox, ID.router_id(cfg))
  sys.remove(lock)
  say("done: layout 2", n > 0 and (", " .. n .. " queued batch(es) rewritten") or "")
  return 0
end

local function sync_status()
  local cfg = cfgload()
  local v = require("jiospidown.sync.admin").view(cfg)
  if #v.sinks == 0 then say("Nothing leaves this router. Add a destination in Settings → Cloud sync."); return 0 end
  local KIND = { libsql = "database", webhook = "webhook", metrics = "Prometheus scrape" }
  local LVL = require("jiospidown.sync.levels").LABEL
  for i, s in ipairs(v.sinks) do
    local st = s.status or {}
    if i > 1 then say("") end
    say(s.label or s.id, "  [", s.id, "]  ", KIND[s.type] or s.type, ", ", s.enabled and "on" or "off", ", ", LVL[s.level] or s.level,
        s.migrated_from and ", moved from " .. s.migrated_from or "")
    if s.type ~= "metrics" then
      say("  last upload: ", st.last_ok and os.date("%Y-%m-%d %H:%M", st.last_ok) or "none yet",
          "; waiting: ", tostring(st.queued_rows or 0), " rows in ", tostring(st.queued_batches or 0), " batches")
      if st.err then say("  failing: ", (tostring(st.err):gsub("^%d+%s*", ""):gsub("%s+$", "")), " (retries on its own)") end
      if (st.dropped or 0) > 0 then say("  dropped: ", st.dropped, " rows while it was behind") end
    end
  end
  if not v.collector then say("The collector hasn't reported its sync status yet. It does once a minute.") end
  return 0
end

local function sync_migrate(a)
  local cfg = cfgload()
  local SK = require "jiospidown.sync.sinks"
  local r, why = SK.migrate(cfg, { dry = a.dry_run })
  if not r then err(why); return 1 end
  if r.already then say("Nothing to move: turso.env is already a destination (Turso) in the settings."); return 0 end
  say(a.dry_run and "Would add to " or "Added to ", r.where == "uci" and "/etc/config/jiospidown" or (cfg.base .. "/jiospidown.conf"), ":")
  io.write(r.text)
  if not a.dry_run then sys.writef(cfg.run_dir .. "/sync.reload", "1") end
  return 0
end

local function sync_preview(a)
  local cfg = cfgload()
  local s = sink_pick(cfg, a[2])
  local d = { id = s and s.id, type = s and s.type or "libsql", level = a.level or (s and s.level) }
  local p = require("jiospidown.sync.admin").preview(cfg, d)
  say(require("jiospidown.sync.levels").LABEL[p.level] or p.level, " (", p.level, ")", s and (", as " .. (s.label or s.id) .. " sends it") or "")
  for _, t in ipairs(p.order) do
    local x = p.tables[t]
    say(string.format("  %-8s %s%s", t, x.note == "Not sent at this level" and "not sent" or (#x.rows .. " sample rows"), x.note and x.note ~= "Not sent at this level" and (" (" .. x.note .. ")") or ""))
  end
  if not p.collector then say("No sample rows yet. The collector writes them once a minute.") end
  if p.body_sample ~= "" then say(""); say(p.body_sample) end
  return 0
end

local function sync_estimate(a)
  local cfg = cfgload()
  local s = sink_pick(cfg, a[2])
  local e = require("jiospidown.sync.admin").estimate(cfg, { id = s and s.id, type = s and s.type or "libsql", level = s and s.level })
  say(e.basis == "measured" and ("Measured over the last " .. e.hours .. " hours:") or ("Estimated from " .. e.devices .. " devices:"))
  for _, l in ipairs(require("jiospidown.sync.levels").LEVELS) do
    local x = e.levels[l]
    say(string.format("  %-22s %8d rows  %7.2f MB a day", require("jiospidown.sync.levels").LABEL[l] .. " (" .. l .. ")", x.rows_day, x.mb_day))
  end
  return 0
end

------------------------------------------------------------------ commands
local CMD = {}

function CMD.sync(a)
  if a[1] == "test" then return sync_test(a[2]) end
  if a[1] == "status" or a[1] == nil then return sync_status() end
  if a[1] == "upgrade" then return sync_upgrade(a) end
  if a[1] == "migrate" then return sync_migrate(a) end
  if a[1] == "preview" then return sync_preview(a) end
  if a[1] == "estimate" then return sync_estimate(a) end
  err("usage: jiospidown sync [status] | test [ID] | upgrade [ID] [--yes] [--old-rows-router ID] | migrate [--dry-run] | preview [ID] [--level L] | estimate [ID]"); return 2
end

function CMD.version() say("jiospidown ", version()); return 0 end

function CMD.status()
  local cfg = cfgload()
  local state = setup_state()
  local run, data = cfg.run_dir, cfg.data_dir
  local pid = tonumber((sys.readf(run .. "/collector.pid") or ""):match("%d+") or "")
  local alive = pid and sys.kill(pid, 0)
  local age = sys.age(run .. "/state.json")
  local p = port()
  local addrs, missing = listen()
  say("jiospidown ", version(), "  (settings: ", settings().path, ", profile ", tostring(cfg.profile), ")")
  say("  setup:      ", state, state ~= "complete" and "  (nothing is recorded until setup is finished: jiospidown setup)" or "")
  if alive then say("  collector:  running, pid ", tostring(pid), age and (", state written " .. age .. " s ago") or "")
  else say("  collector:  not running", state ~= "complete" and " (starts when setup is complete)" or "") end
  local server = get("server", "server") or "own"
  if server ~= "own" then say("  web:        server '", server, "' (not started by jiospidown)")
  else
    say("  web:        ", listening(p) and "listening" or "not listening", " on port ", tostring(p),
        #addrs > 0 and (" (" .. table.concat(addrs, ", ") .. ")") or "", #missing > 0 and ("; no address for: " .. table.concat(missing, ", ")) or "")
    local hp = https_port()
    if hp > 0 and has_uhttpd_tls() then
      say("  web_tls:    ", listening(hp) and "listening" or "not listening", " on HTTPS port ", tostring(hp))
    end
    local VO = require "jiospidown.voice"
    local vbin = VO.core_bin(sys, cfg)
    if vbin then
      local vst = VO.status({ sys = sys, cfg = cfg, base = BASE })
      local vc = vst.core or {}
      say("  voice_core: ", vc.running and ("running (" .. (vc.version or "?") .. ", SIP :" .. tostring(vc.sip_port) .. ", WSS :" .. tostring(vc.ws_port) .. ")") or ("installed (" .. vbin .. ", stopped)"))
    end
    for _, u in ipairs(urls()) do say("  open:       ", u) end
  end
  say("  data:       ", data, " (", tostring(sys.dirkb(data)), " kB)")
  say("  run:        ", run, " (", tostring(sys.dirkb(run)), " kB)")
  return 0
end

CMD.doctor = doctor

function CMD.setup(a)
  local p = token_path()
  if a.reset then
    local t, why = write_token(p)
    if not t then err(why); return 1 end
    set("setup", "setup", "state", "new")
    -- setup sessions claimed before the reset end with it (the new code starts over)
    require("jiospidown.setupcode").sessions_clear(cfgload().run_dir .. "/websetup")
    say("setup reset: jiospidown is back in setup mode and records nothing until setup is finished.")
    say("New setup code: ", pretty(t))
    for _, u in ipairs(urls()) do say("Open ", u, "#setup=", pretty(t)) end
    local r = restart_service()
    if r then say("service ", r) end
    return 0
  end
  if a.show_token then
    local t = read_token(p)
    if not t then err("no setup code (", setup_state() == "complete" and "setup is complete" or ("missing: " .. p), "); create one with jiospidown setup --reset"); return 1 end
    say(pretty(t)); return 0
  end
  if a.auto or a.answers or a.print_defaults or a.interactive or okexec(sys.exec("test -t 0")) then
    local cfg = cfgload()
    require("jiospidown.migrate").run(BASE, { data_dir = cfg.data_dir, key_file = cfg.key_file })
    S_cache = nil
    return require("jiospidown.setup_cli").run(a, { base = BASE, cfg = cfgload(), say = say, err = err, restart = restart_service })
  end
  local state = setup_state()
  say("  setup state: ", state)
  if state ~= "complete" then
    say("  setup code:  ", read_token(p) and ("in " .. p .. " (jiospidown setup --show-token)") or "none yet (jiospidown setup --reset)")
    for _, u in ipairs(urls()) do say("  wizard:      ", u, "setup.html") end
    say("Or set up here: jiospidown setup --auto (detected defaults), or --answers FILE (see --print-defaults).")
  end
  return 0
end

function CMD._init_token()
  if setup_state() == "complete" then return 0 end
  local p = token_path()
  if read_token(p) then return 0 end
  local t, why = write_token(p)
  if not t then err(why); return 1 end
  return 0
end

-- The shared login (plan 11.1, luci-app-jiospidown): rpcd runs this as root for a LuCI user whose
-- ACL allows it. It writes <run>/handoff/<code> (an empty file; its age is the expiry) into a
-- directory the web user owns, so api.lua (op=login {handoff}) can check and delete it.
function CMD._handoff()
  local function out(t) say(sys.json.stringify(t)) return t.error and 1 or 0 end
  local p = port()
  if setup_state() ~= "complete" then
    local t = read_token(token_path())
    if not t then return out({ error = "setup code missing: run jiospidown setup --reset", port = p }) end
    return out({ setup = true, port = p, code = t })
  end
  local cfg = cfgload()
  if (sys.readf(C.key_path(cfg)) or ""):match("^%s*$") then return out({ error = "no access key yet: run jiospidown key --new", port = p }) end
  local dir = cfg.run_dir .. "/handoff"
  local web = get("server", "user") or (settings().src == "uci" and WEB_USER or "root")
  sys.exec("mkdir -p " .. q(dir) .. " && chmod 0700 " .. q(dir))
  if web ~= "root" and user_exists(web) then sys.exec("chown " .. q(web) .. " " .. q(dir)) end
  -- old codes go (they are refused after 60 s anyway)
  for _, n in ipairs(sys.ls(dir)) do local a = sys.age(dir .. "/" .. n); if not a or a > 120 then sys.remove(dir .. "/" .. n) end end
  local c = newtoken()
  if not c then return out({ error = "no random source" }) end
  local f = sys.open(dir .. "/" .. c, "w")
  if not f then return out({ error = "cannot write " .. dir }) end
  f:close()
  return out({ port = p, code = c })
end

function CMD.geo(a)
  if a[1] == "status" then return geo_status() end
  if a[1] ~= "update" then err("usage: jiospidown geo update [--url URL] [--sha256 HEX | --no-verify] | jiospidown geo status"); return 2 end
  return geo_update(a)
end

function CMD.logs(a)
  local n = tonumber(a.n or "") or 50
  if have("logread") then
    if a.f then return okexec(sys.exec("logread -f -e jiospidown")) and 0 or 1 end
    io.write(sys.sh("logread -e jiospidown | tail -n " .. n))
  end
  local cfg = cfgload()
  local e = cfg.run_dir .. "/err.log"
  if sys.exists(e) then
    say("== ", e)
    if a.f then return okexec(sys.exec("tail -n " .. n .. " -f " .. q(e))) and 0 or 1 end
    io.write(sys.sh("tail -n " .. n .. " " .. q(e)))
  end
  return 0
end

function CMD.config()
  local cfg = cfgload()
  say(sys.json.stringify(C.public(cfg), true))
  return 0
end

function CMD.key(a)
  local cfg = cfgload()
  -- server.key_file (package installs: /etc/jiospidown/key), else <data_dir>/key (config.key_path)
  local p = a.new and (cfg.key_file or (cfg.data_dir .. "/key")) or C.key_path(cfg)
  if a.new then
    local t = newtoken(); if not t then err("no random source"); return 1 end
    sys.exec("mkdir -p " .. q(p:match("^(.*)/[^/]+$") or cfg.data_dir))
    if not sys.writef_private(p, t:sub(1, 24)) then err("cannot write ", p); return 1 end
    -- the web server reads it: group jiospidown on a package install
    if settings().src == "uci" and user_exists(WEB_USER) then sys.exec("chgrp " .. WEB_USER .. " " .. q(p) .. " && chmod 640 " .. q(p)) end
  end
  local k = sys.readf(p)
  if not k or k:match("^%s*$") then err("no access key yet (", p, "); create one with jiospidown key --new"); return 1 end
  say((k:gsub("%s", "")))
  return 0
end

function CMD.url() for _, u in ipairs(urls()) do say(u) end; return 0 end

function CMD.oneshot()
  return okexec(sys.exec("JIOSPIDOWN_ONESHOT=1 lua " .. q(BASE .. "/jiospidownd.lua"))) and 0 or 1
end

-- package removal (prerm): jiospidown's own firewall rules and RAM directory. History and settings
-- stay, so a reinstall needs no setup.
function CMD._uninstall()
  local cfg = cfgload()
  local chain = cfg.fw_chain or "JIOSPIDOWN_BLOCK"
  if chain:match("^[%w_]+$") then
    for _, t in ipairs({ "iptables", "ip6tables" }) do
      if have(t) then sys.exec(t .. " -D FORWARD -j " .. chain .. " 2>/dev/null; " .. t .. " -F " .. chain .. " 2>/dev/null; " .. t .. " -X " .. chain .. " 2>/dev/null") end
    end
  end
  if have("nft") then sys.exec("nft delete table inet jiospidown 2>/dev/null") end
  local run = cfg.run_dir
  if run:match("^/tmp/") or run:match("^/var/run/") then sys.exec("rm -rf " .. q(run)) end
  local g = sys.lstat(BASE .. "/geo.bin")
  if g and g.type == "lnk" then sys.remove(BASE .. "/geo.bin") end   -- the link `geo update` makes
  say("jiospidown removed. History in ", cfg.data_dir, " and settings in ", ETC, " and /etc/config/jiospidown are kept;")
  say("delete them by hand to remove everything: rm -rf ", cfg.data_dir, " ", ETC, " /etc/config/jiospidown")
  return 0
end

function CMD._listen()
  local a, missing = listen()
  for _, seg in ipairs(missing) do err("no address found for listen '", seg, "'") end
  for _, x in ipairs(a) do say(x, ":", port()) end
  return #a > 0 and 0 or 1
end

function CMD._listen_tls()
  local hp = https_port()
  if hp <= 0 or not has_uhttpd_tls() then return 1 end
  local a = listen()
  for _, x in ipairs(a) do say(x, ":", hp) end
  return #a > 0 and 0 or 1
end

function CMD._init_voice()
  local en = get("voice", "enabled")
  if en == "0" or en == "off" or en == "false" then return 1 end
  local cfg = cfgload()
  local VO = require "jiospidown.voice"
  local bin = VO.core_bin(sys, cfg)
  if not bin then return 1 end
  CMD._tls_cert()
  local ctx = { sys = sys, cfg = cfg, base = BASE }
  local vcfg = VO.ensure_store(ctx)
  local vstat = (cfg.run_dir or "/tmp/jiospidown") .. "/voice-core.json"
  local vcalls = (cfg.data_dir or (BASE .. "/data")) .. "/voice/calls.json"
  say(bin)
  say(vcfg)
  say(vstat)
  say(vcalls)
  return 0
end

function CMD.voice(a)
  local sub = a[1] or "status"
  local cfg = cfgload()
  local VO = require "jiospidown.voice"
  local ctx = { sys = sys, cfg = cfg, base = BASE }
  if sub == "status" then
    local vst = VO.status(ctx)
    local bin = VO.core_bin(sys, cfg)
    say("voice core: ", bin or "not installed (jiospidown voice install)")
    say("  running:  ", tostring(vst.core and vst.core.running == true))
    if vst.core and vst.core.running then
      say("  ports:    SIP :", tostring(vst.core.sip_port), ", WSS :", tostring(vst.core.ws_port), ", exts online: ", tostring(#(vst.core.registered_exts or {})))
      say("  trunk:    ", tostring((vst.core.trunk and vst.core.trunk.mode) or "none"),
          vst.core.trunk and vst.core.trunk.registered and " (registered)" or "")
    end
    return 0
  end
  if sub == "start" or sub == "stop" or sub == "restart" then
    local h = VO.handlers(ctx)
    local r, why = h.voice_core_ctl({ action = sub })
    if not r then err("voice ", sub, " failed: ", tostring(why)); return 1 end
    say("voice core ", sub, ": ok")
    return 0
  end
  if sub == "install" then
    local dest = settings().src == "uci" and "/usr/libexec/jiospidown/jio-voice-core" or (BASE .. "/jio-voice-core")
    local part = dest .. ".part"
    sys.exec("mkdir -p " .. q(dest:match("^(.*)/[^/]+$")))
    if a.file then
      if not sys.exists(a.file) then err("no such file: ", a.file); return 1 end
      sys.exec("cp " .. q(a.file) .. " " .. q(part))
    else
      local arch = (sys.sh("uname -m"):gsub("%s+$", ""))
      local tag = (arch == "aarch64" or arch == "arm64") and "linux-arm64" or (arch:match("arm") and "linux-arm" or "linux-amd64")
      local url = a.url or get("voice", "core_url") or ("https://raw.githubusercontent.com/marufagul/jiospidown/dist/jio-voice-core-" .. tag)
      say("downloading ", url, " ...")
      local r, why = fetch(url, part)
      if not okexec(r) then sys.remove(part); err("download failed", why and (": " .. why) or ""); return 1 end
    end
    local f = sys.open(part, "rb"); local magic = f and f:read(4); if f then f:close() end
    if magic ~= "\127ELF" then sys.remove(part); err("invalid executable binary (expected ELF)"); return 1 end
    if a.sha256 and a.sha256 ~= "" then
      local got = sha256(part)
      if got ~= a.sha256:lower() then sys.remove(part); err("checksum mismatch: ", tostring(got)); return 1 end
    end
    sys.exec("chmod 0755 " .. q(part))
    sys.rename(part, dest)
    VO.ensure_store(ctx)
    CMD._tls_cert()
    say("installed ", dest)
    local r = restart_service()
    if r then say("service ", r) end
    return 0
  end
  err("usage: jiospidown voice [status | install [--file PATH | --url URL] [--sha256 HEX] | start | stop | restart]")
  return 2
end

function CMD.update(a)
  local raw = os.getenv("JIOSPIDOWN_RAW") or "https://raw.githubusercontent.com/marufagul/jiospidown/dist"
  if a.url and a.url ~= "" then raw = a.url:gsub("/+$", "") end
  local cur = version()
  local vfile = "/tmp/jiospidown-upd-ver." .. tostring(sys.getuid())
  local r, why = fetch(raw .. "/VERSION", vfile)
  local latest = r and okexec(r) and (sys.readf(vfile) or ""):gsub("%s+$", "") or nil
  sys.remove(vfile)
  if not latest or not latest:match("^%d+%.%d+%.%d+$") then
    err("could not check latest version from ", raw, why and (": " .. why) or "")
    return 1
  end
  say("installed: ", cur)
  say("latest:    ", latest)
  if cur == latest and not a.force then
    say("jiospidown is already up to date.")
    return 0
  end
  if a.check then
    say("update available: run `jiospidown update` to upgrade in place (settings & history stay intact).")
    return 0
  end
  local sfile = "/tmp/jiospidown-upd-inst." .. tostring(sys.getuid())
  local sr, swhy = fetch(raw .. "/install.sh", sfile)
  local body = sr and okexec(sr) and sys.readf(sfile) or nil
  if not body or not body:match("^#!/bin/sh") then
    sys.remove(sfile)
    err("failed to download valid installer from ", raw, swhy and (": " .. swhy) or "")
    return 1
  end
  say("upgrading jiospidown ", cur, " -> ", latest, " ...")
  local rc = sys.exec("JIOSPIDOWN_RAW=" .. q(raw) .. " sh " .. q(sfile))
  sys.remove(sfile)
  if not okexec(rc) then err("upgrade failed"); return 1 end
  local cfg = cfgload()
  local VO = require "jiospidown.voice"
  if a.voice or VO.core_bin(sys, cfg) then
    say("updating jio-voice-core companion engine ...")
    CMD.voice({ "install" })
  end
  return 0
end

-- ensure a readable TLS keypair exists for the unprivileged web user (0640 root:jiospidown)
function CMD._tls_cert()
  local hp = https_port()
  if hp <= 0 or not has_uhttpd_tls() then return 1 end
  local crt, key = tls_paths()
  local function readable()
    return sys.exists(crt) and sys.exists(key) and (sys.stat(crt).size or 0) > 0 and (sys.stat(key).size or 0) > 0
  end
  if not readable() then
    local cdir = crt:match("^(.*)/[^/]+$") or ETC
    local kdir = key:match("^(.*)/[^/]+$") or ETC
    sys.exec("mkdir -p " .. q(cdir) .. " " .. q(kdir))
    local a = listen()
    local san = { "DNS:jiospidown.lan", "DNS:OpenWrt" }
    for _, x in ipairs(a) do
      local ip = x:gsub("^%[", ""):gsub("%]$", "")
      if ip:match("^%d+%.%d+%.%d+%.%d+$") or ip:find(":", 1, true) then san[#san + 1] = "IP:" .. ip end
    end
    if have("openssl") then
      local cnf = cdir .. "/.tls.cnf"
      sys.writef(cnf, "[req]\ndistinguished_name=dn\nx509_extensions=v3\nprompt=no\n[dn]\nCN=jiospidown\nO=jiospidown\n[v3]\nsubjectAltName=" .. table.concat(san, ",") .. "\nbasicConstraints=CA:false\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n")
      sys.exec("openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -days 397 -nodes -keyout " .. q(key) .. " -out " .. q(crt) .. " -config " .. q(cnf) .. " >/dev/null 2>&1")
      sys.remove(cnf)
    end
    if not readable() and have("px5g") then
      sys.exec("px5g selfsigned -ec -pkey curve:secp256r1 -days 397 -newkey ec -keyout " .. q(key) .. " -out " .. q(crt) .. " -subj '/CN=jiospidown/O=jiospidown' >/dev/null 2>&1")
    end
    if not readable() and sys.exists("/etc/uhttpd.crt") and sys.exists("/etc/uhttpd.key") then
      sys.exec("cp /etc/uhttpd.crt " .. q(crt) .. " && cp /etc/uhttpd.key " .. q(key))
    end
  end
  if not readable() then return 1 end
  local web = get("server", "user") or (settings().src == "uci" and WEB_USER or "root")
  sys.exec("chmod 0644 " .. q(crt))
  if web ~= "root" and user_exists(web) then
    local grp = sys.sh("id -gn " .. q(web)):gsub("%s+$", "")
    if grp == "" then grp = web end
    sys.exec("chgrp " .. q(grp) .. " " .. q(key) .. " && chmod 0640 " .. q(key))
  else
    sys.exec("chmod 0600 " .. q(key))
  end
  say(crt)
  say(key)
  return 0
end

function CMD._get(a)
  local sec, opt = tostring(a[1] or ""):match("^([%w_]+)%.([%w_]+)$")
  if not sec then err("usage: jiospidown _get <section>.<option>"); return 2 end
  local v = get(sec, opt)
  if v == nil then return 1 end
  say(type(v) == "table" and table.concat(v, " ") or v)
  return 0
end

local function help()
  say("usage: jiospidown <command>")
  say("  status                 service, setup state, address, directories")
  say("  doctor [--json]        what was detected on this router and what is missing")
  say("  doctor --report        a redacted report to attach to a \"Router report\" issue (--no-redact: unredacted)")
  say("  setup                  set up here (asks; --auto: detected defaults; --answers FILE; --print-defaults)")
  say("  setup [--show-token | --reset]   the one-time setup code for the browser wizard")
  say("  geo update [--url URL] [--sha256 HEX | --no-verify]   download the location database")
  say("  geo status                     which location database is in use")
  say("  voice [status|install|start|stop|restart]   local SIP & browser calling core")
  say("  update [--check] [--voice]     check or upgrade jiospidown in place")
  say("  sync [status]                  cloud sync destinations: level, last upload, queue")
  say("  sync test [ID]                 reach a destination (libSQL: show its table layout)")
  say("  sync upgrade [ID] [--yes] [--old-rows-router ID]   move libSQL tables to layout 2 (asks first)")
  say("  sync migrate [--dry-run]       move turso.env into the settings (level full, same rows)")
  say("  sync preview [ID] [--level L]  what the next batch carries at a privacy level")
  say("  sync estimate [ID]             rows and megabytes a day at each level")
  say("  logs [-f] [-n N]       recent log lines")
  say("  config                 the effective configuration")
  say("  key [--new]            the dashboard access key")
  say("  url                    the dashboard address")
  say("  oneshot                sample twice and print the state document")
  say("  version")
  return 0
end
CMD.help = help

------------------------------------------------------------------ main
local function parse(argv)
  local a = {}
  local i = 1
  while i <= #argv do
    local x = argv[i]
    if x == "--json" then a.json = true
    elseif x == "--reset" then a.reset = true
    elseif x == "--check" then a.check = true
    elseif x == "--force" then a.force = true
    elseif x == "--voice" then a.voice = true
    elseif x == "--show-token" then a.show_token = true
    elseif x == "--no-verify" then a.no_verify = true
    elseif x == "--report" then a.report = true
    elseif x == "--no-redact" then a.no_redact = true
    elseif x == "--new" then a.new = true
    elseif x == "--yes" then a.yes = true
    elseif x == "--auto" then a.auto = true
    elseif x == "--interactive" then a.interactive = true
    elseif x == "--print-defaults" then a.print_defaults = true
    elseif x == "--answers" or x == "--consent" or x == "--password-file" then a[(x:gsub("^%-+", ""):gsub("%-", "_"))] = argv[i + 1]; i = i + 1
    elseif x == "--old-rows-router" then a.old_rows_router = argv[i + 1]; i = i + 1
    elseif x == "--dry-run" then a.dry_run = true
    elseif x == "--level" then a.level = argv[i + 1]; i = i + 1
    elseif x == "-f" then a.f = true
    elseif x == "--url" or x == "--sha256" or x == "--file" or x == "-n" then a[x:gsub("^%-+", "")] = argv[i + 1]; i = i + 1
    elseif x:match("^%-") then a.bad = x
    else a[#a + 1] = x end
    i = i + 1
  end
  return a
end

local argv = {}
for i = 1, #(arg or {}) do argv[i] = arg[i] end
local name = table.remove(argv, 1) or "help"
if name == "-h" or name == "--help" then name = "help" end
local fn = CMD[(name:gsub("%-", "_"))]
local a = parse(argv)
if not fn then err("unknown command '", name, "'"); help(); os.exit(2) end
if a.bad then err("unknown option '", a.bad, "' for ", name); os.exit(2) end
os.exit(fn(a) or 0)
