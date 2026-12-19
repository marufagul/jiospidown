-- sync/metrics: the pull sink (plan 17.5). GET /api/x?op=metrics with "Authorization: Bearer
-- <token>" answers Prometheus text format 0.0.4, built from the collector's last state document
-- (<run>/state.json) and the queue status (<run>/sync.json). Totals only, whatever level the
-- sink is set to: router, WAN, radio and jiospidown's own figures. No series is labelled with a
-- MAC, IP address, device or host name, SSID or domain. The token is the metrics sink's
-- token_file; without an enabled metrics sink the endpoint answers 404.
-- Public:
--   render(state, sync, info) -> text
--   check(cfg, auth_header) -> true | nil, status, why      (api.lua)
--   CONTENT_TYPE
local sys = require "jiospidown.sys"
local SINKS = require "jiospidown.sync.sinks"
local SHA = require "jiospidown.sync.sha256"

local M = { CONTENT_TYPE = "text/plain; version=0.0.4; charset=utf-8" }

local function esc(v) return tostring(v):gsub("\\", "\\\\"):gsub("\n", "\\n"):gsub('"', '\\"') end
local function num(v)
  if type(v) == "boolean" then return v and "1" or "0" end
  v = tonumber(v)
  if not v or v ~= v then return nil end
  if v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%.0f", v) end
  return string.format("%.6g", v)
end

function M.render(st, sy, info, rt)
  st, sy, info = st or {}, sy or {}, info or {}
  local out, done = {}, {}
  local function m(name, typ, help, value, labels)
    local v = num(value)
    if not v then return end
    if not done[name] then
      out[#out + 1] = "# HELP " .. name .. " " .. help
      out[#out + 1] = "# TYPE " .. name .. " " .. typ
      done[name] = true
    end
    local l = ""
    if labels then
      local ks, parts = {}, {}
      for k in pairs(labels) do ks[#ks + 1] = k end
      table.sort(ks)
      for _, k in ipairs(ks) do parts[#parts + 1] = k .. '="' .. esc(labels[k]) .. '"' end
      l = "{" .. table.concat(parts, ",") .. "}"
    end
    out[#out + 1] = name .. l .. " " .. v
  end
  local r, w = type(st.router) == "table" and st.router or {}, type(st.wan) == "table" and st.wan or {}
  m("jiospidown_up", "gauge", "1 when the collector's state document is readable.", st.ts and 1 or 0)
  m("jiospidown_info", "gauge", "jiospidown and router identity.", 1, { router = info.router_id or "", model = r.model or "", firmware = r.firmware or "", version = info.version or "" })
  if st.ts then m("jiospidown_state_age_seconds", "gauge", "Seconds since the collector wrote its state.", math.max(0, (info.now or sys.time()) - st.ts)) end
  m("jiospidown_cpu_percent", "gauge", "Router CPU use.", r.cpu_pct)
  m("jiospidown_temperature_celsius", "gauge", "Highest router thermal sensor.", r.temp_c or (rt and rt.thermal and rt.thermal.max_c))
  m("jiospidown_load1", "gauge", "One-minute load average.", r.load1)
  m("jiospidown_memory_total_bytes", "gauge", "Router memory.", r.mem_total_bytes)
  m("jiospidown_memory_available_bytes", "gauge", "Router memory available.", r.mem_avail_bytes)
  m("jiospidown_swap_total_bytes", "gauge", "Router swap total.", r.swap_total_bytes)
  m("jiospidown_swap_used_bytes", "gauge", "Router swap used.", r.swap_used_bytes)
  m("jiospidown_uptime_seconds", "gauge", "Router uptime.", r.uptime_s)
  local ct = type(r.conntrack) == "table" and r.conntrack or {}
  m("jiospidown_connections", "gauge", "Tracked connections.", ct.count)
  m("jiospidown_connections_max", "gauge", "Connection tracking table size.", ct.max)
  if ct.hw ~= nil then m("jiospidown_connections_offloaded", "gauge", "Offloaded conntrack flows.", ct.hw, { mode = "hardware" }) end
  if ct.sw ~= nil then m("jiospidown_connections_offloaded", "gauge", "Offloaded conntrack flows.", ct.sw, { mode = "software" }) end
  if type(rt) == "table" then
    if type(rt.cpu) == "table" then m("jiospidown_cpu_softirq_percent", "gauge", "CPU time spent in software interrupts.", rt.cpu.sirq_pct) end
    if type(rt.softnet) == "table" then
      m("jiospidown_softnet_dropped_total", "counter", "Kernel softnet RX dropped packets.", rt.softnet.dropped)
      m("jiospidown_softnet_squeezed_total", "counter", "Kernel softnet NAPI time_squeeze events.", rt.softnet.squeezed)
    end
    for _, u in ipairs(type(rt.flash) == "table" and type(rt.flash.ubis) == "table" and rt.flash.ubis or {}) do
      m("jiospidown_ubi_max_erase_count", "gauge", "Maximum PEB erase count per UBI device.", u.max_ec, { ubi = u.id or "" })
      m("jiospidown_ubi_bad_pebs", "gauge", "Bad physical eraseblocks per UBI device.", u.bad_pebs, { ubi = u.id or "" })
    end
  end
  m("jiospidown_wan_up", "gauge", "1 when the internet connection is up.", w.up)
  m("jiospidown_wan_receive_bits_per_second", "gauge", "WAN download rate.", w.down_bps)
  m("jiospidown_wan_transmit_bits_per_second", "gauge", "WAN upload rate.", w.up_bps)
  m("jiospidown_wan_receive_bytes_today", "gauge", "WAN bytes received since midnight.", w.today_rx_bytes)
  m("jiospidown_wan_transmit_bytes_today", "gauge", "WAN bytes sent since midnight.", w.today_tx_bytes)
  for k, v in pairs(type(w.latency_ms) == "table" and w.latency_ms or {}) do
    m("jiospidown_latency_milliseconds", "gauge", "Round-trip time to a reference host.", v, { target = k })
  end
  local wifi, wired, total = 0, 0, 0
  for _, d in ipairs(type(st.devices) == "table" and st.devices or {}) do
    total = total + 1
    local t = type(d.link) == "table" and d.link.type
    if t == "wifi" then wifi = wifi + 1 elseif t == "wired" then wired = wired + 1 end
  end
  if type(st.devices) == "table" then
    m("jiospidown_clients", "gauge", "Devices online.", total)
    m("jiospidown_clients_by_link", "gauge", "Devices online by link type.", wifi, { link = "wifi" })
    m("jiospidown_clients_by_link", "gauge", "Devices online by link type.", wired, { link = "wired" })
  end
  for _, rd in ipairs(type(st.radios) == "table" and st.radios or {}) do
    local n = 0
    for _, b in ipairs(type(rd.bss) == "table" and rd.bss or {}) do n = n + (tonumber(b.stations) or 0) end
    local lb = { radio = rd.id or "", band = rd.band or "" }
    m("jiospidown_radio_stations", "gauge", "Wi-Fi stations per radio.", n, lb)
    m("jiospidown_radio_channel", "gauge", "Wi-Fi channel per radio.", rd.channel, lb)
    m("jiospidown_radio_txpower_dbm", "gauge", "Wi-Fi transmit power per radio.", rd.txpower_dbm, lb)
  end
  local self = type(r.self) == "table" and r.self or {}
  m("jiospidown_collector_rss_bytes", "gauge", "Memory used by the jiospidown collector.", self.collector_rss_bytes)
  m("jiospidown_written_today_bytes", "gauge", "Bytes jiospidown wrote to storage today.", self.written_today_bytes)
  m("jiospidown_data_bytes", "gauge", "Size of jiospidown's history on storage.", self.data_bytes)
  for _, s in ipairs(type(sy.sinks) == "table" and sy.sinks or {}) do
    local lb = { sink = s.id or "", type = s.type or "" }
    m("jiospidown_sync_queued_rows", "gauge", "Rows waiting for a cloud sync destination.", s.queued_rows, lb)
    m("jiospidown_sync_queued_batches", "gauge", "Batches waiting in a destination's outbox.", s.queued_batches, lb)
    m("jiospidown_sync_dropped_rows_total", "counter", "Rows dropped from the queue since the collector started.", s.dropped or 0, lb)
    if s.last_ok then m("jiospidown_sync_last_success_timestamp_seconds", "gauge", "Last successful upload.", s.last_ok, lb) end
    m("jiospidown_sync_failing", "gauge", "1 while uploads to a destination are failing.", (s.err and (s.fails or 0) > 0) and 1 or 0, lb)
  end
  return table.concat(out, "\n") .. "\n"
end

-- the bearer token of the enabled metrics sink
function M.check(cfg, auth)
  local s
  for _, x in ipairs(SINKS.list(cfg)) do if x.type == "metrics" and x.enabled then s = x; break end end
  if not s then return nil, "404 Not Found", "metrics are off (Settings → Cloud sync)" end
  local want = SINKS.read_token(s)
  if not want then return nil, "503 Service Unavailable", "no token file" end
  local got = type(auth) == "string" and auth:match("^[Bb]earer%s+(%S+)%s*$")
  if not got or not SHA.equal(got, want) then return nil, "401 Unauthorized", "token" end
  return true
end

return M
