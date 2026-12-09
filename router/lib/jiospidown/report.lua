-- report: the shareable router report behind `jiospidown doctor --report` (plan 16.11). It holds the
-- doctor report plus the raw command output and files the probes read while it ran, redacted
-- by default (jiospidown.redact). A maintainer turns it back into a replay fixture with
-- dev/report-to-fixture.lua. jiospidown never sends it anywhere: there is no telemetry.
--
--   local REP = require "jiospidown.report"
--   local rec = REP.record(sys, { base = dir })   start recording (before any probe is loaded)
--   rec.own({ run = dir, data = dir })            more of jiospidown's own directories (never recorded)
--   rec.skip({ "^vendortool" })                   more command patterns never recorded (a vendor
--                                                 profile's report_skip: tools that print secrets)
--   ...run the doctor...
--   local doc = REP.build(rec, doctor_report, { version, redact = true|false })
--   rec:stop()
--
-- Document (version 1):
--   { jiospidown_report = 1, jiospidown, generated (YYYY-MM-DD), redacted, redaction = { counts },
--     doctor = <the doctor report>,
--     inputs = { ["cmd/<mangled command>"] = output, ["fs/<path>"] = contents, ["fs/<dir>/"] = "" } }
-- The input keys are the replay fixture layout (lib/jiospidown/replay.lua), so the files unpack
-- straight into tests/fixtures/<id>/.
local REPLAY = require "jiospidown.replay"
local REDACT = require "jiospidown.redact"

local M = { V = 1, MAX_ITEM = 32768, MAX_TOTAL = 1048576 }

-- files that are never recorded: jiospidown's own data (key, tokens, device names, DNS logs) and
-- anything with secrets or browsing history in it
local function private_path(p, own)
  for _, root in ipairs(own) do if root ~= "" and (p == root or p:sub(1, #root + 1) == root .. "/") then return true end end
  return p:match("^/etc/jiospidown") or p:match("^/etc/shadow") or p:match("^/etc/passwd") or p:match("^/etc/dropbear")
      or p:match("dns%.log") or p:match("%.env$") or p:match("/key$") or p:match("token")
      or p:match("^/proc/%d+/") or p:match("^/proc/self/") or p:match("^/dev/")
end
-- commands whose output is not recorded (they print secrets or activity, not hardware facts);
-- vendor profiles add their own tools with report_skip
local function private_cmd(c, extra)
  if c:match("^uci%s.*show%s+jiospidown") or c:match("^cat ") or c:match("logread") or c:match("^tcpdump")
      or c:match("^conntrack") or c:match("tailscale") or c:match("cloudflared") then return true end
  for _, pat in ipairs(extra) do if c:match(pat) then return true end end
  return false
end

-- connection tables are long and say where people go; the first lines are enough for the shape
local LINES = { ["/proc/net/nf_conntrack"] = 20, ["/proc/net/ip_conntrack"] = 20 }

local function cap(s, maxl)
  if maxl then
    local n, i = 0, 0
    while true do
      local j = s:find("\n", i + 1, true)
      if not j then break end
      n, i = n + 1, j
      if n >= maxl then return s:sub(1, i) end
    end
  end
  if #s > M.MAX_ITEM then return s:sub(1, M.MAX_ITEM) .. "\n[truncated]\n" end
  return s
end

function M.record(sys, own)
  local roots, plain = {}, {}
  local rec = { inputs = {}, total = 0, dropped = 0 }
  local skip = {}
  function rec.skip(list) for _, p in ipairs(type(list) == "table" and list or {}) do if type(p) == "string" then skip[#skip + 1] = p end end end
  -- jiospidown's own directories: never recorded, and written as $BASE/$RUN/$DATA in command names
  function rec.own(t)
    for k, v in pairs(t or {}) do
      if type(v) == "string" and v ~= "" then roots[#roots + 1] = { name = k:upper(), path = (v:gsub("/+$", "")) }; plain[#plain + 1] = roots[#roots].path end
    end
    table.sort(roots, function(a, b) return #a.path > #b.path end)
  end
  rec.own(own)
  local o_sh, o_run, o_readf, o_exists, o_stat, o_lstat = sys.sh, sys.run, sys.readf, sys.exists, sys.stat, sys.lstat
  local weak = {}   -- placeholders for files only checked for existence; real contents replace them

  local function put(key, d, placeholder)
    if rec.inputs[key] ~= nil and not weak[key] then return end
    if placeholder and rec.inputs[key] ~= nil then return end
    if rec.total + #d > M.MAX_TOTAL then rec.dropped = rec.dropped + 1; return end
    rec.inputs[key] = d; rec.total = rec.total + #d
    weak[key] = placeholder or nil
  end
  local function placeholders(c)
    for _, r in ipairs(roots) do
      local i, j = c:find(r.path, 1, true)
      while i do c = c:sub(1, i - 1) .. "$" .. r.name .. c:sub(j + 1); i, j = c:find(r.path, i + #r.name + 1, true) end
    end
    return c
  end
  local function cmd(c, out)
    if type(out) ~= "string" or out == "" or private_cmd(c, skip) then return end
    put("cmd/" .. REPLAY.mangle(placeholders(c)), cap(out))
  end
  sys.sh = function(c) local out = o_sh(c); cmd(c, out); return out end
  sys.run = function(c) local out = o_run(c); cmd(c, out); return out end
  sys.readf = function(p)
    local d = o_readf(p)
    if type(d) == "string" and type(p) == "string" and p:sub(1, 1) == "/" and not private_path(p, plain) then put("fs" .. p, cap(d, LINES[p])) end
    return d
  end
  -- existence checks (a tool installed, /sys/fs/pstore mounted): an empty file, or a directory
  -- written as "fs/<path>/", so the replay sees the same thing
  local function seen(p, st)
    if not st or type(p) ~= "string" or p:sub(1, 1) ~= "/" or private_path(p, plain) then return end
    if type(st) == "table" and st.type == "dir" then put("fs" .. p:gsub("/+$", "") .. "/", "", true) else put("fs" .. p, "", true) end
  end
  sys.exists = function(p) local r = o_exists(p); if r then seen(p, true) end; return r end
  sys.stat = function(p) local st = o_stat(p); seen(p, st); return st end
  sys.lstat = function(p) local st = o_lstat(p); seen(p, st); return st end
  -- probes that keep a local copy of sys.sh / sys.readf take the recording ones when reloaded
  for name in pairs(package.loaded) do
    if name:match("^jiospidown%.probes%.") or name == "jiospidown.caps" or name == "jiospidown.doctor" then package.loaded[name] = nil end
  end
  function rec.stop() sys.sh, sys.run, sys.readf, sys.exists, sys.stat, sys.lstat = o_sh, o_run, o_readf, o_exists, o_stat, o_lstat end
  return rec
end

-- kind of text for the redactor's learning pass
local function kind_of(key)
  if key:match("leases") or key:match("odhcpd") then return "leases" end
  if key:match("^fs/etc/hosts$") or key:match("^fs/etc/ethers$") then return "hosts" end
  return nil
end

function M.build(rec, doctor, o)
  o = o or {}
  local doc = { jiospidown_report = M.V, jiospidown = o.version or "dev", generated = o.date, redacted = o.redact ~= false,
                doctor = doctor, inputs = rec.inputs, dropped = rec.dropped > 0 and rec.dropped or nil }
  if o.redact == false then return doc end
  local R = REDACT.new()
  local keys = {}
  for k in pairs(rec.inputs) do keys[#keys + 1] = k end
  table.sort(keys)
  for _, k in ipairs(keys) do R:learn(rec.inputs[k], kind_of(k)) end
  R:learn_table(doctor)
  local inputs = {}
  for _, k in ipairs(keys) do inputs[R:text(k)] = R:text(rec.inputs[k]) end
  doc.doctor = R:table(doctor)
  doc.inputs = inputs
  doc.redaction = R:stats()
  return doc
end

return M
