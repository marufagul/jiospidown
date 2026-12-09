-- Unit tests for Jio-specific modular extensions (jio/wan, jio/dot, jio/storage, jio/homelab)
local T = ...
local JWAN = require "jiospidown.jio.wan"
local JDOT = require "jiospidown.jio.dot"
local JSTG = require "jiospidown.jio.storage"
local JHL  = require "jiospidown.jio.homelab"
local CMD  = require "jiospidown.commands"

T.test("jio.wan parses VLAN, 464XLAT, IPv6 PD and WED offload", function()
  local topo = { wan = { ifname = "wan.1015", phys_ifname = "wan.1015", proto = "dhcp", prefix6 = "2001:db8:aa::/56" } }
  local dump = { interface = { { interface = "wan_4", proto = "464xlat", l3_device = "464-clat", up = true, ["ipv4-address"] = { { address = "192.0.0.2" } } } } }
  local w = JWAN.from(topo, dump, "", { software = true, hardware = true, wed = true }, true)
  T.eq(w.vlan, 1015)
  T.eq(w.ipv6_pd, "2001:db8:aa::/56")
  T.eq(w.clat.up, true)
  T.eq(w.clat.ifname, "464-clat")
  T.eq(w.offload.wed, true)
  T.eq(w.offload.nlbwmon, true)
end)

T.test("jio.dot classifies generic DoT presets without exposing private domains", function()
  local st = [[
stubby.global=stubby
stubby.global.dns_transport='GETDNS_TRANSPORT_TLS'
stubby.global.listen_address='127.0.0.1@5453'
stubby.@resolver[0]=resolver
stubby.@resolver[0].address='9.9.9.9'
stubby.@resolver[0].tls_auth_name='dns.quad9.net'
]]
  local dh = "dhcp.@dnsmasq[0]=dnsmasq\ndhcp.@dnsmasq[0].server='127.0.0.1#5453'\n"
  local d = JDOT.parse(st, dh, "1234", true)
  T.eq(d.installed, true); T.eq(d.running, true); T.eq(d.preset, "quad9"); T.eq(d.provider, "Quad9")
  T.eq(d.dnsmasq_forwarded, true)
  local c, why = CMD.validate("dot_preset", { preset = "cloudflare" })
  T.eq(why, nil); T.eq(c.preset, "cloudflare")
  local bad, bwhy = CMD.validate("dot_preset", { preset = "invalid" })
  T.eq(bad, nil); T.eq(bwhy, "dot_preset")
end)

T.test("jio.storage detects USB NAS mounts, SMB and MiniDLNA", function()
  local cands = { { path = "/mnt/sda1", fstype = "ntfs3", kind = "usb_fat", total = 1000, free = 500, at_boot = true } }
  local dl = "minidlna.config=minidlna\nminidlna.config.enabled='1'\nminidlna.config.port='8200'\nminidlna.config.friendly_name='JioMedia'\n"
  local s4 = "samba4.@sambashare[0]=share\n"
  local r = JSTG.from(cands, { data_dir = "/mnt/sda1/jiospidown" }, s4, "samba4", dl, { smbd = "100 101", minidlna = "200" })
  T.eq(#r.usb_mounts, 1); T.eq(r.db_on_usb, true); T.eq(r.smb.kind, "samba4"); T.eq(r.smb.running, true); T.eq(r.dlna.port, 8200); T.eq(r.dlna.running, true)
end)

T.test("jio.homelab detects hgw-voice, usb9100 and wg/tun interfaces and stays nil when empty", function()
  T.eq(JHL.from({}, "", "", "", {}, ""), nil)
  local r = JHL.from({ hgw = true, usb9100 = true }, "  0: 00000000:238C 00000000:0000 0A ", "", "5: tun20: <POINTOPOINT,MULTICAST,NOARP,UP,LOWER_UP>", {}, "hgw-voice")
  T.eq(r.voice.running, true); T.eq(r.printer.running, true); T.eq(r.tunnels[1].ifname, "tun20")
end)
