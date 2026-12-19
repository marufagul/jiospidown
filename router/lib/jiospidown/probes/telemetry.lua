-- probes/telemetry: zero-fork real-time Linux & OpenWrt router metrics collector.
-- Reads /proc and /sys via jiospidown.sys in three tiered cadences (fast 1s, medium 10s,
-- slow 60s), maintains a fixed RAM ring buffer (180 samples, 0 flash writes), and derives
-- conservative rule-based hardware/network verdicts.
--
-- Pure parsers (pinned by tests):
--   parse_proc_stat(text), cpu_delta(prev, cur, dt), parse_loadavg(text), parse_psi(text),
--   parse_meminfo(text), parse_vmstat(text), parse_zram(text, name), parse_softnet(text),
--   softnet_delta(prev, cur, dt), parse_sockstat(v4, v6), parse_filenr(text),
--   parse_mounts(text), parse_proc_pid_stat(line), thermal_label(raw), verdict(snap, cfg)
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local readf, ls = sys.readf, sys.ls
local floor, max, min = math.floor, math.max, math.min
local ring, r1, r2 = U.ring, U.r1, U.r2

local M = { HIST_MAX = 180, WRAP32 = 4294967296, TOP_PROCS_MIN_MB = 128 }

local function trim(s) s = s and s:match("^%s*(.-)%s*$"); return (s and s ~= "") and s or nil end

-- /proc/stat: sum ONLY cols 1..8 (user..steal); cols 9-10 (guest/guest_nice) live inside user/nice
local function stat_row(line)
  local f = {}; for n in line:gmatch("%d+") do f[#f + 1] = tonumber(n) end
  if #f < 4 then return nil end
  local u, ni, sy, id, io, iq, si, st = f[1] or 0, f[2] or 0, f[3] or 0, f[4] or 0, f[5] or 0, f[6] or 0, f[7] or 0, f[8] or 0
  return { user = u, nice = ni, sys = sy, idle = id, iow = io, irq = iq, sirq = si, steal = st,
           guest = (f[9] or 0) + (f[10] or 0), tot = u + ni + sy + id + io + iq + si + st, all_idle = id + io }
end

function M.parse_proc_stat(text)
  if type(text) ~= "string" or text == "" then return nil end
  local agg, cores = nil, {}
  local ctxt, intr, running, blocked
  for line in text:gmatch("[^\n]+") do
    local body = line:match("^cpu%s+(.+)$")
    if body then agg = stat_row(body)
    else
      local idx, cbody = line:match("^cpu(%d+)%s+(.+)$")
      if idx then cores[tonumber(idx) + 1] = stat_row(cbody)
      else
        local v = line:match("^ctxt%s+(%d+)"); if v then ctxt = tonumber(v) end
        v = line:match("^intr%s+(%d+)"); if v then intr = tonumber(v) end
        v = line:match("^procs_running%s+(%d+)"); if v then running = tonumber(v) end
        v = line:match("^procs_blocked%s+(%d+)"); if v then blocked = tonumber(v) end
      end
    end
  end
  if not agg then return nil end
  return { agg = agg, cores = cores, ctxt = ctxt, intr = intr, running = running, blocked = blocked }
end

function M.cpu_delta(prev, cur, dt)
  if not (prev and cur and prev.agg and cur.agg) then return nil end
  local dtot = cur.agg.tot - prev.agg.tot
  if dtot <= 0 then return nil end
  local function pct(v) return r1(max(0, min(100, v * 100 / dtot))) end
  local du = (cur.agg.user - prev.agg.user) + (cur.agg.nice - prev.agg.nice)
  local ds = cur.agg.sys - prev.agg.sys
  local di = cur.agg.all_idle - prev.agg.all_idle
  local dio = cur.agg.iow - prev.agg.iow
  local dirq = cur.agg.irq - prev.agg.irq
  local dsirq = cur.agg.sirq - prev.agg.sirq
  local dsteal = cur.agg.steal - prev.agg.steal
  local cp = {}
  for i, c in ipairs(cur.cores or {}) do
    local p = prev.cores and prev.cores[i]
    local d = p and (c.tot - p.tot) or 0
    if d > 0 then cp[i] = r1(max(0, min(100, (d - (c.all_idle - p.all_idle)) * 100 / d)))
    else cp[i] = 0 end
  end
  local elapsed = (dt and dt > 0.1) and dt or nil
  local ctxt_s = (elapsed and cur.ctxt and prev.ctxt and cur.ctxt >= prev.ctxt) and floor((cur.ctxt - prev.ctxt) / elapsed) or nil
  local intr_s = (elapsed and cur.intr and prev.intr and cur.intr >= prev.intr) and floor((cur.intr - prev.intr) / elapsed) or nil
  return {
    busy_pct = r1(max(0, min(100, (dtot - di) * 100 / dtot))),
    user_pct = pct(du), sys_pct = pct(ds), iow_pct = pct(dio), irq_pct = pct(dirq),
    sirq_pct = pct(dsirq), steal_pct = pct(dsteal), idle_pct = pct(di),
    core_pct = cp, ctxt_s = ctxt_s, intr_s = intr_s,
    running = cur.running, blocked = cur.blocked,
  }
end

function M.parse_loadavg(text)
  if type(text) ~= "string" then return nil end
  local l1, l5, l15, run_t, tot_t = text:match("^%s*([%d%.]+)%s+([%d%.]+)%s+([%d%.]+)%s+(%d+)/(%d+)")
  if not l1 then return nil end
  return { load1 = tonumber(l1), load5 = tonumber(l5), load15 = tonumber(l15),
           run_tasks = tonumber(run_t), total_tasks = tonumber(tot_t) }
end

function M.parse_psi(text)
  if type(text) ~= "string" or text == "" then return nil end
  local out = {}
  local s10, s60 = text:match("some%s+avg10=([%d%.]+)%s+avg60=([%d%.]+)")
  local f10, f60 = text:match("full%s+avg10=([%d%.]+)%s+avg60=([%d%.]+)")
  if s10 then out.some10 = tonumber(s10); out.some60 = tonumber(s60) end
  if f10 then out.full10 = tonumber(f10); out.full60 = tonumber(f60) end
  return next(out) and out or nil
end

function M.parse_meminfo(text)
  if type(text) ~= "string" or text == "" then return nil end
  local kv = {}
  for k, v in text:gmatch("([%w_%(%)]+):%s*(%d+)") do kv[k] = tonumber(v) * 1024 end
  if not kv.MemTotal or kv.MemTotal <= 0 then return nil end
  local tot = kv.MemTotal
  local free = kv.MemFree or 0
  local avail = kv.MemAvailable or (free + (kv.Buffers or 0) + (kv.Cached or 0))
  local buffers = kv.Buffers or 0
  local shmem = kv.Shmem or 0
  -- Linux Cached already includes Shmem (/tmp tmpfs); keep non-overlapping page cache
  local cached_raw = kv.Cached or 0
  local page_cache = max(0, cached_raw - shmem)
  local srecl = kv.SReclaimable or 0
  local sunrecl = kv.SUnreclaim or max(0, (kv.Slab or 0) - srecl)
  local slab = (srecl + sunrecl > 0) and (srecl + sunrecl) or (kv.Slab or 0)
  local anon = kv.AnonPages or 0
  local kstack = kv.KernelStack or 0
  local ptables = kv.PageTables or 0
  local kernel = kstack + ptables
  local swap_tot = kv.SwapTotal or 0
  local swap_free = kv.SwapFree or swap_tot
  local accounted = free + buffers + page_cache + shmem + slab + anon + kernel
  local other = max(0, tot - accounted)
  return {
    total_bytes = tot, free_bytes = free, avail_bytes = avail, used_bytes = max(0, tot - avail),
    buffers_bytes = buffers, page_cache_bytes = page_cache, tmpfs_shmem_bytes = shmem,
    slab_bytes = slab, slab_recl_bytes = srecl, slab_unrecl_bytes = sunrecl,
    anon_bytes = anon, kernel_bytes = kernel, other_bytes = other,
    dirty_bytes = kv.Dirty or 0, writeback_bytes = kv.Writeback or 0,
    commit_limit_bytes = kv.CommitLimit, committed_bytes = kv.Committed_AS,
    swap_total_bytes = swap_tot, swap_free_bytes = swap_free, swap_used_bytes = max(0, swap_tot - swap_free),
  }
end

function M.parse_vmstat(text)
  if type(text) ~= "string" then return nil end
  local out = {}
  for k, v in text:gmatch("([%w_]+)%s+(%d+)") do
    if k == "pgpgin" or k == "pgpgout" or k == "pswpin" or k == "pswpout" or k == "pgmajfault" then
      out[k] = tonumber(v)
    end
  end
  return next(out) and out or nil
end

function M.parse_zram(text, name)
  if type(text) ~= "string" then return nil end
  local n = {}; for v in text:gmatch("%d+") do n[#n + 1] = tonumber(v) end
  if #n < 3 then return nil end
  local orig, compr, mem = n[1], n[2], n[3]
  return {
    name = name or "zram0", orig_bytes = orig, compr_bytes = compr, mem_used_bytes = mem,
    limit_bytes = n[4] or 0, zero_pages = n[6] or 0, same_pages = n[7] or 0,
    ratio = (compr > 0) and r2(orig / compr) or nil,
  }
end

local function hex32_pair(h)
  if type(h) ~= "string" then return nil end
  h = h:lower():gsub("^0x", "")
  if #h > 8 then h = h:sub(-8) end
  if #h < 8 then h = string.rep("0", 8 - #h) .. h end
  local hi, lo = tonumber(h:sub(1, 4), 16), tonumber(h:sub(5, 8), 16)
  if not hi or not lo then return nil end
  return { hi = hi, lo = lo }
end

local function wrap_diff(prev, cur, p_pair, c_pair)
  if p_pair and c_pair then
    local dlo = c_pair.lo - p_pair.lo
    local borrow = 0
    if dlo < 0 then dlo = dlo + 65536; borrow = 1 end
    local dhi = c_pair.hi - p_pair.hi - borrow
    if dhi < 0 then dhi = dhi + 65536 end
    return dhi * 65536 + dlo
  end
  if cur >= prev then return cur - prev end
  if prev <= M.WRAP32 then return cur + M.WRAP32 - prev end
  return 0
end

function M.parse_softnet(text)
  if type(text) ~= "string" or text == "" then return nil end
  local agg = { processed = 0, dropped = 0, squeezed = 0, queue_len = 0, cores = {} }
  local idx = 0
  for line in text:gmatch("[^\n]+") do
    local cols, raw = {}, {}
    for h in line:gmatch("%x+") do
      raw[#raw + 1] = h
      cols[#cols + 1] = tonumber(h, 16)
    end
    if #cols >= 3 then
      idx = idx + 1
      local cpu = (#cols >= 13 and cols[13]) or (idx - 1)
      local ql = (#cols >= 12 and cols[12]) or 0
      agg.processed = agg.processed + cols[1]
      agg.dropped = agg.dropped + cols[2]
      agg.squeezed = agg.squeezed + cols[3]
      agg.queue_len = agg.queue_len + ql
      agg.cores[#agg.cores + 1] = {
        cpu = cpu, processed = cols[1], dropped = cols[2], squeezed = cols[3], queue_len = ql,
        proc32 = hex32_pair(raw[1]), drop32 = hex32_pair(raw[2]), sqz32 = hex32_pair(raw[3]),
      }
    end
  end
  return idx > 0 and agg or nil
end

function M.softnet_delta(prev, cur, dt)
  if not cur then return nil end
  local out = { processed = cur.processed, dropped = cur.dropped, squeezed = cur.squeezed, queue_len = cur.queue_len }
  if prev and dt and dt > 0.1 then
    local dp, dd, ds = 0, 0, 0
    for i, c in ipairs(cur.cores or {}) do
      local p = prev.cores and prev.cores[i]
      if p then
        dp = dp + wrap_diff(p.processed, c.processed, p.proc32, c.proc32)
        dd = dd + wrap_diff(p.dropped, c.dropped, p.drop32, c.drop32)
        ds = ds + wrap_diff(p.squeezed, c.squeezed, p.sqz32, c.sqz32)
      end
    end
    out.pps = floor(dp / dt)
    out.drop_s = r1(dd / dt)
    out.squeeze_s = r1(ds / dt)
  end
  return out
end

function M.parse_sockstat(v4, v6, pagesize)
  local pg = pagesize or 4096
  local o = {}
  if type(v4) == "string" then
    o.sockets_used = tonumber(v4:match("sockets:%s*used%s*(%d+)"))
    local inu, orp, tw, alc, mem = v4:match("TCP:%s*inuse%s*(%d+)%s+orphan%s*(%d+)%s+tw%s*(%d+)%s+alloc%s*(%d+)%s+mem%s*(%d+)")
    if inu then
      o.tcp_inuse, o.tcp_orphan, o.tcp_tw, o.tcp_alloc = tonumber(inu), tonumber(orp), tonumber(tw), tonumber(alc)
      o.tcp_mem_bytes = tonumber(mem) * pg
    end
    local uin, um = v4:match("UDP:%s*inuse%s*(%d+)%s+mem%s*(%d+)")
    if uin then o.udp_inuse, o.udp_mem_bytes = tonumber(uin), tonumber(um) * pg end
    o.raw_inuse = tonumber(v4:match("RAW:%s*inuse%s*(%d+)"))
    o.frag_bytes = tonumber(v4:match("FRAG:%s*inuse%s*%d+%s+memory%s*(%d+)"))
  end
  if type(v6) == "string" then
    o.tcp6_inuse = tonumber(v6:match("TCP6:%s*inuse%s*(%d+)"))
    o.udp6_inuse = tonumber(v6:match("UDP6:%s*inuse%s*(%d+)"))
    local f6 = tonumber(v6:match("FRAG6:%s*inuse%s*%d+%s+memory%s*(%d+)"))
    if f6 then o.frag_bytes = (o.frag_bytes or 0) + f6 end
  end
  return next(o) and o or nil
end

function M.parse_filenr(text)
  if type(text) ~= "string" then return nil end
  local a, _, c = text:match("^%s*(%d+)%s+(%d+)%s+(%d+)")
  if not a then return nil end
  a, c = tonumber(a), tonumber(c)
  return { open = a, max = c, pct = (c > 0) and r1(a * 100 / c) or nil }
end

function M.parse_netdev(text)
  if type(text) ~= "string" then return nil end
  local t = {}
  for line in text:gmatch("[^\n]+") do
    local ifn, rest = line:match("^%s*([%w%._%-]+):%s*(.*)$")
    if ifn then
      local f = {}; for n in rest:gmatch("%d+") do f[#f + 1] = tonumber(n) end
      t[ifn] = {
        rx_bytes = f[1] or 0, rx_packets = f[2] or 0, rx_errs = f[3] or 0, rx_dropped = f[4] or 0,
        tx_bytes = f[9] or 0, tx_packets = f[10] or 0, tx_errs = f[11] or 0, tx_dropped = f[12] or 0,
      }
    end
  end
  return t
end

function M.parse_mounts(text)
  if type(text) ~= "string" then return {} end
  local out = {}
  for line in text:gmatch("[^\n]+") do
    local dev, mp, fs, opts = line:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)")
    if dev then
      out[#out + 1] = { dev = dev, mount = mp, fstype = fs, readonly = ("," .. opts .. ","):find(",ro,", 1, true) ~= nil }
    end
  end
  return out
end

function M.parse_proc_pid_stat(line)
  if type(line) ~= "string" then return nil end
  local pid, comm, rest = line:match("^(%d+)%s+%((.*)%)%s+(.+)$")
  if not pid then return nil end
  local f = {}; for w in rest:gmatch("%S+") do f[#f + 1] = w end
  -- after comm: f[1]=state, f[2]=ppid ... f[12]=utime (field 14), f[13]=stime (field 15)
  local ut, st = tonumber(f[12] or ""), tonumber(f[13] or "")
  if not ut or not st then return nil end
  return { pid = tonumber(pid), name = comm, state = f[1], ppid = tonumber(f[2]), ticks = ut + st }
end

function M.thermal_label(raw)
  local s = tostring(raw or ""):lower()
  if s:find("cpu") or s:find("core") or s:find("soc") or s:find("tsens") or s:find("apc") then return "SoC / CPU" end
  if s:find("2g") or s:find("24g") or s:find("wm2") or s:find("mt7915") or s:find("phy0") then return "Wi-Fi 2.4G" end
  if s:find("5g") or s:find("phy1") or s:find("wm5") or s:find("mt7976") or s:find("qcn") then return "Wi-Fi 5G" end
  if s:find("6g") or s:find("phy2") then return "Wi-Fi 6G" end
  if s:find("ddr") or s:find("mem") then return "RAM / DDR" end
  if s:find("pa") or s:find("fem") then return "RF amplifier" end
  return trim(raw) or "Sensor"
end

function M.verdict(snap, cfg)
  local out = {}
  local function add(level, title, detail, metric)
    out[#out + 1] = { level = level, title = title, detail = detail, metric = metric }
  end
  local maxt = snap.thermal and snap.thermal.max_c
  if maxt and maxt >= 90 then add("crit", "Thermal critical", string.format("Peak sensor is %.1f °C — check airflow or heat sink.", maxt), "temp")
  elseif maxt and maxt >= 80 then add("warn", "Running warm", string.format("Peak sensor reached %.1f °C; throttling may occur under heavy load.", maxt), "temp") end

  local mem = snap.memory
  if mem and mem.total_bytes > 0 then
    local apct = mem.avail_bytes * 100 / mem.total_bytes
    if apct < 12 then add("crit", "Low free memory", string.format("Only %.1f%% (%d MB) available; services risk OOM kills.", apct, floor(mem.avail_bytes / 1048576)), "memory")
    elseif apct < 22 then add("warn", "Tight memory headroom", string.format("%.1f%% (%d MB) available.", apct, floor(mem.avail_bytes / 1048576)), "memory") end
  end

  local vm = snap.vmstat
  if vm and ((vm.swap_in_s or 0) + (vm.swap_out_s or 0)) > 20 then
    add("warn", "Active swap paging", "Pages are moving between RAM and swap/ZRAM continuously.", "swap")
  end

  local cpu = snap.cpu
  if cpu and cpu.sirq_pct and cpu.sirq_pct > 35 then
    add("warn", "High softirq load", string.format("Soft interrupts consume %.1f%% CPU — packet processing is hitting CPU rather than hardware offload.", cpu.sirq_pct), "cpu")
  end

  local sn = snap.softnet
  if sn and sn.drop_s and sn.drop_s > 0 then
    add("warn", "Softnet packet drops", string.format("%.1f packets/s dropped at kernel RX backlog (queue max %d).", sn.drop_s, sn.queue_len or 0), "softnet")
  end

  local ct = snap.conntrack
  if ct and ct.max and ct.max > 0 and ct.count then
    local cp = ct.count * 100 / ct.max
    if cp >= 85 then add("crit", "Connection table nearly full", string.format("%d of %d slots in use (%.0f%%).", ct.count, ct.max, cp), "conntrack")
    elseif cp >= 70 then add("warn", "High connection count", string.format("%d of %d slots in use (%.0f%%).", ct.count, ct.max, cp), "conntrack") end
  end

  for _, st in ipairs(snap.storage or {}) do
    if st.readonly and (st.mount == "/overlay" or st.mount == "/") then
      add("crit", "Storage mounted read-only", st.mount .. " remounted read-only after an error; config saves will fail.", "storage")
    elseif st.used_pct and st.used_pct >= 90 and st.mount == "/overlay" then
      add("warn", "Overlay flash nearly full", string.format("%d%% used on /overlay (%d MB free).", st.used_pct, floor((st.free_bytes or 0) / 1048576)), "storage")
    end
  end

  for _, p in ipairs(snap.ports or {}) do
    if p.usb_speed_mbps == 480 and p.speed_mbps and p.speed_mbps >= 1000 then
      add("warn", p.name .. " on USB 2.0", "Gigabit/2.5G USB adapter is plugged into a 480 Mbps USB 2.0 port.", "ports")
    end
    if p.rx_drop_s and p.tx_drop_s and (p.rx_drop_s + p.tx_drop_s) > 10 then
      add("warn", "Drops on " .. p.name, string.format("%.1f/s RX, %.1f/s TX interface drops.", p.rx_drop_s, p.tx_drop_s), "ports")
    end
  end

  if #out == 0 then add("ok", "Healthy headroom", "CPU, thermals, memory, packet queues and storage are all within normal limits.", "all") end
  return out
end

------------------------------------------------------------------ collector
local function readn(p) return tonumber((readf(p) or ""):match("^%s*(%-?%d+)") or "") end

function M.new(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local o = {
    prev_stat = nil, prev_sn = nil, prev_vm = nil, prev_nd = nil,
    prev_pid = {}, prev_pid_t = nil, prev_t = nil,
    slow_t = -1e9, med_t = -1e9, topo_t = -1e9, ct_off_t = -1e9,
    policies = {}, zones = {}, hwmons = {}, cools = {}, zrams = {}, netifs = {},
    slow_cache = {}, med_cache = nil, ct_off_cache = nil,
    hist = { ts = {}, cpu = {}, user = {}, sys = {}, iow = {}, sirq = {}, mem_used_mb = {}, mem_pct = {}, mem_avail_mb = {}, temp_c = {}, rx_mbps = {}, tx_mbps = {}, ct = {}, ct_hw = {}, ct_sw = {}, sn_drop = {} },
    hist1h = { ts = {}, cpu = {}, user = {}, sys = {}, iow = {}, sirq = {}, mem_used_mb = {}, mem_pct = {}, mem_avail_mb = {}, temp_c = {}, rx_mbps = {}, tx_mbps = {}, ct = {}, ct_hw = {}, ct_sw = {}, sn_drop = {} },
    hist24h = { ts = {}, cpu = {}, user = {}, sys = {}, iow = {}, sirq = {}, mem_used_mb = {}, mem_pct = {}, mem_avail_mb = {}, temp_c = {}, rx_mbps = {}, tx_mbps = {}, ct = {}, ct_hw = {}, ct_sw = {}, sn_drop = {} },
    acc1h = { t = 0, n = 0, cpu = 0, user = 0, sys = 0, iow = 0, sirq = 0, mu = 0, mp = 0, ma = 0, tc = 0, rx = 0, tx = 0, ct = 0, hw = 0, sw = 0, sn = 0 },
    acc24h = { t = 0, n = 0, cpu = 0, user = 0, sys = 0, iow = 0, sirq = 0, mu = 0, mp = 0, ma = 0, tc = 0, rx = 0, tx = 0, ct = 0, hw = 0, sw = 0, sn = 0 },
    sub_avg = {},
    peaks = {},
    snap = nil,
  }

  local function discover_topo()
    o.zones = {}
    for _, n in ipairs(ls("/sys/class/thermal")) do
      if n:match("^thermal_zone%d+$") then o.zones[#o.zones + 1] = n
      elseif n:match("^cooling_device%d+$") then o.cools[#o.cools + 1] = n end
    end
    if #o.zones == 0 then for i = 0, 15 do local z = "thermal_zone" .. i; if readf("/sys/class/thermal/" .. z .. "/temp") then o.zones[#o.zones + 1] = z end end end
    table.sort(o.zones)
    o.cools = {}
    for _, n in ipairs(ls("/sys/class/thermal")) do if n:match("^cooling_device%d+$") then o.cools[#o.cools + 1] = n end end

    o.hwmons = {}
    for _, h in ipairs(ls("/sys/class/hwmon")) do
      local base = "/sys/class/hwmon/" .. h
      local name = trim(readf(base .. "/name"))
      local sensors, fans = {}, {}
      for _, f in ipairs(ls(base)) do
        local ti = f:match("^temp(%d+)_input$")
        if ti then sensors[#sensors + 1] = { idx = ti, path = base .. "/" .. f, label = trim(readf(base .. "/temp" .. ti .. "_label")) } end
        local fi = f:match("^fan(%d+)_input$")
        if fi then fans[#fans + 1] = { idx = fi, path = base .. "/" .. f, label = trim(readf(base .. "/fan" .. fi .. "_label")) } end
        if f:match("^pwm%d+$") then fans[#fans + 1] = { idx = f, path = base .. "/" .. f, pwm = true } end
      end
      if #sensors > 0 or #fans > 0 then o.hwmons[#o.hwmons + 1] = { id = h, name = name, sensors = sensors, fans = fans } end
    end

    o.policies = {}
    for _, p in ipairs(ls("/sys/devices/system/cpu/cpufreq")) do
      if p:match("^policy%d+$") then o.policies[#o.policies + 1] = "/sys/devices/system/cpu/cpufreq/" .. p end
    end

    o.zrams = {}
    for _, b in ipairs(ls("/sys/block")) do if b:match("^zram%d+$") then o.zrams[#o.zrams + 1] = b end end

    o.netifs = {}
    for _, n in ipairs(ls("/sys/class/net")) do
      if n ~= "lo" and not n:match("^ifb") and not n:match("^gre") then o.netifs[#o.netifs + 1] = n end
    end
  end

  local function read_cpufreq_and_throttle()
    local pols, throttle = {}, 0
    for _, p in ipairs(o.policies) do
      local cur = readn(p .. "/scaling_cur_freq")
      if cur then
        pols[#pols + 1] = {
          name = p:match("([^/]+)$"),
          cur_mhz = floor(cur / 1000 + 0.5),
          max_mhz = (readn(p .. "/scaling_max_freq") and floor(readn(p .. "/scaling_max_freq") / 1000 + 0.5)) or nil,
          min_mhz = (readn(p .. "/scaling_min_freq") and floor(readn(p .. "/scaling_min_freq") / 1000 + 0.5)) or nil,
          gov = trim(readf(p .. "/scaling_governor")),
        }
      end
    end
    for i = 0, (#(o.prev_stat and o.prev_stat.cores or {}) - 1) do
      local c = readn("/sys/devices/system/cpu/cpu" .. i .. "/thermal_throttle/core_throttle_count")
      if c then throttle = throttle + c end
    end
    return pols, throttle
  end

  local function read_thermal()
    local sensors, fans, cools = {}, {}, {}
    local max_c
    for _, z in ipairs(o.zones) do
      local base = "/sys/class/thermal/" .. z
      local raw = readn(base .. "/temp")
      if raw and raw > -40000 and raw < 150000 then
        local c = floor(raw / 100 + 0.5) / 10
        local ty = trim(readf(base .. "/type")) or z
        if not max_c or c > max_c then max_c = c end
        sensors[#sensors + 1] = { id = z, name = M.thermal_label(ty), raw_type = ty, temp_c = c }
      end
    end
    for _, hw in ipairs(o.hwmons) do
      for _, s in ipairs(hw.sensors) do
        local raw = readn(s.path)
        -- ath11k/down Wi-Fi PHYs report 0 or -273000 until an interface is active; filter bogus values
        if raw and raw > -40000 and raw < 150000 and not (raw == 0 and (hw.name or ""):find("ath")) then
          local c = floor(raw / 100 + 0.5) / 10
          local nm = s.label or hw.name or hw.id
          if not max_c or c > max_c then max_c = c end
          sensors[#sensors + 1] = { id = hw.id .. "_t" .. s.idx, name = M.thermal_label(nm), raw_type = nm, temp_c = c }
        end
      end
      for _, f in ipairs(hw.fans) do
        local v = readn(f.path)
        if v then fans[#fans + 1] = { name = f.label or f.idx, rpm = (not f.pwm) and v or nil, pwm = f.pwm and v or nil } end
      end
    end
    for _, c in ipairs(o.cools) do
      local cur = readn("/sys/class/thermal/" .. c .. "/cur_state")
      local mx = readn("/sys/class/thermal/" .. c .. "/max_state")
      if cur and mx and mx > 0 then
        cools[#cools + 1] = { id = c, type = trim(readf("/sys/class/thermal/" .. c .. "/type")) or c, cur = cur, max = mx }
      end
    end
    return { max_c = max_c, sensors = sensors, fans = fans, cooling = cools }
  end

  local function read_ports(nd, prev_nd, dt, wan_if)
    local out = {}
    for _, n in ipairs(o.netifs) do
      local d = "/sys/class/net/" .. n
      local c = nd and nd[n]
      if c or readf(d .. "/operstate") then
        local drv = sys.readlink(d .. "/device/driver")
        drv = drv and drv:match("([^/]+)$") or nil
        local usb_sp = readn(d .. "/device/../speed") or readn(d .. "/device/../../speed")
        local sp = readn(d .. "/speed")
        local up = trim(readf(d .. "/operstate"))
        local car = trim(readf(d .. "/carrier"))
        local p = prev_nd and prev_nd[n]
        local rx_bps, tx_bps, rx_ds, tx_ds = nil, nil, nil, nil
        if p and c and dt and dt > 0.1 then
          rx_bps = floor(max(0, (c.rx_bytes or 0) - (p.rx_bytes or 0)) * 8 / dt)
          tx_bps = floor(max(0, (c.tx_bytes or 0) - (p.tx_bytes or 0)) * 8 / dt)
          rx_ds = r1(max(0, (c.rx_dropped or 0) - (p.rx_dropped or 0)) / dt)
          tx_ds = r1(max(0, (c.tx_dropped or 0) - (p.tx_dropped or 0)) / dt)
        end
        -- skip pure virtual noise without traffic unless up and physical/wan/bridge
        if (sp and sp > 0) or drv or n == wan_if or n:match("^br%-") or n:match("^eth") or n:match("^lan") or n:match("^wan") or n:match("^phy%d") or n:match("^wlan") or n:match("^pppoe") then
          out[#out + 1] = {
            name = n, state = up or "unknown", up = (up == "up" or car == "1"),
            speed_mbps = (sp and sp > 0) and sp or nil, duplex = trim(readf(d .. "/duplex")),
            mtu = readn(d .. "/mtu"), driver = drv, usb_speed_mbps = usb_sp,
            carrier_downs = readn(d .. "/carrier_down_count"),
            rx_bps = rx_bps, tx_bps = tx_bps,
            rx_bytes = c and c.rx_bytes or nil, tx_bytes = c and c.tx_bytes or nil,
            rx_drops = c and c.rx_dropped or nil, tx_drops = c and c.tx_dropped or nil,
            rx_errs = c and c.rx_errs or nil, tx_errs = c and c.tx_errs or nil,
            rx_drop_s = rx_ds, tx_drop_s = tx_ds,
            role = (n == wan_if) and "wan" or (n:match("^phy%d") or n:match("^wlan")) and "wifi" or "eth",
          }
        end
      end
    end
    return out
  end

  local function read_slow(t)
    local mounts, seen_mp = {}, {}
    local target_mps = { ["/overlay"] = true, ["/"] = true, ["/tmp"] = true }
    if cfg.data_dir and cfg.data_dir ~= "" then target_mps[cfg.data_dir] = true end
    local parsed = M.parse_mounts(readf("/proc/mounts"))
    for _, m in ipairs(parsed) do
      local take = target_mps[m.mount] or m.mount:match("^/mnt/")
      if take and not seen_mp[m.mount] and m.fstype ~= "proc" and m.fstype ~= "sysfs" and m.fstype ~= "devtmpfs" then
        local st = sys.statvfs(m.mount)
        if st and (st.total or 0) > 0 then
          seen_mp[m.mount] = true
          local used = st.used or max(0, st.total - (st.free or 0))
          mounts[#mounts + 1] = {
            mount = m.mount, dev = m.dev, fstype = m.fstype, readonly = m.readonly,
            total_bytes = st.total, used_bytes = used, free_bytes = st.free or max(0, st.total - used),
            used_pct = r1(used * 100 / st.total), inodes_total = st.files, inodes_free = st.favail,
          }
        end
      end
    end
    local mtds, ubis = {}, {}
    for _, m in ipairs(ls("/sys/class/mtd")) do
      if m:match("^mtd%d+$") then
        local d = "/sys/class/mtd/" .. m
        mtds[#mtds + 1] = { id = m, name = trim(readf(d .. "/name")), size_bytes = readn(d .. "/size"), erasesize_bytes = readn(d .. "/erasesize") }
      end
    end
    for _, u in ipairs(ls("/sys/class/ubi")) do
      if u:match("^ubi%d+$") then
        local d = "/sys/class/ubi/" .. u
        ubis[#ubis + 1] = { id = u, max_ec = readn(d .. "/max_ec"), bad_pebs = readn(d .. "/bad_peb_count"),
                            total_pebs = readn(d .. "/total_eraseblocks"), avail_pebs = readn(d .. "/avail_eraseblocks") }
      end
    end
    return { t = t, mounts = mounts, flash = { mtds = mtds, ubis = ubis } }
  end

  local function read_processes(t, mem_total, cores)
    local allow = cfg.metrics_top_procs
    if allow == nil then allow = (mem_total or 0) >= 110 * 1024 * 1024 end
    if not allow then
      return { supported = false, reason = (cfg.metrics_top_procs == false) and "disabled" or "low_ram", min_ram_mb = M.TOP_PROCS_MIN_MB, list = {} }
    end
    local stat_now, dt_p = {}, o.prev_pid_t and (t - o.prev_pid_t) or 0
    local ncpu = max(1, cores or 1)
    local items = {}
    for _, pid in ipairs(ls("/proc")) do
      if pid:match("^%d+$") then
        local ps = M.parse_proc_pid_stat(readf("/proc/" .. pid .. "/stat"))
        if ps then
          stat_now[ps.pid] = ps.ticks
          local dp = (o.prev_pid[ps.pid] and dt_p > 0.5) and max(0, ps.ticks - o.prev_pid[ps.pid]) or 0
          -- CLK_TCK on OpenWrt Linux is 100 Hz
          local cpu_pct = (dt_p > 0.5) and r1(min(100 * ncpu, dp / dt_p)) or 0
          items[#items + 1] = { pid = ps.pid, name = ps.name, state = ps.state, cpu_pct = cpu_pct, ticks = ps.ticks }
        end
      end
    end
    o.prev_pid, o.prev_pid_t = stat_now, t
    table.sort(items, function(a, b) if a.cpu_pct ~= b.cpu_pct then return a.cpu_pct > b.cpu_pct end; return a.ticks > b.ticks end)
    -- fetch RSS & cmdline ONLY for the top 20 candidates, then sort/keep top 12 (tiny I/O footprint)
    local top = {}
    for i = 1, min(#items, 20) do
      local it = items[i]
      local st = readf("/proc/" .. it.pid .. "/status") or ""
      local rss = tonumber(st:match("VmRSS:%s*(%d+)") or "") or 0
      local cmd = (readf("/proc/" .. it.pid .. "/cmdline") or ""):gsub("%z+", " "):match("^%s*(.-)%s*$")
      it.rss_bytes = rss * 1024
      if cmd and cmd ~= "" then it.cmd = cmd:sub(1, 96) end
      top[#top + 1] = it
    end
    table.sort(top, function(a, b) if a.cpu_pct ~= b.cpu_pct then return a.cpu_pct > b.cpu_pct end; return (a.rss_bytes or 0) > (b.rss_bytes or 0) end)
    while #top > 12 do table.remove(top) end
    return { supported = true, min_ram_mb = M.TOP_PROCS_MIN_MB, list = top }
  end

  function o:step(opts)
    opts = opts or {}
    local t = opts.t or sys.now()
    local dt = o.prev_t and (t - o.prev_t) or (opts.dt or 1)
    if t - o.topo_t >= 30 or #o.netifs == 0 then o.topo_t = t; discover_topo() end

    local st = M.parse_proc_stat(readf("/proc/stat"))
    local cpu = M.cpu_delta(o.prev_stat, st, dt) or { busy_pct = opts.cpu_pct or 0, core_pct = {}, running = st and st.running, blocked = st and st.blocked }
    o.prev_stat = st
    cpu.cores = st and #(st.cores or {}) or nil
    local la = M.parse_loadavg(readf("/proc/loadavg"))
    if la then cpu.load1, cpu.load5, cpu.load15, cpu.run_tasks, cpu.total_tasks = la.load1, la.load5, la.load15, la.run_tasks, la.total_tasks end
    cpu.policies, cpu.throttle_count = read_cpufreq_and_throttle()

    local psi = {
      cpu = M.parse_psi(readf("/proc/pressure/cpu")),
      memory = M.parse_psi(readf("/proc/pressure/memory")),
      io = M.parse_psi(readf("/proc/pressure/io")),
    }
    if not (psi.cpu or psi.memory or psi.io) then psi = nil end

    local mem = M.parse_meminfo(readf("/proc/meminfo"))
    local vm_cur = M.parse_vmstat(readf("/proc/vmstat"))
    local vm_rate
    if o.prev_vm and vm_cur and dt > 0.1 then
      vm_rate = {
        pgpgin_s = r1(max(0, (vm_cur.pgpgin or 0) - (o.prev_vm.pgpgin or 0)) / dt),
        pgpgout_s = r1(max(0, (vm_cur.pgpgout or 0) - (o.prev_vm.pgpgout or 0)) / dt),
        swap_in_s = r1(max(0, (vm_cur.pswpin or 0) - (o.prev_vm.pswpin or 0)) / dt),
        swap_out_s = r1(max(0, (vm_cur.pswpout or 0) - (o.prev_vm.pswpout or 0)) / dt),
        majflt_s = r1(max(0, (vm_cur.pgmajfault or 0) - (o.prev_vm.pgmajfault or 0)) / dt),
      }
    end
    o.prev_vm = vm_cur

    local zram = {}
    for _, zn in ipairs(o.zrams) do
      local z = M.parse_zram(readf("/sys/block/" .. zn .. "/mm_stat"), zn)
      if z then
        local algo = readf("/sys/block/" .. zn .. "/comp_algorithm")
        if algo then z.algo = algo:match("%[([^%]]+)%]") or trim(algo) end
        zram[#zram + 1] = z
      end
    end

    local sn_cur = M.parse_softnet(readf("/proc/net/softnet_stat"))
    local sn = M.softnet_delta(o.prev_sn, sn_cur, dt)
    o.prev_sn = sn_cur

    local sockstat = M.parse_sockstat(readf("/proc/net/sockstat"), readf("/proc/net/sockstat6"))
    local fd = M.parse_filenr(readf("/proc/sys/fs/file-nr"))
    local thermal = read_thermal()

    -- Conntrack offload breakdown: reuse US.ct.offload or refresh at safe cadence (<=16k every 3s)
    local ct_count = opts.ct_count or readn("/proc/sys/net/netfilter/nf_conntrack_count")
    local ct_max = opts.ct_max or readn("/proc/sys/net/netfilter/nf_conntrack_max")
    local off_counts = opts.ct_offload
    if opts.flows_probe and opts.flows_probe.offload_counts and (ct_count or 0) <= 16384 and t - o.ct_off_t >= 3 then
      o.ct_off_t = t
      local c = opts.flows_probe:offload_counts(65536)
      if c then o.ct_off_cache = c end
    end
    off_counts = o.ct_off_cache or off_counts
    local ct = {
      count = ct_count, max = ct_max,
      buckets = readn("/proc/sys/net/netfilter/nf_conntrack_buckets"),
      hw = off_counts and off_counts.hw or nil,
      sw = off_counts and off_counts.sw or nil,
      cpu = off_counts and off_counts.cpu or nil,
      mode = opts.offload,
    }

    local nd = opts.netdev or M.parse_netdev(readf("/proc/net/dev")) or {}
    local ports = read_ports(nd, o.prev_nd, dt, cfg.wan)
    o.prev_nd = nd

    if t - o.slow_t >= 60 or not o.slow_cache.mounts then
      o.slow_t = t; o.slow_cache = read_slow(t)
    end
    if opts.top_procs and (t - o.med_t >= 10 or not o.med_cache) then
      o.med_t = t; o.med_cache = read_processes(t, mem and mem.total_bytes or 0, cpu.cores or 1)
    end

    -- Ring history (180 x 1s in RAM only) + downsampled 1h (60 x 1m) & 24h (96 x 15m)
    local h = o.hist
    local mu_mb = mem and r1(mem.used_bytes / 1048576) or 0
    local mp_pct = mem and r1(mem.used_bytes * 100 / mem.total_bytes) or 0
    local ma_mb = mem and r1(mem.avail_bytes / 1048576) or 0
    local wanp; for _, p in ipairs(ports) do if p.role == "wan" then wanp = p; break end end
    local rx_m = wanp and wanp.rx_bps and r2(wanp.rx_bps / 1e6) or 0
    local tx_m = wanp and wanp.tx_bps and r2(wanp.tx_bps / 1e6) or 0
    local tf = floor(t)
    ring(h.ts, tf, M.HIST_MAX)
    ring(h.cpu, cpu.busy_pct or 0, M.HIST_MAX)
    ring(h.user, cpu.user_pct or 0, M.HIST_MAX)
    ring(h.sys, cpu.sys_pct or 0, M.HIST_MAX)
    ring(h.iow, cpu.iow_pct or 0, M.HIST_MAX)
    ring(h.sirq, cpu.sirq_pct or 0, M.HIST_MAX)
    ring(h.mem_used_mb, mu_mb, M.HIST_MAX)
    ring(h.mem_pct, mp_pct, M.HIST_MAX)
    ring(h.mem_avail_mb, ma_mb, M.HIST_MAX)
    ring(h.temp_c, thermal.max_c or 0, M.HIST_MAX)
    ring(h.rx_mbps, rx_m, M.HIST_MAX)
    ring(h.tx_mbps, tx_m, M.HIST_MAX)
    ring(h.ct, ct.count or 0, M.HIST_MAX)
    ring(h.ct_hw, ct.hw or 0, M.HIST_MAX)
    ring(h.ct_sw, ct.sw or 0, M.HIST_MAX)
    ring(h.sn_drop, sn and sn.drop_s or 0, M.HIST_MAX)

    local function rollup(acc, dst, bucket_s, max_len)
      local b = floor(tf / bucket_s) * bucket_s
      if acc.t > 0 and b ~= acc.t and acc.n > 0 then
        local n = acc.n
        ring(dst.ts, acc.t, max_len)
        ring(dst.cpu, r1(acc.cpu / n), max_len)
        ring(dst.user, r1(acc.user / n), max_len)
        ring(dst.sys, r1(acc.sys / n), max_len)
        ring(dst.iow, r1(acc.iow / n), max_len)
        ring(dst.sirq, r1(acc.sirq / n), max_len)
        ring(dst.mem_used_mb, r1(acc.mu / n), max_len)
        ring(dst.mem_pct, r1(acc.mp / n), max_len)
        ring(dst.mem_avail_mb, r1(acc.ma / n), max_len)
        ring(dst.temp_c, r1(acc.tc / n), max_len)
        ring(dst.rx_mbps, r2(acc.rx / n), max_len)
        ring(dst.tx_mbps, r2(acc.tx / n), max_len)
        ring(dst.ct, floor(acc.ct / n), max_len)
        ring(dst.ct_hw, floor(acc.hw / n), max_len)
        ring(dst.ct_sw, floor(acc.sw / n), max_len)
        ring(dst.sn_drop, r1(acc.sn / n), max_len)
        acc.n, acc.cpu, acc.user, acc.sys, acc.iow, acc.sirq = 0, 0, 0, 0, 0, 0
        acc.mu, acc.mp, acc.ma, acc.tc, acc.rx, acc.tx, acc.ct, acc.hw, acc.sw, acc.sn = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
      end
      acc.t = b; acc.n = acc.n + 1
      acc.cpu = acc.cpu + (cpu.busy_pct or 0); acc.user = acc.user + (cpu.user_pct or 0)
      acc.sys = acc.sys + (cpu.sys_pct or 0); acc.iow = acc.iow + (cpu.iow_pct or 0); acc.sirq = acc.sirq + (cpu.sirq_pct or 0)
      acc.mu = acc.mu + mu_mb; acc.mp = acc.mp + mp_pct; acc.ma = acc.ma + ma_mb
      acc.tc = acc.tc + (thermal.max_c or 0); acc.rx = acc.rx + rx_m; acc.tx = acc.tx + tx_m
      acc.ct = acc.ct + (ct.count or 0); acc.hw = acc.hw + (ct.hw or 0); acc.sw = acc.sw + (ct.sw or 0)
      acc.sn = acc.sn + (sn and sn.drop_s or 0)
    end
    rollup(o.acc1h, o.hist1h, 60, 60)
    rollup(o.acc24h, o.hist24h, 900, 96)

    -- Classify subsystem breakdown from real processes + kernel softirq
    local procs_doc = o.med_cache or { supported = true, pending = true, min_ram_mb = M.TOP_PROCS_MIN_MB, list = {} }
    local subs_map = {
      net = { id = "net", name = "Network & Offload", note = "Packet routing, NAPI softirq & netifd", color = "#006FFF", cpu_pct = cpu.sirq_pct or 0, rss_bytes = 0, pids = {} },
      wifi = { id = "wifi", name = "Wi-Fi", note = "hostapd radios, client steering & crypto", color = "#F2B33D", cpu_pct = 0, rss_bytes = 0, pids = {} },
      dns = { id = "dns", name = "DNS & Ad blocker", note = "dnsmasq, AdGuard Home & Stubby DoT", color = "#38C46A", cpu_pct = 0, rss_bytes = 0, pids = {} },
      jsp = { id = "jsp", name = "jiospidown", note = "Real-time telemetry collector & dashboard", color = "#1DB5C4", cpu_pct = 0, rss_bytes = 0, pids = {} },
      share = { id = "share", name = "USB & Media Sharing", note = "ksmbd, Samba4 & MiniDLNA services", color = "#A855F7", cpu_pct = 0, rss_bytes = 0, pids = {} },
      sys = { id = "sys", name = "Core System", note = "uhttpd, procd, ubusd & kernel tasks", color = "#8C929C", cpu_pct = 0, rss_bytes = 0, pids = {} },
    }
    for _, pr in ipairs(procs_doc.list or {}) do
      local nm = ((pr.name or "") .. " " .. (pr.cmd or "")):lower()
      local k = (nm:find("hostapd") or nm:find("wpa_")) and "wifi"
        or (nm:find("dnsmasq") or nm:find("adguard") or nm:find("stubby")) and "dns"
        or nm:find("jiospidown") and "jsp"
        or (nm:find("smbd") or nm:find("ksmbd") or nm:find("minidlna")) and "share"
        or (nm:find("netifd") or nm:find("ksoftirq") or nm:find("nfqws") or nm:find("odhcp")) and "net"
        or "sys"
      local sb = subs_map[k]
      sb.cpu_pct = r1(sb.cpu_pct + (pr.cpu_pct or 0))
      sb.rss_bytes = sb.rss_bytes + (pr.rss_bytes or 0)
      sb.pids[#sb.pids + 1] = pr.pid
    end
    local subs = {}
    for _, k in ipairs({ "net", "wifi", "jsp", "dns", "share", "sys" }) do
      local sb = subs_map[k]
      local prev_avg = o.sub_avg[k] or sb.cpu_pct
      sb.avg_pct = r1(prev_avg * 0.9 + sb.cpu_pct * 0.1)
      o.sub_avg[k] = sb.avg_pct
      subs[#subs + 1] = sb
    end
    table.sort(subs, function(a, b) return a.cpu_pct > b.cpu_pct end)
    if (cpu.busy_pct or 0) >= 20 or #o.peaks == 0 then
      local top_sub = subs[1]
      local last_pk = o.peaks[1]
      if not last_pk or tf - last_pk.ts >= 30 or (cpu.busy_pct or 0) > (last_pk.pct or 0) + 5 then
        table.insert(o.peaks, 1, {
          ts = tf,
          id = top_sub and top_sub.id or "sys",
          name = top_sub and top_sub.name or "System",
          color = top_sub and top_sub.color or "#006FFF",
          pct = r1(cpu.busy_pct or 0),
          detail = string.format("%.1f%% CPU · %s", cpu.busy_pct or 0, top_sub and top_sub.name or "Kernel"),
        })
        while #o.peaks > 6 do table.remove(o.peaks) end
      end
    end

    local snap = {
      v = 1, ts = tf, window_s = M.HIST_MAX,
      uptime_s = readn("/proc/uptime"),
      cpu = cpu, memory = mem, vmstat = vm_rate, zram = zram, psi = psi,
      thermal = thermal, conntrack = ct, softnet = sn, sockstat = sockstat, fd = fd,
      ports = ports, storage = o.slow_cache.mounts, flash = o.slow_cache.flash,
      writes = { today_bytes = sys.written or 0, budget_mb = cfg.write_budget_mb },
      processes = procs_doc,
      subsystems = subs,
      peaks = o.peaks,
      hist = h,
      windows = { ["3m"] = h, ["1h"] = o.hist1h, ["24h"] = o.hist24h },
    }
    snap.verdicts = M.verdict(snap, cfg)
    o.prev_t = t
    o.snap = snap
    return snap
  end

  function o:snapshot() return o.snap end
  return o
end

return M
