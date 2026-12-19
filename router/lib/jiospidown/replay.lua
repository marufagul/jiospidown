-- Replay: answers file reads and command output from a recorded fixture folder, with a
-- frozen clock, so the collector can run on a laptop or in CI (plan section 12.1).
-- Used by sys.lua when JIOSPIDOWN_REPLAY is set, and by tests/harness/legacy.lua.
--
-- Fixture folder layout:
--   clock                      start time, Unix seconds (default 1796488800)
--   fs/<absolute path>         a system file, e.g. fs/proc/net/dev
--   cmd/<mangled command>      a command's stdout, e.g. cmd/iw_dev_phy0-ap0_station_dump
--   http/<mangled METHOD url>  an HTTP response body (sys.http), e.g.
--                              http/GET_http_127.0.0.1_3000_control_status
--   data/  run/                copied into the data and run dirs by the test runner
--   frames/<n>/fs|cmd/...      overrides for tick n (n = 1 + number of sleeps so far).
--                              A frame holds only what changed; lookups fall back to the
--                              newest earlier frame, then to the base folder.
--   frames/<n>/append/<rel>    appended to <run dir>/<rel> when frame n starts
--
-- Paths under the "own" roots (base, run and data dirs) are real files. Everything else
-- is answered from the fixture, never from the host. Commands are mangled: redirections
-- dropped, own roots replaced by $NAME, every other run of unsafe characters by "_".
local M = {}

local R = nil   -- active replay state
-- the real functions, captured before anyone (tests/harness/legacy.lua) wraps them
local io_open, io_popen, os_execute = io.open, io.popen, os.execute

local function exists(p) local f = io_open(p, "r"); if f then f:close(); return true end; return false end
local function readall(p) local f = io_open(p, "rb"); if not f then return nil end; local d = f:read("*a"); f:close(); return d end

-- o = { dir, own = { NAME = path, ... }, trace = path|nil, clock = number|nil, hits = bool }
-- hits: also trace commands that were answered ("cmd <mangled>"), not only misses; tests use it
-- to list every command a run would have started (JIOSPIDOWN_REPLAY_HITS=1 through sys.lua)
function M.init(o)
  local dir = o.dir:gsub("/+$", "")
  local c = tonumber((readall(dir .. "/clock") or ""):match("[%d%.]+") or "")
  R = { dir = dir, clock = o.clock or c or 1796488800, frame = 1, sleeps = 0, own = {}, trace = o.trace, log = {}, maxframe = 0, hits = o.hits }
  for name, p in pairs(o.own or {}) do R.own[#R.own + 1] = { name = name, path = (p:gsub("/+$", "")) } end
  table.sort(R.own, function(a, b) return #a.path > #b.path end)   -- longest first
  local p = io_popen("ls " .. dir .. "/frames 2>/dev/null")
  if p then for n in p:read("*a"):gmatch("%d+") do n = tonumber(n); if n > R.maxframe then R.maxframe = n end end; p:close() end
  return M
end
function M.active() return R ~= nil end
function M.state() return R end

function M.own(path)
  if not R or type(path) ~= "string" then return false end
  for _, o in ipairs(R.own) do
    if path == o.path or path:sub(1, #o.path + 1) == o.path .. "/" then return true end
  end
  return false
end

local function note(kind, what)
  if not R then return end
  local line = kind .. " " .. what
  R.log[#R.log + 1] = line
  if R.trace then local f = io_open(R.trace, "a"); if f then f:write(line, "\n"); f:close() end end
end
M.note = note

-- replace the own roots in s by $NAME (longest root first)
function M.placeholders(s)
  if R then for _, o in ipairs(R.own) do
    local i, j = s:find(o.path, 1, true)
    while i do s = s:sub(1, i - 1) .. "$" .. o.name .. s:sub(j + 1); i, j = s:find(o.path, i + #o.name + 1, true) end
  end end
  return s
end

function M.mangle(cmd)
  local c = cmd
  c = c:gsub("%s*2>/dev/null", ""):gsub("%s*2>&1", ""):gsub("%s*</dev/null", ""):gsub("%s*>/dev/null", "")
  c = M.placeholders(c)
  c = c:gsub("[^%w%.%-]+", "_"):gsub("^_+", ""):gsub("_+$", "")
  return c:sub(1, 160)
end

-- newest frame <= current that has rel, then the base folder
local function lookup(rel)
  local top = math.min(R.frame, R.maxframe)
  for n = top, 1, -1 do
    local p = R.dir .. "/frames/" .. n .. "/" .. rel
    if exists(p) then return p end
  end
  local p = R.dir .. "/" .. rel
  if exists(p) then return p end
  return nil
end

-- fixture file standing in for a system path, or nil
function M.fs(path)
  local p = lookup("fs" .. path)
  if not p then note("miss-fs", path) end
  return p
end

-- fixture file standing in for a command's output, or nil
function M.cmd(cmd)
  local m = M.mangle(cmd)
  local p = lookup("cmd/" .. m)
  if not p then note("miss-cmd", m .. "    <- " .. cmd) elseif R.hits then note("cmd", m) end
  return p
end

-- a command's output as a string ("" when not recorded)
function M.sh(cmd) local p = M.cmd(cmd); return p and readall(p) or "" end

-- an HTTP request (sys.http): the fixture's http/<mangled "METHOD url"> body, or nil (refused).
-- POSTs are noted (with the body size) so tests can see what was sent.
function M.http(method, url, body)
  local m = M.mangle(method .. " " .. url)
  local p = lookup("http/" .. m)
  if body then note("http", method .. " " .. url .. " " .. #body .. " bytes") end
  if not p then note("miss-http", m) end
  return p
end

-- os.execute stand-in: only "mkdir -p <own dirs>" really runs
function M.exec(cmd)
  local args = cmd:match("^mkdir %-p (.+)$")
  if args then
    local all = true
    for a in args:gmatch("%S+") do if not M.own(a) then all = false end end
    if all then return os_execute(cmd) end
  end
  note("exec", M.placeholders(cmd))
  return 0
end

function M.now() return R.clock end
function M.time() return math.floor(R.clock) end

-- advance the clock by s seconds and move to the next frame
function M.sleep(s)
  R.clock = R.clock + s
  R.sleeps = R.sleeps + 1
  R.frame = R.frame + 1
  if R.frame <= R.maxframe then
    local d = R.dir .. "/frames/" .. R.frame .. "/append"
    local p = io_popen("cd " .. d .. " 2>/dev/null && find . -type f 2>/dev/null | sort")
    local list = p and p:read("*a") or ""; if p then p:close() end
    local run
    for _, o in ipairs(R.own) do if o.name == "RUN" then run = o.path end end
    for rel in list:gmatch("[^\n]+") do
      rel = rel:gsub("^%./", "")
      local data = readall(d .. "/" .. rel)
      if run and data then local f = io_open(run .. "/" .. rel, "a"); if f then f:write(data); f:close() end end
    end
  end
  if R.on_sleep then R.on_sleep(R) end
end
function M.on_sleep(fn) R.on_sleep = fn end

-- /dev/kmsg stand-in: delivers the records in the current frame's fs/dev/kmsg once each.
-- Opening seeks to the end, like the real device: records present at open are skipped.
function M.kmsg()
  local fd = { seen = {} }
  local function records()
    local p = R.dir .. "/frames/" .. R.frame .. "/fs/dev/kmsg"
    if R.frame > R.maxframe then return {} end
    local t = {}
    for line in (readall(p) or ""):gmatch("[^\n]+") do t[#t + 1] = line end
    return t, R.frame
  end
  function fd:seek() local _, f = records(); if f then self.seen[f] = math.huge end; return 0 end
  function fd:read()
    local t, f = records()
    if not f then return nil end
    local i = (self.seen[f] or 0) + 1
    if i > #t then return nil end
    self.seen[f] = i
    return t[i] .. "\n"
  end
  function fd:close() end
  return fd
end

-- UDP socket stand-in: binds, never receives, records what is sent
function M.udp()
  local s = {}
  function s:bind() return true end
  function s:setblocking() return true end
  function s:recvfrom() return nil end
  function s:sendto(d, host, port) note("udp-send", host .. ":" .. tostring(port) .. " " .. #d .. " bytes"); return #d end
  function s:close() end
  return s
end

-- stat for a system path, from the fixture (mtime pinned to the replay clock)
function M.stat(path, realstat)
  local p = M.fs(path)
  if not p then return nil end
  local st = realstat(p)
  if st then st.mtime = M.time() end
  return st
end

function M.readlink(path, real_readlink)
  local p = M.fs(path)
  if p and real_readlink then
    local l = real_readlink(p)
    if l then return l end
  end
  local lp = lookup("fs" .. path .. ".link")
  if lp then return (readall(lp) or ""):gsub("%s+$", "") end
  return nil
end

function M.ls_dir(path, iter_fn)
  local seen, out = {}, {}
  local function scan(d)
    local it = d and iter_fn(d); if not it then return end
    for n in it do if n:sub(1, 1) ~= "." and not seen[n] then seen[n] = true; out[#out + 1] = n end end
  end
  for n = math.min(R.frame, R.maxframe), 1, -1 do scan(R.dir .. "/frames/" .. n .. "/fs" .. path) end
  scan(R.dir .. "/fs" .. path)
  table.sort(out)
  return out
end

return M
