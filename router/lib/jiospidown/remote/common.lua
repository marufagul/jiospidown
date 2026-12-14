-- remote/common: what the Tailscale and Cloudflare Tunnel modules share (plan 17.2).
--
--   env(o) -> E            the environment every remote function takes:
--                          { sys, cfg, base, run, port, web_user }
--   section(E, kind)       the `config remote '<kind>'` options as stored (settings.lua)
--   set(E, kind, t)        write options (string/number/bool; a table is a list); root only
--   platform(E)            the package manager and firmware kind (platform.lua: manager,
--                          firmware, dry_run, install, remove, install_cmd)
--   mem(sys)               { total_kb, avail_kb }
--   rss_kb(sys, name)      resident memory of a running program, or nil when it is not running
--   overlay_free_kb(sys)
--   mask(line)             a log line with tokens, keys, sign-in links and e-mail addresses masked
--   clean(v)               a value safe to put in single quotes in a shell command, or nil
-- Parsers are pure functions; tests feed them recorded output (tests/fixtures/remote/).
local M = {}

M.MIN_RAM_KB = 64 * 1024     -- refuse to install under this much RAM (plan 17.2)
M.WARN_RAM_KB = 128 * 1024   -- warn under this
M.KINDS = { tailscale = true, cloudflare = true, wireguard = true }
M.NAMES = { tailscale = "Tailscale", cloudflare = "Cloudflare Tunnel", wireguard = "WireGuard" }

-- why a check refused: one sentence that says what to do (the page shows it as is)
function M.why_text(kind, why, chk)
  local n = M.NAMES[kind] or kind
  local need = chk and chk.install and chk.install.installed_bytes and string.format(" (about %.0f MB)", chk.install.installed_bytes / 1048576) or ""
  local t = {
    vendor_firmware = "This router's firmware can't add packages, so jiospidown can only show remote access that's already set up.",
    low_memory = "This router has too little free memory to run " .. n .. " safely.",
    clock = "The router's clock is wrong, so secure downloads would fail. Check System → Time, then check again.",
    no_space = "There isn't enough free storage for " .. n .. need .. ". Free up space, then check again.",
    offline = "Couldn't reach the package server. Check the router's internet connection, then check again.",
    no_pkg = "Your firmware's package list doesn't include " .. n .. ".",
    no_pkg_manager = "This firmware has no package manager, so jiospidown can't install " .. n .. ".",
    no_tun = "This firmware lacks the TUN driver that Tailscale needs.",
    no_build = "Cloudflare doesn't publish a build for this router's processor.",
  }
  return t[why] or ("Couldn't check this router (" .. tostring(why) .. "). Try again.")
end

------------------------------------------------------------------ environment
function M.env(o)
  o = o or {}
  local sys = o.sys or require "jiospidown.sys"
  local cfg = o.cfg or {}
  local base = (o.base or cfg.base or "."):gsub("/+$", "")
  local E = { sys = sys, cfg = cfg, base = base, run = (o.run or cfg.run_dir or "/tmp/jiospidown"):gsub("/+$", ""),
              data = o.data or cfg.data_dir or (base .. "/data"), scriptenv = o.scriptenv or "" }
  E.rdir = E.run .. "/remote"            -- job progress, results (root, group web user)
  E.pdir = E.rdir .. "/private"          -- requests with secrets in them (root only)
  local srv = M.section(E, "server", "server")
  E.port = tonumber(o.port or srv.port) or 9080
  E.web_user = srv.user or "jiospidown"
  E.listen = type(srv.listen) == "table" and srv.listen or (srv.listen and { srv.listen } or {})
  return E
end

local function store(E) return require("jiospidown.settings").load(E.base, { sys = E.sys }) end

-- options of `config <typ> '<name>'`; typ defaults to "remote"
function M.section(E, name, typ)
  for _, s in ipairs(store(E).secs) do
    if s.type == (typ or "remote") and s.name == name then return s.o or {} end
  end
  return {}
end

function M.clean(v)
  if type(v) == "boolean" then return v and "1" or "0" end
  if type(v) == "number" then return tostring(v) end
  if type(v) ~= "string" or #v > 300 or not v:match("^[%w%._:/@%-%+, ]*$") then return nil end
  return v
end

-- write options of `config remote '<kind>'` (or another section with typ); false/"" clears a list
function M.set(E, kind, t, typ)
  local S = require "jiospidown.settings"
  local st = store(E)
  for k, v in pairs(t) do
    assert(k:match("^[%w_]+$"), "option name")
    if type(v) == "table" then
      local l = {}
      for _, x in ipairs(v) do l[#l + 1] = assert(M.clean(x), "value") end
      v = l
    else v = assert(M.clean(v), "value") end
    S.set(st, kind, typ or "remote", k, v)
  end
  return S.commit(st)
end

------------------------------------------------------------------ system
function M.platform(E) return require("jiospidown.platform").open({ sys = E.sys, cfg = E.cfg }) end
-- the manager's name for a status reply (nil on vendor firmware)
function M.pkg_manager(p) return p.manager ~= "none" and p.manager or nil end

function M.parse_meminfo(text)
  local t = tonumber((text or ""):match("MemTotal:%s*(%d+)"))
  local a = tonumber((text or ""):match("MemAvailable:%s*(%d+)")) or tonumber((text or ""):match("MemFree:%s*(%d+)"))
  return { total_kb = t, avail_kb = a }
end
function M.mem(sys) return M.parse_meminfo(sys.readf("/proc/meminfo")) end

function M.rss_kb(sys, name)
  local pid = (sys.sh("pidof " .. name) or ""):match("^%s*(%d+)")
  if not pid then return nil end
  local st = sys.readf("/proc/" .. pid .. "/status") or ""
  return tonumber(st:match("VmRSS:%s*(%d+)")) or 0
end

function M.overlay_free_kb(sys)
  for _, p in ipairs({ "/overlay", "/" }) do
    local v = sys.statvfs and sys.lstat(p) and sys.statvfs(p)
    if v and v.free then return math.floor(v.free / 1024) end
  end
  return nil
end

function M.clock_ok(sys) return sys.time() > 1704067200 end   -- after 2024-01-01: TLS can work

------------------------------------------------------------------ logs
-- secrets that can appear in tailscaled / cloudflared log lines
function M.mask(line)
  line = tostring(line or "")
  line = line:gsub("(https://login%.tailscale%.com/)[%w%./%?=&_%-]+", "%1…")
  line = line:gsub("tskey%-[%w%-]+", "tskey-…")
  line = line:gsub("eyJ[%w%+/=_%-]+", "eyJ…")
  line = line:gsub("([%?&]token=)[^&%s]+", "%1…")
  line = line:gsub("([Tt]oken[\"']?[:=]%s*[\"']?)[%w%+/=_%-%.]+", "%1…")
  line = line:gsub("(%w+key:)%x+", "%1…")
  line = line:gsub("%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x+", "…")
  line = line:gsub("[%w%.%+%-_]+@[%w%-]+%.[%w%.%-]+", "…@…")
  return line
end

-- the last n lines of the system log that match one of the patterns (plain substrings), masked
function M.logs(sys, pats, n)
  local out = {}
  for l in (sys.run("logread 2>/dev/null") or ""):gmatch("[^\n]+") do
    for _, p in ipairs(pats) do
      if l:find(p, 1, true) then out[#out + 1] = M.mask(l); break end
    end
  end
  n = n or 50
  local s = math.max(1, #out - n + 1)
  local r = {}
  for i = s, #out do r[#r + 1] = out[i] end
  return r
end

------------------------------------------------------------------ misc
-- "10.20.30.1/24" -> "10.20.30.0/24"
function M.network_of(cidr)
  local a, b, c, d, m = tostring(cidr or ""):match("^(%d+)%.(%d+)%.(%d+)%.(%d+)/(%d+)$")
  if not a then return nil end
  m = tonumber(m); if m < 8 or m > 32 then return nil end
  local n = ((tonumber(a) * 256 + tonumber(b)) * 256 + tonumber(c)) * 256 + tonumber(d)
  local size = 2 ^ (32 - m)
  n = math.floor(n / size) * size
  local o = {}
  for i = 4, 1, -1 do o[i] = n % 256; n = math.floor(n / 256) end
  return string.format("%d.%d.%d.%d/%d", o[1], o[2], o[3], o[4], m)
end

-- the IPv4 networks of the LAN (cfg.lan device), for --advertise-routes
function M.lan_routes(E)
  local dev = E.cfg.lan
  if type(dev) ~= "string" or not dev:match("^[%w%._%-]+$") then return {} end
  local out, seen = {}, {}
  for cidr in (E.sys.sh("ip -4 -o addr show dev " .. dev) or ""):gmatch("inet (%d+%.%d+%.%d+%.%d+/%d+)") do
    local n = M.network_of(cidr)
    if n and not seen[n] then seen[n] = true; out[#out + 1] = n end
  end
  return out
end

-- n random bytes as hex (the verification nonce)
function M.random_hex(sys, n)
  local f = sys.open("/dev/urandom", "rb")
  local b = f and f:read(n) or ""
  if f then f:close() end
  if #b < n then b = tostring(sys.time()) .. tostring(sys.getpid()) .. tostring({}) end
  return (b:gsub(".", function(c) return string.format("%02x", c:byte()) end)):sub(1, n * 2)
end

return M
