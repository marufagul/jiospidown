-- dev/redact-fixture.lua and dev/check-redaction.lua on a synthetic raw capture that has every
-- spelling the real Airtel capture had (2026-12-07), plus a few more. The first redactor leaked
-- device MACs from a pstore dump: iptables log lines carry `MAC=<dst>:<src>:<type>` (14 octets),
-- which its "whole MAC only" rule skipped; it also kept 8-group IPv6 addresses made only of
-- decimal digits (taken for clock times) and the hex addresses in /proc/net/tcp.
local T = ...
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
local REDACT, CHECK = T.ROOT .. "/dev/redact-fixture.lua", T.ROOT .. "/dev/check-redaction.lua"

-- private values (all made up, but shaped like the real ones)
local P = {
  mac1 = "8c:4f:00:12:34:56", mac2 = "A4:5E:60:AB:CD:EF", mac3 = "3c:22:fb:01:02:03", mac4 = "d8:3a:dd:44:55:66",
  mac5 = "70:b3:d5:77:88:99", router = "00:e0:4c:10:20:30",
  wan4 = "100.85.17.42", peer4 = "223.182.9.1", pub4 = "52.95.110.1",
  v6 = "2401:4900:1234:5678:1111:2222:3333:4444", v6b = "2401:4900:abcd:1::5", ula = "fd12:3456:789a::1",
  ssid = "Sharma Home 5G", ssid2 = "PrivateNet", host1 = "Rahuls-iPhone", host2 = "tab", host3 = "Living-Room-TV",
}
local function rawdir()
  local d = T.tmpdir() .. "/raw"
  local function w(rel, s) os.execute("mkdir -p " .. q((d .. "/" .. rel):match("^(.*)/"))); T.writef(d .. "/" .. rel, s) end
  w("fs/proc/net/dev", "Inter-|   Receive\n face |bytes\n    lo: 1 2\n   br0: 3 4\n wlan0: 5 6\nppp111: 7 8\n")
  -- the real pstore shapes: iptables lines with MAC=dst:src:type (upper and lower case), the
  -- driver's keep-alive line, a MAC followed by a colon, IPv6 in full form
  w("fs/sys/fs/pstore/dmesg-ramoops-0", table.concat({
    "<7>[ 3719.786320] RemoteMGNT: Action=DROP IN=br0 OUT= MAC=ff:ff:ff:ff:ff:ff:" .. P.mac1 .. ":08:00 SRC=192.168.1.2 DST=255.255.255.255",
    "<7>[ 3720.100000] RemoteMGNT: Action=DROP IN=br0 OUT= MAC=" .. P.router:upper() .. ":" .. P.mac2 .. ":86:DD SRC=" .. P.v6 .. " DST=" .. P.ula,
    "<7>[ 3721.000000] RemoteMGNT: Action=DROP IN=ppp111 OUT= MAC= SRC=" .. P.pub4 .. " DST=" .. P.wan4 .. " LEN=60",
    "<4>[ 3722.000000] RTW: Keep alive " .. P.mac3:upper() .. " status: 0",
    "<4>[ 3723.000000] RTW: " .. P.mac4 .. ": disassoc from " .. P.ssid .. " (" .. P.host1 .. ")",
    "<4>[ 3724.000000] vendor: sta " .. P.mac5:gsub(":", "-") .. " bare " .. P.mac1:gsub(":", "") .. " cisco 8c4f.0012.3456",
    "<0>[ 3725.000000] Unable to handle kernel NULL pointer dereference at virtual address 0000000000000148",
    "<0>[ 3725.000000] x12: ffffff8008a1b2c3 x11: 0000000000000000",
  }, "\n") .. "\n")
  w("fs/proc/net/tcp", "  sl  local_address rem_address   st\n   0: 0101A8C0:1F90 00000000:0000 0A 00000000:00000000\n" ..
    "   1: 2A115564:D3A2 016E5F34:01BB 01 00000000:00000000\n")   -- 100.85.17.42:54178 -> 52.95.110.1:443
  w("fs/proc/net/tcp6", "  sl  local_address remote_address st\n   0: 00490124785634122222111144443333:0050 00000000000000000000000000000000:0000 0A\n")
  w("fs/proc/net/nf_conntrack", "ipv6     10 tcp      6 300 ESTABLISHED src=" .. P.v6 .. " dst=2606:4700:4700:0000:0000:0000:0000:1111 sport=1 dport=443\n" ..
    "ipv4     2 tcp      6 300 ESTABLISHED src=192.168.1.5 dst=" .. P.pub4 .. " sport=2 dport=443 src=" .. P.pub4 .. " dst=" .. P.wan4 .. "\n")
  w("cmd/iw_dev_wlan0_info", "Interface wlan0\n\tifindex 11\n\taddr " .. P.router .. "\n\tssid " .. P.ssid:gsub(" ", "\\x20") .. "\n\ttype AP\n\twiphy 0\n")
  w("cmd/iw_dev_wlan1_info", "Interface wlan1\n\taddr " .. P.router .. "\n\tssid " .. P.ssid2 .. "\n\ttype AP\n")
  w("cmd/uci_-q_show_wireless", "wireless.wl0=wifi-iface\nwireless.wl0.ssid='" .. P.ssid .. "'\nwireless.wl0.key='hunter22'\n" ..
    "wireless.wl9=wifi-iface\nwireless.wl9.ssid='AP'\nwireless.wl8.ssid='OpenWrt'\n")
  w("cmd/ubus_call_hostapd.wlan0_get_status", '{\n\t"ssid": "' .. P.ssid .. '",\n\t"bssid": "' .. P.router .. '"\n}\n')
  w("cmd/uci_-q_show_network", "network.wan=interface\nnetwork.wan.proto='pppoe'\nnetwork.wan.username='user@isp'\nnetwork.wan.password='pw'\n")
  w("fs/etc/hosts", "127.0.0.1 localhost\n192.168.1.5 " .. P.host1 .. "\n192.168.1.6 " .. P.host2 .. "\n" .. P.v6b .. " " .. P.host3 .. " " .. P.host3 .. ".lan\n192.168.1.7 wlan0\n")
  w("cmd/ubus_call_luci-rpc_getHostHints", '{\n\t"' .. P.mac1 .. '": {\n\t\t"ipaddrs": [ "192.168.1.5" ],\n\t\t"name": "' .. P.host1 .. '"\n\t}\n}\n')
  w("cmd/ip_-6_neigh_show_dev_br0", "fe80::8e4f:ff:fe12:3456 lladdr " .. P.mac1 .. " STALE\n" .. P.v6 .. " lladdr " .. P.mac2:lower() .. " REACHABLE\n")
  w("cmd/ip_-4_addr_show", "23: ppp111: <POINTOPOINT>\n    inet " .. P.wan4 .. " peer " .. P.peer4 .. "/32 scope global ppp111\n")
  return d
end

local function run(raw, out)
  return T.sh("lua " .. q(REDACT) .. " " .. q(raw) .. " " .. q(out) .. " 2>&1; echo rc=$?")
end
local function check(raw, out) return T.sh("lua " .. q(CHECK) .. " " .. q(raw) .. " " .. q(out) .. " 2>&1; echo rc=$?") end

T.test("redact-fixture: free text (pstore), every MAC spelling, hex addresses, SSIDs, names", function()
  local raw = rawdir(); local out = raw:gsub("/raw$", "/out")
  T.match(run(raw, out), "rc=0")
  local all = T.sh("cat $(find " .. q(out) .. " -type f)")
  local low = all:lower()
  for k, v in pairs(P) do
    if k:match("^mac") or k == "router" then T.ok(not low:find(v:lower(), 1, true), k .. " left in the output")
    elseif k == "host2" then T.ok(not all:find("%f[%w]" .. v .. "%f[%W]"), k .. " left in the output")
    else T.ok(not all:find(v, 1, true), k .. " left in the output") end
  end
  -- the spellings around them survive
  local pst = T.readf(out .. "/fs/sys/fs/pstore/dmesg-ramoops-0")
  T.match(pst, "MAC=ff:ff:ff:ff:ff:ff:02:00:5e:10:%x%x:%x%x:08:00 SRC=192%.168%.1%.2 DST=255%.255%.255%.255", "iptables chain, broadcast kept")
  T.match(pst, "MAC=02:00:5E:10:%x%x:%x%x:02:00:5E:10:%x%x:%x%x:86:DD SRC=2001:0db8:ffff:", "upper-case chain stays upper case")
  T.match(pst, "Keep alive 02:00:5E:10:%x%x:%x%x status")
  T.match(pst, "RTW: 02:00:5e:10:%x%x:%x%x: disassoc from ExampleNet%-%d+ %(Host%-%d+%)")
  T.match(pst, "sta 02%-00%-5e%-10%-%x%x%-%x%x bare 02005e10%x%x%x%x cisco 0200%.5e10%.%x%x%x%x")
  T.match(pst, "x12: ffffff8008a1b2c3", "kernel registers untouched")
  T.match(pst, "DST=100%.64%.0%.%d")
  T.ok(not T.readf(out .. "/fs/proc/net/tcp"):find("2A115564", 1, true), "hex WAN address in tcp")
  T.match(T.readf(out .. "/fs/proc/net/tcp"), "0101A8C0:1F90", "private hex address kept")
  T.ok(not T.readf(out .. "/fs/proc/net/tcp6"):find("00490124", 1, true), "hex IPv6 in tcp6")
  T.match(T.readf(out .. "/fs/proc/net/nf_conntrack"), "dst=2606:4700:4700:0000:0000:0000:0000:1111", "public resolver kept")
  local iw = T.readf(out .. "/cmd/iw_dev_wlan0_info")
  T.match(iw, "\tssid ExampleNet%-%d+\n\ttype AP\n", "escaped SSID mapped, 'type AP' untouched")
  local uci = T.readf(out .. "/cmd/uci_-q_show_wireless")
  T.match(uci, "wl0%.ssid='ExampleNet%-%d+'"); T.match(uci, "wl0%.key='REDACTED'")
  T.match(uci, "wl9%.ssid='ExampleNet%-%d+'", "short SSID replaced where it is an SSID")
  T.match(uci, "wl8%.ssid='OpenWrt'", "stock SSID kept")
  T.ok(iw:match("ssid (ExampleNet%-%d+)") == uci:match("wl0%.ssid='(ExampleNet%-%d+)'"), "iw-escaped and raw SSID map to the same name")
  local net = T.readf(out .. "/cmd/uci_-q_show_network")
  T.match(net, "username='REDACTED'"); T.match(net, "password='REDACTED'")
  local hosts = T.readf(out .. "/fs/etc/hosts")
  T.match(hosts, "192%.168%.1%.6 Host%-%d+\n", "3-letter host name"); T.match(hosts, "Host%-%d+%.lan"); T.match(hosts, "192%.168%.1%.7 wlan0\n")
  T.match(hosts, "127%.0%.0%.1 localhost")
  -- the same MAC gets the same replacement everywhere
  local m1 = T.readf(out .. "/cmd/ubus_call_luci-rpc_getHostHints"):match('"(02:00:5e:10:%x%x:%x%x)"')
  T.ok(m1 and T.readf(out .. "/cmd/ip_-6_neigh_show_dev_br0"):find("lladdr " .. m1, 1, true), "consistent MAC mapping")
  -- and the independent check agrees
  local c = check(raw, out)
  T.match(c, "redaction check: OK %(0 leaks%)"); T.match(c, "rc=0")
  os.execute("rm -rf " .. q(raw:gsub("/raw$", "")))
end)

T.test("check-redaction: finds a leak, never prints the value", function()
  local raw = rawdir(); local out = raw:gsub("/raw$", "/out")
  T.match(run(raw, out), "rc=0")
  -- undo the redaction of one file: the pstore dump
  os.execute("cp " .. q(raw .. "/fs/sys/fs/pstore/dmesg-ramoops-0") .. " " .. q(out .. "/fs/sys/fs/pstore/dmesg-ramoops-0"))
  local c = check(raw, out)
  T.match(c, "rc=1"); T.match(c, "FAILED")
  T.match(c, "MAC%s+found%s+%d+%s+leaked [1-9]")
  T.match(c, "SSID%s+found%s+%d+%s+leaked [1-9]")
  for _, v in pairs(P) do T.ok(not c:lower():find(v:lower(), 1, true), "check output shows a private value") end
  os.execute("rm -rf " .. q(raw:gsub("/raw$", "")))
end)
