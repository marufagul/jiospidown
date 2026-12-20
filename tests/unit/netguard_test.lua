-- Edge Shield unit tests (netguard.lua):
-- kernel CVE-2026-139281 check, WAN ICMPv4/v6 nft rules, stale IPv6 unreachable route parser,
-- Lua-5.1-safe PPPoE PADT Ethernet frame builder, mwan3/Tailscale mark audit, sysupgrade keep-list.
local T = ...
local NG = require "jiospidown.netguard"

T.test("netguard: parse_kver and CVE-2026-139281 kernel vulnerability check", function()
  T.same(NG.parse_kver("6.6.63-openwrt"), { major = 6, minor = 6, patch = 63 })
  T.eq(NG.needs_v6_frag_guard("6.6.63"), true)
  T.eq(NG.needs_v6_frag_guard("6.6.75"), false)
  T.eq(NG.needs_v6_frag_guard("6.12.5"), true)
  T.eq(NG.needs_v6_frag_guard("6.12.10"), false)
  T.eq(NG.needs_v6_frag_guard("5.15.170"), true)
  T.eq(NG.needs_v6_frag_guard("5.15.176"), false)
end)

T.test("netguard: build_shield_nft emits frag guard and WAN ping rules", function()
  local nft = NG.build_shield_nft({ v6_frag_guard = true, wan_ping_v4 = false, wan_ping_v6 = true }, "wan", "6.6.63")
  T.match(nft, "table inet jiospidown_shield")
  T.match(nft, "ip6 nexthdr 44 counter drop")
  T.match(nft, "icmp type echo%-request counter drop")
  T.match(nft, "icmpv6 type echo%-request limit rate 5/second accept")
  T.eq(NG.build_shield_nft({ v6_frag_guard = false }, "wan", "6.12.20"), nil)
end)

T.test("netguard: stale IPv6 route finder, PPPoE PADT frame, mark audit & keep-list", function()
  local stale = NG.find_stale_v6_routes("unreachable 2409:40d2:114a::/48 dev lo metric 2147483647\nunreachable fe80::/64 dev lo\n")
  T.eq(#stale, 1)
  T.eq(stale[1], "2409:40d2:114a::/48")

  local frame = NG.build_pppoe_padt_frame("aa:bb:cc:dd:ee:ff", "11:22:33:44:55:66", "1a2b")
  T.eq(#frame, 20)
  T.eq(frame:byte(13), 0x88)
  T.eq(frame:byte(14), 0x63)
  T.eq(frame:byte(16), 0xa7)
  T.eq(frame:byte(17), 0x1a)
  T.eq(frame:byte(18), 0x2b)

  local ma = NG.audit_ts_mwan_mark("mwan3.globals.mmx_mask='0x3F00'\n", "ts-input")
  T.eq(ma.conflict, true)
  T.eq(ma.recommended_mask, "0x0F00")

  local merged, added = NG.sync_keeplist_text("/etc/config/jiospidown\n", { "/etc/config/jiospidown", "/etc/tailscale/" })
  T.eq(added, 1)
  T.match(merged, "/etc/tailscale/")
end)
