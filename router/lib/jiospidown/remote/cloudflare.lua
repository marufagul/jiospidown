-- remote/cloudflare: guided Cloudflare Tunnel with Access (plan 17.4, owner decisions 18.1).
--
-- The user makes a remotely managed tunnel in the Zero Trust dashboard and pastes its token;
-- jiospidown never asks for Cloudflare credentials. The token is a mode-600 file
-- (/etc/jiospidown/cloudflared.token) that the API never returns. cloudflared runs under jiospidown's
-- own procd service `jiospidown-tunnel` (token in its environment, never on a command line; a
-- GOMEMLIMIT), and the package's own service stays off. Nothing is marked verified until an
-- anonymous request from the internet is refused by Cloudflare Access (verify.lua). If the
-- hostname turns out to be public, jiospidown stops the tunnel and says so; "Run anyway" starts it
-- again on the owner's say-so. The check runs again every day.
--
--   status(E, job) -> { installed, managed, state, connections, hostname, verified, verified_at,
--                       verify, checked_at, public_stopped, allow_public, rss_bytes, version, source }
--     state: absent | outside | missing | stopped | paused_public | error | connecting | running | working
--   check(E) -> { ok, why, can_install, install = { source = feed|static, ... } }         root
--   plan(E, opts, chk) -> { actions, consents }
--   job(J, E, verb, args)   apply | verify | connect | disconnect | remove | run_anyway
--   valid_token(t), logs(E)
local C = require "jiospidown.remote.common"
local V = require "jiospidown.remote.verify"
local PINS = require "jiospidown.remote.pins"
local M = {}

M.PKG = "cloudflared"
M.BIN = { "/usr/bin/cloudflared", "/usr/sbin/cloudflared", PINS.PATH }
M.INIT = "/etc/init.d/jiospidown-tunnel"
M.PKG_INIT = "/etc/init.d/cloudflared"
M.TOKEN = "/etc/jiospidown/cloudflared.token"
M.METRICS = { "127.0.0.1:20241", "127.0.0.1:20242", "127.0.0.1:20243", "127.0.0.1:20244", "127.0.0.1:20245" }
M.RAM_KB = 35 * 1024          -- the owner's measured figure with GOMEMLIMIT=32MiB
M.CONNECT_S = 60
M.VERIFY_S = 90
M.RECHECK_S = 86400

local function first(sys, list) for _, p in ipairs(list) do if sys.exists(p) then return p end end end

-- a tunnel token: base64 of a JSON object with a (account tag), t (tunnel id) and s (secret)
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
function M.b64decode(s)
  s = s:gsub("[^%w%+/=_%-]", ""):gsub("%-", "+"):gsub("_", "/"):gsub("=+$", "")
  local bits = s:gsub(".", function(c) local i = B64:find(c, 1, true); if not i then return "" end
    local v, r = i - 1, ""
    for b = 6, 1, -1 do r = r .. (math.floor(v / 2 ^ (b - 1)) % 2 == 1 and "1" or "0") end
    return r end)
  return (bits:gsub("%d%d%d%d%d%d%d%d", function(b) return string.char(tonumber(b, 2)) end))
end
function M.valid_token(t)
  if type(t) ~= "string" or #t < 80 or #t > 4096 or not t:match("^eyJ[%w%+/=_%-]+$") then return false end
  local j = M.b64decode(t)
  return j:find('"a"%s*:') ~= nil and j:find('"t"%s*:') ~= nil and j:find('"s"%s*:') ~= nil
end

-- cloudflared's Prometheus metrics: open connections to Cloudflare's edge and the version
function M.parse_metrics(text)
  if type(text) ~= "string" or not text:find("cloudflared_", 1, true) and not text:find("build_info", 1, true) then return nil end
  local r = {}
  local n = text:match("\ncloudflared_tunnel_ha_connections%s+([%d%.e%+]+)") or text:match("^cloudflared_tunnel_ha_connections%s+([%d%.e%+]+)")
  r.connections = n and math.floor(tonumber(n) or 0) or nil
  r.version = text:match('build_info{[^}]-version="(%d+%.%d+%.%d+)"')
  return r
end

function M.metrics(E, addr)
  local try = {}
  if type(addr) == "string" and addr:match("^[%w%.%-]+:%d+$") then try[1] = addr end
  for _, a in ipairs(M.METRICS) do if a ~= addr then try[#try + 1] = a end end
  for _, a in ipairs(try) do
    local url = "http://" .. a .. "/metrics"
    local m = M.parse_metrics(E.sys.sh("uclient-fetch -q -T 2 -O - " .. url))
    if m then return m end
  end
end

function M.status(E, job)
  local sys = E.sys
  local sec = C.section(E, "cloudflare")
  local owned = sec.owner == "jiospidown"
  local bin = (owned and sec.bin and sec.bin ~= "" and sys.exists(sec.bin) and sec.bin) or first(sys, M.BIN)
  local kb = C.rss_kb(sys, "cloudflared")
  local r = { installed = bin ~= nil or kb ~= nil, managed = owned, running = kb ~= nil, rss_bytes = kb and kb * 1024 or nil }
  if kb then
    local m = M.metrics(E, owned and sec.metrics or nil)
    if m then r.connections, r.version = m.connections, m.version end
  end
  if owned then
    r.hostname = sec.hostname ~= "" and sec.hostname or nil
    r.enabled = sec.enabled == "1"
    r.verified = sec.verified == "1"
    r.verified_at = tonumber(sec.verified_at)
    r.checked_at = tonumber(sec.checked_at)
    r.verify = V.RESULTS[sec.verify or ""] and sec.verify or nil
    r.public_stopped = sec.public_stopped == "1"
    r.allow_public = sec.allow_public == "1"
    r.source = sec.source ~= "" and sec.source or nil
    r.mem_limit_mb = tonumber(sec.mem_limit_mb) or 32
    r.token_set = sys.lstat(M.TOKEN) ~= nil or nil
  end
  if job then r.state = "working"; r.job = job
  elseif not r.installed then r.state = owned and "missing" or "absent"
  elseif not owned then r.state = "outside"
  elseif r.public_stopped and not r.allow_public then r.state = "paused_public"
  elseif not r.enabled then r.state = "stopped"
  elseif not r.running then r.state = "error"; r.error = "not_running"
  elseif (r.connections or 0) == 0 then r.state = "connecting"
  else r.state = "running" end
  return r
end

------------------------------------------------------------------ check (root)
function M.check(E)
  local sys = E.sys
  local mem = C.mem(sys)
  local pl = C.platform(E)
  local r = { kind = "cloudflare", firmware = pl.firmware, pkg_manager = C.pkg_manager(pl), ram_total_kb = mem.total_kb,
              clock = C.clock_ok(sys), overlay_free_kb = C.overlay_free_kb(sys), ram_kb = M.RAM_KB, port = E.port }
  r.installed = first(sys, M.BIN) ~= nil
  local why
  if r.firmware == "vendor" then why = "vendor_firmware"
  elseif mem.total_kb and mem.total_kb < C.MIN_RAM_KB then why = "low_memory"
  elseif not r.clock then why = "clock" end
  r.ram_warn = mem.total_kb and mem.total_kb < C.WARN_RAM_KB or false
  if not why and not r.installed then
    local d, e = pl:dry_run(M.PKG)
    if not d and e == "no_pkg" then
      local pin = PINS.pick(sys.sh("uname -m"))
      if pin then d = { pkg = M.PKG, source = "static", version = pin.version, arch = pin.arch, download_bytes = pin.size, installed_bytes = pin.size, packages = {} }
      else e = "no_build" end
    end
    if d then
      r.install = d
      if r.overlay_free_kb and (d.installed_bytes or 0) > 0 and r.overlay_free_kb * 1024 < d.installed_bytes + 1048576 then why = "no_space" end
      if d.source == "static" and mem.avail_kb and mem.avail_kb * 1024 < d.download_bytes + 16 * 1048576 then why = "low_memory" end
    else why = e end
  end
  r.can_install = why == nil and not r.installed
  r.ok = why == nil
  r.why = why
  r.why_text = why and C.why_text("cloudflare", why, r) or nil
  r.checked_at = sys.time()
  return r
end

------------------------------------------------------------------ plan
local function mb(b) return b and string.format("%.0f MB", b / 1048576) or "an unknown amount" end
-- text: what happens; impact: what it costs or changes for you; tech: names and commands, for
-- the page's details disclosure only
function M.plan(E, o, chk)
  o = o or {}
  local a, need = {}, {}
  local function add(id, text, impact, consent, tech) a[#a + 1] = { id = id, text = text, impact = impact, consent = consent, tech = tech }; if consent then need[#need + 1] = consent end end
  add("token", "Save the tunnel token on the router", "Only the router's administrator account can read it. jiospidown never shows it again or writes it to a log.", nil, M.TOKEN .. ", mode 600")
  if chk and chk.install and not chk.installed then
    local d = chk.install
    if d.source == "static" then
      local pin = PINS.FILES[d.arch or ""]
      add("install", "Download Cloudflare Tunnel from Cloudflare (" .. mb(d.download_bytes) .. ")",
          "Your firmware's package list doesn't include it, so jiospidown downloads Cloudflare's official build and installs it only if its checksum matches. A firmware upgrade removes it.",
          "install", "cloudflared " .. (d.version or "") .. " linux-" .. (d.arch or "") .. (pin and (", SHA-256 " .. pin.sha256) or "") .. " → " .. PINS.PATH)
    else
      add("install", "Install Cloudflare Tunnel",
          string.format("Downloads %s and uses %s%s of storage. A firmware upgrade removes it; your settings are kept.", mb(d.download_bytes), d.estimated and "an estimated " or "about ", mb(d.installed_bytes)),
          "install", require("jiospidown.platform").install_cmd(d.manager, M.PKG) or M.PKG)
    end
  end
  add("service", "Run the tunnel as part of jiospidown",
      "Uses about " .. math.floor(M.RAM_KB / 1024) .. " MB of memory. Nothing else restarts.", nil,
      "service jiospidown-tunnel (GOMEMLIMIT=32MiB, token in its environment); the package's own cloudflared service stays off")
  add("verify", "Check that " .. (V.valid_host(o.hostname) and o.hostname or "your hostname") .. " asks for a Cloudflare Access sign-in",
      "If anyone on the internet can reach the dashboard's sign-in page without Access, jiospidown stops the tunnel and tells you.", nil,
      "anonymous GET https://<hostname>/api/remote/probe")
  return { actions = a, consents = need }
end

------------------------------------------------------------------ the job (remote-job.lua, root)
local STEP = { check = "Check this router", token = "Save the tunnel token", install = "Install Cloudflare Tunnel", service = "Start the tunnel",
  connect = "Connect to Cloudflare", verify = "Check that Cloudflare Access protects the dashboard" }
M.STEP = STEP
function M.steps(verb)
  local function s(ids) local o = {}; for _, k in ipairs(ids) do o[#o + 1] = { id = k, text = STEP[k] or k, status = "pending" } end; return o end
  if verb == "apply" then return s({ "check", "token", "install", "service", "connect", "verify" }) end
  if verb == "connect" or verb == "run_anyway" then return s({ "service", "connect", "verify" }) end
  if verb == "verify" then return s({ "verify" }) end
  if verb == "disconnect" then return { { id = "stop", text = "Stop the tunnel", status = "pending" } } end
  if verb == "remove" then return { { id = "stop", text = "Stop the tunnel", status = "pending" }, { id = "cleanup", text = "Delete the token and jiospidown's settings", status = "pending" },
    { id = "uninstall", text = "Uninstall Cloudflare Tunnel", status = "pending" } } end
  return {}
end

local function write_token(E, t)
  local sys = E.sys
  sys.exec("mkdir -p /etc/jiospidown; umask 077; rm -f '" .. M.TOKEN .. "'; : > '" .. M.TOKEN .. "'")
  local f = sys.open(M.TOKEN, "w")
  if not f then return false end
  f:write(t); f:close()
  sys.exec("chmod 600 '" .. M.TOKEN .. "'; chown root:root '" .. M.TOKEN .. "' 2>/dev/null")
  return true
end

local function sha256(sys, p)
  local s = (sys.sh("sha256sum '" .. p .. "'") or ""):match("^(%x+)")
  if not s then s = (sys.sh("openssl dgst -sha256 -r '" .. p .. "'") or ""):match("^(%x+)") end
  return s and s:lower()
end

local function install(J, E, chk)
  local sys = E.sys
  J:step("install", "running")
  local d = chk.install
  if d.source == "static" then
    local pin = PINS.pick(sys.sh("uname -m"))
    if not pin then J:step("install", "failed", "Cloudflare doesn't publish a build for this router's processor."); return false end
    -- downloaded into the job store's root-only directory under a name nobody can guess, so no
    -- other user can plant or swap the file between the download, the checksum and the move
    sys.exec("mkdir -p '" .. E.pdir .. "' && chmod 0700 '" .. E.pdir .. "'")
    local part = E.pdir .. "/cloudflared-" .. C.random_hex(sys, 8) .. ".part"
    J:step("install", "running", "Downloading " .. mb(pin.size) .. " from Cloudflare…", nil, pin.url)
    sys.run("uclient-fetch -q -T 60 -O '" .. part .. "' '" .. pin.url .. "' 2>&1")
    local got = sha256(sys, part)
    if got ~= pin.sha256 then sys.remove(part); J:step("install", "failed", "The download didn't match the expected checksum, so nothing was installed. Try again later.", nil, "sha256 " .. tostring(got)); return false end
    sys.exec("mkdir -p '" .. PINS.PATH:match("^(.*)/") .. "' && mv '" .. part .. "' '" .. PINS.PATH .. "' && chmod 755 '" .. PINS.PATH .. "'")
    if not sys.exists(PINS.PATH) then J:step("install", "failed", "Couldn't save the program to the router's storage. Free up space and try again.", nil, PINS.PATH); return false end
    C.set(E, "cloudflare", { source = "static", bin = PINS.PATH })
    J:step("install", "ok", "Version " .. pin.version .. ", checksum verified", nil, PINS.PATH)
    return true
  end
  local out = C.platform(E):install(M.PKG)
  local bin = first(sys, { "/usr/bin/cloudflared", "/usr/sbin/cloudflared" })
  if not bin then J:step("install", "failed", "Couldn't install Cloudflare Tunnel. Check the router's internet connection and try again.", nil, C.mask(out):sub(-300)); return false end
  -- the package's own service would pass the token on its command line: keep it off
  if sys.exists(M.PKG_INIT) then sys.exec(M.PKG_INIT .. " stop >/dev/null 2>&1; " .. M.PKG_INIT .. " disable >/dev/null 2>&1") end
  C.set(E, "cloudflare", { source = "feed", bin = bin })
  J:step("install", "ok")
  return true
end

local function tunnel(E, how) if E.sys.exists(M.INIT) then E.sys.exec(M.INIT .. " " .. how .. " >/dev/null 2>&1") end end
local function check_flag(E, on)
  local f = E.rdir .. "/tunnel-check"
  if on then E.sys.writef(f, tostring(E.sys.time())) else E.sys.remove(f) end
end

local function wait_connected(J, E, step)
  local sys = E.sys
  local sec = C.section(E, "cloudflare")
  J:step(step, "running")
  local t0 = sys.time()
  while sys.time() - t0 < M.CONNECT_S do
    local m = M.metrics(E, sec.metrics)
    if m and (m.connections or 0) > 0 then J:step(step, "ok", m.connections == 1 and "1 connection to Cloudflare" or (m.connections .. " connections to Cloudflare")); return true end
    sys.sleep(3)
  end
  J:step(step, "failed", "Couldn't connect to Cloudflare. Check the token and try again.", nil, "no ha_connections within " .. M.CONNECT_S .. " s")
  return false
end

-- the verification step; stops the tunnel when the hostname is public (owner decision)
local function verify(J, E, hostname, owned)
  local sys = E.sys
  J:step("verify", "running")
  local r
  local t0 = sys.time()
  repeat
    r = V.check(E, hostname)
    if r.result ~= "unreachable" then break end
    J:step("verify", "running", "Not reachable yet. Trying again…")
    sys.sleep(5)
  until sys.time() - t0 >= M.VERIFY_S
  J:set("result", r)
  local function why(res)
    if res.result == "verified" then return "Protected by Cloudflare Access" end
    if res.result == "exposed" then return "Anyone on the internet can reach the dashboard's sign-in page at " .. hostname .. "." end
    if res.result == "unreachable" then return "Couldn't reach " .. hostname .. " from the internet yet. Check its public hostname route in the Cloudflare dashboard, then check again." end
    return "Got an unexpected answer from " .. hostname .. (res.status and (" (HTTP " .. res.status .. ")") or "") .. ". Check its Access application, then check again."
  end
  local tech = (r.status and ("HTTP " .. r.status) or (r.detail or "")) .. (r.location_host and (" → " .. r.location_host) or "")
  if not owned then
    J:step("verify", r.result == "verified" and "ok" or "failed", why(r), nil, tech)
    return r
  end
  local sec = C.section(E, "cloudflare")
  local upd = { verify = r.result, checked_at = r.checked_at }
  if r.result == "verified" then
    upd.verified, upd.verified_at, upd.public_stopped, upd.allow_public = "1", r.checked_at, "0", "0"
    J:step("verify", "ok", why(r), nil, tech)
  elseif r.result == "exposed" then
    upd.verified = "0"
    if sec.allow_public == "1" then J:step("verify", "failed", why(r) .. " The tunnel keeps running because you chose Run anyway.", nil, tech)
    else
      tunnel(E, "stop"); upd.public_stopped = "1"
      J:step("verify", "failed", "Anyone on the internet could reach the dashboard's sign-in page, so jiospidown stopped the tunnel. Add a Cloudflare Access application for " .. hostname .. ", then check again.", nil, tech)
    end
  else
    upd.verified = "0"
    J:step("verify", "failed", why(r), nil, tech)
  end
  C.set(E, "cloudflare", upd)
  return r
end

function M.job(J, E, verb, a)
  local sys = E.sys
  local sec = C.section(E, "cloudflare")
  local owned = sec.owner == "jiospidown"
  if verb == "apply" then
    J:step("check", "running")
    local chk = M.check(E)
    if chk.installed and not owned then J:step("check", "failed", "Cloudflare Tunnel was set up on this router outside jiospidown, so jiospidown leaves it as it is."); return J:finish(false, "outside") end
    if not chk.ok then J:step("check", "failed", C.why_text("cloudflare", chk.why, chk)); return J:finish(false, chk.why) end
    if not V.valid_host(a.hostname) then J:step("check", "failed", "Enter the public hostname you added to this tunnel, such as router.example.com."); return J:finish(false, "hostname") end
    if not M.valid_token(a.token) and not (owned and sys.lstat(M.TOKEN)) then J:step("check", "failed", "Paste the tunnel token from the Cloudflare dashboard."); return J:finish(false, "token") end
    local consents = {}
    for _, c in ipairs(a.consents or {}) do consents[c] = true end
    for _, need in ipairs(M.plan(E, a, chk).consents) do if not consents[need] then J:step("check", "failed", "Confirm each change marked as needing your OK, then start again.", nil, "missing consent: " .. need); return J:finish(false, "consent") end end
    J:step("check", "ok")
    C.set(E, "cloudflare", { owner = "jiospidown", managed = "1", hostname = a.hostname, verified = "0", public_stopped = "0", allow_public = "0",
                             token_file = M.TOKEN, protocol = sec.protocol or "http2", mem_limit_mb = sec.mem_limit_mb or "32", metrics = sec.metrics or "127.0.0.1:20241" })
    J:step("token", "running")
    if M.valid_token(a.token) then
      if not write_token(E, a.token) then J:step("token", "failed", "Couldn't save the token on the router. Free up space and try again."); return J:finish(false, "token") end
      J:step("token", "ok")
    else J:step("token", "skipped", "Using the token you saved before") end
    if chk.installed then J:step("install", "skipped", "Already installed")
      if not sec.bin or sec.bin == "" then C.set(E, "cloudflare", { bin = first(sys, M.BIN), source = sys.exists(PINS.PATH) and "static" or "feed" }) end
    elseif not install(J, E, chk) then return J:finish(false, "install") end
    J:step("service", "running")
    C.set(E, "cloudflare", { enabled = "1" })
    sys.exec(M.INIT .. " enable >/dev/null 2>&1"); tunnel(E, "restart")
    J:step("service", "ok")
    if not wait_connected(J, E, "connect") then return J:finish(false, "connect") end
    local r = verify(J, E, a.hostname, true)
    return J:finish(r.result == "verified", r.result ~= "verified" and r.result or nil, r)
  end
  if verb == "verify" then
    if not owned then return (function() local r = verify(J, E, a.hostname, false); return J:finish(r.result == "verified", nil, r) end)() end
    local paused = sec.public_stopped == "1" and sec.allow_public ~= "1"
    if paused then
      -- run the tunnel just for the check
      J:step("connect", "running", nil, STEP.connect)
      check_flag(E, true); tunnel(E, "start")
      if not wait_connected(J, E, "connect") then check_flag(E, false); tunnel(E, "stop"); return J:finish(false, "connect") end
    end
    local r = verify(J, E, sec.hostname, true)
    check_flag(E, false)
    if paused and r.result ~= "verified" then tunnel(E, "stop") end
    return J:finish(r.result == "verified", r.result ~= "verified" and r.result or nil, r)
  end
  if verb == "connect" or verb == "run_anyway" then
    if not owned then return J:finish(false, "outside") end
    J:step("service", "running")
    local upd = { enabled = "1" }
    if verb == "run_anyway" then upd.allow_public, upd.public_stopped = "1", "0" end
    C.set(E, "cloudflare", upd)
    sys.exec(M.INIT .. " enable >/dev/null 2>&1"); tunnel(E, "restart")
    J:step("service", "ok")
    if not wait_connected(J, E, "connect") then return J:finish(false, "connect") end
    local r = verify(J, E, sec.hostname, true)
    return J:finish(r.result == "verified" or verb == "run_anyway", r.result ~= "verified" and r.result or nil, r)
  end
  if verb == "disconnect" then
    J:step("stop", "running")
    tunnel(E, "stop"); sys.exec(M.INIT .. " disable >/dev/null 2>&1")
    C.set(E, "cloudflare", { enabled = "0" })
    J:step("stop", "ok")
    return J:finish(true)
  end
  if verb == "remove" then
    J:step("stop", "running")
    tunnel(E, "stop"); sys.exec(M.INIT .. " disable >/dev/null 2>&1")
    J:step("stop", "ok")
    J:step("cleanup", "running")
    sys.exec("rm -f '" .. M.TOKEN .. "'")
    local src = sec.source
    C.set(E, "cloudflare", { enabled = "0", owner = "", hostname = "", verified = "0", verified_at = "", checked_at = "", verify = "",
                             public_stopped = "0", allow_public = "0", bin = "", source = "" })
    J:step("cleanup", "ok")
    if a.uninstall then
      J:step("uninstall", "running")
      if src == "static" then sys.exec("rm -f '" .. PINS.PATH .. "'"); J:step("uninstall", sys.exists(PINS.PATH) and "failed" or "ok", nil, nil, PINS.PATH)
      else
        local out = C.platform(E):remove(M.PKG)
        local left = first(sys, { "/usr/bin/cloudflared", "/usr/sbin/cloudflared" })
        if left then J:step("uninstall", "failed", "Couldn't uninstall Cloudflare Tunnel. Try again, or remove it in System → Software.", nil, C.mask(out):sub(-200))
        else J:step("uninstall", "ok") end
      end
    else J:step("uninstall", "skipped", "Cloudflare Tunnel stays installed") end
    return J:finish(true)
  end
  return J:finish(false, "verb")
end

function M.logs(E) return { lines = C.logs(E.sys, { "cloudflared", "jiospidown-tunnel", "tunnel-run" }, 50) } end

return M
