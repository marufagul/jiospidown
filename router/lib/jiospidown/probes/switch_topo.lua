-- probes/switch_topo: classifies switch/Ethernet topology (DSA, swconfig, multi_nic, single_nic_vlan, usb_only).
local sys = require "jiospidown.sys"
local M = {}

function M.parse_swconfig_show(text)
  local ports = {}
  for line in (text or ""):gmatch("[^\r\n]+") do
    local p, rest = line:match("^%s*port:(%d+)%s+link:(.*)$")
    if p then
      local up = rest:find("link:up", 1, true) ~= nil or rest:match("^up") ~= nil
      local sp = tonumber(rest:match("speed:(%d+)base"))
      ports[#ports + 1] = { name = "port" .. p, up = up, speed_mbps = sp }
    end
  end
  return ports
end

function M.classify(sys_ifaces, has_dsa_dev, sw_ports, has_usb_wan)
  local eth_n, usb_n = 0, 0
  for _, n in ipairs(sys_ifaces or {}) do
    if n:match("^eth%d+") or n:match("^enp") or n:match("^eno") then eth_n = eth_n + 1 end
    if n:match("^usb%d+") or n:match("^wwan%d+") then usb_n = usb_n + 1 end
  end
  if has_dsa_dev then return "dsa" end
  if sw_ports and #sw_ports > 0 then return "swconfig" end
  if eth_n >= 2 then return "multi_nic" end
  if eth_n == 1 then return "single_nic_vlan" end
  if has_usb_wan or usb_n > 0 then return "usb_only" end
  return "unknown"
end

function M.probe()
  local ifs = sys.ls and sys.ls("/sys/class/net") or {}
  local has_dsa = false
  local dsa_ports = {}
  for _, n in ipairs(ifs) do
    local ue = sys.readf("/sys/class/net/" .. n .. "/uevent") or ""
    if ue:find("DEVTYPE=dsa", 1, true) then
      has_dsa = true
      local op = (sys.readf("/sys/class/net/" .. n .. "/operstate") or ""):gsub("%s+$", "")
      local sp = tonumber((sys.readf("/sys/class/net/" .. n .. "/speed") or ""):match("(%d+)") or "")
      dsa_ports[#dsa_ports + 1] = { name = n, up = op == "up", speed_mbps = sp }
    end
  end
  local sw_ports = {}
  if not has_dsa and sys.has_bin and sys.has_bin("swconfig") then
    local out = sys.run_for and sys.run_for("swconfig dev switch0 show 2>/dev/null", 3) or ""
    sw_ports = M.parse_swconfig_show(out)
  end
  local arch = M.classify(ifs, has_dsa, sw_ports, false)
  local ports = has_dsa and dsa_ports or sw_ports
  local ethtool = sys.has_bin and sys.has_bin("ethtool") or false
  local devlink = sys.has_bin and sys.has_bin("devlink") or false
  return {
    status = arch ~= "unknown" and (arch == "swconfig" and "degraded" or "native") or "missing",
    src = arch, provider = "switch_topo",
    why = arch == "swconfig" and "legacy_swconfig" or (arch == "unknown" and "no_switch" or nil),
    signals = {
      { key = "dsa_ports", source = "sysfs", weight = 0.6, present = has_dsa },
      { key = "swconfig_ports", source = "swconfig", weight = 0.4, present = #sw_ports > 0 },
      { key = "nic_ifaces", source = "sysfs", weight = 0.4, present = arch == "multi_nic" or arch == "single_nic_vlan" },
    },
    subcaps = {
      arch = arch, ports = ports, vlan_filtering = has_dsa,
      link_speed = ethtool or has_dsa, ethtool = ethtool, devlink = devlink,
    },
  }
end

return M
