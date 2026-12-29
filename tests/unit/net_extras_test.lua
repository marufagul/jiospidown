-- Step 4 helpers: zero-RAM OUI unpack/seek, VLAN-aware WoL magic packets, DNS watchdog query/reply,
-- CGNAT & self-lockout detection, PPPoE PADT session parsing.
local T = ...
local OUI = require "jiospidown.analytics.oui"
local WOL = require "jiospidown.analytics.wol"
local DNSG = require "jiospidown.analytics.dnsguard"
local NETT = require "jiospidown.nettools"

T.test("oui: private MAC detection, unpack_lines and disk seek lookup", function()
  T.eq(OUI.is_private_mac("02:00:5e:00:00:01"), true, "locally administered bit set")
  T.eq(OUI.is_private_mac("00:11:22:33:44:55"), false)
  local tmp = T.tmpdir()
  local lines = {
    "#cortex-oui 1",
    "#6", "0\tXerox", "1122\tApple", "11\tNothing",
    "#7", "1034560\tSubBrand",
    "#9", "001122334\tTinyMaker", "408792001\tBigDeltaCorp", "4b9660c77\tTopRangeLtd",
  }
  local i = 0
  local n = OUI.unpack_lines(function() i = i + 1; return lines[i] end, tmp)
  T.eq(n, 7)
  T.eq(OUI.ready(tmp), true)
  T.same(OUI.lookup(tmp, "00:00:00:aa:bb:cc"), { vendor = "Xerox", source = "oui" })
  T.same(OUI.lookup(tmp, "00:11:22:aa:bb:cc"), { vendor = "Apple", source = "oui" })
  T.same(OUI.lookup(tmp, "00:11:33:aa:bb:cc"), { vendor = "Nothing", source = "oui" })
  T.same(OUI.lookup(tmp, "10:34:56:00:11:22"), { vendor = "SubBrand", source = "oui" })
  T.same(OUI.lookup(tmp, "00:11:22:33:40:00"), { vendor = "TinyMaker", source = "oui" })
  T.same(OUI.lookup(tmp, "40:98:b4:33:50:aa"), { vendor = "BigDeltaCorp", source = "oui" })
  T.same(OUI.lookup(tmp, "8c:2f:14:fa:c0:99"), { vendor = "TopRangeLtd", source = "oui" })
  T.same(OUI.lookup(tmp, "02:aa:bb:cc:dd:ee"), { vendor = nil, source = "private" })
  os.execute("rm -rf " .. tmp)
end)

T.test("wol: 102-byte magic packet and 10M standby link check", function()
  local pkt = WOL.packet("00:11:22:33:44:55")
  T.eq(#pkt, 102)
  T.eq(pkt:sub(1, 6), string.rep("\255", 6))
  T.eq(pkt:sub(7, 12), string.char(0x00, 0x11, 0x22, 0x33, 0x44, 0x55))
  T.eq(WOL.packet("bad"), nil)
  T.eq(WOL.is_standby_link(10, true), true)
  T.eq(WOL.is_standby_link(1000, true), false)
end)

T.test("dnsguard: RFC 1035 query and reply parsing", function()
  local pkt, id = DNSG.build_query("probe.example.com", 0x1234)
  T.eq(pkt:byte(1) * 256 + pkt:byte(2), 0x1234)
  -- build minimal NOERROR response (QR=1 -> 0x81, rcode=0 -> 0x80) and SERVFAIL (rcode=2 -> 0x82)
  local ok_rep = "\18\52\129\128" .. string.rep("\0", 8)
  local fail_rep = "\18\52\129\130" .. string.rep("\0", 8)
  T.eq(DNSG.parse_reply(ok_rep, 0x1234), true)
  local ok2, why2 = DNSG.parse_reply(fail_rep, 0x1234)
  T.eq(ok2, false); T.eq(why2, "rcode_2")
end)

T.test("nettools: CGNAT classification, lockout guard and proc pppoe parser", function()
  T.eq(NETT.cgnat_kind("100.64.12.9"), "cgnat")
  T.eq(NETT.cgnat_kind("10.0.0.2"), "private_nat")
  T.eq(NETT.cgnat_kind("203.0.113.5"), "public")
  T.eq(NETT.nat4_state("203.0.113.5", "198.51.100.9").status, "double_nat")
  T.eq(NETT.check_lockout("aa:bb:cc:dd:ee:01", "AA:BB:CC:DD:EE:01", false), nil)
  T.eq(NETT.check_lockout("aa:bb:cc:dd:ee:01", "AA:BB:CC:DD:EE:01", true), true)
  T.eq(NETT.check_lockout("aa:bb:cc:dd:ee:01", "aa:bb:cc:dd:ee:02", false), true)
  local p = NETT.parse_proc_pppoe("Id       Address              Device\n0a1b     00:11:22:33:44:55    eth0\n")
  T.eq(#p, 1); T.eq(p[1].sid_hex, "0a1b"); T.eq(p[1].dev, "eth0")
end)
