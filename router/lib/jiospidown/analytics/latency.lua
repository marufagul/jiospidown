-- analytics/latency: adaptive ICMP -> TCP-443 handshake latency monitor with jitter & loss.
-- Tracks consecutive silent ICMP cycles per host and automatically switches to non-blocking
-- TCP port-443 SYN->SYN-ACK RTT measurement after SILENT_LIMIT silent cycles, re-trying ICMP
-- every RETRY_ICMP cycles.
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local r1 = U.r1

local M = { SILENT_LIMIT = 3, RETRY_ICMP = 30 }

function M.cycle_stats(rtts, method, t)
  local ok, sum, jit = {}, 0, 0
  for _, v in ipairs(rtts or {}) do
    if v ~= nil then
      ok[#ok + 1] = v
      sum = sum + v
      if #ok > 1 then jit = jit + math.abs(ok[#ok] - ok[#ok - 1]) end
    end
  end
  local n = #ok
  local sent = #(rtts or {})
  return {
    t = t or sys.time(),
    avg = n > 0 and r1(sum / n) or nil,
    min = n > 0 and r1(math.min(table.unpack and table.unpack(ok) or unpack(ok))) or nil,
    max = n > 0 and r1(math.max(table.unpack and table.unpack(ok) or unpack(ok))) or nil,
    jit = n > 1 and r1(jit / (n - 1)) or nil,
    sent = sent, lost = sent - n, method = method,
  }
end

-- st = { silent = n, method = "icmp" | "tcp", skip = n } (mutated in place)
function M.probe_host(host, ping_fn, st, tcp_fn)
  st = st or { silent = 0, method = "icmp", skip = 0 }
  tcp_fn = tcp_fn or sys.tcp_rtt
  if st.method == "tcp" then
    st.skip = (st.skip or 0) + 1
    if st.skip >= M.RETRY_ICMP then
      st.skip = 0
      local v = ping_fn and ping_fn(host)
      if v then st.method = "icmp"; st.silent = 0; return v, "icmp" end
    end
    local tv = tcp_fn(host, 443, 1.5)
    return tv, "tcp"
  end
  local v = ping_fn and ping_fn(host)
  if v then st.silent = 0; return v, "icmp" end
  st.silent = (st.silent or 0) + 1
  if st.silent >= M.SILENT_LIMIT then
    st.method = "tcp"; st.skip = 0
    local tv = tcp_fn(host, 443, 1.5)
    if tv then return tv, "tcp" end
  end
  return nil, "icmp"
end

return M
