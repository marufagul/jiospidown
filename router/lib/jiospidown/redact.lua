-- redact: hide what identifies a person or a network in text that is about to be shared (the
-- router report, plan 16.11). Pure Lua, no I/O.
--
--   local R = require("jiospidown.redact").new()
--   R:learn(text, kind)      pass 1: collect names to replace everywhere (SSIDs, host names, domains)
--   R:learn_table(t)         the same for every string in a table (keys and values)
--   R:text(s) -> s           pass 2: the redacted text
--   R:table(t) -> copy       deep copy with every key and string value redacted
--   R:stats() -> { macs, ipv4, ipv6, names, ssids, domains, secrets }
--
-- What is replaced. The same input always maps to the same output within one redactor, so the
-- structure of the report survives (which device is on which port, which address is the
-- gateway). Tokens are counters, not hashes: they cannot be reversed or guessed.
--   MAC addresses       a globally administered address keeps its vendor prefix (OUI) and gets
--                       a counter tail (a4:83:e7:00:00:01); a random/locally administered one
--                       becomes 02:00:00:00:00:NN. Also inside DHCP client ids (01:<mac>) and
--                       DUID-LL / DUID-LLT hex strings.
--   IPv4                kept: RFC 1918, loopback, link-local, multicast, 0/8 and the well-known
--                       public resolvers. CGNAT 100.64/10 -> 100.127.x.N, any other -> 198.18.x.N
--                       (the benchmarking range; documentation addresses are replaced too).
--   IPv6                every unicast address -> 2001:db8:0:ffff::N (fe80::N for link-local);
--                       ::, ::1 and multicast are kept. Link-local addresses embed the MAC.
--   SSIDs, host names   learned from `iw`, hostapd/netifd JSON, UCI, /etc/hosts, DHCP leases, the
--                       board's hostname; replaced as literals everywhere -> SSID-N, Host-N
--   domains             names under a public suffix (example: home.example.net) -> domain-N.example
--   secrets             the value of any field whose name looks secret (key, password, psk,
--                       token, secret, private, serial) in UCI and JSON; long base64/hex runs
--                       (tunnel tokens, JWTs) -> <redacted>
local M = {}

local KEEP4 = { ["1.1.1.1"] = true, ["1.0.0.1"] = true, ["8.8.8.8"] = true, ["8.8.4.4"] = true, ["9.9.9.9"] = true,
                ["149.112.112.112"] = true, ["208.67.222.222"] = true, ["208.67.220.220"] = true, ["94.140.14.14"] = true }
-- public suffixes that make a dotted word a domain. Deliberately not: sh so py js lua json conf
-- auto leases log (file names), lan local home internal (local names; host names cover those).
local TLD = {}
for t in ([[com net org io dev app co uk in de fr nl eu info biz me tv cloud xyz site online tech us ca au jp cn ru br
  es it ch se no fi dk pl be at nz za sg hk kr tw my ph th vn pk bd lk np ae sa ir il tr gr pt cz sk hu ro bg ua kz ie
  mx ar cl pe ai gg gle page link live blog shop store top club work space website email family]]):gmatch("%a+") do TLD[t] = true end
-- domains that say nothing about the person (project and infrastructure names)
local KEEPDOM = { ["openwrt.org"] = true, ["github.com"] = true, ["githubusercontent.com"] = true, ["ntp.org"] = true,
                  ["cloudflare.com"] = true, ["tailscale.com"] = true, ["kernel.org"] = true, ["example.com"] = true,
                  ["example.net"] = true, ["example.org"] = true, ["db-ip.com"] = true, ["iptoasn.com"] = true }
-- names that are defaults or words, never personal
local GENERIC = { OpenWrt = true, openwrt = true, localhost = true, lan = true, wan = true, guest = true, router = true,
                  ["*"] = true, none = true, unknown = true, default = true, ["(none)"] = true }

local function secret_name(n)
  n = tostring(n):lower()
  return n == "key" or n:match("^key%d$") ~= nil or n:find("pass", 1, true) ~= nil or n:find("secret", 1, true) ~= nil
      or n:find("token", 1, true) ~= nil or n:find("psk", 1, true) ~= nil or n:find("private", 1, true) ~= nil
      or n:find("preshared", 1, true) ~= nil or n:find("serial", 1, true) ~= nil
      or n:find("imei", 1, true) ~= nil or n:find("imsi", 1, true) ~= nil or n:find("iccid", 1, true) ~= nil
      or n:find("msisdn", 1, true) ~= nil or n:find("api_key", 1, true) ~= nil or n:find("api%-key", 1, true) ~= nil
      or n:find("apikey", 1, true) ~= nil or n == "pin" or n == "pincode" or n == "pin_code" or n == "puk"
      or n == "pwd" or n == "auth_key" or n == "wpa_passphrase" or n == "bearer" or n == "authorization"
      or n == "credential" or n == "credentials"
      or (n:find("ddns", 1, true) ~= nil and (n:find("key", 1, true) ~= nil or n:find("pass", 1, true) ~= nil or n:find("tok", 1, true) ~= nil))
end
M.secret_name = secret_name

local function numeric_secret_name(n)
  n = tostring(n):lower()
  return n == "pin" or n == "pincode" or n == "pin_code" or n == "puk"
      or n:find("imei", 1, true) ~= nil or n:find("imsi", 1, true) ~= nil
      or n:find("iccid", 1, true) ~= nil or n:find("msisdn", 1, true) ~= nil
      or n:find("serial", 1, true) ~= nil
end

local function kv_secret_name(n)
  n = tostring(n):lower()
  return n ~= "key" and not n:match("^key%d$") and secret_name(n)
end

local R = {}
R.__index = R

function M.new()
  return setmetatable({ lit = {}, nlit = { Host = 0, SSID = 0 }, mac = {}, nmac = 0, v4 = {}, n4 = 0, ncg = 0,
                        v6 = {}, n6 = 0, dom = {}, ndom = 0, nsec = 0, sorted = nil }, R)
end

------------------------------------------------------------------ pass 1: learn names
function R:name(s, kind)
  if type(s) ~= "string" then return end
  s = s:match("^%s*(.-)%s*$")
  if #s < 3 or GENERIC[s] or s:match("^[%d%.:]+$") or self.lit[s] then return end
  self.nlit[kind] = self.nlit[kind] + 1
  self.lit[s] = kind .. "-" .. self.nlit[kind]
  self.sorted = nil
end

function R:learn(text, kind)
  if type(text) ~= "string" or text == "" then return end
  -- SSIDs: `iw dev <if> info`, UCI, JSON (netifd, hostapd)
  for s in text:gmatch("\n%s*ssid ([^\n]+)") do self:name(s, "SSID") end
  for s in text:gmatch("^%s*ssid ([^\n]+)") do self:name(s, "SSID") end
  for s in text:gmatch("%.ssid='([^']+)'") do self:name(s, "SSID") end
  for s in text:gmatch('"ssid"%s*:%s*"([^"]+)"') do self:name(s, "SSID") end
  for s in text:gmatch('"mesh_id"%s*:%s*"([^"]+)"') do self:name(s, "SSID") end
  -- host names: JSON, UCI (system hostname, dhcp host names), /etc/hosts, DHCP leases
  for s in text:gmatch('"hostname"%s*:%s*"([^"]+)"') do self:name(s, "Host") end
  for s in text:gmatch("%.hostname='([^']+)'") do self:name(s, "Host") end
  for s in text:gmatch("dhcp%.[%w_@%[%]]+%.name='([^']+)'") do self:name(s, "Host") end
  if kind == "hosts" then
    for line in text:gmatch("[^\n]+") do
      if not line:match("^%s*#") then
        local rest = line:match("^%s*%S+%s+(.+)$")
        for h in (rest or ""):gmatch("%S+") do if h:sub(1, 1) == "#" then break end; self:name(h, "Host") end
      end
    end
  elseif kind == "leases" then
    for line in text:gmatch("[^\n]+") do
      local h = line:match("^%d+ %S+ %S+ (%S+)")                -- dnsmasq: <expiry> <mac> <ip> <name> <id>
      if h then self:name(h, "Host") end
      for n in line:gmatch("^#.-%s(%S+)%s+%d+%s+%S+%s*$") do self:name(n, "Host") end   -- odhcpd state file
    end
  end
end

function R:learn_table(t, seen)
  seen = seen or {}
  if type(t) ~= "table" or seen[t] then return end
  seen[t] = true
  for k, v in pairs(t) do
    if (k == "hostname" or k == "host") and type(v) == "string" then self:name(v, "Host")
    elseif (k == "ssid" or k == "mesh_id") and type(v) == "string" then self:name(v, "SSID")
    elseif type(v) == "table" then self:learn_table(v, seen) end
  end
end

------------------------------------------------------------------ pass 2: replace
function R:macval(m)
  local l = m:lower():gsub("%-", ":")
  if l == "00:00:00:00:00:00" or l == "ff:ff:ff:ff:ff:ff" or l:match("^33:33:") or l:match("^01:00:5e:") or l:match("^01:80:c2:") then return m end
  local t = self.mac[l]
  if not t then
    self.nmac = self.nmac + 1
    local n, first = self.nmac, tonumber(l:sub(1, 2), 16)
    local tail = string.format("%02x:%02x:%02x", math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256)
    -- a globally administered unicast address keeps its vendor prefix (bit 1: local, bit 0: group)
    t = (first % 4 == 0) and (l:sub(1, 8) .. ":" .. tail) or ("02:00:00:" .. tail)
    self.mac[l] = t
  end
  if m:find("-", 1, true) then t = t:gsub(":", "-") end
  if m:match("%u") then t = t:upper() end
  return t
end

function R:ipv4(s)
  local a, b, c, d = s:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
  if not a or a > 255 or b > 255 or c > 255 or d > 255 then return s end
  if a == 10 or a == 127 or a == 0 or a >= 224 or (a == 172 and b >= 16 and b < 32) or (a == 192 and b == 168)
     or (a == 169 and b == 254) or KEEP4[s] then return s end
  if not self.v4[s] then
    if a == 100 and b >= 64 and b < 128 then self.ncg = self.ncg + 1; self.v4[s] = "100.127." .. math.floor(self.ncg / 254) .. "." .. (self.ncg % 254 + 1)
    else self.n4 = self.n4 + 1; self.v4[s] = "198.18." .. math.floor(self.n4 / 254) .. "." .. (self.n4 % 254 + 1) end
  end
  return self.v4[s]
end

local function expand(a)
  local l, r = a:match("^(.-)::(.*)$")
  local g = {}
  local function add(part) for h in part:gmatch("[^:]+") do g[#g + 1] = string.format("%04x", tonumber(h, 16) or 0) end end
  if l then
    add(l)
    local rg = {}
    for h in r:gmatch("[^:]+") do rg[#rg + 1] = h end
    for _ = 1, 8 - #g - #rg do g[#g + 1] = "0000" end
    add(r)
  else add(a) end
  return table.concat(g, ":")
end

function R:ipv6(tok)
  local colons = select(2, tok:gsub(":", ""))
  if colons < 2 or #tok < 3 then return tok end
  if tok:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then return tok end          -- a MAC
  if not (tok:find("::", 1, true) or colons == 7) then return tok end            -- times, other colon lists
  if tok:find(":::", 1, true) then return tok end
  local h = 0
  for g in tok:gmatch("[^:]+") do if #g > 4 then return tok end; h = h + 1 end
  if h > 8 then return tok end
  local full = expand(tok:lower())
  if #full ~= 39 then return tok end
  if full == "0000:0000:0000:0000:0000:0000:0000:0000" or full == "0000:0000:0000:0000:0000:0000:0000:0001" then return tok end
  local first = tonumber(full:sub(1, 4), 16)
  if first >= 0xff00 then return tok end                                         -- multicast
  if not self.v6[full] then self.n6 = self.n6 + 1; self.v6[full] = self.n6 end
  local n = self.v6[full]
  return (full:sub(1, 4) == "fe80" and "fe80::" or "2001:db8:0:ffff::") .. string.format("%x", n)
end

function R:domain(w)
  local labels = {}
  for l in w:gmatch("[^%.]+") do labels[#labels + 1] = l end
  if #labels < 2 then return w end
  local tld = labels[#labels]:lower()
  if not TLD[tld] or labels[#labels]:match("%d") then return w end
  local base = (labels[#labels - 1] .. "." .. labels[#labels]):lower()
  if KEEPDOM[base] or KEEPDOM[w:lower()] or base:match("^domain%-%d+%.example$") then return w end
  local k = w:lower()
  if not self.dom[k] then self.ndom = self.ndom + 1; self.dom[k] = "domain-" .. self.ndom .. ".example" end
  return self.dom[k]
end

local function plain_replace(s, from, to)
  local i, j = s:find(from, 1, true)
  while i do
    s = s:sub(1, i - 1) .. to .. s:sub(j + 1)
    i, j = s:find(from, i + #to, true)
  end
  return s
end

function R:text(s)
  if type(s) ~= "string" or s == "" then return s end
  local function sec() self.nsec = self.nsec + 1; return "<redacted>" end
  -- OpenVPN inline blocks: <key>, <tls-crypt>, <tls-crypt-v2>, <tls-auth>
  for _, tag in ipairs({ "key", "tls%-crypt%-v2", "tls%-crypt", "tls%-auth" }) do
    s = s:gsub("(<" .. tag .. ">)(.-)(</" .. tag .. ">)", function(open, body, close)
      if body:match("%S") and not body:match("^%s*<redacted>%s*$") then
        return open .. "\n" .. sec() .. "\n" .. close
      end
    end)
  end
  -- secrets by field name: UCI `a.b.key='...'`, UCI config `option password '...'`,
  -- JSON `"key": "..."`, numeric modem IDs, `Serial : ...`, `equipment id: ...`, Bearer/CLI tokens
  s = s:gsub("(%.([%w_]+)=)('[^'\n]*')", function(p, n, v) if secret_name(n) and v ~= "''" and v ~= "'<redacted>'" then return p .. "'" .. sec() .. "'" end end)
  s = s:gsub("(%f[%a]option%s+([%w_]+)%s+)('[^'\n]*')", function(p, n, v) if secret_name(n) and v ~= "''" and v ~= "'<redacted>'" then return p .. "'" .. sec() .. "'" end end)
  s = s:gsub('(%f[%a]option%s+([%w_]+)%s+)("[^"\n]*")', function(p, n, v) if secret_name(n) and v ~= '""' and v ~= '"<redacted>"' then return p .. '"' .. sec() .. '"' end end)
  s = s:gsub("(%f[%a]option%s+([%w_]+)%s+)([^%s'\"#\r\n]+)", function(p, n, v) if secret_name(n) and v ~= "<redacted>" then return p .. sec() end end)
  s = s:gsub('("([%w_%-]+)"%s*:%s*)"([^"\n]*)"', function(p, n, v) if secret_name(n) and v ~= "" and v ~= "<redacted>" then return p .. '"' .. sec() .. '"' end end)
  s = s:gsub('("([%w_%-]+)"%s*:%s*)(%d+)', function(p, n) if numeric_secret_name(n) then return p .. '"' .. sec() .. '"' end end)
  s = s:gsub("(%f[%a][Ss]erial%s*:%s*)([^\r\n]+)", function(p, v) if v ~= "<redacted>" then return p .. sec() end end)
  s = s:gsub("(%f[%a][Ee]quipment%s+[Ii][Dd]%s*:%s*)([^\r\n]+)", function(p, v) if v ~= "<redacted>" then return p .. sec() end end)
  s = s:gsub("(%-%-token[=%s]+)(%S+)", function(p, v) if v ~= "<redacted>" then return p .. sec() end end)
  s = s:gsub("(%f[%a][Aa]uthorization%s*:%s*[Bb]earer%s+)(%S+)", function(p, v) if v ~= "<redacted>" then return p .. sec() end end)
  -- WireGuard / AmneziaWG / modem / API / DDNS key=val (including URL query params) and key: val pairs
  s = s:gsub("(%f[%w_%-]([%w_%-]+)%s*=%s*)([^%s'\"&;,\r\n]+)", function(p, n, v)
    if kv_secret_name(n) and v ~= "<redacted>" then return p .. sec() end
  end)
  s = s:gsub("(%f[%w_%-]([%w_%-]+)%s*:%s*)([^%s'\"&;,?\r\n]+)", function(p, n, v)
    if kv_secret_name(n) and v ~= "<redacted>" and not (n:lower() == "authorization" and v:lower() == "bearer") then
      return p .. sec()
    end
  end)
  -- learned names, longest first, as literals
  if not self.sorted then
    local l = {}
    for k, v in pairs(self.lit) do l[#l + 1] = { k, v } end
    table.sort(l, function(a, b) if #a[1] ~= #b[1] then return #a[1] > #b[1] end; return a[1] < b[1] end)
    self.sorted = l
  end
  for _, p in ipairs(self.sorted) do if s:find(p[1], 1, true) then s = plain_replace(s, p[1], p[2]) end end
  -- MACs inside DHCP identifiers first, then whole MACs (colon or dash notation)
  local M6 = "%x%x:%x%x:%x%x:%x%x:%x%x:%x%x"
  local H12 = string.rep("%x", 12)
  local function hexmac(h) return (self:macval(h:gsub("(%x%x)", "%1:"):sub(1, 17)):gsub(":", "")) end
  s = s:gsub("%f[%x:]01:(" .. M6 .. ")%f[^%x:]", function(m) return "01:" .. self:macval(m) end)
  s = s:gsub("%f[%x](00030001)(" .. H12 .. ")%f[^%x]", function(p, h) return p .. hexmac(h) end)
  s = s:gsub("%f[%x](00010001%x%x%x%x%x%x%x%x)(" .. H12 .. ")%f[^%x]", function(p, h) return p .. hexmac(h) end)
  s = s:gsub("%f[%x:]" .. M6 .. "%f[^%x:]", function(m) return self:macval(m) end)
  s = s:gsub("%f[%x%-]%x%x%-%x%x%-%x%x%-%x%x%-%x%x%-%x%x%f[^%x%-]", function(m) return self:macval(m) end)
  -- addresses
  s = s:gsub("%f[%d]%d+%.%d+%.%d+%.%d+%f[^%d]", function(a) return self:ipv4(a) end)
  s = s:gsub("[%x:]+", function(t) return self:ipv6(t) end)
  -- domains under a public suffix
  s = s:gsub("%f[%w][%w%-]+%.[%w%-%.]*%w", function(w) return self:domain(w) end)
  -- long opaque runs: tunnel tokens, JWTs, API keys
  s = s:gsub("eyJ[%w%+/=_%-%.]+", function(t) if #t >= 24 then return sec() end end)
  s = s:gsub("[%w%+_%-=]+", function(t)
    if #t >= 40 and t:match("%d") and t:match("%a") then return sec() end
  end)
  return s
end

function R:table(t, seen)
  if type(t) ~= "table" then return type(t) == "string" and self:text(t) or t end
  seen = seen or {}
  if seen[t] then return seen[t] end
  local o = {}
  seen[t] = o
  for k, v in pairs(t) do
    local nk = type(k) == "string" and self:text(k) or k
    if type(k) == "string" and secret_name(k) and type(v) == "string" and v ~= "" then self.nsec = self.nsec + 1; o[nk] = "<redacted>"
    else o[nk] = self:table(v, seen) end
  end
  return o
end

function R:stats()
  local n = 0
  for _ in pairs(self.dom) do n = n + 1 end
  return { macs = self.nmac, ipv4 = self.n4 + self.ncg, ipv6 = self.n6, names = self.nlit.Host, ssids = self.nlit.SSID,
           domains = n, secrets = self.nsec }
end

return M
