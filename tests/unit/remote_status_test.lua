-- lib/jiospidown/remote_status.lua: the read-only Tailscale / Cloudflare Tunnel status behind the
-- Settings card (plan 17.5). Recorded command output goes through a fake sys; nothing secret
-- (auth URLs, tunnel tokens on cloudflared's command line) may reach the answer.
local T = ...
local RS = require "jiospidown.remote_status"
local json = require "luci.jsonc"

local TS_RUNNING = [[{
  "Version": "1.80.3-t5d2c1a8b4",
  "BackendState": "Running",
  "AuthURL": "",
  "TailscaleIPs": ["100.101.102.103", "fd7a:115c:a1e0::1"],
  "Self": { "ID": "n123", "HostName": "home-router", "DNSName": "home-router.tail1234.ts.net.",
            "TailscaleIPs": ["100.101.102.103", "fd7a:115c:a1e0::1"], "Online": true },
  "CurrentTailnet": { "Name": "someone@example.com", "MagicDNSSuffix": "tail1234.ts.net" }
}]]
local TS_LOGIN = [[{ "Version": "1.80.3", "BackendState": "NeedsLogin",
  "AuthURL": "https://login.tailscale.com/a/abcdef0123456789", "Self": { "DNSName": "" } }]]
local CF_METRICS = [[# HELP build_info Build and version information
# TYPE build_info gauge
build_info{goversion="go1.22.5",revision="2025-01-01",type="",version="2025.1.0"} 1
# HELP cloudflared_tunnel_ha_connections Number of active ha connections
# TYPE cloudflared_tunnel_ha_connections gauge
cloudflared_tunnel_ha_connections 4
]]

-- a fake sys answering from tables; cmds records what was run
local function fake(t)
  local cmds = {}
  return {
    json = { parse = json.parse, stringify = json.stringify },
    exists = function(p) return t.files[p] ~= nil end,
    readf = function(p) return t.files[p] end,
    sh = function(c) cmds[#cmds + 1] = c; for pat, out in pairs(t.cmds) do if c:find(pat, 1, true) then return out end end; return "" end,
  }, cmds
end

T.test("remote_status: tailscale status parser", function()
  local r = RS.parse_tailscale(TS_RUNNING, json)
  T.same(r, { state = "Running", version = "1.80.3", name = "home-router.tail1234.ts.net", ip4 = "100.101.102.103", ip6 = "fd7a:115c:a1e0::1" })
  local l = RS.parse_tailscale(TS_LOGIN, json)
  T.eq(l.state, "NeedsLogin"); T.eq(l.name, nil)
  T.ok(not json.stringify(l):find("login.tailscale", 1, true), "no auth URL")
  T.eq(RS.parse_tailscale("not json", json), nil)
  T.eq(RS.parse_tailscale('{"BackendState":"<script>"}', json).state, nil, "unknown states are dropped")
end)

T.test("remote_status: cloudflared metrics parser", function()
  T.same(RS.parse_cf_metrics(CF_METRICS), { connections = 4, version = "2025.1.0" })
  T.same(RS.parse_cf_metrics("cloudflared_tunnel_ha_connections 0\n"), { connections = 0 })
  T.eq(RS.parse_cf_metrics("<html>not metrics</html>"), nil)
  T.eq(RS.parse_cf_metrics(""), nil)
end)

T.test("remote_status: nothing installed", function()
  local sys = fake({ files = {}, cmds = {} })
  local r = RS.read(sys)
  T.same(r, { managed = false, tailscale = { installed = false, running = false }, cloudflare = { installed = false, running = false } })
end)

T.test("remote_status: both running, set up outside jiospidown", function()
  local token = "eyJhIjoiMTIzNDU2Nzg5MGFiY2RlZiIsInQiOiJ0dW5uZWwtaWQiLCJzIjoic2VjcmV0In0="
  local sys, cmds = fake({
    files = { ["/usr/sbin/tailscale"] = "", ["/usr/bin/cloudflared"] = "",
              ["/proc/812/status"] = "Name:\ttailscaled\nVmRSS:\t   24576 kB\n",
              ["/proc/905/status"] = "Name:\tcloudflared\nVmRSS:\t   30112 kB\n",
              ["/proc/905/cmdline"] = "cloudflared\0tunnel\0run\0--token\0" .. token },
    cmds = { ["pidof tailscaled"] = "812\n", ["pidof cloudflared"] = "905\n",
             ["tailscale status --json"] = TS_RUNNING, ["127.0.0.1:20241/metrics"] = CF_METRICS },
  })
  local r = RS.read(sys)
  T.eq(r.managed, false)
  T.same(r.tailscale, { installed = true, running = true, rss_kb = 24576, state = "Running", version = "1.80.3",
                        name = "home-router.tail1234.ts.net", ip4 = "100.101.102.103", ip6 = "fd7a:115c:a1e0::1" })
  T.same(r.cloudflare, { installed = true, running = true, rss_kb = 30112, connections = 4, version = "2025.1.0" })
  local s = json.stringify(r)
  T.ok(not s:find(token, 1, true) and not s:find("--token", 1, true), "no command line, no token")
  T.ok(not s:find("example.com", 1, true), "no tailnet owner")
  for _, c in ipairs(cmds) do T.ok(not c:find("cmdline", 1, true), "never reads a command line: " .. c) end
end)

T.test("remote_status: installed but stopped; metrics on another port", function()
  local sys = fake({ files = { ["/usr/sbin/tailscale"] = "", ["/usr/bin/cloudflared"] = "", ["/proc/905/status"] = "VmRSS: 1000 kB\n" },
                     cmds = { ["pidof cloudflared"] = "905\n", ["127.0.0.1:20243/metrics"] = CF_METRICS } })
  local r = RS.read(sys)
  T.same(r.tailscale, { installed = true, running = false })
  T.eq(r.cloudflare.connections, 4, "found on 20243")
  local r2 = RS.read(fake({ files = { ["/usr/bin/cloudflared"] = "", ["/proc/905/status"] = "VmRSS: 1000 kB\n" },
                            cmds = { ["pidof cloudflared"] = "905\n", ["10.0.0.1:9000/metrics"] = CF_METRICS } }), { metrics = "10.0.0.1:9000" })
  T.eq(r2.cloudflare.connections, 4, "the configured metrics address first")
  local r3 = RS.read(fake({ files = { ["/proc/905/status"] = "VmRSS: 1000 kB\n" }, cmds = { ["pidof cloudflared"] = "905\n" } }), { metrics = "x;reboot" })
  T.same(r3.cloudflare, { installed = true, running = true, rss_kb = 1000 }, "a bad metrics address is ignored; no metrics, no count")
end)

T.test("remote_status: api.lua op=remote answers with the key only", function()
  local tmp = T.tmpdir()
  os.execute("mkdir -p " .. tmp .. "/base/data " .. tmp .. "/run")
  T.writef(tmp .. "/base/jiospidown.conf", "config jiospidown 'main'\n\toption run_dir '" .. tmp .. "/run'\n")
  T.writef(tmp .. "/base/data/key", "k3y\n")
  local function call(ck)
    return T.sh("env -i PATH=$PATH JIOSPIDOWN_BASE=" .. tmp .. "/base REQUEST_METHOD=GET QUERY_STRING=op=remote HTTP_COOKIE=" .. ck .. " lua " .. T.ROOT .. "/router/api.lua 2>&1")
  end
  T.match(call("jiospidown_key=nope"), "^Status: 401")
  local out = call("jiospidown_key=k3y")
  T.match(out, "^Status: 200 OK")
  local j = json.parse(out:match("\r\n\r\n(.*)$"))
  T.eq(j.managed, false)
  T.eq(type(j.tailscale.installed), "boolean"); T.eq(type(j.cloudflare.running), "boolean")
  os.execute("rm -rf " .. tmp)
end)
