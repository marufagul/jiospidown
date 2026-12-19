-- nettools: CGNAT/double-NAT check, self-lockout guard, PPPoE PADT helper, WAN DAD control.
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"

local M = {}

function M.cgnat_kind(ip4)
  if type(ip4) ~= "string" then return nil end
  local a, b = ip4:match("^(%d+)%.(%d+)%.%d+%.%d+$")
  a, b = tonumber(a), tonumber(b)
  if not a or not b then return nil end
  if a == 100 and b >= 64 and b <= 127 then return "cgnat" end
  if a == 10 or (a == 172 and b >= 16 and b <= 31) or (a == 192 and b == 168) then return "private_nat" end
  return "public"
end

-- compare local WAN IP against public edge IP (optional trace helper; never blocks caller)
function M.nat4_state(wan_ip4, public_ip4)
  local k = M.cgnat_kind(wan_ip4)
  if not k then return nil end
  local status = k
  if k == "public" and public_ip4 and public_ip4 ~= "" and public_ip4 ~= wan_ip4 then status = "double_nat" end
  return { status = status, wan_ip4 = wan_ip4, public_ip4 = public_ip4 }
end

-- guard against locking out the browser session issuing a block/kick rule
function M.check_lockout(req_mac, target_mac, force)
  if force == true then return true end
  local rm = U.mac(req_mac); local tm = U.mac(target_mac)
  if rm and tm and rm == tm then
    return nil, "self_lockout"
  end
  return true
end

-- parse /proc/net/pppoe for active session id & access concentrator MAC
function M.parse_proc_pppoe(text)
  if type(text) ~= "string" then return {} end
  local out = {}
  for line in text:gmatch("[^\n]+") do
    local id_hex, mac, dev = line:match("^%s*(%x+)%s+(%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)%s+(%S+)")
    if id_hex and #id_hex == 4 then
      -- OpenWrt /proc/net/pppoe prints host-order or network-order 16-bit hex; preserve raw + byteswapped string
      out[#out + 1] = { sid_hex = id_hex:lower(), mac = mac:lower(), dev = dev }
    end
  end
  return out
end

function M.set_wan_dad(dev, disable_dad)
  if not dev or not tostring(dev):match("^[%w%.%-_]+$") then return nil, "bad_iface" end
  local val = disable_dad and "0" or "1"
  local p = "/proc/sys/net/ipv6/conf/" .. dev .. "/accept_dad"
  if not sys.exists(p) then return nil, "no_proc_dad" end
  sys.exec("sysctl -w net.ipv6.conf." .. dev .. ".accept_dad=" .. val .. " >/dev/null 2>&1")
  return { ok = true, dev = dev, accept_dad = tonumber(val) }
end

return M
