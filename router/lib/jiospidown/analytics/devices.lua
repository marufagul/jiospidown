-- analytics/devices: one cycle of per-device work. Rates from the Wi-Fi counters, retry rate,
-- join / leave / IP / weak signal / heavy download events, 15-min activity buckets, the
-- black box snapshot, "using now", the offline list and the global app ranking.
-- Public:
--   init(L)
--   step(t, dt, st) -> devs, offline, apps, retryhist     (st: wifi_p:stations(), plan section 4 shape)
-- The device records are internal (normalize.lua turns them into schema v2 devices).
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local E = require "jiospidown.analytics.events"
local H = require "jiospidown.analytics.history"
local Days = require "jiospidown.analytics.days"
local I = require "jiospidown.analytics.insights"
local MD = require "jiospidown.analytics.mdns"
local BX = require "jiospidown.analytics.blackbox"
local US = require "jiospidown.analytics.using"
local DNS = require "jiospidown.analytics.dnsstate"
local C = require "jiospidown.analytics.cast"
local ring, r1, r2 = U.ring, U.r1, U.r2
local now = sys.now
local mdns, BB, ct, dns = MD.state, BX.BB, US.ct, DNS.dns

local M = {}
local L, cfg, P, live, insq
local DEVB = 900  -- per-device 15-min buckets, 96 per day
local devacc
function M.init(L_)
  L, cfg, P, live, insq = L_, L_.cfg, L_.P, L_.live, I.q
  devacc = { start = math.floor(now() / DEVB) * DEVB, b = {} }
end

local function devices_step(t, dt, st)
  pcall(MD.tick, t)
  -- devices
  local b = math.floor(t / DEVB) * DEVB
  local roll = b ~= devacc.start
  local devs = {}
  local retryhist = { [5] = { 0, 0, 0, 0, 0, 0, 0 }, [2.4] = { 0, 0, 0, 0, 0, 0, 0 } }
  local bbs = {}
  for mac, s in pairs(st) do
    local p = L.prev.st and L.prev.st[mac]
    local band = tonumber(s.band)                    -- 5 or 2.4: the retry histogram and black box keys
    local sig = s.signal
    local link_tx, link_rx = s.tx_rate and s.tx_rate / 1e6, s.rx_rate and s.rx_rate / 1e6   -- Mbit/s as iw printed them
    local down, up = 0, 0
    if p and dt > 0 then
      down = math.max(0, (s.tx_bytes or 0) - (p.tx_bytes or 0)) * 8 / dt
      up = math.max(0, (s.rx_bytes or 0) - (p.rx_bytes or 0)) * 8 / dt
      local dp, dr = math.max(0, (s.tx_packets or 0) - (p.tx_packets or 0)), math.max(0, (s.tx_retries or 0) - (p.tx_retries or 0))
      local at_pct
    if s.airtime_rx_us or s.airtime_tx_us then
      live.airtime = live.airtime or {}
      local cur_a = (s.airtime_rx_us or 0) + (s.airtime_tx_us or 0)
      local pa = live.airtime[mac]
      if pa and dt > 0 and cur_a >= pa then
        at_pct = math.min(100, r1((cur_a - pa) / (dt * 1e6) * 100))
      end
      live.airtime[mac] = cur_a
    end
    local r = live.retry[mac] or { p = 0, r = 0 }
      r.p = r.p * 0.97 + dp; r.r = r.r * 0.97 + dr; live.retry[mac] = r
    end
    local at_pct
    if s.airtime_rx_us or s.airtime_tx_us then
      live.airtime = live.airtime or {}
      local cur_a = (s.airtime_rx_us or 0) + (s.airtime_tx_us or 0)
      local pa = live.airtime[mac]
      if pa and dt > 0 and cur_a >= pa then
        at_pct = math.min(100, r1((cur_a - pa) / (dt * 1e6) * 100))
      end
      live.airtime[mac] = cur_a
    end
    local r = live.retry[mac]
    local pct = (r and r.p > 20) and (r.r / (r.p + r.r) * 100) or 0
    local bin = pct >= 35 and 1 or pct >= 25 and 2 or pct >= 20 and 3 or pct >= 15 and 4 or pct >= 10 and 5 or pct >= 5 and 6 or 7
    if band then
      local rh = retryhist[band]
      if not rh then rh = { 0, 0, 0, 0, 0, 0, 0 }; retryhist[band] = rh end
      rh[bin] = rh[bin] + 1
    end

    bbs[#bbs + 1] = { mac, band, sig or 0, s.inactive_ms or 0, math.floor(down / 1e3), math.floor(up / 1e3) }
    local ip = L.mac2ip[mac]
    local hn = ip and L.ip2name[ip]
    if hn then for _, pat in ipairs(cfg.quirks.hostname_ignore or {}) do if hn:match(pat) then hn = nil; break end end end
    local mm = H.minute.dev[mac] or { d = 0, u = 0 }; H.minute.dev[mac] = mm
    mm.d = mm.d + down * dt / 8; mm.u = mm.u + up * dt / 8; mm.sig = sig
    if (down + up) / 8 > 2000 then mm.a = (mm.a or 0) + dt end  -- seconds with real traffic
    local sp = live.devspark[mac] or {}; ring(sp, r2(down / 1e6), 30); live.devspark[mac] = sp

    local pd = P.dev[mac] or { act = {}, sig = {}, first = math.floor(t) }; P.dev[mac] = pd
    local da = devacc.b[mac] or { bytes = 0, sig = 0, n = 0 }; devacc.b[mac] = da
    insq.bsince[mac] = (insq.bsince[mac] or 0) + (down + up) * dt / 8; insq.usince[mac] = (insq.usince[mac] or 0) + up * dt / 8
    da.bytes = da.bytes + (down + up) * dt / 8; local dd = Days.daydev(mac); dd.b = dd.b + math.floor((down + up) * dt / 8); if sig then da.sig = da.sig + sig; da.n = da.n + 1 end

    -- events
    if not live.present[mac] then
      if L.prev.st then E.event(mac, "join", string.format("Connected to %s at %s dBm on channel %d.", s.ssid, sig or "?", s.channel)) end
      mdns.last = math.min(mdns.last, t - 880)  -- ask who it is in about 20 s
      live.present[mac] = true
    end
    if ip and live.lastip[mac] ~= ip then
      if live.lastip[mac] then E.event(mac, "ip", "Got IP address " .. ip .. " from the router.") end
      live.lastip[mac] = ip
    end
    if sig and sig <= -75 and not live.sigwarn[mac] then
      local lstr = link_tx and (link_tx == math.floor(link_tx) and string.format("%d", link_tx) or string.format("%.1f", link_tx)) or "?"
      E.event(mac, "warn", string.format("Weak signal: %d dBm. Link rate %s Mbps.", sig, lstr)); live.sigwarn[mac] = t
    elseif sig and sig > -70 and live.sigwarn[mac] and t - live.sigwarn[mac] > 600 then live.sigwarn[mac] = nil end
    if down > 100e6 and not live.heavy[mac] then
      E.event(mac, "warn", string.format("Heavy download: %d Mbps.", math.floor(down / 1e6))); live.heavy[mac] = t
    elseif down < 20e6 and live.heavy[mac] and t - live.heavy[mac] > 900 then live.heavy[mac] = nil end
    P.seen[mac] = math.floor(t)

    local ua, cu = US.now_for(ip, t)   -- "using now"
    local dq = ip and dns.byip[ip]
    local doms, apps = {}, {}
    if dq then
      for k, v in pairs(dq) do
        if k:sub(1, 1) == "@" then apps[#apps + 1] = { k:sub(2), math.floor(v + 0.5) }
        else doms[#doms + 1] = { k, math.floor(v + 0.5) } end
      end
      table.sort(doms, function(a, b2) return a[2] > b2[2] end); while #doms > 10 do table.remove(doms) end
      table.sort(apps, function(a, b2) return a[2] > b2[2] end)
    end

    devs[#devs + 1] = {
      mac = mac, ip = ip, host = hn, name = L.names[mac], band = band, channel = s.channel, ssid = s.ssid,
      sig = sig, link_tx = link_tx, link_rx = link_rx, inactive = s.inactive_ms, conn = s.connected_s,
      down = math.floor(down), up = math.floor(up), retry = r1(pct), spark = sp,
      act = pd.act, sigh = pd.sig, first = pd.first, blocked = L.blocked[mac] or false,
      doms = doms, apps = apps, flows = ip and ct.byip[ip] or {}, blk = dd.blk or 0,
      using = { apps = ua, sites = cu.sites or {}, ips = cu.ips or 0, p2p = cu.p2p },
      md = MD.info(ip),
      ifname = s.ifname, radio = s.radio, standard = s.standard, nss = s.nss, airtime_pct = at_pct,
      ltx_bps = s.tx_rate, lrx_bps = s.rx_rate,
    }
  end
  for mac in pairs(live.present) do
    if not st[mac] then live.present[mac] = nil; E.event(mac, "leave", "Disconnected from Wi-Fi."); BB.dirty = true end
  end
  BX.push(t, bbs)
  if roll then
    for mac, da in pairs(devacc.b) do
      local pd = P.dev[mac]
      if pd then
        ring(pd.act, r2(da.bytes * 8 / DEVB / 1e6), 96)
        ring(pd.sig, da.n > 0 and math.floor(da.sig / da.n) or 0, 96)
      end
    end
    devacc = { start = b, b = {} }
  end

  -- offline devices seen in the last 24 h
  local offline = {}
  for mac, ts in pairs(P.seen) do
    if not st[mac] then
      if t - ts > 86400 then P.seen[mac] = nil; P.dev[mac] = nil
      else offline[#offline + 1] = { mac = mac, last = ts, name = L.names[mac], ip = L.mac2ip[mac], blocked = L.blocked[mac] or false, md = MD.info(L.mac2ip[mac]) } end
    end
  end

  C.guess(devs, t, live)   -- AirPlay / Cast: sets using.cast / using.castto

  -- global apps
  local apps = {}
  for k, v in pairs(dns.apps) do apps[#apps + 1] = { k, math.floor(v + 0.5) } end
  table.sort(apps, function(a, b2) return a[2] > b2[2] end)
  return devs, offline, apps, retryhist
end
M.step = devices_step

return M
