import dgram from 'node:dgram';
import dns from 'node:dns';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { cidrFromIp, execCmd, intToIp, ipToInt, isPrivateIp, normMac } from './util.mjs';

export function pickPrimaryInterface() {
  const ifaces = os.networkInterfaces();
  const candidates = [];
  for (const [name, addrs] of Object.entries(ifaces)) {
    for (const a of addrs || []) {
      if (a.internal || a.family !== 'IPv4' || !isPrivateIp(a.address)) continue;
      let score = 10;
      const l = name.toLowerCase();
      if (/^(wlan|wi-fi|wifi|en0|wlp)/.test(l)) score += 30;
      else if (/^(eth|en|enp)/.test(l)) score += 20;
      if (/vethernet|vmware|virtualbox|vbox|hyper-v|wsl|docker|veth|br-|virbr|tailscale|wg|tun|tap|loopback/.test(l)) score -= 40;
      candidates.push({
        name,
        ip4: a.address,
        netmask: a.netmask,
        cidr4: cidrFromIp(a.address, a.netmask),
        mac: normMac(a.mac),
        score,
      });
    }
  }
  candidates.sort((a, b) => b.score - a.score);
  return candidates[0] || { name: 'lan', ip4: null, netmask: '255.255.255.0', cidr4: null, mac: null };
}

export async function detectGateway() {
  const plat = os.platform();
  if (plat === 'win32') {
    const r = await execCmd('route', ['print', '0.0.0.0']);
    for (const line of r.stdout.split(/\r?\n/)) {
      const m = line.match(/^\s*0\.0\.0\.0\s+0\.0\.0\.0\s+(\d+\.\d+\.\d+\.\d+)\s+(\d+\.\d+\.\d+\.\d+)\s+(\d+)/);
      if (m) return { gateway: m[1], ifaceIp: m[2] };
    }
    const ipcfg = await execCmd('ipconfig', ['/all']);
    const gwMatch = ipcfg.stdout.match(/Default Gateway[^\r\n]*:\s*(\d+\.\d+\.\d+\.\d+)/);
    if (gwMatch) return { gateway: gwMatch[1], ifaceIp: null };
  } else if (plat === 'linux') {
    const r = await execCmd('ip', ['-4', 'route', 'show', 'default']);
    const m = r.stdout.match(/default via (\d+\.\d+\.\d+\.\d+)(?: dev (\S+))?/);
    if (m) return { gateway: m[1], ifname: m[2] || null };
  } else if (plat === 'darwin') {
    const r = await execCmd('route', ['-n', 'get', 'default']);
    const gw = r.stdout.match(/gateway:\s*(\d+\.\d+\.\d+\.\d+)/);
    const dev = r.stdout.match(/interface:\s*(\S+)/);
    if (gw) return { gateway: gw[1], ifname: dev?.[1] || null };
  }
  // Fallback from primary interface (.1 on its /24)
  const p = pickPrimaryInterface();
  if (p.ip4) {
    const parts = p.ip4.split('.');
    parts[3] = '1';
    return { gateway: parts.join('.'), ifaceIp: p.ip4 };
  }
  return { gateway: '192.168.1.1', ifaceIp: null };
}

export async function pingHost(host) {
  if (!host) return null;
  const plat = os.platform();
  if (plat === 'win32') {
    const r = await execCmd('ping', ['-n', '1', '-w', '1000', host], 2500);
    const m = r.stdout.match(/time[=<]([\d.]+)\s*ms/i);
    return m ? Number(m[1]) : null;
  }
  const args = plat === 'darwin' ? ['-c', '1', '-W', '1000', host] : ['-c', '1', '-W', '1', host];
  const r = await execCmd('ping', args, 2500);
  const m = r.stdout.match(/time=([\d.]+)\s*ms/);
  return m ? Number(m[1]) : null;
}

export async function tcpPing(host, port = 443, timeoutMs = 1500) {
  const t0 = performance.now();
  return new Promise((resolve) => {
    const sock = net.createConnection({ host, port });
    let done = false;
    const finish = (val) => {
      if (done) return;
      done = true;
      sock.destroy();
      resolve(val);
    };
    sock.setTimeout(timeoutMs);
    sock.on('connect', () => finish(Math.round((performance.now() - t0) * 10) / 10));
    sock.on('timeout', () => finish(null));
    sock.on('error', () => finish(null));
  });
}

let prevCpu = null;
let prevCores = null;
function readLinuxMeminfo() {
  if (os.platform() !== 'linux') return null;
  try {
    const txt = fs.readFileSync('/proc/meminfo', 'utf8');
    const g = (k) => {
      const m = txt.match(new RegExp(`^${k}:\\s*(\\d+)`, 'm'));
      return m ? Number(m[1]) * 1024 : 0;
    };
    const total = g('MemTotal');
    if (!total) return null;
    const free = g('MemFree');
    const avail = g('MemAvailable') || free;
    const shmem = g('Shmem');
    const cached = Math.max(0, g('Cached') - shmem);
    const buffers = g('Buffers');
    const anon = g('AnonPages');
    const slabRecl = g('SReclaimable');
    const slabUnrecl = g('SUnreclaim');
    const slab = g('Slab') || (slabRecl + slabUnrecl);
    const kernel = g('KernelStack') + g('PageTables');
    const swapTotal = g('SwapTotal');
    const swapFree = g('SwapFree');
    return {
      total_bytes: total,
      avail_bytes: avail,
      used_bytes: Math.max(0, total - avail),
      free_bytes: free,
      anon_bytes: anon,
      page_cache_bytes: cached,
      buffers_bytes: buffers,
      tmpfs_shmem_bytes: shmem,
      slab_bytes: slab,
      slab_recl_bytes: slabRecl,
      slab_unrecl_bytes: slabUnrecl,
      kernel_bytes: kernel,
      dirty_bytes: g('Dirty'),
      writeback_bytes: g('Writeback'),
      swap_total_bytes: swapTotal,
      swap_used_bytes: Math.max(0, swapTotal - swapFree),
    };
  } catch {
    return null;
  }
}

function readLinuxThermals() {
  if (os.platform() !== 'linux') return { max_c: null, sensors: [], cooling: [], fans: [] };
  const sensors = [];
  let maxC = null;
  try {
    for (const name of fs.readdirSync('/sys/class/thermal').sort()) {
      if (!/^thermal_zone\d+$/.test(name)) continue;
      const base = path.join('/sys/class/thermal', name);
      const raw = Number(fs.readFileSync(path.join(base, 'temp'), 'utf8').trim());
      if (!Number.isFinite(raw) || raw <= -40000 || raw >= 150000) continue;
      const tempC = Math.round(raw / 100) / 10;
      let rawType = name;
      try { rawType = fs.readFileSync(path.join(base, 'type'), 'utf8').trim() || name; } catch { /* ignore */ }
      sensors.push({ id: name, name: rawType, raw_type: rawType, temp_c: tempC });
      if (maxC === null || tempC > maxC) maxC = tempC;
    }
  } catch { /* ignore */ }
  return { max_c: maxC, sensors, cooling: [], fans: [] };
}

export async function sendWolPacket(mac, hostIface) {
  const m = normMac(mac);
  if (!m) return { ok: false, error: 'mac' };
  const bytes = Buffer.from(m.split(':').map(h => parseInt(h, 16)));
  const pkt = Buffer.alloc(102);
  pkt.fill(0xff, 0, 6);
  for (let i = 0; i < 16; i++) bytes.copy(pkt, 6 + i * 6);

  const targets = new Set(['255.255.255.255']);
  if (hostIface?.cidr4) {
    const [ip, pfxStr] = String(hostIface.cidr4).split('/');
    const n = ipToInt(ip);
    const pfx = Number(pfxStr);
    if (n !== null && pfx >= 8 && pfx <= 30) {
      const hostMask = (0xffffffff >>> pfx) >>> 0;
      targets.add(intToIp((n | hostMask) >>> 0));
    }
  }

  const sock = dgram.createSocket('udp4');
  await new Promise((resolve) => sock.bind(0, () => {
    try { sock.setBroadcast(true); } catch { /* ignore */ }
    resolve();
  }));
  const sent = [];
  for (const dst of targets) {
    for (const port of [9, 7]) {
      await new Promise((resolve) => sock.send(pkt, port, dst, (err) => {
        if (!err && port === 9) sent.push(dst);
        resolve();
      }));
    }
  }
  try { sock.close(); } catch { /* ignore */ }
  return { ok: true, mac: m, targets: sent.length ? sent : [...targets], packets: targets.size * 2 };
}

export function sampleHostResources(dataDir) {
  const cpus = os.cpus();
  let idle = 0;
  let total = 0;
  let userSum = 0;
  let sysSum = 0;
  let irqSum = 0;
  const corePct = [];
  const nextCores = [];
  for (let idx = 0; idx < cpus.length; idx++) {
    const t = cpus[idx].times;
    const cIdle = t.idle;
    const cUser = t.user + t.nice;
    const cSys = t.sys;
    const cIrq = t.irq || 0;
    const cTot = cUser + cSys + cIrq + cIdle;
    idle += cIdle;
    userSum += cUser;
    sysSum += cSys;
    irqSum += cIrq;
    total += cTot;
    nextCores.push({ idle: cIdle, total: cTot });
    if (prevCores && prevCores[idx] && cTot > prevCores[idx].total) {
      const dt = cTot - prevCores[idx].total;
      const di = cIdle - prevCores[idx].idle;
      corePct.push(Math.max(0, Math.min(100, Math.round((1 - di / dt) * 1000) / 10)));
    }
  }
  prevCores = nextCores;

  let cpuPct = null;
  let userPct = null;
  let sysPct = null;
  let irqPct = null;
  if (prevCpu && total > prevCpu.total) {
    const dt = total - prevCpu.total;
    const di = idle - prevCpu.idle;
    cpuPct = Math.max(0, Math.min(100, Math.round((1 - di / dt) * 1000) / 10));
    userPct = Math.max(0, Math.min(100, Math.round(((userSum - prevCpu.user) / dt) * 1000) / 10));
    sysPct = Math.max(0, Math.min(100, Math.round(((sysSum - prevCpu.sys) / dt) * 1000) / 10));
    irqPct = Math.max(0, Math.min(100, Math.round(((irqSum - prevCpu.irq) / dt) * 1000) / 10));
  }
  prevCpu = { idle, total, user: userSum, sys: sysSum, irq: irqSum };

  let disk = null;
  try {
    if (fs.statfsSync) {
      const st = fs.statfsSync(dataDir);
      const tot = st.blocks * st.bsize;
      const free = st.bavail * st.bsize;
      if (tot > 0) disk = { total_bytes: tot, free_bytes: free, used_bytes: Math.max(0, tot - free) };
    }
  } catch { /* ignore */ }

  const linuxMem = readLinuxMeminfo();
  const memTotal = linuxMem?.total_bytes || os.totalmem();
  const memAvail = linuxMem?.avail_bytes || os.freemem();
  const loads = os.loadavg ? os.loadavg() : [0, 0, 0];
  const l1 = loads[0];
  const speedMhz = cpus[0]?.speed || null;

  return {
    cpu_pct: cpuPct,
    user_pct: userPct,
    sys_pct: sysPct,
    irq_pct: irqPct,
    core_pct: corePct.length ? corePct : cpus.map(() => cpuPct || 0),
    cores: cpus.length || 1,
    cpu_mhz: speedMhz,
    load1: Number.isFinite(l1) && l1 > 0 ? Math.round(l1 * 100) / 100 : 0,
    load5: Number.isFinite(loads[1]) ? Math.round(loads[1] * 100) / 100 : 0,
    load15: Number.isFinite(loads[2]) ? Math.round(loads[2] * 100) / 100 : 0,
    mem_total_bytes: memTotal,
    mem_avail_bytes: memAvail,
    mem_detail: linuxMem,
    thermal: readLinuxThermals(),
    uptime_s: Math.floor(os.uptime()),
    hostname: os.hostname(),
    arch: `${os.platform()}/${os.arch()}`,
    kernel: os.release(),
    rss_bytes: process.memoryUsage().rss,
    disk,
    systemDns: dns.getServers ? dns.getServers() : [],
  };
}
