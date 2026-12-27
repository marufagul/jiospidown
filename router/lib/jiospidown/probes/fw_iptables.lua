-- probes/fw_iptables: device blocks as an iptables / ip6tables chain (cfg.fw_chain) hooked
-- first into FORWARD, one MAC-match DROP rule per blocked device. Phase 5 adds fw_nft.
-- Probe interface (plan section 4):
--   fw_p:sync(macs)     make the chain equal to this list (startup, reload)
--   fw_p:block(mac)  fw_p:unblock(mac)
-- Plain function: sync(chain, blocked)   blocked: mac -> true (the phase 2 form)
local sys = require "jiospidown.sys"

local M = { DOMAIN = "fw", SRC = "iptables" }

local function ipt(args) sys.exec("iptables " .. args .. " 2>/dev/null; ip6tables " .. args .. " 2>/dev/null") end

local function sync_list(CHAIN, macs)
  ipt("-N " .. CHAIN)
  sys.exec("iptables -C FORWARD -j " .. CHAIN .. " 2>/dev/null || iptables -I FORWARD 1 -j " .. CHAIN)
  sys.exec("ip6tables -C FORWARD -j " .. CHAIN .. " 2>/dev/null || ip6tables -I FORWARD 1 -j " .. CHAIN)
  ipt("-F " .. CHAIN)
  for _, mac in ipairs(macs) do ipt("-A " .. CHAIN .. " -m mac --mac-source " .. mac .. " -j DROP") end
end

function M.sync(CHAIN, blocked)
  local l = {}; for mac in pairs(blocked) do l[#l + 1] = mac end
  sync_list(CHAIN, l)
end

------------------------------------------------------------------ probe interface
local P = {}
P.__index = P

local BIN = { "/usr/sbin/iptables", "/sbin/iptables", "/usr/sbin/iptables-legacy", "/usr/sbin/xtables-legacy-multi" }
function M.detect()
  local found = false
  for _, p in ipairs(BIN) do if sys.exists(p) then found = true; break end end
  if not found then return 0, "iptables_missing" end
  -- Suppress false positive when iptables is actually the nf_tables wrapper on fw4 routers
  local ver = sys.run_for and (sys.run_for("iptables --version 2>/dev/null", 1) or "") or ""
  if ver:find("nf_tables", 1, true) then
    return 0, "iptables_nft_wrapper"
  end
  return 10, "iptables"
end

function M.new(ctx) return setmetatable({ chain = ctx.cfg.fw_chain or "JIOSPIDOWN_BLOCK" }, P) end

function P:sync(macs) sync_list(self.chain, macs or {}); return true end

function P:block(mac)
  local rule = self.chain .. " -m mac --mac-source " .. mac .. " -j DROP"
  sys.exec("iptables -C " .. rule .. " 2>/dev/null || iptables -A " .. rule)
  sys.exec("ip6tables -C " .. rule .. " 2>/dev/null || ip6tables -A " .. rule)
  return true
end

function P:unblock(mac)
  local rule = self.chain .. " -m mac --mac-source " .. mac .. " -j DROP"
  sys.exec("while iptables -D " .. rule .. " 2>/dev/null; do :; done; while ip6tables -D " .. rule .. " 2>/dev/null; do :; done")
  return true
end

return M
