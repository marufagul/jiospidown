-- sync/sink_webhook: POST each queue batch as one JSON document to any HTTPS endpoint, signed
-- (plan 17.5). The body:
--   { "router_id", "schema": 1, "seq", "sent_at", "level",
--     "tables": { "<name>": { "cols": [...], "rows": [[...], ...] } } }
-- `days` rows carry the day record as an object (cols day, v, j, ts). sent_at is when the batch
-- was handed to this sink (the moment it was queued for it); the signature carries the time of
-- each delivery attempt.
-- Headers: X-Jiospidown-Timestamp: <unix seconds>, X-Jiospidown-Signature: sha256=<hex HMAC-SHA256 of
-- "<timestamp>.<body>" with the shared secret>, X-Jiospidown-Router, X-Jiospidown-Seq, and the
-- optional extra header from the config. A receiver checks the signature with a constant-time
-- compare and refuses timestamps more than 5 minutes away from its clock (docs/cloud-sync.md has a
-- receiver). Any 2xx is success; 408, 429, 5xx and network errors are retried with backoff;
-- another 4xx is retried twice more and the batch is then dropped and reported.
-- Sending happens in the background (router/sink-send.lua, which calls send_dir); the secret is
-- read there from its file and never appears on a command line.
--
-- Public:
--   new(sink, ctx) -> object (outbox, status files, lock), obj:serialise(batch, level), obj:command()
--   body(batch, level, rid, seq, t) -> json text | nil
--   sign(secret, ts, body) -> "sha256=<hex>"
--   verify(secret, ts, body, sig, now, window) -> true | nil, why     (tests, docs)
--   post(sink, secret, body, now) -> status | nil, why
--   send_dir(sink, secret, ctx) -> sent, err         every file in the outbox, oldest first
--   test(sink, secret, rid) -> { ok, detail, status }
local sys = require "jiospidown.sys"
local json = sys.json
local SHA = require "jiospidown.sync.sha256"
local LV = require "jiospidown.sync.levels"
local SINKS = require "jiospidown.sync.sinks"

local M = { WINDOW = 300, TRIES = 3, TIMEOUT_S = 30 }   -- TIMEOUT_S: one https POST
local function shq(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local O = {}
O.__index = O
function M.new(s, ctx)
  local o = setmetatable({ s = s, id = s.id, cfg = ctx.cfg, ctx = ctx }, O)
  local root = ctx.persist and (ctx.data .. "/outbox") or ctx.run
  o.outbox = root .. "/q-" .. s.id
  o.status_ok = ctx.run .. "/sent-" .. s.id .. ".ok"
  o.status_err = ctx.run .. "/sent-" .. s.id .. ".err"
  o.lock = ctx.run .. "/send-" .. s.id .. ".lock"
  return o
end
function O:prepare() end

local function cols(t) local c = {}; for x in LV.COLS[t]:gmatch("[^,]+") do c[#c + 1] = x end; return c end
-- JSON by hand for rows: luci.jsonc would drop a trailing nil (an app not known, no signal)
local function enc(v)
  if v == nil or (type(v) == "number" and (v ~= v or v == math.huge or v == -math.huge)) then return "null" end
  if type(v) == "number" and v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%.0f", v) end
  return json.stringify(v)
end
M.enc = enc
local function row(r) local a = {}; for i = 1, r.n do a[i] = enc(r[i]) end; return "[" .. table.concat(a, ",") .. "]" end
local function tjson(name, c, rows) return enc(name) .. ':{"cols":' .. json.stringify(c) .. ',"rows":[' .. table.concat(rows, ",") .. "]}" end

function M.body(b, level, rid, seq, t)
  local parts = {}
  if b.kind == "days" then
    if LV.table_ok(level, "days") then
      local rows = {}
      for _, d in ipairs(b.days) do
        local rec = level == "full" and d.j or json.stringify(LV.day(level, json.parse(d.j)))
        rows[#rows + 1] = "[" .. enc(d.day) .. ",1," .. rec .. "," .. enc(tonumber(d.ts)) .. "]"
      end
      if #rows > 0 then parts[1] = tjson("days", cols("days"), rows) end
    end
  else
    for _, tbl in ipairs(b.order) do
      local rows = LV.rows(level, tbl, b.tables[tbl] or {})
      if #rows > 0 then
        local out = {}
        for i, r in ipairs(rows) do out[i] = row(r) end
        parts[#parts + 1] = tjson(tbl, cols(tbl), out)
      end
    end
  end
  if #parts == 0 then return nil end
  return '{"router_id":' .. enc(rid) .. ',"schema":1,"seq":' .. enc(seq) .. ',"sent_at":' .. enc(t) .. ',"level":' .. enc(level) ..
    ',"tables":{' .. table.concat(parts, ",") .. "}}"
end

function O:serialise(b, level)
  local body = M.body(b, level, require("jiospidown.ident").router_id(self.cfg), b.seq, sys.time())
  if not body then return nil end
  return body, string.format("%.0f", b.ms) .. (b.kind == "days" and "d" or "") .. ".json"
end

function O:command()
  return self.ctx.scriptenv .. "lua " .. self.ctx.base .. "/sink-send.lua " .. shq(self.id) .. " </dev/null >/dev/null 2>&1 &"
end

function M.sign(secret, ts, body) return "sha256=" .. SHA.hmac_hex(secret, tostring(ts) .. "." .. body) end

function M.verify(secret, ts, body, sig, now, window)
  ts = tonumber(ts)
  if not ts then return nil, "no timestamp" end
  if math.abs((now or os.time()) - ts) > (window or M.WINDOW) then return nil, "timestamp outside the window" end
  if not SHA.equal(sig, M.sign(secret, ts, body)) then return nil, "bad signature" end
  return true
end

local function parse_resp(raw)
  local head = (raw or ""):match("^(.-)\r\n\r\n") or raw or ""
  return tonumber(head:match("^HTTP/%d%.?%d? (%d+)") or "")
end

-- one POST; returns the HTTP status, or nil and a reason
function M.post(s, secret, body, now, run)
  local ts = now or sys.time()
  local h = { ["Content-Type"] = "application/json", ["X-Jiospidown-Timestamp"] = tostring(ts), ["X-Jiospidown-Signature"] = M.sign(secret, ts, body) }
  local ok, v = pcall(json.parse, body)
  if ok and type(v) == "table" then h["X-Jiospidown-Router"] = v.router_id and tostring(v.router_id) or nil; h["X-Jiospidown-Seq"] = v.seq and string.format("%.0f", v.seq) or nil end
  if s.header then local n, x = s.header:match("^([^:]+):%s*(.*)$"); if n then h[n] = x end end
  local scheme, host, port, path = SINKS.parse_url(s.url)
  if not scheme then return nil, host end
  if scheme == "http" then
    local st, err = sys.http(s.url, { method = "POST", headers = h, body = body, timeout = 20 })
    return st, err
  end
  -- https: the request (headers and body; the signature, never the secret) in a mode-600 file,
  -- sent through openssl s_client like turso-send.sh
  local f = (run or "/tmp/jiospidown") .. "/hook-req." .. tostring(sys.getpid())
  sys.exec("umask 077; : > " .. f)
  local hs = { "POST " .. path .. " HTTP/1.1", "Host: " .. host .. ((port and port ~= 443) and (":" .. port) or ""), "Connection: close", "User-Agent: jiospidown", "Content-Length: " .. #body }
  for k, x in pairs(h) do hs[#hs + 1] = k .. ": " .. x end
  if not sys.writef(f, table.concat(hs, "\r\n") .. "\r\n\r\n" .. body) then return nil, "cannot write the request" end
  -- the certificate must be valid for this host name (-verify_hostname), not just any trusted one
  local raw, why = sys.run_for("openssl s_client -quiet -connect " .. host .. ":" .. (port or 443) .. " -servername " .. host ..
    " -verify_hostname " .. host .. " -CAfile /etc/ssl/certs/ca-certificates.crt -verify_return_error < " .. f .. " 2>/dev/null", M.TIMEOUT_S)
  sys.remove(f)
  if why == "timeout" then return nil, "timeout" end
  local st = parse_resp(raw)
  if not st then return nil, raw == "" and "no answer" or "bad answer" end
  return st
end

local function retryable(st) return not st or st == 408 or st == 429 or st >= 500 end

-- every queued file, oldest first; stops at the first failure that should be retried later
function M.send_dir(s, secret, o)
  local sent, err = 0, nil
  local files = {}
  for _, f in ipairs(sys.ls(o.outbox)) do if f:match("^%d+d?%.json$") then files[#files + 1] = f end end
  table.sort(files)
  for _, f in ipairs(files) do
    local p = o.outbox .. "/" .. f
    local body = sys.readf(p)
    if body then
      local st, why = M.post(s, secret, body, nil, o.ctx and o.ctx.run)
      if st and st >= 200 and st < 300 then
        sys.remove(p); sys.remove(p .. ".tries"); sent = sent + 1
        sys.writef(o.status_ok, tostring(sys.time())); sys.remove(o.status_err)
      elseif retryable(st) then
        err = st and ("HTTP " .. st) or tostring(why); break
      else
        local n = (tonumber(sys.readf(p .. ".tries") or "") or 0) + 1
        if n >= M.TRIES then
          sys.exec("mkdir -p " .. o.outbox .. "/bad")
          sys.rename(p, o.outbox .. "/bad/" .. f); sys.remove(p .. ".tries")
          err = "HTTP " .. st .. ": a batch was refused " .. M.TRIES .. " times and dropped"
        else
          sys.writef(p .. ".tries", tostring(n)); err = "HTTP " .. st
          break
        end
      end
    end
  end
  if err then sys.writef(o.status_err, tostring(sys.time()) .. " " .. err) end
  return sent, err
end

-- a signed, empty test batch
function M.test(s, secret, rid, run)
  if not secret or secret == "" then return { ok = false, detail = "Enter the shared secret. The receiver uses it to check each batch." } end
  local body = json.stringify({ router_id = rid, schema = 1, seq = 0, sent_at = sys.time(), level = s.level, test = true, tables = {} })
  local st, why = M.post(s, secret, body, nil, run)
  if not st then return { ok = false, detail = "No answer from the address: " .. tostring(why) .. ". Check it and that the server is running." } end
  if st >= 200 and st < 300 then return { ok = true, status = st, detail = "The receiver accepted a signed test batch (HTTP " .. st .. ")." } end
  return { ok = false, status = st, detail = "The receiver answered HTTP " .. st .. ((st == 401 or st == 403) and ". Check that it uses the same shared secret." or ". Check the address and the receiver's logs.") }
end

return M
