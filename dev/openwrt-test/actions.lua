-- actions.lua <base url> <key>: every dashboard write action through the package's web server, which
-- runs api.lua as the unprivileged user `jiospidown`. api.lua must hand each one to the root collector
-- through the command spool (lib/jiospidown/spool.lua, lib/jiospidown/actions.lua); this checks the
-- answers the page gets, what root wrote, and that nothing a request carries reaches a shell.
-- Run as root inside the test container by smoke-package.sh, after the setup wizard. Prints
-- "PASS <what>" / "FAIL <what>" lines (smoke-package.sh counts them) and other lines as notes.
-- Nothing here leaves the container: the webhook points at a closed local port, and the ad block
-- list download is a stub that fails (smoke-package.sh puts it in place).
local jsonc = require "luci.jsonc"
local fs = require "nixio.fs"
local nixio = require "nixio"
local URL, KEY = arg[1], arg[2]
local RUN, DATA = "/tmp/jiospidown", "/srv/jiospidown"
local D = "/tmp/actions." .. tostring(os.time())
os.execute("mkdir -p " .. D)
local function readf(p) local f = io.open(p); if not f then return nil end; local s = f:read("*a"); f:close(); return s end
local function writef(p, s) local f = io.open(p, "w"); f:write(s); f:close() end
local function sh(c) local p = io.popen(c); local s = p:read("*a"); p:close(); return s end
local function check(what, cond, note) print((cond and "PASS " or "FAIL ") .. what .. ((not cond and note) and (" (" .. note .. ")") or "")) end

-- one call as the page makes it; returns status, parsed body, raw body, seconds
local function call(op, body, hdr)
  local cmd = "curl -s -o " .. D .. "/b -w '%{http_code} %{time_total}' -b jiospidown_key=" .. KEY .. " " .. (hdr or "")
  if body then
    writef(D .. "/in", body)
    cmd = cmd .. "-X POST -H 'Content-Type: application/json' --data-binary @" .. D .. "/in "
  end
  local st, t = sh(cmd .. "'" .. URL .. "/api/x?op=" .. op .. "'"):match("^(%d+) ([%d%.]+)")
  local raw = readf(D .. "/b") or ""
  return tonumber(st), jsonc.parse(raw) or {}, raw, tonumber(t)
end
local function queue_empty() return sh("ls " .. RUN .. "/cmd"):match("^%s*$") ~= nil end
local function owner(p) local st = fs.stat(p); return st and st.uid, st and st.gid, st and st.modedec end
local function lsl(p) local m, u, g = sh("ls -ln " .. p .. " 2>/dev/null"):match("^(%S+)%s+%S+%s+(%d+)%s+(%d+)"); return (m or "?") .. " " .. (u or "?") .. ":" .. (g or "?") end
local WEB = tonumber(sh("id -u jiospidown"):match("%d+") or "")
local WEBG = tonumber(sh("id -g jiospidown"):match("%d+") or "")

local uline = sh("ps ww | grep -v grep | grep 'uhttpd -f -S'")
local upid = uline:match("^%s*(%d+)%s+")
local ustatus = upid and readf("/proc/" .. upid .. "/status") or ""
local uruid = tonumber(ustatus:match("Uid:%s*(%d+)") or "")
check("the web server is uhttpd running as jiospidown (uid " .. tostring(WEB) .. ")", WEB ~= nil and uruid == WEB)
-- the web user cannot write what the actions change
local probe = sh("lua -e 'local n = require \"nixio\"; n.setgid(" .. WEBG .. "); n.setuid(" .. WEB .. "); " ..
                 "local ok = {}; for _, p in ipairs({ \"" .. DATA .. "/x\", \"/etc/jiospidown/x\", \"" .. RUN .. "/x\", \"/etc/config/x\" }) do " ..
                 "local f = io.open(p, \"w\"); if f then f:close(); os.remove(p); ok[#ok + 1] = p end end; print(#ok == 0 and \"none\" or table.concat(ok, \" \"))' 2>&1")
check("as jiospidown, the data dir, /etc/jiospidown, the run dir and /etc/config are not writable", probe:match("^none") ~= nil, probe)

local slow = 0
-- every write action: the page's request, the answer it expects, what root changed
local function act(what, op, body, want_status, test)
  local st, j, raw, t = call(op, body)
  if t and t > slow then slow = t end
  local ok = st == want_status and (not test or test(j, raw))
  check(what .. " -> " .. tostring(st) .. string.format(" in %.1f s", t or -1), ok, raw:sub(1, 160))
  return j, raw
end
local MAC, MAC2 = "02:00:5e:00:00:61", "02:00:5e:00:00:62"

act("rename", "rename", jsonc.stringify({ mac = MAC:upper(), name = "Smoke <TV>" }), 200, function(j) return j.ok and j.name == "Smoke TV" end)
local names = jsonc.parse(readf(DATA .. "/names.json") or "") or {}
check("names.json has the name, written by root", names[MAC] == "Smoke TV" and owner(DATA .. "/names.json") == 0)
act("block", "block", '{"mac":"' .. MAC2 .. '"}', 200, function(j) return j.ok and j.blocked == true end)
check("blocked.json lists it (root's file)", (readf(DATA .. "/blocked.json") or ""):find(MAC2, 1, true) and owner(DATA .. "/blocked.json") == 0)
print("  note: nft table after block: " .. (sh("nft list table inet jiospidown 2>/dev/null | grep -c " .. MAC2):gsub("%s", "")) .. " rule line(s) for the MAC")
act("unblock", "unblock", '{"mac":"' .. MAC2 .. '"}', 200, function(j) return j.ok and j.blocked == false end)
check("blocked.json no longer lists it", not (readf(DATA .. "/blocked.json") or ""):find(MAC2, 1, true))
-- the container has no LAN: the collector refuses an address outside it (the check runs as root)
act("capture (no LAN here: refused by the collector)", "capture", '{"mac":"' .. MAC2 .. '","ip":"192.168.1.20"}', 400, function(j) return j.error == "ip" or j.error == "no_lan" end)
act("wifi_save (a room without a reading)", "wifi_save", '{"room":"Smoke hall","only":true,"band":"5","sig":-50}', 200,
    function(j) return type(j.rooms) == "table" and j.rooms[1] and j.rooms[1].n == "Smoke hall" end)
check("wifi.json written by root", (readf(DATA .. "/wifi.json") or ""):find("Smoke hall", 1, true) and owner(DATA .. "/wifi.json") == 0)
act("wifi_del", "wifi_del", '{"room":"Smoke hall"}', 200, function(j) return type(j.rooms) == "table" and #j.rooms == 0 end)
act("features: per-device site lists on", "features", '{"per_device_domains":true}', 200, function(j) return j.ok and j.features and j.features.per_device_domains == true end)
check("UCI jiospidown.features.per_device_domains=1", sh("uci -q get jiospidown.features.per_device_domains"):match("^1") ~= nil)
act("features: off again", "features", '{"per_device_domains":false}', 200)
check("UCI jiospidown.features.per_device_domains=0", sh("uci -q get jiospidown.features.per_device_domains"):match("^0") ~= nil)
act("adblock on", "adblock", '{"on":true}', 200, function(j) return j.ok and j.on == true end)
check("adblock.on written by root", owner(DATA .. "/adblock.on") == 0)
act("adblock_allow", "adblock_allow", '{"domain":"Ads.Example"}', 200, function(j) return j.ok and j.allowed == true end)
check("adblock.allow has the domain", (readf(DATA .. "/adblock.allow") or ""):find("ads.example\n", 1, true) ~= nil)
act("adblock_update", "adblock_update", "{}", 200, function(j) return j.ok end)
local ab
for _ = 1, 10 do ab = readf(RUN .. "/adblock.status") or ""; if ab:find("busy=0", 1, true) then break end; nixio.nanosleep(0, 500000000) end
check("adblock.sh ran as root (status written; the stub download failed)", ab:find("Could not download", 1, true) ~= nil and owner(RUN .. "/adblock.status") == 0, ab)
act("adblock off", "adblock", '{"on":false}', 200, function(j) return j.ok and j.on == false end)
check("adblock.on removed", fs.stat(DATA .. "/adblock.on") == nil)

-- Settings → Cloud sync
local m = act("sync_apply: Prometheus", "sync_apply", '{"sink":{"id":"smoke_prom","label":"Smoke Prometheus","type":"metrics","enabled":true}}', 200,
              function(j) return j.ok and type(j.token) == "string" and #j.token == 32 end)
check("sink saved in UCI by root", sh("uci -q get jiospidown.smoke_prom.type"):match("^metrics") ~= nil)
check("metrics token file root:jiospidown 0640 (the web server checks it)", lsl("/etc/jiospidown/sink-smoke_prom.token") == "-rw-r----- 0:" .. WEBG, lsl("/etc/jiospidown/sink-smoke_prom.token"))
local st, _, raw = call("metrics", nil, "-H 'Authorization: Bearer " .. tostring(m.token) .. "' ")
check("GET op=metrics with that bearer token: 200, Prometheus text", st == 200 and raw:find("\njiospidown_up 1", 1, true) ~= nil, raw:sub(1, 80))
st = call("metrics", nil, "-H 'Authorization: Bearer 00000000000000000000000000000000' ")
check("a wrong bearer token: 401", st == 401)
act("sync_apply: webhook with a secret", "sync_apply",
    '{"sink":{"id":"smoke_hook","label":"Smoke hook","type":"webhook","url":"http://127.0.0.1:9/hook","level":"totals","interval":300,"enabled":true},"token":"smoke-secret-1"}', 200,
    function(j) return j.ok and j.token == nil end)
check("webhook secret file root-only 0600", lsl("/etc/jiospidown/sink-smoke_hook.token") == "-rw------- 0:0", lsl("/etc/jiospidown/sink-smoke_hook.token"))
local _, v = call("sync")
local hook
for _, x in ipairs(v.sinks or {}) do if x.id == "smoke_hook" then hook = x end end
check("op=sync (read as jiospidown) shows the secret is saved without reading it", hook and hook.has_token == true)
act("sync_test: webhook (nothing listens: ok=false, said why)", "sync_test", '{"sink":{"id":"smoke_hook","type":"webhook","url":"http://127.0.0.1:9/hook"}}', 200,
    function(j) return j.ok == false and type(j.detail) == "string" end)
act("sync_preview (read only, answered by the web server)", "sync_preview", '{"sink":{"type":"webhook","url":"http://127.0.0.1:9/hook","level":"totals"}}', 200,
    function(j) return j.level == "totals" and type(j.tables) == "table" end)
act("sync_estimate", "sync_estimate", '{"sink":{"type":"webhook","url":"http://127.0.0.1:9/hook","level":"totals"}}', 200, function(j) return j.level == "totals" end)
act("history_hello: no database destination (404 from the collector)", "history_hello", nil, 404, function(j) return j.error == "no libSQL destination" end)
act("history&from=: same", "history&from=2026-01-01", nil, 404)
act("sync_remove: webhook", "sync_remove", '{"id":"smoke_hook","forget_queue":true}', 200, function(j) return j.ok end)
check("its secret file is gone, the UCI section too", fs.stat("/etc/jiospidown/sink-smoke_hook.token") == nil and sh("uci -q get jiospidown.smoke_hook"):match("^%s*$") ~= nil)
act("sync_remove: Prometheus", "sync_remove", '{"id":"smoke_prom","forget_queue":true}', 200)
act("sync_apply refused by the collector's own checks (400, its reason)", "sync_apply", '{"sink":{"id":"smoke_x","type":"webhook","url":"http://8.8.8.8/x"},"token":"t"}', 400,
    function(j) return j.ok == false and (j.detail or ""):find("https", 1, true) ~= nil end)
check("every queued request was taken", queue_empty())
check("each answer came back within 15 s", slow < 15, string.format("slowest %.1f s", slow))

-- nothing a request carries reaches a shell; refused before anything is queued
local evil = {
  { "block", '{"mac":"02:00:5e:00:00:63; touch /tmp/pwned"}' }, { "capture", '{"mac":"02:00:5e:00:00:63","ip":"1.2.3.4$(touch /tmp/pwned)"}' },
  { "adblock_allow", '{"domain":"$(touch /tmp/pwned)"}' }, { "rename", '{"mac":"`touch /tmp/pwned`"}' },
  { "features", '{"$(touch /tmp/pwned)":true}' }, { "sync_apply", '{"sink":{"id":"x","type":"webhook","url":"https://a.example/$(touch /tmp/pwned)"},"token":"t"}' },
  { "sync_apply", '{"sink":{"id":"x;touch /tmp/pwned","type":"metrics"}}' }, { "sync_remove", '{"id":"x$(touch /tmp/pwned)"}' },
  { "shell", '{"cmd":"touch /tmp/pwned"}' } }
local refused = 0
for _, e in ipairs(evil) do local s2 = call(e[1], e[2]); if s2 == 400 then refused = refused + 1 else print("  note: " .. e[1] .. " answered " .. tostring(s2)) end end
check(#evil .. " requests with shell text refused (400), nothing queued, nothing ran", refused == #evil and queue_empty() and fs.stat("/tmp/pwned") == nil)
st = call("result&id=1-2-3-abcdef")
check("op=result for an id the collector has not answered: 202", st == 202)
st = call("result&id=../../etc/shadow")
check("op=result with a path for an id: 400", st == 400)
os.execute("rm -rf " .. D)
