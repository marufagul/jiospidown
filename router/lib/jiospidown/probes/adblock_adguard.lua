-- probes/adblock_adguard: AdGuard Home as the ad blocker, read-only (owner's decision, plan 8.5
-- and 18.1 #5: the dashboard card shows its state and links to AdGuard; driving AdGuard through
-- its API is left for later). Status from GET /control/status and /control/filtering/status.
-- Probe interface (plan section 4):
--   ab_p:status() -> { on, count, updated, busy = false, msg, allow = {}, managed = false, link }
--   ab_p:set() ab_p:update() ab_p:allow() -> nil, "read_only"
--   ab_p.read_only = true (api.lua answers 400 instead of acting)
-- detect():
--   90 the DNS probe is AdGuard (it answers the lookups, so it is the blocker)
--   20 AdGuard Home answers but the DNS source is something else (it filters behind dnsmasq:
--      a second, hosts-file blocker in front of it would only confuse the counts)
--    0 no AdGuard Home ("no_adguard")
local A = require "jiospidown.probes.adguard"

local M = { DOMAIN = "adblock", SRC = "adguard" }
local P = {}
P.__index = P

function M.detect(ctx)
  local dns = ctx.probes and ctx.probes.dns
  if dns and dns.SRC == "adguard" then return 90, "adguard" end
  local st = A.status(ctx.cfg or {})
  if st then return 20, "adguard_present" end
  return 0, "no_adguard"
end

function M.new(ctx) return setmetatable({ cfg = ctx.cfg or {}, read_only = true }, P) end

-- the address a browser on the LAN can open (127.0.0.1 means the router itself)
function M.link(cfg)
  local url = A.conf(cfg).url
  local host = url:match("^https?://([^/:]+)")
  if (host == "127.0.0.1" or host == "localhost") and cfg.lan_ip then url = url:gsub("^(https?://)[^/:]+", "%1" .. cfg.lan_ip, 1) end
  return url
end

function P:status()
  local st, why = A.status(self.cfg)
  local link = M.link(self.cfg)
  if not st then return { on = false, managed = false, allow = {}, busy = false, msg = "AdGuard Home is not answering (" .. tostring(why) .. ").", link = link } end
  local f = A.get(self.cfg, "/control/filtering/status")
  local s = A.filtering(f)
  return { on = st.protection_enabled ~= false and s.on, count = f and s.count or nil, updated = s.updated, busy = false,
           msg = nil, allow = s.allow, managed = false, link = link }
end

function P:set() return nil, "read_only" end
function P:update() return nil, "read_only" end
function P:allow() return nil, "read_only" end

return M
