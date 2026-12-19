-- analytics/speedtest: userspace Ookla multi-stream TCP speedtest + SQM Peak Utilization %.
-- Speaks the speedtest.net plain-TCP socket protocol (HI -> HELLO, PING -> PONG,
-- DOWNLOAD <bytes>, UPLOAD <bytes> 0\n...) across 4 parallel sockets via sys.tcp_open /
-- sys.poll_fds, writes progress to <run>/speedtest.json (0 flash writes during test) and
-- persists completed run history (max 30) once to <data>/speedtest.json.
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local r1, floor, max, min = U.r1, math.floor, math.max, math.min
local unpack_t = table.unpack or unpack

local M = { REQ_BYTES = 25000000, CHUNK = 32768, STREAMS = 4, PHASE_S = 8 }

local function median(a)
  if #a == 0 then return nil end
  local s = {}; for i, v in ipairs(a) do s[i] = v end; table.sort(s)
  local n = #s
  return (n % 2 == 1) and s[(n + 1) / 2] or (s[n / 2] + s[n / 2 + 1]) / 2
end

function M.latency_stats(rtts)
  if type(rtts) ~= "table" or #rtts == 0 then return { latency = nil, jitter = nil, min = nil } end
  local j = 0
  for i = 2, #rtts do j = j + math.abs(rtts[i] - rtts[i - 1]) end
  return {
    latency = r1(median(rtts)),
    jitter = #rtts > 1 and r1(j / (#rtts - 1)) or 0,
    min = r1(math.min(unpack_t(rtts))),
  }
end

-- Trim the first 20% of elapsed time (TCP slow-start ramp) from cumulative [[ms, bytes], ...]
function M.trimmed_mbps(samples)
  if type(samples) ~= "table" or #samples < 2 then return nil end
  local last = samples[#samples]
  local tot_ms, tot_b = last[1] or 0, last[2] or 0
  if tot_ms <= 0 or tot_b <= 0 then return 0 end
  local cutoff = tot_ms * 0.2
  local s0 = samples[1]
  for _, x in ipairs(samples) do
    if (x[1] or 0) <= cutoff then s0 = x else break end
  end
  local dm = tot_ms - (s0[1] or 0)
  local db = tot_b - (s0[2] or 0)
  if dm < 200 or db <= 0 then return r1(tot_b * 8 / tot_ms / 1000) end
  return r1(db * 8 / dm / 1000)
end

-- MAC-seeded cron minute jitter (0..lim-1) to avoid global midnight thundering herd
function M.mac_spread(seed_mac, lim)
  local h = 0
  for c in tostring(seed_mac or "00"):gmatch(".") do h = (h * 33 + c:byte()) % 65536 end
  return h % (lim or 60)
end

-- SQM peak utilization (%) against configured CAKE/SQM cap or latest speedtest capacity
function M.sqm_peak_pct(peak_bps, capacity_mbps)
  local cap = tonumber(capacity_mbps)
  local pk = tonumber(peak_bps)
  if not cap or cap <= 0 or not pk or pk < 0 then return nil end
  return r1(min(100, (pk / 1e6) * 100 / cap))
end

function M.parse_servers(text)
  local ok, l = pcall(sys.json.parse, text or "")
  if not ok or type(l) ~= "table" then return {} end
  local out = {}
  for _, s in ipairs(l) do
    if type(s) == "table" and tostring(s.host or ""):match("^[A-Za-z0-9%.%-]+:%d+$") then
      out[#out + 1] = {
        id = tostring(s.id or ""), host = s.host, name = s.name,
        sponsor = s.sponsor, country = s.country, distance = tonumber(s.distance),
      }
    end
  end
  return out
end

function M.sqm_capacity()
  local u = sys.uci_show("sqm")
  if not u or u == "" then return nil end
  local en = u:match("%.enabled='1'") ~= nil
  local dl = tonumber(u:match("%.download='(%d+)'") or "")
  local ul = tonumber(u:match("%.upload='(%d+)'") or "")
  return { enabled = en, down_mbps = dl and r1(dl / 1000) or nil, up_mbps = ul and r1(ul / 1000) or nil }
end

local function fetch_servers()
  local txt = sys.run_for("uclient-fetch -qO- 'https://www.speedtest.net/api/js/servers?engine=js&limit=8' 2>/dev/null || curl -sf --max-time 6 'https://www.speedtest.net/api/js/servers?engine=js&limit=8' 2>/dev/null", 8)
  return M.parse_servers(txt)
end

local function read_line(sock, tmo_s)
  local buf, deadline = "", sys.now() + (tmo_s or 3)
  while sys.now() < deadline do
    local ev = sys.poll_fds({ { sock = sock, tag = 1 } }, 100)
    if ev[1] and ev[1].readable then
      local d = sock:recv(4096)
      if not d or d == "" then return nil end
      buf = buf .. d
      local nl = buf:find("\n", 1, true)
      if nl then return (buf:sub(1, nl - 1):gsub("\r$", "")) end
    end
  end
  return nil
end

local function run_phase(kind, conns, dur_s, progress_cb)
  local t0 = sys.now()
  local deadline = t0 + dur_s
  local samples, total, next_s = { { 0, 0 } }, 0, t0 + 0.25
  local payload = kind == "up" and string.rep("0123456789abcdef", M.CHUNK / 16) or nil
  local st = {}
  for i, s in ipairs(conns) do
    s:setblocking(false)
    local item = { sock = s, rem = 0, dead = false }
    if kind == "down" then
      local ok = s:send("DOWNLOAD " .. M.REQ_BYTES .. "\nDOWNLOAD " .. M.REQ_BYTES .. "\n")
      if ok then item.rem = M.REQ_BYTES * 2 else item.dead = true end
    else
      local ok = s:send("UPLOAD " .. M.REQ_BYTES .. " 0\n")
      if ok then item.rem = M.REQ_BYTES - 32 else item.dead = true end
    end
    st[i] = item
  end
  while sys.now() < deadline do
    local live = {}
    for i, c in ipairs(st) do if not c.dead then live[#live + 1] = { sock = c.sock, tag = i, write = (kind == "up") } end end
    if #live == 0 then break end
    local ready = sys.poll_fds(live, 150)
    for _, r in ipairs(ready) do
      local c = st[r.tag]
      if r.err and not r.readable then c.dead = true
      elseif kind == "down" and r.readable then
        for _ = 1, 8 do
          local d = c.sock:recv(65536)
          if not d then break elseif d == "" then c.dead = true; break end
          total = total + #d; c.rem = c.rem - #d
          if c.rem < M.REQ_BYTES then
            if c.sock:send("DOWNLOAD " .. M.REQ_BYTES .. "\n") then c.rem = c.rem + M.REQ_BYTES end
          end
        end
      elseif kind == "up" and r.writable then
        for _ = 1, 4 do
          local w = c.sock:send(payload)
          if not w or w <= 0 then break end
          total = total + w; c.rem = c.rem - w
          if c.rem < M.CHUNK then
            if c.sock:send("\nUPLOAD " .. M.REQ_BYTES .. " 0\n") then c.rem = c.rem + M.REQ_BYTES end
          end
        end
      end
    end
    local nowt = sys.now()
    if nowt >= next_s then
      samples[#samples + 1] = { floor((nowt - t0) * 1000), total }
      next_s = nowt + 0.25
      if progress_cb then progress_cb(M.trimmed_mbps(samples)) end
    end
  end
  samples[#samples + 1] = { floor(max(1, (sys.now() - t0) * 1000)), total }
  return M.trimmed_mbps(samples) or 0
end

function M.status(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local RUN = ctx.run or cfg.run_dir or "/tmp/jiospidown"
  local DATA = ctx.data or cfg.data_dir or ((ctx.base or ".") .. "/data")
  local live = sys.loadjson(RUN .. "/speedtest.json", nil)
  local hist = sys.loadjson(DATA .. "/speedtest.json", {})
  if type(hist) ~= "table" then hist = {} end
  return {
    live = live, last = hist[#hist], history = hist, sqm = M.sqm_capacity(),
  }
end

M.KINDS = {
  st_host = function(v)
    if type(v) == "string" and v:match("^[A-Za-z0-9%.%-]+:%d+$") then return v end
    return nil, "host"
  end,
}

M.COMMANDS = {
  speedtest_start = { args = { server_host = "st_host?" }, background = "speedtest" },
}

function M.handlers(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local RUN = ctx.run or cfg.run_dir or "/tmp/jiospidown"
  local DATA = ctx.data or cfg.data_dir or ((ctx.base or ".") .. "/data")
  local H = {}

  function H.speedtest_start(a)
    local function wlive(st) sys.writef(RUN .. "/speedtest.json", sys.json.stringify(st)) end
    local job = { state = "running", phase = "servers", started = sys.time(), updated = sys.time() }
    wlive(job)
    local srv
    if a.server_host then srv = { host = a.server_host, name = a.server_host }
    else
      local list = fetch_servers()
      for _, s in ipairs(list) do
        local host, port = s.host:match("^([^:]+):(%d+)$")
        local c = sys.tcp_open(host, tonumber(port), 2)
        if c then
          c:send("HI\n")
          local hello = read_line(c, 2)
          c:close()
          if hello and hello:match("^HELLO ") then srv = s; break end
        end
      end
    end
    if not srv then
      job.state = "failed"; job.error = "no_reachable_server"; wlive(job); return nil, "no_reachable_server"
    end
    local host, port = srv.host:match("^([^:]+):(%d+)$")
    job.server = srv.sponsor and (srv.sponsor .. " (" .. (srv.name or host) .. ")") or srv.host
    job.phase = "ping"; wlive(job)
    local conns = {}
    for i = 1, M.STREAMS do
      local c = sys.tcp_open(host, tonumber(port), 3)
      if c then c:send("HI\n"); if read_line(c, 2) then conns[#conns + 1] = c else c:close() end end
    end
    if #conns == 0 then job.state = "failed"; job.error = "connect_failed"; wlive(job); return nil, "connect_failed" end

    local rtts = {}
    for i = 1, 5 do
      local t0 = sys.now()
      conns[1]:send("PING " .. floor(t0 * 1000) .. "\n")
      local rep = read_line(conns[1], 1.5)
      if rep and rep:match("^PONG ") then rtts[#rtts + 1] = (sys.now() - t0) * 1000 end
    end
    local ls = M.latency_stats(rtts)
    job.ping_ms, job.jitter_ms = ls.latency, ls.jitter

    job.phase = "download"; wlive(job)
    job.down_mbps = run_phase("down", conns, M.PHASE_S, function(m) job.down_mbps = m; job.updated = sys.time(); wlive(job) end)
    for _, c in ipairs(conns) do c:close() end

    conns = {}
    for i = 1, M.STREAMS do
      local c = sys.tcp_open(host, tonumber(port), 3)
      if c then c:send("HI\n"); if read_line(c, 2) then conns[#conns + 1] = c else c:close() end end
    end
    job.phase = "upload"; wlive(job)
    if #conns > 0 then
      job.up_mbps = run_phase("up", conns, M.PHASE_S, function(m) job.up_mbps = m; job.updated = sys.time(); wlive(job) end)
      for _, c in ipairs(conns) do c:close() end
    end

    job.state = "done"; job.phase = "done"; job.finished = sys.time(); wlive(job)
    local hist = sys.loadjson(DATA .. "/speedtest.json", {}); if type(hist) ~= "table" then hist = {} end
    hist[#hist + 1] = { ts = job.finished, server = job.server, ping_ms = job.ping_ms, jitter_ms = job.jitter_ms, down_mbps = job.down_mbps, up_mbps = job.up_mbps }
    while #hist > 30 do table.remove(hist, 1) end
    sys.writef(DATA .. "/speedtest.json", sys.json.stringify(hist))
    return job
  end

  return H
end

return M
