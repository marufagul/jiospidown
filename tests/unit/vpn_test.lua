-- VPN & Policy Routing unit tests: WireGuard .conf parsing, wg dump parser,
-- nftables PBR + Strict Kill Switch + IPv6 Leak Shield + offload bypass rules.
local T = ...
local VPN = require "jiospidown.vpn"

T.test("vpn: parse_wg_conf handles standard IPv4+IPv6 client configs and rejects bad keys", function()
  local conf = [[
[Interface]
PrivateKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
Address = 10.2.0.2/32, fd00::2/128
DNS = 10.2.0.1
MTU = 1420

[Peer]
PublicKey = BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=
Endpoint = [2001:db8::1]:51820
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
]]
  local p, why = VPN.parse_wg_conf(conf)
  T.ok(p, why)
  T.eq(p.address4, "10.2.0.2/32")
  T.eq(p.dns, "10.2.0.1")
  T.eq(p.endpoint_host, "2001:db8::1")
  T.eq(p.endpoint_port, 51820)
  T.eq(p.mtu, 1420)
  local bad, bwhy = VPN.parse_wg_conf("[Interface]\nPrivateKey = short\n")
  T.eq(bad, nil); T.eq(bwhy, "missing_private_key")
end)

T.test("vpn: parse_wg_all_dump totals rx/tx and builds nftables kill-switch + IPv6 leak shield", function()
  local dump = "wg0\tpriv\tpub0\t0\toff\nwg0\tpeer1\tpsk\t1.2.3.4:51820\t0.0.0.0/0\t1700000000\t1000\t2000\t25\n"
  local d = VPN.parse_wg_all_dump(dump)
  T.eq(d.wg0.rx_bytes, 1000); T.eq(d.wg0.tx_bytes, 2000)

  local tunnels = {
    { id = "wg_proton", ifname = "wg_proton", up = false, has_v6 = false, dns_ip = "10.2.0.1" },
  }
  local policy = {
    tunnels = {
      wg_proton = {
        enabled = true,
        kill_switch = true,
        ipv6_leak_shield = true,
        dns_via_vpn = true,
        devices = { "aa:bb:cc:dd:ee:01", "aa:bb:cc:dd:ee:02" },
      },
    },
  }
  local nft = VPN.build_nft(tunnels, policy, { lan = "br-lan", wan = "wan" })
  T.match(nft, "table inet jiospidown_pbr")
  T.match(nft, "aa:bb:cc:dd:ee:01")
  T.match(nft, "jiospidown VPN kill switch")
  T.match(nft, "jiospidown IPv6 leak shield")
  T.match(nft, "dnat ip to 10%.2%.0%.1:53")
  T.match(nft, "ct mark set meta mark")
end)

T.test("vpn: block_dot 853 guard, boot guard, nft counters, conflicts & leak scorer", function()
  local tunnels = {
    { id = "wg_proton", name = "Proton", ifname = "wg_proton", up = true, has_v6 = false, dns_ip = "10.2.0.1" },
  }
  local policy = {
    tunnels = {
      wg_proton = {
        enabled = true, kill_switch = true, ipv6_leak_shield = true,
        dns_via_vpn = true, block_dot = true,
        devices = { "aa:bb:cc:dd:ee:01" },
      },
    },
  }
  local nft = VPN.build_nft(tunnels, policy, { lan = "br-lan", wan = "wan" })
  T.match(nft, "jiospidown DoT/DoQ guard")
  T.match(nft, "853")

  local guard = VPN.build_boot_guard(tunnels, policy, { lan = "br-lan" })
  T.match(guard, "table inet jiospidown_guard")
  T.match(guard, "chain input")
  T.match(guard, "chain forward")

  local ctrs = VPN.parse_nft_counters('counter packets 42 bytes 5040 comment "jiospidown DoT/DoQ guard"\n')
  T.eq(ctrs["jiospidown DoT/DoQ guard"].packets, 42)

  local conf = VPN.audit_conflicts(policy, "firewall.pf1=redirect\nfirewall.pf1.name='Plex'\nfirewall.pf1.dest_ip='192.168.1.20'\nfirewall.pf1.src_dport='32400'\n", "mwan3.globals.mmx_mask='0x3F00'\n")
  T.eq(#conf >= 1, true)

  local rep = VPN.score_leak_test(tunnels[1], policy.tunnels.wg_proton, { exit_ip = "10.2.0.2", dns_ok = true, boot_guard_ok = true, pbr_active = true, counters = ctrs })
  T.eq(rep.grade, "A+")
  T.eq(rep.score, 100)
end)
