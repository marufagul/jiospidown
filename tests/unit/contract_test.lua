-- The API contract (tests/contract/*.json) replayed against the real api.lua, run the way uhttpd
-- and httpd.lua run it (CGI environment, request body on stdin). dev/contract_test.py replays the
-- same examples against dev/mock.py, so the mock answers what the router answers.
-- JIOSPIDOWN_CONTRACT_DUMP=1 prints every reply (to record a new example).
local T = ...
local J = require "luci.jsonc"
local MATCH = dofile(T.ROOT .. "/tests/contract/match.lua")
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local KEY = "k3y"
local CODE = "7KQ2M9XD4WFPR3TZH8CNV6JEP2"   -- a setup code (setupcode.lua: 26 Crockford base32 characters)
local GOLDEN = T.ROOT .. "/dev/fixture.json"
local INVENTORY = T.ROOT .. "/tests/contract/router/inventory.json"
local DOCTOR = T.ROOT .. "/tests/contract/router/doctor.json"

-- a router as the examples' "given" describes it (tests/contract/README.md)
local function site(given)
  local tmp = T.tmpdir()
  local S = { tmp = tmp, base = tmp .. "/base", run = tmp .. "/run", data = tmp .. "/base/data" }
  os.execute("mkdir -p " .. S.data .. "/days " .. S.run .. "/cmd " .. S.run .. "/setup " .. S.run .. "/handoff")
  local conf = "config jiospidown 'main'\n\toption profile 'generic'\n\toption run_dir '" .. S.run .. "'\n\toption data_dir '" .. S.data .. "'\n"
  if given.setup == "new" then conf = conf .. "\nconfig setup 'setup'\n\toption state 'new'\n" end
  T.writef(S.base .. "/jiospidown.conf", conf)
  T.writef(S.data .. "/key", KEY .. "\n")
  if given.setup == "new" then T.writef(S.data .. "/setup-token", CODE .. "\n") end
  if not given.empty then
    T.writef(S.run .. "/state.json", T.readf(GOLDEN))
    T.writef(S.data .. "/days/2026-11-28.json", '{"day":"2026-11-28","dev":{},"rx":0,"tx":0,"dns":0}')
  end
  if given.detected then
    T.writef(S.run .. "/doctor.json", T.readf(DOCTOR))
    T.writef(S.run .. "/setup/inventory.json", T.readf(INVENTORY))
  end
  return S
end

local function cgi(S, given, req, cookie)
  local path, name = req.path or "/api/x", nil
  local script = path
  name = path:match("^/api/setup/([%w_]+)$") or path:match("^/api/remote/([%w_]+)$")
  if name then script = path:match("^(/api/%w+)/") end
  local method = req.method or "GET"
  local e = { "JIOSPIDOWN_BASE=" .. q(S.base), "REQUEST_METHOD=" .. method, "SCRIPT_NAME=" .. script,
              "QUERY_STRING=" .. q(req.query or ""), "REMOTE_ADDR=192.0.2.9" }
  if name then e[#e + 1] = "PATH_INFO=/" .. name end
  if given.queue then e[#e + 1] = "JIOSPIDOWN_API_SPOOL=1"; e[#e + 1] = "JIOSPIDOWN_API_WAIT=0" end
  local headers = req.headers or (method == "POST" and { ["Content-Type"] = "application/json" } or {})
  for k, v in pairs(headers) do
    local n = k:upper():gsub("%-", "_")
    if n ~= "CONTENT_TYPE" then n = "HTTP_" .. n end
    e[#e + 1] = n .. "=" .. q(v)
  end
  if cookie then e[#e + 1] = "HTTP_COOKIE=" .. q(cookie) end
  local body = req.body == nil and "" or (type(req.body) == "string" and req.body or J.stringify(req.body))
  body = body:gsub("<key>", KEY):gsub("<code>", CODE)
  e[#e + 1] = "CONTENT_LENGTH=" .. #body
  T.writef(S.tmp .. "/body", body)
  local out = T.sh("env -i PATH=$PATH " .. table.concat(e, " ") .. " lua " .. q(T.ROOT .. "/router/api.lua") .. " < " .. q(S.tmp .. "/body") .. " 2>&1")
  local head, rest = out:match("^(.-)\r\n\r\n(.*)$")
  local r = { raw = out, status = tonumber((head or ""):match("^Status: (%d+)")), cookies = {}, body = rest }
  for c in (head or ""):gmatch("Set%-Cookie: ([^\r\n]+)") do r.cookies[#r.cookies + 1] = c end
  return r
end

-- "auth": "key" (the dashboard cookie) or "setup" (a setup session, claimed with the setup code)
local function cookie_for(S, given, auth)
  if auth == "key" then return "jiospidown_key=" .. KEY end
  if auth == "setup" then
    local r = cgi(S, given, { method = "POST", path = "/api/setup/claim", body = { token = CODE } })
    local sid = (r.cookies[1] or ""):match("^jiospidown_setup=(%x+)")
    assert(sid, "claim failed: " .. tostring(r.raw))
    return "jiospidown_setup=" .. sid
  end
end

local function check(ex)
  local given = ex.given or {}
  local S = site(given)
  local r = cgi(S, given, ex.request, cookie_for(S, given, ex.request.auth))
  if os.getenv("JIOSPIDOWN_CONTRACT_DUMP") then io.write("  ", ex.name, "\n    ", r.raw:gsub("\r", ""):gsub("\n", "\n    "):sub(1, 600), "\n") end
  os.execute("rm -rf " .. q(S.tmp))
  T.eq(r.status, ex.reply.status, "status (" .. tostring(r.raw):sub(1, 300) .. ")")
  if ex.reply.body ~= nil then
    local ok, got = pcall(J.parse, r.body or "")
    T.ok(ok and got ~= nil, "a JSON reply: " .. tostring(r.body):sub(1, 200))
    local why = MATCH.match(got, ex.reply.body)
    T.ok(not why, why)
  end
  for i, c in ipairs(ex.reply.cookies or {}) do
    local pat = "^" .. c:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"):gsub("<value>", "[^;]*") .. "$"
    T.match(r.cookies[i], pat, "Set-Cookie " .. i)
  end
  T.eq(#r.cookies, #(ex.reply.cookies or {}), "Set-Cookie count")
end

for f in T.sh("ls " .. q(T.ROOT .. "/tests/contract") .. "/*.json"):gmatch("[^\n]+") do
  local doc = J.parse(T.readf(f))
  local file = f:match("([^/]+)%.json$")
  for _, ex in ipairs(doc.examples) do
    if ex.adapters == nil or ex.adapters.router ~= false then
      T.test("contract " .. file .. ": " .. ex.name, function() check(ex) end)
    end
  end
end
