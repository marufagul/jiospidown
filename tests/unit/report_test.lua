-- `jiospidown doctor --report` (plan 16.11): the redactor on its own, then the whole report built in
-- replay on every fixture and on a "leaky" copy of the Jio fixture that carries realistic MACs,
-- public addresses, SSIDs, device names, a Wi-Fi password and a home domain. Every value that
-- identifies a person or a network is collected from the fixture files independently of the
-- redactor, and none may appear in the report. Then the real CLI, live, in the test image.
local T = ...
local json = require "luci.jsonc"
local G2 = require "golden2"
local RED = require "jiospidown.redact"
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

T.test("redact: MACs keep the vendor prefix, consistently; local MACs lose everything", function()
  local R = RED.new()
  local a = R:text("sta a4:83:e7:5c:10:01 and A4:83:E7:5C:10:01 and a4-83-e7-5c-10-01 then 02:11:22:33:44:55")
  T.match(a, "^sta a4:83:e7:00:00:01 and A4:83:E7:00:00:01 and a4%-83%-e7%-00%-00%-01 then 02:00:00:00:00:02$")
  T.eq(R:text("a4:83:e7:5c:10:01"), "a4:83:e7:00:00:01", "same input, same token")
  T.eq(R:text("ff:ff:ff:ff:ff:ff 33:33:00:00:00:01 00:00:00:00:00:00"), "ff:ff:ff:ff:ff:ff 33:33:00:00:00:01 00:00:00:00:00:00")
  T.eq(R:text("01:a4:83:e7:5c:10:01"), "01:a4:83:e7:00:00:01", "DHCP client id")
  T.eq(R:text("00030001a483e75c1001"), "00030001a483e7000001", "DUID-LL")
end)

T.test("redact: private addresses kept, public and IPv6 replaced, resolvers kept", function()
  local R = RED.new()
  T.eq(R:text("192.168.1.1 10.0.0.5 172.20.1.1 127.0.0.1 169.254.1.1 255.255.255.0 224.0.0.251"), "192.168.1.1 10.0.0.5 172.20.1.1 127.0.0.1 169.254.1.1 255.255.255.0 224.0.0.251")
  T.eq(R:text("wan 49.36.21.7 gw 49.36.21.1 dns 1.1.1.1 8.8.8.8 again 49.36.21.7"), "wan 198.18.0.2 gw 198.18.0.3 dns 1.1.1.1 8.8.8.8 again 198.18.0.2")
  T.eq(R:text("cgnat 100.72.5.9"), "cgnat 100.127.0.2")
  T.eq(R:text("2405:201:abcd:12::1/64 fe80::a683:e7ff:fe5c:1001 ::1 ff02::1 fd12:3456:789a::1"),
       "2001:db8:0:ffff::1/64 fe80::2 ::1 ff02::1 2001:db8:0:ffff::3")
  T.eq(R:text("12:34:56 up 3 days"), "12:34:56 up 3 days", "clock times are not addresses")
end)

T.test("redact: secrets by field name, learned names everywhere, domains, long tokens", function()
  local R = RED.new()
  local uci = "wireless.default_radio0.ssid='Sharma Home'\nwireless.default_radio0.key='hunter2pass'\nsystem.@system[0].hostname='rohan-router'\ndhcp.@dnsmasq[0].authoritative='1'\n"
  local js = '{ "ssid": "Sharma Home", "key": "hunter2pass", "sae_password": "x9", "hostname": "Rohans-MacBook-Pro", "serial": "SN123456" }'
  R:learn(uci); R:learn(js); R:learn("1796528850 a4:83:e7:5c:10:01 192.168.1.21 Priyas-iPhone *\n", "leases")
  local u, j = R:text(uci), R:text(js)
  T.ok(not u:find("hunter2pass", 1, true) and not j:find("hunter2pass", 1, true), "Wi-Fi key")
  T.ok(not (u .. j):find("Sharma Home", 1, true), "SSID"); T.match(u, "ssid='SSID%-1'")
  T.ok(not (u .. j):find("rohan%-router") and not j:find("Rohans", 1, true) and not j:find("SN123456", 1, true), "names, serial")
  T.match(u, "authoritative='1'", "an option that only contains 'auth' is not a secret")
  T.eq(R:text("Priyas-iPhone asked"), "Host-3 asked", "a learned name is replaced wherever it appears")
  T.eq(R:text("server=/sharmafamily.net/192.168.1.1 dhcp.leases resolv.conf.auto adblock.sh 0.openwrt.pool.ntp.org"),
       "server=/domain-1.example/192.168.1.1 dhcp.leases resolv.conf.auto adblock.sh 0.openwrt.pool.ntp.org")
  T.eq(R:text("--token eyJhIjoiMTIzNDU2Nzg5MCIsInQiOiJhYmMifQ== run"), "--token <redacted> run")
  T.eq(R:text("id 3f9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f1a0b9c rest"), "id <redacted> rest")
  local tb = R:table({ hostname = "Rohans-MacBook-Pro", token = "abc", nested = { ip = "49.36.21.7" } })
  T.eq(tb.hostname, "Host-2"); T.eq(tb.token, "<redacted>"); T.eq(tb.nested.ip, "198.18.0.2")
  T.ok(R:stats().secrets >= 4, "secrets counted")
end)

------------------------------------------------------------------ whole reports in replay
local function report(fixture, env)
  local tmp = T.tmpdir()
  local r = { base = tmp .. "/base", run = tmp .. "/run" }
  os.execute("mkdir -p " .. r.base .. "/data " .. r.run)
  os.execute("cp -R " .. q(fixture) .. "/data/. " .. r.base .. "/data/ 2>/dev/null; cp -R " .. q(fixture) .. "/run/. " .. r.run .. "/ 2>/dev/null")
  local e = { "JIOSPIDOWN_REPLAY=" .. q(fixture), "JIOSPIDOWN_BASE=" .. r.base, "JIOSPIDOWN_RUN=" .. r.run, "TZ=IST-5:30" }
  for k, v in pairs(env or {}) do e[#e + 1] = k .. "=" .. q(v) end
  local out = T.sh("env " .. table.concat(e, " ") .. " lua " .. T.ROOT .. "/tests/harness/report.lua 2>" .. tmp .. "/err")
  local err = T.readf(tmp .. "/err") or ""
  os.execute("rm -rf " .. tmp)
  T.eq(err, "", "stderr")
  local doc = json.parse(out)
  T.ok(type(doc) == "table", "report is JSON: " .. out:sub(1, 200))
  return doc, G2.untemp(out, r)
end

-- every file of a fixture (path relative to it -> contents)
local function files(dir)
  local t = {}
  for rel in T.sh("cd " .. q(dir) .. " && find . -type f | sort"):gmatch("[^\n]+") do t[rel:sub(3)] = T.readf(dir .. "/" .. rel:sub(3)) or "" end
  return t
end

-- what must not appear: collected from the raw files with plain patterns, not with the redactor
local PRIV4 = function(a, b) return a == 10 or a == 127 or a == 0 or a >= 224 or (a == 172 and b >= 16 and b < 32) or (a == 192 and b == 168) or (a == 169 and b == 254) end
local RESOLVERS = { ["1.1.1.1"] = true, ["1.0.0.1"] = true, ["8.8.8.8"] = true, ["8.8.4.4"] = true, ["9.9.9.9"] = true }
local function sensitive(fx)
  local s = { mac = {}, ip4 = {}, name = {} }
  for rel, d in pairs(fx) do
    if not rel:match("^data/") and not rel:match("^run/") and rel ~= "clock" then
      for m in d:gmatch("%x%x:%x%x:%x%x:%x%x:%x%x:%x%x") do
        local l = m:lower()
        if l ~= "ff:ff:ff:ff:ff:ff" and l ~= "00:00:00:00:00:00" and not l:match("^33:33") and not l:match("^01:00:5e") then s.mac[l] = true end
      end
      for ip in d:gmatch("%f[%d]%d+%.%d+%.%d+%.%d+%f[^%d]") do
        local a, b = ip:match("^(%d+)%.(%d+)"); a, b = tonumber(a), tonumber(b)
        if a <= 255 and not PRIV4(a, b) and not RESOLVERS[ip] and not ip:match("^%d+%.%d+%.%d+%.0$") then s.ip4[ip] = true end
      end
      for v in d:gmatch('"ssid"%s*:%s*"([^"]+)"') do s.name[v] = "ssid" end
      for v in d:gmatch("\n%s*ssid ([^\n]+)") do s.name[v] = "ssid" end
      for v in d:gmatch('"hostname"%s*:%s*"([^"]+)"') do s.name[v] = "host" end
      if rel:match("leases$") then for v in d:gmatch("%d+ %S+ %S+ (%S+)") do s.name[v] = "host" end end
    end
  end
  for v in pairs(s.name) do
    -- defaults and words, and names already in the redactor's own token form
    if #v < 3 or v == "OpenWrt" or v == "*" or v:match("^Host%-%d+$") or v:match("^SSID%-%d+$") then s.name[v] = nil end
  end
  return s
end

local function noleak(doc, text, s, what)
  local low = text:lower()
  local n = 0
  for m in pairs(s.mac) do
    -- a redacted MAC keeps its prefix; only the whole address must be gone
    T.ok(not low:find(m, 1, true), what .. ": MAC " .. m .. " leaked"); n = n + 1
  end
  for ip in pairs(s.ip4) do T.ok(not text:find("%f[%d]" .. ip:gsub("%.", "%%.") .. "%f[^%d]"), what .. ": address " .. ip .. " leaked"); n = n + 1 end
  for v, k in pairs(s.name) do T.ok(not text:find(v, 1, true), what .. ": " .. k .. " '" .. v .. "' leaked"); n = n + 1 end
  T.ok(not text:find("fixture-not-a-token", 1, true), what .. ": sync token")
  T.eq(doc.redacted, true, what .. ": redacted")
  return n
end

local FIXTURES = { "generic-synthetic", "generic/jio-pppoe", "generic/jio-ap", "generic/container-25.12.6", "generic/container-24.10.4" }

T.test("report: every fixture, shape and nothing identifying left", function()
  local total = 0
  for _, name in ipairs(FIXTURES) do
    local dir = T.fixture(name)
    local doc, text = report(dir)
    T.eq(doc.jiospidown_report, 1, name)
    T.ok(type(doc.doctor) == "table" and type(doc.doctor.checks) == "table", name .. ": doctor report")
    local n = 0; for k, v in pairs(doc.inputs) do n = n + 1; T.ok(k:match("^cmd/") or k:match("^fs/"), name .. ": input key " .. k); T.eq(type(v), "string") end
    T.ok(n >= 5, name .. ": recorded inputs (" .. n .. ")")
    T.ok(not doc.inputs["fs/proc/net/nf_conntrack"] or select(2, doc.inputs["fs/proc/net/nf_conntrack"]:gsub("\n", "")) <= 20, name .. ": conntrack cut short")
    for k in pairs(doc.inputs) do T.ok(not k:find("turso", 1, true) and not k:find("/key", 1, true) and not k:find("dns.log", 1, true), name .. ": private file " .. k) end
    total = total + noleak(doc, text, sensitive(files(dir)), name)
  end
  T.ok(total > 50, "checked " .. total .. " values")
end)

-- a copy of the Jio fixture with values that look like a real home
local LEAKY = {
  { "02:00:5e:20:00:0", "a4:83:e7:5c:10:0" },   -- Apple prefix (globally administered): the prefix must survive
  { "02:00:5e:20:ff:0", "3c:28:6d:aa:bb:0" },   -- radios: Google prefix
  { "02:00:5e:", "f0:9f:c2:" },                 -- every other MAC: Ubiquiti prefix
  { "203.0.113.", "49.36.21." },                -- public WAN addresses (Jio's range)
  { "198.51.100.", "157.32.4." },
  { "2001:db8:", "2405:201:" },
  { "ExampleNet", "Sharma Home" },
  { "Laptop-1", "Rohans-MacBook-Pro" }, { "Phone-2", "Priyas-iPhone" }, { "Plug-3", "Kitchen-Plug-Tuya" },
  { "NAS-wired", "sharma-nas" }, { "Guest-5", "Uncle-Pixel" },
  { '"encryption": "sae-mixed"', '"encryption": "sae-mixed", "key": "hunter2-secret-wifi"' },
  { "dhcp.@dnsmasq[0].domain='lan'", "dhcp.@dnsmasq[0].domain='sharmafamily.net'\ndhcp.@host[0].name='grandpa-tablet'\ndhcp.@host[0].mac='a4:83:e7:77:66:55'" },
}
local function leaky()
  local d = T.tmpdir()
  os.execute("cp -R " .. q(T.fixture("generic/jio-pppoe")) .. "/. " .. q(d) .. "/")
  for rel, text in pairs(files(d)) do
    local t = text
    for _, r in ipairs(LEAKY) do
      local i, j = t:find(r[1], 1, true)
      while i do t = t:sub(1, i - 1) .. r[2] .. t:sub(j + 1); i, j = t:find(r[1], i + #r[2], true) end
    end
    if t ~= text then T.writef(d .. "/" .. rel, t) end
  end
  return d
end

T.test("report: a realistic home network leaks nothing, keeps structure", function()
  local d = leaky()
  local raw = files(d)
  local doc, text = report(d)
  local s = sensitive(raw)
  T.ok(next(s.mac) and next(s.ip4) and next(s.name), "the leaky fixture has values to hide")
  noleak(doc, text, s, "leaky")
  for _, v in ipairs({ "Sharma Home", "Rohans-MacBook-Pro", "Priyas-iPhone", "sharma-nas", "hunter2-secret-wifi", "sharmafamily.net",
                       "grandpa-tablet", "a4:83:e7:77:66:55", "49.36.21.", "2405:201:" }) do
    T.ok(not text:find(v, 1, true), "leaky: " .. v)
  end
  T.ok(text:find("a4:83:e7:00:00:", 1, true), "vendor prefix kept")
  T.ok(text:find("192.168.1.1", 1, true), "private LAN address kept")
  T.ok(text:find("SSID-1", 1, true) and text:find("Host-", 1, true), "names replaced by tokens")
  T.ok(doc.redaction.macs > 5 and doc.redaction.ssids >= 1 and doc.redaction.secrets >= 1, "counts")
  -- --no-redact keeps everything (the owner's own debugging)
  local raw_doc, raw_text = report(d, { JIOSPIDOWN_NO_REDACT = "1" })
  T.eq(raw_doc.redacted, false)
  T.ok(raw_text:find("Sharma Home", 1, true), "unredacted report has the SSID")
  os.execute("rm -rf " .. q(d))
end)

T.test("report: unpacks into a fixture that replays (dev/report-to-fixture.lua)", function()
  local doc, text = report(T.fixture("generic/jio-pppoe"))
  local tmp = T.tmpdir()
  T.writef(tmp .. "/r.json", text)
  local o = T.sh("lua " .. T.ROOT .. "/dev/report-to-fixture.lua " .. q(tmp .. "/r.json") .. " " .. q(tmp .. "/fx") .. " 2>&1")
  T.match(o, "wrote %d+ files")
  local again = report(tmp .. "/fx")
  T.eq(again.doctor.router.model, doc.doctor.router.model, "the replayed report sees the same router")
  T.eq(#again.doctor.checks, #doc.doctor.checks)
  for i, c in ipairs(doc.doctor.checks) do T.eq(again.doctor.checks[i].status, c.status, "check " .. c.id) end
  os.execute("rm -rf " .. q(tmp))
end)

------------------------------------------------------------------ the real CLI, live
T.test("jiospidown doctor --report on the live test image", function()
  local d = T.tmpdir()
  os.execute("cp -R " .. q(T.ROOT .. "/router/lib") .. " " .. q(d .. "/lib") .. " && mkdir -p " .. q(d .. "/run"))
  T.writef(d .. "/jiospidown.conf", "config jiospidown 'main'\n\toption profile 'generic'\n\toption run_dir '" .. d .. "/run'\n")
  local function cli(args, errf)
    return T.sh("cd " .. q(d) .. " && JIOSPIDOWN_BASE=" .. q(d) .. " lua " .. q(T.ROOT .. "/router/cli.lua") .. " " .. args .. " 2>" .. q(errf))
  end
  local out = cli("doctor --report", d .. "/err")
  local doc = json.parse(out)
  T.ok(type(doc) == "table", "JSON on stdout: " .. out:sub(1, 200) .. (T.readf(d .. "/err") or ""))
  T.eq(doc.jiospidown_report, 1); T.eq(doc.redacted, true)
  T.match(T.readf(d .. "/err") or "", "Router report")
  -- the container's own interface addresses never show
  local macs = T.sh("cat /sys/class/net/*/address 2>/dev/null")
  for m in macs:gmatch("%x%x:%x%x:%x%x:%x%x:%x%x:%x%x") do
    if m ~= "00:00:00:00:00:00" then T.ok(not out:lower():find(m, 1, true), "live MAC " .. m) end
  end
  local raw = cli("doctor --report --no-redact", d .. "/err2")
  T.eq(json.parse(raw).redacted, false)
  T.match(T.readf(d .. "/err2") or "", "Do not post it publicly")
  os.execute("rm -rf " .. q(d))
end)

T.test("report: a vendor profile's report_skip keeps its tools out of the report", function()
  local REP = require "jiospidown.report"
  local fake = {
    sh = function(c) return "output of " .. c .. "\n" end, run = function(c) return "output of " .. c .. "\n" end,
    readf = function() return nil end, exists = function() return false end, stat = function() return nil end, lstat = function() return nil end,
  }
  local rec = REP.record(fake, {})
  rec.skip({ "^ccctest%s", "/etc/config/wireless$" })
  fake.sh("ccctest show wifi"); fake.sh("iw dev"); fake.run("tailscale status"); fake.sh("cat /etc/config/wireless")
  rec.stop()
  local keys = {}
  for k in pairs(rec.inputs) do keys[#keys + 1] = k end
  T.same(keys, { "cmd/iw_dev" }, "only the hardware fact")
  rec.skip(nil); rec.skip({ 42 })   -- tolerated
end)
