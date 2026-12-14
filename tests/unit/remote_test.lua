-- lib/jiospidown/remote/*: the pure parts of guided remote access (phase 10): `tailscale status`, cloudflared metrics, tunnel tokens, the Access check's verdicts,
-- log masking, plans and consents, the firewall zone, the pinned static build, spool validation.
local T = ...
local json = require "luci.jsonc"
local C = require "jiospidown.remote.common"
local TS = require "jiospidown.remote.tailscale"
local CF = require "jiospidown.remote.cloudflare"
local V = require "jiospidown.remote.verify"
local PINS = require "jiospidown.remote.pins"
local CMD = require "jiospidown.commands"

local SB = require "sandbox"
local b64, TOKEN = SB.b64, SB.TOKEN

T.test("remote: meminfo, networks", function()
  local m = C.parse_meminfo("MemTotal:  60000 kB\nMemAvailable:  20000 kB\n")
  T.eq(m.total_kb, 60000); T.eq(m.avail_kb, 20000)
  T.ok(m.total_kb < C.MIN_RAM_KB, "under the install floor")
  T.eq(C.network_of("192.168.1.1/24"), "192.168.1.0/24")
  T.eq(C.network_of("10.1.2.3/16"), "10.1.0.0/16")
  T.eq(C.network_of("nope"), nil)
end)

T.test("remote: tailscale status parser keeps the auth link only for jiospidown's own install", function()
  local login = '{ "Version": "1.80.3-tfake", "BackendState": "NeedsLogin", "AuthURL": "https://login.tailscale.com/a/fake0123456789", "Self": { "DNSName": "", "HostName": "home-router" } }'
  T.eq(TS.parse_status(login, json, false).auth_url, nil)
  T.eq(TS.parse_status(login, json, true).auth_url, "https://login.tailscale.com/a/fake0123456789")
  T.eq(TS.parse_status(login, json, true).backend, "NeedsLogin")
  local evil = '{ "BackendState": "NeedsLogin", "AuthURL": "https://evil.example/a/x" }'
  T.eq(TS.parse_status(evil, json, true).auth_url, nil, "only login.tailscale.com links")
  local run = TS.parse_status('{ "Version": "1.80.3", "BackendState": "Running", "Self": { "DNSName": "home-router.tail1234.ts.net.", "HostName": "home-router", "TailscaleIPs": ["100.101.102.103", "fd7a:115c:a1e0::1"], "AllowedIPs": ["100.101.102.103/32", "192.168.1.0/24"] } }', json, true)
  T.eq(run.dns_name, "home-router.tail1234.ts.net"); T.eq(run.ip4, "100.101.102.103"); T.eq(run.ip6, "fd7a:115c:a1e0::1")
  T.ok(run.allowed["192.168.1.0/24"]); T.eq(run.version, "1.80.3")
  T.eq(TS.parse_status("not json", json, true), nil)
end)

T.test("remote: tunnel tokens", function()
  T.ok(CF.valid_token(TOKEN), "fixture token")
  T.ok(not CF.valid_token("eyJhIjoiYiJ9"), "too short")
  T.ok(not CF.valid_token(TOKEN .. " ; rm -rf /"), "shell characters")
  T.ok(not CF.valid_token(b64('{"x":"' .. string.rep("y", 80) .. '"}')), "no a/t/s fields")
  T.ok(not CF.valid_token(nil))
  T.match(CF.b64decode(TOKEN), '"t":"00000000')
end)

T.test("remote: cloudflared metrics", function()
  local m = CF.parse_metrics('# TYPE build_info gauge\nbuild_info{goversion="go1.22.5",revision="x",type="",version="2026.11.2"} 1\ncloudflared_tunnel_ha_connections 4\n')
  T.eq(m.connections, 4); T.eq(m.version, "2026.11.2")
  T.eq(CF.parse_metrics("<html>nope</html>"), nil)
  T.eq(CF.parse_metrics("build_info{version=\"2026.1.0\"} 1\n").connections, nil)
end)

T.test("remote: Access verdicts", function()
  local n = "0123456789abcdef0123456789abcdef"
  T.eq(V.classify({ status = 302, location = "https://team.cloudflareaccess.com/cdn-cgi/access/login/x" }, n).result, "verified")
  T.eq(V.classify({ status = 302, location = "https://elsewhere.example/" }, n).result, "unknown")
  T.eq(V.classify({ status = 200, body = '{"jiospidown_probe":"' .. n .. '"}' }, n).result, "exposed")
  T.eq(V.classify({ status = 200, body = "<title>Sign in ・ Cloudflare Access</title>" }, n).result, "verified", "uclient-fetch lands on the login page")
  T.eq(V.classify({ status = 530, body = "error code: 1033" }, n).result, "unreachable")
  T.eq(V.classify({ status = 502 }, n).result, "unreachable")
  T.eq(V.classify({ err = "dns" }, n).result, "unreachable")
  T.eq(V.classify({ status = 403, body = "Access denied ... cloudflareaccess" }, n).result, "verified")
  T.eq(V.classify({ status = 200, body = "<html>jiospidown</html>" }, n).result, "unknown")
  T.ok(V.valid_host("router.example.com")); T.ok(not V.valid_host("x.trycloudflare.com"))
  T.ok(not V.valid_host("bad host.com")); T.ok(not V.valid_host("a..b.com")); T.ok(not V.valid_host("localhost"))
  local st, loc = V.parse_curl_head("HTTP/2 302 \r\nlocation: https://t.cloudflareaccess.com/x\r\n\r\nHTTP/2 200 \r\n\r\n")
  T.eq(st, 302); T.eq(loc, "https://t.cloudflareaccess.com/x")
  T.eq(select(2, V.parse_uclient("Failed to resolve host", 4)), "dns")
  T.eq(V.parse_uclient("HTTP error 403", 8), 403)
end)

T.test("remote: log masking", function()
  local line = "To authenticate, visit: https://login.tailscale.com/a/abc123def tskey-auth-kAbC-123 token=" .. TOKEN ..
    " nodekey:0123456789abcdef someone@example.com " .. string.rep("ab", 20)
  local m = C.mask(line)
  for _, bad in ipairs({ "abc123def", "kAbC", TOKEN:sub(1, 20), "0123456789abcdef", "someone@", string.rep("ab", 20) }) do
    T.ok(not m:find(bad, 1, true), "masked: " .. bad)
  end
  T.ok(not C.mask("INF Starting tunnel " .. TOKEN):find(TOKEN:sub(4, 30), 1, true))
end)

T.test("remote: tailscale plan asks consent for install, routes and the firewall zone", function()
  local chk = { install = { download_bytes = 10 * 1048576, installed_bytes = 28 * 1048576, packages = {} }, installed = false,
                lan_routes = { "192.168.1.0/24" }, dropbear = { ports = { 22 }, ifaces = {} } }
  local p = TS.plan({}, { dashboard = true }, chk)
  T.same(p.consents, { "install" })
  p = TS.plan({}, { dashboard = true, ssh = true, routes = true }, chk)
  T.same(p.consents, { "install", "routes", "fw_zone" })
  local txt, tech = "", ""
  for _, a in ipairs(p.actions) do txt = txt .. a.text .. "\n" .. a.impact .. "\n"; tech = tech .. (a.tech or "") .. "\n" end
  T.match(txt, "Downloads 10 MB"); T.match(txt, "192%.168%.1%.0/24")
  -- service and file names stay in the details (tech), never in the sentences
  T.match(tech, "jiospidown_ts"); T.match(tech, "accept%-dns=false")
  for _, bad in ipairs({ "tailscale0", "jiospidown_ts", "accept%-dns", "tailscale serve", "%f[%w]tailscale%f[^%w]" }) do T.ok(not txt:find(bad), "plain sentences: " .. bad) end
  T.ok(TS.needs_zone({ dashboard = true, expose = "bind" })); T.ok(not TS.needs_zone({ dashboard = true }))
  p = TS.plan({}, { ssh = true }, { installed = true, dropbear = { ports = { 2222 }, ifaces = { "lan" } } })
  T.same(p.consents, { "fw_zone" })
  local ssh; for _, a in ipairs(p.actions) do if a.id == "ssh" then ssh = a end end
  T.match(ssh.tech, "2222"); T.match(ssh.impact, "only listens on lan")
end)

T.test("remote: the firewall zone lets in only what was chosen", function()
  local c = table.concat(TS.zone_cmds({ ssh = true, dashboard = true }, { 22 }, 9080), "\n")
  T.match(c, "jiospidown_ts%.input='REJECT'"); T.match(c, "jiospidown_ts%.forward='REJECT'"); T.match(c, "device='tailscale0'")
  T.match(c, "jiospidown_ts_ssh%.dest_port='22'")
  T.ok(not c:find("_dash.dest_port", 1, true), "serve needs no dashboard rule")
  T.ok(not c:find("_lan=forwarding", 1, true), "no LAN forwarding without routes")
  c = table.concat(TS.zone_cmds({ dashboard = true, expose = "bind", routes = true }, { 22 }, 9080), "\n")
  T.match(c, "jiospidown_ts_dash%.dest_port='9080'"); T.match(c, "jiospidown_ts_lan%.dest='lan'")
  T.ok(not c:find("_ssh.dest_port", 1, true))
  for _, x in ipairs(TS.zone_remove_cmds()) do T.ok(x:find("jiospidown_ts", 1, true) or x:find("commit", 1, true), "removes only its own: " .. x) end
  T.eq(TS.up_flags({ routes = true }, { "192.168.1.0/24" }), "--reset --accept-dns=false --advertise-routes=192.168.1.0/24")
  T.eq(TS.up_flags({}, { "192.168.1.0/24" }), "--reset --accept-dns=false")
end)

T.test("remote: cloudflare plan", function()
  local p = CF.plan({}, { hostname = "router.example.com" }, { installed = false, install = { source = "static", version = PINS.VERSION, arch = "arm64", download_bytes = 37820665 } })
  T.same(p.consents, { "install" })
  local txt, tech = "", ""
  for _, a in ipairs(p.actions) do txt = txt .. a.text .. "\n" .. a.impact .. "\n"; tech = tech .. (a.tech or "") .. "\n" end
  T.match(tech, "SHA%-256"); T.match(txt, "router%.example%.com"); T.match(tech, "jiospidown%-tunnel")
  for _, bad in ipairs({ "cloudflared", "jiospidown%-tunnel", "GOMEMLIMIT" }) do T.ok(not txt:find(bad), "plain sentences: " .. bad) end
  T.same(CF.plan({}, {}, { installed = true }).consents, {})
end)

T.test("remote: pinned static cloudflared builds", function()
  T.eq(PINS.pick("aarch64").arch, "arm64"); T.eq(PINS.pick("armv7l").arch, "arm"); T.eq(PINS.pick("x86_64").arch, "amd64")
  T.eq(PINS.pick("mips"), nil); T.eq(PINS.pick("mipsel"), nil)
  for arch, f in pairs(PINS.FILES) do T.ok(f.sha256:match("^%x+$") and #f.sha256 == 64, arch .. " sha256"); T.ok(f.size > 1e7, arch .. " size") end
  T.match(PINS.pick("aarch64").url, "^https://github%.com/cloudflare/cloudflared/releases/download/" .. PINS.VERSION:gsub("%.", "%%.") .. "/cloudflared%-linux%-arm64$")
end)

T.test("remote: the remote actions validate their arguments", function()
  T.ok(CMD.validate("remote_apply", { kind = "tailscale", options = { dashboard = true, ssh = false }, consents = { "install" } }))
  T.ok(not CMD.validate("remote_apply", { kind = "zerotier" }), "unknown kind")
  T.ok(not CMD.validate("remote_apply", { kind = "tailscale", consents = { "everything" } }), "unknown consent")
  T.ok(not CMD.validate("remote_apply", { kind = "cloudflare", token = "abc; reboot" }), "token characters")
  T.ok(not CMD.validate("remote_apply", { kind = "tailscale", options = { expose = "public" } }), "expose")
  T.ok(CMD.validate("remote_job", { kind = "cloudflare", verb = "run_anyway" }))
  T.ok(not CMD.validate("remote_job", { kind = "cloudflare", verb = "rm" }), "verb")
  T.ok(CMD.validate("remote_authkey", { kind = "tailscale", job = "abc-1", authkey = "tskey-auth-abc123" }))
  T.ok(not CMD.validate("remote_authkey", { kind = "tailscale", job = "../x", authkey = "tskey-auth-abc123" }), "job id")
  T.ok(CMD.validate("remote_logs", { kind = "tailscale" }))
end)


T.test("remote: every refusal has a plain sentence", function()
  for _, w in ipairs({ "vendor_firmware", "low_memory", "clock", "no_space", "offline", "no_pkg", "no_pkg_manager", "no_tun", "no_build" }) do
    for _, k in ipairs({ "tailscale", "cloudflare", "wireguard" }) do
      local t = C.why_text(k, w, { install = { installed_bytes = 30e6 } })
      T.match(t, "^%u", w); T.match(t, "%.$", w)
      T.ok(not t:find("cloudflared", 1, true) and not (w:find("_") and t:find(w, 1, true)), w .. ": no ids")
    end
  end
end)

T.test("remote: wireguard CGNAT detection, dump parser, and client config", function()
  local WG = require "jiospidown.remote.wireguard"
  T.eq(WG.ORIGIN.author, "marufagul")
  T.eq(WG.IFACE, "wg_home")
  T.ok(WG.is_cgnat4("100.64.0.1"))
  T.ok(WG.is_cgnat4("100.127.10.5"))
  T.ok(WG.is_cgnat4("192.168.1.2"))
  T.ok(not WG.is_cgnat4("100.63.255.254"))
  T.ok(not WG.is_cgnat4("203.0.113.10"))

  local dump = table.concat({
    "priv\tsrvpub123\t51820\toff",
    "peerpub123\tpsk123\t1.2.3.4:54321\t10.66.66.2/32,fd66:66:66::2/128\t1700000000\t1200\t3400\t25",
  }, "\n")
  local parsed = WG.parse_dump(dump)
  T.eq(parsed.iface.public_key, "srvpub123")
  T.eq(parsed.iface.listen_port, 51820)
  T.eq(parsed.peers["peerpub123"].rx_bytes, 1200)
  T.eq(parsed.peers["peerpub123"].tx_bytes, 3400)

  local conf6 = WG.client_conf({
    client_priv = "CPRIV", ip4 = "10.66.66.2", ip6 = "fd66:66:66::2",
    dns = "192.168.1.1", server_pub = "SPUB", psk = "PSK",
    endpoint = "2001:db8::1", port = 51820, mode = "full_tunnel",
  })
  T.match(conf6, "Provisioned by jiospidown %(marufagul%)")
  T.match(conf6, "Endpoint = %[2001:db8::1%]:51820")
  T.match(conf6, "AllowedIPs = 0%.0%.0%.0/0, ::/0")

  local conf4 = WG.client_conf({
    client_priv = "CPRIV", endpoint = "203.0.113.10", port = 51820, mode = "lan_dns",
    lan_routes = { "10.66.66.0/24", "192.168.1.0/24" },
  })
  T.match(conf4, "Endpoint = 203%.0%.113%.10:51820")
  T.match(conf4, "192%.168%.1%.0/24")
end)

T.test("remote: wireguard plan, firewall scoping, and wg0 coexistence", function()
  local WG = require "jiospidown.remote.wireguard"
  local p_new = WG.plan({}, { port = 51820 }, { pkg_installed = false, install = { installed_bytes = 340000 } })
  T.same(p_new.consents, { "install", "fw_zone" })
  T.match(p_new.actions[1].impact, "under 0%.5 MB")
  local p_pre = WG.plan({}, { port = 51820 }, { pkg_installed = true })
  T.same(p_pre.consents, { "fw_zone" })
  for _, cmd in ipairs(WG.zone_remove_cmds()) do
    T.ok(cmd:find("jiospidown_wg", 1, true) or cmd:find("commit", 1, true), "touches only own zone: " .. cmd)
  end

  local sb = SB.new(T)
  sb.sys.exec("uci -q set network.wg0=interface; uci -q set network.wg0.proto='wireguard'; uci -q commit network")
  T.eq(sb:status("wireguard").state, "absent")
  T.eq(sb:status("wireguard").installed, false)
  sb.sys.exec("uci -q set network.wg_home=interface; uci -q set network.wg_home.proto='wireguard'; uci -q commit network")
  T.eq(sb:status("wireguard").state, "outside")
  sb:close()

  T.ok(CMD.validate("remote_wg_peer_add", { name = "Pixel 9", mode = "lan_dns" }))
  T.ok(not CMD.validate("remote_wg_peer_add", { name = "" }))
  T.ok(CMD.validate("remote_wg_peer_del", { pub = string.rep("A", 43) .. "=" }))
  T.ok(not CMD.validate("remote_wg_peer_del", { pub = "bad" }))
end)
