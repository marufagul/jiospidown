-- Parsers and small pure pieces of the split collector: the probes (on inline text and on the
-- Airtel replay fixture), apps, the DNS answer map, mDNS answers, crash dumps, the Airtel
-- vendor parsers, and the history bar roll-over. The golden test covers the whole collector;
-- these pin each parser on its own so phase 3 can move them without guessing.
local T = ...
local sys = require "jiospidown.sys"

local function replay(fn)
  local tmp = T.tmpdir()
  os.execute("mkdir -p " .. tmp .. "/base/data " .. tmp .. "/run")
  sys.setup({ replay = T.fixture("generic-synthetic"), own = { BASE = tmp .. "/base", RUN = tmp .. "/run" } })
  local ok, err = pcall(fn, tmp)
  sys.setup({})
  os.execute("rm -rf " .. tmp)
  if not ok then error(err, 0) end
end

------------------------------------------------------------------ util
T.test("util: full6, ring, rounding", function()
  local U = require "jiospidown.util"
  T.eq(U.full6("2404:6800::5c"), "2404:6800:0000:0000:0000:0000:0000:005c")
  T.eq(U.full6("::1"), "0000:0000:0000:0000:0000:0000:0000:0001")
  T.eq(U.full6("fe80::"), "fe80:0000:0000:0000:0000:0000:0000:0000")
  T.eq(U.full6("2001:db8:1:2:3:4:5:6"), "2001:0db8:0001:0002:0003:0004:0005:0006")
  T.eq(U.full6("192.0.2.1"), "192.0.2.1")
  local r = {}; for i = 1, 5 do U.ring(r, i, 3) end
  T.same(r, { 3, 4, 5 })
  T.eq(U.r1(1.25), 1.3); T.eq(U.r1(-0.04), 0); T.eq(U.r2(0.125), 0.13)
end)

------------------------------------------------------------------ wifi_iw
T.test("wifi_iw: iw dev info", function()
  local W = require "jiospidown.probes.wifi_iw"
  local info = "Interface phy1-ap0\n\tifindex 12\n\twdev 0x100000002\n\taddr 02:00:5e:00:00:01\n\tssid Example Net\n\ttype AP\n" ..
               "\twiphy 1\n\tchannel 36 (5180 MHz), width: 80 MHz, center1: 5210 MHz\n\ttxpower 23.00 dBm\n"
  T.same(W.parse_info("phy1-ap0", info), { ifname = "phy1-ap0", ssid = "Example Net", channel = 36, band = 5, width = 80, txpower = 23 })
  local i24 = "Interface wl0\n\tssid x\n\tchannel 6 (2437 MHz), width: 20 MHz, center1: 2437 MHz\n"
  T.eq(W.parse_info("wl0", i24).band, 2.4)
  T.eq(W.parse_info("wl0", i24).txpower, nil, "no txpower line")
  T.eq(W.parse_info("wl0", "Interface wl0\n\ttype managed\n"), nil, "not an AP with a channel")
end)

T.test("wifi_iw: station dump (stock iw, with connected time)", function()
  local W = require "jiospidown.probes.wifi_iw"
  local dump = [[
Station 02:00:5e:00:00:0a (on phy0-ap0)
	inactive time:	350 ms
	rx bytes:	1234567
	rx packets:	2000
	tx bytes:	7654321
	tx packets:	3000
	tx retries:	120
	tx failed:	2
	signal:  	-61 [-63, -64] dBm
	tx bitrate:	866.7 MBit/s VHT-MCS 9 80MHz short GI VHT-NSS 2
	rx bitrate:	650.0 MBit/s VHT-MCS 7 80MHz short GI VHT-NSS 2
	connected time:	5025 seconds
Station 02:00:5e:00:00:0b (on phy0-ap0)
	signal:  	-80 dBm
]]
  local r = { ifname = "phy0-ap0", band = 5, channel = 36, ssid = "Example Net" }
  local st = W.parse_stations(r, dump, {})
  T.same(st["02:00:5e:00:00:0a"], { mac = "02:00:5e:00:00:0a", band = 5, ifname = "phy0-ap0", channel = 36, ssid = "Example Net",
    inactive = 350, rxb = 1234567, txb = 7654321, txp = 3000, txr = 120, txf = 2, sig = -61, link_tx = 866.7, link_rx = 650, conn = 5025,
    std = "ac", nss = 2 })
  T.eq(st["02:00:5e:00:00:0b"].sig, -80)
  T.eq(st["02:00:5e:00:00:0b"].txb, nil)
end)

-- fallback station parser tested inline above

------------------------------------------------------------------ hosts_neigh
T.test("hosts_neigh: /etc/hosts, ARP filter, IPv6 neighbours", function()
  local HN = require "jiospidown.probes.hosts_neigh"
  local i2n, v6 = HN.parse_hosts("127.0.0.1 localhost\n# 192.168.1.9 old\n192.168.1.20 laptop laptop.lan\n2001:db8::20 laptop\n")
  T.same(i2n, { ["127.0.0.1"] = "localhost", ["192.168.1.20"] = "laptop" })
  T.same(v6, { ["2001:db8::20"] = "laptop" })
  local arp = "IP address       HW type     Flags       HW address            Mask     Device\n" ..
    "192.168.1.20     0x1         0x2         02:00:5e:00:00:20     *        br-lan\n" ..
    "192.168.1.21     0x1         0x0         00:00:00:00:00:00     *        br-lan\n" ..
    "10.0.0.5         0x1         0x2         02:00:5e:00:00:30     *        br-lan\n" ..
    "192.168.1.22     0x1         0x2         02:00:5e:00:00:22     *        eth1\n"
  local m2i, i2m = HN.parse_arp(arp, "br-lan", "^192%.168%.1%.")
  T.same(m2i, { ["02:00:5e:00:00:20"] = "192.168.1.20" }, "incomplete, off-LAN and other-interface entries dropped")
  T.same(i2m, { ["192.168.1.20"] = "02:00:5e:00:00:20" })
  local n6 = HN.parse_neigh6("2001:db8::20 lladdr 02:00:5e:00:00:20 REACHABLE\nfe80::1 FAILED\nfe80::20 lladdr 02:00:5e:00:00:20 router STALE\n")
  T.same(n6, { { "2001:db8::20", "02:00:5e:00:00:20" }, { "fe80::20", "02:00:5e:00:00:20" } })
end)

------------------------------------------------------------------ flows_procfs
T.test("flows_procfs: conntrack lines", function()
  local F = require "jiospidown.probes.flows_procfs"
  local l = "ipv4     2 tcp      6 7430 ESTABLISHED src=192.168.1.20 dst=203.0.113.5 sport=51000 dport=443 packets=10 bytes=1200 " ..
            "src=203.0.113.5 dst=198.51.100.7 sport=443 dport=51000 packets=12 bytes=34000 [ASSURED] mark=0 zone=0 use=2"
  T.same({ F.parse(l) }, { "tcp", "192.168.1.20", "203.0.113.5", "51000", "443", 35200 })
  local u = "ipv4     2 udp      17 20 src=192.168.1.20 dst=192.0.2.53 sport=5353 dport=53 [UNREPLIED] src=192.0.2.53 dst=192.168.1.20 sport=53 dport=5353 mark=0 use=1"
  local p, s, d, sp, dp, b = F.parse(u)
  T.eq(p, "udp"); T.eq(dp, "53"); T.eq(b, 0, "no byte counters (accounting off)")
  T.eq(select(2, F.parse("ipv4 2 unknown 0 garbage")), nil)
  local hw = F.entry("ipv4 2 tcp 6 60 ESTABLISHED src=192.168.1.20 dst=203.0.113.5 sport=5000 dport=443 bytes=100 src=203.0.113.5 dst=192.168.1.20 sport=443 dport=5000 bytes=200 [HW_OFFLOAD]")
  T.eq(hw.offloaded, true); T.eq(hw.offload_kind, "hw")
  local sw = F.entry("ipv4 2 tcp 6 60 ESTABLISHED src=192.168.1.20 dst=203.0.113.5 sport=5000 dport=443 bytes=100 src=203.0.113.5 dst=192.168.1.20 sport=443 dport=5000 bytes=200 [OFFLOAD]")
  T.eq(sw.offloaded, true); T.eq(sw.offload_kind, "sw")
  T.eq(F.entry(l).offload_kind, nil)
end)

------------------------------------------------------------------ net_proc / system_proc
T.test("net_proc and system_proc on generic fixture", function()
  replay(function(tmp)
    local NP, SP = require "jiospidown.probes.net_proc", require "jiospidown.probes.system_proc"
    local nd = NP.netdev()
    T.ok(nd.lo, "loopback interface present")
    local tot, idle = SP.cpu(); T.ok(tot > 0 and idle > 0)
    local mt, ma = SP.meminfo(); T.ok(mt > 0 and ma > 0)
    T.ok(SP.uptime() > 0)
    T.eq(SP.rss(nil), 0)
  end)
end)

------------------------------------------------------------------ crash_pstore
T.test("crash_pstore: panic location and signature", function()
  local CP = require "jiospidown.probes.crash_pstore"
  local d = "<6>[  1.0] boot\n<1>[ 4562.12] Unable to handle kernel paging request at virtual address 0000000000000010\n" ..
            "<4>[ 4562.13] pc : mt7915_mcu_add_dev_info+0x30/0x90 [mt7915e]\n<0>[ 4562.20] Kernel panic - not syncing: Oops: Fatal exception\n"
  T.same(CP.last_crash(d), { fn = "mt7915_mcu_add_dev_info", module = "mt7915e" })
  T.same(CP.last_crash("Internal error: Oops\npc : do_thing+0x1/0x2\n"), { fn = "do_thing", module = nil })
  T.eq(CP.last_crash("just a normal shutdown log"), nil)
  T.eq(CP.last_crash(nil), nil)
  T.eq(CP.signature(d), "[ 4562.12] Unable to handle kernel paging request at virtual address 0000000000000010" .. #d)
  T.ok(CP.signature(d) ~= CP.signature(d .. "x"), "a new dump has a new signature")
  replay(function() T.eq(CP.dump(), nil) end)
end)

------------------------------------------------------------------ apps / dnsstate
T.test("apps: longest suffix wins; background hosts", function()
  local A = require "jiospidown.analytics.apps"
  T.eq(A.appof("tv.apple.com"), "Apple TV")
  T.eq(A.appof("www.apple.com"), "Apple")
  T.eq(A.appof("rr3---sn-abc.googlevideo.com"), "YouTube")
  T.eq(A.appof("music.youtube.com"), "YouTube Music")
  T.eq(A.appof("jiotv.jio.com"), "JioTV")
  T.eq(A.appof("deepseek.com"), "DeepSeek")
  T.eq(A.appof("tailscale.com"), "Tailscale")
  T.eq(A.appof("irctc.co.in"), "IRCTC")
  T.eq(A.appof("proton.me"), "Proton")
  T.eq(A.appof("cred.club"), "CRED")
  T.eq(A.appof("mail.google.com"), "Gmail")
  T.eq(A.appof("example.org"), nil)
  T.ok(A.background("logs.netflix.com")); T.ok(A.background("a.push.apple.com"))
  T.eq(A.background("www.netflix.com"), false)
  T.ok(A.SYSTEM.Apple and A.SYSTEM.Tailscale and not A.SYSTEM.Netflix)
  for _, a in ipairs(A.APPMAP) do T.eq(type(a[1]), "string"); T.ok(#a[2] > 0, a[1] .. " has domains") end
end)

T.test("dnsstate: answers name addresses through CNAME chains", function()
  local dns = require("jiospidown.analytics.dnsstate").dns
  local saved = { ip2dom = dns.ip2dom, old = dns.old, ndom = dns.ndom, cn = dns.cn, cnip = dns.cnip }
  dns.ip2dom, dns.old, dns.ndom, dns.cn, dns.cnip = {}, {}, 0, nil, false
  local ok, err = pcall(function()
    -- "reply www.netflix.com is <CNAME>" then the CDN name's addresses: they belong to netflix
    dns.put("www.netflix.com", "<CNAME>"); dns.put("cdn.example.net", "<CNAME>")
    dns.put("cdn.example.net", "203.0.113.10"); dns.put("cdn.example.net", "2001:db8::a")
    T.eq(dns.name("203.0.113.10"), "www.netflix.com")
    T.eq(dns.name("2001:0db8:0000:0000:0000:0000:0000:000a"), "www.netflix.com", "IPv6 stored in full form")
    -- an unknown name never takes an address that belongs to an app
    dns.cn = nil; dns.put("tracker.example.org", "203.0.113.10")
    T.eq(dns.name("203.0.113.10"), "www.netflix.com")
    dns.put("x.example.org", "NXDOMAIN"); T.eq(dns.name("NXDOMAIN"), nil, "not an address")
    -- the older generation still answers, and is promoted
    dns.old["198.51.100.9"] = "old.example.com"
    T.eq(dns.name("198.51.100.9"), "old.example.com"); T.eq(dns.ip2dom["198.51.100.9"], "old.example.com")
  end)
  for k, v in pairs(saved) do dns[k] = v end
  if not ok then error(err, 0) end
end)

------------------------------------------------------------------ mdns
T.test("mdns: AirPlay PTR + TXT answer", function()
  local MD = require "jiospidown.analytics.mdns"
  local function name(n) local o = {}; for p in n:gmatch("[^%.]+") do o[#o + 1] = string.char(#p) .. p end; return table.concat(o) .. "\0" end
  local function u16(v) return string.char(math.floor(v / 256), v % 256) end
  local function rr(nm, ty, rdata) return nm .. u16(ty) .. u16(1) .. "\0\0\0\120" .. u16(#rdata) .. rdata end
  local inst = name("Living Room._airplay._tcp.local")
  local txt = string.char(#"model=AppleTV14,1") .. "model=AppleTV14,1" .. string.char(#"srcvers=1") .. "srcvers=1"
  local pkt = "\0\0\132\0" .. u16(0) .. u16(2) .. u16(0) .. u16(0) .. rr(name("_airplay._tcp.local"), 12, inst) .. rr(inst, 16, txt)
  local ip = "192.0.2.77"
  MD.parse(pkt, ip)
  local ok, err = pcall(function()
    T.same(MD.info(ip), { n = "Living Room", m = "AppleTV14,1", s = { "airplay" } })
    T.eq(MD.info("192.0.2.78"), nil)
    MD.parse("\0\0\132\0\0\0\0\1\0\0\0\0\192\12\0\12", "192.0.2.79")   -- pointer loop: ignored, no crash
    T.eq(MD.info("192.0.2.79"), nil)
  end)
  MD.state.byip[ip] = nil
  if not ok then error(err, 0) end
end)

------------------------------------------------------------------ blackbox
T.test("blackbox: the file from before a reboot is kept, whatever the reason", function()
  local tmp = T.tmpdir()
  local BX = require "jiospidown.analytics.blackbox"
  local ok, err = pcall(function()
    BX.init({ cfg = { data_dir = tmp }, P = {}, names = {} })
    T.eq(BX.keep_prev(1000), nil)   -- no file yet
    local raw = sys.json.stringify({ saved = 900, snaps = { { 890, { { "aa:bb:cc:dd:ee:01", "5", -82, 4000 } } } }, klog = {} })
    sys.writef(tmp .. "/blackbox.json", raw)
    T.eq(BX.keep_prev(800), nil)    -- written after this boot: a collector restart, not a reboot
    T.eq(sys.readf(tmp .. "/blackbox-prev.json"), nil)
    local bb = BX.keep_prev(1000)
    T.eq(bb.saved, 900)
    T.eq(sys.readf(tmp .. "/blackbox-prev.json"), raw)
    T.match(BX.summary(bb), "^ Just before: aa:bb:cc:dd:ee:01 at %-82 dBm, quiet for 4 s%.$")
  end)
  os.execute("rm -rf " .. tmp)
  if not ok then error(err, 0) end
end)

------------------------------------------------------------------ history
T.test("history: a finished minute becomes a bar", function()
  local tmp = T.tmpdir()
  sys.setup({})
  local ok, err = pcall(function()
    local L = { cfg = { run_dir = tmp, data_dir = tmp, base = tmp, oneshot = true } }
    require("jiospidown.sync.queue").init(L)
    local H = require "jiospidown.analytics.history"
    L.P = H.load(tmp)
    require("jiospidown.analytics.insights").init(L)
    T.same(L.P.h1, { d = {}, u = {}, w = {}, c = {} }, "fresh history")
    local s = H.acc.h1.start
    H.tick(s + 10, 3.75e6, 0.75e6, 0, 4)
    H.tick(s + 20, 3.75e6, 0.75e6, 1.5e6, 6)
    T.eq(#L.P.h1.d, 0, "bar still filling")
    T.eq(H.totals(s + 20).h1.rx, 7.5e6, "the filling bar counts in the totals")
    H.tick(s + 70, 0, 0, 0, 0)
    T.same(L.P.h1.d, { 1 }, "7.5 MB in a minute = 1 Mbit/s")
    T.same(L.P.h1.u, { 0.2 }); T.same(L.P.h1.w, { 0.2 }); T.same(L.P.h1.c, { 5 }, "mean connection count")
    T.same(L.P.hb.h1.r, { 7500000 }); T.eq(H.acc.h1.start, s + 60)
    T.eq(H.totals(s + 70).h1.rx, 7.5e6)
  end)
  os.execute("rm -rf " .. tmp)
  if not ok then error(err, 0) end
end)
