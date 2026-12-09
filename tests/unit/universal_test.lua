-- Unit tests for Universal non-OpenWrt Linux & Broadcom probes (wifi_wl, hosts_leases fallbacks, config auto-detect)
local T = ...
local sys = require "jiospidown.sys"
local WL  = require "jiospidown.probes.wifi_wl"
local HL  = require "jiospidown.probes.hosts_leases"
local NP  = require "jiospidown.probes.net_proc"
local CAPS = require "jiospidown.caps"

T.test("wifi_wl.parse_status handles Broadcom 5 GHz and 2.4 GHz status blocks", function()
  local s5 = [[
SSID: "ASUS_5G"
Mode: Managed RSSI: 0 dBm SNR: 0 dB noise: -89 dBm Flags: 0x101
BSSID: AA:BB:CC:11:22:33 Capability: ESS
Chanspec: 5GHz channel 149 80MHz (0xe19b)
]]
  local r5 = WL.parse_status("eth6", s5)
  T.eq(r5.ifname, "eth6")
  T.eq(r5.ssid, "ASUS_5G")
  T.eq(r5.bssid, "aa:bb:cc:11:22:33")
  T.eq(r5.band, "5")
  T.eq(r5.channel, 149)
  T.eq(r5.width_mhz, 80)
  T.eq(r5.noise_dbm, -89)
  T.eq(r5.freq_mhz, 5745)

  local s2 = 'SSID: "Tomato_24"\nBSSID: 10:20:30:40:50:60\nChannel: 6\n'
  local r2 = WL.parse_status("eth1", s2)
  T.eq(r2.band, "2.4")
  T.eq(r2.channel, 6)
  T.eq(r2.width_mhz, 20)
  T.eq(WL.parse_status("eth1", ""), nil)
end)

T.test("wifi_wl.parse_sta_info extracts RSSI, rates, bytes, retries and PHY mode", function()
  local stText = [[
[STAINFO]
 idle 4 sec
 in network 912 sec
 tx total pkts: 12000
 tx failures: 2
 tx pkts retries: 48
 tx data bytes: 9876543
 rx data bytes: 12345678
 rate of last tx pkt: 866.7 Mbps
 rate of last rx pkt: 433.3 Mbps
 smoothed rssi: -53
 Flags: HE VHT HT
 NSS 2
]]
  local st = WL.parse_sta_info(stText)
  T.eq(st.signal, -53)
  T.eq(st.inactive_ms, 4000)
  T.eq(st.connected_s, 912)
  T.eq(st.tx_packets, 12000)
  T.eq(st.tx_retries, 48)
  T.eq(st.tx_failed, 2)
  T.eq(st.tx_rate, 866700000)
  T.eq(st.rx_rate, 433300000)
  T.eq(st.standard, "ax")
  T.eq(st.nss, 2)
  T.eq(WL.parse_sta_info(""), nil)
end)

T.test("caps registers wifi_wl candidate and hosts_leases covers non-OpenWrt lease paths", function()
  local found = false
  for _, name in ipairs(CAPS.CANDIDATES.wifi or {}) do
    if name == "jiospidown.probes.wifi_wl" then found = true end
  end
  T.ok(found, "wifi_wl listed in CAPS.CANDIDATES.wifi")

  local seen = {}
  for _, p in ipairs(HL.FALLBACKS or {}) do seen[p] = true end
  T.ok(seen["/var/lib/misc/dnsmasq.leases"], "Debian/Merlin dnsmasq lease fallback")
  T.ok(seen["/tmp/dnsmasq.leases"], "Tomato/DD-WRT dnsmasq lease fallback")

  local leases = HL.parse_dnsmasq("1800000000 aa:bb:cc:dd:ee:01 192.168.50.25 Phone 01:aa:bb:cc:dd:ee:01\n")
  T.eq(#leases, 1)
  T.eq(leases[1].mac, "aa:bb:cc:dd:ee:01")
  T.eq(leases[1].ip, "192.168.50.25")
  T.eq(leases[1].hostname, "Phone")
end)

T.test("wifi_wl probe detect/radios/stations work via replay fixture cmd/", function()
  local REPLAY = require "jiospidown.replay"
  local tmp = T.tmpdir()
  T.sh("mkdir -p " .. tmp .. "/cmd")
  local keyStatus = REPLAY.mangle("wl -i wl0 status 2>/dev/null")
  local keyAssoc = REPLAY.mangle("wl -i wl0 assoclist 2>/dev/null")
  local keySta = REPLAY.mangle("wl -i wl0 sta_info aa:bb:cc:11:22:33 2>/dev/null")
  T.writef(tmp .. "/cmd/" .. keyStatus, 'SSID: "Merlin_5G"\nBSSID: d4:5d:64:01:02:03\nChanspec: 5GHz channel 36 80MHz\nnoise: -91\n')
  T.writef(tmp .. "/cmd/" .. keyAssoc, 'assoclist AA:BB:CC:11:22:33\n')
  T.writef(tmp .. "/cmd/" .. keySta, 'smoothed rssi: -58\nrate of last tx pkt: 780 Mbps\nVHT\n')

  sys.setup({ replay = tmp, own = { RUN = tmp } })
  local ok, err = pcall(function()
    local score, why = WL.detect({ cfg = { wifi = { "wl0" } } })
    T.eq(score, 8)
    T.eq(why, "wl")
    local p = WL.new({ cfg = { wifi = { "wl0" } } })
    local rad = p:radios()
    T.eq(#rad, 1)
    T.eq(rad[1].bss[1].ssid, "Merlin_5G")
    local stas = p:stations()
    T.eq(stas["aa:bb:cc:11:22:33"].signal, -58)
    T.eq(stas["aa:bb:cc:11:22:33"].standard, "ac")
  end)
  sys.setup({})
  os.execute("rm -rf " .. tmp)
  if not ok then error(err, 0) end
end)

T.test("net_proc handles cidr arithmetic cleanly", function()
  T.eq(NP.cidr("192.168.50.1", 24), "192.168.50.0/24")
  T.eq(NP.cidr("10.0.5.99", 16), "10.0.0.0/16")
end)
