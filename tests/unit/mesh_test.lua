-- Multi-AP & Mesh Satellites unit tests (mesh.lua):
-- 802.11s peer/mpath parsers, LLDP neighbor parser, relayd MAC unrelaying,
-- 802.11k/v/r roaming parity audit, mesh-aware channel overlap advisor & AP candidates.
local T = ...
local MS = require "jiospidown.mesh"

T.test("mesh: parse_mesh_dump, parse_mesh_mpath, and parse_lldp", function()
  local dump = [[
Station b4:fb:e4:55:66:77 (on mesh0)
	signal:  	-58 dBm
	tx bitrate:	866.7 MBit/s
	rx bitrate:	780.0 MBit/s
	expected throughput:	612.4Mbps
	mesh plink:	ESTAB
]]
  local peers = MS.parse_mesh_dump(dump)
  T.eq(#peers, 1)
  T.eq(peers[1].mac, "b4:fb:e4:55:66:77")
  T.eq(peers[1].plink, "ESTAB")
  T.eq(peers[1].signal_dbm, -58)
  T.eq(peers[1].expected_mbps, 612.4)

  local mpath = "DEST ADDR         NEXT HOP          IFACE\nb4:fb:e4:55:66:77 b4:fb:e4:55:66:77 mesh0   0       142\n"
  local routes = MS.parse_mesh_mpath(mpath)
  T.eq(#routes, 1)
  T.eq(routes[1].dest, "b4:fb:e4:55:66:77")
  T.eq(routes[1].next_hop, "b4:fb:e4:55:66:77")

  local lldp = "lldp.lan2.chassis.name=Study-AP\nlldp.lan2.chassis.mgmt-ip=192.168.1.2\nlldp.lan2.chassis.mac=a4:2b:8c:10:20:30\n"
  local nbs = MS.parse_lldp(lldp)
  T.eq(#nbs, 1)
  T.eq(nbs[1].port, "lan2")
  T.eq(nbs[1].name, "Study-AP")
  T.eq(nbs[1].ip4, "192.168.1.2")
end)

T.test("mesh: unrelay_hosts separates behind-relayd MACs safely", function()
  local hosts = {
    { mac = "aa:bb:cc:dd:ee:01", ip4 = "192.168.1.50" },
    { mac = "aa:bb:cc:dd:ee:01", ip4 = "192.168.1.51" },
    { mac = "aa:bb:cc:dd:ee:02", ip4 = "192.168.1.52" },
  }
  local leases = { ["192.168.1.50"] = "11:22:33:44:55:01", ["192.168.1.51"] = "11:22:33:44:55:02" }
  local out, cnt = MS.unrelay_hosts(hosts, leases)
  T.eq(#out, 3)
  T.eq(cnt, 2)
  T.eq(out[1].mac, "11:22:33:44:55:01")
  T.eq(out[2].mac, "11:22:33:44:55:02")
end)

T.test("mesh: roaming parity audit, mesh-aware channel advice & AP candidates", function()
  local nodes = {
    { id = "self", name = "Main", self = true, radios = { { band = "2.4", channel = 1, width_mhz = 20 }, { band = "5", channel = 36, width_mhz = 80, mesh = true } }, roam_caps = { ft_r = true, mobility_domain = "4f57", rrm_k = true, bss_v = true } },
    { id = "ap1", name = "Bedroom", radios = { { band = "2.4", channel = 3, width_mhz = 20 }, { band = "5", channel = 36, width_mhz = 80, mesh = true } }, roam_caps = { ft_r = true, mobility_domain = "a1b2", rrm_k = true, bss_v = false } },
  }
  local audit = MS.audit_roaming(nodes)
  T.eq(#audit.issues >= 1, true)
  local adv = MS.channel_advice(nodes)
  -- 5 GHz mesh-to-mesh pair MUST be skipped; 2.4 GHz Ch 1 vs Ch 3 MUST warn
  T.eq(#adv, 1)
  T.eq(adv[1].band, "2.4")

  local cands = MS.ap_candidates({
    { mac = "60:32:b1:88:99:aa", ip4 = "192.168.1.48", name = "RE305-Repeater", vendor = "TP-Link" },
    { mac = "11:22:33:44:55:66", ip4 = "192.168.1.49", name = "Pixel 8", vendor = "Google" },
  }, nodes)
  T.eq(#cands, 1)
  T.eq(cands[1].mac, "60:32:b1:88:99:aa")
end)
