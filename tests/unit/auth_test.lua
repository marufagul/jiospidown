-- auth.lua, router login (OpenWrt rpcd/ubus JSON-RPC), dashboard username+password,
-- setup draft router/key auth modes, and Settings auth_set command.
local T = ...
local AUTH = require "jiospidown.auth"
local SETUP = require "jiospidown.setup"
local S = require "jiospidown.settings"
local CMD = require "jiospidown.commands"
local json = require("jiospidown.sys").json

T.test("auth: mode, username, password validation and ubus_url parsing", function()
  T.eq(AUTH.norm_mode("router"), "router")
  T.eq(AUTH.norm_mode("luci"), "router")
  T.eq(AUTH.norm_mode("key"), "key")
  T.eq(AUTH.norm_mode("other"), nil)
  T.eq(AUTH.valid_user("root"), true)
  T.eq(AUTH.valid_user("admin.1-home"), true)
  T.eq(AUTH.valid_user(""), false)
  T.eq(AUTH.valid_user("bad user"), false)
  T.eq(AUTH.valid_pass("correcthorse1"), true)
  T.eq(AUTH.valid_pass("short"), false)
  T.eq(AUTH.valid_pass("has'quote123"), false)
  local url = AUTH.ubus_url({
    uci_show = function()
      return "uhttpd.main.listen_http='0.0.0.0:8085' '[::]:8085'\nuhttpd.main.ubus_prefix='/ubus2'\n"
    end,
  })
  T.eq(url, "http://127.0.0.1:8085/ubus2")
  T.eq(AUTH.router_available({
    getenv = function() end,
    stat = function(p) return (p == "/etc/config/rpcd" or p == "/var/run/ubus/ubus.sock") and { type = "reg" } or nil end,
  }), true)
end)

T.test("auth.verify_router verifies via ubus JSON-RPC and destroys temp session", function()
  local calls = {}
  local fake_sys = {
    uci_show = function() return "uhttpd.main.listen_http='0.0.0.0:80'\nuhttpd.main.ubus_prefix='/ubus'\n" end,
    http = function(url, o)
      calls[#calls + 1] = { url = url, body = json.parse(o.body) }
      local p = calls[#calls].body.params
      if p[3] == "login" then
        if p[4].username == "root" and p[4].password == "secret123" then
          return 200, json.stringify({ jsonrpc = "2.0", id = 1, result = { 0, { ubus_rpc_session = "sid-xyz" } } })
        end
        return 200, json.stringify({ jsonrpc = "2.0", id = 1, result = { 6 } })
      end
      return 200, json.stringify({ jsonrpc = "2.0", id = 1, result = { 0 } })
    end,
  }
  local ok, why = AUTH.verify_router(fake_sys, "root", "secret123")
  T.eq(ok, true); T.eq(why, nil)
  T.eq(#calls, 2)
  T.eq(calls[1].url, "http://127.0.0.1/ubus")
  T.eq(calls[2].body.params[1], "sid-xyz"); T.eq(calls[2].body.params[3], "destroy")

  local bad, bwhy = AUTH.verify_router(fake_sys, "root", "wrong")
  T.eq(bad, false); T.eq(bwhy, "bad_credentials")

  local down_ok, dwhy = AUTH.verify_router({
    uci_show = function() return "" end,
    http = function() return nil, "refused" end,
  }, "root", "secret123")
  T.eq(down_ok, nil); T.eq(dwhy, "unavailable")
end)

T.test("setup accepts server.auth = router and custom server.username for key mode", function()
  local d1, w1 = SETUP.clean_draft({
    topology = "router", tier = "full",
    interfaces = { { name = "wan", role = "wan", primary = true }, { name = "lan", role = "lan" } },
    storage = { data_dir = "/srv/jiospidown", mode = "flash", preset = "standard" },
    features = { dns = true, per_device_domains = false, adblock = false },
    server = { port = 9080, auth = "router", listen = { "lan" } },
  })
  T.eq(w1, nil); T.eq(d1.server.auth, "router"); T.eq(d1.server.username, nil)

  local rep = { checks = {} }
  local inv = { topology = "router", interfaces = { wan = { { name = "wan" } }, lan = { { name = "lan" } } },
                storage = { { path = "/srv/jiospidown", offered = true, warnings = {} } }, router = {} }
  local p = SETUP.plan(d1, rep, inv, { state = "new" })
  T.eq(p.valid, AUTH.router_available(require("jiospidown.sys")))

  local d2, w2 = SETUP.clean_draft({
    topology = "router", tier = "full",
    interfaces = { { name = "wan", role = "wan", primary = true }, { name = "lan", role = "lan" } },
    storage = { data_dir = "/srv/jiospidown", mode = "flash", preset = "standard" },
    features = { dns = true, per_device_domains = false, adblock = false },
    server = { port = 9080, auth = "key", username = "alice", password = "my-strong-password", listen = { "lan" } },
  })
  T.eq(w2, nil); T.eq(d2.server.auth, "key"); T.eq(d2.server.username, "alice")
  local st = SETUP.apply_config(S.load(nil, { backend = "memory" }), d2)
  T.eq(S.get(st, "server", "auth"), "key")
  T.eq(S.get(st, "server", "username"), "alice")
end)

T.test("auth_set command switches dashboard login credentials", function()
  local tmp = T.tmpdir()
  local base = tmp .. "/base"
  os.execute("mkdir -p " .. base .. "/data")
  T.writef(base .. "/jiospidown.conf", "config jiospidown 'main'\n\toption profile 'generic'\nconfig server 'server'\n\toption auth 'key'\n")
  local c, why = CMD.validate("auth_set", { mode = "key", username = "maruf", password = "supersecurepassword" })
  T.eq(why, nil); T.eq(c.username, "maruf")
  local H = AUTH.handlers({ cfg = { base = base, data_dir = base .. "/data" }, base = base })
  local res, err = H.auth_set(c)
  T.eq(err, nil); T.eq(res.ok, true)
  local mode, uname = AUTH.read_mode(base)
  T.eq(mode, "key"); T.eq(uname, "maruf")
  T.eq(T.readf(base .. "/data/key"), "supersecurepassword\n")
  os.execute("rm -rf " .. tmp)
end)

T.test("setupd.setup_apply accepts auth = router without a dashboard password", function()
  local tmp = T.tmpdir()
  local base, run, data = tmp .. "/base", tmp .. "/run", tmp .. "/data"
  os.execute("mkdir -p " .. base .. " " .. run .. "/setup " .. data)
  T.writef(base .. "/jiospidown.conf", ("config jiospidown 'main'\n\toption profile 'generic'\n\toption data_dir '%s'\n\toption run_dir '%s'\nconfig setup 'setup'\n\toption state 'new'\n"):format(data, run))
  local out = T.sh(("JIOSPIDOWN_ROUTER_AUTH_TEST=1 JIOSPIDOWN_BASE=%s lua -e '\npackage.path=\"%s/router/lib/?.lua;\"..package.path\nlocal sys=require\"jiospidown.sys\".setup{own={BASE=%q,RUN=%q,DATA=%q}}\nlocal SD=require\"jiospidown.setupd\"\nlocal C=require\"jiospidown.config\".load{base=%q,quick=true}\nlocal probes=function() return { net = { topology = function() return { wan = { id=\"wan\", ifname=\"wan\" }, segments = { { id=\"lan\", ifname=\"lan\", role=\"lan\" } } } end }, storage = { candidates = function() return { { path=%q, kind=\"flash\", free=100e6, total=200e6, persistent=true, rw=true, at_boot=true } } end } } end\nlocal H=SD.handlers{cfg=C,base=%q,run=%q,report=function() return {checks={}} end,probes=probes}\nlocal S=require\"jiospidown.setup\"\nlocal d=S.clean_draft{topology=\"router\",tier=\"full\",interfaces={{name=\"wan\",role=\"wan\",primary=true},{name=\"lan\",role=\"lan\"}},storage={data_dir=%q,mode=\"flash\",preset=\"standard\"},features={dns=false,per_device_domains=false,adblock=false},server={port=9080,auth=\"router\",listen={\"lan\"}}}\nlocal pub,why=H.setup_apply{job=\"abcdef12\",draft=d,consents={},schedule={}}\nprint(\"ok=\"..tostring(pub and pub.ok)..\" why=\"..tostring(why))\n' 2>&1"):format(base, T.ROOT, base, run, data, base, data, base, run, data))
  T.match(out, "ok=true why=nil")
  T.eq(require("jiospidown.auth").read_mode(base), "router")
  T.ok((T.readf(data .. "/key") or ""):match("%x+"), "signing key generated")
  os.execute("rm -rf " .. tmp)
end)
