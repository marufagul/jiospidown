-- probes/hosts_neigh: who is on the LAN. The ARP table, IPv6 neighbours, /etc/hosts names.
-- Phase 5 adds hosts_leases (DHCP leases) and hosts_fdb (bridge forwarding table); caps.lua
-- loads them as companions of this probe when present.
-- Probe interface (plan section 4):
--   hosts_p:neighbours(opts) -> { { mac, ip, family, ifname, state } }   ARP + IPv6 neighbours
--        opts.family = 4 | 6 limits the families (IPv6 runs `ip -6 neigh`, so callers ask for
--        it only when they need it); opts.ifname limits to one interface
--   hosts_p:leases()         -> { { mac, ip, hostname, expires, duid, source } }   here: /etc/hosts
--   hosts_p:ports()          -> nil, "no_fdb"  (hosts_fdb in phase 5)
-- MAC addresses are lower-case. Entries keep the order the kernel prints them in.
-- Plain functions (parsers, pinned by tests):
--   hosts()                -> ip2name (IPv4 -> name), v6 (IPv6 -> name)
--   arp(dev, lan4)         -> mac2ip, ip2mac  (entries on `dev` whose IPv4 matches the Lua pattern lan4)
--   neigh6(dev)            -> { { addr, mac } }  in the order `ip -6 neigh` prints them
--   parse_hosts(text) parse_arp(text, dev, lan4) parse_neigh6(text)    the parsers alone (tests)
local sys = require "jiospidown.sys"
local readf, sh = sys.readf, sys.sh

local M = { DOMAIN = "hosts", SRC = "neigh" }

function M.parse_hosts(text)
  local ip2name, v6 = {}, {}
  for line in text:gmatch("[^\n]+") do
    local ip, n = line:match("^(%S+)%s+(%S+)")
    if ip and n and not ip:match("^#") then
      if ip:find(":") then v6[ip] = n else ip2name[ip] = n end
    end
  end
  return ip2name, v6
end
function M.hosts() return M.parse_hosts(readf("/etc/hosts") or "") end

function M.parse_arp(text, lan, lan4)
  local mac2ip, ip2mac = {}, {}
  for line in text:gmatch("[^\n]+") do
    local ip, flags, mac, dev = line:match("^(%S+)%s+%S+%s+(%S+)%s+(%S+)%s+%S+%s+(%S+)")
    if ip and dev == lan and mac ~= "00:00:00:00:00:00" and ip:match(lan4) then
      mac2ip[mac] = ip; ip2mac[ip] = mac
    end
  end
  return mac2ip, ip2mac
end
function M.arp(lan, lan4) return M.parse_arp(readf("/proc/net/arp") or "", lan, lan4) end

function M.parse_neigh6(text)
  local l = {}
  for line in text:gmatch("[^\n]+") do
    local a, m = line:match("^(%S+) .-lladdr (%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)")
    if a then l[#l + 1] = { a, m } end
  end
  return l
end
function M.neigh6(dev) return M.parse_neigh6(sh("ip -6 neigh show dev " .. dev)) end

------------------------------------------------------------------ probe interface
local P = {}
P.__index = P

function M.detect()
  if not readf("/proc/net/arp") then return 0, "no_proc_net_arp" end
  return 10, "neigh"
end

function M.new(ctx) return setmetatable({ cfg = ctx.cfg }, P) end

local ARPF = { ["0x0"] = "incomplete", ["0x2"] = "reachable", ["0x6"] = "permanent", ["0x4"] = "permanent" }

function P:neighbours(opts)
  opts = opts or {}
  local out = {}
  if opts.family ~= 6 then
    for line in (readf("/proc/net/arp") or ""):gmatch("[^\n]+") do
      local ip, flags, mac, dev = line:match("^(%d+%.%d+%.%d+%.%d+)%s+%S+%s+(%S+)%s+(%S+)%s+%S+%s+(%S+)")
      if ip and mac ~= "00:00:00:00:00:00" and (not opts.ifname or dev == opts.ifname) then
        out[#out + 1] = { mac = mac:lower(), ip = ip, family = 4, ifname = dev, state = ARPF[flags] or flags }
      end
    end
  end
  if opts.family ~= 4 then
    local text = sh("ip -6 neigh show" .. (opts.ifname and (" dev " .. opts.ifname) or ""))
    for line in text:gmatch("[^\n]+") do
      local a, m = line:match("^(%S+) .-lladdr (%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)")
      if a then
        out[#out + 1] = { mac = m:lower(), ip = a, family = 6, ifname = opts.ifname or line:match(" dev (%S+)"),
                          state = line:match("(%u+)%s*$") and line:match("(%u+)%s*$"):lower() or nil }
      end
    end
  end
  return out
end

function P:leases()
  local out = {}
  for line in (readf("/etc/hosts") or ""):gmatch("[^\n]+") do
    local ip, n = line:match("^(%S+)%s+(%S+)")
    if ip and n and not ip:match("^#") then out[#out + 1] = { ip = ip, hostname = n, source = "hosts" } end
  end
  return out
end

function P:ports() return nil, "no_fdb" end

return M
