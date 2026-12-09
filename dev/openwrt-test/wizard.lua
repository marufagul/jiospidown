-- wizard.lua <base url> <setup code> <password>  (base url: http://<address>:<port>): drive the setup wizard's API the way www/setup.js
-- does (claim, detect, interfaces, netdevs, storage, estimate, plan, apply, firstdata) against an
-- installed jiospidown, with curl and a cookie jar. Used by smoke-package.sh and smoke-tarball.sh.
-- Prints one line per call; exits 1 at the first answer that is not what setup.js expects: the
-- answers the contract records (tests/contract/setup.json, matched with tests/contract/match.lua),
-- here from an installed jiospidown.
-- Nothing optional is chosen (no downloads, installs or DNS restart). The container has no
-- LAN, so the draft names a wan and a lan interface itself.
local jsonc = require "luci.jsonc"
local URL, CODE, PW = arg[1], arg[2], arg[3]
local D = "/tmp/wizard." .. tostring(os.time())
os.execute("mkdir -p " .. D)
local function readf(p) local f = io.open(p); if not f then return nil end; local s = f:read("*a"); f:close(); return s end
local function writef(p, s) local f = io.open(p, "w"); f:write(s); f:close() end
local function call(method, name, body, q)
  local cmd = "curl -s -c " .. D .. "/jar -b " .. D .. "/jar -D " .. D .. "/h -o " .. D .. "/b -w '%{http_code}' "
  if method == "POST" then
    writef(D .. "/in", jsonc.stringify(body or {}))
    cmd = cmd .. "-X POST -H 'Content-Type: application/json' --data-binary @" .. D .. "/in "
  end
  local p = io.popen(cmd .. "'" .. URL .. "/api/setup/" .. name .. (q or "") .. "'")
  local st = tonumber(p:read("*a")); p:close()
  return st, jsonc.parse(readf(D .. "/b") or "") or {}, readf(D .. "/h") or ""
end
local function fail(...) print("  FAIL  wizard: " .. table.concat({ ... }, "")); os.exit(1) end
local function say(...) print("        wizard: " .. table.concat({ ... }, "")) end
local function sleep(s) os.execute("sleep " .. s) end
-- expect(example name, status, body): the reply the contract example of that name records
local REPO = (arg[0]:match("^(.*)/dev/openwrt%-test/[^/]+$") or ".")
local MATCH = dofile(REPO .. "/tests/contract/match.lua")
local EX = {}
for _, e in ipairs(jsonc.parse(readf(REPO .. "/tests/contract/setup.json")).examples) do EX[e.name] = e.reply end
local function expect(name, st, j)
  local want = assert(EX[name], "no contract example: " .. name)
  local why = st ~= want.status and ("status " .. tostring(st)) or MATCH.match(j, want.body)
  if why then fail(name, ": ", why, " ", jsonc.stringify(j):sub(1, 300)) end
end

local st, j, h = call("GET", "status")
expect("status before setup: no session yet, a setup code exists", st, j)
say("status: state new, version ", tostring(j.version))
st, j = call("POST", "claim", { token = "0000000000000000000000000" .. "Z" })
expect("claim with a wrong code: four tries left", st, j)
st, j = call("GET", "detect")
expect("detect without a session", st, j)
st, j, h = call("POST", "claim", { token = CODE })
expect("claim with the code sets an HttpOnly session cookie", st, j)
if not h:lower():find("set%-cookie: jiospidown_setup=%x+; path=/; httponly; samesite=strict") then fail("claim: ", tostring(st), " ", h) end
say("claim: 200, HttpOnly session cookie")
st, j = call("GET", "detect", nil, "?refresh=1")
local t0 = os.time()
while st == 200 and j.running do sleep(1); st, j = call("GET", "detect"); if os.time() - t0 > 60 then fail("detect still running after 60 s") end end
expect("detect: what the collector found, with a proposal", st, j)
if j.total ~= #j.checks then fail("detect: ", j.total, " checks announced, ", #j.checks, " sent") end
say("detect: ", #j.checks, " checks in ", os.time() - t0, " s; router ", tostring(j.router.firmware), ", ", tostring(j.router.pkg), ", online ", tostring(j.router.online))
for _, c in ipairs(j.checks) do if c.install then say("  offer ", c.install.pkg, ": allowed ", tostring(c.install.allowed), ", ", tostring(c.install.download_kb), " KB download, ", tostring(c.install.installed_kb), " KB on flash", c.install.why and (" (" .. c.install.why .. ")") or "") end end
local draft = j.proposal
local st2, i = call("GET", "interfaces")
expect("interfaces", st2, i)
local st3, nd = call("GET", "netdevs")
expect("netdevs: the network devices with rates", st3, nd)
if #nd.devs == 0 then fail("netdevs: none") end
say("interfaces: ", #i.wan, " wan, ", #i.lan, " lan, ", #i.wifi, " wifi; netdevs: ", #nd.devs)
local st4, sto = call("GET", "storage")
expect("storage: the places history can go", st4, sto)
local dir
for _, c in ipairs(sto.candidates) do if c.offered and c.persistent then dir = c.path; break end end
if not dir then fail("no persistent storage offered: ", jsonc.stringify(sto)) end
say("storage: ", #sto.candidates, " candidates; using ", dir)
draft.storage.data_dir = dir
draft.server.password = PW
-- the container has no "lan" address: keep the address the smoke test listens on
draft.server.listen = { (URL:match("^https?://%[?([^%]/]+)%]?:%d+") or "127.0.0.1") }
draft.server.port = tonumber(URL:match(":(%d+)$")) or 9080
draft.features = { dns = false, per_device_domains = false, adblock = false, geo_map = false, mdns = false, insights = false, blackbox = false, block_devices = false, capture = false }
local has = {}
for _, x in ipairs(draft.interfaces) do has[x.role] = true end
if not has.wan then table.insert(draft.interfaces, { name = "wan", kind = "logical", role = "wan", primary = true, origin = "manual" }) end
if not has.lan then table.insert(draft.interfaces, { name = "lan", kind = "logical", role = "lan", origin = "manual" }) end
local st5, est = call("POST", "estimate", draft)
if st5 ~= 200 or type(est.candidates) ~= "table" then fail("estimate: ", tostring(st5)) end
local st6, plan = call("POST", "plan", draft)
if st6 ~= 200 or plan.valid ~= true then fail("plan: ", tostring(st6), " ", jsonc.stringify(plan.errors or plan)) end
local ids = {}; for _, a in ipairs(plan.actions) do ids[#ids + 1] = a.id end
say("plan: valid; ", table.concat(ids, ", "))
local st7, ap = call("POST", "apply", { draft = draft, consents = {}, schedule = { dns_restart = "now" } })
if st7 ~= 200 or not ap.job then fail("apply: ", tostring(st7), " ", jsonc.stringify(ap)) end
t0 = os.time()
local r
repeat
  sleep(1)
  st, r, h = call("GET", "apply", nil, "?job=" .. ap.job)
  if os.time() - t0 > 90 then fail("apply not done after 90 s: ", jsonc.stringify(r)) end
until st ~= 200 or r.done
for _, s in ipairs(r.steps or {}) do say("  ", s.status, "  ", s.text, s.detail and (": " .. tostring(s.detail)) or "") end
if st ~= 200 or r.ok ~= true then fail("apply: ", tostring(st), " ", jsonc.stringify(r)) end
if not h:lower():find("set%-cookie: jiospidown_key=[^;]+; path=/; max%-age=31536000; httponly; samesite=strict") then fail("no dashboard cookie: ", h) end
say("apply: ok in ", os.time() - t0, " s; dashboard cookie set")
st, j = call("GET", "status")
if st ~= 200 or j.state ~= "complete" or j.session ~= true then fail("status after apply: ", jsonc.stringify(j)) end
st, j = call("GET", "firstdata")
if st ~= 200 or not j.storage or j.storage.ok ~= true then fail("firstdata: ", tostring(st), " ", jsonc.stringify(j)) end
say("firstdata: storage ", tostring(j.storage.value), "; devices ", tostring(j.devices.value))
print("  ok    setup wizard API: claim, detect, plan, apply, firstdata")
os.execute("rm -rf " .. D)
