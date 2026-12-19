-- api.lua as httpd.lua runs it: config from jiospidown.conf / run_dir/config.json, the key
-- cookie under the new name, and the old nd_key cookie accepted once and replaced (rename-shim).
local T = ...

local function api(env, state, files)
  local tmp = T.tmpdir()
  local base, run = tmp .. "/base", tmp .. "/run"
  os.execute("mkdir -p " .. base .. "/data " .. run)
  T.writef(base .. "/jiospidown.conf", "config jiospidown 'main'\n\toption profile 'generic'\n\toption run_dir '" .. run .. "'\n")
  T.writef(base .. "/data/key", "k3y\n")
  T.writef(run .. "/state.json", state or '{"v":1,"devices":[]}')
  for k, v in pairs(files or {}) do T.writef(run .. "/" .. k, v) end
  local e = { "JIOSPIDOWN_BASE=" .. base, "REQUEST_METHOD=GET" }
  for k, v in pairs(env) do e[#e + 1] = k .. "='" .. v .. "'" end
  local out = T.sh("env -i PATH=$PATH " .. table.concat(e, " ") .. " lua " .. T.ROOT .. "/router/api.lua 2>&1")
  local viewer = T.readf(run .. "/viewer") ~= nil
  local want = T.readf(run .. "/channels.want") ~= nil
  os.execute("rm -rf " .. tmp)
  return out, viewer, want
end

T.test("api: jiospidown_key cookie opens the state", function()
  local out, viewer = api({ QUERY_STRING = "op=state", HTTP_COOKIE = "jiospidown_key=k3y" })
  T.match(out, "^Status: 200 OK")
  T.match(out, '{"v":1,"devices":%[%]}$')
  T.ok(not out:find("Set-Cookie", 1, true), "no cookie change")
  T.ok(viewer, "viewer file touched in the run dir from jiospidown.conf")
end)

T.test("api: wrong or missing key is refused", function()
  T.match(api({ QUERY_STRING = "op=state", HTTP_COOKIE = "jiospidown_key=nope" }), "^Status: 401")
  T.match(api({ QUERY_STRING = "op=state" }), "^Status: 401")
  T.match(api({ QUERY_STRING = "op=state", HTTP_COOKIE = "xnd_key=k3y" }), "^Status: 401")
end)

local V2 = T.ROOT .. "/dev/fixture.json"

T.test("api: op=state serves v2 with you = { ip }", function()
  local v2 = T.readf(V2)
  local out = api({ QUERY_STRING = "op=state", HTTP_COOKIE = "jiospidown_key=k3y", REMOTE_ADDR = "192.0.2.9" }, v2)
  T.match(out, "^Status: 200 OK")
  local body = out:match("\r\n\r\n(.*)$")
  T.eq(body, '{"you":{"ip":"192.0.2.9"},' .. v2:sub(2))
end)

T.test("api: op=channels serves channels.json and asks the collector to keep it fresh", function()
  local doc = '{"v":1,"t":1,"radios":[],"radar_week":[]}'
  local out, viewer, want = api({ QUERY_STRING = "op=channels", HTTP_COOKIE = "jiospidown_key=k3y" }, nil, { ["channels.json"] = doc })
  T.match(out, "^Status: 200 OK")
  T.ok(out:find(doc, 1, true), "the collector's document as it is")
  T.ok(viewer and want, "viewer and channels.want touched")
  T.match(api({ QUERY_STRING = "op=channels" }), "^Status: 401")
end)

T.test("api: op=doctor serves doctor.json, 404 before the first run", function()
  T.match(api({ QUERY_STRING = "op=doctor", HTTP_COOKIE = "jiospidown_key=k3y" }), "^Status: 404")
  local out = api({ QUERY_STRING = "op=doctor", HTTP_COOKIE = "jiospidown_key=k3y" }, nil, { ["doctor.json"] = '{"v":1,"checks":[]}' })
  T.match(out, '^Status: 200 OK.*{"v":1,"checks":%[%]}$')
end)

-- op=features (Settings switch for per-device site lists): authenticated POST, a boolean,
-- written to the jiospidown config (here jiospidown.conf: the test image has no /etc/config/jiospidown),
-- and the collector told to reload.
local function features(body, opts)
  opts = opts or {}
  local tmp = T.tmpdir()
  local base, run = tmp .. "/base", tmp .. "/run"
  os.execute("mkdir -p " .. base .. "/data " .. run)
  local conf = "config jiospidown 'main'\n\toption profile 'generic'\n\toption run_dir '" .. run .. "'\n"
  T.writef(base .. "/jiospidown.conf", conf .. (opts.extra or ""))
  T.writef(base .. "/data/key", "k3y\n")
  local e = { "JIOSPIDOWN_BASE=" .. base, "REQUEST_METHOD=" .. (opts.method or "POST"), "QUERY_STRING=op=features",
              "HTTP_COOKIE=jiospidown_key=" .. (opts.key or "k3y"), "CONTENT_LENGTH=" .. #body }
  if not opts.noheader then e[#e + 1] = "HTTP_X_JIOSPIDOWN=1" end
  T.writef(tmp .. "/body", body)
  local out = T.sh("env -i PATH=$PATH " .. table.concat(e, " ") .. " lua " .. T.ROOT .. "/router/api.lua < " .. tmp .. "/body 2>&1")
  local res = { out = out, conf = T.readf(base .. "/jiospidown.conf"), reload = T.readf(run .. "/reload") ~= nil }
  local CONFIG = require "jiospidown.config"
  res.read = CONFIG.read_features(base).per_device_domains
  os.execute("rm -rf " .. tmp)
  return res
end

T.test("api: op=features stores per_device_domains and asks the collector to reload", function()
  local r = features('{"per_device_domains":true}')
  T.match(r.out, "^Status: 200 OK")
  T.match(r.out, '"per_device_domains":true')
  T.eq(r.read, true); T.eq(r.reload, true)
  T.match(r.conf, "^config jiospidown 'main'\n\toption profile 'generic'\n")   -- the rest of the file is kept
  T.match(r.conf, "\nconfig features 'features'\n\toption per_device_domains '1'\n$")
  -- switching it off rewrites the same option, wherever the section is
  r = features('{"per_device_domains":false}', { extra = "\nconfig features 'features'\n\toption per_device_domains '1'\n\nconfig network 'n'\n\toption isp_name 'X'\n" })
  T.match(r.out, "^Status: 200 OK")
  T.eq(r.read, false)
  local _, n = r.conf:gsub("per_device_domains", "")
  T.eq(n, 1, "one option, replaced in place")
  T.match(r.conf, "config features 'features'\n\toption per_device_domains '0'\n\nconfig network 'n'\n\toption isp_name 'X'\n")
end)

T.test("api: op=features validates and needs the key and POST", function()
  local function refused(body, opts, status, why)
    local r = features(body, opts)
    T.match(r.out, "^Status: " .. status)
    if why then T.match(r.out, why) end
    T.eq(r.reload, false, "no reload on " .. body)
    T.ok(not r.conf:find("features", 1, true), "config untouched on " .. body)
  end
  refused('{"per_device_domains":"yes"}', nil, "400", "must be a boolean")
  refused('{"per_device_domains":1}', nil, "400", "must be a boolean")
  refused('{"sites":true}', nil, "400", "unknown feature")
  refused('{}', nil, "400", "no feature")
  refused('{"per_device_domains":true}', { key = "nope" }, "401")
  refused('{"per_device_domains":true}', { method = "GET" }, "405")
end)

------------------------------------------------------------------ sign-in (plan 10)
-- POST op=<op> with a JSON body; files = { [path under run] = { data, age_s } }
local function post(op, body, opts)
  opts = opts or {}
  local tmp = T.tmpdir()
  local base, run = tmp .. "/base", tmp .. "/run"
  os.execute("mkdir -p " .. base .. "/data " .. run .. "/handoff")
  T.writef(base .. "/jiospidown.conf", "config jiospidown 'main'\n\toption profile 'generic'\n\toption run_dir '" .. run .. "'\n")
  if opts.key ~= false then T.writef(base .. "/data/key", "k3y\n") end
  for k, v in pairs(opts.files or {}) do
    T.writef(run .. "/" .. k, v[1])
    if v[2] then os.execute("touch -d @" .. (os.time() - v[2]) .. " " .. run .. "/" .. k) end
  end
  local e = { "JIOSPIDOWN_BASE=" .. base, "REQUEST_METHOD=" .. (opts.method or "POST"), "QUERY_STRING=op=" .. op, "CONTENT_LENGTH=" .. #body }
  if not opts.noheader then e[#e + 1] = "HTTP_X_JIOSPIDOWN=1" end
  if opts.cookie then e[#e + 1] = "HTTP_COOKIE='" .. opts.cookie .. "'" end
  if opts.proto then e[#e + 1] = "HTTP_X_FORWARDED_PROTO=" .. opts.proto end
  if opts.ctype then e[#e + 1] = "CONTENT_TYPE='" .. opts.ctype .. "'" end
  if opts.origin then e[#e + 1] = "HTTP_ORIGIN='" .. opts.origin .. "'" end
  T.writef(tmp .. "/body", body)
  local t0 = os.time()
  local out = T.sh("env -i PATH=$PATH " .. table.concat(e, " ") .. " lua " .. T.ROOT .. "/router/api.lua < " .. tmp .. "/body 2>&1")
  local left = T.sh("ls " .. run .. "/handoff")
  os.execute("rm -rf " .. tmp)
  return out, os.time() - t0, left
end
local HC = "Set%-Cookie: jiospidown_key=k3y; Path=/; Max%-Age=31536000; HttpOnly; SameSite=Strict\r\n"

T.test("api: login sets an HttpOnly, SameSite=Strict cookie; a wrong key waits and fails", function()
  local out = post("login", '{"key":"k3y"}')
  T.match(out, "^Status: 200 OK"); T.match(out, HC)
  T.match(post("login", '{"key":" k3y\\n"}'), HC, "surrounding space ignored")
  T.match(post("login", '{"key":"k3y"}', { proto = "https" }), "SameSite=Strict; Secure\r\n", "Secure behind an HTTPS tunnel")
  T.match(post("login", '{"key":"k3y"}', { origin = "https://dash.example.com" }), "SameSite=Strict; Secure\r\n", "Secure when the page is https (uhttpd passes Origin)")
  T.match(post("login", '{"key":"k3y"}', { origin = "http://192.168.1.1:9080" }), HC, "not Secure on plain http")
  local bad, took = post("login", '{"key":"k3x"}')
  T.match(bad, "^Status: 401"); T.ok(not bad:find("Set-Cookie", 1, true), "no cookie"); T.ok(took >= 1, "delay after a failure")
  T.match(post("login", '{"key":"k3"}'), "^Status: 401", "a prefix is not the key")
  T.match(post("login", '{"key":""}'), "^Status: 401")
  T.match(post("login", '{"key":"k3y"}', { key = false }), "^Status: 503", "no key file yet")
  T.match(post("login", '{"key":"k3y"}', { method = "GET" }), "^Status: 405")
end)

T.test("api: every POST needs X-Jiospidown: 1 or a JSON content type (both force a CORS preflight)", function()
  local out = post("login", '{"key":"k3y"}', { noheader = true })
  T.match(out, "^Status: 403"); T.ok(not out:find("Set-Cookie", 1, true))
  T.match(features('{"per_device_domains":true}', { noheader = true }).out, "^Status: 403")
  T.match(post("rename", '{"mac":"02:00:5e:00:00:01","name":"x"}', { noheader = true, cookie = "jiospidown_key=k3y" }), "^Status: 403")
  -- what a cross-site form can send: no preflight, so refused
  for _, ct in ipairs({ "text/plain", "application/x-www-form-urlencoded", "multipart/form-data; boundary=x" }) do
    T.match(post("login", '{"key":"k3y"}', { noheader = true, ctype = ct }), "^Status: 403", ct)
  end
  -- uhttpd drops X-Jiospidown from the CGI environment; the page's JSON content type carries the check there
  T.match(post("login", '{"key":"k3y"}', { noheader = true, ctype = "application/json" }), "^Status: 200 OK")
  T.match(post("login", '{"key":"k3y"}', { noheader = true, ctype = "Application/JSON; charset=utf-8" }), "^Status: 200 OK")
end)

T.test("api: logout clears the cookie", function()
  local out = post("logout", "{}", { cookie = "jiospidown_key=k3y" })
  T.match(out, "^Status: 200 OK")
  T.match(out, "Set%-Cookie: jiospidown_key=; Path=/; Max%-Age=0; HttpOnly; SameSite=Strict\r\n")
end)

T.test("api: a LuCI handoff code signs in once, within 60 s", function()
  local code = string.rep("ab", 16)
  local out, _, left = post("login", '{"handoff":"' .. code .. '"}', { files = { ["handoff/" .. code] = { "" } } })
  T.match(out, "^Status: 200 OK"); T.match(out, HC)
  T.eq(left, "", "used up")
  out, _, left = post("login", '{"handoff":"' .. code .. '"}', { files = { ["handoff/" .. code] = { "", 120 } } })
  T.match(out, "^Status: 401", "expired"); T.eq(left, "", "an expired code is removed too")
  T.match(post("login", '{"handoff":"' .. code .. '"}'), "^Status: 401", "unknown code")
  T.match(post("login", '{"handoff":"../../data/key"}'), "^Status: 401", "not a code")
end)

T.test("api: a wrong cookie waits before 401", function()
  local t0 = os.time()
  T.match(api({ QUERY_STRING = "op=state", HTTP_COOKIE = "jiospidown_key=guess" }), "^Status: 401")
  T.ok(os.time() - t0 >= 1, "delay")
end)

------------------------------------------------------------------ write actions, both paths
-- As root (tarball installs) api.lua runs an action itself; unprivileged (package install,
-- forced here with JIOSPIDOWN_API_SPOOL=1) it only queues it for the collector (spool.lua) and
-- reads the outcome back. JIOSPIDOWN_API_WAIT=0: answer 202 at once instead of waiting.
local spool = require "jiospidown.spool"
local function site()
  local tmp = T.tmpdir()
  local base, run = tmp .. "/base", tmp .. "/run"
  os.execute("mkdir -p " .. base .. "/data " .. run .. "/cmd")
  T.writef(base .. "/jiospidown.conf", "config jiospidown 'main'\n\toption profile 'generic'\n\toption run_dir '" .. run .. "'\n\toption data_dir '" .. base .. "/data'\n")
  T.writef(base .. "/data/key", "k3y\n")
  local S = { tmp = tmp, base = base, run = run, data = base .. "/data" }
  function S.call(op, body, env)
    local e = { "JIOSPIDOWN_BASE=" .. base, "REQUEST_METHOD=" .. (body and "POST" or "GET"), "QUERY_STRING='op=" .. op .. "'",
                "HTTP_COOKIE=jiospidown_key=k3y", "CONTENT_TYPE=application/json", "CONTENT_LENGTH=" .. #(body or "") }
    for k, v in pairs(env or {}) do e[#e + 1] = k .. "=" .. v end
    T.writef(tmp .. "/body", body or "")
    local out = T.sh("env -i PATH=$PATH " .. table.concat(e, " ") .. " lua " .. T.ROOT .. "/router/api.lua < " .. tmp .. "/body 2>&1")
    return out, out:match("^Status: (%d+)"), out:match("\r\n\r\n(.*)$")
  end
  function S.spooled(op, body) return S.call(op, body, { JIOSPIDOWN_API_SPOOL = 1, JIOSPIDOWN_API_WAIT = 0 }) end
  function S.pending() return #T.sh("ls " .. run .. "/cmd"):gsub("%s+$", "") > 0 and select(2, T.sh("ls " .. run .. "/cmd"):gsub("%S+", "")) or 0 end
  function S.collector()   -- what jiospidownd does each cycle
    local cfg = require("jiospidown.config").load({ base = base })
    return spool.process(run, require("jiospidown.commands").handlers({ cfg = cfg, base = base, data = S.data, run = run,
      report = function() return {} end, probes = function() return {} end }))
  end
  return S
end

T.test("api: write actions as root run in the request (tarball path)", function()
  local S = site()
  local _, st, body = S.call("rename", '{"mac":"02:00:5E:00:00:01","name":"TV <x>"}')
  T.eq(st, "200"); T.same(require("jiospidown.sys").json.parse(body), { ok = true, name = "TV x" })
  T.same(require("jiospidown.sys").loadjson(S.data .. "/names.json"), { ["02:00:5e:00:00:01"] = "TV x" })
  T.eq(S.pending(), 0, "nothing queued")
  _, st, body = S.call("wifi_save", '{"room":"Hall","only":true,"band":"5","sig":-50}')
  T.eq(st, "200"); T.match(body, '"n":"Hall"')
  _, st, body = S.call("wifi_rename", '{"room":"Hall","name":"Lounge"}')
  T.eq(st, "200"); T.match(body, '"n":"Lounge"')
  _, st, body = S.call("features", '{"per_device_domains":true}')
  T.eq(st, "200"); T.match(body, '"per_device_domains":true')
  _, st, body = S.call("block", '{"mac":"02:00:5e:00:00; reboot"}')
  T.eq(st, "400"); T.match(body, '"mac"')
  os.execute("rm -rf " .. S.tmp)
end)

T.test("api: unprivileged, write actions go through the spool; op=result answers as the direct path", function()
  local S = site()
  local J = require("jiospidown.sys").json
  local _, st, body = S.spooled("rename", '{"mac":"02:00:5E:00:00:01","name":"TV","shell":"reboot"}')
  T.eq(st, "202"); local id = J.parse(body).queued; T.match(id, "^[%w%-]+$")
  T.eq(require("jiospidown.sys").readf(S.data .. "/names.json"), nil, "the web server wrote nothing itself")
  local req = J.parse(T.readf(S.run .. "/cmd/" .. id .. ".json"))
  T.same(req.args, { mac = "02:00:5e:00:00:01", name = "TV" }, "only validated arguments are queued")
  _, st = S.spooled("result&id=" .. id); T.eq(st, "202", "still pending")
  T.eq(S.collector(), 1)
  _, st, body = S.spooled("result&id=" .. id)
  T.eq(st, "200"); T.same(J.parse(body), { ok = true, name = "TV" })
  T.same(require("jiospidown.sys").loadjson(S.data .. "/names.json"), { ["02:00:5e:00:00:01"] = "TV" })
  -- every dashboard write: queued (202), none acted on by the web server
  local ids = {}
  for _, c in ipairs({ { "block", '{"mac":"02:00:5e:00:00:02"}' }, { "unblock", '{"mac":"02:00:5e:00:00:02"}' },
                       { "capture", '{"mac":"02:00:5e:00:00:02","ip":"192.168.1.20"}' }, { "adblock", '{"on":true}' },
                       { "adblock_update", '{}' }, { "adblock_allow", '{"domain":"ads.example"}' },
                       { "wifi_save", '{"room":"Hall","only":true}' }, { "wifi_del", '{"room":"Hall"}' },
                       { "features", '{"per_device_domains":true}' }, { "chan_set", '{"band":"5","restore":true}' },
                       { "sync_apply", '{"sink":{"id":"m","type":"metrics"}}' }, { "sync_remove", '{"id":"m"}' },
                       { "sync_test", '{"sink":{"type":"webhook","url":"https://h.example/x"}}' } }) do
    _, st, body = S.spooled(c[1], c[2])
    T.eq(st, "202", c[1]); T.match(body, '^{"queued":"', c[1])
    ids[c[1]] = J.parse(body).queued
  end
  _, st = S.spooled("history&from=2026-01-01"); T.eq(st, "202", "history read-back through the collector (it reads the token)")
  T.eq(require("jiospidown.sys").readf(S.data .. "/blocked.json"), nil); T.ok(not T.readf(S.data .. "/wifi.json"))
  T.ok(not T.readf(S.base .. "/jiospidown.conf"):find("features", 1, true), "config untouched by the web server")
  T.eq(S.collector(), 14)
  T.ok(T.readf(S.base .. "/jiospidown.conf"):find("per_device_domains '1'", 1, true), "the collector saved the switch")
  for op, i in pairs(ids) do
    local _, s2, b2 = S.spooled("result&id=" .. i)
    T.ok(s2 ~= "202" and not b2:find("unsupported", 1, true), op .. " ran: " .. tostring(s2) .. " " .. tostring(b2))
  end
  local _, s3, b3 = S.spooled("result&id=" .. ids.sync_apply)
  T.eq(s3, "200"); T.match(b3, '"ok":true', "the metrics destination was saved (and removed after)")
  T.match(b3, '"token":"%x+"', "its generated token comes back once")
  T.eq(select(2, S.spooled("result&id=" .. ids.sync_remove)), "200")
  T.eq(select(2, S.spooled("result&id=" .. ids.capture)), "400", "capture refused: no LAN in this test config")
  os.execute("rm -rf " .. S.tmp)
end)

T.test("api: unprivileged, bad arguments are refused before anything is queued", function()
  local S = site()
  for _, c in ipairs({ { "block", '{"mac":"02:00:5e:00:00:02; reboot"}', "mac" }, { "capture", '{"mac":"02:00:5e:00:00:02","ip":"1.2.3.4 -w /etc/passwd"}', "ip" },
                       { "adblock", '{"on":"yes"}', "bool" }, { "adblock_allow", '{"domain":"$(reboot)"}', "domain" },
                       { "wifi_save", '{"room":""}', "room" }, { "features", '{"debug":true}', "unknown feature" },
                       { "sync_apply", '{"sink":{"id":"x","type":"webhook","url":"https://a.example/`id`"}}', "url" },
                       { "sync_apply", '{"sink":{"id":"x"},"token":"a b"}', "token" }, { "sync_remove", '{"id":"x;y"}', "id" },
                       { "chan_set", '{"band":"5; reboot"}', "band" }, { "chan_set", '{"band":"5","ch":"36; reboot"}', "number" } }) do
    local _, st, body = S.spooled(c[1], c[2])
    T.eq(st, "400", c[1]); T.match(body, c[3], c[1])
  end
  local _, st = S.spooled("history&from=yesterday"); T.eq(st, "400")
  _, st = S.spooled("result&id=../../etc/passwd"); T.eq(st, "400")
  _, st = S.spooled("shell", '{"cmd":"reboot"}'); T.eq(st, "400")
  T.eq(S.pending(), 0, "nothing queued")
  os.execute("rm -rf " .. S.tmp)
end)

------------------------------------------------------------------ in process (edge.lua): req -> res
-- api.lua loaded as httpd.lua loads it: a handler from request tables to response tables
local EDGE = require "jiospidown.edge"
local function inproc(base)
  local handle = assert(loadfile(T.ROOT .. "/router/api.lua"))("module", { base = base, spool = true, wait = 0 })
  return function(env, body)
    local e = { REQUEST_METHOD = body and "POST" or "GET", CONTENT_TYPE = "application/json", CONTENT_LENGTH = body and tostring(#body) or nil }
    for k, v in pairs(env) do e[k] = v end
    local res = handle(EDGE.request(function(k) return e[k] end, function(n) return body:sub(1, n) end))
    local j = res.json
    if type(j) == "string" then local ok, v = pcall(require("jiospidown.sys").json.parse, j); j = ok and v or j end
    return res.status, j, res
  end
end

T.test("edge: one body limit for every route; a long token is read, a body over the limit is 413", function()
  local S = site()
  local call = inproc(S.base)
  -- a 4090-character token (the spool takes up to 4096): the body is over 4 KB and still read
  local body = '{"sink":{"id":"t","type":"webhook","url":"https://h.example/x"},"token":"' .. string.rep("t", 4090) .. '"}'
  T.ok(#body > 4096)
  local st, j = call({ QUERY_STRING = "op=sync_apply", HTTP_COOKIE = "jiospidown_key=k3y" }, body)
  T.eq(st, "202 Accepted", "queued with its token"); T.ok(j.queued)
  local big = '{"pad":"' .. string.rep("x", EDGE.MAX_BODY) .. '"}'
  for _, env in ipairs({ { QUERY_STRING = "op=rename", HTTP_COOKIE = "jiospidown_key=k3y" }, { SCRIPT_NAME = "/api/setup", PATH_INFO = "/apply" },
                         { SCRIPT_NAME = "/api/remote", PATH_INFO = "/apply", HTTP_COOKIE = "jiospidown_key=k3y" } }) do
    st, j = call(env, big)
    T.eq(st, "413 Payload Too Large", env.SCRIPT_NAME or "x"); T.same(j, { error = "too large" })
  end
  os.execute("rm -rf " .. S.tmp)
end)

T.test("edge: the route table (no PATH_INFO fallback to setup), the op table, cookies as a list", function()
  local S = site()
  local call = inproc(S.base)
  local st, j = call({ SCRIPT_NAME = "/api/x", PATH_INFO = "/status", QUERY_STRING = "op=doctor" })
  T.eq(st, "401 Unauthorized", "a dashboard call with a path is still the dashboard's"); T.same(j, { error = "key" })
  T.eq((call({ SCRIPT_NAME = "/api/other" })), "404 Not Found")
  st, j = call({ SCRIPT_NAME = "/api/setup", PATH_INFO = "/status" })
  T.eq(st, "200 OK"); T.eq(j.state, "complete")
  T.eq((call({ SCRIPT_NAME = "/api/remote", PATH_INFO = "/probe", QUERY_STRING = "n=" .. string.rep("a", 32) })), "404 Not Found", "the probe needs no sign-in")
  T.eq((call({ SCRIPT_NAME = "/api/remote", PATH_INFO = "/status" })), "401 Unauthorized")
  T.same({ call({ QUERY_STRING = "op=bogus", HTTP_COOKIE = "jiospidown_key=k3y" }) }, { "400 Bad Request", { error = "op" }, { status = "400 Bad Request", json = { error = "op" } } })
  T.eq((call({ QUERY_STRING = "op=rename", HTTP_COOKIE = "jiospidown_key=k3y" })), "405 Method Not Allowed", "a write op needs POST")
  T.eq((call({ QUERY_STRING = "op=kick", HTTP_COOKIE = "jiospidown_key=k3y" })), "405 Method Not Allowed", "kick op is wired")
  T.eq((call({ QUERY_STRING = "op=rt", HTTP_COOKIE = "jiospidown_key=k3y" })), "503 Service Unavailable", "rt without rt.json")
  st, j = call({ QUERY_STRING = "op=result&id=1-2-3-abc", HTTP_COOKIE = "jiospidown_key=k3y" })
  T.eq(st, "202 Accepted"); T.same(j, { queued = "1-2-3-abc" })
  local st2, _, res = call({ QUERY_STRING = "op=doctor", HTTP_COOKIE = "jiospidown_key=k3y" })
  T.eq(st2, "404 Not Found"); T.eq(res.cookies, nil)
  _, _, res = call({ QUERY_STRING = "op=login", HTTP_X_FORWARDED_PROTO = "https" }, '{"key":"k3y"}')
  T.same(res.cookies, { "jiospidown_key=k3y; Path=/; Max-Age=31536000; HttpOnly; SameSite=Strict; Secure" })
  os.execute("rm -rf " .. S.tmp)
end)

T.test("sign-in: a password with %XX, ; or = signs in and stays signed in (the cookie is encoded)", function()
  local S = site()
  local call = inproc(S.base)
  for _, pw in ipairs({ "abc%41defgh1", "pa=ss%%word9", "x+y%2Bz 0123" }) do
    T.writef(S.data .. "/key", pw:gsub("%s", "") .. "\n")
    local key = pw:gsub("%s", "")
    local st, _, res = call({ QUERY_STRING = "op=login" }, require("jiospidown.sys").json.stringify({ key = key }))
    T.eq(st, "200 OK", pw)
    local v = res.cookies[1]:match("^jiospidown_key=([^;]*);")
    T.ok(v, pw)
    T.eq(v:find("=", 1, true), nil, "no = in the cookie value: " .. v)
    -- the browser sends the cookie back as it was set
    st = call({ QUERY_STRING = "op=doctor", HTTP_COOKIE = "theme=dark; jiospidown_key=" .. v })
    T.eq(st, "404 Not Found", "signed in with " .. pw .. " (doctor.json missing, not 401)")
  end
  os.execute("rm -rf " .. S.tmp)
end)
