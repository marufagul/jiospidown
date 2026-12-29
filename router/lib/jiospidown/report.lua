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

-- Anonymous hardware fingerprint (hw_fingerprint.v1) for compatibility tracking.
-- Never includes IPs, MACs, SSIDs, hostnames, serials, keys, domains, or raw probe subcaps.
local FP_BANDS = { ["2.4"] = true, ["5"] = true, ["6"] = true, ["60"] = true }
local FP_STDS = { b = true, g = true, n = true, ac = true, ax = true, be = true }

local function ram_mb_bucket(bytes)
  local mb = math.floor(((tonumber(bytes) or 0) / 1048576) + 0.5)
  if mb <= 0 then return "unknown"
  elseif mb <= 64 then return "<=64"
  elseif mb <= 128 then return "65-128"
  elseif mb <= 256 then return "129-256"
  elseif mb <= 512 then return "257-512"
  elseif mb <= 1024 then return "513-1024"
  elseif mb <= 2048 then return "1025-2048"
  elseif mb <= 4096 then return "2049-4096"
  else return ">4096" end
end

local function kernel_mm(k)
  local maj, min = tostring(k or ""):match("^(%d+)%.(%d+)")
  if maj and min then return maj .. "." .. min end
  return nil
end

local function fp_has_sensitive(v)
  if type(v) ~= "string" then return false end
  return v:find("<redacted>", 1, true) ~= nil
      or v:find("domain-", 1, true) ~= nil
      or v:find("198.18.", 1, true) ~= nil
      or v:find("100.127.", 1, true) ~= nil
      or v:find("2001:db8:", 1, true) ~= nil
      or v:find("fe80::", 1, true) ~= nil
      or v:find("02:00:00:", 1, true) ~= nil
      or v:find(":00:00:", 1, true) ~= nil
      or v:find("SSID-", 1, true) ~= nil
      or v:find("Host-", 1, true) ~= nil
      or v:match("%f[%d]%d+%.%d+%.%d+%.%d+%f[^%d]") ~= nil
      or v:match("%x%x[:%-]%x%x[:%-]%x%x[:%-]%x%x[:%-]%x%x[:%-]%x%x") ~= nil
end

local function fp_clean(R, s, max_len)
  if type(s) ~= "string" then return nil end
  local v = R:text(s)
  v = v:gsub("[%c]+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  -- Strip any 14+ digit serial/IMEI/IMSI/ICCID runs
  v = v:gsub("%f[%d]" .. string.rep("%d", 14) .. "+%f[^%d]", "<redacted>")
  if v == "" then return nil end
  if max_len and #v > max_len then v = v:sub(1, max_len) end
  return v
end

local function fp_token(R, s, def)
  if type(s) ~= "string" or s == "" then return def end
  local v = fp_clean(R, s, 64)
  if not v or not v:match("^[%w_%-%.%+%:/]+$") or fp_has_sensitive(v) then return def end
  return v
end

local function fp_version(R, s)
  if type(s) ~= "string" or s == "" then return nil end
  if s:match("^%d+%.%d+%.%d+%.%d+") then return nil end
  return fp_token(R, s, nil)
end

function M.fingerprint(manifest, ver)
  manifest = type(manifest) == "table" and manifest or {}
  local dev = type(manifest.device) == "table" and manifest.device or {}
  local ds = type(dev.distro) == "table" and dev.distro or {}
  local pm = type(dev.pkg_mgr) == "table" and dev.pkg_mgr or {}
  local caps = type(manifest.caps) == "table" and manifest.caps or {}

  local R = REDACT.new()
  R:learn_table(manifest)

  local wifi_drivers, drv_seen = {}, {}
  local wc_sc = caps.wifi_caps and type(caps.wifi_caps.subcaps) == "table" and caps.wifi_caps.subcaps or {}
  local w_sc = caps.wifi and type(caps.wifi.subcaps) == "table" and caps.wifi.subcaps or {}
  local fw_sc = caps.fw and type(caps.fw.subcaps) == "table" and caps.fw.subcaps or {}
  for _, d in ipairs(type(w_sc.drivers) == "table" and w_sc.drivers or {}) do
    if type(d) == "string" and d:match("^[%w_%-]+$") and not drv_seen[d] then
      drv_seen[d] = true
      wifi_drivers[#wifi_drivers + 1] = d
    end
  end
  table.sort(wifi_drivers)

  local bands, band_seen = {}, {}
  for _, b in ipairs(type(wc_sc.bands) == "table" and wc_sc.bands or {}) do
    local bs = tostring(b)
    if FP_BANDS[bs] and not band_seen[bs] then
      band_seen[bs] = true
      bands[#bands + 1] = bs
    end
  end

  local max_std = type(wc_sc.max_std) == "string" and FP_STDS[wc_sc.max_std] and wc_sc.max_std or nil

  local caps_summary = {}
  local cap_keys = {}
  for k in pairs(caps) do
    if type(k) == "string" and k:match("^[%w_%.%-]+$") then cap_keys[#cap_keys + 1] = k end
  end
  table.sort(cap_keys)
  for _, k in ipairs(cap_keys) do
    local c = caps[k]
    if type(c) == "table" then
      local conf = tonumber(c.confidence)
      if conf then conf = math.floor(conf * 100 + 0.5) / 100 end
      local cost = tonumber(c.cost_ms)
      if cost then cost = math.max(0, math.floor(cost + 0.5)) end
      caps_summary[k] = {
        status = fp_token(R, c.status, "unknown"),
        confidence = conf or 0,
        provider = fp_token(R, c.provider, nil),
        why = fp_token(R, c.why, nil),
        cost_ms = cost or 0,
      }
    end
  end

  local model = fp_clean(R, dev.model, 96)
  if model and fp_has_sensitive(model) then model = "redacted" end

  local board_name = fp_clean(R, dev.board_name, 96)
  if board_name and fp_has_sensitive(board_name) then board_name = nil end

  local cpus = tonumber(dev.cpus)
  if cpus then cpus = math.max(1, math.floor(cpus + 0.5)) end

  return {
    schema = "hw_fingerprint.v1",
    jiospidown_ver = fp_token(R, tostring(ver or "dev"), "dev"),
    board_name = board_name,
    model = model,
    arch = fp_token(R, dev.arch, nil),
    kernel_mm = kernel_mm(dev.kernel),
    distro_id = fp_token(R, ds.id or ds.fork or "openwrt", "openwrt"),
    distro_ver = fp_version(R, ds.version),
    ram_mb_bucket = ram_mb_bucket(dev.ram_bytes),
    cpus = cpus,
    wear_class = fp_token(R, dev.wear_class, "medium"),
    switch_arch = fp_token(R, dev.switch_arch, "unknown"),
    fw_backend = fp_token(R, fw_sc.backend, "none"),
    pkg_mgr = fp_token(R, pm.manager, "none"),
    wifi_drivers = wifi_drivers,
    bands = bands,
    max_std = max_std,
    caps_summary = caps_summary,
  }
end

return M
