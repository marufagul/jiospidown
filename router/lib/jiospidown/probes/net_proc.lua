-- probes/net_proc: interface counters (/proc/net/dev), the WAN address and peer (ifconfig),
-- and ping. Phase 5 adds net_ubus next to it.
-- Probe interface (plan section 4):
--   net_p:topology()  -> { wan = { ifname, l3_ifname, phys_ifname, proto, up, since, ip4, ip6, prefix6,
--                                  gateway, peer, dns = {} },
--                          segments = { { id, ifname, role, ip4, cidr4, prefixes6 = {} } } }
--   net_p:counters()  -> { [ifname] = { rx_bytes, tx_bytes, rx_packets, tx_packets } }
--   net_p:ping(host)  -> round trip in ms, or nil   (not in section 4; the latency figures)
-- Interface names come from cfg (wan, lan, lan_ip, lan_mask); this probe discovers nothing.
-- Plain functions (parsers, pinned by tests):
--   netdev()        -> { [ifname] = { rx, tx, rxp, txp } }   bytes / packets, from /proc/net/dev
--   peer(ifname)    -> point-to-point peer (PPP: the ISP's gateway), or nil
--   addr(ifname)    -> IPv4 address of the interface, or nil
--   parse_ifconfig(text) -> { ip4, peer, mask, up }
--   cidr(ip, bits)  -> "a.b.c.0/bits"
--   ping(host)      -> round trip in ms, or nil
local sys = require "jiospidown.sys"
local readf, sh = sys.readf, sys.sh

local M = { DOMAIN = "net", SRC = "proc" }

function M.netdev()
  local t = {}
  for line in (readf("/proc/net/dev") or ""):gmatch("[^\n]+") do
    local ifn, rest = line:match("^%s*([%w%._%-]+):%s*(.*)$")
    if ifn then
      local f = {}; for n in rest:gmatch("%d+") do f[#f + 1] = tonumber(n) end
      t[ifn] = { rx = f[1] or 0, tx = f[9] or 0, rxp = f[2], txp = f[10] }
    end
  end
  return t
end

function M.parse_ifconfig(o)
  if not o or o == "" then return {} end
  return { ip4 = o:match("inet addr:(%S+)"), peer = o:match("P%-t%-P:(%S+)"), mask = o:match("Mask:(%S+)"),
           up = o:match("%f[%w]UP%f[%W]") ~= nil }
end
function M.peer(ifname) return (sh("ifconfig " .. ifname)):match("P%-t%-P:(%S+)") end
function M.addr(ifname) return (sh("ifconfig " .. ifname)):match("inet addr:(%S+)") end

function M.cidr(ip, bits)
  local o = {}
  for n in (ip or ""):gmatch("%d+") do o[#o + 1] = tonumber(n) end
  bits = tonumber(bits)
  if #o ~= 4 or not bits or bits < 0 or bits > 32 then return nil end
  local out = {}
  for i = 1, 4 do
    local keep = math.max(0, math.min(8, bits - (i - 1) * 8))
    local block = 2 ^ (8 - keep)
    out[i] = math.floor(o[i] / block) * block
  end
  return table.concat(out, ".") .. "/" .. bits
end

function M.ping(host)
  local o = sh("ping -c 1 -W 1 " .. host)
  return tonumber(o:match("time=([%d%.]+)"))
end

------------------------------------------------------------------ probe interface
local P = {}
P.__index = P

function M.detect()
  if not readf("/proc/net/dev") then return 0, "no_proc_net_dev" end
  return 10, "proc"
end

function M.new(ctx) return setmetatable({ cfg = ctx.cfg }, P) end

function P:counters()
  local out = {}
  for ifn, c in pairs(M.netdev()) do out[ifn] = { rx_bytes = c.rx, tx_bytes = c.tx, rx_packets = c.rxp, tx_packets = c.txp } end
  return out
end

function P:topology()
  local cfg = self.cfg
  local wan
  if cfg.wan then
    local i = M.parse_ifconfig(sh("ifconfig " .. cfg.wan .. " 2>/dev/null"))
    if not i.ip4 then
      local ipo = sh("ip -4 addr show dev " .. cfg.wan .. " 2>/dev/null")
      i.ip4 = ipo:match("inet (%d+%.%d+%.%d+%.%d+)")
      i.up = ipo:match("state UP") ~= nil or i.ip4 ~= nil
    end
    wan = { ifname = cfg.wan, l3_ifname = cfg.wan, up = i.up, ip4 = i.ip4, peer = i.peer, dns = {} }
  end
  local segs = {}
  if cfg.lan then
    segs[1] = { id = "lan", ifname = cfg.lan, role = "lan", ip4 = cfg.lan_ip, cidr4 = M.cidr(cfg.lan_ip, cfg.lan_mask), prefixes6 = {} }
  end
  return { wan = wan, segments = segs }
end

function P:ping(host) return M.ping(host) end

return M
