#!/usr/bin/lua
-- Test-only stand-in for busybox tcpsvd, which the OpenWrt test images' busybox lacks (the Airtel
-- firmware has it). dev/openwrt-test/smoke-tarball.sh links it as `tcpsvd` into its Airtel-like PATH.
--   tcpsvd [-c N] [-C N] [-b N] [-v] HOST PORT PROG ARGS...
-- One child per connection with the socket on stdin/stdout, like the real one. Like the Airtel
-- build, it sets no TCPREMOTEIP environment (httpd.lua then finds the peer in /proc/net/tcp).
-- The connection limits are accepted and ignored.
local nixio = require "nixio"
local a = { ... }
local i = 1
while a[i] and a[i]:sub(1, 1) == "-" do i = i + ((a[i] == "-c" or a[i] == "-C" or a[i] == "-b") and 2 or 1) end
local host, port = a[i], tonumber(a[i + 1])
local prog = {}
for j = i + 2, #a do prog[#prog + 1] = a[j] end
if not port or not prog[1] then io.stderr:write("usage: tcpsvd [opts] HOST PORT PROG ARGS...\n"); os.exit(2) end
local s = assert(nixio.bind(host == "0" and "0.0.0.0" or host, port, "inet", "stream"))
assert(s:listen(16))
while true do
  local c = s:accept()
  if c then
    local pid = nixio.fork()
    if pid == 0 then
      s:close()
      nixio.dup(c, nixio.stdin); nixio.dup(c, nixio.stdout)
      c:close()
      nixio.execp(prog[1], unpack(prog, 2))
      os.exit(127)
    end
    c:close()
  end
  while nixio.waitpid(nil, "nohang") do end
end
