-- sys: the only module that touches the operating system. Nothing else in jiospidown may
-- require "nixio" or "luci.jsonc", or call io.open, io.popen or os.execute directly (plan
-- section 2). That keeps a later port (ucode, or another Lua backend) to one file, and lets
-- the whole collector run against recorded fixtures (JIOSPIDOWN_REPLAY, see replay.lua).
--
-- Public functions:
--   setup{ own = {NAME = dir}, replay = dir|nil, trace = path|nil, clock = s|nil }   at startup
--   add_own(name, dir)                     another real dir (a data dir outside the base)
--   now() time() date(fmt, t) sleep(s)     clock (frozen and advanced by sleep() in replay)
--   readf(p) writef(p, d) appendf(p, d) open(p, mode) touch(p) exists(p) remove(p) rename(a, b)
--   stat(p) lstat(p) age(p) ls(dir) dirkb(dir) mkdir(dir, ...) statvfs(p)
--   sh(cmd) run(cmd) exec(cmd)            sh appends 2>/dev/null; run does not
--   json.parse json.stringify loadjson(p, default)
--   bit                                    nixio.bit (band bor bxor bnot lshift rshift), for sync/sha256.lua
--   kill(pid, sig) getpid() getuid() kmsg() udp() on_sleep(fn)
--   ubus(obj, method, args) uci_show(config) getenv(k)
--   http(url, opts) -> status, body, headers | nil, err   plain http:// only (AdGuard Home on the
--                                          router, a self-hosted libSQL); never TLS, never a shell,
--                                          so passwords and tokens stay off command lines
--   writes                                 bytes written per data-dir file class (accounting)
--   count_write(p, n)                      add a helper's write (tar snapshot) to the accounting
--   acct_root                              the durable dir whose writes count (default: the data dir;
--                                          store.lua points it at the snapshot dir in ram mode)
--   redirect(from, to)                     write/read files under `from` in `to` instead (store.lua:
--                                          the USB stick holding the data dir is gone); nil `to` clears
local M = { replay = false, writes = {}, written = 0, own = {} }   -- own: api.lua and cli.lua never call setup()

local jsonc = require "luci.jsonc"
local nixio = require "nixio"
local fs = require "nixio.fs"
local R   -- replay module when active

M.json = { parse = jsonc.parse, stringify = jsonc.stringify }
M.nixio = nil   -- deliberately not exported
M.bit = nixio.bit   -- bit operations (sync/sha256.lua); not OS access

local io_open, io_popen, os_execute = io.open, io.popen, os.execute

function M.getenv(k) return os.getenv(k) end

-- own = { BASE = dir, RUN = dir }; replay = fixture dir (or JIOSPIDOWN_REPLAY)
function M.setup(o)
  o = o or {}
  local dir = o.replay or os.getenv("JIOSPIDOWN_REPLAY")
  if dir and dir ~= "" then
    R = require "jiospidown.replay"
    R.init({ dir = dir, own = o.own or {}, trace = o.trace or os.getenv("JIOSPIDOWN_REPLAY_TRACE"), clock = o.clock,
             hits = o.hits or os.getenv("JIOSPIDOWN_REPLAY_HITS") == "1" })
    M.replay = true
  else
    R, M.replay = nil, false
  end
  M.writes, M.written, M.writes_day = {}, 0, nil
  M.own = o.own or {}
  M.redirect(nil); M.acct_root = nil
  return M
end
function M.add_own(name, dir)
  M.own[name] = dir
  if R then
    local st = R.state(); st.own[#st.own + 1] = { name = name, path = (dir:gsub("/+$", "")) }
    table.sort(st.own, function(a, b) return #a.path > #b.path end)
  end
end
local function own(p) return not R or R.own(p) end

-- path redirection (store.lua's USB guard): files under REDIR.from live in REDIR.to for now
local REDIR
function M.redirect(from, to)
  if not from or not to then REDIR = nil; return end
  REDIR = { from = (from:gsub("/+$", "")), to = (to:gsub("/+$", "")) }
end
function M.redirected() return REDIR and REDIR.from, REDIR and REDIR.to end
local function rd(p)
  if REDIR and type(p) == "string" and (p == REDIR.from or p:sub(1, #REDIR.from + 1) == REDIR.from .. "/") then
    return REDIR.to .. p:sub(#REDIR.from + 1)
  end
  return p
end
M.rd = rd

------------------------------------------------------------------ clock
function M.now()
  if R then return R.now() end
  local s, us = nixio.gettimeofday(); return s + us / 1e6
end
function M.time() if R then return R.time() end; return os.time() end
-- os.date with the (possibly frozen) clock; os.time(table) is plain arithmetic and stays os.time
function M.date(fmt, t) return os.date(fmt, t or M.time()) end
function M.mktime(tbl) return os.time(tbl) end
function M.sleep(s)
  if R then return R.sleep(s) end
  nixio.nanosleep(math.floor(s), math.floor((s % 1) * 1e9))
end

------------------------------------------------------------------ files
local function account(p, n)
  local root = M.acct_root or M.own.DATA or (M.own.BASE and M.own.BASE .. "/data")
  if not root or p:sub(1, #root + 1) ~= root .. "/" then return end
  local class = p:sub(#root + 2):gsub("%d%d%d%d%-%d%d%-%d%d", "DAY"):gsub("%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d", "TS")
  local day = M.date("%Y-%m-%d")
  if M.writes_day ~= day then M.writes, M.written, M.writes_day = {}, 0, day end
  local e = M.writes[class] or { n = 0, b = 0 }; M.writes[class] = e
  e.n = e.n + 1; e.b = e.b + n; M.written = M.written + n
end

function M.open(p, mode)
  p = rd(p)
  if own(p) then return io_open(p, mode) end
  mode = mode or "r"
  if mode:find("[wa+]") then R.note("write-refused", p); return nil end
  local fp = R.fs(p); if not fp then return nil end
  return io_open(fp, mode)
end
function M.readf(p) local f = M.open(p, "r"); if not f then return nil end; local d = f:read("*a"); f:close(); return d end
-- count a write made by a helper (tar, a download) against the day's budget
function M.count_write(p, n) account(p, n or 0) end
function M.writef(p, d)
  p = rd(p)
  if not own(p) then R.note("write-refused", p); return false end
  local t = p .. ".tmp"; local f = io_open(t, "w"); if not f then return false end
  f:write(d); f:close(); os.rename(t, p); account(p, #d); return true
end
-- a file only its owner may read (keys, the setup code): created empty with umask 077 first, so
-- the content is never readable by others, not even briefly; then written and renamed in place
function M.writef_private(p, d)
  p = rd(p)
  if not own(p) then R.note("write-refused", p); return false end
  local t = p .. ".tmp"
  os_execute("umask 077 && rm -f '" .. t:gsub("'", "'\\''") .. "' && : > '" .. t:gsub("'", "'\\''") .. "'")
  local f = io_open(t, "w"); if not f then return false end
  f:write(d); f:close(); os.rename(t, p); account(p, #d); return true
end
function M.appendf(p, d)
  p = rd(p)
  if not own(p) then R.note("write-refused", p); return false end
  local f = io_open(p, "a"); if not f then return false end; f:write(d); f:close(); account(p, #d); return true
end
function M.touch(p) local f = M.open(p, "w"); if f then f:close(); return true end; return false end
function M.exists(p) local f = M.open(p, "r"); if f then f:close(); return true end; return false end
function M.has_bin(name)
  if type(name) ~= "string" or not name:match("^[%w%.%-_]+$") then return false end
  for _, d in ipairs({ "/usr/sbin", "/usr/bin", "/sbin", "/bin" }) do
    if M.exists(d .. "/" .. name) then return true end
  end
  return false
end
function M.boot_id()
  local s = M.readf("/proc/sys/kernel/random/boot_id")
  return s and s:gsub("%s+$", "") or "nobootid"
end
function M.remove(p) p = rd(p); if not own(p) then R.note("remove-refused", p); return nil end; return os.remove(p) end
function M.rename(a, b) a, b = rd(a), rd(b); if not (own(a) and own(b)) then R.note("rename-refused", a); return nil end; return os.rename(a, b) end

local function copy(st) if not st then return nil end; local c = {}; for k, v in pairs(st) do c[k] = v end; return c end
local function stat_with(f, p)
  if own(p) then
    local st = copy(f(p)); if st and R then st.mtime = R.time() end   -- replay: own files are "just written"
    return st
  end
  return R.stat(p, f)
end
function M.stat(p) return stat_with(fs.stat, rd(p)) end
function M.lstat(p) return stat_with(fs.lstat, rd(p)) end
-- seconds since p was modified, nil if it does not exist
function M.age(p) local st = M.stat(p); return st and (M.time() - st.mtime) or nil end
function M.readlink(p)
  if R and not own(rd(p)) then return R.readlink(rd(p), fs.readlink) end
  return fs.readlink(rd(p))
end
-- sorted names in a directory (like ls: no dot files), {} if missing
function M.ls(dir)
  dir = rd(dir)
  if R and not own(dir) then
    if dir == "/sys" or dir:sub(1, 5) == "/sys/" or dir == "/proc" or dir:sub(1, 6) == "/proc/" or dir == "/dev" or dir:sub(1, 5) == "/dev/" then
      return R.ls_dir(dir, fs.dir)
    end
    R.note("ls-refused", dir); return {}
  end
  local out = {}
  local it = fs.dir(dir); if not it then return out end
  for n in it do if n:sub(1, 1) ~= "." then out[#out + 1] = n end end
  table.sort(out)
  return out
end
-- total size of a tree in kB (busybox on some firmware has no du)
function M.dirkb(p)
  local tot = 0
  local function walk(d)
    local it = own(d) and fs.dir(d); if not it then return end
    for n in it do local x = fs.lstat(d .. "/" .. n); if x then if x.type == "dir" then walk(d .. "/" .. n) else tot = tot + (x.size or 0) end end end
  end
  walk(p); return math.floor(tot / 1024)
end
function M.mkdir(...) local l = {}; for i, d in ipairs({ ... }) do l[i] = rd(d) end; return M.exec("mkdir -p " .. table.concat(l, " ")) end
-- file system size of the mount holding p: { total, used, free } in bytes (free = available to
-- non-root, as df shows it), nil if p cannot be examined. Replay answers from `df -k <p>`.
function M.statvfs(p)
  if R then
    local tot, used, avail = R.sh("df -k " .. p):match("\n%S+%s+(%d+)%s+(%d+)%s+(%d+)")
    if not tot then return nil end
    return { total = tonumber(tot) * 1024, used = tonumber(used) * 1024, free = tonumber(avail) * 1024 }
  end
  local st = fs.statvfs(p)
  if not st then return nil end
  local fr = st.frsize or st.bsize or 0
  local has_inodes = st.files and st.files > 0
  return { total = st.blocks * fr, used = (st.blocks - st.bfree) * fr, free = st.bavail * fr,
           files = has_inodes and st.files or nil, favail = has_inodes and st.favail or nil }
end

function M.loadjson(p, def)
  local d = M.readf(p); local ok, v = pcall(jsonc.parse, d or ""); if ok and type(v) == "table" then return v end; return def
end

------------------------------------------------------------------ processes
-- command output; stderr dropped
function M.sh(c)
  if R then return R.sh(c .. " 2>/dev/null") end
  local f = io_popen(c .. " 2>/dev/null"); if not f then return "" end; local d = f:read("*a") or ""; f:close(); return d
end
-- command output, the command line used as given (it may redirect stderr itself)
function M.run(c)
  if R then return R.sh(c) end
  local p = io_popen(c); local out = p and p:read("*a") or ""; if p then p:close() end; return out
end
-- command output like run(c), but the command (and whatever it started) is killed after
-- `secs` seconds; returns the output so far and "timeout". No `timeout` binary: vendor busybox
-- builds lack it. Used for network commands that could otherwise hang the caller.
function M.run_for(c, secs)
  if R then return R.sh(c) end
  local r, w = nixio.pipe()
  if not r then return M.run(c) end
  local pid = nixio.fork()
  if pid == 0 then
    nixio.setsid()   -- its own process group: the kill below reaches the command's children
    r:close(); nixio.dup(w, nixio.stdout); w:close()
    nixio.exec("/bin/sh", "-c", c)
    os.exit(127)
  end
  w:close()
  if not pid then r:close(); return "", "fork" end
  local parts, why, deadline = {}, nil, M.now() + secs
  local ev = nixio.poll_flags("in", "hup", "err")
  while true do
    local left = deadline - M.now()
    if left <= 0 then why = "timeout"; nixio.kill(-pid, 9); nixio.kill(pid, 9); break end
    local n = nixio.poll({ { fd = r, events = ev } }, math.max(1, math.floor(left * 1000)))
    if n and n > 0 then
      local d = r:read(8192)
      if not d or d == "" then break end
      parts[#parts + 1] = d
    end
  end
  r:close()
  nixio.waitpid(pid)
  return table.concat(parts), why
end
function M.exec(c)
  -- `mkdir -p <dirs>` follows the redirect too (store.lua: never create dirs on a missing USB mount)
  if REDIR then local a = c:match("^mkdir %-p (.+)$"); if a then local l = {}; for d in a:gmatch("%S+") do l[#l + 1] = rd(d) end; c = "mkdir -p " .. table.concat(l, " ") end end
  if R then return R.exec(c) end; return os_execute(c)
end
-- replace this process with `interp script` (same pid, same environment): jiospidownd restarting
-- itself after setup, so procd and the tarball's pid file keep following it. Never in replay.
function M.reexec(interp, script)
  if R then return false end
  return nixio.execp(interp, script)
end
function M.kill(pid, sig) if R then return false end; return nixio.kill(pid, sig) end
function M.getpid() if R then return 4242 end; return nixio.getpid() end
-- the real user id (api.lua: 0 runs the write actions itself, anything else queues them)
function M.getuid() if R then return 0 end; return nixio.getuid() end

-- non-blocking reader on /dev/kmsg, positioned at the end; nil if unavailable
function M.kmsg()
  local fd
  if R then fd = R.kmsg() else fd = nixio.open("/dev/kmsg", nixio.open_flags("rdonly", "nonblock")) end
  if not fd then return nil end
  fd:seek(0, "end"); return fd
end
-- replay only: run fn(state) after every sleep (tests use it to script events)
function M.on_sleep(fn) if R then R.on_sleep(fn) end end
-- non-blocking UDP socket (IPv4); nil if it cannot be made
-- opts: { broadcast = bool, device = ifname }
function M.udp(opts)
  if R then return R.udp(opts) end
  local s = nixio.socket("inet", "dgram")
  if s and type(opts) == "table" and opts.broadcast then
    pcall(s.setopt, s, "socket", "broadcast", 1)
    if opts.device and tostring(opts.device) ~= "" then pcall(s.setopt, s, "socket", "bindtodevice", tostring(opts.device)) end
  end
  return s
end

-- non-blocking TCP handshake RTT in ms (for targets that drop ICMP), or nil
function M.tcp_rtt(host, port, timeout_s)
  if R or not host or host == "" then return nil end
  local is6 = tostring(host):find(":", 1, true) ~= nil
  local s = nixio.socket(is6 and "inet6" or "inet", "stream")
  if not s then return nil end
  pcall(s.setblocking, s, false)
  local t0 = M.now()
  s:connect(host, tonumber(port) or 443)
  local ev = nixio.poll_flags("out", "err", "hup")
  local n = nixio.poll({ { fd = s, events = ev } }, math.floor((timeout_s or 1.5) * 1000))
  local err = s:getsockopt("socket", "error")
  s:close()
  if n and n > 0 and err == 0 then
    return math.floor((M.now() - t0) * 10000 + 0.5) / 10
  end
  return nil
end

function M.tcp_open(host, port, timeout_s)
  if R or not host or host == "" then return nil, "replay" end
  local is6 = tostring(host):find(":", 1, true) ~= nil
  local s = nixio.socket(is6 and "inet6" or "inet", "stream")
  if not s then return nil, "socket" end
  local to = timeout_s or 3
  pcall(s.setopt, s, "socket", "rcvtimeo", to)
  pcall(s.setopt, s, "socket", "sndtimeo", to)
  pcall(s.setopt, s, "tcp", "nodelay", 1)
  local ok = s:connect(host, tonumber(port) or 8080)
  if not ok then s:close(); return nil, "connect" end
  return {
    fd = s,
    setblocking = function(_, b) return pcall(s.setblocking, s, b) end,
    send = function(_, d) return s:send(d) end,
    recv = function(_, n) return s:recv(n or 65536) end,
    close = function() return s:close() end,
  }
end

function M.poll_fds(items, timeout_ms)
  if R then return {} end
  local list = {}
  local rev = nixio.poll_flags("in", "hup", "err")
  local wev = nixio.poll_flags("out", "in", "hup", "err")
  for _, it in ipairs(items or {}) do
    if it.sock and it.sock.fd then
      list[#list + 1] = { fd = it.sock.fd, events = it.write and wev or rev, tag = it.tag }
    end
  end
  if #list == 0 then return {} end
  nixio.poll(list, timeout_ms or 50)
  local ready = {}
  local rmask = nixio.poll_flags("in")
  local wmask = nixio.poll_flags("out")
  local emask = nixio.poll_flags("err", "hup")
  for _, x in ipairs(list) do
    local revents = x.revents or 0
    if revents ~= 0 then
      ready[#ready + 1] = {
        tag = x.tag,
        readable = M.bit.band(revents, rmask) ~= 0,
        writable = M.bit.band(revents, wmask) ~= 0,
        err = M.bit.band(revents, emask) ~= 0,
      }
    end
  end
  return ready
end

------------------------------------------------------------------ ubus / uci (shell-out; cached per call site by callers)
function M.ubus(obj, method, args)
  local c = "ubus call " .. obj .. " " .. method
  if args then c = c .. " '" .. jsonc.stringify(args):gsub("'", "'\\''") .. "'" end
  local out = M.sh(c)
  if out == "" then return nil end
  local ok, v = pcall(jsonc.parse, out)
  return ok and v or nil
end
function M.uci_show(config) return M.sh("uci -q show " .. config) end

------------------------------------------------------------------ http (plain, local services)
-- http(url, { method, headers = { [name] = value }, body, timeout }) -> status, body, headers
--   or nil, reason. http:// only; the body is read to the end (Connection: close), chunked
--   transfer encoding is decoded. Replay answers from <fixture>/http/<mangled "METHOD url">
--   (the response body; status 200) and refuses everything else.
local function dechunk(b)
  local out, i = {}, 1
  while true do
    local hex, e = b:match("^(%x+)[^\r\n]*\r\n()", i)
    if not hex then break end
    local n = tonumber(hex, 16)
    if n == 0 then break end
    out[#out + 1] = b:sub(e, e + n - 1); i = e + n + 2
  end
  return table.concat(out)
end
function M.http(url, o)
  o = o or {}
  local method = o.method or (o.body and "POST" or "GET")
  local host, port, path = tostring(url):match("^http://([%w%.%-]+):?(%d*)(/?.*)$")
  if not host and tostring(url):match("^http://%[") then host, port, path = url:match("^http://%[([%x:]+)%]:?(%d*)(/?.*)$") end
  if not host then return nil, "bad_url" end
  if path == "" then path = "/" end
  if R then
    local p = R.http(method, url, o.body)
    if not p then return nil, "refused" end
    local f = io_open(p, "rb"); local d = f and f:read("*a") or ""; if f then f:close() end
    return 200, d, {}
  end
  local s = nixio.socket(host:find(":") and "inet6" or "inet", "stream")
  if not s then return nil, "socket" end
  local to = o.timeout or 5
  s:setopt("socket", "rcvtimeo", to); s:setopt("socket", "sndtimeo", to)
  local ok = s:connect(host, tonumber(port) or 80)
  if not ok then s:close(); return nil, "refused" end
  local h = { method .. " " .. path .. " HTTP/1.1", "Host: " .. host .. (port ~= "" and (":" .. port) or ""), "Connection: close",
              "User-Agent: jiospidown" }
  for k, v in pairs(o.headers or {}) do h[#h + 1] = k .. ": " .. v end
  if o.body then h[#h + 1] = "Content-Length: " .. #o.body end
  local req = table.concat(h, "\r\n") .. "\r\n\r\n" .. (o.body or "")
  if not s:writeall(req) then s:close(); return nil, "send" end
  local parts = {}
  while true do
    local d = s:read(8192)
    if not d or d == "" then break end
    parts[#parts + 1] = d
  end
  s:close()
  local raw = table.concat(parts)
  local head, body = raw:match("^(.-)\r\n\r\n(.*)$")
  if not head then return nil, raw == "" and "no_answer" or "bad_answer" end
  local status = tonumber(head:match("^HTTP/%d%.%d (%d+)") or "")
  local hdr = {}
  for k, v in head:gmatch("\n([^:\r\n]+):%s*([^\r\n]*)") do hdr[k:lower()] = v end
  if (hdr["transfer-encoding"] or ""):lower():find("chunked", 1, true) then body = dechunk(body) end
  return status, body, hdr
end

return M
