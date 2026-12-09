import dgram from 'node:dgram';
import { intToIp, normMac } from '../util.mjs';

// Minimal ASN.1 BER SNMP v1/v2c encoder & decoder (GET + GETNEXT) with zero npm dependencies.

function encodeLen(n) {
  if (n < 128) return Buffer.from([n]);
  const bytes = [];
  let v = n;
  while (v > 0) { bytes.unshift(v & 0xff); v >>= 8; }
  return Buffer.from([0x80 | bytes.length, ...bytes]);
}

function tlv(tag, valBuf) {
  return Buffer.concat([Buffer.from([tag]), encodeLen(valBuf.length), valBuf]);
}

function encodeInt(v) {
  let n = Number(v) | 0;
  const bytes = [];
  do {
    bytes.unshift(n & 0xff);
    n >>= 8;
  } while (bytes[0] & 0x80 ? n !== -1 && n !== 0 : n !== 0);
  if ((v >= 0) && (bytes[0] & 0x80)) bytes.unshift(0);
  return tlv(0x02, Buffer.from(bytes));
}

export function encodeOid(oidStr) {
  const parts = oidStr.replace(/^\./, '').split('.').map(Number);
  const out = [parts[0] * 40 + parts[1]];
  for (let i = 2; i < parts.length; i++) {
    let v = parts[i] >>> 0;
    if (v === 0) { out.push(0); continue; }
    const tmp = [];
    while (v > 0) { tmp.unshift((v & 0x7f) | (tmp.length ? 0x80 : 0)); v >>>= 7; }
    out.push(...tmp);
  }
  return tlv(0x06, Buffer.from(out));
}

export function encodeSnmpPacket(community, pduTag, reqId, oids) {
  const varbinds = tlv(0x30, Buffer.concat(oids.map(o => tlv(0x30, Buffer.concat([encodeOid(o), Buffer.from([0x05, 0x00])])))));
  const pdu = tlv(pduTag, Buffer.concat([encodeInt(reqId), encodeInt(0), encodeInt(0), varbinds]));
  const msg = Buffer.concat([encodeInt(1), tlv(0x04, Buffer.from(community, 'utf8')), pdu]); // v2c = 1
  return tlv(0x30, msg);
}

function readLen(buf, off) {
  const b = buf[off];
  if (b < 0x80) return { len: b, next: off + 1 };
  const n = b & 0x7f;
  let len = 0;
  for (let i = 0; i < n; i++) len = (len * 256) + buf[off + 1 + i];
  return { len, next: off + 1 + n };
}

function readTlv(buf, off) {
  if (off >= buf.length) return null;
  const tag = buf[off];
  const { len, next } = readLen(buf, off + 1);
  return { tag, start: next, end: next + len, val: buf.subarray(next, next + len), next: next + len };
}

function decodeOid(buf) {
  if (!buf.length) return '';
  const parts = [Math.floor(buf[0] / 40), buf[0] % 40];
  let acc = 0;
  for (let i = 1; i < buf.length; i++) {
    const b = buf[i];
    acc = (acc * 128) + (b & 0x7f);
    if ((b & 0x80) === 0) { parts.push(acc); acc = 0; }
  }
  return parts.join('.');
}

function decodeValue(t) {
  if (!t) return null;
  if (t.tag === 0x05 || t.tag === 0x80 || t.tag === 0x81 || t.tag === 0x82) return null;
  if (t.tag === 0x02 || t.tag === 0x41 || t.tag === 0x42 || t.tag === 0x43) {
    let v = 0;
    for (const b of t.val) v = (v * 256) + b;
    return v;
  }
  if (t.tag === 0x46) { // Counter64
    let v = 0n;
    for (const b of t.val) v = (v << 8n) + BigInt(b);
    return Number(v);
  }
  if (t.tag === 0x40 && t.val.length === 4) { // IpAddress
    return `${t.val[0]}.${t.val[1]}.${t.val[2]}.${t.val[3]}`;
  }
  if (t.tag === 0x04) return t.val;
  if (t.tag === 0x06) return decodeOid(t.val);
  return t.val;
}

export function decodeSnmpResponse(buf) {
  const outer = readTlv(buf, 0);
  if (!outer || outer.tag !== 0x30) return null;
  const ver = readTlv(outer.val, 0);
  const comm = readTlv(outer.val, ver.next);
  const pdu = readTlv(outer.val, comm.next);
  if (!pdu) return null;
  const reqId = readTlv(pdu.val, 0);
  const errStatus = readTlv(pdu.val, reqId.next);
  const errIdx = readTlv(pdu.val, errStatus.next);
  const vbList = readTlv(pdu.val, errIdx.next);
  if (!vbList || !vbList.val) return null;
  const items = [];
  let off = 0;
  while (off < vbList.val.length) {
    const seq = readTlv(vbList.val, off);
    if (!seq) break;
    const oid = readTlv(seq.val, 0);
    if (!oid) break;
    const val = readTlv(seq.val, oid.next);
    items.push({ oid: decodeOid(oid.val), value: decodeValue(val), rawTag: val?.tag });
    off = seq.next;
  }
  return { reqId: decodeValue(reqId), errStatus: decodeValue(errStatus), items };
}

function snmpExchange(host, pkt, timeoutMs = 1200) {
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
    sock.on('message', (msg) => finish(decodeSnmpResponse(msg)));
    const timer = setTimeout(() => finish(null), timeoutMs);
    sock.send(pkt, 161, host, (err) => {
      if (err) { clearTimeout(timer); finish(null); }
    });
  });
}

let reqSeq = 100;
async function snmpGet(host, community, oids, timeoutMs = 1200) {
  const pkt = encodeSnmpPacket(community, 0xa0, ++reqSeq, oids);
  return snmpExchange(host, pkt, timeoutMs);
}

async function snmpWalk(host, community, baseOid, maxRows = 64) {
  const rows = [];
  let cur = baseOid;
  for (let i = 0; i < maxRows; i++) {
    const res = await snmpExchange(host, encodeSnmpPacket(community, 0xa1, ++reqSeq, [cur]), 1000);
    if (!res || res.errStatus || !res.items?.length) break;
    const item = res.items[0];
    if (!item.oid.startsWith(`${baseOid}.`) || item.value === null) break;
    rows.push(item);
    cur = item.oid;
  }
  return rows;
}

export class SnmpPoller {
  constructor() {
    this.supported = null; // null = untested, true/false
    this.community = 'public';
    this.lastWanCounters = null;
  }

  async poll(gatewayIp, community = 'public') {
    if (!gatewayIp) return { available: false };
    this.community = community || 'public';
    const sysRes = await snmpGet(gatewayIp, this.community, [
      '1.3.6.1.2.1.1.1.0', // sysDescr
      '1.3.6.1.2.1.1.3.0', // sysUpTime (centiseconds)
      '1.3.6.1.2.1.1.5.0', // sysName
    ], 900);

    if (!sysRes || !sysRes.items?.some(x => x.value !== null)) {
      if (this.supported === null) this.supported = false;
      return { available: false };
    }
    this.supported = true;

    const strVal = (idx) => Buffer.isBuffer(sysRes.items[idx]?.value) ? sysRes.items[idx].value.toString('utf8').replace(/\0/g, '').trim() : null;
    const sysDescr = strVal(0);
    const sysUpTime = typeof sysRes.items[1]?.value === 'number' ? Math.floor(sysRes.items[1].value / 100) : null;
    const sysName = strVal(2);

    // Poll interfaces & ARP table cleanly
    const [ifDescrRows, ifSpeedRows, ifInRows, ifOutRows, arpRows] = await Promise.all([
      snmpWalk(gatewayIp, this.community, '1.3.6.1.2.1.2.2.1.2', 24),
      snmpWalk(gatewayIp, this.community, '1.3.6.1.2.1.2.2.1.5', 24),
      snmpWalk(gatewayIp, this.community, '1.3.6.1.2.1.2.2.1.10', 24),
      snmpWalk(gatewayIp, this.community, '1.3.6.1.2.1.2.2.1.16', 24),
      snmpWalk(gatewayIp, this.community, '1.3.6.1.2.1.4.22.1.2', 128),
    ]);

    const ifaces = new Map();
    const put = (rows, key, asStr = false) => {
      for (const r of rows) {
        const idx = r.oid.split('.').pop();
        const cur = ifaces.get(idx) || { index: idx };
        cur[key] = asStr && Buffer.isBuffer(r.value) ? r.value.toString('utf8').replace(/\0/g, '').trim() : r.value;
        ifaces.set(idx, cur);
      }
    };
    put(ifDescrRows, 'name', true);
    put(ifSpeedRows, 'speed');
    put(ifInRows, 'rx_bytes');
    put(ifOutRows, 'tx_bytes');

    // Pick WAN interface: look for wan/eth0/ppp0/ether1 with non-zero traffic
    const list = [...ifaces.values()].filter(x => x.name && !/^lo$/i.test(x.name));
    const wanIf = list.find(x => /^(wan|ppp|ether1|vlan1015)/i.test(x.name)) || list.sort((a, b) => ((b.rx_bytes || 0) + (b.tx_bytes || 0)) - ((a.rx_bytes || 0) + (a.tx_bytes || 0)))[0];

    let down_bps = null;
    let up_bps = null;
    if (wanIf && typeof wanIf.rx_bytes === 'number' && typeof wanIf.tx_bytes === 'number') {
      const now = Date.now();
      if (this.lastWanCounters) {
        const dt = (now - this.lastWanCounters.t) / 1000;
        if (dt > 0.4) {
          const drx = wanIf.rx_bytes >= this.lastWanCounters.rx ? wanIf.rx_bytes - this.lastWanCounters.rx : 0;
          const dtx = wanIf.tx_bytes >= this.lastWanCounters.tx ? wanIf.tx_bytes - this.lastWanCounters.tx : 0;
          down_bps = Math.round((drx * 8) / dt);
          up_bps = Math.round((dtx * 8) / dt);
        }
      }
      this.lastWanCounters = { t: now, rx: wanIf.rx_bytes, tx: wanIf.tx_bytes };
    }

    const arpDevices = [];
    for (const r of arpRows) {
      if (!Buffer.isBuffer(r.value) || r.value.length !== 6) continue;
      const mac = Array.from(r.value, b => b.toString(16).padStart(2, '0')).join(':');
      const parts = r.oid.split('.');
      const ip4 = parts.slice(-4).join('.');
      if (normMac(mac) && ip4) arpDevices.push({ mac, ip4 });
    }

    return {
      available: true,
      sysDescr,
      sysUpTime,
      sysName,
      wanIf: wanIf ? { name: wanIf.name, down_bps, up_bps, rx_bytes: wanIf.rx_bytes, tx_bytes: wanIf.tx_bytes } : null,
      arpDevices,
    };
  }
}
