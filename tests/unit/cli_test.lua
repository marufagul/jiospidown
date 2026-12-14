-- router/cli.lua (the `jiospidown` command) against a temporary tarball-style install: settings in
-- <base>/jiospidown.conf (the test images have no /etc/config/jiospidown), no service to restart.
local T = ...
local REPO = T.ROOT
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local CONF = [[
# test settings
config jiospidown 'main'
	option profile 'generic'
	option run_dir '%s/run'

config setup 'setup'                   # comment kept
	option state 'new'

config server 'server'
	option port '9099'
	list listen '127.0.0.1'
	list listen '::1'
]]

local function base(conf)
  local d = T.tmpdir()
  os.execute("cp -R " .. q(REPO .. "/router/lib") .. " " .. q(d .. "/lib") .. " && mkdir -p " .. q(d .. "/run"))
  T.writef(d .. "/jiospidown.conf", (conf or CONF):format(d))
  return d
end
-- run the CLI; returns stdout+stderr and the exit code
local function cli(d, args)
  local o = T.sh("cd " .. q(d) .. " && JIOSPIDOWN_BASE=" .. q(d) .. " lua " .. q(REPO .. "/router/cli.lua") .. " " .. args .. " 2>&1; echo \"rc=$?\"")
  local rc = tonumber(o:match("rc=(%d+)%s*$"))
  return (o:gsub("rc=%d+%s*$", "")), rc
end

T.test("_get and _listen read jiospidown.conf (literal IPv4 and IPv6 addresses)", function()
  local d = base()
  T.eq(cli(d, "_get server.port"), "9099\n")
  local _, rc = cli(d, "_get server.nothing"); T.eq(rc, 1)
  local o, rc2 = cli(d, "_listen")
  T.eq(rc2, 0); T.eq(o, "127.0.0.1:9099\n[::1]:9099\n")
  T.eq(cli(d, "url"), "http://127.0.0.1:9099/\nhttp://[::1]:9099/\n")
end)

T.test("_listen: an interface with no address is reported, not guessed", function()
  local d = base(CONF:gsub("list listen '127.0.0.1'\n\tlist listen '::1'", "list listen 'nosuch0'"))
  local o, rc = cli(d, "_listen")
  T.eq(rc, 1); T.match(o, "no address found for listen 'nosuch0'")
  local o2 = cli(d, "_listen")
  T.ok(not o2:find(":9099", 1, true), "no address printed")
end)

T.test("_listen: a device name (the wizard's \"Use as\" on a port) gives that device's address", function()
  local d = base(CONF:gsub("list listen '127.0.0.1'\n\tlist listen '::1'", "list listen 'lo'"))
  local o, rc = cli(d, "_listen")
  T.eq(rc, 0); T.eq(o, "127.0.0.1:9099\n")
end)

T.test("setup code: created once, mode 600, shown, reset; state edited in place", function()
  local d = base()
  local tok = d .. "/data/setup-token"
  local _, rc = cli(d, "_init-token"); T.eq(rc, 0)
  local t1 = (T.readf(tok) or ""):match("^([0-9A-HJKMNP-TV-Z]+)\n$")
  T.ok(t1 and #t1 == 26, "128-bit code, 26 Crockford base32 characters")
  T.eq(T.sh("ls -l " .. q(tok) .. " | cut -c1-10"), "-rw-------\n")
  cli(d, "_init-token")
  T.eq(T.readf(tok), t1 .. "\n", "not replaced while one exists")
  local SC = require "jiospidown.setupcode"
  T.eq(cli(d, "setup --show-token"), SC.pretty(t1) .. "\n", "printed lower case in groups of five")
  local o = cli(d, "setup")   -- no terminal: the state and where to go
  T.match(o, "setup state: new"); T.match(o, "jiospidown setup %-%-auto")
  -- finish setup by hand, then reset
  T.writef(d .. "/jiospidown.conf", T.readf(d .. "/jiospidown.conf"):gsub("option state 'new'", "option state 'complete'"))
  T.match(cli(d, "setup"), "setup state: complete")
  -- a wizard session claimed with the old code (12 h) ends with the reset
  os.execute("mkdir -p " .. q(d .. "/run/websetup"))
  local sid = SC.session_new(d .. "/run/websetup"); T.ok(SC.session_ok(d .. "/run/websetup", sid))
  local o2, rc2 = cli(d, "setup --reset")
  T.eq(rc2, 0); T.match(o2, "back in setup mode")
  T.ok(not SC.session_ok(d .. "/run/websetup", sid), "the reset ends setup sessions")
  local t2 = SC.read(tok)
  T.ok(t2 and t2 ~= t1, "new code")
  T.ok(o2:find("#setup=" .. SC.pretty(t2), 1, true), o2)
  local conf = T.readf(d .. "/jiospidown.conf")
  T.match(conf, "config setup 'setup'                   # comment kept\n\toption state 'new'\n", "edited in place, comments kept")
  T.match(conf, "^# test settings\n")
end)

T.test("setup --reset without a setup section adds one; no section means an existing install (complete)", function()
  local d = base("config jiospidown 'main'\n\toption run_dir '%s/run'\n")
  T.match(cli(d, "setup"), "setup state: complete")
  local _, rc = cli(d, "_init-token"); T.eq(rc, 0)
  T.eq(T.readf(d .. "/data/setup-token"), nil, "no code for a complete install")
  cli(d, "setup --reset")
  T.match(T.readf(d .. "/jiospidown.conf"), "config setup 'setup'\n\toption state 'new'\n$")
end)

T.test("version, key, unknown commands and options", function()
  local d = base()
  T.eq(cli(d, "version"), "jiospidown dev\n")
  T.writef(d .. "/VERSION", "0.6.0-r1\n")
  T.eq(cli(d, "version"), "jiospidown 0.6.0-r1\n")
  local _, rc = cli(d, "key"); T.eq(rc, 1)
  local k = cli(d, "key --new"):match("^(%x+)\n$")
  T.ok(k and #k == 24, "24 hex characters, as install.sh makes them")
  T.eq(cli(d, "key"), k .. "\n")
  local _, r2 = cli(d, "frobnicate"); T.eq(r2, 2)
  local _, r3 = cli(d, "status --bogus"); T.eq(r3, 2)
  T.match(cli(d, "help"), "doctor %[%-%-json%]")
end)

T.test("status runs with nothing started", function()
  local d = base()
  local o, rc = cli(d, "status")
  T.eq(rc, 0)
  T.match(o, "setup:      new"); T.match(o, "collector:  not running %(starts when setup is complete%)")
  T.match(o, "open:       http://127.0.0.1:9099/")
end)

T.test("doctor: clear message and basic checks while lib/jiospidown/doctor.lua is missing", function()
  local d = base()
  os.remove(d .. "/lib/jiospidown/doctor.lua")
  local o = cli(d, "doctor")
  T.match(o, "detection engine %(lib/jiospidown/doctor.lua%) is not part of this build yet")
  T.match(o, "basic checks:"); T.match(o, "ok%s+lua%s+Lua 5.1")
end)

T.test("doctor: renders a report from doctor.run() (plan 16.9 shape) and --json", function()
  local d = base()
  T.writef(d .. "/lib/jiospidown/doctor.lua", [[
local M = {}
function M.run(ctx)
  assert(ctx.cfg and ctx.sys, "ctx")
  return { v = 1, router = { model = "Test Router", release = "OpenWrt 25.12.6", profile = { id = "generic", confidence = "generic" } },
           topology = "router", tier = "full",
           checks = { { id = "wifi.stations", status = "ok", summary = "Reading 2 devices." },
                      { id = "capture.tool", status = "unavailable", summary = "Packet capture needs tcpdump.",
                        fix = { text = "Install it.", cmd = "apk add tcpdump-mini" } } } }
end
return M
]])
  local o, rc = cli(d, "doctor")
  T.eq(rc, 1, "a missing capability is a non-zero exit")
  T.match(o, "Router:   Test Router, OpenWrt 25.12.6")
  T.match(o, "ok%s+wifi.stations%s+Reading 2 devices.")
  T.match(o, "missing%s+capture.tool%s+Packet capture needs tcpdump.")
  T.match(o, "fix: Install it."); T.match(o, "apk add tcpdump%-mini")
  local j = cli(d, "doctor --json")
  T.eq(require("jiospidown.sys").json.parse(j).router.model, "Test Router")
end)

T.test("doctor: the real engine runs against this system and prints a report", function()
  local d = base()
  local o = cli(d, "doctor")
  T.no_match = T.no_match or function(a, pat) assert(not tostring(a):find(pat), "unexpected " .. pat) end
  T.no_match(o, "basic checks"); T.no_match(o, "doctor failed")
  local j = cli(d, "doctor --json")
  local rep = require("jiospidown.sys").json.parse(j)
  T.eq(type(rep.checks), "table", "report has checks")
end)

T.test("doctor: a doctor.lua that fails to load is reported, basic checks still run", function()
  local d = base()
  T.writef(d .. "/lib/jiospidown/doctor.lua", "error('half written')\n")
  local o = cli(d, "doctor")
  T.match(o, "detection engine failed to load"); T.match(o, "basic checks:")
end)

T.test("_handoff: the setup code during setup, then a one-time sign-in code api.lua accepts", function()
  local d = base()
  local json = require "luci.jsonc"
  cli(d, "_init-token")
  local o, rc = cli(d, "_handoff")
  local j = json.parse(o)
  T.eq(rc, 0); T.eq(j.setup, true); T.eq(j.port, 9099)
  T.eq(j.code .. "\n", T.readf(d .. "/data/setup-token"), "the setup code, for the wizard")
  -- setup finished: no key yet, then a key
  T.writef(d .. "/jiospidown.conf", (T.readf(d .. "/jiospidown.conf"):gsub("option state 'new'", "option state 'complete'")))
  o, rc = cli(d, "_handoff")
  T.eq(rc, 1); T.match(json.parse(o).error, "no access key")
  cli(d, "key --new")
  o, rc = cli(d, "_handoff")
  j = json.parse(o)
  T.eq(rc, 0); T.eq(j.port, 9099); T.match(j.code, "^%x+$"); T.eq(#j.code, 32)
  T.ok(T.readf(d .. "/run/handoff/" .. j.code), "code file written")
  T.eq(T.sh("ls -ld " .. q(d .. "/run/handoff") .. " | cut -c1-10"), "drwx------\n")
  local login = T.sh("cd " .. q(d) .. " && echo '{\"handoff\":\"" .. j.code .. "\"}' > body && env -i PATH=$PATH JIOSPIDOWN_BASE=" .. q(d) ..
    " REQUEST_METHOD=POST QUERY_STRING=op=login HTTP_X_JIOSPIDOWN=1 CONTENT_LENGTH=" .. (#j.code + 15) .. " lua " .. q(REPO .. "/router/api.lua") .. " < body")
  T.match(login, "^Status: 200 OK"); T.match(login, "HttpOnly")
  T.eq(T.readf(d .. "/run/handoff/" .. j.code), nil, "used once")
end)

T.test("update --check compares local VERSION against remote dist VERSION", function()
  local d = base()
  local bin = d .. "/fbin"
  os.execute("mkdir -p " .. q(bin))
  T.writef(bin .. "/uclient-fetch", "#!/bin/sh\nout=''\nwhile [ $# -gt 0 ]; do case \"$1\" in -O) out=$2; shift ;; esac; shift; done\necho '9.9.9' > \"$out\"\n")
  os.execute("chmod +x " .. q(bin .. "/uclient-fetch"))
  local o = T.sh("cd " .. q(d) .. " && JIOSPIDOWN_BASE=" .. q(d) .. " JIOSPIDOWN_FETCH_PATH=" .. q(bin) ..
    " lua " .. q(REPO .. "/router/cli.lua") .. " update --check 2>&1; echo \"rc=$?\"")
  T.eq(tonumber(o:match("rc=(%d+)%s*$")), 0)
  T.match(o, "latest:%s+9%.9%.9")
  T.match(o, "update available")
end)
