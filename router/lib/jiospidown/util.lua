-- util: small helpers shared by the collector modules (no system access).
--   ring(t, v, n)   append v, keep the newest n
--   r1(x) r2(x)     round to 1 / 2 decimals
--   full6(a)        IPv6 address in full form, as conntrack prints it; anything without ':' unchanged
local M = {}

function M.ring(t, v, n) t[#t + 1] = v; while #t > n do table.remove(t, 1) end end
function M.r1(x) return math.floor(x * 10 + 0.5) / 10 end
function M.r2(x) return math.floor(x * 100 + 0.5) / 100 end
function M.mac(v)
  v = type(v) == "string" and v:lower() or nil
  if v and v:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then return v end
  return nil
end

-- conntrack prints IPv6 in full (2404:6800:0000:...:005c), dnsmasq in short form (2404:6800::5c)
function M.full6(a)
  if not a:find(":", 1, true) then return a end
  local l, r = a:match("^(.-)::(.*)$")
  local g = {}
  local function add(part) for h in part:gmatch("[^:]+") do g[#g + 1] = string.format("%04x", tonumber(h, 16) or 0) end end
  if l then
    add(l); local nl = #g; local rg = {}; for h in r:gmatch("[^:]+") do rg[#rg + 1] = h end
    for _ = 1, 8 - nl - #rg do g[#g + 1] = "0000" end
    add(r)
  else add(a) end
  return table.concat(g, ":")
end

return M
