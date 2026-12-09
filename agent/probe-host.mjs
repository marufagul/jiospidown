import dns from 'node:dns';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import { cidrFromIp, execCmd, isPrivateIp, normMac } from './util.mjs';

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
export function sampleHostResources(dataDir) {
  const cpus = os.cpus();
  let idle = 0;
  let total = 0;
  for (const c of cpus) {
    idle += c.times.idle;
    total += c.times.user + c.times.nice + c.times.sys + c.times.irq + c.times.idle;
  }
  let cpuPct = null;
  if (prevCpu && total > prevCpu.total) {
    const dt = total - prevCpu.total;
    const di = idle - prevCpu.idle;
    cpuPct = Math.max(0, Math.min(100, Math.round((1 - di / dt) * 1000) / 10));
  }
  prevCpu = { idle, total };

  let disk = null;
  try {
    if (fs.statfsSync) {
      const st = fs.statfsSync(dataDir);
      const tot = st.blocks * st.bsize;
      const free = st.bavail * st.bsize;
      if (tot > 0) disk = { total_bytes: tot, free_bytes: free, used_bytes: Math.max(0, tot - free) };
    }
  } catch { /* ignore */ }

  const memTotal = os.totalmem();
  const memAvail = os.freemem();
  const l1 = os.loadavg ? os.loadavg()[0] : 0;

  return {
    cpu_pct: cpuPct,
    load1: Number.isFinite(l1) && l1 > 0 ? Math.round(l1 * 100) / 100 : null,
    mem_total_bytes: memTotal,
    mem_avail_bytes: memAvail,
    uptime_s: Math.floor(os.uptime()),
    hostname: os.hostname(),
    arch: `${os.platform()}/${os.arch()}`,
    kernel: os.release(),
    rss_bytes: process.memoryUsage().rss,
    disk,
    systemDns: dns.getServers ? dns.getServers() : [],
  };
}
