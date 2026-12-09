-- remote_status: is remote access to this router set up, and is it up? Read only (plan 7 and
-- 17.5; `op=remote`, kept for one release: the Settings page now uses /api/remote/* and
-- lib/jiospidown/remote/, which share the cloudflared metrics parser with this file): it finds Tailscale and a Cloudflare Tunnel that someone set up outside jiospidown and says
-- what state they are in. It never starts, stops or configures them, and never returns command
-- lines, tokens or auth URLs (cloudflared's command line carries its tunnel token).
--
--   local RS = require "jiospidown.remote_status"
--   RS.read(sys, { metrics = "127.0.0.1:20241" })  ->
--     { managed = false,
--       tailscale  = { installed, running, state, name, ip4, ip6, version, rss_kb },
--       cloudflare = { installed, running, connections, version, rss_kb } }
-- `state` is tailscaled's BackendState (Running, NeedsLogin, NeedsMachineAuth, Stopped,
-- Starting, NoState) or nil when the daemon does not answer. The parsers are pure functions so
-- tests feed them recorded output.
local M = {}

local TS_BIN = { "/usr/sbin/tailscale", "/usr/bin/tailscale" }
local CF_BIN = { "/usr/bin/cloudflared", "/usr/sbin/cloudflared" }
local METRICS = { "127.0.0.1:20241", "127.0.0.1:20242", "127.0.0.1:20243", "127.0.0.1:20244", "127.0.0.1:20245" }
local STATES = { Running = true, NeedsLogin = true, NeedsMachineAuth = true, Stopped = true, Starting = true, NoState = true }

-- `tailscale status --json`: the few fields the card shows
function M.parse_tailscale(text, json)
  local ok, t = pcall(json.parse, text or "")
  if not ok or type(t) ~= "table" then return nil end
  local r = { state = STATES[t.BackendState] and t.BackendState or nil }
  local v = type(t.Version) == "string" and t.Version:match("^(%d+%.%d+%.%d+)")
  r.version = v or nil
  local self = type(t.Self) == "table" and t.Self or {}
  if type(self.DNSName) == "string" and self.DNSName:match("^[%w%.%-]+$") then r.name = self.DNSName:gsub("%.$", "") end
  if r.name == "" then r.name = nil end
  for _, ip in ipairs(type(self.TailscaleIPs) == "table" and self.TailscaleIPs or (type(t.TailscaleIPs) == "table" and t.TailscaleIPs) or {}) do
    if type(ip) == "string" then
      if not r.ip4 and ip:match("^%d+%.%d+%.%d+%.%d+$") then r.ip4 = ip
      elseif not r.ip6 and ip:match("^[%x:]+$") and ip:find(":", 1, true) then r.ip6 = ip end
    end
  end
  return r
end

-- cloudflared's Prometheus metrics: open connections to Cloudflare's edge and the version
M.parse_cf_metrics = require("jiospidown.remote.cloudflare").parse_metrics

-- resident memory of the first pid in `pidof` output, in kB
local function rss(sys, name)
  local pid = (sys.sh("pidof " .. name) or ""):match("^%s*(%d+)")
  if not pid then return nil end
  local st = sys.readf("/proc/" .. pid .. "/status") or ""
  return tonumber(st:match("VmRSS:%s*(%d+)")) or 0
end
local function first(sys, list) for _, p in ipairs(list) do if sys.exists(p) then return p end end end

function M.tailscale(sys)
  local bin = first(sys, TS_BIN)
  local kb = rss(sys, "tailscaled")
  local r = { installed = bin ~= nil or kb ~= nil, running = kb ~= nil, rss_kb = kb }
  if bin and kb then
    local s = M.parse_tailscale(sys.sh(bin .. " status --json --peers=false"), sys.json)
    if s then for k, v in pairs(s) do r[k] = v end end
  end
  return r
end

function M.cloudflare(sys, metrics)
  local bin = first(sys, CF_BIN)
  local kb = rss(sys, "cloudflared")
  local r = { installed = bin ~= nil or kb ~= nil, running = kb ~= nil, rss_kb = kb }
  if not kb then return r end
  local try = {}
  if type(metrics) == "string" and metrics:match("^[%w%.%-]+:%d+$") then try[1] = metrics end
  for _, a in ipairs(METRICS) do if a ~= metrics then try[#try + 1] = a end end
  for _, a in ipairs(try) do
    local url = "http://" .. a .. "/metrics"
    local m = M.parse_cf_metrics(sys.sh("uclient-fetch -q -T 2 -O - " .. url .. " || wget -q -T 2 -O - " .. url))
    if m then for k, v in pairs(m) do r[k] = v end; break end
  end
  return r
end

function M.read(sys, o)
  o = o or {}
  return { managed = false, tailscale = M.tailscale(sys), cloudflare = M.cloudflare(sys, o.metrics) }
end

return M
