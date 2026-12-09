import dgram from 'node:dgram';
import https from 'node:https';
import net from 'node:net';
import tls from 'node:tls';
import { appForDomain, isBackgroundDomain, nowSec } from '../util.mjs';

export const DOT_PRESETS = {
  cloudflare: { provider: 'Cloudflare', host: '1.1.1.1', port: 853, servername: 'cloudflare-dns.com' },
  quad9: { provider: 'Quad9', host: '9.9.9.9', port: 853, servername: 'dns.quad9.net' },
  adguard: { provider: 'AdGuard Public', host: '94.140.14.14', port: 853, servername: 'dns.adguard-dns.com' },
};

const STEVENBLACK_URL = 'https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts';

function readQname(buf, off) {
  const parts = [];
  let p = off;
  let guard = 0;
  while (p < buf.length && guard++ < 64) {
    const l = buf[p++];
    if (l === 0) break;
    if ((l & 0xc0) === 0xc0) {
      p++;
      break;
    }
    if (p + l > buf.length) break;
    parts.push(buf.subarray(p, p + l).toString('utf8'));
    p += l;
  }
  return { name: parts.join('.').toLowerCase(), end: p };
}

export function extractQueryName(pkt) {
  if (!pkt || pkt.length < 13) return null;
  const { name, end } = readQname(pkt, 12);
  const qtype = end + 2 <= pkt.length ? pkt.readUInt16BE(end) : 1;
  return name ? { name, qtype } : null;
}

export function buildNxdomainOrZeroReply(reqPkt, qtype = 1) {
  if (reqPkt.length < 12) return null;
  const resp = Buffer.from(reqPkt);
  // Set QR=1, RA=1, keep RD/CD, RCODE=0 (0.0.0.0 sinkhole for A) or NXDOMAIN
  const flags = reqPkt.readUInt16BE(2);
  resp.writeUInt16BE((flags & 0x0110) | 0x8180, 2);
  resp.writeUInt16BE(1, 4);
  resp.writeUInt16BE(qtype === 1 ? 1 : 0, 6);
  resp.writeUInt16BE(0, 8);
  resp.writeUInt16BE(0, 10);
  if (qtype !== 1) return resp;
  const answer = Buffer.from([
    0xc0, 0x0c, // pointer to QNAME at offset 12
    0x00, 0x01, // A
    0x00, 0x01, // IN
    0x00, 0x00, 0x00, 0x3c, // TTL 60s
    0x00, 0x04, // RDLEN 4
    0x00, 0x00, 0x00, 0x00, // 0.0.0.0
  ]);
  return Buffer.concat([resp, answer]);
}

function forwardDot(pkt, preset, timeoutMs = 2500) {
  return new Promise((resolve) => {
    const cfg = DOT_PRESETS[preset] || DOT_PRESETS.cloudflare;
    const sock = tls.connect({ host: cfg.host, port: cfg.port, servername: cfg.servername, timeout: timeoutMs }, () => {
      const framed = Buffer.alloc(2 + pkt.length);
      framed.writeUInt16BE(pkt.length, 0);
      pkt.copy(framed, 2);
      sock.write(framed);
    });
    let chunks = [];
    let expected = null;
    const finish = (v) => {
      try { sock.destroy(); } catch { /* ignore */ }
      resolve(v);
    };
    sock.on('timeout', () => finish(null));
    sock.on('error', () => finish(null));
    sock.on('data', (d) => {
      chunks.push(d);
      const all = Buffer.concat(chunks);
      if (expected === null && all.length >= 2) expected = all.readUInt16BE(0);
      if (expected !== null && all.length >= expected + 2) {
        finish(all.subarray(2, 2 + expected));
      }
    });
  });
}

function forwardUdp(pkt, upstreamIp = '1.1.1.1', timeoutMs = 2500) {
  return new Promise((resolve) => {
    const sock = dgram.createSocket('udp4');
    let done = false;
    const finish = (v) => {
      if (done) return;
      done = true;
      try { sock.close(); } catch { /* ignore */ }
      resolve(v);
    };
    sock.on('error', () => finish(null));
    sock.on('message', (msg) => finish(msg));
    setTimeout(() => finish(null), timeoutMs);
    sock.send(pkt, 53, upstreamIp, (err) => { if (err) finish(null); });
  });
}

export class LocalDnsServer {
  constructor({ port = 53, upstream = '1.1.1.1', dotPreset = 'cloudflare', useDot = true, geoDb = null }) {
    this.port = port;
    this.upstream = upstream;
    this.dotPreset = dotPreset;
    this.useDot = useDot;
    this.geoDb = geoDb;

    this.running = false;
    this.error = null;
    this.udpSock = null;
    this.tcpSrv = null;

    this.adblockOn = false;
    this.allowSet = new Set();
    this.blockSet = new Set();
    this.blockUpdated = null;

    this.today = { queries: 0, cached: 0, forwarded: 0, failed: 0, blocked: 0 };
    this.blockedCounts = new Map();
    this.clientDomains = new Map(); // ip -> Map(domain -> { count, last_ts })
    this.clientApps = new Map();    // ip -> Map(app -> { count, last_ts })
    this.globalApps = new Map();    // app -> count
    this.recentFeed = [];           // [ts, ip, dom, proto, port, null]
    this.cache = new Map();         // `${name}:${qtype}` -> { exp, pkt }
    this.geoCountries = new Map();  // cc -> bytes-equivalent hits
    this.geoOrgs = new Map();
    this.geoTop = new Map();        // domain -> { d, a, s, cc, o, h, ms }
  }

  async updateBlocklist() {
    const text = await new Promise((resolve) => {
      https.get(STEVENBLACK_URL, { timeout: 15000 }, (res) => {
        if (res.statusCode >= 400) { res.resume(); return resolve(null); }
        const chunks = [];
        res.on('data', c => chunks.push(c));
        res.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
      }).on('error', () => resolve(null)).on('timeout', () => resolve(null));
    });
    if (!text) return false;
    const set = new Set();
    for (const line of text.split(/\r?\n/)) {
      const m = line.match(/^(?:0\.0\.0\.0|127\.0\.0\.1)\s+([^\s#]+)/);
      if (m && m[1] !== 'localhost' && !m[1].endsWith('.localdomain')) set.add(m[1].toLowerCase());
    }
    this.blockSet = set;
    this.blockUpdated = nowSec();
    return true;
  }

  isBlocked(name) {
    if (!this.adblockOn || this.blockSet.size === 0) return false;
    if (this.allowSet.has(name)) return false;
    let d = name;
    while (d) {
      if (this.allowSet.has(d)) return false;
      if (this.blockSet.has(d)) return true;
      const dot = d.indexOf('.');
      if (dot < 0) break;
      d = d.slice(dot + 1);
    }
    return false;
  }

  recordQuery(clientIp, name, app, geo, ms) {
    const ts = nowSec();
    const domMap = this.clientDomains.get(clientIp) || new Map();
    const curD = domMap.get(name) || { count: 0, last: ts };
    curD.count += 1; curD.last = ts;
    domMap.set(name, curD);
    if (domMap.size > 400) {
      const firstKey = domMap.keys().next().value;
      domMap.delete(firstKey);
    }
    this.clientDomains.set(clientIp, domMap);

    if (app && !isBackgroundDomain(name)) {
      const appMap = this.clientApps.get(clientIp) || new Map();
      const curA = appMap.get(app) || { count: 0, last: ts };
      curA.count += 1; curA.last = ts;
      appMap.set(app, curA);
      this.clientApps.set(clientIp, appMap);
      this.globalApps.set(app, (this.globalApps.get(app) || 0) + 1);
    }

    this.recentFeed.push([ts, clientIp, name, 'udp', 443, null]);
    if (this.recentFeed.length > 80) this.recentFeed.shift();

    if (geo && geo.cc) {
      this.geoCountries.set(geo.cc, (this.geoCountries.get(geo.cc) || 0) + 250000);
      const org = geo.org || '~';
      this.geoOrgs.set(org, (this.geoOrgs.get(org) || 0) + 250000);
      const t = this.geoTop.get(name) || { d: name, a: app || null, s: 0, cc: geo.cc, h: 'lat', ms: ms || 12, o: geo.org || null };
      t.s += 1;
      this.geoTop.set(name, t);
    }
  }

  async handlePacket(reqPkt, clientIp) {
    const q = extractQueryName(reqPkt);
    if (!q) return null;
    this.today.queries += 1;
    const { name, qtype } = q;

    if (this.isBlocked(name)) {
      this.today.blocked += 1;
      this.blockedCounts.set(name, (this.blockedCounts.get(name) || 0) + 1);
      return buildNxdomainOrZeroReply(reqPkt, qtype);
    }

    const cacheKey = `${name}:${qtype}`;
    const cHit = this.cache.get(cacheKey);
    if (cHit && cHit.exp > Date.now()) {
      this.today.cached += 1;
      const app = appForDomain(name);
      this.recordQuery(clientIp, name, app, cHit.geo, 1);
      const out = Buffer.from(cHit.pkt);
      reqPkt.copy(out, 0, 0, 2); // rewrite txn id
      return out;
    }

    const t0 = performance.now();
    this.today.forwarded += 1;
    let ans = this.useDot ? await forwardDot(reqPkt, this.dotPreset) : null;
    if (!ans) ans = await forwardUdp(reqPkt, this.upstream || '1.1.1.1');
    if (!ans) {
      this.today.failed += 1;
      return null;
    }
    const ms = Math.round((performance.now() - t0) * 10) / 10;

    // Extract first A record IP from answer if present for GeoIP attribution
    let geo = null;
    if (this.geoDb?.loaded && ans.length >= 16) {
      const last4 = ans.subarray(ans.length - 4);
      const rdlenOff = ans.length - 6;
      if (ans.readUInt16BE(rdlenOff) === 4) {
        const ip = `${last4[0]}.${last4[1]}.${last4[2]}.${last4[3]}`;
        geo = this.geoDb.lookupIp4(ip);
      }
    }

    if (this.cache.size > 1000) this.cache.clear();
    this.cache.set(cacheKey, { exp: Date.now() + 60_000, pkt: Buffer.from(ans), geo });
    this.recordQuery(clientIp, name, appForDomain(name), geo, ms);
    return ans;
  }

  async start() {
    if (this.running) return true;
    try {
      await new Promise((resolve, reject) => {
        const u = dgram.createSocket('udp4');
        u.on('error', reject);
        u.on('message', async (msg, rinfo) => {
          const resp = await this.handlePacket(msg, rinfo.address);
          if (resp) u.send(resp, rinfo.port, rinfo.address, () => {});
        });
        u.bind(this.port, '0.0.0.0', () => {
          this.udpSock = u;
          resolve();
        });
      });

      this.tcpSrv = net.createServer((sock) => {
        let buf = Buffer.alloc(0);
        sock.on('error', () => {});
        sock.on('data', async (chunk) => {
          buf = Buffer.concat([buf, chunk]);
          if (buf.length >= 2) {
            const len = buf.readUInt16BE(0);
            if (buf.length >= len + 2) {
              const req = buf.subarray(2, 2 + len);
              buf = buf.subarray(2 + len);
              const resp = await this.handlePacket(req, sock.remoteAddress?.replace(/^::ffff:/, '') || '127.0.0.1');
              if (resp) {
                const out = Buffer.alloc(2 + resp.length);
                out.writeUInt16BE(resp.length, 0);
                resp.copy(out, 2);
                sock.write(out);
              }
            }
          }
        });
      });
      await new Promise((resolve) => {
        this.tcpSrv.on('error', () => resolve());
        this.tcpSrv.listen(this.port, '0.0.0.0', resolve);
      });

      this.running = true;
      this.error = null;
      return true;
    } catch (e) {
      this.error = e.code === 'EACCES' || e.code === 'EPERM'
        ? 'port_53_requires_admin_or_setcap'
        : e.code === 'EADDRINUSE'
          ? 'port_53_already_in_use'
          : (e.message || 'dns_bind_failed');
      this.running = false;
      return false;
    }
  }

  stop() {
    this.running = false;
    try { this.udpSock?.close(); } catch { /* ignore */ }
    try { this.tcpSrv?.close(); } catch { /* ignore */ }
    this.udpSock = null;
    this.tcpSrv = null;
  }
}
