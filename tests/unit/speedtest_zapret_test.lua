-- Step 5 tests: Zapret nft rules & fw4 fastpath handle parser, adaptive ICMP->TCP latency,
-- Ookla Speedtest trimmed throughput, median/jitter stats, MAC-seeded spread & SQM peak %.
local T = ...
local ZP = require "jiospidown.zapret"
local LAT = require "jiospidown.analytics.latency"
local ST = require "jiospidown.analytics.speedtest"

T.test("zapret: generates nft rules and parses fw4 fastpath handles", function()
  T.eq(ZP.nft_rules({}, 201), nil)
  local rules = ZP.nft_rules({ "wan", "wan6" }, 201)
  T.match(rules, "table inet jiospidown_zapret")
  T.match(rules, 'oifname @wan tcp dport { 80, 443 } ct original packets 1%-6 queue num 201 bypass')
  T.match(rules, "ip6 flowlabel 0 tcp sport { 80, 443 } tcp flags & rst == rst drop")
  T.match(rules, "oifname @wan udp dport 443 reject")
  local fw = [[
table inet fw4 {
  chain forward {
    ct state established ct original proto-dst { 80, 443 } ct original packets 1-12 accept comment "jiospidown Zapret fastpath" # handle 412
    meta l4proto { tcp, udp } flow offload @ft; # handle 5
  }
}
]]
  T.same(ZP.fastpath_handles(fw), { 412 })
  T.eq(#ZP.STRATEGIES, 8)
end)

T.test("latency: cycle stats and automatic ICMP to TCP-443 fallback after 3 silent cycles", function()
  local c = LAT.cycle_stats({ 10.2, 12.2, 14.2 }, "icmp", 100)
  T.eq(c.avg, 12.2); T.eq(c.min, 10.2); T.eq(c.max, 14.2); T.eq(c.jit, 2.0); T.eq(c.lost, 0)
  local st = { silent = 0, method = "icmp", skip = 0 }
  local tcp_calls = 0
  local fail_icmp = function() return nil end
  local ok_tcp = function() tcp_calls = tcp_calls + 1; return 18.4 end
  LAT.probe_host("20.70.246.20", fail_icmp, st, ok_tcp)
  LAT.probe_host("20.70.246.20", fail_icmp, st, ok_tcp)
  T.eq(st.method, "icmp"); T.eq(tcp_calls, 0)
  local v, m = LAT.probe_host("20.70.246.20", fail_icmp, st, ok_tcp)
  T.eq(v, 18.4); T.eq(m, "tcp"); T.eq(st.method, "tcp")
end)

T.test("speedtest: server parser, trimmed throughput, latency jitter, mac spread and SQM peak", function()
  local srv = ST.parse_servers('[{"id":123,"host":"st1.example.net:8080","name":"Mumbai","sponsor":"Jio","country":"India","distance":4.2},{"host":"bad host"}]')
  T.eq(#srv, 1); T.eq(srv[1].host, "st1.example.net:8080")
  local ls = ST.latency_stats({ 5.0, 7.0, 9.0, 6.0 })
  T.eq(ls.latency, 6.5); T.eq(ls.min, 5.0); T.eq(ls.jitter, 2.3)
  -- slow ramp in first 20% (0..1000ms), then 25 MB/s (200 Mbps) for 4000ms
  local samples = { { 0, 0 }, { 1000, 1000000 }, { 5000, 101000000 } }
  T.eq(ST.trimmed_mbps(samples), 200.0)
  T.eq(ST.mac_spread("02:00:5e:00:00:01", 60), ST.mac_spread("02:00:5e:00:00:01", 60))
  T.eq(ST.sqm_peak_pct(150e6, 300), 50.0)
end)
