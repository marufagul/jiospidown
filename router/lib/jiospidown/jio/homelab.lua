-- jio/homelab: auto-detect optional Jio router homelab services when installed
-- (hgw-voice / SIP bridge, usb9100 / p910nd printer daemon, WireGuard/SSH tun* tunnels).
-- Returns nil if none are present so standard routers stay clean.
local sys = require "jiospidown.sys"

local M = {}

local function has_port(tcp_text, port)
  local hex = string.format(":%04X ", port)
  return (tcp_text or ""):find(hex, 1, true) ~= nil
end

function M.from(exists_map, tcp4, tcp6, ip_links, ubus_dump, ps_out)
  local tcp = (tcp4 or "") .. "\n" .. (tcp6 or "")
  local ps = tostring(ps_out or "")
  local out = {}

  -- Voice / SIP bridge (hgw-voice or jio-sip-bridge)
  local has_voice = exists_map.hgw or exists_map.sip
  if has_voice then
    local listening = has_port(tcp, 5060) or has_port(tcp, 5061) or has_port(tcp, 5068) or has_port(tcp, 8080)
    local running = listening or ps:find("hgw-voice", 1, true) ~= nil or ps:find("jio-sip-bridge", 1, true) ~= nil
    out.voice = { installed = true, running = running, sip_port = has_port(tcp, 5061) and 5061 or (has_port(tcp, 5068) and 5068 or (has_port(tcp, 5060) and 5060 or nil)) }
  end

  -- Raw USB Printer Server (usb9100 / p910nd)
  local has_prt = exists_map.usb9100 or exists_map.p910nd
  if has_prt then
    local listening = has_port(tcp, 9100)
    local running = listening or ps:find("p910nd", 1, true) ~= nil or ps:find("usb9100", 1, true) ~= nil
    out.printer = { installed = true, running = running, port = 9100 }
  end

  -- Tunnels (wg* or tun* interfaces up, or autossh / jio-vps-tunnel init script)
  local tunnels = {}
  for line in (ip_links or ""):gmatch("[^\n]+") do
    local ifname, rest = line:match("^%d+:%s+([%w_%-]+)[^:]*:%s*(.*)$")
    if ifname and (ifname:match("^tun%d+") or ifname:match("^wg%d+")) then
      local up = rest:find("UP", 1, true) ~= nil
      tunnels[#tunnels + 1] = { ifname = ifname, kind = ifname:match("^wg") and "wireguard" or "tun", up = up }
    end
  end
  for _, i in ipairs(type(ubus_dump) == "table" and type(ubus_dump.interface) == "table" and ubus_dump.interface or {}) do
    if i.proto == "wireguard" and i.l3_device then
      local seen = false
      for _, t in ipairs(tunnels) do if t.ifname == i.l3_device then seen = true end end
      if not seen then tunnels[#tunnels + 1] = { ifname = i.l3_device, kind = "wireguard", up = i.up == true } end
    end
  end
  if #tunnels > 0 or exists_map.vps_tunnel or exists_map.autossh then
    out.tunnels = tunnels
  end

  if not out.voice and not out.printer and not out.tunnels then return nil end
  return out
end

function M.read()
  local ex = {
    hgw = sys.exists("/etc/init.d/hgw-voice"),
    sip = sys.exists("/etc/init.d/jio-sip-bridge"),
    usb9100 = sys.exists("/etc/init.d/usb9100"),
    p910nd = sys.exists("/etc/init.d/p910nd"),
    vps_tunnel = sys.exists("/etc/init.d/jio-vps-tunnel"),
    autossh = sys.exists("/etc/init.d/autossh"),
  }
  local tcp4 = sys.readf("/proc/net/tcp")
  local tcp6 = sys.readf("/proc/net/tcp6")
  local links = sys.sh("ip -o link show")
  local ubus_d = sys.ubus("network.interface", "dump")
  local ps_out = sys.sh("ps w")
  return M.from(ex, tcp4, tcp6, links, ubus_d, ps_out)
end

return M
