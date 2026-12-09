-- jio/wan: Jio WAN specifics (VLAN tagging like wan.1015, IPv6 PD on wan6, 464XLAT clat,
-- and MediaTek WED / fw4 flow offloading summary). Read-only via sys.
local sys = require "jiospidown.sys"
local U = require "jiospidown.probes.putil"

local M = {}

local function parse_dump(d)
  local list = type(d) == "table" and type(d.interface) == "table" and d.interface or {}
  local clat
  for _, i in ipairs(list) do
    local p = tostring(i.proto or "")
    local nm = tostring(i.interface or "")
    local l3 = tostring(i.l3_device or i.device or "")
    if p == "464xlat" or nm:match("clat") or l3:match("^464%-") then
      local a4 = type(i["ipv4-address"]) == "table" and i["ipv4-address"][1] or nil
      clat = {
        present = true,
        up = i.up == true,
        ifname = l3 ~= "" and l3 or nm,
        ip4 = a4 and a4.address or nil,
      }
      break
    end
  end
  return clat
end

function M.from(topo, dump, uci_net, offload, has_nlbw)
  local tw = topo and topo.wan or {}
  local clat = parse_dump(dump)
  local vlan = tw.vlan
  if not vlan and type(tw.phys_ifname) == "string" then
    vlan = tonumber(tw.phys_ifname:match("%.([0-9]+)$"))
  end
  if not vlan and type(uci_net) == "string" then
    local dev = uci_net:match("network%.wan%.device='([^']+)'") or uci_net:match("network%.wan%.ifname='([^']+)'")
    if dev then vlan = tonumber(dev:match("%.([0-9]+)$")) end
  end
  local off = type(offload) == "table" and offload or {}
  return {
    ifname = tw.ifname or tw.l3_ifname,
    phys_ifname = tw.phys_ifname,
    proto = tw.proto,
    vlan = vlan,
    ipv6_pd = tw.prefix6,
    clat = clat,
    offload = {
      software = off.software,
      hardware = off.hardware,
      wed = off.wed,
      nlbwmon = has_nlbw == true,
    },
  }
end

function M.read(ctx)
  local probes = ctx.probes or {}
  local topo = ctx.topo or (probes.net and probes.net:topology()) or {}
  local dump = sys.ubus("network.interface", "dump")
  local uci_net = sys.uci_show("network")
  local offload = (probes.fw and probes.fw.offload and probes.fw:offload())
               or (probes.flows and probes.flows.offload and probes.flows:offload())
               or {}
  local has_nlbw = probes.flows and type(probes.flows.SRC) == "string" and probes.flows.SRC:find("nlbwmon", 1, true) ~= nil
  return M.from(topo, dump, uci_net, offload, has_nlbw)
end

return M
