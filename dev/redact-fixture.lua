#!/usr/bin/lua
-- Redact a raw capture (dev/capture-fixtures.sh) into a fixture that can be committed.
--   lua dev/redact-fixture.lua <raw dir> <out dir>
-- Then prove it: lua dev/check-redaction.lua <raw dir> <out dir>   (must report 0 leaks)
--
-- Every file is treated as free text (kernel logs, pstore/ramoops dumps, JSON, uci, tables), and
-- every value is replaced consistently across files (the same input always maps to the same output):
--   MAC addresses   -> 02:00:5e:10:xx:yy (locally administered), in any case, ':' or '-'
--                      separated (kept as written), inside longer octet chains (the 14-octet
--                      `MAC=dst:src:type` of iptables log lines, DHCP client ids 01:<mac>, DUIDs
--                      in colon form), as DUID-LL/LLT hex strings, and every other spelling of a
--                      MAC seen anywhere (bare 12 hex digits, aabb.ccdd.eeff)
--   public IPv4     -> 203.0.113.n; CGNAT 100.64/10 -> 100.64.0.n (private ranges, loopback,
--                      documentation ranges and 1.1.1.1/1.0.0.1/8.8.8.8/8.8.4.4/9.9.9.9 kept);
--                      also the little-endian hex form in /proc/net/{tcp,udp,raw}
--   IPv6            -> global 2001:db8:ffff::n, unique-local fd00:5e10::n, link-local
--                      fe80::5eff:fe10:n, keeping full or short notation; also the hex form in
--                      /proc/net/{tcp6,udp6,raw6,if_inet6}
--   SSIDs           -> ExampleNet-n (from iw, uci wireless, hostapd and netifd status), anywhere;
--                      SSIDs shorter than 6 characters (vendor placeholders such as "AP") only
--                      where an SSID is written (`ssid X`, `.ssid='X'`, `"ssid": "X"`, `ssid=X`),
--                      so that "type AP" in `iw` output stays what it is
--   host names      -> Host-n (from /etc/hosts, leases, ethers, luci-rpc host hints, uci system
--                      and dhcp, ubus system board), as whole words in any case, anywhere
--   uci user names and passwords (username, password, key, psk, ...) -> 'REDACTED'
-- Lua 5.1 (run it in a test image: docker run ... jiospidown-test:25.12.6 lua dev/redact-fixture.lua ...).
-- dev/check-redaction.lua is the independent check; tests/unit/redact_test.lua pins both.
local RAW, OUT = arg[1], arg[2]
assert(RAW and OUT, "usage: redact-fixture.lua <raw dir> <out dir>")
local function sh(c) local p = io.popen(c); local d = p:read("*a"); p:close(); return d end
local function readf(p) local f = io.open(p, "rb"); if not f then return nil end; local d = f:read("*a"); f:close(); return d end
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local files, data = {}, {}
for rel in sh("cd " .. q(RAW) .. " && find . -type f | sort"):gmatch("[^\n]+") do
  rel = rel:sub(3); files[#files + 1] = rel; data[rel] = readf(RAW .. "/" .. rel) or ""
end

------------------------------------------------------------------ MACs
local macs, nm = {}, 0          -- lower-case colon form -> replacement (lower-case colon form)
local function special(l) return l == "00:00:00:00:00:00" or l == "ff:ff:ff:ff:ff:ff" or l:match("^33:33:") or l:match("^01:00:5e:") or l:match("^01:80:c2:") end
local function newmac(l)
  if special(l) then return l end
  if not macs[l] then nm = nm + 1; macs[l] = string.format("02:00:5e:10:%02x:%02x", math.floor(nm / 256) % 256, nm % 256) end
  return macs[l]
end
-- `octs` is a list of 2-digit hex strings as written; returns the redacted list
local function chain(octs)
  local n = #octs
  local lo = {}
  for i, o in ipairs(octs) do lo[i] = o:lower() end
  local function mac_at(i)   -- replace octets i..i+5
    local r = newmac(table.concat(lo, ":", i, i + 5))
    local k = 0
    for h in r:gmatch("%x%x") do octs[i + k] = h; k = k + 1 end
  end
  local head = table.concat(lo, ":", 1, math.min(n, 4))
  if n == 6 then mac_at(1)
  elseif n == 7 and lo[1] == "01" then mac_at(2)                       -- DHCP client id
  elseif n == 10 and head:match("^00:03:00:") then mac_at(5)           -- DUID-LL
  elseif n == 14 and head:match("^00:01:00:") then mac_at(9)           -- DUID-LLT
  elseif n == 14 then mac_at(1); mac_at(7)                             -- iptables MAC=dst:src:type
  elseif n % 6 == 0 then for i = 1, n, 6 do mac_at(i) end
  elseif n > 6 then
    -- unknown chain: every octet replaced from a counter, so nothing of it survives
    local r = newmac(table.concat(lo, ":"))
    local seed = tonumber(r:sub(-5):gsub(":", ""), 16)
    for i = 1, n do octs[i] = string.format("%02x", (seed * 7 + i * 13) % 256) end
  end
  return octs
end
-- a run of octets: 2 hex digits, one separator (':' or '-'), ..., not touching more hex or separators
local function each_chain(d, fn)
  return (d:gsub("()(%x%x[:%-][%x:%-]*%x%x)()", function(s, run, e)
    -- part of a longer token (an IPv6 address, a hex dump)? A separator next to the run is fine
    -- when it is not followed or preceded by more hex ("MAC:aa:..:ff: text")
    local b1, b2, a1, a2 = d:sub(s - 1, s - 1), d:sub(s - 2, s - 2), d:sub(e, e), d:sub(e + 1, e + 1)
    if b1:match("%x") or (b1:match("[:%-]") and b2:match("%x")) then return nil end
    if a1:match("%x") or (a1:match("[:%-]") and a2:match("%x")) then return nil end
    local sep = run:sub(3, 3)
    local octs = {}
    for o in run:gmatch("[^" .. (sep == "-" and "%-" or ":") .. "]+") do
      if not o:match("^%x%x$") then return nil end
      octs[#octs + 1] = o
    end
    if #octs < 6 or #run ~= #octs * 3 - 1 then return nil end
    return fn(octs, sep)
  end))
end
local function upper(s) return s:find("%u") ~= nil end
-- pass 1: learn every MAC written with separators
for _, rel in ipairs(files) do each_chain(data[rel], function(octs) chain(octs); return nil end) end
-- DUID-LL / DUID-LLT hex strings and client ids inside them hold MACs too
local H12 = string.rep("%x", 12)
local function learn_hex(h) newmac(h:lower():gsub("(%x%x)", "%1:"):sub(1, 17)) end
for _, rel in ipairs(files) do
  for h in data[rel]:gmatch("%f[%x]00030001(" .. H12 .. ")%f[^%x]") do learn_hex(h) end
  for h in data[rel]:gmatch("%f[%x]00010001%x%x%x%x%x%x%x%x(" .. H12 .. ")%f[^%x]") do learn_hex(h) end
end

------------------------------------------------------------------ IPv4 / IPv6
local v4, n4, ncg = {}, 0, 0
local function ipv4(s)
  local a, b, c, d = s:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$"); a, b = tonumber(a), tonumber(b)
  if not a or a > 255 or b > 255 or tonumber(c) > 255 or tonumber(d) > 255 then return s end
  if a == 10 or a == 127 or a == 0 or a >= 224 or (a == 172 and b >= 16 and b < 32) or (a == 192 and b == 168) or (a == 169 and b == 254) then return s end
  if s == "1.1.1.1" or s == "1.0.0.1" or s == "8.8.8.8" or s == "8.8.4.4" or s == "9.9.9.9" then return s end
  if a == 192 and b == 0 and tonumber(c) == 2 or a == 198 and (b == 51 and tonumber(c) == 100 or b == 18 or b == 19) or a == 203 and b == 0 and tonumber(c) == 113 then return s end
  if not v4[s] then
    if a == 100 and b >= 64 and b < 128 then ncg = ncg + 1; v4[s] = "100.64.0." .. ncg
    else n4 = n4 + 1; v4[s] = "203.0.113." .. (n4 % 254 + 1) end
  end
  return v4[s]
end
local function expand(a)
  local l, r = a:match("^(.-)::(.*)$")
  local g = {}
  local function add(part) for h in part:gmatch("[^:]+") do g[#g + 1] = string.format("%04x", tonumber(h, 16) or 0) end end
  if l then add(l); local rg = {}; for h in r:gmatch("[^:]+") do rg[#rg + 1] = h end; for _ = 1, 8 - #g - #rg do g[#g + 1] = "0000" end; add(r) else add(a) end
  return table.concat(g, ":")
end
local v6, n6 = {}, 0
-- full (39-char lower-case) IPv6 -> replacement short form, or nil to keep
local function v6map(full)
  local first = tonumber(full:sub(1, 4), 16)
  local global, ula, ll = first >= 0x2000 and first < 0x4000, first >= 0xfc00 and first < 0xfe00, full:sub(1, 4) == "fe80"
  if not (global or ula or ll) then return nil end
  local p9 = full:sub(1, 9)
  if p9 == "2001:0db8" or p9 == "2606:4700" or p9 == "2001:4860" then return nil end
  if not v6[full] then n6 = n6 + 1; v6[full] = n6 end
  local n = v6[full]
  return (ll and "fe80::5eff:fe10:" or ula and "fd00:5e10::" or "2001:db8:ffff::") .. string.format("%x", n)
end
local function ipv6(tok)
  local colons = select(2, tok:gsub(":", ""))
  if not (tok:find("::", 1, true) or colons == 7) or colons < 2 or #tok < 6 then return tok end
  -- (clock times have two colons and no "::", so they never get here; an 8-group address made
  -- only of decimal digits is still an address: the old "digits only" rule leaked those)
  local full = expand(tok:lower())
  if #full ~= 39 then return tok end
  local short = v6map(full)
  if not short then return tok end
  if #tok == 39 then return expand(short) end
  return short
end
-- /proc/net hex forms (little-endian 32-bit words, as on the routers' ARM and MIPS-el CPUs)
local function hex4(h)
  local b = {}
  for i = 7, 1, -2 do b[#b + 1] = tonumber(h:sub(i, i + 1), 16) end
  return table.concat(b, ".")
end
local function unhex4(ip)
  local a, b, c, d = ip:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  return string.format("%02X%02X%02X%02X", d, c, b, a)
end
local function hex6(h)          -- 32 hex digits (4 LE words) -> full IPv6
  local g = {}
  for w = 0, 3 do
    local word = h:sub(w * 8 + 1, w * 8 + 8)
    local be = word:sub(7, 8) .. word:sub(5, 6) .. word:sub(3, 4) .. word:sub(1, 2)
    g[#g + 1] = be:sub(1, 4):lower(); g[#g + 1] = be:sub(5, 8):lower()
  end
  return table.concat(g, ":")
end
local function unhex6(full, upcase)
  local hex = full:gsub(":", "")
  local out = {}
  for w = 0, 3 do
    local be = hex:sub(w * 8 + 1, w * 8 + 8)
    out[#out + 1] = be:sub(7, 8) .. be:sub(5, 6) .. be:sub(3, 4) .. be:sub(1, 2)
  end
  local s = table.concat(out)
  return upcase and s:upper() or s
end
local function procnet(rel, d)
  if rel:match("proc/net/tcp$") or rel:match("proc/net/udp$") or rel:match("proc/net/raw$") then
    d = d:gsub("(%s)(%x%x%x%x%x%x%x%x)(:%x%x%x%x%s)", function(a, h, b)
      local ip = hex4(h); local r = ipv4(ip)
      return a .. (r == ip and h or unhex4(r)) .. b
    end)
  elseif rel:match("proc/net/tcp6$") or rel:match("proc/net/udp6$") or rel:match("proc/net/raw6$") or rel:match("proc/net/if_inet6$") then
    d = d:gsub("%f[%x](" .. string.rep("%x", 32) .. ")%f[^%x]", function(h)
      local full = hex6(h)
      -- IPv4-mapped (::ffff:a.b.c.d)
      if full:sub(1, 30) == "0000:0000:0000:0000:0000:ffff:" then
        local ip = tonumber(full:sub(31, 32), 16) .. "." .. tonumber(full:sub(33, 34), 16) .. "." .. tonumber(full:sub(36, 37), 16) .. "." .. tonumber(full:sub(38, 39), 16)
        local r = ipv4(ip)
        if r == ip then return h end
        local a, b, c, e = r:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
        return unhex6(full:sub(1, 30) .. string.format("%02x%02x:%02x%02x", a, b, c, e), h:find("%u") ~= nil)
      end
      local short = v6map(full)
      if not short then return h end
      return unhex6(expand(short), h:find("%u") ~= nil)
    end)
  end
  return d
end

------------------------------------------------------------------ names
local literal, nl = {}, 0
local IFNAMES = {}
for _, rel in ipairs(files) do
  if rel:match("proc/net/dev$") then for n in data[rel]:gmatch("\n%s*([^%s:]+):") do IFNAMES[n:lower()] = true end end
end
-- words that are names of things, not of a household's devices
local GENERIC = { openwrt = true, localhost = true, lan = true, wan = true, router = true, gateway = true, unknown = true,
                  none = true, dev = true, mac = true, tcp = true, udp = true, dns = true, dhcp = true, br = true }
local addlit
function addlit(s, kind)
  if not s then return end
  s = s:gsub("^%s+", ""):gsub("%s+$", "")
  if #s < 2 or literal[s] or s:match("^localhost") or s:match("^ip6%-") or s:match("^%d+$") or s:match("^[%d%.]+$") or s:find(":") then return end
  if kind == "Host" and (GENERIC[s:lower()] or IFNAMES[s:lower()]) then return end
  if kind == "ExampleNet" then
    -- iw writes spaces and non-printable bytes as \xNN: one name for both spellings
    local raw = s:gsub("\\x(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
    if raw:lower() == "openwrt" then return end   -- the stock default SSID, also the OS name
    if literal[raw] then literal[s] = literal[raw]; return end
    nl = nl + 1; literal[raw] = { kind = kind, to = kind .. "-" .. nl }; literal[s] = literal[raw]
    return
  end
  -- "name.lan": the first label is the name; a domain that is not a stock LAN suffix is private too
  local first, rest = s:match("^([^%.]+)%.(.+)$")
  if first then
    addlit(first, kind)
    local r = rest:lower()
    if not (r == "lan" or r == "local" or r == "home" or r == "localdomain" or r == "internal" or r == "home.arpa") then addlit(rest, kind) end
    return
  end
  nl = nl + 1; literal[s] = { kind = kind, to = kind .. "-" .. nl }
end
local function json_strings(d, key) local t = {}; for v in d:gmatch('"' .. key .. '"%s*:%s*"([^"]*)"') do t[#t + 1] = v end; return t end
for _, rel in ipairs(files) do
  local d = data[rel]
  -- SSIDs
  if rel:match("iw_dev") or rel:match("unknowns%.txt$") then for s in d:gmatch("\n%s*ssid ([^\n]+)") do addlit(s, "ExampleNet") end end
  if rel:match("uci_%-q_show_wireless") then for s in d:gmatch("%.ssid='([^']+)'") do addlit(s, "ExampleNet") end end
  if rel:match("hostapd%.") or rel:match("network%.wireless") or rel:match("iwinfo") then for _, s in ipairs(json_strings(d, "ssid")) do addlit(s, "ExampleNet") end end
  -- host names
  if rel:match("fs/etc/hosts$") then
    for line in d:gmatch("[^\n]+") do
      if not line:match("^%s*#") then local rest = line:match("^%S+%s+(.*)$") or ""; for h in rest:gmatch("%S+") do if h:sub(1, 1) == "#" then break end; addlit(h, "Host") end end
    end
  end
  if rel:match("fs/etc/ethers$") then for line in d:gmatch("[^\n]+") do if not line:match("^%s*#") then addlit(line:match("^%S+%s+(%S+)"), "Host") end end end
  if rel:match("leases") and rel:match("^fs/") then for line in d:gmatch("[^\n]+") do addlit(line:match("^%S+ %S+ %S+ (%S+)"), "Host") end end
  if rel:match("uci_%-q_show_system") then addlit(d:match("%.hostname='([^']+)'"), "Host") end
  if rel:match("uci_%-q_show_dhcp") then for s in d:gmatch("%.name='([^']+)'") do addlit(s, "Host") end end
  if rel:match("ubus_call_system_board") then addlit(d:match('"hostname":%s*"([^"]+)"'), "Host") end
  if rel:match("luci%-rpc") or rel:match("ubus_call_dhcp_ipv[46]leases") then
    for _, k in ipairs({ "name", "hostname" }) do for _, s in ipairs(json_strings(d, k)) do addlit(s, "Host") end end
  end
end
-- iw writes an SSID's spaces and non-printable bytes as \xNN; uci, hostapd and netifd write them
-- as they are. Map both spellings to the same name.
local extra = {}
for k, v in pairs(literal) do
  if v.kind == "ExampleNet" then
    local esc = k:gsub("[^%w%p]", function(c) return string.format("\\x%02x", c:byte()) end)
    if esc ~= k and not literal[esc] then extra[esc] = v end
  end
end
for k, v in pairs(extra) do literal[k] = v end
local lits = {}
for k, v in pairs(literal) do lits[#lits + 1] = { k, v.to, v.kind } end
table.sort(lits, function(a, b) if #a[1] ~= #b[1] then return #a[1] > #b[1] end; return a[1] < b[1] end)
local function ci(s)   -- a Lua pattern matching s in any case
  return (s:gsub("%W", "%%%0"):gsub("%a", function(c) return "[" .. c:lower() .. c:upper() .. "]" end))
end
local function replace_plain(d, from, to)
  local out, i = {}, 1
  while true do
    local a, b = d:find(from, i, true)
    if not a then break end
    out[#out + 1] = d:sub(i, a - 1); out[#out + 1] = to; i = b + 1
  end
  out[#out + 1] = d:sub(i)
  return table.concat(out)
end
local function replace_word(d, from, to)
  local p = ci(from)
  if from:match("^[%w_%-]") then p = "%f[%w_%-]" .. p end
  if from:match("[%w_%-]$") then p = p .. "%f[^%w_%-]" end
  return (d:gsub(p, (to:gsub("%%", "%%%%"))))
end

-- a short SSID: only right after an SSID key, and only as the whole value
local M_SSID = 6
local function replace_ssid_ctx(d, from, to)
  local p = "([Ss][Ss][Ii][Dd]['\"]?%s*[ =:]%s*['\"]?)" .. from:gsub("%W", "%%%0") .. "(['\"]?)"
  return (d:gsub(p, function(a, b) return a .. to .. b end))
end

------------------------------------------------------------------ write
os.execute("rm -rf " .. q(OUT) .. " && mkdir -p " .. q(OUT))
for _, rel in ipairs(files) do
  local d = data[rel]
  -- uci secrets the capture did not blank already
  d = d:gsub("([%w_@%[%]%.%-]+%.([%w_]+))='([^'\n]*)'", function(k, opt)
    local o = opt:lower()
    if o == "username" or o == "password" or o == "key" or o == "psk" or o == "sae_password" or o == "auth_secret"
       or o == "priv_key" or o == "private_key" or o == "wpa_passphrase" or o == "token" or o == "secret" then return k .. "='REDACTED'" end
  end)
  -- names first (an SSID or host name may contain anything below)
  for _, l in ipairs(lits) do
    if l[3] == "Host" then d = replace_word(d, l[1], l[2])
    elseif #l[1] >= M_SSID then d = replace_plain(d, l[1], l[2])
    else d = replace_ssid_ctx(d, l[1], l[2]) end
  end
  -- MACs written with separators, in every chain, keeping separator and case
  d = each_chain(d, function(octs, sep)
    local up = upper(table.concat(octs))
    local r = chain(octs)
    local s = table.concat(r, sep)
    return up and s:upper() or s
  end)
  -- DUID hex strings
  local function hexmac(h)
    local r = newmac(h:lower():gsub("(%x%x)", "%1:"):sub(1, 17)):gsub(":", "")
    return upper(h) and r:upper() or r
  end
  d = d:gsub("%f[%x](00030001)(" .. H12 .. ")%f[^%x]", function(p, h) return p .. hexmac(h) end)
  d = d:gsub("%f[%x](00010001%x%x%x%x%x%x%x%x)(" .. H12 .. ")%f[^%x]", function(p, h) return p .. hexmac(h) end)
  -- any other spelling of a MAC seen above: bare 12 hex digits, Cisco aabb.ccdd.eeff
  d = d:gsub("%f[%x](" .. H12 .. ")%f[^%x]", function(h)
    local l = h:lower():gsub("(%x%x)", "%1:"):sub(1, 17)
    if macs[l] then local r = macs[l]:gsub(":", ""); return upper(h) and r:upper() or r end
  end)
  d = d:gsub("%f[%x](%x%x%x%x)%.(%x%x%x%x)%.(%x%x%x%x)%f[^%x]", function(a, b, c)
    local l = (a .. b .. c):lower():gsub("(%x%x)", "%1:"):sub(1, 17)
    if macs[l] then local r = macs[l]:gsub(":", ""); r = r:sub(1, 4) .. "." .. r:sub(5, 8) .. "." .. r:sub(9, 12); return upper(a .. b .. c) and r:upper() or r end
  end)
  d = procnet(rel, d)
  d = d:gsub("%f[%d]%d+%.%d+%.%d+%.%d+%f[^%d]", ipv4)
  d = d:gsub("[%x:]+", ipv6)
  local p = OUT .. "/" .. rel
  os.execute("mkdir -p " .. q(p:match("^(.*)/")))
  local f = assert(io.open(p, "wb")); f:write(d); f:close()
end
print(string.format("redacted %d files: %d MACs, %d IPv4, %d IPv6, %d names -> %s", #files, nm, n4 + ncg, n6, nl, OUT))
