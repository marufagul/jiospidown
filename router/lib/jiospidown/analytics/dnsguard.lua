-- analytics/dnsguard: self-healing local DNS watchdog.
-- Probes local resolver (127.0.0.1:53) with non-cacheable A queries; after consecutive
-- failures writes a temporary dnsmasq fallback conf-dir file and restores automatically once
-- the primary resolver/DoT recovers twice cleanly.
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"

local M = { CONF_NAME = "jiospidown-dnsfallback.conf", FAIL_THRESH = 2, RECOVER_THRESH = 2 }
M.state = { ok = nil, rtt_ms = nil, fails = 0, recoveries = 0, fallback = false, last_check = nil }

local function u16be(n) return string.char(math.floor(n / 256) % 256, n % 256) end

function M.build_query(domain, txid)
  txid = (txid or math.random(1, 65535)) % 65536
  -- standard recursive query, 1 question, A (1), IN (1)
  local hdr = u16be(txid) .. "\1\0" .. u16be(1) .. u16be(0) .. u16be(0) .. u16be(0)
  local labels = {}
  for part in tostring(domain or "example.com"):gmatch("[^%.]+") do
    if #part > 0 and #part < 64 then labels[#labels + 1] = string.char(#part) .. part end
  end
  return hdr .. table.concat(labels) .. "\0" .. u16be(1) .. u16be(1), txid
end

function M.parse_reply(pkt, expected_txid)
  if type(pkt) ~= "string" or #pkt < 12 then return false, "short" end
  local id = pkt:byte(1) * 256 + pkt:byte(2)
  if expected_txid and id ~= expected_txid then return false, "txid" end
  local flags1, flags2 = pkt:byte(3), pkt:byte(4)
  if math.floor(flags1 / 128) % 2 ~= 1 then return false, "not_reply" end
  local rcode = flags2 % 16
  -- NXDOMAIN (3) and NOERROR (0) both prove upstream resolver answered; SERVFAIL (2)/REFUSED (5) fail
  if rcode == 0 or rcode == 3 then return true, nil, rcode end
  return false, "rcode_" .. rcode, rcode
end

function M.probe(ip, port, domain)
  local s = sys.udp()
  if not s then return nil, nil, "no_socket" end
  pcall(s.setblocking, s, false)
  local pkt, txid = M.build_query(domain or ("jg" .. (sys.time() % 100000) .. ".example.com"))
  local t0 = sys.now()
  local ok_s = s:sendto(pkt, ip or "127.0.0.1", port or 53)
  if not ok_s then s:close(); return false, nil, "send_failed" end
  local rep = nil
  if sys.poll_fds then
    local ready = sys.poll_fds({ { sock = { fd = s }, tag = "dns" } }, 800)
    if ready and ready[1] and ready[1].readable then
      rep = s:recvfrom(512)
    end
  end
  local rtt = U.r1((sys.now() - t0) * 1000)
  s:close()
  if not rep then return false, rtt, "timeout" end
  local ok, why = M.parse_reply(rep, txid)
  return ok, rtt, why
end

local function find_confdir()
  local u = sys.uci_show("dhcp")
  local d = u:match("%.confdir='([^']+)'")
  if d and sys.exists(d) then return d end
  for _, n in ipairs(sys.ls("/tmp")) do
    if n:match("^dnsmasq%.cfg.*%.d$") or n == "dnsmasq.d" then return "/tmp/" .. n end
  end
  return nil
end

local function fallback_path()
  local d = find_confdir()
  return d and (d .. "/" .. M.CONF_NAME) or nil
end

function M.set_fallback(enable, servers)
  local p = fallback_path()
  if not p then return false, "no_confdir" end
  if enable then
    local list = servers or { "1.1.1.1", "8.8.8.8", "9.9.9.9" }
    local out = { "# temporary jiospidown DNS fallback" }
    for _, ip in ipairs(list) do out[#out + 1] = "server=" .. ip end
    sys.writef(p, table.concat(out, "\n") .. "\n")
    sys.exec("/etc/init.d/dnsmasq reload >/dev/null 2>&1 || killall -HUP dnsmasq >/dev/null 2>&1")
    M.state.fallback = true
  elseif sys.exists(p) then
    sys.remove(p)
    sys.exec("/etc/init.d/dnsmasq reload >/dev/null 2>&1 || killall -HUP dnsmasq >/dev/null 2>&1")
    M.state.fallback = false
  end
  return true
end

function M.watchdog_step(t, cfg, E)
  cfg = cfg or {}
  local ok, rtt, why = M.probe("127.0.0.1", 53)
  M.state.last_check = math.floor(t or sys.time())
  M.state.rtt_ms = rtt
  if ok then
    M.state.ok = true; M.state.fails = 0
    if M.state.fallback then
      M.state.recoveries = M.state.recoveries + 1
      if M.state.recoveries >= M.RECOVER_THRESH and cfg.dnsguard == true then
        M.set_fallback(false)
        M.state.recoveries = 0
        if E then E("router", "dns", "Primary local DNS recovered; removed fallback servers.") end
      end
    end
  elseif ok == false then
    M.state.ok = false; M.state.recoveries = 0
    M.state.fails = M.state.fails + 1
    if cfg.dnsguard == true and not M.state.fallback and M.state.fails >= M.FAIL_THRESH then
      if M.set_fallback(true) and E then
        E("router", "dns", "Local DNS stopped answering (" .. tostring(why) .. "); temporary fallback servers enabled.")
      end
    end
  end
  return M.state
end

function M.status()
  return {
    ok = M.state.ok,
    rtt_ms = M.state.rtt_ms,
    fails = M.state.fails or 0,
    recoveries = M.state.recoveries or 0,
    fallback = M.state.fallback == true,
    last_check = M.state.last_check,
  }
end

return M
