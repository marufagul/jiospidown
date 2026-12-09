#!/usr/bin/env node
// JioSpidown Universal LAN Companion — runs without root on stock/OEM routers of any brand.
import fs from 'node:fs';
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
import { buildStateDocument } from './state.mjs';
import { Store } from './store.mjs';
import { normMac } from './util.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, '..');
const WWW = path.join(ROOT, 'router', 'www');

function parseArgs(argv) {
  const opts = {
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
    if (a === '--port' && argv[i + 1]) opts.port = Number(argv[++i]);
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
      console.log(`JioSpidown Universal (zero-root multi-router companion)
Usage: node agent/index.mjs [options]
  --port <n>            Web dashboard port (default 9080)
  --data-dir <path>     Data & history folder (default ~/.jiospidown)
  --dns                 Start built-in DNS/AdBlock/DoT resolver for app & domain telemetry
  --dns-port <n>        DNS port (default 53, implies --dns)
  --upstream <ip>       Fallback DNS upstream IP (default auto gateway/1.1.1.1)
  --snmp-community <s>  SNMP v1/v2c read community (default "public")
  --gateway <ip>        Override auto-detected gateway IP
  --router-user <u>     Optional router Web UI username (OpenWrt LuCI / MikroTik REST)
  --router-pass <p>     Optional router Web UI password
  --once                Run one full discovery cycle, print JSON state, and exit`);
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
  const pushSpark = (arr, val, max = 60) => {
    if (typeof val !== 'number' || !Number.isFinite(val)) return;
    arr.push(val);
    if (arr.length > max) arr.shift();
  };

  const runtime = {
    gatewayIp,
    hostIface: hostIfaceInit,
    wifiEnv: { sta: null, nets: [], scanned_at: 0 },
    dnsSrv,
    wanGeo: { cc: null, org: null },
    latestState: null,
    getState: () => runtime.latestState,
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
      const gwMacHint = extraArp.find(x => x.ip4 === gatewayIp)?.mac;
      await detector.detect({ gatewayIp, upnp: u, snmp: s, gatewayVendor: gwMacHint ? null : null });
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
      });
    }

    pushSpark(sparks.cpu, hostRes.cpu_pct);
    const memPct = hostRes.mem_total_bytes
      ? Math.round(((hostRes.mem_total_bytes - (hostRes.mem_avail_bytes || 0)) / hostRes.mem_total_bytes) * 1000) / 10
      : null;
    pushSpark(sparks.mem, memPct);
    const wanMbps = (lastUpnp?.down_bps ?? lastSnmp?.wanIf?.down_bps ?? 0) / 1e6;
    pushSpark(sparks.wanDown, Math.round(wanMbps * 100) / 100);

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

  const timer = setInterval(() => {
    collectCycle().catch(() => {});
  }, 2000);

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
