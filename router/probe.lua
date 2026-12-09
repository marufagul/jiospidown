#!/usr/bin/lua
-- jiospidown server probe (run by jiospidownd.lua, one at a time, in the background):
--   lua probe.lua <ip>
-- Times a TCP connect to port 80 (443 if 80 is closed) and, on 80, sends one bare HTTP
-- request so CDN edges can name their site (Cloudflare CF-RAY, CloudFront X-Amz-Cf-Pop,
-- Fastly X-Served-By). Prints "TC <seconds>" (0 = no connection) and the response headers.
-- Some vendor firmware has a broken curl and busybox nc can't time out, hence nixio
-- (a standalone helper, like httpd.lua).
local nixio = require "nixio"
local ip = arg[1] or ""
if not (ip:match("^%d+%.%d+%.%d+%.%d+$") or ip:match("^[%x:]+$")) then os.exit(1) end
local fam = ip:find(":", 1, true) and "inet6" or "inet"
local function now() local s, us = nixio.gettimeofday(); return s + us / 1e6 end

local function try(port)
  local s = nixio.socket(fam, "stream"); if not s then return nil end
  s:setblocking(false)
  local t0 = now()
  local ok, code = s:connect(ip, port)
  if not ok and code ~= nixio.const.EINPROGRESS then s:close(); return nil end
  if not ok then
    local r = nixio.poll({ { fd = s, events = nixio.poll_flags("out") } }, 3000)
    if not r or r < 1 then s:close(); return nil end
    local err = s:getopt("socket", "error")
    if err and err ~= 0 then s:close(); return nil end
  end
  return s, now() - t0
end

local s, tc, port = try(80); port = 80
if not s then s, tc = try(443); port = 443 end
io.write("\nTC ", string.format("%.6f", tc or 0), "\n")
if s and port == 80 then
  local host = fam == "inet6" and ("[" .. ip .. "]") or ip
  s:send("HEAD / HTTP/1.1\r\nHost: " .. host .. "\r\nUser-Agent: jiospidown\r\nConnection: close\r\n\r\n")
  local buf, deadline = "", now() + 3
  while #buf < 4096 and not buf:find("\r\n\r\n", 1, true) and now() < deadline do
    local r = nixio.poll({ { fd = s, events = nixio.poll_flags("in") } }, 500)
    if r and r > 0 then local d = s:recv(4096 - #buf); if not d or d == "" then break end; buf = buf .. d end
  end
  io.write(buf:match("^(.-)\r\n\r\n") or buf, "\n")
end
if s then s:close() end
