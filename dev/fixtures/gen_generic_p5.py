#!/usr/bin/env python3
"""Generate the SYNTHETIC parts of tests/fixtures/generic/ for the phase 5 probes:

  jio-pppoe/    replay fixture shaped like the target router: JioRouter AX6000 JIDU6101 (MT7986A,
                mt7915e/mt76 Wi-Fi, MT7531 switch), OpenWrt 25.12.6, PPPoE on the DSA port "wan",
                br-lan over lan1..lan3 + phy0-ap0 + phy1-ap0, a guest SSID phy1-ap1 on br-guest,
                fw4 with software + hardware flow offload, WED on, pstore holding an mt7915e panic,
                a USB stick (ext4, in fstab) and a FAT stick (not in fstab)
  jio-ap/       the same router set up as an access point (lan is a DHCP client, no WAN)
  wan-kinds/    `network.interface dump` (+ `network.device status`) for each WAN kind
  text/         single command outputs for parser variants

Formats follow the real container captures next to them (tests/fixtures/generic/container-*,
made by dev/fixtures/container-lab.sh) where a container can produce them, and the OpenWrt
sources where it cannot (the source used is noted per file in tests/fixtures/generic/README.md).

    python3 -I dev/fixtures/gen_generic_p5.py
"""
import json, os, shutil

HERE = os.path.dirname(os.path.abspath(__file__))
GEN = os.path.join(HERE, '..', '..', 'tests', 'fixtures', 'generic')
CLOCK = 1796488850
UPTIME = 86400


def w(root, rel, data):
    p = os.path.join(GEN, root, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, 'w' if isinstance(data, str) else 'wb') as f:
        f.write(data)


def js(x):
    return json.dumps(x, indent='\t') + '\n'


def mac(n):
    return '02:00:5e:20:00:%02x' % n


# ------------------------------------------------------------------ netifd pieces
INACTIVE = {'ipv4-address': [], 'ipv6-address': [], 'route': [], 'dns-server': [], 'dns-search': [], 'neighbors': []}


def iface(name, proto, device, l3, up=True, uptime=3600, metric=0, v4=None, v6=None, prefix=None, assign=None,
          routes=None, dns=None, dynamic=False, extra=None):
    i = {'interface': name, 'up': up, 'pending': False, 'available': True, 'autostart': True, 'dynamic': dynamic,
         'uptime': uptime, 'l3_device': l3, 'proto': proto, 'device': device, 'updated': ['addresses', 'routes'],
         'metric': metric, 'dns_metric': 0, 'delegation': True,
         'ipv4-address': v4 or [], 'ipv6-address': v6 or [], 'ipv6-prefix': prefix or [],
         'ipv6-prefix-assignment': assign or [], 'route': routes or [], 'dns-server': dns or [], 'dns-search': [],
         'neighbors': [], 'inactive': INACTIVE, 'data': {}}
    if not up:
        for k in ('l3_device', 'uptime'):
            i.pop(k, None)
        i['pending'] = False
    if l3 is None:
        i.pop('l3_device', None)
    if device is None:
        i.pop('device', None)
    if extra:
        i.update(extra)
    return i


R4 = lambda gw: {'target': '0.0.0.0', 'mask': 0, 'nexthop': gw, 'source': '0.0.0.0/0'}
R6 = lambda gw: {'target': '::', 'mask': 0, 'nexthop': gw, 'source': '::/0'}
LOOP = iface('loopback', 'static', 'lo', 'lo', v4=[{'address': '127.0.0.1', 'mask': 8}])


def lan(addr='192.168.1.1', proto='static', routes=None, assign=True):
    a = [{'address': '2001:db8:aa:10::', 'mask': 64, 'local-address': {'address': '2001:db8:aa:10::1', 'mask': 64}},
         {'address': 'fd12:3456:789a::', 'mask': 60, 'local-address': {'address': 'fd12:3456:789a::1', 'mask': 60}}] if assign else []
    return iface('lan', proto, 'br-lan', 'br-lan', v4=[{'address': addr, 'mask': 24}], assign=a, routes=routes)


def netdev(name, typ='Network device', devtype=None, extra=None, rx=0, tx=0):
    d = {'external': False, 'present': True, 'type': typ, 'up': True, 'carrier': True, 'auth_status': False,
         'mtu': 1500, 'macaddr': '02:00:5e:20:ff:%02x' % (sum(map(ord, name)) % 256), 'txqueuelen': 1000,
         'statistics': {'rx_bytes': rx, 'tx_bytes': tx, 'rx_packets': rx // 1200, 'tx_packets': tx // 1200}}
    if devtype:
        d['devtype'] = devtype
    if extra:
        d.update(extra)
    return d


def bridge(name, members):
    return netdev(name, 'bridge', 'bridge', {'bridge-members': members})


# ------------------------------------------------------------------ Wi-Fi (mt76 on MT7986A)
# (n, ifname, ip, host, signal, chains, tx bitrate, rx bitrate, rx bytes, tx bytes, connected s, retries)
STA = [
    (1, 'phy1-ap0', 21, 'Laptop-1', -47, '[-50, -49]', '2402.0 MBit/s 160MHz HE-MCS 11 HE-NSS 2 HE-GI 0 HE-DCM 0',
     '1729.4 MBit/s 160MHz HE-MCS 8 HE-NSS 2 HE-GI 0 HE-DCM 0', 1847268, 9418392, 3600, 412),
    (2, 'phy1-ap0', 22, 'Phone-2', -63, '[-66, -65]', '573.5 MBit/s 80MHz HE-MCS 5 HE-NSS 2 HE-GI 0 HE-DCM 0',
     '432.3 MBit/s 80MHz HE-MCS 4 HE-NSS 2 HE-GI 0 HE-DCM 0', 7123001, 91230011, 1200, 1630),
    (3, 'phy0-ap0', 23, 'Plug-3', -71, '[-73, -74]', '72.2 MBit/s MCS 7 short GI', '1.0 MBit/s', 12001, 23002, 86000, 3),
    (5, 'phy1-ap1', None, 'Guest-5', -58, '[-60, -59]', '866.7 MBit/s VHT-MCS 9 80MHz short GI VHT-NSS 2',
     '650.0 MBit/s VHT-MCS 7 80MHz short GI VHT-NSS 2', 450000, 3300000, 600, 21),
]
GUEST_IP = {5: '192.168.5.120'}
BSS = [('radio0', 'phy0', 'phy0-ap0', 'ExampleNet', 'lan', 2437, 6, 20, '20.00', -95, 1),
       ('radio1', 'phy1', 'phy1-ap0', 'ExampleNet', 'lan', 5180, 36, 160, '23.00', -92, 2),
       ('radio1', 'phy1', 'phy1-ap1', 'ExampleNet-guest', 'guest', 5180, 36, 160, '23.00', -92, 3)]


def iw_dump(ifname):
    o = ''
    for n, ifn, ip, host, sig, ch, tx, rx, rxb, txb, conn, retr in STA:
        if ifn != ifname:
            continue
        o += ('Station %s (on %s)\n\tinactive time:\t%d ms\n\trx bytes:\t%d\n\trx packets:\t%d\n\ttx bytes:\t%d\n'
              '\ttx packets:\t%d\n\ttx retries:\t%d\n\ttx failed:\t2\n\trx drop misc:\t0\n\tsignal:  \t%d %s dBm\n'
              '\tsignal avg:\t%d %s dBm\n\ttx duration:\t123456 us\n\trx duration:\t654321 us\n\tairtime weight: 256\n'
              '\ttx bitrate:\t%s\n\trx bitrate:\t%s\n\texpected throughput:\t600.000Mbps\n\tauthorized:\tyes\n'
              '\tauthenticated:\tyes\n\tassociated:\tyes\n\tpreamble:\tlong\n\tWMM/WME:\tyes\n\tMFP:\t\tyes\n'
              '\tTDLS peer:\tno\n\tDTIM period:\t2\n\tbeacon interval:100\n\tshort slot time:yes\n'
              '\tconnected time:\t%d seconds\n\tassociated at [boottime]:\t12.345s\n\tassociated at:\t%d ms\n'
              '\tcurrent time:\t%d ms\n'
              % (mac(n), ifn, 200 + n * 10, rxb, rxb // 1400, txb, txb // 1400, retr, sig, ch, sig + 1, ch, tx, rx,
                 conn, (CLOCK - conn) * 1000, CLOCK * 1000))
    return o


def get_clients(ifname, freq):
    cl = {}
    for n, ifn, ip, host, sig, ch, tx, rx, rxb, txb, conn, retr in STA:
        if ifn != ifname:
            continue
        he = 'HE-MCS' in tx
        cl[mac(n)] = {'auth': True, 'assoc': True, 'authorized': True, 'preauth': False, 'wds': False, 'wmm': True,
                      'ht': True, 'vht': freq > 5000, 'he': he, 'wps': False, 'mfp': True,
                      'rrm': [0, 0, 0, 0, 0], 'extended_capabilities': [4, 0, 8, 0, 0, 0, 0, 64], 'aid': n,
                      'bytes': {'rx': rxb, 'tx': txb}, 'airtime': {'rx': 654321, 'tx': 123456},
                      'packets': {'rx': rxb // 1400, 'tx': txb // 1400},
                      'rate': {'rx': int(float(rx.split()[0]) * 1000), 'tx': int(float(tx.split()[0]) * 1000)},
                      'signal': sig}
    return js({'freq': freq, 'clients': cl})


def survey(ifname, freq, noise):
    o = ''
    for f in (freq, freq + 20, freq + 40):
        o += 'Survey data from %s\n\tfrequency:\t\t\t%d MHz%s\n' % (ifname, f, ' [in use]' if f == freq else '')
        o += '\tnoise:\t\t\t\t%d dBm\n\tchannel active time:\t\t987654 ms\n\tchannel busy time:\t\t123456 ms\n' % (noise if f == freq else noise - 3)
        o += '\tchannel receive time:\t\t100000 ms\n\tchannel transmit time:\t\t20000 ms\n'
    return o


def proc_net_dev(rows):
    s = ('Inter-|   Receive                                                |  Transmit\n'
         ' face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed\n')
    for n, rb, tb in rows:
        s += '%9s: %d %7d    0    0    0     0          0         0 %d %7d    0    0    0     0       0          0\n' % (n, rb, rb // 1200, tb, tb // 1200)
    return s


PANIC_MT7915 = (
    'Panic#1 Part1\n'
    '<6>[86391.204410] mt7915e 0000:01:00.0: Message 000100ed (seq 12) timeout\n'
    '<1>[86391.512201] Unable to handle kernel NULL pointer dereference at virtual address 0000000000000010\n'
    '<1>[86391.520955] Mem abort info:\n'
    '<0>[86391.590011] Internal error: Oops: 0000000096000006 [#1] SMP\n'
    '<4>[86391.595597] Modules linked in: mt7915e mt76_connac_lib mt76 mac80211 cfg80211 nft_flow_offload nf_flow_table\n'
    '<4>[86391.640320] CPU: 2 PID: 1877 Comm: napi/phy1-0 Not tainted 6.12.40 #0\n'
    '<4>[86391.646680] Hardware name: JioRouter AX6000 JIDU6101 (DT)\n'
    '<4>[86391.652081] pstate: 80400005 (Nzcv daif +PAN -UAO -TCO -DIT -SSBS BTYPE=--)\n'
    '<4>[86391.659049] pc : mt7915_mac_tx_free+0x2c4/0x6a0 [mt7915e]\n'
    '<4>[86391.664537] lr : mt7915_rx_check+0x54/0x90 [mt7915e]\n'
    '<4>[86391.669488] sp : ffffffc0818abd10\n'
    '<0>[86391.790301] Kernel panic - not syncing: Oops: Fatal exception in interrupt\n'
    '<2>[86391.797186] SMP: stopping secondary CPUs\n'
    '<0>[86391.801123] Kernel Offset: disabled\n'
    '<0>[86391.804616] Rebooting in 3 seconds..\n')


def jio(root, ap=False):
    shutil.rmtree(os.path.join(GEN, root), ignore_errors=True)
    W = lambda rel, d: w(root, rel, d)
    W('clock', '%d\n' % CLOCK)
    # ---- system
    W('cmd/ubus_call_system_board', js({
        'kernel': '6.12.40', 'hostname': 'OpenWrt', 'system': 'ARMv8 Processor rev 4',
        'model': 'JioRouter AX6000 JIDU6101', 'board_name': 'jio,jidu6101', 'rootfs_type': 'squashfs',
        'release': {'distribution': 'OpenWrt', 'version': '25.12.6', 'revision': 'r33311-981c978eff',
                    'target': 'mediatek/filogic', 'description': 'OpenWrt 25.12.6 r33311-981c978eff',
                    'builddate': '1795000000'}}))
    W('cmd/ubus_call_system_info', js({
        'localtime': CLOCK + 19800, 'uptime': UPTIME, 'load': [5242, 7864, 6553],
        'memory': {'total': 520093696, 'free': 312000000, 'shared': 1200000, 'buffered': 0,
                   'available': 401604608, 'cached': 60000000},
        'root': {'total': 104448, 'free': 92104, 'used': 12344, 'avail': 92104},
        'tmp': {'total': 253952, 'free': 251000, 'used': 2952, 'avail': 251000},
        'swap': {'total': 0, 'free': 0}}))
    W('fs/proc/device-tree/compatible', 'jio,jidu6101\0mediatek,mt7986a\0')
    W('fs/sys/class/thermal/thermal_zone0/temp', '48500\n')
    W('fs/proc/stat', 'cpu  171622 0 88730 34102266 1200 0 38211 0 0 0\n'
      'cpu0 42905 0 22182 8525566 300 0 9552 0 0 0\nintr 0\nctxt 9\nbtime 1796402450\nprocesses 9999\n')
    W('fs/proc/uptime', '%d.12 340000.50\n' % UPTIME)
    W('fs/proc/meminfo', 'MemTotal:         507904 kB\nMemFree:          304688 kB\nMemAvailable:     392192 kB\n')
    # ---- storage: squashfs + UBIFS overlay, tmpfs, pstore, two USB sticks
    W('fs/proc/mounts', '\n'.join([
        '/dev/root /rom squashfs ro,relatime,errors=continue 0 0',
        'proc /proc proc rw,nosuid,nodev,noexec,noatime 0 0',
        'sysfs /sys sysfs rw,nosuid,nodev,noexec,noatime 0 0',
        'cgroup2 /sys/fs/cgroup cgroup2 rw,nosuid,nodev,noexec,relatime,nsdelegate 0 0',
        'tmpfs /tmp tmpfs rw,nosuid,nodev,noatime 0 0',
        '/dev/ubi0_5 /overlay ubifs rw,noatime,assert=read-only,ubi=0,vol=5 0 0',
        'overlayfs:/overlay / overlay rw,noatime,lowerdir=/,upperdir=/overlay/upper,workdir=/overlay/work,uuid=on 0 0',
        'tmpfs /dev tmpfs rw,nosuid,noexec,noatime,size=512k,mode=755 0 0',
        'devpts /dev/pts devpts rw,nosuid,noexec,noatime,mode=600,ptmxmode=000 0 0',
        'debugfs /sys/kernel/debug debugfs rw,noatime 0 0',
        'bpffs /sys/fs/bpf bpf rw,nosuid,nodev,noexec,noatime,mode=700 0 0',
        'pstore /sys/fs/pstore pstore rw,noatime 0 0',
        '/dev/sda1 /mnt/sda1 ext4 rw,relatime 0 0',
        '/dev/sdb1 /mnt/sdb1 vfat rw,relatime,fmask=0022,dmask=0022,codepage=437,iocharset=iso8859-1,shortname=mixed,errors=remount-ro 0 0',
        '']))
    for path, tot, used in (('tmp', 253952, 2952), ('overlay', 104448, 12344), ('mnt_sda1', 30298176, 1203112), ('mnt_sdb1', 7812864, 64)):
        dev = {'tmp': 'tmpfs', 'overlay': '/dev/ubi0_5', 'mnt_sda1': '/dev/sda1', 'mnt_sdb1': '/dev/sdb1'}[path]
        W('cmd/df_-k_' + path, 'Filesystem           1K-blocks      Used Available Use%% Mounted on\n%-20s %10d %9d %9d %3d%% /%s\n'
          % (dev, tot, used, tot - used, used * 100 // tot, path.replace('_', '/')))
    W('cmd/uci_-q_show_fstab', "fstab.@global[0]=global\nfstab.@global[0].anon_swap='0'\nfstab.@global[0].anon_mount='0'\n"
      "fstab.@global[0].auto_swap='1'\nfstab.@global[0].auto_mount='1'\nfstab.@global[0].delay_root='5'\n"
      "fstab.@global[0].check_fs='0'\nfstab.@mount[0]=mount\nfstab.@mount[0].target='/mnt/sda1'\n"
      "fstab.@mount[0].uuid='0d3b2f6e-1c1f-4c3e-9a51-6f0e5a1d2c3b'\nfstab.@mount[0].enabled='1'\n")
    # ---- pstore (mt7915e crash in the RX/TX-free path, synthetic)
    W('fs/sys/fs/pstore/dmesg-ramoops-0', PANIC_MT7915)
    W('fs/sys/fs/pstore/console-ramoops-0', '[86390.0] br-lan: port 4(phy1-ap0) entered forwarding state\n')
    # ---- network
    dev = {
        'br-lan': bridge('br-lan', ['lan1', 'lan2', 'lan3', 'phy0-ap0', 'phy1-ap0']),
        'br-guest': bridge('br-guest', ['phy1-ap1']),
        'eth0': netdev('eth0', devtype=None, rx=9100000000, tx=820000000),
        'lan1': netdev('lan1', devtype='dsa'), 'lan2': netdev('lan2', devtype='dsa'), 'lan3': netdev('lan3', devtype='dsa'),
        'wan': netdev('wan', devtype='dsa', rx=9100000000, tx=820000000),
        'phy0-ap0': netdev('phy0-ap0', devtype='wlan'), 'phy1-ap0': netdev('phy1-ap0', devtype='wlan'),
        'phy1-ap1': netdev('phy1-ap1', devtype='wlan'),
    }
    lo = iface('loopback', 'static', 'lo', 'lo', v4=[{'address': '127.0.0.1', 'mask': 8}])
    guest = iface('guest', 'static', 'br-guest', 'br-guest', v4=[{'address': '192.168.5.1', 'mask': 24}],
                  assign=[{'address': '2001:db8:aa:20::', 'mask': 64, 'local-address': {'address': '2001:db8:aa:20::1', 'mask': 64}}])
    if not ap:
        ifs = [
            lan(), guest, lo,
            iface('wan', 'pppoe', 'wan', 'pppoe-wan', uptime=UPTIME - 60,
                  v4=[{'address': '100.64.0.77', 'mask': 32, 'ptpaddress': '198.51.100.1'}],
                  routes=[R4('198.51.100.1')], dns=['198.51.100.53', '198.51.100.54']),
            iface('wan6', 'dhcpv6', 'wan', None, up=False),
            iface('wan_6', 'dhcpv6', '@wan', 'pppoe-wan', uptime=UPTIME - 55, dynamic=True,
                  v6=[{'address': '2001:db8:ffff::77', 'mask': 64, 'preferred': 3000, 'valid': 7000}],
                  prefix=[{'address': '2001:db8:aa::', 'mask': 56, 'preferred': 3000, 'valid': 7000, 'class': 'wan_6',
                           'assigned': {'lan': {'address': '2001:db8:aa:10::', 'mask': 64},
                                        'guest': {'address': '2001:db8:aa:20::', 'mask': 64}}}],
                  routes=[R6('fe80::1')], dns=['2001:db8:ffff::53']),
        ]
    else:
        ifs = [lan('192.168.1.2', 'dhcp', routes=[R4('192.168.1.1')], assign=False), lo]
        ifs[0]['dns-server'] = ['192.168.1.1']
        dev.pop('br-guest')
        dev['br-lan'] = bridge('br-lan', ['lan1', 'lan2', 'lan3', 'wan', 'phy0-ap0', 'phy1-ap0'])
    W('cmd/ubus_call_network.interface_dump', js({'interface': ifs}))
    W('cmd/ubus_call_network.device_status', js(dev))
    # ---- UCI (firewall with HW offload, DHCP pools)
    fw = ("firewall.@defaults[0]=defaults\nfirewall.@defaults[0].syn_flood='1'\nfirewall.@defaults[0].input='REJECT'\n"
          "firewall.@defaults[0].output='ACCEPT'\nfirewall.@defaults[0].forward='REJECT'\n"
          "firewall.@defaults[0].flow_offloading='1'\nfirewall.@defaults[0].flow_offloading_hw='1'\n"
          "firewall.@zone[0]=zone\nfirewall.@zone[0].name='lan'\nfirewall.@zone[0].network='lan'\n"
          "firewall.@zone[0].input='ACCEPT'\nfirewall.@zone[0].output='ACCEPT'\nfirewall.@zone[0].forward='ACCEPT'\n"
          "firewall.@zone[1]=zone\nfirewall.@zone[1].name='wan'\nfirewall.@zone[1].network='wan' 'wan6'\n"
          "firewall.@zone[1].input='REJECT'\nfirewall.@zone[1].output='ACCEPT'\nfirewall.@zone[1].forward='REJECT'\n"
          "firewall.@zone[1].masq='1'\nfirewall.@zone[1].mtu_fix='1'\n")
    if not ap:
        fw += ("firewall.@zone[2]=zone\nfirewall.@zone[2].name='guest'\nfirewall.@zone[2].network='guest'\n"
               "firewall.@zone[2].input='REJECT'\nfirewall.@zone[2].output='ACCEPT'\nfirewall.@zone[2].forward='REJECT'\n")
    W('cmd/uci_-q_show_firewall', fw)
    dh = ("dhcp.@dnsmasq[0]=dnsmasq\ndhcp.@dnsmasq[0].domainneeded='1'\ndhcp.@dnsmasq[0].localise_queries='1'\n"
          "dhcp.@dnsmasq[0].rebind_protection='1'\ndhcp.@dnsmasq[0].local='/lan/'\ndhcp.@dnsmasq[0].domain='lan'\n"
          "dhcp.@dnsmasq[0].expandhosts='1'\ndhcp.@dnsmasq[0].cachesize='1000'\ndhcp.@dnsmasq[0].authoritative='1'\n"
          "dhcp.@dnsmasq[0].readethers='1'\ndhcp.@dnsmasq[0].leasefile='/tmp/dhcp.leases'\n"
          "dhcp.@dnsmasq[0].resolvfile='/tmp/resolv.conf.d/resolv.conf.auto'\ndhcp.@dnsmasq[0].localservice='1'\n"
          "dhcp.@dnsmasq[0].ednspacket_max='1232'\n")
    if not ap:
        dh += ("dhcp.lan=dhcp\ndhcp.lan.interface='lan'\ndhcp.lan.start='100'\ndhcp.lan.limit='150'\ndhcp.lan.leasetime='12h'\n"
               "dhcp.lan.dhcpv4='server'\ndhcp.lan.dhcpv6='server'\ndhcp.lan.ra='server'\ndhcp.lan.ra_flags='managed-config' 'other-config'\n"
               "dhcp.guest=dhcp\ndhcp.guest.interface='guest'\ndhcp.guest.start='100'\ndhcp.guest.limit='50'\ndhcp.guest.leasetime='1h'\n"
               "dhcp.wan=dhcp\ndhcp.wan.interface='wan'\ndhcp.wan.ignore='1'\n"
               "dhcp.@host[0]=host\ndhcp.@host[0].name='NAS-wired'\ndhcp.@host[0].mac='02:00:5e:20:00:30'\ndhcp.@host[0].ip='192.168.1.30'\n")
    else:
        dh += "dhcp.lan=dhcp\ndhcp.lan.interface='lan'\ndhcp.lan.ignore='1'\n"
    dh += ("dhcp.odhcpd=odhcpd\ndhcp.odhcpd.maindhcp='0'\ndhcp.odhcpd.leasefile='/tmp/odhcpd.leases'\n"
           "dhcp.odhcpd.leasetrigger='/usr/sbin/odhcpd-update'\ndhcp.odhcpd.loglevel='4'\n")
    W('cmd/uci_-q_show_dhcp', dh)
    # `uci -X` type lines: the default dnsmasq section's generated id (cfg01411c on stock images)
    W('cmd/uci_-q_-X_show_dhcp', ''.join(l + '\n' for l in
        ['dhcp.cfg01411c=dnsmasq', 'dhcp.lan=dhcp'] + ([] if ap else ['dhcp.guest=dhcp', 'dhcp.wan=dhcp', 'dhcp.cfg02cdb7=host']) +
        ['dhcp.odhcpd=odhcpd']))
    W('cmd/pidof_dnsmasq', '2201\n')
    W('cmd/ubus_list', ''.join(x + '\n' for x in [
        'container', 'dhcp', 'dnsmasq', 'dnsmasq.dns', 'file', 'hostapd'] +
        ['hostapd.' + b[2] for b in BSS] +
        ['iwinfo', 'log', 'luci', 'luci-rpc', 'network', 'network.device', 'network.interface', 'network.interface.lan',
         'network.interface.loopback', 'network.interface.wan', 'network.interface.wan6', 'network.rrdns',
         'network.wireless', 'rc', 'service', 'session', 'system', 'uci', 'wpa_supplicant']))
    # ---- Wi-Fi
    W('cmd/ubus_call_network.wireless_status', js({
        'radio0': {'up': True, 'pending': False, 'autostart': True, 'disabled': False, 'retry_setup_failed': False,
                   'config': {'path': 'platform/soc/18000000.wifi', 'band': '2g', 'channel': '6', 'htmode': 'HE20',
                              'cell_density': 0, 'country': 'IN'},
                   'interfaces': [{'section': 'default_radio0', 'ifname': 'phy0-ap0',
                                   'config': {'mode': 'ap', 'ssid': 'ExampleNet', 'encryption': 'sae-mixed', 'network': ['lan']}}]},
        'radio1': {'up': True, 'pending': False, 'autostart': True, 'disabled': False, 'retry_setup_failed': False,
                   'config': {'path': 'platform/soc/18000000.wifi+1', 'band': '5g', 'channel': '36', 'htmode': 'HE160',
                              'cell_density': 0, 'country': 'IN'},
                   'interfaces': [{'section': 'default_radio1', 'ifname': 'phy1-ap0',
                                   'config': {'mode': 'ap', 'ssid': 'ExampleNet', 'encryption': 'sae-mixed', 'network': ['lan']}},
                                  {'section': 'guest_radio1', 'ifname': 'phy1-ap1',
                                   'config': {'mode': 'ap', 'ssid': 'ExampleNet-guest', 'encryption': 'psk2', 'network': ['guest'],
                                              'isolate': True}}]}}))
    for radio, phy, ifn, ssid, seg, freq, ch, width, txp, noise, k in BSS:
        W('cmd/ubus_call_hostapd.%s_get_status' % ifn, js({
            'status': 'ENABLED', 'bssid': '02:00:5e:20:ff:%02x' % k, 'ssid': ssid, 'freq': freq, 'channel': ch,
            'op_class': 81 if freq < 3000 else 134, 'beacon_interval': 100, 'phy': phy,
            'rrm': {'neighbor_report_tx': 0}, 'wps': {'pbc_in_progress': False, 'last_wps_result': 'None'},
            'airtime': {'time': 9999, 'time_busy': 1234, 'utilization': 12}}))
        W('cmd/ubus_call_hostapd.%s_get_clients' % ifn, get_clients(ifn, freq))
        W('cmd/iw_dev_%s_info' % ifn, 'Interface %s\n\tifindex %d\n\twdev 0x%d00000002\n\taddr 02:00:5e:20:ff:%02x\n\tssid %s\n'
          '\ttype AP\n\twiphy %s\n\tchannel %d (%d MHz), width: %d MHz, center1: %d MHz\n\ttxpower %s dBm\n\tmulticast TXQ:\n'
          '\t\tqsz-byt\tqsz-pkt\tflows\tdrops\tmarks\toverlmt\thashcol\ttx-bytes\ttx-packets\n\t\t0\t0\t0\t0\t0\t0\t0\t0\t0\n'
          % (ifn, 10 + k, k, k, ssid, phy[3:], ch, freq, width, freq + (70 if width == 160 else 0), txp))
        W('cmd/iw_dev_%s_station_dump' % ifn, iw_dump(ifn))
        W('cmd/iw_dev_%s_survey_dump' % ifn, survey(ifn, freq, noise))
    # ---- hosts
    W('fs/tmp/dhcp.leases', ''.join('%d %s 192.168.1.%d %s 01:%s\n' % (CLOCK + 40000, mac(s[0]), s[2], s[3], mac(s[0])) for s in STA if s[2])
      + '%d %s %s Guest-5 *\n' % (CLOCK + 3000, mac(5), GUEST_IP[5])
      + '%d 02:00:5e:20:00:30 192.168.1.30 NAS-wired 01:02:00:5e:20:00:30\n' % (CLOCK + 40000)
      + '%d 02:00:5e:20:00:31 192.168.1.31 * *\n' % (CLOCK + 40000))
    W('cmd/ubus_call_dhcp_ipv6leases', js({'device': {'br-lan': {'leases': [
        {'duid': '0001000130a1b2c302005e200001', 'iaid': 1, 'hostname': 'Laptop-1', 'accept-reconf': False, 'assigned': 1659,
         'flags': ['bound'], 'ipv6-addr': [{'address': '2001:db8:aa:10::67b', 'preferred-lifetime': 3000, 'valid-lifetime': 7000}],
         'valid': 7000},
        {'duid': '0003000102005e200030', 'iaid': -1901907732, 'hostname': '', 'accept-reconf': False, 'assigned': 3026,
         'flags': ['bound'], 'ipv6-addr': [{'address': '2001:db8:aa:10::bd2', 'preferred-lifetime': 3000, 'valid-lifetime': 7000}],
         'valid': 7000},
        {'duid': '00040123456789abcdef0123456789abcdef', 'iaid': 7, 'hostname': 'tv', 'accept-reconf': False, 'assigned': 77,
         'flags': ['bound'], 'ipv6-addr': [{'address': '2001:db8:aa:10::4d', 'preferred-lifetime': 3000, 'valid-lifetime': 7000}],
         'valid': 7000}]}}}))
    # bridge forwarding table, busybox brctl form (stock 25.12 has no `bridge` binary; ip-bridge is a package)
    ports = {'lan1': 1, 'lan2': 2, 'lan3': 3, 'phy0-ap0': 4, 'phy1-ap0': 5} if not ap else {'lan1': 1, 'lan2': 2, 'lan3': 3, 'wan': 4, 'phy0-ap0': 5, 'phy1-ap0': 6}
    for p, n in ports.items():
        W('fs/sys/class/net/%s/brport/port_no' % p, '0x%x\n' % n)
    rows = [(1, '02:00:5e:20:00:30', 'no', '12.34'), (2, '02:00:5e:20:00:31', 'no', '0.53'),
            (ports['phy1-ap0'], mac(1), 'no', '0.01'), (ports['phy1-ap0'], mac(2), 'no', '1.10'), (ports['phy0-ap0'], mac(3), 'no', '30.00')]
    for p, n in ports.items():
        rows.append((n, '02:00:5e:20:fe:%02x' % n, 'yes', '0.00'))
    if ap:
        rows.append((ports['wan'], '02:00:5e:20:00:fe', 'no', '0.20'))
    W('cmd/brctl_showmacs_br-lan', 'port no\tmac addr\t\tis local?\tageing timer\n' + ''.join('%3d\t%s\t%s\t\t%7s\n' % r for r in rows))
    if not ap:
        W('fs/sys/class/net/phy1-ap1/brport/port_no', '0x1\n')
        W('cmd/brctl_showmacs_br-guest', 'port no\tmac addr\t\tis local?\tageing timer\n  1\t%s\tno\t\t   2.00\n  1\t02:00:5e:20:fe:31\tyes\t\t   0.00\n' % mac(5))
    # ---- firewall: fw4 with HW offload (devices are the DSA ports and wan, nft 1.1 quotes names), jiospidown's table
    W('fs/usr/sbin/nft', '')
    W('cmd/nft_list_tables', 'table inet fw4\n' + ('table inet jiospidown\n' if not ap else ''))
    W('cmd/nft_list_flowtables', 'table inet fw4 {\n\tflowtable ft {\n\t\thook ingress priority filter\n'
      '\t\tdevices = { "lan1", "lan2", "lan3", "wan" }\n\t\tflags offload\n\t\tcounter\n\t}\n}\n')
    if not ap:
        W('cmd/nft_list_set_inet_jiospidown_blocked', 'table inet jiospidown {\n\tset blocked {\n\t\ttype ether_addr\n'
          '\t\telements = { 02:00:5e:20:00:31 }\n\t}\n}\n')
    W('fs/sys/module/mt7915e/parameters/wed_enable', 'Y\n')
    # ---- counters
    W('fs/proc/net/dev', proc_net_dev([
        ('lo', 1000, 1000), ('eth0', 9300000000, 900000000), ('lan1', 700000000, 8800000000), ('lan2', 1000000, 2000000),
        ('lan3', 0, 0), ('wan', 9100000000, 820000000), ('br-lan', 700000000, 8800000000), ('br-guest', 450000, 3300000),
        ('pppoe-wan', 9000000000, 800000000), ('phy0-ap0', 23002, 12001), ('phy1-ap0', 8970269, 100648403),
        ('phy1-ap1', 450000, 3300000)]))


# ------------------------------------------------------------------ WAN kinds
def kinds():
    root = 'wan-kinds'
    shutil.rmtree(os.path.join(GEN, root), ignore_errors=True)
    L = lan()
    gw = '100.64.0.1'
    v4 = lambda a: [{'address': a, 'mask': 24}]

    def put(name, ifs, dev=None, wireless=None):
        w(root, name + '.dump.json', js({'interface': ifs}))
        if dev:
            w(root, name + '.device.json', js(dev))
        if wireless:
            w(root, name + '.wireless.json', js(wireless))

    put('dhcp', [L, LOOP, iface('wan', 'dhcp', 'wan', 'wan', v4=v4('100.64.0.10'), routes=[R4(gw)], dns=[gw])],
        {'wan': netdev('wan', devtype='dsa')})
    put('static', [L, LOOP, iface('wan', 'static', 'eth1', 'eth1', v4=v4('203.0.113.10'), routes=[R4('203.0.113.1')])])
    put('pppoe-vlan', [L, LOOP, iface('wan', 'pppoe', 'wan.835', 'pppoe-wan', v4=[{'address': '100.64.0.77', 'mask': 32, 'ptpaddress': '198.51.100.1'}],
                                      routes=[R4('198.51.100.1')])],
        {'wan.835': netdev('wan.835', '8021q', 'vlan', {'parent': 'wan', 'vid': 835}), 'wan': netdev('wan', devtype='dsa')})
    put('vlan-dhcp', [L, LOOP, iface('wan', 'dhcp', 'eth1.10', 'eth1.10', v4=v4('100.64.0.10'), routes=[R4(gw)])],
        {'eth1.10': netdev('eth1.10', '8021q', None, {'parent': 'eth1', 'vid': 10})})
    # qmi / mbim / ncm: the parent interface has the modem protocol and the control device; netifd
    # adds a dynamic child "<name>_4" (dhcp or static) on wwan0 that holds the address and route
    for proto in ('qmi', 'mbim', 'ncm'):
        put(proto, [L, LOOP, iface('wwan', proto, '/dev/cdc-wdm0', None, extra={'data': {}}),
                    iface('wwan_4', 'dhcp', 'wwan0', 'wwan0', dynamic=True, v4=v4('100.64.9.10'), routes=[R4('100.64.9.1')])])
    put('modemmanager', [L, LOOP, iface('wwan', 'modemmanager', '/sys/devices/platform/soc/11200000.usb/usb2/2-1', 'wwan0',
                                        v4=v4('100.64.9.10'), routes=[R4('100.64.9.1')])])
    put('usb-tether', [L, LOOP, iface('wan', 'dhcp', 'usb0', 'usb0', v4=v4('192.168.42.20'), routes=[R4('192.168.42.129')])])
    put('wifi-sta', [L, LOOP, iface('wwan', 'dhcp', 'phy0-sta0', 'phy0-sta0', v4=v4('192.168.0.50'), routes=[R4('192.168.0.1')])],
        {'phy0-sta0': netdev('phy0-sta0', devtype='wlan')},
        {'radio0': {'up': True, 'config': {'band': '2g'}, 'interfaces': [{'ifname': 'phy0-sta0', 'config': {'mode': 'sta', 'network': ['wwan']}}]}})
    put('wireguard', [L, LOOP, iface('wan', 'dhcp', 'wan', 'wan', metric=10, v4=v4('100.64.0.10'), routes=[R4(gw)]),
                      iface('wg0', 'wireguard', None, 'wg0', v4=[{'address': '10.66.0.2', 'mask': 32}],
                            routes=[{'target': '0.0.0.0', 'mask': 0, 'nexthop': '0.0.0.0', 'source': '0.0.0.0/0'}])])
    put('dslite', [L, LOOP, iface('wan6', 'dhcpv6', 'wan', 'wan', v6=[{'address': '2001:db8:ffff::77', 'mask': 64}], routes=[R6('fe80::1')]),
                   iface('wan_4', 'dslite', None, 'ds-wan_4', dynamic=True, routes=[R4('0.0.0.0')])])
    put('multiwan', [L, LOOP,
                     iface('wanb', 'dhcp', 'lan4', 'lan4', metric=20, v4=v4('100.65.0.10'), routes=[R4('100.65.0.1')]),
                     iface('wan', 'pppoe', 'wan', 'pppoe-wan', metric=10, v4=[{'address': '100.64.0.77', 'mask': 32, 'ptpaddress': '198.51.100.1'}],
                           routes=[R4('198.51.100.1')]),
                     iface('wwan', 'qmi', '/dev/cdc-wdm0', None),
                     iface('wwan_4', 'static', 'wwan0', 'wwan0', metric=30, dynamic=True, v4=v4('100.64.9.10'), routes=[R4('100.64.9.1')])])
    put('wan-down', [L, LOOP, iface('wan', 'pppoe', 'wan', None, up=False), iface('wan6', 'dhcpv6', '@wan', None, up=False)])
    put('no-wan', [L, LOOP])


# ------------------------------------------------------------------ text variants
def text():
    root = 'text'
    W = lambda rel, d: w(root, rel, d)
    W('bridge-fdb-show.txt',
      # iproute2 `bridge fdb show br br-lan` on a DSA switch (mt7530): bridge entries ("master br-lan"),
      # the switch's own hardware entries ("self"), and the ports' own addresses ("permanent")
      '33:33:00:00:00:01 dev br-lan self permanent\n'
      '01:00:5e:00:00:01 dev br-lan self permanent\n'
      '02:00:5e:20:fe:01 dev lan1 vlan 1 master br-lan permanent\n'
      '02:00:5e:20:fe:01 dev lan1 master br-lan permanent\n'
      '02:00:5e:20:00:30 dev lan1 master br-lan \n'
      '02:00:5e:20:00:30 dev lan1 vlan 1 self \n'
      '02:00:5e:20:00:31 dev lan2 master br-lan extern_learn offload \n'
      '02:00:5e:20:00:01 dev phy1-ap0 master br-lan \n')
    W('odhcpd.leases',
      # odhcpd state file (dhcpv6-ia.c dhcpv6_write_statefile): "# <iface> <duid> <iaid> <hostname> <valid> <assigned> <length> <addrs>"
      '# br-lan 0001000130a1b2c302005e200001 1 Laptop-1 90000 67b 128 2001:db8:aa:10::67b/128 \n'
      '2001:db8:aa:10::67b Laptop-1\n'
      '# br-lan 00040123456789abcdef0123456789abcdef 7 - 90000 4d 128 2001:db8:aa:10::4d/128 \n')
    W('dnsmasq-v6.leases',
      # dnsmasq lease file with DHCPv6 (lease.c lease_update_file): IPv4 lines, then "duid <server>", then IPv6 lines
      '1796528850 02:00:5e:20:00:01 192.168.1.21 Laptop-1 01:02:00:5e:20:00:01\n'
      'duid 00:01:00:01:2c:3d:4e:5f:02:00:5e:20:ff:00\n'
      '1796528850 1153 2001:db8:aa:10::1d Laptop-1 00:03:00:01:02:00:5e:20:00:01\n'
      '0 2201 2001:db8:aa:10::2e * 00:04:01:23:45:67:89:ab:cd:ef:01:23:45:67:89:ab:cd:ef\n')
    # kernel crash dumps per architecture (formats from arch/*/kernel/traps.c / process.c, show_regs)
    W('pstore-arm32.txt', 'Oops#1 Part1\n<1>[  123.4] Unable to handle kernel NULL pointer dereference at virtual address 00000004\n'
      '<0>[  123.5] Internal error: Oops: 17 [#1] SMP ARM\n<4>[  123.6] PC is at ath10k_htt_rx_proc_rx_ind_hl+0x20/0x1f0 [ath10k_core]\n'
      '<4>[  123.7] LR is at ath10k_htt_t2h_msg_handler+0x3c/0x9a0 [ath10k_core]\n')
    W('pstore-mips.txt', 'Panic#1 Part1\n<1>[  77.1] CPU 0 Unable to handle kernel paging request at virtual address 00000010, epc == 8f0c2b34, ra == 8f0c2b20\n'
      '<4>[  77.2] epc   : 8f0c2b34 mt7603_mac_sta_poll+0x94/0x2a0 [mt7603e]\n<4>[  77.3] ra    : 8f0c2b20 mt7603_mac_sta_poll+0x80/0x2a0 [mt7603e]\n'
      '<0>[  77.9] Kernel panic - not syncing: Fatal exception in interrupt\n')
    W('pstore-x86.txt', 'Panic#1 Part1\n<1>[ 9.1] BUG: kernel NULL pointer dereference, address: 0000000000000008\n'
      '<4>[ 9.2] RIP: 0010:igc_poll+0x1a2/0x1530 [igc]\n<0>[ 9.9] Kernel panic - not syncing: Fatal exception in interrupt\n')
    W('pstore-watchdog.txt', 'Panic#1 Part1\n<0>[ 500.1] watchdog: BUG: soft lockup - CPU#1 stuck for 22s! [kworker/1:2:1234]\n'
      '<4>[ 500.2] pc : mtk_ppe_check_skb+0x30/0x150\n<0>[ 500.9] Kernel panic - not syncing: softlockup: hung tasks\n')
    W('iw-survey-mt7915.txt', survey('phy1-ap0', 5180, -92))
    W('iw-station-dump-eht.txt',
      # iw 6.9 on an EHT (Wi-Fi 7) station (station.c parse_bitrate: EHT-MCS / EHT-NSS / EHT-GI)
      'Station 02:00:5e:20:00:41 (on phy2-ap0)\n\tinactive time:\t20 ms\n\trx bytes:\t5000\n\trx packets:\t40\n'
      '\ttx bytes:\t90000\n\ttx packets:\t70\n\ttx retries:\t1\n\ttx failed:\t0\n\tsignal:  \t-40 [-42, -41] dBm\n'
      '\tsignal avg:\t-41 [-43, -42] dBm\n\ttx bitrate:\t5764.7 MBit/s 320MHz EHT-MCS 13 EHT-NSS 2 EHT-GI 0\n'
      '\trx bitrate:\t2882.4 MBit/s 160MHz EHT-MCS 13 EHT-NSS 2 EHT-GI 0\n\tconnected time:\t60 seconds\n')


if __name__ == '__main__':
    jio('jio-pppoe')
    jio('jio-ap', ap=True)
    kinds()
    text()
    print('wrote', os.path.normpath(GEN))
