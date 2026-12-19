-- analytics/wol: VLAN-aware, 10M-standby-aware Wake-on-LAN sender.
-- Builds standard 102-byte AMD magic packets, detects OpenWrt 25.12 VLAN-filtered bridges
-- (targeting br-lan.<vid> when vlan_filtering == 1 and FDB exposes the MAC's VLAN), and
-- transmits broadcast frames via sys.udp (no fork), with etherwake fallback.
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"

local M = {}

function M.packet(mac)
  mac = U.mac(mac)
  if not mac then return nil, "bad mac" end
  local raw = {}
  for b in mac:gmatch("%x%x") do raw[#raw + 1] = string.char(tonumber(b, 16)) end
  if #raw ~= 6 then return nil, "bad mac" end
  return string.rep("\255", 6) .. string.rep(table.concat(raw), 16)
end

function M.is_standby_link(speed_mbps, up)
  return up == true and speed_mbps == 10
end

-- discover bridge / VLAN interfaces to broadcast on (supports bridge vlan_filtering=1)
function M.targets(lan_if, mac)
  local br = lan_if or "br-lan"
  local out, seen = {}, {}
  local function add(ifn) if ifn and ifn ~= "" and not seen[ifn] then seen[ifn] = true; out[#out + 1] = ifn end end
  local vf = (sys.readf("/sys/class/net/" .. br .. "/bridge/vlan_filtering") or ""):match("^(%d+)")
  if vf == "1" then
    local vid
    if mac then
      local fdb = sys.sh("bridge fdb show br " .. br)
      for line in fdb:gmatch("[^\n]+") do
        if line:lower():find(mac:lower(), 1, true) then
          vid = line:match("vlan%s+(%d+)"); if vid then break end
        end
      end
    end
    if vid then add(br .. "." .. vid) end
    for _, n in ipairs(sys.ls("/sys/class/net")) do
      if n:sub(1, #br + 1) == br .. "." and n:match("%.%d+$") then add(n) end
    end
  end
  add(br)
  return out
end

function M.send(mac, opts)
  opts = opts or {}
  local pkt, err = M.packet(mac)
  if not pkt then return nil, err end
  local targets = opts.targets or M.targets(opts.lan or "br-lan", mac)
  local sent = 0
  for _, ifn in ipairs(targets) do
    local s = sys.udp({ broadcast = true, device = ifn })
    if s then
      for _, port in ipairs({ 9, 7 }) do
        if s:sendto(pkt, "255.255.255.255", port) then sent = sent + 1 end
      end
      s:close()
    end
  end
  if sent == 0 then
    local s = sys.udp({ broadcast = true })
    if s then
      for _, port in ipairs({ 9, 7 }) do
        if s:sendto(pkt, "255.255.255.255", port) then sent = sent + 1 end
      end
      s:close()
    end
  end
  if sent == 0 and sys.exists("/usr/bin/etherwake") then
    sys.exec("etherwake -b -i " .. tostring(targets[1] or "br-lan") .. " " .. U.mac(mac) .. " >/dev/null 2>&1")
    sent = 1
  end
  if sent == 0 then return nil, "wol_send_failed" end
  return { ok = true, targets = targets, packets = sent }
end

return M
