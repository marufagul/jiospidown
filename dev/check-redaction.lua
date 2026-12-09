#!/usr/bin/lua
-- Check that a redacted fixture holds none of the private values of the raw capture it came from.
--   lua dev/check-redaction.lua <raw dir> <redacted dir>
-- Prints counts only (never a value) and exits 1 if anything leaked.
--
-- Written apart from dev/redact-fixture.lua on purpose: it finds the values its own way and is
-- stricter than the redactor.
--   MACs      every 6-octet window of every ':'/'-' separated octet chain in the raw files (so the
--             halves of an iptables MAC=dst:src:type are covered), in any case. Searched in the
--             output as chains (any separator, any case), as bare 12 hex digits, as aabb.ccdd.eeff,
--             and as the EUI-64 interface id of an IPv6 address.
--   IPv4      public and CGNAT addresses (not RFC 1918, loopback, link-local, multicast,
--             documentation ranges or the public resolvers the redactor keeps on purpose), dotted
--             or in the little-endian hex of /proc/net/{tcp,udp,raw}.
--   IPv6      global (2000::/3) and unique-local (fc00::/7) addresses, any notation, also the hex
--             of /proc/net/*6 and if_inet6 (documentation and the kept resolver ranges excepted).
--   SSIDs     from iw, uci wireless, hostapd and netifd status. Searched as plain substrings.
--   names     host names from /etc/hosts, ethers, leases, luci-rpc hints, uci system/dhcp and
--             ubus system board. Searched as whole words, any case.
-- Lua 5.1, like the redactor: docker run ... jiospidown-test:25.12.6 lua dev/check-redaction.lua raw out
local RAW, OUT = arg[1], arg[2]
assert(RAW and OUT, "usage: check-redaction.lua <raw dir> <redacted dir>")
local function sh(c) local p = io.popen(c); local d = p:read("*a"); p:close(); return d end
local function readf(p) local f = io.open(p, "rb"); if not f then return nil end; local d = f:read("*a"); f:close(); return d end
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
local function load(dir)
  local t, order = {}, {}
  for rel in sh("cd " .. q(dir) .. " && find . -type f | sort"):gmatch("[^\n]+") do
    rel = rel:sub(3); t[rel] = readf(dir .. "/" .. rel) or ""; order[#order + 1] = rel
  end
  return t, order
end
local raw, rorder = load(RAW)
local out, oorder = load(OUT)

------------------------------------------------------------------ helpers
local function chains(d, fn)   -- every maximal ':'/'-' separated run of 2-digit hex octets
  for run in d:gmatch("[%x:%-]+") do
    -- split on either separator; a token that is not 2 hex digits breaks the chain
    local cur = {}
    for tok, sep in (run .. ":"):gmatch("([^:%-]*)([:%-])") do
      if tok:match("^%x%x$") then cur[#cur + 1] = tok:lower()
      else if #cur >= 6 then fn(cur) end; cur = {} end
    end
    if #cur >= 6 then fn(cur) end
  end
end
local function special(m) return m == "00:00:00:00:00:00" or m == "ff:ff:ff:ff:ff:ff" or m:match("^33:33:") or m:match("^01:00:5e:") or m:match("^01:80:c2:") end
local function expand(a)
  local l, r = a:match("^(.-)::(.*)$")
  local g = {}
  local function add(part) for h in part:gmatch("[^:]+") do g[#g + 1] = string.format("%04x", tonumber(h, 16) or 0) end end
  if l then add(l); local rg = {}; for h in r:gmatch("[^:]+") do rg[#rg + 1] = h end; for _ = 1, 8 - #g - #rg do g[#g + 1] = "0000" end; add(r) else add(a) end
  return table.concat(g, ":")
end
local function v6tokens(d, fn)
  for tok in d:gmatch("[%x:]+") do
    local colons = select(2, tok:gsub(":", ""))
    if (tok:find("::", 1, true) or colons == 7) and colons >= 2 and #tok >= 6 and not tok:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then
      local ok, full = pcall(expand, tok:lower())
      if ok and #full == 39 and not full:find("[^%x:]") then fn(full) end
    end
  end
end
local function hex6(h)
  local g = {}
  for w = 0, 3 do
    local word = h:sub(w * 8 + 1, w * 8 + 8)
    local be = word:sub(7, 8) .. word:sub(5, 6) .. word:sub(3, 4) .. word:sub(1, 2)
    g[#g + 1] = be:sub(1, 4):lower(); g[#g + 1] = be:sub(5, 8):lower()
  end
  return table.concat(g, ":")
end
local function hex4(h) local b = {}; for i = 7, 1, -2 do b[#b + 1] = tonumber(h:sub(i, i + 1), 16) end; return table.concat(b, ".") end
local function procnet4(rel) return rel:match("proc/net/tcp$") or rel:match("proc/net/udp$") or rel:match("proc/net/raw$") end
local function procnet6(rel) return rel:match("proc/net/tcp6$") or rel:match("proc/net/udp6$") or rel:match("proc/net/raw6$") or rel:match("proc/net/if_inet6$") end
local function sensitive4(s)
  local a, b, c, d = s:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$"); a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
  if not a or a > 255 or b > 255 or c > 255 or d > 255 then return false end
  if a == 10 or a == 127 or a == 0 or a >= 224 or (a == 172 and b >= 16 and b < 32) or (a == 192 and b == 168) or (a == 169 and b == 254) then return false end
  if a == 192 and b == 0 and c == 2 or a == 198 and b == 51 and c == 100 or a == 203 and b == 0 and c == 113 or a == 198 and (b == 18 or b == 19) then return false end
  return true, (s == "1.1.1.1" or s == "1.0.0.1" or s == "8.8.8.8" or s == "8.8.4.4" or s == "9.9.9.9")
end
local function sensitive6(full)
  local first = tonumber(full:sub(1, 4), 16)
  if not ((first >= 0x2000 and first < 0x4000) or (first >= 0xfc00 and first < 0xfe00)) then return false end
  local p9 = full:sub(1, 9)
  if p9 == "2001:0db8" then return false end
  return true, (p9 == "2606:4700" or p9 == "2001:4860")
end
local function ci(s) return (s:gsub("%W", "%%%0"):gsub("%a", function(c) return "[" .. c:lower() .. c:upper() .. "]" end)) end

------------------------------------------------------------------ collect from the raw capture
local MAC, V4, V6, SSID, HOST = {}, {}, {}, {}, {}
local kept4, kept6 = {}, {}
for _, rel in ipairs(rorder) do
  local d = raw[rel]
  chains(d, function(o)
    for i = 1, #o - 5 do local m = table.concat(o, ":", i, i + 5); if not special(m) then MAC[m] = true end end
  end)
  for h in d:gmatch("%f[%x]00030001(" .. string.rep("%x", 12) .. ")%f[^%x]") do MAC[h:lower():gsub("(%x%x)", "%1:"):sub(1, 17)] = true end
  for h in d:gmatch("%f[%x]00010001%x%x%x%x%x%x%x%x(" .. string.rep("%x", 12) .. ")%f[^%x]") do MAC[h:lower():gsub("(%x%x)", "%1:"):sub(1, 17)] = true end
  for ip in d:gmatch("%f[%d]%d+%.%d+%.%d+%.%d+%f[^%d]") do local s, k = sensitive4(ip); if s then if k then kept4[ip] = true else V4[ip] = true end end end
  if procnet4(rel) then for h in d:gmatch("%s(%x%x%x%x%x%x%x%x):%x%x%x%x%s") do local ip = hex4(h); local s, k = sensitive4(ip); if s and not k then V4[ip] = true end end end
  v6tokens(d, function(full) local s, k = sensitive6(full); if s then if k then kept6[full] = true else V6[full] = true end end end)
  if procnet6(rel) then for h in d:gmatch("%f[%x](" .. string.rep("%x", 32) .. ")%f[^%x]") do local full = hex6(h); local s, k = sensitive6(full); if s and not k then V6[full] = true end end end
  -- SSIDs
  local function ssid(s) if s and #s > 0 then SSID[s] = true; SSID[(s:gsub("\\x(%x%x)", function(x) return string.char(tonumber(x, 16)) end))] = true end end
  if rel:match("iw_dev") or rel:match("unknowns%.txt$") then for s in d:gmatch("\n%s*ssid ([^\n]+)") do ssid(s) end end
  if rel:match("wireless") then for s in d:gmatch("%.ssid='([^']+)'") do ssid(s) end end
  for s in d:gmatch('"ssid"%s*:%s*"([^"]*)"') do ssid(s) end
  -- host names
  local function host(s) if s and #s >= 2 and not s:match("^localhost") and not s:match("^ip6%-") and not s:match("^[%d%.]+$") and not s:find(":") then HOST[s] = true end end
  if rel:match("fs/etc/hosts$") then
    for line in d:gmatch("[^\n]+") do if not line:match("^%s*#") then for h in (line:match("^%S+%s+(.*)$") or ""):gmatch("%S+") do if h:sub(1, 1) == "#" then break end; host(h) end end end
  end
  if rel:match("fs/etc/ethers$") then for line in d:gmatch("[^\n]+") do if not line:match("^%s*#") then host(line:match("^%S+%s+(%S+)")) end end end
  if rel:match("leases") and rel:match("^fs/") then for line in d:gmatch("[^\n]+") do host(line:match("^%S+ %S+ %S+ (%S+)")) end end
  if rel:match("uci_%-q_show_system") then host(d:match("%.hostname='([^']+)'")) end
  if rel:match("uci_%-q_show_dhcp") then for s in d:gmatch("%.name='([^']+)'") do host(s) end end
  if rel:match("system_board") then host(d:match('"hostname"%s*:%s*"([^"]+)"')) end
  if rel:match("luci%-rpc") or rel:match("ubus_call_dhcp_ipv[46]leases") then for s in d:gmatch('"h?o?s?t?name"%s*:%s*"([^"]+)"') do host(s) end end
end
-- names the redactor keeps on purpose because they name interfaces or are generic words
local IFN, GENERIC = {}, { openwrt = true, localhost = true, lan = true, wan = true, router = true, gateway = true, unknown = true,
                           none = true, dev = true, mac = true, tcp = true, udp = true, dns = true, dhcp = true, br = true }
for _, rel in ipairs(rorder) do if rel:match("proc/net/dev$") then for n in raw[rel]:gmatch("\n%s*([^%s:]+):") do IFN[n:lower()] = true end end end
-- (only the vocabulary word is printed, never the name itself; interface names are just counted)
local generic_hosts, why_kept = 0, {}
-- the stock default SSID "OpenWrt" is also the name of the OS in a dozen files
for sid in pairs(SSID) do if sid:lower() == "openwrt" then SSID[sid] = nil; why_kept[#why_kept + 1] = "the default SSID 'OpenWrt'" end end
for h in pairs(HOST) do
  local l = h:lower()
  if IFN[l] or GENERIC[l] then
    HOST[h] = nil; generic_hosts = generic_hosts + 1
    why_kept[#why_kept + 1] = IFN[l] and "an interface name" or ("the word '" .. l .. "'")
  end
end
table.sort(why_kept)

------------------------------------------------------------------ what the output holds
local omac, oeui, o4, o6, otext = {}, {}, {}, {}, {}
for _, rel in ipairs(oorder) do
  local d = out[rel]
  otext[#otext + 1] = d
  chains(d, function(o) for i = 1, #o - 5 do omac[table.concat(o, ":", i, i + 5)] = true end end)
  for ip in d:gmatch("%f[%d]%d+%.%d+%.%d+%.%d+%f[^%d]") do o4[ip] = true end
  if procnet4(rel) then for h in d:gmatch("%s(%x%x%x%x%x%x%x%x):%x%x%x%x%s") do o4[hex4(h)] = true end end
  v6tokens(d, function(full) o6[full] = true; oeui[full:sub(21)] = true end)
  if procnet6(rel) then for h in d:gmatch("%f[%x](" .. string.rep("%x", 32) .. ")%f[^%x]") do local full = hex6(h); o6[full] = true; oeui[full:sub(21)] = true end end
end
local all = table.concat(otext, "\n")
local alllow = all:lower()

local function count(t) local n = 0; for _ in pairs(t) do n = n + 1 end; return n end
local leaks = {}
local function check(name, set, leaked_fn)
  local n, bad = 0, 0
  for v in pairs(set) do n = n + 1; if leaked_fn(v) then bad = bad + 1 end end
  leaks[#leaks + 1] = { name, n, bad }
  return bad
end
local total = 0
total = total + check("MAC", MAC, function(m)
  if omac[m] then return true end
  local bare = m:gsub(":", "")
  if alllow:find("%f[%x]" .. bare .. "%f[^%x]") then return true end
  if alllow:find("%f[%x]" .. bare:sub(1, 4) .. "%." .. bare:sub(5, 8) .. "%." .. bare:sub(9, 12) .. "%f[^%x]") then return true end
  -- EUI-64: flip the universal/local bit, put ff:fe in the middle
  local b1 = tonumber(bare:sub(1, 2), 16); b1 = (b1 % 4 >= 2) and b1 - 2 or b1 + 2
  local eui = string.format("%02x", b1) .. bare:sub(3, 4) .. ":" .. bare:sub(5, 6) .. "ff:fe" .. bare:sub(7, 8) .. ":" .. bare:sub(9, 12)
  return oeui[eui] or false
end)
total = total + check("IPv4 (public/CGNAT)", V4, function(ip) return o4[ip] or false end)
total = total + check("IPv6 (global/ULA)", V6, function(full) return o6[full] or false end)
-- SSIDs shorter than 6 characters (vendor placeholders such as "AP") are looked for where an
-- SSID is written; anywhere else they are ordinary words ("type AP")
total = total + check("SSID", SSID, function(s)
  if #s >= 6 then return all:find(s, 1, true) ~= nil end
  return all:find("[Ss][Ss][Ii][Dd]['\"]?%s*[ =:]%s*['\"]?" .. s:gsub("%W", "%%%0") .. "%f[^%w]") ~= nil
end)
total = total + check("host name", HOST, function(h)
  local p = ci(h)
  if h:match("^[%w_%-]") then p = "%f[%w_%-]" .. p end
  if h:match("[%w_%-]$") then p = p .. "%f[^%w_%-]" end
  return all:find(p) ~= nil
end)
for _, l in ipairs(leaks) do print(string.format("%-20s found %4d   leaked %d", l[1], l[2], l[3])) end
print(string.format("kept on purpose: %d public resolver IPv4, %d resolver/CDN IPv6 (2606:4700::/32, 2001:4860::/32), %d host names, %d SSIDs (%s)",
  count(kept4), count(kept6), generic_hosts, #why_kept - generic_hosts, #why_kept > 0 and table.concat(why_kept, ", ") or "none"))
print(string.format("files: raw %d, redacted %d", #rorder, #oorder))
if #rorder ~= #oorder then print("file lists differ"); total = total + 1 end
print(total == 0 and "redaction check: OK (0 leaks)" or ("redaction check: FAILED (" .. total .. " leaked values)"))
os.exit(total == 0 and 0 or 1)
