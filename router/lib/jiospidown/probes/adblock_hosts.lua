-- probes/adblock_hosts: jiospidown's own ad blocker, a hosts file that dnsmasq answers from
-- (adblock.sh builds it; UCI addnhosts on OpenWrt, a vendor module elsewhere).
-- Probe interface (plan section 4):
--   ab_p:status()            -> { on, count, updated, busy, msg, allow = {}, managed = true }
--                               count/updated nil when adblock.sh has not reported them
--   ab_p:set(on)  ab_p:update()  ab_p:allow(domain, bool)    run adblock.sh in the background
-- Files: <data>/adblock.on (switch), <data>/adblock.allow (one domain per line),
-- <run>/adblock.status (key=value lines written by adblock.sh).
-- ctx.base / ctx.scriptenv: where adblock.sh is and the environment it needs (jiospidownd and
-- api.lua each pass their own, as before).
local sys = require "jiospidown.sys"
local readf, writef = sys.readf, sys.writef

local M = { DOMAIN = "adblock", SRC = "hosts" }
local P = {}
P.__index = P

-- needs dnsmasq as the DNS source: the block list is a dnsmasq hosts file
function M.detect(ctx)
  local dns = ctx.probes and ctx.probes.dns
  if dns and dns.SRC == "dnsmasq" then return 10, "hosts" end
  return 0, "needs_dnsmasq"
end

function M.new(ctx)
  return setmetatable({ cfg = ctx.cfg, base = ctx.base or ctx.cfg.base, env = ctx.scriptenv or "" }, P)
end

function P:status()
  local cfg = self.cfg
  local s, allow = {}, {}
  for k, v in (readf(cfg.run_dir .. "/adblock.status") or ""):gmatch("(%w+)=([^\n]*)") do s[k] = v end
  for x in (readf(cfg.data_dir .. "/adblock.allow") or ""):gmatch("[^\n]+") do allow[#allow + 1] = x end
  return { on = readf(cfg.data_dir .. "/adblock.on") ~= nil, count = tonumber(s.count or ""), updated = tonumber(s.updated or ""),
           busy = s.busy == "1", msg = (s.msg and s.msg ~= "") and s.msg or nil, allow = allow, managed = true }
end

local function run(self, cmd) sys.exec(self.env .. self.base .. "/adblock.sh " .. cmd .. " </dev/null >/dev/null 2>&1 &") end

function P:set(on)
  local cfg = self.cfg
  if on then writef(cfg.data_dir .. "/adblock.on", "1") else sys.remove(cfg.data_dir .. "/adblock.on") end
  run(self, on and "on" or "off")
  return true
end

function P:update() run(self, "update"); return true end

-- returns false, "domain" for an invalid name
function P:allow(d, yes)
  d = tostring(d or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
  if #d > 253 or not d:match("^[a-z0-9][a-z0-9%.%-_]*$") then return nil, "domain" end
  local f = self.cfg.data_dir .. "/adblock.allow"
  local l = {}
  for x in (readf(f) or ""):gmatch("[^\n]+") do if x ~= d then l[#l + 1] = x end end
  if yes ~= false then l[#l + 1] = d end
  writef(f, #l > 0 and table.concat(l, "\n") .. "\n" or ""); run(self, "apply")
  return true
end

return M
