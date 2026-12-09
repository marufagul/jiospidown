-- Guided remote access end to end inside a sandbox (tests/lib/sandbox.lua): the spool
-- handlers start jobs, the jobs drive the fake tailscale / cloudflared / package managers from
-- tests/fixtures/remote/, and the test plays the person at the other end (signs in, approves,
-- turns on HTTPS, sets up Access). Every state the Remote access page can show is reached here.
local T = ...
local SB = require "sandbox"
local C = require "jiospidown.remote.common"
local HANDLERS = require "jiospidown.remote.handlers"
local PINS = require "jiospidown.remote.pins"
local TOKEN = SB.TOKEN

if not io.open("/sbin/uci") then T.test("remote flow", function() T.skip("needs the OpenWrt test image (uci)") end); return end

local function with(o, fn)
  return function()
    local sb = SB.new(T, o)
    local ok, err = pcall(fn, sb)
    sb:close()
    if not ok then error(err, 0) end
  end
end
local function steps(j) local o = {}; for _, s in ipairs(j.steps) do o[s.id] = s.status end; return o end
local function wait_for(sb, id, field)
  return sb:until_(function() local j = sb:job(id); return j and (j[field] or j.done) and j end)
end
local function ts_state(sb, s) sb:fake("ts.state", s) end

------------------------------------------------------------------ Tailscale

T.test("remote flow: tailscale check sizes the install from the package manager (apk)", with({ pm = "apk" }, function(sb)
  local chk = require("jiospidown.remote.tailscale").check(sb.E)
  T.eq(chk.why, nil); T.ok(chk.can_install)
  T.eq(chk.install.manager, "apk")
  T.eq(#chk.install.packages, 2, "kmod-tun and tailscale")
  T.eq(chk.install.download_bytes, 10721976 + 26140)
  T.same(chk.lan_routes, { "192.168.1.0/24" })
  T.same(chk.dropbear.ports, { 22 })
end))

T.test("remote flow: tailscale check on opkg estimates the installed size", with({ pm = "opkg" }, function(sb)
  local chk = require("jiospidown.remote.tailscale").check(sb.E)
  T.eq(chk.why, nil)
  T.ok(chk.install.estimated)
  T.eq(chk.install.manager, "opkg")
  T.ok(chk.install.download_bytes >= 8929132)
  T.eq(chk.install.installed_bytes, chk.install.download_bytes * require("jiospidown.platform").OPKG_SIZE_FACTOR)
end))

T.test("remote flow: refusals (low memory, offline, no TUN, no space, vendor firmware)", function()
  local TS = require "jiospidown.remote.tailscale"
  local sb = SB.new(T, { mem_mb = 48 }); local ok, err = pcall(function() T.eq(TS.check(sb.E).why, "low_memory"); T.eq(TS.check(sb.E).can_install, false) end); sb:close(); if not ok then error(err, 0) end
  sb = SB.new(T, {}); sb:fake("pm", "offline"); ok, err = pcall(function() T.eq(TS.check(sb.E).why, "offline") end); sb:close(); if not ok then error(err, 0) end
  sb = SB.new(T, { pm = "opkg" }); sb:fake("pm", "offline"); ok, err = pcall(function() T.eq(TS.check(sb.E).why, "offline") end); sb:close(); if not ok then error(err, 0) end
  sb = SB.new(T, {}); sb.free_kb = 1024; ok, err = pcall(function() T.eq(TS.check(sb.E).why, "no_space") end); sb:close(); if not ok then error(err, 0) end
  sb = SB.new(T, { pm = false }); ok, err = pcall(function()
    T.eq(TS.check(sb.E).why, "vendor_firmware")
    local code, r = sb:api("check", "GET", { kind = "tailscale" })
    T.eq(code, 200); T.eq(r.why, "vendor_firmware")
    code, r = sb:api("apply", "POST", nil, { kind = "tailscale", options = {}, consents = { "install" } })
    T.eq(code, 409); T.eq(r.error, "vendor_firmware")
  end); sb:close(); if not ok then error(err, 0) end
end)

T.test("remote flow: tailscale needs every consent the plan asks for", with({}, function(sb)
  local j = sb:run_job("remote_apply", { kind = "tailscale", options = { dashboard = true, ssh = true }, consents = { "install" } }, "c1")
  T.eq(j.ok, false); T.eq(j.error, "consent")
  T.eq(sb:uci("get jiospidown.tailscale.owner"), "", "nothing changed")
  T.ok(not sb.sys.exists("/usr/sbin/tailscale"), "nothing installed")
end))

T.test("remote flow: tailscale install, sign-in link, serve, SSH zone", with({}, function(sb)
  local H = sb:H()
  T.ok(H.remote_apply({ kind = "tailscale", options = { dashboard = true, ssh = true }, consents = { "install", "fw_zone" } }, { id = "a1" }))
  T.eq(sb:status("tailscale", "a1").state, "working")
  local j = wait_for(sb, "a1", "auth_url")
  T.eq(j.auth_url, "https://login.tailscale.com/a/fake0123456789")
  local st = steps(j)
  T.eq(st.install, "ok"); T.eq(st.firewall, "ok"); T.eq(st.service, "ok"); T.eq(st.signin, "running")
  local s = sb:status("tailscale")
  T.eq(s.state, "needs_login"); T.eq(s.auth_url, "https://login.tailscale.com/a/fake0123456789"); T.ok(s.managed)
  T.match(sb:fakef("ts.up-args"), "%-%-accept%-dns=false")
  T.ok(not sb:fakef("ts.up-args"):find("advertise", 1, true), "no routes asked")
  ts_state(sb, "Running")   -- the owner signs in on their phone
  j = sb:finish("a1")
  T.eq(j.ok, true, "job ok: " .. tostring(j.error))
  st = steps(j); T.eq(st.signin, "ok"); T.eq(st.dashboard, "ok")
  T.eq(j.auth_url, nil)
  s = sb:status("tailscale")
  T.eq(s.state, "running"); T.eq(s.url, "https://home-router.tail1234.ts.net/"); T.eq(s.ip4, "100.101.102.103"); T.eq(s.auth_url, nil)
  T.ok(s.ssh); T.ok(s.fw_zone); T.ok(s.rss_bytes and s.rss_bytes > 0)
  -- the firewall zone: tailscale0, input REJECT, only SSH let in
  T.eq(sb:uci("get firewall.jiospidown_ts.input"), "REJECT")
  T.eq(sb:uci("get firewall.jiospidown_ts.device"), "tailscale0")
  T.eq(sb:uci("get firewall.jiospidown_ts_ssh.dest_port"), "22")
  T.eq(sb:uci("get firewall.jiospidown_ts_dash"), "")
  T.match(sb:fakef("init-calls.log"), "firewall reload")
  -- serve proxies to the dashboard's new 127.0.0.1 listener
  T.match(sb:fakef("ts.serve-config"), "http://127%.0%.0%.1:9080")
  T.match(sb:uci("get jiospidown.server.listen"), "127%.0%.0%.1")
  T.match(sb:fakef("init-calls.log"), "jiospidown start")
  -- DNS untouched, nothing logged with the link
  local logs = sb:H().remote_logs({ kind = "tailscale" })
  for _, l in ipairs(logs.lines) do T.ok(not l:find("fake0123456789", 1, true), "link masked in logs") end
  T.ok(#logs.lines > 0)
end))

T.test("remote flow: tailscale serve waits for HTTPS, then falls back to binding when it fails", with({}, function(sb)
  sb:fake("ts.serve", "enable")
  sb:H().remote_apply({ kind = "tailscale", options = { dashboard = true }, consents = { "install" } }, { id = "s1" })
  wait_for(sb, "s1", "auth_url"); ts_state(sb, "Running")
  local j = wait_for(sb, "s1", "needs_url")
  T.eq(j.needs, "serve_enable"); T.match(j.needs_url, "^https://login%.tailscale%.com/f/serve")
  sb:fake("ts.serve", "ok")      -- the owner turns HTTPS on in the admin console
  j = sb:finish("s1")
  T.eq(j.ok, true); T.eq(j.needs, nil)
end))

T.test("remote flow: tailscale serve failure suggests the Tailscale-address listener", with({}, function(sb)
  sb:fake("ts.serve", "fail")
  sb:H().remote_apply({ kind = "tailscale", options = { dashboard = true }, consents = { "install" } }, { id = "f1" })
  wait_for(sb, "f1", "auth_url"); ts_state(sb, "Running")
  local j = sb:finish("f1")
  T.eq(j.ok, false); T.eq(j.error, "serve"); T.eq(j.needs, "bind_fallback")
  T.match(steps(j).dashboard, "failed")
  -- status keeps how the last action ended, so the page can offer the fallback after a reload
  local _, st = sb:api("status")
  T.eq(st.tailscale.last.id, "f1"); T.eq(st.tailscale.last.needs, "bind_fallback"); T.eq(st.tailscale.last.pid, nil)
  T.eq(st.cloudflare.last, nil)
  -- the owner accepts the fallback (with the zone consent): bind on the Tailscale address
  j = sb:run_job("remote_apply", { kind = "tailscale", options = { dashboard = true, expose = "bind" }, consents = { "fw_zone" } }, "f2")
  T.eq(j.ok, true, tostring(j.error))
  T.eq(steps(j).install, "skipped")
  T.match(sb:uci("get jiospidown.server.listen"), "100%.101%.102%.103")
  T.eq(sb:uci("get firewall.jiospidown_ts_dash.dest_port"), "9080")
  T.eq(sb:status("tailscale").url, "http://100.101.102.103:9080/")
end))

T.test("remote flow: tailscale auth key while waiting; the key never reaches a command line", with({}, function(sb)
  local H = sb:H()
  H.remote_apply({ kind = "tailscale", options = { dashboard = false }, consents = { "install" } }, { id = "k1" })
  wait_for(sb, "k1", "auth_url")
  T.eq(select(2, H.remote_authkey({ kind = "tailscale", job = "k1", authkey = "nope" })), "authkey")
  T.eq(select(2, H.remote_authkey({ kind = "tailscale", job = "zz", authkey = "tskey-good-1" })), "job")
  T.ok(H.remote_authkey({ kind = "tailscale", job = "k1", authkey = "tskey-good-0123456789" }))
  local j = sb:finish("k1")
  T.eq(j.ok, true, tostring(j.error))
  T.match(sb:fakef("ts.up-args"), "%-%-auth%-key=file:")
  T.ok(not sb:fakef("ts.up-args"):find("tskey", 1, true), "key not on the command line")
  T.eq(#sb.sys.ls(sb.E.pdir), #(function() local o = {}; for _, n in ipairs(sb.sys.ls(sb.E.pdir)) do if not n:find("authkey") then o[#o + 1] = n end end; return o end)(), "key file deleted")
end))

T.test("remote flow: a bad auth key fails the sign-in", with({}, function(sb)
  sb:H().remote_apply({ kind = "tailscale", options = { dashboard = false }, consents = { "install" } }, { id = "b1" })
  wait_for(sb, "b1", "auth_url")
  sb:H().remote_authkey({ kind = "tailscale", job = "b1", authkey = "tskey-bad-0" })
  local j = sb:finish("b1")
  T.eq(j.ok, false); T.eq(j.error, "signin"); T.match(steps(j).signin, "failed")
end))

T.test("remote flow: tailscale approval and subnet routes", with({}, function(sb)
  sb:H().remote_apply({ kind = "tailscale", options = { dashboard = false, routes = true }, consents = { "install", "routes", "fw_zone" } }, { id = "r1" })
  wait_for(sb, "r1", "auth_url")
  T.match(sb:fakef("ts.up-args"), "%-%-advertise%-routes=192%.168%.1%.0/24")
  ts_state(sb, "NeedsMachineAuth")
  local j = wait_for(sb, "r1", "needs")
  T.eq(j.needs, "approval"); T.eq(j.auth_url, nil)
  T.eq(sb:status("tailscale", nil).state, "needs_approval")
  ts_state(sb, "Running")
  j = sb:finish("r1"); T.eq(j.ok, true)
  T.eq(sb:uci("get firewall.jiospidown_ts_lan.dest"), "lan")
  local s = sb:status("tailscale")
  T.same(s.routes, { { cidr = "192.168.1.0/24", approved = false } })
  sb:fake("ts.approved", "1")
  T.same(sb:status("tailscale").routes, { { cidr = "192.168.1.0/24", approved = true } })
end))

T.test("remote flow: a zone someone else made for tailscale0 is left alone", with({}, function(sb)
  sb.sys.exec("uci -q set firewall.mine=zone; uci -q set firewall.mine.name='vpn'; uci -q add_list firewall.mine.device='tailscale0'; uci -q commit firewall")
  local j = sb:run_job("remote_apply", { kind = "tailscale", options = { ssh = true, dashboard = false }, consents = { "install", "fw_zone" } }, "z1")
  T.eq(j.ok, false); T.eq(j.error, "zone_conflict")
  T.eq(sb:uci("get firewall.jiospidown_ts"), "")
end))

T.test("remote flow: tailscale disconnect, connect, remove", with({}, function(sb)
  sb:H().remote_apply({ kind = "tailscale", options = { dashboard = true, ssh = true }, consents = { "install", "fw_zone" } }, { id = "d1" })
  wait_for(sb, "d1", "auth_url"); ts_state(sb, "Running"); T.eq(sb:finish("d1").ok, true)
  local j = sb:run_job("remote_job", { kind = "tailscale", verb = "disconnect" }, "d2")
  T.eq(j.ok, true)
  T.eq(sb:status("tailscale").state, "stopped")
  T.eq(sb:fakef("ts.state"), "Stopped\n")
  j = sb:run_job("remote_job", { kind = "tailscale", verb = "connect" }, "d3")
  T.eq(j.ok, true, tostring(j.error))
  T.eq(sb:status("tailscale").state, "running")
  j = sb:run_job("remote_job", { kind = "tailscale", verb = "remove", uninstall = true }, "d4")
  T.eq(j.ok, true, tostring(j.error))
  local st = steps(j); T.eq(st.logout, "ok"); T.eq(st.cleanup, "ok"); T.eq(st.uninstall, "ok")
  T.eq(sb:uci("get firewall.jiospidown_ts"), ""); T.eq(sb:uci("get firewall.jiospidown_ts_ssh"), "")
  T.ok(sb:uci("get firewall.lan") ~= "", "the LAN zone stays")
  T.ok(not sb:uci("get jiospidown.server.listen"):find("127.0.0.1", 1, true), "listener dropped")
  T.eq(sb:uci("get jiospidown.tailscale.owner"), "")
  T.ok(not sb.sys.exists("/usr/sbin/tailscale"))
  T.eq(sb:status("tailscale").state, "absent")
end))

T.test("remote flow: a tailscale jiospidown did not install is read-only", with({}, function(sb)
  sb.sys.exec("apk add tailscale >/dev/null; /etc/init.d/tailscale start")
  ts_state(sb, "NeedsLogin"); sb:fake("ts.authurl", "https://login.tailscale.com/a/someoneelses")
  local s = sb:status("tailscale")
  T.eq(s.state, "outside"); T.eq(s.managed, false); T.eq(s.auth_url, nil, "no sign-in link for an install jiospidown did not make")
  T.eq(select(2, sb:H().remote_apply({ kind = "tailscale", options = {}, consents = {} }, { id = "o1" })), "outside")
  for _, v in ipairs({ "connect", "disconnect", "remove" }) do
    T.eq(select(2, sb:H().remote_job({ kind = "tailscale", verb = v }, { id = "o-" .. v })), "outside", v)
  end
  local code, r = sb:api("disconnect", "POST", nil, { kind = "tailscale" })
  T.eq(code, 409); T.eq(r.error, "outside")
end))

------------------------------------------------------------------ Cloudflare Tunnel

local HOST = "router.example.com"
local function cf_apply(sb, id, extra)
  local a = { kind = "cloudflare", token = TOKEN, hostname = HOST, consents = { "install" } }
  for k, v in pairs(extra or {}) do a[k] = v end
  return sb:run_job("remote_apply", a, id)
end
local function no_token(T_, text, what) T_.ok(not tostring(text):find(TOKEN:sub(4, 40), 1, true), what .. ": no token") end

T.test("remote flow: cloudflare from the feed, Access in front -> verified", with({}, function(sb)
  local chk = require("jiospidown.remote.cloudflare").check(sb.E)
  T.eq(chk.why, nil); T.eq(chk.install.source, "feed"); T.eq(chk.install.download_bytes, 9102776)
  local j = cf_apply(sb, "cf1")
  T.eq(j.ok, true, tostring(j.error))
  local st = steps(j)
  for _, k in ipairs({ "check", "token", "install", "service", "connect", "verify" }) do T.eq(st[k], "ok", k) end
  T.eq(j.result.result, "verified")
  local s = sb:status("cloudflare")
  T.eq(s.state, "running"); T.eq(s.connections, 4); T.eq(s.version, "2026.11.2"); T.ok(s.verified); T.eq(s.hostname, HOST)
  T.eq(s.source, "feed"); T.ok(s.token_set)
  -- the token: mode 600, in cloudflared's environment only
  T.eq(require("nixio.fs").stat(sb.map("/etc/jiospidown/cloudflared.token"), "modedec"), 600, "token file mode")
  T.eq(sb:fakef("cf.token"), "ok")
  T.eq(sb:fakef("cf.gomemlimit"), "32MiB")
  no_token(T, sb:fakef("cf.args"), "argv"); no_token(T, sb:ps(), "ps")
  no_token(T, require("luci.jsonc").stringify(s), "status"); no_token(T, require("luci.jsonc").stringify(sb:job("cf1")), "job")
  local logs = sb:H().remote_logs({ kind = "cloudflare" })
  T.ok(#logs.lines > 0); no_token(T, table.concat(logs.lines, "\n"), "logs")
  -- the package's own service stays off; the anonymous request went to the probe URL
  T.match(sb:fakef("cf-pkg-init.log"), "disable")
  T.ok(not sb.sys.exists(sb.E.rdir .. "/../remote/probe-x"))
  T.match(sb:fakef("verify.log"), "^https://router%.example%.com/api/remote/probe%?n=%x+")
  for _, n in ipairs(sb.sys.ls(sb.E.rdir)) do T.ok(not n:match("^probe%-"), "nonce removed") end
end))

T.test("remote flow: a public hostname stops the tunnel; Run anyway; Access added later", with({}, function(sb)
  sb:fake("verify", "public")
  local j = cf_apply(sb, "p1")
  T.eq(j.ok, false); T.eq(j.error, "exposed"); T.eq(steps(j).verify, "failed")
  local s = sb:status("cloudflare")
  T.eq(s.state, "paused_public"); T.eq(s.verify, "exposed"); T.ok(not s.running, "tunnel stopped")
  local h = HANDLERS.health_items(sb.E, 100)
  T.eq(#h, 1); T.eq(h[1].id, "remote_public"); T.eq(h[1].level, "error"); T.eq(h[1].action, "view:remote"); T.match(h[1].text, "stopped")
  -- the collector's restart of the service does not bring it back
  sb.sys.exec("/etc/init.d/jiospidown-tunnel start"); T.eq(sb:status("cloudflare").running, false)
  -- Run anyway: the owner's call
  j = sb:run_job("remote_job", { kind = "cloudflare", verb = "run_anyway" }, "p2")
  T.eq(j.ok, true); T.eq(j.error, "exposed")
  s = sb:status("cloudflare"); T.eq(s.state, "running"); T.ok(s.allow_public)
  h = HANDLERS.health_items(sb.E, 100); T.eq(h[1].id, "remote_public"); T.match(h[1].text, "can reach your dashboard")
  -- Access added; Check again clears it
  sb:fake("verify", "access")
  j = sb:run_job("remote_job", { kind = "cloudflare", verb = "verify" }, "p3")
  T.eq(j.ok, true); s = sb:status("cloudflare"); T.ok(s.verified); T.eq(s.allow_public, false)
  T.eq(#HANDLERS.health_items(sb.E, 100), 0)
end))

T.test("remote flow: check again while paused runs the tunnel only for the check", with({}, function(sb)
  sb:fake("verify", "public"); cf_apply(sb, "q1")
  T.eq(sb:status("cloudflare").state, "paused_public")
  local j = sb:run_job("remote_job", { kind = "cloudflare", verb = "verify" }, "q2")   -- still public
  T.eq(j.ok, false); T.eq(sb:status("cloudflare").state, "paused_public"); T.eq(sb:status("cloudflare").running, false)
  T.ok(not sb.sys.exists(sb.E.rdir .. "/tunnel-check"))
  sb:fake("verify", "access")
  j = sb:run_job("remote_job", { kind = "cloudflare", verb = "verify" }, "q3")
  T.eq(j.ok, true); T.eq(sb:status("cloudflare").state, "running")
end))

T.test("remote flow: unreachable and Cloudflare errors are not verified", with({}, function(sb)
  sb:fake("verify", "unreachable")
  local j = cf_apply(sb, "u1")
  T.eq(j.ok, false); T.eq(j.error, "unreachable")
  local s = sb:status("cloudflare"); T.eq(s.verify, "unreachable"); T.eq(s.verified, false); T.eq(s.state, "running", "tunnel left running")
  sb:fake("verify", "530")
  j = sb:run_job("remote_job", { kind = "cloudflare", verb = "verify" }, "u2")
  T.eq(j.result.result, "unreachable"); T.eq(j.result.status, 530)
  T.eq(#HANDLERS.health_items(sb.E, 100), 0, "not an exposure")
end))

T.test("remote flow: no tunnel connection -> the token is suspect", with({}, function(sb)
  sb:fake("cf.conns", 0)
  local j = cf_apply(sb, "n1")
  T.eq(j.ok, false); T.eq(j.error, "connect"); T.match(steps(j).connect, "failed")
  T.eq(sb:status("cloudflare").state, "connecting")
end))

T.test("remote flow: static cloudflared with a pinned checksum", with({}, function(sb)
  sb:fake("pm", "nocf"); sb:fake("uname", "aarch64")
  local CF = require "jiospidown.remote.cloudflare"
  local chk = CF.check(sb.E)
  T.eq(chk.why, nil); T.eq(chk.install.source, "static"); T.eq(chk.install.arch, "arm64")
  -- a download whose checksum does not match is thrown away
  T.writef(sb.root .. "/var/fake/static-cloudflared", T.readf(sb.fx .. "/bin/cloudflared"))
  local j = cf_apply(sb, "x1")
  T.eq(j.ok, false); T.eq(j.error, "install"); T.match(j.steps[3].detail, "checksum")
  T.ok(not sb.sys.exists(PINS.PATH))
  T.match(sb:fakef("download.log"), "cloudflared%-linux%-arm64")
  -- the download went to a random name in the job store's private directory (0700), not /tmp
  local dl
  for _, c in ipairs(sb.calls) do dl = dl or c:match("uclient%-fetch [^\n]-%-O '([^']+)'") end
  T.ok(dl, "the download command"); T.match(dl, "^" .. sb.run:gsub("%p", "%%%0") .. "/remote/private/cloudflared%-%x+%.part$")
  T.eq(T.sh("ls -ld '" .. sb.run .. "/remote/private' | cut -c1-10"), "drwx------\n")
  T.eq(T.sh("ls '" .. sb.run .. "/remote/private' | grep -c part"), "0\n", "nothing left after the bad checksum")
  -- with the pin matching the (fake) file it installs and runs
  local saved = PINS.FILES.arm64
  local sum = T.sh("sha256sum '" .. sb.fx .. "/bin/cloudflared'"):match("^(%x+)")
  PINS.FILES.arm64 = { file = saved.file, size = saved.size, sha256 = sum }
  local ok, err = pcall(function()
    j = sb:run_job("remote_apply", { kind = "cloudflare", hostname = HOST, consents = { "install" } }, "x2")   -- the saved token
    T.eq(j.ok, true, tostring(j.error)); T.eq(steps(j).token, "skipped")
    T.ok(sb.sys.exists(PINS.PATH)); T.eq(sb:status("cloudflare").source, "static")
    T.eq(sb:uci("get jiospidown.cloudflare.bin"), PINS.PATH)
    -- remove + uninstall deletes the static binary and the token
    j = sb:run_job("remote_job", { kind = "cloudflare", verb = "remove", uninstall = true }, "x3")
    T.eq(j.ok, true); T.ok(not sb.sys.exists(PINS.PATH)); T.ok(not sb.sys.exists("/etc/jiospidown/cloudflared.token"))
    T.eq(sb:status("cloudflare").state, "absent")
  end)
  PINS.FILES.arm64 = saved
  if not ok then error(err, 0) end
end))

T.test("remote flow: no cloudflared build for this processor", with({}, function(sb)
  sb:fake("pm", "nocf"); sb:fake("uname", "mips")
  T.eq(require("jiospidown.remote.cloudflare").check(sb.E).why, "no_build")
end))

T.test("remote flow: cloudflare disconnect, connect, remove keeps the package when asked", with({}, function(sb)
  T.eq(cf_apply(sb, "r1").ok, true)
  T.eq(sb:run_job("remote_job", { kind = "cloudflare", verb = "disconnect" }, "r2").ok, true)
  local s = sb:status("cloudflare"); T.eq(s.state, "stopped"); T.eq(s.running, false)
  T.eq(sb:run_job("remote_job", { kind = "cloudflare", verb = "connect" }, "r3").ok, true)
  T.eq(sb:status("cloudflare").state, "running")
  local j = sb:run_job("remote_job", { kind = "cloudflare", verb = "remove" }, "r4")
  T.eq(j.ok, true); T.eq(steps(j).uninstall, "skipped")
  T.ok(sb.sys.exists("/usr/bin/cloudflared"), "package kept")
  T.ok(not sb.sys.exists("/etc/jiospidown/cloudflared.token"))
  T.eq(sb:status("cloudflare").state, "outside", "now just an install jiospidown does not run")
end))

T.test("remote flow: the daily re-check", with({}, function(sb)
  T.eq(cf_apply(sb, "d1").ok, true)
  local R = HANDLERS.new({ sys = sb.sys, cfg = sb.cfg, base = sb.cfg.base, run = sb.run })
  R.tick(sb.sys.time() + 3600)
  T.eq(#sb.jobs, 1, "not due yet")
  sb:fake("verify", "public")
  local later = sb.sys.time() + 86400 + 60
  R.tick(later)
  local id = "daily-" .. later
  local j = sb:finish(id)
  T.ok(j, "daily job ran"); T.eq(j.verb, "verify")
  T.eq(sb:status("cloudflare").state, "paused_public")
  R.tick(later + 120)
  T.eq(R.health[1].id, "remote_public")
end))

T.test("remote flow: a cloudflared jiospidown did not set up is read-only", with({}, function(sb)
  sb.sys.exec("apk add cloudflared >/dev/null")
  local s = sb:status("cloudflare"); T.eq(s.state, "outside"); T.eq(s.token_set, nil)
  T.eq(select(2, sb:H().remote_apply({ kind = "cloudflare", token = TOKEN, hostname = HOST, consents = { "install" } }, { id = "o1" })), "outside")
  for _, v in ipairs({ "connect", "disconnect", "remove", "run_anyway" }) do
    T.eq(select(2, sb:H().remote_job({ kind = "cloudflare", verb = v }, { id = "o-" .. v })), "outside", v)
  end
  -- checking someone else's hostname is allowed and changes nothing
  local j = sb:run_job("remote_job", { kind = "cloudflare", verb = "verify", hostname = HOST }, "o2")
  T.eq(j.ok, true); T.eq(j.result.result, "verified")
  T.eq(sb:uci("get jiospidown.cloudflare.verify"), ""); T.eq(sb:uci("get jiospidown.cloudflare.owner"), "")
end))

T.test("remote flow: health says when an upgrade removed the package", with({}, function(sb)
  T.eq(cf_apply(sb, "m1").ok, true)
  sb.sys.exec("/etc/init.d/jiospidown-tunnel stop; rm -f /usr/bin/cloudflared")   -- what a system upgrade leaves
  local h = HANDLERS.health_items(sb.E, 5)
  T.eq(#h, 1); T.eq(h[1].id, "remote_missing"); T.eq(h[1].level, "warn"); T.match(h[1].text, "Cloudflare Tunnel")
  T.eq(sb:status("cloudflare").state, "missing")
end))

------------------------------------------------------------------ the API (/api/remote/*) over the spool

T.test("remote flow: API contract", with({}, function(sb)
  local code, r = sb:api("status")
  T.eq(code, 200); T.eq(r.firmware, "openwrt"); T.eq(r.pkg_manager, "apk"); T.eq(r.port, 9080)
  T.eq(r.tailscale.state, "absent"); T.eq(r.cloudflare.state, "absent"); T.same(r.checks, {})
  T.eq(sb:api("check"), 400, "kind needed")
  code, r = sb:api("check", "GET", { kind = "tailscale" })
  T.eq(code, 202); T.ok(r.job, "a check job")
  T.ok(sb:finish(r.job).done)
  code, r = sb:api("check", "GET", { kind = "tailscale" })
  T.eq(code, 200); T.eq(r.can_install, true, "cached check")
  code, r = sb:api("status"); T.eq(r.checks.tailscale.can_install, true)
  code, r = sb:api("plan", "POST", nil, { kind = "tailscale", options = { ssh = true } })
  T.eq(code, 200); T.same(r.consents, { "install", "fw_zone" }); T.eq(r.check.ok, true)
  T.eq(sb:api("plan", "GET", { kind = "tailscale" }), 405)
  -- cloudflare apply validation happens before anything reaches root
  code, r = sb:api("apply", "POST", nil, { kind = "cloudflare", token = "nope", hostname = HOST })
  T.eq(code, 400); T.eq(r.error, "token")
  code, r = sb:api("apply", "POST", nil, { kind = "cloudflare", hostname = HOST })
  T.eq(code, 400); T.eq(r.error, "token")
  code, r = sb:api("apply", "POST", nil, { kind = "cloudflare", token = TOKEN, hostname = "x.trycloudflare.com" })
  T.eq(code, 400); T.eq(r.error, "hostname")
  code, r = sb:api("apply", "POST", nil, { kind = "tailscale", options = { dashboard = false }, consents = { "install" } })
  T.eq(code, 202); T.ok(r.job)
  local jid = r.job
  local j = wait_for(sb, jid, "auth_url")
  code, r = sb:api("job", "GET", { id = jid })
  T.eq(code, 200); T.eq(r.auth_url, "https://login.tailscale.com/a/fake0123456789"); T.eq(r.pid, nil)
  code, r = sb:api("status"); T.eq(r.tailscale.state, "working"); T.eq(r.tailscale.job, jid)
  code, r = sb:api("apply", "POST", nil, { kind = "tailscale", options = {}, consents = { "install" } })
  T.eq(code, 409); T.eq(r.error, "busy")
  code, r = sb:api("authkey", "POST", nil, { kind = "tailscale", job = jid, authkey = "tskey-good-abc" })
  T.eq(code, 200); T.eq(r.ok, true)
  T.eq(sb:finish(jid).ok, true)
  T.eq(sb:api("job", "GET", { id = "nope" }), 404)
  code, r = sb:api("run_anyway", "POST", nil, { kind = "tailscale" }); T.eq(code, 400); T.eq(r.error, "verb")
  code, r = sb:api("disconnect", "POST", nil, { kind = "cloudflare" }); T.eq(code, 409); T.eq(r.error, "not_set_up")
  code, r = sb:api("logs", "GET", { kind = "tailscale" }); T.eq(code, 200); T.ok(#r.lines > 0)
  T.eq(sb:api("bogus", "POST", nil, { kind = "tailscale" }), 400)
  -- probe: only a live 32-hex nonce, no login needed (api.lua answers it before auth)
  local RA = require "jiospidown.remote.api"
  local n = "0123456789abcdef0123456789abcdef"
  T.match(RA.probe(sb.E, n), "^404")
  sb.sys.writef(sb.E.rdir .. "/probe-" .. n, "1")
  local c2, body = RA.probe(sb.E, n); T.match(c2, "^200"); T.eq(body.jiospidown_probe, n)
  T.match(RA.probe(sb.E, "../../etc/passwd"), "^404")
end))

T.test("remote flow: a job id from a queued request is starting until the collector takes it; a refusal is the answer", with({}, function(sb)
  local SP = require "jiospidown.spool"
  -- the 202 { job } a slow collector leaves behind: the spool request id
  local id = assert(SP.submit(sb.run, "remote_job", { kind = "tailscale", verb = "check" }))
  local code, r = sb:api("job", "GET", { id = id })
  T.eq(code, 200, "not 404 while queued"); T.eq(r.done, false); T.eq(r.queued, true); T.eq(r.id, id)
  -- the collector takes it and starts the job: the job itself from then on
  sb:collector()
  code, r = sb:api("job", "GET", { id = id })
  T.eq(code, 200); T.eq(r.verb, "check"); T.eq(r.queued, nil)
  T.ok(sb:finish(id).done)
  -- refused by the collector (another job running): the action's own refusal, not "no such job"
  local id2 = assert(SP.submit(sb.run, "remote_job", { kind = "tailscale", verb = "check" }))
  SP.process(sb.run, { remote_job = function() return nil, "busy" end })
  code, r = sb:api("job", "GET", { id = id2 })
  T.eq(code, 409); T.eq(r.error, "busy")
  T.eq(sb:api("job", "GET", { id = "1-2-3-abcdef" }), 404, "unknown ids stay 404")
end))

T.test("remote flow: tarball install (no spool) runs the handlers in-process", with({}, function(sb)
  sb.spool = false
  local code, r = sb:api("apply", "POST", nil, { kind = "cloudflare", token = TOKEN, hostname = HOST, consents = { "install" } })
  T.eq(code, 202); T.ok(r.job)
  T.eq(sb:finish(r.job).ok, true)
  T.eq(sb:status("cloudflare").state, "running")
end))
