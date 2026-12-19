-- probes/telemetry: pure parsers for /proc/stat (no guest double-count, per-core deltas),
-- /proc/meminfo (non-overlapping Shmem/Cached), 32-bit softnet_stat wrap, sockstat page vs
-- byte units, zram, psi, file-nr, proc/<pid>/stat, and rule-based verdicts.
local T = ...
local TEL = require "jiospidown.probes.telemetry"

T.test("telemetry: parse_proc_stat and cpu_delta exclude guest from total", function()
  local a = TEL.parse_proc_stat([[
cpu  1000 100 500 8000 200 50 150 0 999 888
cpu0 500 50 250 4000 100 25 75 0 500 400
cpu1 500 50 250 4000 100 25 75 0 499 488
intr 10000 1 2
ctxt 20000
procs_running 2
procs_blocked 0
]])
  local b = TEL.parse_proc_stat([[
cpu  1100 100 550 8200 200 50 200 0 1500 900
cpu0 560 50 280 4100 100 25 100 0 800 400
cpu1 540 50 270 4100 100 25 100 0 700 500
intr 12000 1 2
ctxt 25000
procs_running 3
procs_blocked 1
]])
  -- col 1..8 sums: a.tot = 1000+100+500+8000+200+50+150+0 = 10000; b.tot = 10400 (delta = 400)
  T.eq(a.agg.tot, 10000); T.eq(b.agg.tot, 10400)
  local d = TEL.cpu_delta(a, b, 1)
  T.eq(d.busy_pct, 50)
  T.eq(d.user_pct, 25); T.eq(d.sys_pct, 12.5); T.eq(d.sirq_pct, 12.5)
  T.eq(d.core_pct[1], 54.5); T.eq(d.core_pct[2], 44.4)
  T.eq(d.ctxt_s, 5000); T.eq(d.intr_s, 2000)
  T.eq(d.running, 3); T.eq(d.blocked, 1)
end)

T.test("telemetry: parse_meminfo separates page cache from Shmem (/tmp)", function()
  local m = TEL.parse_meminfo([[
MemTotal:         507904 kB
MemFree:          100000 kB
MemAvailable:     300000 kB
Buffers:           20000 kB
Cached:           150000 kB
SwapCached:            0 kB
SwapTotal:        200000 kB
SwapFree:         150000 kB
Shmem:             50000 kB
Slab:              30000 kB
SReclaimable:      18000 kB
SUnreclaim:        12000 kB
AnonPages:        120000 kB
KernelStack:        4000 kB
PageTables:         3000 kB
]])
  T.eq(m.total_bytes, 507904 * 1024)
  T.eq(m.tmpfs_shmem_bytes, 50000 * 1024)
  T.eq(m.page_cache_bytes, (150000 - 50000) * 1024, "Shmem subtracted from Cached")
  T.eq(m.slab_recl_bytes, 18000 * 1024)
  T.eq(m.slab_unrecl_bytes, 12000 * 1024)
  T.eq(m.swap_total_bytes, 200000 * 1024)
  T.eq(m.swap_used_bytes, 50000 * 1024)
end)

T.test("telemetry: softnet_stat handles 32-bit unsigned counter wrap", function()
  local p = TEL.parse_softnet("fffffff0 00000002 00000001 00000000 00000000 00000000 00000000 00000000 00000000 00000000 00000000 00000003 00000000\n")
  local c = TEL.parse_softnet("00000010 00000005 00000002 00000000 00000000 00000000 00000000 00000000 00000000 00000000 00000000 00000001 00000000\n")
  local d = TEL.softnet_delta(p, c, 2)
  -- wrapped delta: 0x10 - 0xfffffff0 + 2^32 = 32 packets / 2s = 16 pps
  T.eq(d.pps, 16)
  T.eq(d.drop_s, 1.5)
  T.eq(d.squeeze_s, 0.5)
  T.eq(d.queue_len, 1)
end)

T.test("telemetry: sockstat distinguishes page mem from byte FRAG memory", function()
  local s = TEL.parse_sockstat(
    "sockets: used 210\nTCP: inuse 42 orphan 1 tw 18 alloc 50 mem 10\nUDP: inuse 12 mem 2\nRAW: inuse 1\nFRAG: inuse 0 memory 4096\n",
    "TCP6: inuse 8\nUDP6: inuse 4\nFRAG6: inuse 1 memory 2048\n",
    4096
  )
  T.eq(s.sockets_used, 210)
  T.eq(s.tcp_mem_bytes, 10 * 4096)
  T.eq(s.udp_mem_bytes, 2 * 4096)
  T.eq(s.frag_bytes, 4096 + 2048, "FRAG already in bytes")
  T.eq(s.tcp6_inuse, 8)
end)

T.test("telemetry: zram, psi, file-nr, proc_pid_stat, thermal_label, verdict", function()
  local z = TEL.parse_zram("40960000 10240000 12000000 0 4 100 50\n", "zram0")
  T.eq(z.orig_bytes, 40960000); T.eq(z.ratio, 4)
  local psi = TEL.parse_psi("some avg10=1.25 avg60=0.50 avg300=0.10 total=123\nfull avg10=0.40 avg60=0.20 avg300=0.05 total=45\n")
  T.eq(psi.some10, 1.25); T.eq(psi.full60, 0.2)
  T.same(TEL.parse_filenr("1200\t0\t120000\n"), { open = 1200, max = 120000, pct = 1 })
  local ps = TEL.parse_proc_pid_stat("1234 (kworker/u8:2-ev (x)) S 2 0 0 0 -1 4194304 0 0 0 0 120 30 0 0 20 0 1 0 100 0 0")
  T.eq(ps.pid, 1234); T.eq(ps.name, "kworker/u8:2-ev (x)"); T.eq(ps.ticks, 150)
  T.eq(TEL.thermal_label("cpu-thermal"), "SoC / CPU")
  T.eq(TEL.thermal_label("mt7915_phy0"), "Wi-Fi 2.4G")
  local v = TEL.verdict({
    thermal = { max_c = 92.3 },
    memory = { total_bytes = 1000, avail_bytes = 100 },
    cpu = { sirq_pct = 42 },
    conntrack = { count = 900, max = 1000 },
    ports = { { name = "eth2", speed_mbps = 2500, usb_speed_mbps = 480 } },
  })
  T.eq(v[1].level, "crit"); T.eq(v[1].metric, "temp")
  T.ok(#v >= 4, "all threshold warnings raised")
end)
