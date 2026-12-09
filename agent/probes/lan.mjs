import dgram from 'node:dgram';
import dns from 'node:dns';
import net from 'node:net';
import os from 'node:os';
import { execCmd, guessDeviceProfile, intToIp, ipToInt, isPrivateIp, normMac, nowSec, vendorFromMac } from '../util.mjs';

export function parseArpTable(text) {
  const out = [];
  for (const line of String(text || '').split(/\r?\n/)) {
    // Windows: "  192.168.1.1           aa-bb-cc-dd-ee-ff     dynamic"
    let m = line.match(/^\s*(\d+\.\d+\.\d+\.\d+)\s+([0-9a-fA-F:-]{14,17})\s+(dynamic|static|dynamique|statique)/i);
    if (m) {
      const mac = normMac(m[2]);
      if (mac && isPrivateIp(m[1])) out.push({ ip4: m[1], mac });
      continue;
    }
    // Linux `ip neigh`: "192.168.1.1 dev eth0 lladdr aa:bb:cc:dd:ee:ff REACHABLE"
    m = line.match(/^(\d+\.\d+\.\d+\.\d+)\s+.*?\blladdr\s+([0-9a-fA-F:]{17})\s+(\S+)/);
    if (m && !/FAILED|INCOMPLETE/i.test(m[3])) {
      const mac = normMac(m[2]);
      if (mac && isPrivateIp(m[1])) out.push({ ip4: m[1], mac });
      continue;
    }
    // macOS / BSD `arp -an`: "? (192.168.1.1) at aa:bb:cc:dd:ee:ff on en0 ..."
    m = line.match(/\((\d+\.\d+\.\d+\.\d+)\)\s+at\s+([0-9a-fA-F:]{11,17})\b/);
    if (m) {
      const mac = normMac(m[2]);
      if (mac && isPrivateIp(m[1])) out.push({ ip4: m[1], mac });
    }
  }
  return out;
}

// Parse DNS/mDNS label name starting at offset
function readDnsName(buf, offset) {
  const parts = [];
  let off = offset;
  let jumped = false;
  let end = offset;
  let guard = 0;
  while (off < buf.length && guard++ < 64) {
    const len = buf[off];
    if (len === 0) {
      if (!jumped) end = off + 1;
      break;
    }
    if ((len & 0xc0) === 0xc0) {
      if (off + 1 >= buf.length) break;
      if (!jumped) end = off + 2;
      off = ((len & 0x3f) << 8) | buf[off + 1];
      jumped = true;
      continue;
    }
    off++;
    if (off + len > buf.length) break;
    parts.push(buf.subarray(off, off + len).toString('utf8'));
    off += len;
    if (!jumped) end = off;
  }
  return { name: parts.join('.'), next: end };
}

function parseDnsRRs(buf) {
  if (buf.length < 12) return [];
  const qd = buf.readUInt16BE(4);
  const an = buf.readUInt16BE(6);
  const ns = buf.readUInt16BE(8);
  const ar = buf.readUInt16BE(10);
  let off = 12;
  for (let i = 0; i < qd && off < buf.length; i++) {
    off = readDnsName(buf, off).next + 4;
  }
  const records = [];
  const total = an + ns + ar;
  for (let i = 0; i < total && off + 10 <= buf.length; i++) {
    const n = readDnsName(buf, off);
    off = n.next;
    if (off + 10 > buf.length) break;
    const type = buf.readUInt16BE(off);
    const rdlen = buf.readUInt16BE(off + 8);
    off += 10;
    const rdata = buf.subarray(off, off + rdlen);
    off += rdlen;
    records.push({ name: n.name, type, rdata, fullBuf: buf, rdataOffset: off - rdlen });
  }
  return records;
}

function encodeDnsQuery(names, qtype = 12) {
  const hdr = Buffer.alloc(12);
  hdr.writeUInt16BE(0, 0);
  hdr.writeUInt16BE(0, 2);
  hdr.writeUInt16BE(names.length, 4);
  const qs = [];
  for (const name of names) {
    for (const lbl of name.split('.')) {
      const b = Buffer.from(lbl, 'utf8');
      qs.push(Buffer.from([b.length]), b);
    }
    const tail = Buffer.alloc(5);
    tail[0] = 0;
    tail.writeUInt16BE(qtype, 1);
    tail.writeUInt16BE(1, 3);
    qs.push(tail);
  }
  return Buffer.concat([hdr, ...qs]);
}

// NBNS (UDP 137) node status request
async function queryNetbiosName(ip, timeoutMs = 450) {
  const pkt = Buffer.from([
    0xab, 0xcd, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x20, 0x43, 0x4b, ...Array(30).fill(0x41), 0x00,
    0x00, 0x21, 0x00, 0x01,
  ]);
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
    sock.on('message', (msg) => {
      try {
        if (msg.length < 57) return finish(null);
        const count = msg[56];
        let off = 57;
        for (let i = 0; i < count && off + 18 <= msg.length; i++) {
          const name = msg.subarray(off, off + 15).toString('ascii').trim();
          const type = msg[off + 15];
          const flags = msg.readUInt16BE(off + 16);
          if (type === 0x00 && !(flags & 0x8000) && name) return finish(name);
          off += 18;
        }
      } catch { /* ignore */ }
      finish(null);
    });
    setTimeout(() => finish(null), timeoutMs);
    sock.send(pkt, 137, ip, (err) => { if (err) finish(null); });
  });
}

export class LanScanner {
  constructor() {
    this.mdnsSock = null;
    this.mdnsInfo = new Map(); // ip -> { name, model, maker, services: Set }
    this.ssdpInfo = new Map(); // ip -> { friendlyName, modelName, st }
    this.hostCache = new Map(); // ip -> hostname
    this.lastSweep = 0;
  }

  startListeners() {
    if (!this.mdnsSock) {
      try {
        const sock = dgram.createSocket({ type: 'udp4', reuseAddr: true });
        sock.on('error', () => {});
        sock.on('message', (buf, rinfo) => this.handleMdnsPacket(buf, rinfo.address));
        sock.bind(5353, () => {
          try { sock.addMembership('224.0.0.251'); } catch { /* ignore */ }
          this.sendMdnsDiscovery();
        });
        this.mdnsSock = sock;
      } catch { /* fallback passive */ }
    }
  }

  stop() {
    if (this.mdnsSock) {
      try { this.mdnsSock.close(); } catch { /* ignore */ }
      this.mdnsSock = null;
    }
  }

  sendMdnsDiscovery() {
    const services = [
      '_services._dns-sd._udp.local',
      '_airplay._tcp.local',
      '_googlecast._tcp.local',
      '_hap._tcp.local',
      '_smb._tcp.local',
      '_ipp._tcp.local',
      '_ssh._tcp.local',
      '_esphomelib._tcp.local',
      '_matter._tcp.local',
      '_spotify-connect._tcp.local',
    ];
    const pkt = encodeDnsQuery(services, 12);
    if (this.mdnsSock) {
      try { this.mdnsSock.send(pkt, 5353, '224.0.0.251'); } catch { /* ignore */ }
    }
  }

  handleMdnsPacket(buf, srcIp) {
    try {
      const rrs = parseDnsRRs(buf);
      const entry = this.mdnsInfo.get(srcIp) || { name: null, model: null, maker: null, services: new Set() };
      for (const rr of rrs) {
        if (rr.type === 12) { // PTR
          const svc = rr.name.split('.').find(x => x.startsWith('_'))?.slice(1);
          if (svc && svc !== 'services' && svc !== 'dns-sd') entry.services.add(svc);
          const target = readDnsName(rr.fullBuf, rr.rdataOffset).name;
          const instance = target.split('._')[0];
          if (instance && !instance.startsWith('_')) entry.name = entry.name || instance;
        } else if (rr.type === 16) { // TXT
          let o = 0;
          while (o < rr.rdata.length) {
            const l = rr.rdata[o];
            o++;
            if (o + l > rr.rdata.length) break;
            const kv = rr.rdata.subarray(o, o + l).toString('utf8');
            o += l;
            const eq = kv.indexOf('=');
            if (eq > 0) {
              const k = kv.slice(0, eq).toLowerCase();
              const v = kv.slice(eq + 1).trim();
              if ((k === 'md' || k === 'model') && v) entry.model = v;
              if ((k === 'fn' || k === 'am') && v) entry.name = entry.name || v;
              if ((k === 'mf' || k === 'manufacturer') && v) entry.maker = v;
            }
          }
        } else if (rr.type === 1 && rr.name.endsWith('.local')) {
          const hn = rr.name.replace(/\.local\.?$/i, '');
          if (hn && !this.hostCache.has(srcIp)) this.hostCache.set(srcIp, hn);
        }
      }
      if (entry.name || entry.model || entry.maker || entry.services.size) {
        this.mdnsInfo.set(srcIp, entry);
      }
    } catch { /* ignore malformed mdns */ }
  }

  async sweepSubnet(cidr4) {
    if (!cidr4) return;
    const now = Date.now();
    if (now - this.lastSweep < 45000) return;
    this.lastSweep = now;
    this.sendMdnsDiscovery();

    const [baseIp, bitsStr] = cidr4.split('/');
    const base = ipToInt(baseIp);
    const bits = Number(bitsStr || 24);
    if (base === null || bits < 20) return; // avoid scanning massive > /20
    const count = Math.min(254, (1 << (32 - bits)) - 2);
    const sock = dgram.createSocket('udp4');
    // Touch every host IP with a tiny UDP probe on port 9 so the OS resolves ARP quickly
    const batch = [];
    for (let i = 1; i <= count; i++) {
      const ip = intToIp((base + i) >>> 0);
      batch.push(new Promise((res) => {
        sock.send(Buffer.alloc(1), 9, ip, () => res());
      }));
    }
    await Promise.all(batch);
    try { sock.close(); } catch { /* ignore */ }
  }

  async resolveNames(ips) {
    await Promise.all(ips.slice(0, 40).map(async (ip) => {
      if (this.hostCache.has(ip)) return;
      try {
        const names = await dns.promises.reverse(ip);
        if (names && names[0]) {
          this.hostCache.set(ip, names[0].replace(/\.$/, ''));
          return;
        }
      } catch { /* ignore */ }
      const nb = await queryNetbiosName(ip, 250);
      if (nb) this.hostCache.set(ip, nb);
    }));
  }

  async scan({ primaryIface, gatewayIp, extraArp = [], adapterClients = [], ssdpHints = null }) {
    this.startListeners();
    await this.sweepSubnet(primaryIface.cidr4);

    const plat = os.platform();
    let arpText = '';
    if (plat === 'win32') arpText = (await execCmd('arp', ['-a'])).stdout;
    else if (plat === 'linux') {
      const n = await execCmd('ip', ['-4', 'neigh', 'show']);
      arpText = n.ok && n.stdout ? n.stdout : (await execCmd('arp', ['-an'])).stdout;
    } else {
      arpText = (await execCmd('arp', ['-an'])).stdout;
    }

    const byMac = new Map();
    const add = (rec) => {
      const mac = normMac(rec.mac);
      if (!mac) return;
      const cur = byMac.get(mac) || { mac, ip4: null, ip6: [], host: null, link: { type: 'unknown' }, signal: null };
      if (rec.ip4 && isPrivateIp(rec.ip4)) cur.ip4 = rec.ip4;
      if (rec.host) cur.host = rec.host;
      if (rec.link && rec.link.type !== 'unknown') cur.link = rec.link;
      if (typeof rec.signal === 'number') {
        cur.link = { ...(cur.link || { type: 'wifi' }), type: 'wifi', signal_dbm: rec.signal };
      }
      byMac.set(mac, cur);
    };

    for (const r of parseArpTable(arpText)) add(r);
    for (const r of extraArp) add(r);
    for (const r of adapterClients) add(r);

    // Ensure self host is present
    if (primaryIface.mac && primaryIface.ip4) {
      add({ mac: primaryIface.mac, ip4: primaryIface.ip4, host: os.hostname() });
    }

    await this.resolveNames([...byMac.values()].map(d => d.ip4).filter(Boolean));

    const ts = nowSec();
    const out = [];
    for (const dev of byMac.values()) {
      const isSelf = primaryIface.mac && dev.mac === primaryIface.mac;
      const isGateway = gatewayIp && dev.ip4 === gatewayIp;
      const ssdp = dev.ip4 && ssdpHints?.get ? ssdpHints.get(dev.ip4) : null;
      const host = dev.host || (dev.ip4 ? this.hostCache.get(dev.ip4) : null) || ssdp?.name || null;
      const mdRaw = dev.ip4 ? this.mdnsInfo.get(dev.ip4) : null;
      const mdns = mdRaw || ssdp ? {
        name: mdRaw?.name || ssdp?.name || null,
        model: mdRaw?.model || ssdp?.model || null,
        maker: mdRaw?.maker || ssdp?.maker || null,
        services: mdRaw ? [...mdRaw.services] : (ssdp ? ['_upnp._tcp'] : []),
      } : null;
      const vendor = vendorFromMac(dev.mac);
      const prof = guessDeviceProfile({ mac: dev.mac, hostname: host, mdns, vendor, isSelf, isGateway });
      out.push({
        mac: dev.mac,
        ip4: dev.ip4,
        ip6: dev.ip6 || [],
        host,
        mdns,
        vendor,
        os: prof.os,
        detectedKind: prof.kind,
        isSelf: Boolean(isSelf),
        isGateway: Boolean(isGateway),
        link: dev.link,
        first_seen: ts,
      });
    }
    return out;
  }
}
