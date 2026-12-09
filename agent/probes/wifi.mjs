import os from 'node:os';
import { execCmd, normMac, nowSec } from '../util.mjs';

export function channelToBandFreq(ch) {
  const n = Number(ch);
  if (!Number.isFinite(n) || n <= 0) return { band: '5', freq: 5180 };
  if (n >= 1 && n <= 14) {
    const freq = n === 14 ? 2484 : 2407 + n * 5;
    return { band: '2.4', freq };
  }
  return { band: '5', freq: 5000 + n * 5 };
}

export function parseWindowsWlanInterfaces(text) {
  const ssid = (text.match(/^\s*SSID\s*:\s*(.+)$/mi) || [])[1]?.trim() || null;
  const bssid = normMac((text.match(/^\s*(?:AP )?BSSID\s*:\s*(.+)$/mi) || [])[1]);
  const ch = Number((text.match(/^\s*Channel\s*:\s*(\d+)/mi) || [])[1]) || null;
  const bandRaw = (text.match(/^\s*Band\s*:\s*(.+)$/mi) || [])[1] || '';
  const radioType = (text.match(/^\s*Radio type\s*:\s*(.+)$/mi) || [])[1] || '';
  const rxMbps = Number((text.match(/^\s*Receive rate \(Mbps\)\s*:\s*([\d.]+)/mi) || [])[1]) || null;
  const txMbps = Number((text.match(/^\s*Transmit rate \(Mbps\)\s*:\s*([\d.]+)/mi) || [])[1]) || null;
  const sigPct = Number((text.match(/^\s*Signal\s*:\s*(\d+)%/mi) || [])[1]);
  // Windows reports percentage (0-100%); convert cleanly to approx dBm: (pct/2) - 100
  const sigDbm = Number.isFinite(sigPct) ? Math.round((sigPct / 2) - 100) : null;
  const band = /2\.4/i.test(bandRaw) || (ch && ch <= 14) ? '2.4' : /6/i.test(bandRaw) ? '6' : '5';
  let std = null;
  if (/802\.11be/i.test(radioType) || /Wi-?Fi 7/i.test(radioType)) std = 'be';
  else if (/802\.11ax/i.test(radioType) || /Wi-?Fi 6/i.test(radioType)) std = 'ax';
  else if (/802\.11ac/i.test(radioType)) std = 'ac';
  else if (/802\.11n/i.test(radioType)) std = 'n';
  if (!ssid && !bssid) return null;
  return {
    ssid: ssid === '' ? null : ssid,
    bssid,
    channel: ch,
    band,
    freq_mhz: ch ? channelToBandFreq(ch).freq : null,
    sig: sigDbm,
    link_mbps: txMbps || rxMbps,
    rx_mbps: rxMbps,
    standard: std,
  };
}

export function parseWindowsWlanNetworks(text) {
  const nets = [];
  let curSsid = '';
  let curStd = null;
  let curBss = null;
  const flush = () => {
    if (curBss && curBss.bssid && curBss.ch) nets.push(curBss);
    curBss = null;
  };
  for (const rawLine of String(text || '').split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line) continue;
    let m = line.match(/^SSID\s+\d+\s*:\s*(.*)$/i);
    if (m) {
      flush();
      curSsid = m[1].trim();
      curStd = null;
      continue;
    }
    if (/^Radio type\s*:/i.test(line)) {
      if (/be|7/i.test(line)) curStd = 7;
      else if (/ax|6/i.test(line)) curStd = 6;
      else if (/ac/i.test(line)) curStd = 5;
      else if (/802\.11n/i.test(line)) curStd = 4;
      if (curBss && curStd) curBss.gen = curStd;
      continue;
    }
    m = line.match(/^BSSID\s+\d+\s*:\s*([0-9a-fA-F:]+)$/i);
    if (m) {
      flush();
      curBss = { bssid: normMac(m[1]), ssid: curSsid || undefined, ch: 0, width_mhz: 20, gen: curStd || undefined };
      continue;
    }
    if (!curBss) continue;
    m = line.match(/^Signal\s*:\s*(\d+)%/i);
    if (m) curBss.signal_dbm = Math.min(0, Math.round((Number(m[1]) / 2) - 100));
    m = line.match(/^Channel\s*:\s*(\d+)/i);
    if (m) {
      curBss.ch = Number(m[1]);
      curBss.width_mhz = curBss.ch > 14 ? (curStd >= 6 ? 80 : 40) : 20;
    }
  }
  flush();
  return nets;
}

export function parseIwScan(text) {
  const nets = [];
  let cur = null;
  const flush = () => {
    if (cur && cur.bssid && cur.ch) nets.push(cur);
    cur = null;
  };
  for (const raw of String(text || '').split(/\r?\n/)) {
    const bss = raw.match(/^BSS\s+([0-9a-fA-F:]{17})\b/);
    if (bss) {
      flush();
      cur = { bssid: normMac(bss[1]), ch: 0, width_mhz: 20 };
      continue;
    }
    if (!cur) continue;
    const line = raw.trim();
    let m = line.match(/^freq:\s*(\d+)/);
    if (m) {
      const f = Number(m[1]);
      cur.ch = f >= 5000 ? Math.round((f - 5000) / 5) : (f === 2484 ? 14 : Math.round((f - 2407) / 5));
      cur.width_mhz = cur.ch > 14 ? 40 : 20;
      continue;
    }
    m = line.match(/^signal:\s*(-\d+(?:\.\d+)?)\s*dBm/i);
    if (m) { cur.signal_dbm = Math.min(0, Math.round(Number(m[1]))); continue; }
    m = line.match(/^SSID:\s*(.+)$/);
    if (m) { cur.ssid = m[1].trim(); continue; }
    if (/^\*\s*channel width:\s*80\s*MHz/i.test(line)) cur.width_mhz = 80;
    else if (/^\*\s*channel width:\s*160\s*MHz/i.test(line)) cur.width_mhz = 160;
    else if (/^EHT capabilities:/i.test(line)) cur.gen = 7;
    else if (/^HE capabilities:/i.test(line)) cur.gen = Math.max(cur.gen || 0, 6);
    else if (/^VHT capabilities:/i.test(line)) cur.gen = Math.max(cur.gen || 0, 5);
    else if (/^HT capabilities:/i.test(line)) cur.gen = Math.max(cur.gen || 0, 4);
  }
  flush();
  return nets;
}

export function parseAirportScan(text) {
  const nets = [];
  for (const raw of String(text || '').split(/\r?\n/)) {
    const m = raw.match(/^\s*(.+?)\s+([0-9a-fA-F:]{17})\s+(-\d+)\s+(\d+)(?:,\S+)?\s+/);
    if (!m) continue;
    const ssid = m[1].trim();
    const bssid = normMac(m[2]);
    const sig = Number(m[3]);
    const ch = Number(m[4]);
    if (!bssid || !ch) continue;
    nets.push({
      bssid,
      ...(ssid ? { ssid } : {}),
      ch,
      width_mhz: ch > 14 ? 80 : 20,
      signal_dbm: Math.min(0, sig),
    });
  }
  return nets;
}

export async function probeHostWifi() {
  const plat = os.platform();
  let sta = null;
  let nets = [];

  if (plat === 'win32') {
    const [ifRes, netRes] = await Promise.all([
      execCmd('netsh', ['wlan', 'show', 'interfaces']),
      execCmd('netsh', ['wlan', 'show', 'networks', 'mode=bssid']),
    ]);
    sta = parseWindowsWlanInterfaces(ifRes.stdout);
    nets = parseWindowsWlanNetworks(netRes.stdout);
  } else if (plat === 'linux') {
    const iwList = await execCmd('iw', ['dev']);
    const wlanIf = (iwList.stdout.match(/Interface\s+(\S+)/) || [])[1];
    if (wlanIf) {
      const link = await execCmd('iw', ['dev', wlanIf, 'link']);
      const ssid = (link.stdout.match(/SSID:\s*(.+)/) || [])[1]?.trim() || null;
      const bssid = normMac((link.stdout.match(/Connected to\s+([0-9a-f:]+)/i) || [])[1]);
      const freq = Number((link.stdout.match(/freq:\s*(\d+)/) || [])[1]) || null;
      const sig = Number((link.stdout.match(/signal:\s*(-\d+)/) || [])[1]) || null;
      const tx = Number((link.stdout.match(/tx bitrate:\s*([\d.]+)/) || [])[1]) || null;
      if (ssid || bssid) {
        const ch = freq ? (freq >= 5000 ? Math.round((freq - 5000) / 5) : Math.round((freq - 2407) / 5)) : null;
        sta = { ssid, bssid, channel: ch, band: freq && freq > 4000 ? '5' : '2.4', freq_mhz: freq, sig, link_mbps: tx ? Math.round(tx) : null, standard: null };
      }
      // `scan dump` reads cached kernel scan results without root; fall back to active scan if permitted
      let scanRes = await execCmd('iw', ['dev', wlanIf, 'scan', 'dump'], 3000);
      nets = parseIwScan(scanRes.stdout);
      if (nets.length === 0) {
        scanRes = await execCmd('iw', ['dev', wlanIf, 'scan'], 5000);
        nets = parseIwScan(scanRes.stdout);
      }
    }
  } else if (plat === 'darwin') {
    const airport = '/System/Library/PrivateFrameworks/Apple80211.framework/Versions/Current/Resources/airport';
    const [r, scanRes] = await Promise.all([execCmd(airport, ['-I']), execCmd(airport, ['-s'], 5000)]);
    if (r.ok && r.stdout) {
      const ssid = (r.stdout.match(/^\s*SSID:\s*(.+)$/m) || [])[1]?.trim() || null;
      const bssid = normMac((r.stdout.match(/^\s*BSSID:\s*(.+)$/m) || [])[1]);
      const sig = Number((r.stdout.match(/^\s*agrCtlRSSI:\s*(-\d+)/m) || [])[1]) || null;
      const ch = Number((r.stdout.match(/^\s*channel:\s*(\d+)/m) || [])[1]) || null;
      const tx = Number((r.stdout.match(/^\s*lastTxRate:\s*([\d.]+)/m) || [])[1]) || null;
      if (ssid || bssid) {
        sta = { ssid, bssid, channel: ch, band: ch && ch > 14 ? '5' : '2.4', freq_mhz: ch ? channelToBandFreq(ch).freq : null, sig, link_mbps: tx, standard: null };
      }
    }
    nets = parseAirportScan(scanRes.stdout);
  }

  return { sta, nets, scanned_at: nowSec() };
}
