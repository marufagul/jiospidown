-- remote/tailscale: guided Tailscale (plan 17.3, owner decisions 18.1).
--
--   status(E) -> { installed, managed, state, backend, name, ip4, ip6, dns_name, url, auth_url?,
--                  ssh, routes = [ { cidr, approved } ], expose, rss_bytes, version, fw_zone, notes }
--     state: absent | outside | missing | stopped | needs_login | needs_approval | starting |
--            running | error. `outside`: installed or running, not set up by jiospidown: status only,
--            and nothing here ever changes it (no auth URL either).
--   check(E) -> the doctor check `remote.tailscale` + { install = dry run, can_install, why }   root
--   plan(E, opts, chk) -> { actions = [ { id, text, impact, consent } ], consents = [ ids ] }
--   job(J, E, verb, args)        verbs apply | connect | disconnect | remove | signin   (remote-job.lua)
--   logs(E) -> { lines }         root (logread)
--
-- Options (opts): dashboard (default true; `tailscale serve`, or `expose = "bind"`: listen on the
-- Tailscale address behind the firewall zone), ssh (the router's own SSH server over Tailscale:
-- owner decision, needs the zone), routes (advertise the LAN; needs the zone and approval in the
-- admin console). DNS is always --accept-dns=false. The zone is added only with the `fw_zone`
-- consent; it is named jiospidown_ts and jiospidown removes only what it added.
local C = require "jiospidown.remote.common"
local M = {}

M.PKG = "tailscale"
M.BIN = { "/usr/sbin/tailscale", "/usr/bin/tailscale" }
M.INIT = "/etc/init.d/tailscale"
M.ZONE = "jiospidown_ts"
M.DEV = "tailscale0"
M.RAM_KB = 40 * 1024          -- expected use, for the plan text (not measured on OpenWrt yet)
M.SIGNIN_S = 600
M.STATES = { Running = "running", NeedsLogin = "needs_login", NeedsMachineAuth = "needs_approval", Stopped = "stopped", Starting = "starting", NoState = "starting" }

-- a UCI option that may be a list, a single value or missing -> a list
function M.list(v) if type(v) == "table" then return v end; if v == nil or v == "" then return {} end; return { v } end
local function first(sys, list) for _, p in ipairs(list) do if sys.exists(p) then return p end end end
M.bin = function(E) return first(E.sys, M.BIN) end

-- `tailscale status --json`. auth_url only when asked for (jiospidown's own install)
function M.parse_status(text, json, with_auth)
  local ok, t = pcall(json.parse, text or "")
  if not ok or type(t) ~= "table" then return nil end
  local r = { backend = M.STATES[t.BackendState] and t.BackendState or nil }
  local v = type(t.Version) == "string" and t.Version:match("^(%d+%.%d+%.%d+)")
  r.version = v or nil
  local self = type(t.Self) == "table" and t.Self or {}
  if type(self.DNSName) == "string" and self.DNSName:match("^[%w%.%-]+$") then r.dns_name = self.DNSName:gsub("%.$", "") end
  if r.dns_name == "" then r.dns_name = nil end
  r.name = type(self.HostName) == "string" and self.HostName:match("^[%w%.%-_ ]+$") and self.HostName or nil
  for _, ip in ipairs(type(self.TailscaleIPs) == "table" and self.TailscaleIPs or (type(t.TailscaleIPs) == "table" and t.TailscaleIPs) or {}) do
    if type(ip) == "string" then
      if not r.ip4 and ip:match("^%d+%.%d+%.%d+%.%d+$") then r.ip4 = ip
      elseif not r.ip6 and ip:match("^[%x:]+$") and ip:find(":", 1, true) then r.ip6 = ip end
    end
  end
  r.allowed = {}
  for _, a in ipairs(type(self.AllowedIPs) == "table" and self.AllowedIPs or {}) do if type(a) == "string" then r.allowed[a] = true end end
  for _, a in ipairs(type(self.PrimaryRoutes) == "table" and self.PrimaryRoutes or {}) do if type(a) == "string" then r.allowed[a] = true end end
  if with_auth and type(t.AuthURL) == "string" and t.AuthURL:match("^https://login%.tailscale%.com/[%w%./%?=&_%-]+$") then r.auth_url = t.AuthURL end
  return r
end

function M.read_status(E, with_auth)
  local bin = M.bin(E)
  if not bin then return nil end
  return M.parse_status(E.sys.sh(bin .. " status --json --peers=false"), E.sys.json, with_auth)
end

-- dropbear's ports and whether it is limited to some interface (jiospidown never changes dropbear)
function M.dropbear(E)
  local CONFIG = require "jiospidown.config"
  local ports, ifaces = {}, {}
  for _, s in ipairs(CONFIG.parse_uci_show(E.sys.uci_show("dropbear"))) do
    if s.type == "dropbear" and s.o.enable ~= "0" then
      local p = tonumber(s.o.Port) or 22
      ports[#ports + 1] = p
      if s.o.Interface and s.o.Interface ~= "" then ifaces[#ifaces + 1] = s.o.Interface end
    end
  end
  if #ports == 0 then ports = { 22 } end
  return { ports = ports, ifaces = ifaces }
end

function M.status(E, job)
  local sys = E.sys
  local sec = C.section(E, "tailscale")
  local owned = sec.owner == "jiospidown"
  local bin = M.bin(E)
  local kb = C.rss_kb(sys, "tailscaled")
  local r = { installed = bin ~= nil or kb ~= nil, managed = owned, running = kb ~= nil, rss_bytes = kb and kb * 1024 or nil,
              expose = sec.expose or "serve", ssh = sec.ssh == "1", fw_zone = sec.fw_zone == "1", enabled = sec.enabled == "1" }
  local st = (bin and kb) and M.read_status(E, owned) or nil
  if st then
    for _, k in ipairs({ "version", "dns_name", "name", "ip4", "ip6", "auth_url" }) do r[k] = st[k] end
    r.backend = st.backend
  end
  if owned then
    r.routes = {}
    for _, c in ipairs(M.list(sec.advertise_routes)) do if c ~= "" then r.routes[#r.routes + 1] = { cidr = c, approved = st and st.allowed and st.allowed[c] == true or false } end end
    if sec.dashboard ~= "0" and r.dns_name then
      r.url = sec.expose == "bind" and r.ip4 and ("http://" .. r.ip4 .. ":" .. E.port .. "/") or ("https://" .. r.dns_name .. "/")
    end
  end
  if job then r.state = "working"; r.job = job
  elseif not r.installed then r.state = owned and "missing" or "absent"
  elseif not owned then r.state = "outside"
  elseif not r.enabled then r.state = "stopped"
  elseif not r.running then r.state = "error"; r.error = "not_running"
  else r.state = st and M.STATES[st.backend or ""] or "starting" end
  if r.state ~= "needs_login" then r.auth_url = nil end
  return r
end

------------------------------------------------------------------ check (root)
function M.check(E)
  local sys = E.sys
  local mem = C.mem(sys)
  local pl = C.platform(E)
  local r = { kind = "tailscale", firmware = pl.firmware, pkg_manager = C.pkg_manager(pl), ram_total_kb = mem.total_kb,
              tun = sys.exists("/dev/net/tun"), clock = C.clock_ok(sys), overlay_free_kb = C.overlay_free_kb(sys), ram_kb = M.RAM_KB }
  r.installed = M.bin(E) ~= nil
  local why
  if r.firmware == "vendor" then why = "vendor_firmware"
  elseif mem.total_kb and mem.total_kb < C.MIN_RAM_KB then why = "low_memory"
  elseif not r.clock then why = "clock" end
  r.ram_warn = mem.total_kb and mem.total_kb < C.WARN_RAM_KB or false
  if not why and not r.installed then
    local d, e = pl:dry_run(M.PKG)
    if d then
      r.install = d
      for _, p in ipairs(d.packages) do if p.name == "kmod-tun" then r.tun = true end end
      if r.overlay_free_kb and d.installed_bytes > 0 and r.overlay_free_kb * 1024 < d.installed_bytes + 1048576 then why = "no_space" end
    else why = e end
  end
  if not why and not r.tun and not r.installed then why = "no_tun" end
  r.can_install = why == nil and not r.installed
  r.ok = why == nil
  r.why = why
  r.why_text = why and C.why_text("tailscale", why, r) or nil
  r.lan_routes = C.lan_routes(E)
  r.dropbear = M.dropbear(E)
  r.checked_at = sys.time()
  return r
end

------------------------------------------------------------------ plan
local function mb(b) return b and string.format("%.0f MB", b / 1048576) or "an unknown amount" end
M.mb = mb

function M.needs_zone(o) return o.ssh == true or o.routes == true or (o.dashboard ~= false and o.expose == "bind") end

function M.plan(E, o, chk)
  o = o or {}
  local a, need = {}, {}
  -- text: what happens; impact: what it costs or changes for you; tech: names and commands, for
  -- the page's details disclosure only
  local function add(id, text, impact, consent, tech) a[#a + 1] = { id = id, text = text, impact = impact, consent = consent, tech = tech }; if consent then need[#need + 1] = consent end end
  local port = E and E.port or 9080
  if chk and chk.install and not chk.installed then
    local d = chk.install
    local names = {}
    for _, p in ipairs(d.packages or {}) do names[#names + 1] = p.name .. (p.version and (" " .. p.version) or "") end
    add("install", "Install Tailscale",
        string.format("Downloads %s and uses %s%s of storage, plus about %d MB of memory while it runs. A firmware upgrade removes it; your settings are kept.",
          mb(d.download_bytes), d.estimated and "an estimated " or "about ", mb(d.installed_bytes), math.floor(M.RAM_KB / 1024)),
        "install", (require("jiospidown.platform").install_cmd(d.manager, M.PKG) or M.PKG) .. (#names > 0 and (" (" .. table.concat(names, ", ") .. ")") or ""))
  end
  add("start", "Start Tailscale and sign in", "Tailscale won't change this router's DNS settings. Nothing else restarts.", nil, "tailscale up --accept-dns=false")
  if o.dashboard ~= false then
    if o.expose == "bind" then
      add("dashboard", "Open this dashboard at the router's Tailscale address",
          "The dashboard restarts for about a second and still asks for your password.", nil, "listen on <Tailscale IPv4>:" .. port)
    else
      add("dashboard", "Open this dashboard from your tailnet over HTTPS",
          "Only devices in your tailnet can open it. The dashboard restarts for about a second and still asks for your password.", nil,
          "tailscale serve --bg http://127.0.0.1:" .. port)
    end
  end
  if o.ssh then
    local db = chk and chk.dropbear or { ports = { 22 }, ifaces = {} }
    local note = #db.ifaces > 0 and (" Your SSH server only listens on " .. table.concat(db.ifaces, ", ") .. ", so it may not answer over Tailscale. jiospidown doesn't change your SSH settings.") or ""
    add("ssh", "Allow SSH to this router from your tailnet", "Your SSH keys and password keep working." .. note, nil, "dropbear port " .. table.concat(db.ports, ", "))
  end
  if o.routes then
    local r = chk and chk.lan_routes or {}
    add("routes", "Make your home network reachable from your tailnet",
        "Every device on " .. (#r > 0 and table.concat(r, ", ") or "your home network") .. " becomes reachable from your tailnet. You also need to approve the route in the Tailscale admin console.",
        "routes", "--advertise-routes=" .. table.concat(r, ","))
  end
  if M.needs_zone(o) then
    add("fw_zone", "Add a firewall zone for Tailscale",
        "It lets in only what you chose above. The firewall reloads; existing connections should continue.", "fw_zone",
        "zone " .. M.ZONE .. " on " .. M.DEV .. ", input REJECT")
  end
  return { actions = a, consents = need }
end

------------------------------------------------------------------ firewall zone (root, with consent)
local function zone_conflict(E)
  local CONFIG = require "jiospidown.config"
  for _, s in ipairs(CONFIG.parse_uci_show(E.sys.uci_show("firewall"))) do
    if s.type == "zone" and s.name ~= M.ZONE then
      local devs = type(s.o.device) == "table" and s.o.device or { s.o.device }
      local nets = type(s.o.network) == "table" and s.o.network or { s.o.network }
      for _, d in ipairs(devs) do if d == M.DEV then return s.o.name or "?" end end
      for _, n in ipairs(nets) do if n == "tailscale" then return s.o.name or "?" end end
      if s.o.name == M.ZONE then return M.ZONE end
    end
  end
end
local function has_lan_zone(E)
  local CONFIG = require "jiospidown.config"
  for _, s in ipairs(CONFIG.parse_uci_show(E.sys.uci_show("firewall"))) do if s.type == "zone" and s.o.name == "lan" then return true end end
  return false
end

function M.zone_cmds(o, ports, dash_port)
  local f = "firewall." .. M.ZONE
  local c = { "uci -q delete " .. f, "uci -q delete " .. f .. "_ssh", "uci -q delete " .. f .. "_dash", "uci -q delete " .. f .. "_lan",
    "uci -q set " .. f .. "=zone", "uci -q set " .. f .. ".name='" .. M.ZONE .. "'", "uci -q set " .. f .. ".input='REJECT'",
    "uci -q set " .. f .. ".output='ACCEPT'", "uci -q set " .. f .. ".forward='REJECT'", "uci -q add_list " .. f .. ".device='" .. M.DEV .. "'" }
  local function rule(sfx, name, port)
    local r = f .. "_" .. sfx
    for _, x in ipairs({ "=rule", ".name='" .. name .. "'", ".src='" .. M.ZONE .. "'", ".proto='tcp'", ".dest_port='" .. port .. "'", ".target='ACCEPT'" }) do
      c[#c + 1] = "uci -q set " .. r .. x
    end
  end
  if o.ssh then rule("ssh", "jiospidown: SSH over Tailscale", table.concat(ports or { 22 }, " ")) end
  if o.dashboard ~= false and o.expose == "bind" then rule("dash", "jiospidown: dashboard over Tailscale", tostring(dash_port)) end
  if o.routes then for _, x in ipairs({ "=forwarding", ".src='" .. M.ZONE .. "'", ".dest='lan'" }) do c[#c + 1] = "uci -q set " .. f .. "_lan" .. x end end
  c[#c + 1] = "uci -q commit firewall"
  return c
end

function M.zone_remove_cmds()
  local f = "firewall." .. M.ZONE
  return { "uci -q delete " .. f, "uci -q delete " .. f .. "_ssh", "uci -q delete " .. f .. "_dash", "uci -q delete " .. f .. "_lan", "uci -q commit firewall" }
end

------------------------------------------------------------------ dashboard listener
local function listen_add(E, addr)
  for _, l in ipairs(E.listen) do if l == addr then return false end end
  local l = {}
  for _, x in ipairs(E.listen) do l[#l + 1] = x end
  l[#l + 1] = addr
  C.set(E, "server", { listen = l }, "server")
  E.listen = l
  if E.sys.exists("/etc/init.d/jiospidown") then E.sys.exec("/etc/init.d/jiospidown start >/dev/null 2>&1") end   -- re-points the web server only
  return true
end
local function listen_drop(E, addr)
  local l, found = {}, false
  for _, x in ipairs(E.listen) do if x == addr then found = true else l[#l + 1] = x end end
  if not found or #l == 0 then return false end
  C.set(E, "server", { listen = l }, "server")
  E.listen = l
  if E.sys.exists("/etc/init.d/jiospidown") then E.sys.exec("/etc/init.d/jiospidown start >/dev/null 2>&1") end
  return true
end

------------------------------------------------------------------ the job (remote-job.lua, root)
local function wait_daemon(E, s)
  for _ = 1, s do
    local st = M.read_status(E, true)
    if st and st.backend then return st end
    E.sys.sleep(1)
  end
end

local function bg(E, name, cmd)
  local log, pidf = E.pdir .. "/" .. name .. ".log", E.pdir .. "/" .. name .. ".pid"
  E.sys.remove(log)
  -- no subshell: $! is the command itself, so kill() reaches it
  E.sys.exec(cmd .. " </dev/null >'" .. log .. "' 2>&1 & echo $! > '" .. pidf .. "'")
  return tonumber((E.sys.readf(pidf) or ""):match("%d+")), log
end
local function alive(E, pid) return pid and E.sys.kill(pid, 0) end

local STEP = { check = "Check this router", install = "Install Tailscale", firewall = "Add the firewall zone",
  service = "Start Tailscale", signin = "Sign in to Tailscale", dashboard = "Open the dashboard from your tailnet", done = "Done" }
M.STEP = STEP
function M.steps(verb, o)
  if verb == "apply" then
    local s = { { id = "check", text = STEP.check, status = "pending" }, { id = "install", text = STEP.install, status = "pending" } }
    if M.needs_zone(o or {}) then s[#s + 1] = { id = "firewall", text = STEP.firewall, status = "pending" } end
    for _, k in ipairs({ "service", "signin" }) do s[#s + 1] = { id = k, text = STEP[k], status = "pending" } end
    if (o or {}).dashboard ~= false then s[#s + 1] = { id = "dashboard", text = STEP.dashboard, status = "pending" } end
    return s
  end
  if verb == "connect" then return { { id = "service", text = STEP.service, status = "pending" }, { id = "signin", text = STEP.signin, status = "pending" } } end
  if verb == "disconnect" then return { { id = "stop", text = "Turn off Tailscale", status = "pending" } } end
  if verb == "remove" then return { { id = "logout", text = "Sign out of Tailscale", status = "pending" }, { id = "cleanup", text = "Remove jiospidown's firewall zone and settings", status = "pending" },
    { id = "uninstall", text = "Uninstall Tailscale", status = "pending" } } end
  return {}
end

-- `tailscale up` with the options; returns the flags (no auth key in it)
function M.up_flags(o, routes)
  local f = { "--reset", "--accept-dns=false" }
  if o.routes and routes and #routes > 0 then f[#f + 1] = "--advertise-routes=" .. table.concat(routes, ",") end
  return table.concat(f, " ")
end

local function signin(J, E, o, routes)
  local sys, bin = E.sys, M.bin(E)
  J:step("signin", "running")
  local akf = E.pdir .. "/" .. J.j.id .. ".authkey"
  local keyed = false
  local function start_up()
    keyed = sys.exists(akf)
    local key = keyed and (" --auth-key=file:" .. akf) or ""
    return bg(E, "ts-up", bin .. " up " .. M.up_flags(o, routes) .. key)
  end
  local pid = start_up()
  local t0 = sys.time()
  while sys.time() - t0 < M.SIGNIN_S do
    sys.sleep(2)
    if sys.exists(E.pdir .. "/" .. J.j.id .. ".authkey.new") then   -- "I have an auth key" while waiting
      sys.rename(E.pdir .. "/" .. J.j.id .. ".authkey.new", akf)
      if alive(E, pid) then sys.kill(pid, 15) end
      J:set("auth_url", nil); J:step("signin", "running", "Signing in with your auth key")
      pid = start_up()
    end
    local st = M.read_status(E, true) or {}
    if st.backend == "Running" then
      sys.remove(akf)
      J:set("auth_url", nil); J:set("needs", nil)
      J:step("signin", "ok", st.dns_name and ("Signed in as " .. st.dns_name) or nil)
      return true, st
    elseif st.backend == "NeedsLogin" and st.auth_url and J.j.auth_url ~= st.auth_url then
      J:set("auth_url", st.auth_url); J:step("signin", "running", "Waiting for you to sign in")
    elseif st.backend == "NeedsMachineAuth" and J.j.needs ~= "approval" then
      J:set("auth_url", nil); J:set("needs", "approval"); J:step("signin", "running", "Waiting for approval in the Tailscale admin console")
    end
    if not alive(E, pid) and st.backend ~= "Running" then
      if keyed then   -- `up` with an auth key ended without signing in: the key was refused
        sys.remove(akf)
        J:step("signin", "failed", "Tailscale didn't accept the auth key. Create a new key in the Tailscale admin console and try again.", nil,
          C.mask((sys.readf(E.pdir .. "/ts-up.log") or ""):gsub("%s+", " ")):sub(1, 300))
        return false, "signin"
      end
      if st.backend ~= "NeedsMachineAuth" and not st.auth_url then pid = start_up() end
    end
  end
  if alive(E, pid) then sys.kill(pid, 15) end
  sys.remove(akf)
  J:set("auth_url", nil)
  J:step("signin", "failed", "No one signed in within 10 minutes. Start again when you're ready.")
  return false, "signin_timeout"
end

-- tailscale serve for the dashboard; it may wait for HTTPS to be turned on for the tailnet
local function serve(J, E)
  local sys, bin = E.sys, M.bin(E)
  J:step("dashboard", "running")
  if listen_add(E, "127.0.0.1") then C.set(E, "tailscale", { listen_added = "127.0.0.1" }) end
  local pid, log = bg(E, "ts-serve", bin .. " serve --bg http://127.0.0.1:" .. E.port)
  local t0 = sys.time()
  while alive(E, pid) and sys.time() - t0 < M.SIGNIN_S do
    sys.sleep(2)
    local out = sys.readf(log) or ""
    local link = out:match("(https://login%.tailscale%.com/f/serve[%w%./%?=&_%-]*)")
    if link and J.j.needs ~= "serve_enable" then
      J:set("needs", "serve_enable"); J:set("needs_url", link)
      J:step("dashboard", "running", "Turn on HTTPS certificates in the Tailscale admin console. Setup continues once they're on.")
    end
  end
  if alive(E, pid) then sys.kill(pid, 15) end
  J:set("needs", nil); J:set("needs_url", nil)
  local st = sys.sh(bin .. " serve status --json") or ""
  if st:find("127.0.0.1:" .. E.port, 1, true) then
    J:step("dashboard", "ok")
    return true
  end
  local why = C.mask((sys.readf(log) or ""):gsub("%s+", " ")):sub(1, 240)
  J:step("dashboard", "failed", "Tailscale couldn't share the dashboard. You can open it at the router's Tailscale address instead.", nil,
    why ~= "" and why or "tailscale serve did not start")
  J:set("needs", "bind_fallback")
  return false
end

local function bind(J, E, st)
  J:step("dashboard", "running")
  if not (st and st.ip4) then J:step("dashboard", "failed", "Tailscale hasn't given this router an address yet. Try again in a minute."); return false end
  if listen_add(E, st.ip4) then C.set(E, "tailscale", { listen_added = st.ip4 }) end
  J:step("dashboard", "ok", "http://" .. st.ip4 .. ":" .. E.port .. "/", nil, "listen " .. st.ip4)
  return true
end

local function service_start(E)
  local sys = E.sys
  if sys.exists(M.INIT) then sys.exec(M.INIT .. " enable >/dev/null 2>&1; " .. M.INIT .. " start >/dev/null 2>&1") end
  return wait_daemon(E, 20)
end

function M.job(J, E, verb, a)
  local sys = E.sys
  local o = a.options or {}
  local pl = C.platform(E)
  if verb == "apply" or verb == "connect" then
    local sec = C.section(E, "tailscale")
    if verb == "connect" then
      o = { dashboard = sec.dashboard ~= "0", ssh = sec.ssh == "1", routes = sec.routes == "1", expose = sec.expose }
    else
      J:step("check", "running")
      local chk = M.check(E)
      if chk.installed and sec.owner ~= "jiospidown" then J:step("check", "failed", "Tailscale was set up on this router outside jiospidown, so jiospidown leaves it as it is."); return J:finish(false, "outside") end
      if not chk.ok and not (chk.installed and chk.why == nil) then J:step("check", "failed", C.why_text("tailscale", chk.why, chk)); return J:finish(false, chk.why) end
      J:step("check", "ok")
      local consents = {}
      for _, c in ipairs(a.consents or {}) do consents[c] = true end
      for _, need in ipairs(M.plan(E, o, chk).consents) do
        if not consents[need] then J:step("check", "failed", "Confirm each change marked as needing your OK, then start again.", nil, "missing consent: " .. need); return J:finish(false, "consent") end
      end
      if M.needs_zone(o) then
        local z = zone_conflict(E)
        if z then J:step("check", "failed", "Your firewall already has a zone for Tailscale (\"" .. z .. "\"), so jiospidown leaves it as it is. Turn off SSH and home-network sharing here, or use that zone.", nil, "zone " .. z .. " covers " .. M.DEV); return J:finish(false, "zone_conflict") end
        if o.routes and not has_lan_zone(E) then J:step("check", "failed", "Your firewall has no zone named \"lan\", so jiospidown can't share your home network. Turn off home-network sharing and try again."); return J:finish(false, "no_lan_zone") end
      end
      -- from here on the install is jiospidown's (so Remove can undo a half-done one)
      C.set(E, "tailscale", { owner = "jiospidown", managed = "1", dashboard = o.dashboard ~= false, ssh = o.ssh == true, routes = o.routes == true,
                              expose = o.expose == "bind" and "bind" or "serve", advertise_routes = o.routes and chk.lan_routes or {} })
      if chk.installed then J:step("install", "skipped", "Already installed")
      else
        J:step("install", "running")
        local out = pl:install(M.PKG)
        if not M.bin(E) then J:step("install", "failed", "Couldn't install Tailscale. Check the router's internet connection and try again.", nil, C.mask(out):sub(-300)); return J:finish(false, "install") end
        J:step("install", "ok")
      end
      if M.needs_zone(o) then
        J:step("firewall", "running")
        sys.exec(table.concat(M.zone_cmds(o, chk.dropbear.ports, E.port), "; "))
        sys.exec("/etc/init.d/firewall reload >/dev/null 2>&1")
        C.set(E, "tailscale", { fw_zone = "1" })
        J:step("firewall", "ok", nil, nil, M.ZONE)
      end
    end
    J:step("service", "running")
    C.set(E, "tailscale", { enabled = "1" })
    local st = service_start(E)
    if not st then J:step("service", "failed", "Tailscale didn't start. Try again, or open the log for details.", nil, "tailscaled did not answer"); return J:finish(false, "service") end
    J:step("service", "ok")
    local ok, st2 = signin(J, E, o, M.list(C.section(E, "tailscale").advertise_routes))
    if not ok then return J:finish(false, st2) end
    if o.dashboard ~= false and verb == "apply" then
      local done = o.expose == "bind" and bind(J, E, st2) or (o.expose ~= "bind" and serve(J, E))
      if not done then return J:finish(false, o.expose == "bind" and "bind" or "serve") end
    end
    return J:finish(true)
  end
  if verb == "signin" then return J:finish(true) end
  if verb == "disconnect" then
    J:step("stop", "running")
    local bin = M.bin(E)
    if bin then sys.sh(bin .. " down") end
    if sys.exists(M.INIT) then sys.exec(M.INIT .. " stop >/dev/null 2>&1; " .. M.INIT .. " disable >/dev/null 2>&1") end
    C.set(E, "tailscale", { enabled = "0" })
    J:step("stop", "ok")
    return J:finish(true)
  end
  if verb == "remove" then
    local sec = C.section(E, "tailscale")
    J:step("logout", "running")
    local bin = M.bin(E)
    if bin and C.rss_kb(sys, "tailscaled") then sys.sh(bin .. " serve reset"); sys.sh(bin .. " logout") end
    if sys.exists(M.INIT) then sys.exec(M.INIT .. " stop >/dev/null 2>&1; " .. M.INIT .. " disable >/dev/null 2>&1") end
    J:step("logout", "ok")
    J:step("cleanup", "running")
    if sec.fw_zone == "1" then sys.exec(table.concat(M.zone_remove_cmds(), "; ")); sys.exec("/etc/init.d/firewall reload >/dev/null 2>&1") end
    if sec.listen_added and sec.listen_added ~= "" then listen_drop(E, sec.listen_added) end
    sys.exec("rm -f /etc/tailscale/tailscaled.state")
    C.set(E, "tailscale", { enabled = "0", owner = "", fw_zone = "0", listen_added = "", advertise_routes = {}, ssh = "0", routes = "0" })
    J:step("cleanup", "ok")
    if a.uninstall and pl.manager ~= "none" then
      J:step("uninstall", "running")
      local out = pl:remove(M.PKG)
      if M.bin(E) then J:step("uninstall", "failed", "Couldn't uninstall Tailscale. Try again, or remove it in System → Software.", nil, C.mask(out):sub(-200))
      else J:step("uninstall", "ok") end
    else J:step("uninstall", "skipped", "Tailscale stays installed") end
    return J:finish(true)
  end
  return J:finish(false, "verb")
end

function M.logs(E) return { lines = C.logs(E.sys, { "tailscale" }, 50) } end

return M
