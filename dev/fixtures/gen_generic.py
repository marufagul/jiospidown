#!/usr/bin/env python3
"""Generate tests/fixtures/generic-synthetic/: a stock OpenWrt 25.12 router (mt76 radios
phy0-ap0 / phy1-ap0, br-lan, PPPoE on wan, dnsmasq with log-queries=extra) for the formats a
container cannot produce. ALL SYNTHETIC. Formats follow the OpenWrt sources:
  iw station dump      iw station.c (mt76 prints signal per chain, signal avg, connected time)
  hostapd get_clients  hostapd src/ap/ubus.c (rate in kbit/s, bytes/packets/airtime objects)
  network.interface    netifd interface dump (l3_device pppoe-wan, ipv4-address with ptpaddress)
  dnsmasq extra log    "<serial> <client>/<port> query[A] name from client" (dnsmasq --log-queries=extra)
  conntrack            [OFFLOAD] / [HW_OFFLOAD] flags from nf_flow_table
The /proc files that do not depend on Wi-Fi come from the 25.12 test container
(tests/fixtures/container-25.12.6). Used by the generic-profile smoke tests; not a golden.

    python3 -I dev/fixtures/gen_generic.py
"""
import json, os, shutil

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, '..', '..', 'tests', 'fixtures', 'generic-synthetic')
CONT = os.path.join(HERE, '..', '..', 'tests', 'fixtures', 'container-25.12.6')
CLOCK = 1796488850

def w(rel, data, frame=None):
    p = os.path.join(ROOT, 'frames', str(frame), rel) if frame else os.path.join(ROOT, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, 'w') as f: f.write(data)

def mac(n): return '02:00:5e:20:00:%02x' % n

STA = [  # n, ifname, ip, host, sig, chains, tx, rx, rxb, txb, connected
    (1, 'phy1-ap0', 21, 'Laptop-1', -47, '[-50, -49]', '1200.9 MBit/s 80MHz HE-MCS 11 HE-NSS 2 HE-GI 0 HE-DCM 0', '864.8 MBit/s 80MHz HE-MCS 8 HE-NSS 2 HE-GI 0 HE-DCM 0', 1847268, 9418392, 3600),
    (2, 'phy1-ap0', 22, 'Phone-2', -63, '[-66, -65]', '573.5 MBit/s 80MHz HE-MCS 5 HE-NSS 2 HE-GI 0 HE-DCM 0', '432.3 MBit/s 80MHz HE-MCS 4 HE-NSS 2 HE-GI 0 HE-DCM 0', 7123001, 91230011, 1200),
    (3, 'phy0-ap0', 23, 'Plug-3', -71, '[-73, -74]', '72.2 MBit/s MCS 7 short GI', '1.0 MBit/s', 12001, 23002, 86000),
]

def dump(ifname, k):
    o = ''
    for n, ifn, ip, host, sig, ch, tx, rx, rxb, txb, conn in STA:
        if ifn != ifname: continue
        o += ('Station %s (on %s)\n\tinactive time:\t%d ms\n\trx bytes:\t%d\n\trx packets:\t%d\n\ttx bytes:\t%d\n\ttx packets:\t%d\n'
              '\ttx retries:\t%d\n\ttx failed:\t2\n\trx drop misc:\t0\n\tsignal:  \t%d %s dBm\n\tsignal avg:\t%d %s dBm\n'
              '\ttx duration:\t123456 us\n\trx duration:\t654321 us\n\tairtime weight: 256\n\ttx bitrate:\t%s\n\trx bitrate:\t%s\n'
              '\texpected throughput:\t600.000Mbps\n\tauthorized:\tyes\n\tauthenticated:\tyes\n\tassociated:\tyes\n\tpreamble:\tlong\n'
              '\tWMM/WME:\tyes\n\tMFP:\t\tyes\n\tTDLS peer:\tno\n\tDTIM period:\t2\n\tbeacon interval:100\n\tshort slot time:yes\n'
              '\tconnected time:\t%d seconds\n\tassociated at [boottime]:\t12.345s\n\tassociated at:\t%d ms\n\tcurrent time:\t%d ms\n'
              % (mac(n), ifn, 200 + 10 * k, rxb + 50000 * k, rxb // 1400, txb + 900000 * k, txb // 1400, 312 + k, sig, ch, sig + 1, ch,
                 tx, rx, conn + 2 * k, (CLOCK - conn) * 1000, (CLOCK + 2 * k) * 1000))
    return o

def get_clients(ifname, freq, k):
    cl = {}
    for n, ifn, ip, host, sig, ch, tx, rx, rxb, txb, conn in STA:
        if ifn != ifname: continue
        cl[mac(n)] = {'auth': True, 'assoc': True, 'authorized': True, 'preauth': False, 'wds': False, 'wmm': True, 'ht': True,
                      'vht': ifname == 'phy1-ap0', 'he': True, 'wps': False, 'mfp': True, 'rrm': [0, 0, 0, 0, 0], 'aid': n,
                      'bytes': {'rx': rxb + 50000 * k, 'tx': txb + 900000 * k}, 'airtime': {'rx': 654321, 'tx': 123456},
                      'packets': {'rx': rxb // 1400, 'tx': txb // 1400}, 'rate': {'rx': int(float(rx.split()[0]) * 1000), 'tx': int(float(tx.split()[0]) * 1000)},
                      'signal': sig}
    return json.dumps({'freq': freq, 'clients': cl}, indent='\t')

def netdev(k):
    rows = [('lo', 1000, 10, 1000, 10), ('eth0', 9000000000 + 2000000 * k, 7000000, 800000000 + 90000 * k, 900000),
            ('lan1', 1000000, 2000, 2000000, 3000), ('lan2', 40000000 + 250000 * k, 60000, 900000000 + 1500000 * k, 700000), ('wan', 9100000000 + 2100000 * k, 7100000, 820000000 + 92000 * k, 910000),
            ('br-lan', 700000000 + 90000 * k, 800000, 8800000000 + 2000000 * k, 7000000),
            ('pppoe-wan', 9000000000 + 2000000 * k, 7000000, 800000000 + 90000 * k, 900000),
            ('phy0-ap0', 23002 + 100 * k, 300, 12001 + 100 * k, 200), ('phy1-ap0', 8970269 + 100000 * k, 9000, 100648403 + 1800000 * k, 80000)]
    s = ('Inter-|   Receive                                                |  Transmit\n'
         ' face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed\n')
    for n, rb, rp, tb, tp in rows:
        s += '%9s: %d %7d    0    0    0     0          0         0 %d %7d    0    0    0     0       0          0\n' % (n, rb, rp, tb, tp)
    return s

def main():
    shutil.rmtree(ROOT, ignore_errors=True)
    w('clock', '%d\n' % CLOCK)
    for rel in ('fs/proc/meminfo', 'fs/proc/loadavg', 'fs/proc/uptime', 'fs/proc/version', 'fs/proc/stat', 'fs/proc/cpuinfo',
                'fs/proc/mounts', 'fs/etc/openwrt_release', 'fs/proc/sys/net/netfilter/nf_conntrack_max'):
        src = os.path.join(CONT, rel)
        if os.path.exists(src):
            w(rel, open(src).read())
    w('fs/tmp/sysinfo/board_name', 'jio,jidu6101\n')
    w('fs/tmp/sysinfo/model', 'JioRouter AX6000 JIDU6101\n')
    w('fs/proc/net/arp', 'IP address       HW type     Flags       HW address            Mask     Device\n'
      + ''.join('192.168.1.%-7d 0x1         0x2         %s     *        br-lan\n' % (s[2], mac(s[0])) for s in STA)
      + '192.168.1.30     0x1         0x2         02:00:5e:20:00:30     *        br-lan\n')
    w('fs/etc/hosts', '127.0.0.1 localhost\n\n::1     localhost ip6-localhost ip6-loopback\n')
    w('fs/tmp/dhcp.leases', ''.join('%d %s 192.168.1.%d %s 01:%s\n' % (CLOCK + 40000, mac(s[0]), s[2], s[3], mac(s[0])) for s in STA)
      + '%d 02:00:5e:20:00:30 192.168.1.30 NAS-wired *\n' % (CLOCK + 40000))
    w('cmd/iw_dev', 'phy#1\n\tInterface phy1-ap0\n\t\tifindex 12\n\t\twdev 0x100000002\n\t\taddr 02:00:5e:20:ff:01\n\t\tssid ExampleNet\n\t\ttype AP\n'
      '\t\tchannel 36 (5180 MHz), width: 80 MHz, center1: 5210 MHz\n\t\ttxpower 23.00 dBm\n\t\tmulticast TXQ:\n'
      'phy#0\n\tInterface phy0-ap0\n\t\tifindex 11\n\t\twdev 0x2\n\t\taddr 02:00:5e:20:ff:00\n\t\tssid ExampleNet\n\t\ttype AP\n'
      '\t\tchannel 6 (2437 MHz), width: 20 MHz, center1: 2437 MHz\n\t\ttxpower 20.00 dBm\n')
    for ifn, ch, mhz, wd, c1, tx in (('phy1-ap0', 36, 5180, 80, 5210, '23.00'), ('phy0-ap0', 6, 2437, 20, 2437, '20.00')):
        w('cmd/iw_dev_%s_info' % ifn, 'Interface %s\n\tifindex 12\n\twdev 0x1\n\taddr 02:00:5e:20:ff:0%s\n\tssid ExampleNet\n\ttype AP\n\twiphy %s\n'
          '\tchannel %d (%d MHz), width: %d MHz, center1: %d MHz\n\ttxpower %s dBm\n' % (ifn, ifn[3], ifn[3], ch, mhz, wd, c1, tx))
    w('cmd/ip_route_show_default', 'default via 198.51.100.1 dev pppoe-wan proto static\n')
    w('cmd/ip_-4_addr_show_dev_br-lan', '5: br-lan: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc noqueue state UP group default qlen 1000\n'
      '    inet 192.168.1.1/24 brd 192.168.1.255 scope global br-lan\n       valid_lft forever preferred_lft forever\n')
    w('cmd/iw_reg_get', 'global\ncountry IN: DFS-FCC\n\t(2402 - 2482 @ 40), (N/A, 30), (N/A)\n')
    w('cmd/ip_-6_neigh_show_dev_br-lan', ''.join('2001:db8:aa:10::%x lladdr %s REACHABLE\n' % (s[0] + 0x100, mac(s[0])) for s in STA))
    w('cmd/ubus_call_system_board', json.dumps({'kernel': '6.12.40', 'hostname': 'OpenWrt', 'system': 'ARMv8 Processor rev 4', 'model': 'JioRouter AX6000 JIDU6101',
      'board_name': 'jio,jidu6101', 'rootfs_type': 'ubifs', 'release': {'distribution': 'OpenWrt', 'version': '25.12.6', 'revision': 'r33311-981c978eff',
      'target': 'mediatek/filogic', 'description': 'OpenWrt 25.12.6 r33311-981c978eff'}}, indent='\t'))
    w('cmd/ubus_call_network.interface_dump', json.dumps({'interface': [
        {'interface': 'lan', 'up': True, 'pending': False, 'available': True, 'autostart': True, 'dynamic': False, 'uptime': 3600,
         'l3_device': 'br-lan', 'proto': 'static', 'device': 'br-lan', 'metric': 0, 'dns_metric': 0, 'delegation': True,
         'ipv4-address': [{'address': '192.168.1.1', 'mask': 24}], 'ipv6-address': [], 'ipv6-prefix': [],
         'ipv6-prefix-assignment': [{'address': '2001:db8:aa:10::', 'mask': 64, 'local-address': {'address': '2001:db8:aa:10::1', 'mask': 64}}],
         'route': [], 'dns-server': [], 'dns-search': [], 'neighbors': [], 'inactive': {}, 'data': {}},
        {'interface': 'wan', 'up': True, 'pending': False, 'available': True, 'autostart': True, 'dynamic': False, 'uptime': 3500,
         'l3_device': 'pppoe-wan', 'proto': 'pppoe', 'device': 'wan', 'metric': 0, 'dns_metric': 0, 'delegation': True,
         'ipv4-address': [{'address': '100.64.0.77', 'mask': 32, 'ptpaddress': '198.51.100.1'}], 'ipv6-address': [], 'ipv6-prefix': [],
         'ipv6-prefix-assignment': [], 'route': [{'target': '0.0.0.0', 'mask': 0, 'nexthop': '198.51.100.1', 'source': '0.0.0.0/0'}],
         'dns-server': ['1.1.1.1'], 'dns-search': [], 'neighbors': [], 'inactive': {}, 'data': {}},
        {'interface': 'wan6', 'up': True, 'l3_device': 'pppoe-wan', 'proto': 'dhcpv6', 'device': '@wan',
         'ipv6-prefix': [{'address': '2001:db8:aa::', 'mask': 56, 'preferred': 3600, 'valid': 7200, 'class': 'wan6', 'assigned': {'lan': {'address': '2001:db8:aa:10::', 'mask': 64}}}],
         'ipv6-address': [{'address': '2001:db8:ffff::77', 'mask': 64}], 'route': [{'target': '::', 'mask': 0, 'nexthop': 'fe80::1', 'source': '::/0'}]}]}, indent='\t'))
    w('cmd/ubus_call_network.wireless_status', json.dumps({'radio0': {'up': True, 'pending': False, 'autostart': True, 'disabled': False, 'retry_setup_failed': False,
        'config': {'channel': '6', 'band': '2g', 'htmode': 'HE20'}, 'interfaces': [{'section': 'default_radio0', 'ifname': 'phy0-ap0', 'config': {'mode': 'ap', 'ssid': 'ExampleNet', 'network': ['lan']}}]},
        'radio1': {'up': True, 'pending': False, 'autostart': True, 'disabled': False, 'retry_setup_failed': False,
        'config': {'channel': '36', 'band': '5g', 'htmode': 'HE80'}, 'interfaces': [{'section': 'default_radio1', 'ifname': 'phy1-ap0', 'config': {'mode': 'ap', 'ssid': 'ExampleNet', 'network': ['lan']}}]}}, indent='\t'))
    w('cmd/ubus_list', 'dhcp\nhostapd.phy0-ap0\nhostapd.phy1-ap0\niwinfo\nluci\nluci-rpc\nnetwork\nnetwork.device\nnetwork.interface\nnetwork.interface.lan\n'
      'network.interface.loopback\nnetwork.interface.wan\nnetwork.interface.wan6\nnetwork.rrdns\nnetwork.wireless\nservice\nsession\nsystem\nuci\n')
    # bridge ports (hosts_fdb): the NAS sits alone behind DSA port lan2, the stations behind their AP interfaces
    dev = {'br-lan': {'external': False, 'present': True, 'type': 'bridge', 'devtype': 'bridge', 'up': True, 'carrier': True,
                      'bridge-members': ['lan1', 'lan2', 'phy0-ap0', 'phy1-ap0']},
           'eth0': {'external': False, 'present': True, 'type': 'Network device', 'up': True, 'carrier': True},
           'lan1': {'external': False, 'present': True, 'type': 'Network device', 'devtype': 'dsa', 'up': True, 'carrier': False},
           'lan2': {'external': False, 'present': True, 'type': 'Network device', 'devtype': 'dsa', 'up': True, 'carrier': True, 'speed': '1000F'},
           'wan': {'external': False, 'present': True, 'type': 'Network device', 'devtype': 'dsa', 'up': True, 'carrier': True},
           'phy0-ap0': {'external': False, 'present': True, 'type': 'Network device', 'devtype': 'wlan', 'up': True, 'carrier': True},
           'phy1-ap0': {'external': False, 'present': True, 'type': 'Network device', 'devtype': 'wlan', 'up': True, 'carrier': True}}
    w('cmd/ubus_call_network.device_status', json.dumps(dev, indent='\t'))
    fdb = ''.join('%s dev %s master br-lan \n' % (mac(s[0]), s[1]) for s in STA)
    fdb += '%s dev lan2 master br-lan \n' % mac(0x30)
    fdb += '02:00:5e:20:ff:01 dev phy1-ap0 master br-lan permanent\n02:00:5e:20:ff:00 dev phy0-ap0 master br-lan permanent\n'
    fdb += '33:33:00:00:00:01 dev lan2 self permanent\n01:00:5e:00:00:01 dev br-lan self permanent\n'
    w('cmd/bridge_fdb_show_br_br-lan', fdb)
    w('cmd/df_-k_tmp', 'Filesystem           1K-blocks      Used Available Use% Mounted on\ntmpfs                   509632      1240    508392   0% /tmp\n')
    w('cmd/ping_-c_1_-W_1_1.1.1.1', 'PING 1.1.1.1 (1.1.1.1): 56 data bytes\n64 bytes from 1.1.1.1: seq=0 ttl=58 time=3.812 ms\n\n--- 1.1.1.1 ping statistics ---\n'
      '1 packets transmitted, 1 packets received, 0% packet loss\nround-trip min/avg/max = 3.812/3.812/3.812 ms\n')
    def ct(src, dst, sp, dp, bo, bi, flag=''):
        return ('ipv4     2 tcp      6 7440 ESTABLISHED src=%s dst=%s sport=%d dport=%d packets=%d bytes=%d src=%s dst=100.64.0.77 sport=%d dport=%d packets=%d bytes=%d %s[ASSURED] mark=0 zone=0 use=2\n'
                % (src, dst, sp, dp, bo // 600 + 1, bo, dst, dp, sp, bi // 1200 + 1, bi, flag))
    w('fs/proc/net/nf_conntrack', ct('192.168.1.21', '203.0.113.11', 50000, 443, 90000, 8100000, '[OFFLOAD] ')
      + ct('192.168.1.22', '203.0.113.20', 50001, 443, 9000, 41000) + ct('192.168.1.30', '203.0.113.31', 50002, 443, 1200, 88000, '[HW_OFFLOAD] '))
    w('run/dns.log', 'Dec  7 10:00:01 dnsmasq[2201]: 1 192.168.1.21/53001 query[A] www.youtube.com from 192.168.1.21\n'
      'Dec  7 10:00:01 dnsmasq[2201]: 1 192.168.1.21/53001 forwarded www.youtube.com to 1.1.1.1\n'
      'Dec  7 10:00:01 dnsmasq[2201]: 1 192.168.1.21/53001 reply www.youtube.com is <CNAME>\n'
      'Dec  7 10:00:01 dnsmasq[2201]: 1 192.168.1.21/53001 reply youtube-ui.l.google.com is 203.0.113.11\n'
      'Dec  7 10:00:02 dnsmasq[2201]: 2 192.168.1.22/41000 query[A] www.netflix.com from 192.168.1.22\n'
      'Dec  7 10:00:02 dnsmasq[2201]: 2 192.168.1.22/41000 cached www.netflix.com is 203.0.113.20\n'
      'Dec  7 10:00:03 dnsmasq[2201]: 3 192.168.1.21/53002 query[AAAA] www.youtube.com from 192.168.1.21\n')
    for k in (0, 1):
        fr = None if k == 0 else 2
        w('fs/proc/net/dev', netdev(k), fr)
        w('cmd/iw_dev_phy0-ap0_station_dump', dump('phy0-ap0', k), fr)
        w('cmd/iw_dev_phy1-ap0_station_dump', dump('phy1-ap0', k), fr)
        w('cmd/ubus_call_hostapd.phy0-ap0_get_clients', get_clients('phy0-ap0', 2437, k), fr)
        w('cmd/ubus_call_hostapd.phy1-ap0_get_clients', get_clients('phy1-ap0', 5180, k), fr)
    print('wrote', ROOT)

if __name__ == '__main__':
    main()
