import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

import { fingerprintRouter, parseAsusAppGet } from './adapters/vendors.mjs';
import { LocalDnsServer, buildNxdomainOrZeroReply, extractQueryName } from './probes/dns.mjs';
import { parseArpTable } from './probes/lan.mjs';
import { decodeSnmpResponse, encodeSnmpPacket } from './probes/snmp.mjs';
import { parseUpnpDeviceDescription } from './probes/upnp.mjs';
import { parseAirportScan, parseIwScan, parseWindowsWlanInterfaces, parseWindowsWlanNetworks } from './probes/wifi.mjs';
import { startWebServer } from './server.mjs';
import { buildChannelsDocument, buildRtDocument, buildStateDocument } from './state.mjs';
import { Store } from './store.mjs';
import { appForDomain, cidrFromIp, guessDeviceProfile, isPrivateIp, isRandomMac, normMac, vendorFromMac } from './util.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, '..');
const PY_BIN = process.platform === 'win32' ? 'python' : 'python3';
let passed = 0;

async function test(name, fn) {
  await fn();
  passed += 1;
}

await test('util: mac normalization, multicast reject, random mac, private ip & cidr', () => {
  assert.equal(normMac('AA-BB-CC-DD-EE-FF'), 'aa:bb:cc:dd:ee:ff');
  assert.equal(normMac('01:00:5e:00:00:fb'), null);
  assert.equal(normMac('00:00:00:00:00:00'), null);
  assert.equal(isRandomMac('02:aa:bb:cc:dd:ee'), true);
  assert.equal(isRandomMac('dc:a6:32:11:22:33'), false);
  assert.equal(vendorFromMac('dc:a6:32:11:22:33'), 'Raspberry Pi');
  assert.equal(vendorFromMac('00:00:0c:11:22:33')?.includes('Cisco'), true);
  assert.equal(vendorFromMac('02:a6:32:11:22:33'), null);
  assert.equal(isPrivateIp('192.168.29.1'), true);
  assert.equal(isPrivateIp('1.1.1.1'), false);
  assert.equal(cidrFromIp('192.168.1.42', '255.255.255.0'), '192.168.1.0/24');
  assert.equal(appForDomain('rr4---sn.googlevideo.com'), 'YouTube');
  assert.equal(appForDomain('tv.apple.com'), 'Apple TV');
  assert.equal(appForDomain('api.anthropic.com'), 'Claude');
  assert.equal(appForDomain('jiotv.jio.com'), 'JioTV');
});

await test('util: OS and device icon auto-detection across brands', () => {
  assert.deepEqual(guessDeviceProfile({ mac: 'c0:b5:cd:11:22:33', hostname: 'CMF-Phone-1', vendor: 'Nothing' }), { os: 'android', kind: 'phone' });
  assert.deepEqual(guessDeviceProfile({ mac: 'f8:ab:05:11:22:33', hostname: 'JioSTB-4K', vendor: null }), { os: 'tv', kind: 'stb' });
  assert.deepEqual(guessDeviceProfile({ mac: 'dc:a6:32:11:22:33', hostname: 'pihole', vendor: 'Raspberry Pi' }), { os: 'linux', kind: 'pc' });
  assert.deepEqual(guessDeviceProfile({ mac: '3c:22:fb:11:22:33', hostname: 'Johns-iPhone', vendor: 'Apple' }), { os: 'ios', kind: 'phone' });
  assert.deepEqual(guessDeviceProfile({ mac: 'a4:cf:12:11:22:33', hostname: 'esp32-relay', vendor: 'Espressif' }), { os: 'iot', kind: 'iot' });
  assert.deepEqual(guessDeviceProfile({ mac: '94:94:26:00:00:01', hostname: 'gateway', isGateway: true }), { os: 'router', kind: 'router' });
});

await test('lan: parseArpTable handles Windows, Linux ip neigh, and macOS arp', () => {
  const sample = [
    'Interface: 192.168.1.10 --- 0xa',
    '  Internet Address      Physical Address      Type',
    '  192.168.1.1           94-94-26-aa-bb-cc     dynamic',
    '  224.0.0.22            01-00-5e-00-00-16     static',
    '192.168.1.50 dev wlan0 lladdr d8:3a:dd:11:22:33 REACHABLE',
    '192.168.1.51 dev wlan0 lladdr d8:3a:dd:11:22:34 FAILED',
    '? (192.168.1.77) at a4:83:e7:44:55:66 on en0 ifscope [ethernet]',
  ].join('\n');
  const parsed = parseArpTable(sample);
  assert.deepEqual(parsed, [
    { ip4: '192.168.1.1', mac: '94:94:26:aa:bb:cc' },
    { ip4: '192.168.1.50', mac: 'd8:3a:dd:11:22:33' },
    { ip4: '192.168.1.77', mac: 'a4:83:e7:44:55:66' },
  ]);
});

await test('wifi: parses Windows netsh interfaces and BSSID neighbor scan', () => {
  const ifaceTxt = `
    Name                   : Wi-Fi
    SSID                   : JioFiber_5G
    BSSID                  : 94:94:26:12:34:56
    Radio type             : 802.11ax
    Band                   : 5 GHz
    Channel                : 36
    Receive rate (Mbps)    : 1201
    Transmit rate (Mbps)   : 960
    Signal                 : 84%
  `;
  const sta = parseWindowsWlanInterfaces(ifaceTxt);
  assert.equal(sta.ssid, 'JioFiber_5G');
  assert.equal(sta.band, '5');
  assert.equal(sta.channel, 36);
  assert.equal(sta.standard, 'ax');
  assert.equal(sta.sig, -58);

  const scanTxt = `
SSID 1 : Neighbor5G
    Network type            : Infrastructure
    Authentication          : WPA2-Personal
    Encryption              : CCMP
    BSSID 1                 : ac:84:c6:11:22:33
         Signal             : 72%
         Radio type         : 802.11ax
         Channel            : 149
  `;
  const nets = parseWindowsWlanNetworks(scanTxt);
  assert.equal(nets.length, 1);
  assert.equal(nets[0].bssid, 'ac:84:c6:11:22:33');
  assert.equal(nets[0].ch, 149);
  assert.equal(nets[0].gen, 6);
});

await test('wifi: parses Linux iw scan and macOS airport scan outputs', () => {
  const iwOut = [
    'BSS 94:94:26:11:22:33(on wlan0)',
    '\tfreq: 5180',
    '\tsignal: -54.00 dBm',
    '\tSSID: JioRouter_5G',
    '\tHE capabilities:',
    '\t\t* channel width: 80 MHz',
  ].join('\n');
  const iwNets = parseIwScan(iwOut);
  assert.equal(iwNets.length, 1);
  assert.equal(iwNets[0].ssid, 'JioRouter_5G');
  assert.equal(iwNets[0].ch, 36);
  assert.equal(iwNets[0].signal_dbm, -54);
  assert.equal(iwNets[0].gen, 6);
  assert.equal(iwNets[0].width_mhz, 80);

  const macOut = [
    '                            SSID BSSID             RSSI CHANNEL HT CC SECURITY',
    '                       HomeWiFi 94:94:26:aa:bb:cc -61  149     Y  IN WPA2(PSK/AES/AES)',
  ].join('\n');
  const macNets = parseAirportScan(macOut);
  assert.equal(macNets.length, 1);
  assert.equal(macNets[0].ssid, 'HomeWiFi');
  assert.equal(macNets[0].ch, 149);
  assert.equal(macNets[0].signal_dbm, -61);
});

await test('vendors: parses ASUS appGet.cgi JSON telemetry cleanly', () => {
  const raw = JSON.stringify({
    productid: 'RT-AX86U',
    firmver: '3.0.0.4.388',
    buildno: '24243',
    uptime: '86400',
    wan0_ipaddr: '203.0.113.45',
    wan_state_t: '2',
    cpu_usage: { cpu_total: 14 },
    memory_usage: { mem_total: 1048576, mem_free: 524288 },
    get_clientlist: {
      'AA:BB:CC:11:22:33': { mac: 'AA:BB:CC:11:22:33', ip: '192.168.50.10', name: 'Pixel-8', isOnline: '1' },
      'AA:BB:CC:11:22:44': { mac: 'AA:BB:CC:11:22:44', ip: '192.168.50.11', name: 'Old-Phone', isOnline: '0' },
    },
  });
  const parsed = parseAsusAppGet(raw);
  assert.equal(parsed.authOk, true);
  assert.equal(parsed.model, 'RT-AX86U');
  assert.equal(parsed.firmware, '3.0.0.4.388.24243');
  assert.equal(parsed.cpu_pct, 14);
  assert.equal(parsed.wanUp, true);
  assert.equal(parsed.clients.length, 1);
  assert.equal(parsed.clients[0].host, 'Pixel-8');
});

await test('upnp: parses IGD device XML and resolves SOAP control URLs', () => {
  const xml = `
  <root xmlns="urn:schemas-upnp-org:device-1-0">
    <device>
      <friendlyName>TP-Link Archer AX50</friendlyName>
      <manufacturer>TP-Link</manufacturer>
      <modelName>Archer AX50</modelName>
      <serviceList>
        <service>
          <serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType>
          <controlURL>/ctl/IPConn</controlURL>
        </service>
        <service>
          <serviceType>urn:schemas-upnp-org:service:WANCommonInterfaceConfig:1</serviceType>
          <controlURL>/ctl/CmnIfCfg</controlURL>
        </service>
      </serviceList>
    </device>
  </root>`;
  const parsed = parseUpnpDeviceDescription(xml, 'http://192.168.0.1:1900/rootDesc.xml');
  assert.equal(parsed.manufacturer, 'TP-Link');
  assert.equal(parsed.modelName, 'Archer AX50');
  assert.equal(parsed.services.length, 2);
  assert.equal(parsed.services[0].controlURL, 'http://192.168.0.1:1900/ctl/IPConn');
});

await test('snmp: round-trips ASN.1 BER v2c packet encoding & decoding', () => {
  const pkt = encodeSnmpPacket('public', 0xa0, 42, ['1.3.6.1.2.1.1.1.0', '1.3.6.1.2.1.1.3.0']);
  const dec = decodeSnmpResponse(pkt);
  assert.equal(dec.reqId, 42);
  assert.equal(dec.items.length, 2);
  assert.equal(dec.items[0].oid, '1.3.6.1.2.1.1.1.0');
  assert.equal(dec.items[1].oid, '1.3.6.1.2.1.1.3.0');
});

await test('vendors: accurately fingerprints stock routers across major brands', () => {
  assert.equal(fingerprintRouter({ html: '<title>JioHomeGateway</title>' }).id, 'jio-stock');
  assert.equal(fingerprintRouter({ html: '<script src="/luci-static/resources/uci.js"></script><a href="/cgi-bin/luci">' }).adapter, 'luci');
  assert.equal(fingerprintRouter({ html: '<title>ASUS Wireless Router RT-AX86U</title>' }).id, 'asus');
  assert.equal(fingerprintRouter({ html: '<title>TP-Link Archer C6</title>' }).id, 'tplink');
  assert.equal(fingerprintRouter({ html: '<title>Nokia Beacon G-2425G-A Airtel</title>' }).id, 'nokia-airtel');
  assert.equal(fingerprintRouter({ html: '<title>MikroTik RouterOS WebFig</title>' }).adapter, 'mikrotik-rest');
  assert.equal(fingerprintRouter({ html: '<title>ZXHN F670L</title>' }).id, 'zte');
  assert.equal(fingerprintRouter({ html: '<title>EchoLife HG8145V5</title>' }).id, 'huawei');
});

await test('dns: parses wire DNS query and builds 0.0.0.0 sinkhole reply', () => {
  const q = Buffer.from([
    0x12, 0x34, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    3, ...Buffer.from('ads'), 7, ...Buffer.from('example'), 3, ...Buffer.from('com'), 0,
    0x00, 0x01, 0x00, 0x01,
  ]);
  const parsed = extractQueryName(q);
  assert.deepEqual(parsed, { name: 'ads.example.com', qtype: 1 });
  const blockedReply = buildNxdomainOrZeroReply(q, 1);
  assert.equal(blockedReply.readUInt16BE(0), 0x1234);
  assert.equal(blockedReply.readUInt16BE(6), 1); // 1 answer
  assert.deepEqual([...blockedReply.subarray(blockedReply.length - 4)], [0, 0, 0, 0]);
});

await test('schema + server: produces valid v2 state/channels & serves UI + API cleanly', async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'jiospidown-uni-'));
  try {
    const store = new Store(tmpDir);
    const dnsSrv = new LocalDnsServer({ port: 0, geoDb: null });
    dnsSrv.running = true;
    dnsSrv.port = 53;
    const hostRes = {
      cpu_pct: 12.4, load1: 0.45, mem_total_bytes: 8_000_000_000, mem_avail_bytes: 4_000_000_000,
      uptime_s: 3600, hostname: 'companion-host', arch: 'win32/x64', kernel: '10.0.22631',
      rss_bytes: 42_000_000, disk: { total_bytes: 100_000_000_000, free_bytes: 50_000_000_000, used_bytes: 50_000_000_000 },
    };
    const wifiEnv = {
      sta: { ssid: 'MyHome5G', bssid: '94:94:26:11:22:33', channel: 36, band: '5', freq_mhz: 5180, sig: -52, link_mbps: 866, rx_mbps: 780, standard: 'ax' },
      nets: [{ bssid: 'ac:84:c6:11:22:33', ssid: 'Neighbor', ch: 40, width_mhz: 80, signal_dbm: -71, gen: 6 }],
      scanned_at: 1796800000,
    };
    const stateDoc = buildStateDocument({
      store,
      hostIface: { name: 'Wi-Fi', ip4: '192.168.1.25', cidr4: '192.168.1.0/24', mac: '48:a4:72:01:02:03' },
      gatewayIp: '192.168.1.1',
      hostRes,
      upnpStats: { available: true, manufacturer: 'TP-Link', model: 'Archer AX50', ip4: '203.0.113.10', up: true, uptime_s: 7200, down_bps: 25_000_000, up_bps: 3_000_000, rx_bytes: 1_000_000, tx_bytes: 200_000 },
      snmpStats: { available: false },
      routerInfo: { id: 'tplink', brand: 'TP-Link', model: 'Archer AX50', title: 'Archer AX50', adapter: 'none' },
      adapterTele: null,
      lanDevices: [
        { mac: '94:94:26:11:22:33', ip4: '192.168.1.1', ip6: [], host: 'router', mdns: null, vendor: 'Reliance Jio', os: 'router', detectedKind: 'router', isSelf: false, isGateway: true, link: { type: 'wired' }, first_seen: 1796800000 },
        { mac: '48:a4:72:01:02:03', ip4: '192.168.1.25', ip6: [], host: 'my-laptop', mdns: null, vendor: 'Intel', os: 'windows', detectedKind: 'laptop', isSelf: true, isGateway: false, link: { type: 'wifi' }, first_seen: 1796800000 },
      ],
      wifiEnv,
      dnsSrv,
      geoDb: null,
      latency: { gateway: 1.4, cloudflare: 12.3, google: 14.1 },
      sparks: { cpu: [10, 12.4], mem: [50, 50], wanDown: [20, 25] },
    });

    const chanDoc = buildChannelsDocument(wifiEnv);
    const stFile = path.join(tmpDir, 'state.json');
    const chFile = path.join(tmpDir, 'channels.json');
    fs.writeFileSync(stFile, JSON.stringify(stateDoc));
    fs.writeFileSync(chFile, JSON.stringify(chanDoc));

    const pyOut = execFileSync(PY_BIN, [path.join(ROOT, 'dev', 'check-schema.py'), stFile], { encoding: 'utf8' });
    assert.match(pyOut, /check-schema: ok/);
    assert.equal(stateDoc.jio?.dot?.preset, 'cloudflare');
    assert.equal(stateDoc.devices[0].vendor, 'Reliance Jio');
    assert.equal(stateDoc.wan.nat4?.status, 'public');
    const rtDoc = buildRtDocument({
      store,
      hostIface: { name: 'Wi-Fi', ip4: '192.168.1.25' },
      hostRes,
      upnpStats: { available: true, up: true, down_bps: 25_000_000, up_bps: 3_000_000 },
      snmpStats: { available: false },
      routerInfo: { model: 'Archer AX50' },
      lanDevices: stateDoc.devices,
    });
    assert.equal(rtDoc.v, 1);
    assert.ok(rtDoc.verdicts.length >= 1);
    const chCheck = execFileSync(PY_BIN, [
      '-c',
      `import importlib.util, json, sys; spec = importlib.util.spec_from_file_location('cs', sys.argv[1]); cs = importlib.util.module_from_spec(spec); spec.loader.exec_module(cs); errs = cs.validate(json.load(open(sys.argv[2])), cs.CHANNELS_SCHEMA); assert not errs, errs; print('channels ok')`,
      path.join(ROOT, 'dev', 'check-schema.py'),
      chFile,
    ], { encoding: 'utf8' });
    assert.match(chCheck, /channels ok/);

    // Live web server API test + password auth test
    const runtime = {
      gatewayIp: '192.168.1.1',
      hostIface: { name: 'Wi-Fi', ip4: '192.168.1.25', mac: '48:a4:72:01:02:03' },
      wifiEnv,
      dnsSrv,
      wanGeo: { cc: null, org: 'TP-Link' },
      getState: () => stateDoc,
      getRt: () => rtDoc,
      getDoctorChecks: () => [],
      refreshWifi: async () => wifiEnv,
    };
    const srv = await startWebServer({ port: 0, wwwDir: path.join(ROOT, 'router', 'www'), store, runtime });
    const port = srv.address().port;
    try {
      const rHtml = await fetch(`http://127.0.0.1:${port}/`);
      assert.equal(rHtml.status, 200);
      assert.match(await rHtml.text(), /JioSpidown/);

      const rSt = await fetch(`http://127.0.0.1:${port}/api/x?op=state`);
      assert.equal(rSt.status, 200);
      const jSt = await rSt.json();
      assert.equal(jSt.router.model, 'Archer AX50');
      assert.equal(jSt.devices.length, 2);

      const rCh = await fetch(`http://127.0.0.1:${port}/api/x?op=channels`);
      assert.equal(rCh.status, 200);
      assert.equal((await rCh.json()).radios.length, 2);

      const rRt = await fetch(`http://127.0.0.1:${port}/api/x?op=rt`);
      assert.equal(rRt.status, 200);
      assert.equal((await rRt.json()).v, 1);

      const rTools = await fetch(`http://127.0.0.1:${port}/api/x?op=tools_status`);
      assert.equal(rTools.status, 200);
      assert.equal((await rTools.json()).unsupported, true);

      const rVpn = await fetch(`http://127.0.0.1:${port}/api/x?op=vpn_status`);
      assert.equal(rVpn.status, 200);
      const jVpn = await rVpn.json();
      assert.equal(jVpn.companion, true);
      assert.ok(Array.isArray(jVpn.tunnels));

      const rVpnMut = await fetch(`http://127.0.0.1:${port}/api/x?op=vpn_toggle`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-Jiospidown': '1' },
        body: JSON.stringify({ id: 'wg0', enabled: false }),
      });
      assert.equal(rVpnMut.status, 400);
      assert.equal((await rVpnMut.json()).error, 'requires_router_root');

      const rUpd = await fetch(`http://127.0.0.1:${port}/api/x?op=update_status`);
      assert.equal(rUpd.status, 200);
      assert.equal((await rUpd.json()).companion, true);

      const rMesh = await fetch(`http://127.0.0.1:${port}/api/x?op=mesh_status`);
      assert.equal(rMesh.status, 200);
      const jMesh = await rMesh.json();
      assert.equal(jMesh.companion, true);
      assert.ok(Array.isArray(jMesh.nodes) && jMesh.nodes.length >= 1);

      const rLeak = await fetch(`http://127.0.0.1:${port}/api/x?op=vpn_leak_test`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-Jiospidown': '1' },
        body: JSON.stringify({ id: 'wg0' }),
      });
      assert.equal(rLeak.status, 400);
      assert.equal((await rLeak.json()).error, 'requires_router_root');

      const rSh = await fetch(`http://127.0.0.1:${port}/api/x?op=shield_status`);
      assert.equal(rSh.status, 200);
      assert.equal((await rSh.json()).companion, true);

      const rDd = await fetch(`http://127.0.0.1:${port}/api/x?op=ddns_status`);
      assert.equal(rDd.status, 200);
      assert.equal((await rDd.json()).companion, true);

      const rUl = await fetch(`http://127.0.0.1:${port}/api/x?op=uplinks_status`);
      assert.equal(rUl.status, 200);
      assert.equal((await rUl.json()).companion, true);

      const rWol = await fetch(`http://127.0.0.1:${port}/api/x?op=wake`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-Jiospidown': '1' },
        body: JSON.stringify({ mac: '48:a4:72:01:02:03' }),
      });
      assert.equal(rWol.status, 200);
      assert.equal((await rWol.json()).ok, true);

      // Rename device & room coverage persist
      const rRen = await fetch(`http://127.0.0.1:${port}/api/x?op=rename`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-Jiospidown': '1' },
        body: JSON.stringify({ mac: '48:a4:72:01:02:03', name: 'Work Laptop', kind: 'laptop' }),
      });
      assert.equal(rRen.status, 200);
      assert.equal(store.data.names['48:a4:72:01:02:03'], 'Work Laptop');

      // Enable dashboard password protection & check 401 guard
      const rAuth = await fetch(`http://127.0.0.1:${port}/api/x?op=auth_set`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-Jiospidown': '1' },
        body: JSON.stringify({ mode: 'key', username: 'admin', password: 'super-secret-password' }),
      });
      assert.equal(rAuth.status, 200);
      const rDenied = await fetch(`http://127.0.0.1:${port}/api/x?op=state`);
      assert.equal(rDenied.status, 401);
    } finally {
      srv.close();
    }
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

console.log(`agent tests: ${passed} passed, 0 failed`);
