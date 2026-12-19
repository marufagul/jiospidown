#!/usr/bin/env node
// JioSpidown Universal LAN Companion — runs without root on stock/OEM routers of any brand.
import crypto from 'node:crypto';
import fs from 'node:fs';
import https from 'node:https';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { RouterDetector } from './adapters/index.mjs';
import { detectGateway, pickPrimaryInterface, pingHost, sampleHostResources, tcpPing } from './probe-host.mjs';
import { LocalDnsServer } from './probes/dns.mjs';
import { GeoDb } from './probes/geo.mjs';
import { LanScanner } from './probes/lan.mjs';
import { SnmpPoller } from './probes/snmp.mjs';
import { UpnpPoller } from './probes/upnp.mjs';
import { probeHostWifi } from './probes/wifi.mjs';
import { startWebServer } from './server.mjs';
import { buildRtDocument, buildStateDocument } from './state.mjs';
import { Store } from './store.mjs';
import { normMac, vendorFromMac } from './util.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, '..');
const WWW = path.join(ROOT, 'router', 'www');
const DEFAULT_RAW = 'https://raw.githubusercontent.com/marufagul/jiospidown/dist';

function readVersion() {
  try {
    return fs.readFileSync(path.join(ROOT, 'packaging', 'VERSION'), 'utf8').trim();
  } catch {
    return '1.0.1';
  }
}

function httpsGetBuffer(url, maxBytes = 12 * 1024 * 1024, redirects = 4) {
  return new Promise((resolve, reject) => {
    https.get(url, { timeout: 25000 }, (res) => {
      if ([301, 302, 307, 308].includes(res.statusCode) && res.headers.location && redirects > 0) {
        res.resume();
        return httpsGetBuffer(new URL(res.headers.location, url).toString(), maxBytes, redirects - 1).then(resolve, reject);
      }
      if (res.statusCode >= 400) {
        res.resume();
        return reject(new Error(`HTTP ${res.statusCode} fetching ${url}`));
      }
      const chunks = [];
      let total = 0;
      res.on('data', (c) => {
        total += c.length;
        if (total > maxBytes) { res.destroy(); return reject(new Error('download exceeded size limit')); }
        chunks.push(c);
      });
      res.on('end', () => resolve(Buffer.concat(chunks)));
    }).on('error', reject).on('timeout', () => reject(new Error(`timeout fetching ${url}`)));
  });
}

export async function updateGeoDb(dataDir, rawBase = process.env.JIOSPIDOWN_RAW || DEFAULT_RAW) {
  fs.mkdirSync(dataDir, { recursive: true });
  const base = rawBase.replace(/\/+$/, '');
  const [shaBuf, geoBuf] = await Promise.all([
    httpsGetBuffer(`${base}/geo.bin.sha256`, 4096),
    httpsGetBuffer(`${base}/geo.bin`),
  ]);
  const expected = shaBuf.toString('utf8').trim().split(/\s+/)[0]?.toLowerCase();
  if (!expected || !/^[0-9a-f]{64}$/.test(expected)) {
    throw new Error('Invalid geo.bin.sha256 manifest');
  }
  const actual = crypto.createHash('sha256').update(geoBuf).digest('hex');
  if (actual !== expected) {
    throw new Error(`SHA-256 mismatch for geo.bin (expected ${expected}, got ${actual})`);
  }
  const magic = geoBuf.subarray(0, 7).toString('ascii');
  if (magic !== 'LKGEO1\n' && magic !== 'NDGEO1\n') {
    throw new Error('Downloaded geo.bin has invalid magic header');
  }
  const dest = path.join(dataDir, 'geo.bin');
  const tmp = `${dest}.tmp.${process.pid}`;
  fs.writeFileSync(tmp, geoBuf);
  fs.renameSync(tmp, dest);
  return { path: dest, bytes: geoBuf.length, sha256: actual };
}

function parseArgs(argv) {
  const opts = {
    cmd: null,
    port: 9080,
    dataDir: path.join(os.homedir(), '.jiospidown'),
    dns: false,
    dnsPort: 53,
    upstream: null,
    snmpCommunity: null,
    gateway: null,
    routerUser: null,
    routerPass: null,
    once: false,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === 'geo-update' || a === '--geo-update') opts.cmd = 'geo-update';
    else if (a === '-v' || a === '--version') {
      console.log(`jiospidown-universal v${readVersion()}`);
      process.exit(0);
    } else if (a === '--port' && argv[i + 1]) opts.port = Number(argv[++i]);
    else if (a === '--data-dir' && argv[i + 1]) opts.dataDir = path.resolve(argv[++i]);
    else if (a === '--dns') opts.dns = true;
    else if (a === '--dns-port' && argv[i + 1]) { opts.dns = true; opts.dnsPort = Number(argv[++i]); }
    else if (a === '--upstream' && argv[i + 1]) opts.upstream = argv[++i];
    else if (a === '--snmp-community' && argv[i + 1]) opts.snmpCommunity = argv[++i];
    else if (a === '--gateway' && argv[i + 1]) opts.gateway = argv[++i];
    else if (a === '--router-user' && argv[i + 1]) opts.routerUser = argv[++i];
    else if (a === '--router-pass' && argv[i + 1]) opts.routerPass = argv[++i];
    else if (a === '--once') opts.once = true;
    else if (a === '-h' || a === '--help') {
      console.log(`JioSpidown Universal v${readVersion()} (zero-root multi-router companion)
Usage: node agent/index.mjs [command] [options]
Commands:
  geo-update            Download & SHA-256 verify offline geo.bin database for Data Map

Options:
  --port <n>            Web dashboard port (default 9080)
  --data-dir <path>     Data & history folder (default ~/.jiospidown)
  --dns                 Start built-in DNS/AdBlock/DoT resolver for app & domain telemetry
  --dns-port <n>        DNS port (default 53, implies --dns)
  --upstream <ip>       Fallback DNS upstream IP (default auto gateway/1.1.1.1)
  --snmp-community <s>  SNMP v1/v2c read community (default "public")
  --gateway <ip>        Override auto-detected gateway IP
  --router-user <u>     Optional router Web UI username (OpenWrt LuCI / MikroTik REST / ASUS)
  --router-pass <p>     Optional router Web UI password
  --once                Run one full discovery cycle, print JSON state, and exit
  --version             Show version and exit`);
      process.exit(0);
    }
  }
  return opts;
}

export async function runUniversal(opts) {
  const store = new Store(opts.dataDir);
  if (opts.snmpCommunity) store.data.settings.snmpCommunity = opts.snmpCommunity;
  if (opts.gateway) store.data.settings.gatewayOverride = opts.gateway;
  if (opts.routerUser) store.data.settings.routerUsername = opts.routerUser;
  if (opts.routerPass) store.data.settings.routerPassword = opts.routerPass;

  const geoDb = new GeoDb();
  for (const cand of [path.join(opts.dataDir, 'geo.bin'), path.join(ROOT, 'router', 'geo.bin')]) {
    if (geoDb.load(cand)) break;
  }

  const upnp = new UpnpPoller();
  const snmp = new SnmpPoller();
  const lan = new LanScanner();
  const detector = new RouterDetector();

  const hostIfaceInit = pickPrimaryInterface();
  const gwInit = await detectGateway();
  const gatewayIp = store.data.settings.gatewayOverride || gwInit.gateway;

  const dnsSrv = new LocalDnsServer({
    port: opts.dnsPort,
    upstream: opts.upstream || '1.1.1.1',
    dotPreset: store.data.settings.dotPreset || 'cloudflare',
    useDot: true,
    geoDb,
  });
  dnsSrv.adblockOn = Boolean(store.data.settings.adblockOn);
  dnsSrv.allowSet = new Set(store.data.settings.allowDomains || []);

  if (opts.dns) {
    const ok = await dnsSrv.start();
    if (ok && dnsSrv.adblockOn) dnsSrv.updateBlocklist().catch(() => {});
  }

  const sparks = { cpu: [], mem: [], wanDown: [] };
  const rtHist = { ts: [], cpu: [], user: [], sys: [], iow: [], sirq: [], mem_used_mb: [], mem_pct: [], mem_avail_mb: [], temp_c: [], rx_mbps: [], tx_mbps: [], ct: [], ct_hw: [], ct_sw: [], sn_drop: [] };
  const pushSpark = (arr, val, max = 60) => {
    if (typeof val !== 'number' || !Number.isFinite(val)) return;
    arr.push(val);
    if (arr.length > max) arr.shift();
  };
  const pushRt = (sample) => {
    const pushCol = (k, v) => { rtHist[k].push(v); if (rtHist[k].length > 180) rtHist[k].shift(); };
    pushCol('ts', sample.ts);
    pushCol('cpu', sample.cpu);
    pushCol('user', sample.user ?? sample.cpu);
    pushCol('sys', sample.sys);
    pushCol('iow', 0);
    pushCol('sirq', 0);
    pushCol('mem_used_mb', sample.mem_used_mb ?? 0);
    pushCol('mem_pct', sample.mem_pct);
    pushCol('mem_avail_mb', sample.mem_avail_mb);
    pushCol('temp_c', sample.temp_c);
    pushCol('rx_mbps', sample.rx_mbps);
    pushCol('tx_mbps', sample.tx_mbps);
    pushCol('ct', sample.ct);
    pushCol('ct_hw', 0);
    pushCol('ct_sw', 0);
    pushCol('sn_drop', 0);
  };

  let lastHostRes = sampleHostResources(opts.dataDir);
  let rtViewUntil = 0;

  const runtime = {
    gatewayIp,
    hostIface: hostIfaceInit,
    wifiEnv: { sta: null, nets: [], scanned_at: 0 },
    dnsSrv,
    wanGeo: { cc: null, org: null },
    latestState: null,
    getState: () => runtime.latestState,
    getRt: () => {
      rtViewUntil = Date.now() + 15000;
      return buildRtDocument({
        store,
        hostIface: runtime.hostIface,
        hostRes: lastHostRes,
        upnpStats: lastUpnp,
        snmpStats: lastSnmp,
        adapterTele: lastAdapter,
        routerInfo: detector.info,
        lanDevices: lastLanDevices,
        rtHist,
      });
    },
    refreshWifi: async () => {
      runtime.wifiEnv = await probeHostWifi();
      return runtime.wifiEnv;
    },
    getDoctorChecks: () => {
      const st = runtime.latestState;
      return [
        { name: 'gateway', ok: Boolean(gatewayIp), detail: gatewayIp || 'not found' },
        { name: 'upnp_igd', ok: Boolean(st?.vendor?.universal?.upnp), detail: st?.vendor?.universal?.upnp ? 'UPnP IGD active' : 'no UPnP response' },
        { name: 'snmp', ok: Boolean(st?.vendor?.universal?.snmp), detail: st?.vendor?.universal?.snmp ? 'SNMP active' : 'not responding' },
        { name: 'router_http', ok: Boolean(detector.info?.brand), detail: detector.info?.model || 'generic' },
        { name: 'dns_proxy', ok: Boolean(dnsSrv.running), detail: dnsSrv.running ? `listening on :${dnsSrv.port}` : (dnsSrv.error || 'off (start with --dns)') },
        { name: 'geo_db', ok: Boolean(geoDb.loaded), detail: geoDb.loaded ? geoDb.path : 'geo.bin absent' },
      ];
    },
  };

  let slowTick = 0;
  let lastWifi = { sta: null, nets: [], scanned_at: 0 };
  let lastLanDevices = [];
  let lastUpnp = upnp.lastStats;
  let lastSnmp = { available: false };
  let lastAdapter = null;
  let lastLatency = { gateway: null, cloudflare: null, google: null };

  async function collectCycle() {
    const now = Date.now();
    runtime.hostIface = pickPrimaryInterface();
    const hostRes = sampleHostResources(opts.dataDir);
    lastHostRes = hostRes;

    const doSlow = now - slowTick >= 10000 || !runtime.latestState;
    const creds = store.data.settings.routerUsername
      ? { username: store.data.settings.routerUsername, password: store.data.settings.routerPassword }
      : null;

    if (doSlow) {
      slowTick = now;
      const [u, s, w, cPing, gPing, gwPing] = await Promise.all([
        upnp.poll(gatewayIp),
        snmp.poll(gatewayIp, store.data.settings.snmpCommunity || 'public'),
        probeHostWifi(),
        tcpPing('1.1.1.1', 443, 1200),
        tcpPing('8.8.8.8', 443, 1200),
        pingHost(gatewayIp),
      ]);
      lastUpnp = u;
      lastSnmp = s;
      lastWifi = w;
      runtime.wifiEnv = w;
      lastLatency = { gateway: gwPing, cloudflare: cPing, google: gPing };

      // Detect gateway MAC & brand
      const extraArp = [...(s.arpDevices || [])];
      const gwMacHint = extraArp.find(x => x.ip4 === gatewayIp)?.mac
        || lastLanDevices.find(x => x.ip4 === gatewayIp)?.mac
        || null;
      await detector.detect({ gatewayIp, upnp: u, snmp: s, gatewayVendor: gwMacHint ? vendorFromMac(gwMacHint) : null });
      lastAdapter = await detector.pollTelemetry(creds);

      const adapterClients = (lastAdapter?.clients || []).map(c => ({
        mac: normMac(c.mac),
        ip4: c.ip4,
        host: c.host,
      }));
      lastLanDevices = await lan.scan({
        primaryIface: runtime.hostIface,
        gatewayIp,
        extraArp,
        adapterClients,
        ssdpHints: upnp.getSsdpHints(),
      });
    }

    pushSpark(sparks.cpu, hostRes.cpu_pct);
    const memPct = hostRes.mem_total_bytes
      ? Math.round(((hostRes.mem_total_bytes - (hostRes.mem_avail_bytes || 0)) / hostRes.mem_total_bytes) * 1000) / 10
      : null;
    pushSpark(sparks.mem, memPct);
    const wanMbps = (lastUpnp?.down_bps ?? lastSnmp?.wanIf?.down_bps ?? 0) / 1e6;
    const wanUpMbps = (lastUpnp?.up_bps ?? lastSnmp?.wanIf?.up_bps ?? 0) / 1e6;
    pushSpark(sparks.wanDown, Math.round(wanMbps * 100) / 100);
    pushRt({
      ts: Math.floor(now / 1000),
      cpu: lastAdapter?.cpu_pct ?? hostRes.cpu_pct ?? 0,
      user: hostRes.user_pct ?? hostRes.cpu_pct ?? 0,
      sys: hostRes.sys_pct ?? 0,
      mem_used_mb: Math.round(((Math.max(0, (hostRes.mem_total_bytes || 0) - (hostRes.mem_avail_bytes || 0))) / 1048576) * 10) / 10,
      mem_pct: memPct ?? 0,
      mem_avail_mb: Math.round(((hostRes.mem_avail_bytes || 0) / 1048576) * 10) / 10,
      temp_c: hostRes.thermal?.max_c ?? 0,
      rx_mbps: Math.round(wanMbps * 100) / 100,
      tx_mbps: Math.round(wanUpMbps * 100) / 100,
      ct: lastLanDevices.length,
    });

    const stateDoc = buildStateDocument({
      store,
      hostIface: runtime.hostIface,
      gatewayIp,
      hostRes,
      upnpStats: lastUpnp,
      snmpStats: lastSnmp,
      routerInfo: detector.info,
      adapterTele: lastAdapter,
      lanDevices: lastLanDevices,
      wifiEnv: lastWifi,
      dnsSrv,
      geoDb,
      latency: lastLatency,
      sparks,
    });

    runtime.wanGeo = { cc: stateDoc.wan.home_cc, org: stateDoc.wan.isp };
    runtime.latestState = stateDoc;

    store.recordSample({
      downMbps: (stateDoc.wan.down_bps || 0) / 1e6,
      upMbps: (stateDoc.wan.up_bps || 0) / 1e6,
      wifiMbps: 0,
      onlineCount: stateDoc.devices.length,
      wanRxBytes: lastUpnp?.rx_bytes ?? lastSnmp?.wanIf?.rx_bytes ?? null,
      wanTxBytes: lastUpnp?.tx_bytes ?? lastSnmp?.wanIf?.tx_bytes ?? null,
      pingMs: lastLatency.cloudflare ?? lastLatency.google,
      ispPingMs: lastLatency.gateway,
    });
    store.save();
    return stateDoc;
  }

  await collectCycle();
  if (opts.once) {
    dnsSrv.stop();
    lan.stop();
    return runtime.latestState;
  }

  const srv = await startWebServer({ port: opts.port, wwwDir: WWW, store, runtime });
  console.log(`JioSpidown Universal running:`);
  console.log(`  Local:    http://127.0.0.1:${opts.port}/`);
  if (runtime.hostIface?.ip4) console.log(`  LAN:      http://${runtime.hostIface.ip4}:${opts.port}/`);
  console.log(`  Gateway:  ${gatewayIp} (${detector.info.model})`);
  console.log(`  UPnP IGD: ${lastUpnp.available ? 'yes' : 'no'}   SNMP: ${lastSnmp.available ? 'yes' : 'no'}   DNS (:53/${dnsSrv.port}): ${dnsSrv.running ? 'on' : 'off'}`);

  let tickBusy = false;
  const timer = setInterval(() => {
    if (tickBusy) return;
    if (Date.now() < rtViewUntil) {
      lastHostRes = sampleHostResources(opts.dataDir);
      const memTot = lastHostRes.mem_total_bytes || 1;
      pushRt({
        ts: Math.floor(Date.now() / 1000),
        cpu: lastAdapter?.cpu_pct ?? lastHostRes.cpu_pct ?? 0,
        user: lastHostRes.user_pct ?? lastHostRes.cpu_pct ?? 0,
        sys: lastHostRes.sys_pct ?? 0,
        mem_used_mb: Math.round(((Math.max(0, (lastHostRes.mem_total_bytes || 0) - (lastHostRes.mem_avail_bytes || 0))) / 1048576) * 10) / 10,
        mem_pct: Math.round(((memTot - (lastHostRes.mem_avail_bytes || 0)) / memTot) * 1000) / 10,
        mem_avail_mb: Math.round(((lastHostRes.mem_avail_bytes || 0) / 1048576) * 10) / 10,
        temp_c: lastHostRes.thermal?.max_c ?? 0,
        rx_mbps: Math.round(((lastUpnp?.down_bps ?? lastSnmp?.wanIf?.down_bps ?? 0) / 1e6) * 100) / 100,
        tx_mbps: Math.round(((lastUpnp?.up_bps ?? lastSnmp?.wanIf?.up_bps ?? 0) / 1e6) * 100) / 100,
        ct: lastLanDevices.length,
      });
    }
    if (Math.floor(Date.now() / 1000) % 2 === 0) {
      tickBusy = true;
      collectCycle().finally(() => { tickBusy = false; });
    }
  }, 1000);

  const shutdown = () => {
    clearInterval(timer);
    dnsSrv.stop();
    lan.stop();
    store.save(true);
    srv.close(() => process.exit(0));
  };
  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
  return { srv, runtime };
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === path.resolve(fileURLToPath(import.meta.url));
if (isMain) {
  const opts = parseArgs(process.argv.slice(2));
  if (opts.cmd === 'geo-update') {
    updateGeoDb(opts.dataDir).then((r) => {
      console.log(`Updated ${r.path} (${r.bytes} bytes, sha256=${r.sha256})`);
      process.exit(0);
    }).catch((err) => {
      console.error('geo-update failed:', err.message || err);
      process.exit(1);
    });
  } else {
    runUniversal(opts).then((res) => {
      if (opts.once) {
        console.log(JSON.stringify(res, null, 2));
        process.exit(0);
      }
    }).catch((err) => {
      console.error('jiospidown-universal:', err.message || err);
      process.exit(1);
    });
  }
}
