import dgram from 'node:dgram';
import http from 'node:http';
import https from 'node:https';

function xmlTag(xml, tag) {
  const re = new RegExp(`<(?:[\\w-]+:)?${tag}[^>]*>([^<]*)</(?:[\\w-]+:)?${tag}>`, 'i');
  const m = String(xml || '').match(re);
  return m ? m[1].trim() : null;
}

function httpGetText(urlStr, timeoutMs = 3000) {
  return new Promise((resolve) => {
    const mod = urlStr.startsWith('https://') ? https : http;
    const req = mod.get(urlStr, { timeout: timeoutMs, rejectUnauthorized: false }, (res) => {
      if (res.statusCode >= 400) { res.resume(); return resolve(null); }
      const chunks = [];
      res.on('data', c => chunks.push(c));
      res.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    });
    req.on('timeout', () => { req.destroy(); resolve(null); });
    req.on('error', () => resolve(null));
  });
}

function soapPost(urlStr, serviceType, action, timeoutMs = 3000) {
  const body =
    `<?xml version="1.0"?>` +
    `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">` +
    `<s:Body><u:${action} xmlns:u="${serviceType}"></u:${action}></s:Body></s:Envelope>`;
  return new Promise((resolve) => {
    const u = new URL(urlStr);
    const mod = u.protocol === 'https:' ? https : http;
    const req = mod.request({
      hostname: u.hostname,
      port: u.port || (u.protocol === 'https:' ? 443 : 80),
      path: u.pathname + u.search,
      method: 'POST',
      timeout: timeoutMs,
      rejectUnauthorized: false,
      headers: {
        'Content-Type': 'text/xml; charset="utf-8"',
        'Content-Length': Buffer.byteLength(body),
        SOAPACTION: `"${serviceType}#${action}"`,
      },
    }, (res) => {
      const chunks = [];
      res.on('data', c => chunks.push(c));
      res.on('end', () => resolve(res.statusCode < 400 ? Buffer.concat(chunks).toString('utf8') : null));
    });
    req.on('timeout', () => { req.destroy(); resolve(null); });
    req.on('error', () => resolve(null));
    req.write(body);
    req.end();
  });
}

export function parseUpnpDeviceDescription(xml, baseUrl) {
  if (!xml) return null;
  const friendlyName = xmlTag(xml, 'friendlyName');
  const manufacturer = xmlTag(xml, 'manufacturer');
  const modelName = xmlTag(xml, 'modelName');
  const modelNumber = xmlTag(xml, 'modelNumber');
  const presentationURL = xmlTag(xml, 'presentationURL');
  const urlBase = xmlTag(xml, 'URLBase') || baseUrl;

  const services = [];
  const svcRe = /<service>([\s\S]*?)<\/service>/gi;
  let m;
  while ((m = svcRe.exec(xml)) !== null) {
    const block = m[1];
    const serviceType = xmlTag(block, 'serviceType');
    const controlURL = xmlTag(block, 'controlURL');
    if (serviceType && controlURL) {
      let fullControl = controlURL;
      try { fullControl = new URL(controlURL, urlBase).toString(); } catch { /* ignore */ }
      services.push({ serviceType, controlURL: fullControl });
    }
  }
  return { friendlyName, manufacturer, modelName, modelNumber, presentationURL, services };
}

export class UpnpPoller {
  constructor() {
    this.igds = new Map(); // location -> { info, services, ip }
    this.ssdpDevices = new Map(); // ip -> { name, model, maker }
    this.seenLocations = new Set();
    this.lastDiscoverAt = 0;
    this.lastCounters = null;
    this.lastStats = {
      available: false,
      ip4: null,
      up: null,
      uptime_s: null,
      down_bps: null,
      up_bps: null,
      rx_bytes: null,
      tx_bytes: null,
      max_down_bps: null,
      max_up_bps: null,
      manufacturer: null,
      model: null,
      friendlyName: null,
    };
  }

  getSsdpHints() {
    return this.ssdpDevices;
  }

  async discover(timeoutMs = 1500) {
    this.lastDiscoverAt = Date.now();
    const locations = new Map();
    await new Promise((resolve) => {
      const sock = dgram.createSocket({ type: 'udp4', reuseAddr: true });
      let closed = false;
      const done = () => {
        if (closed) return;
        closed = true;
        try { sock.close(); } catch { /* ignore */ }
        resolve();
      };
      sock.on('error', done);
      sock.on('message', (msg, rinfo) => {
        const text = msg.toString('utf8');
        const loc = (text.match(/^LOCATION:\s*(.+)$/mi) || [])[1]?.trim();
        const st = (text.match(/^(?:ST|NT):\s*(.+)$/mi) || [])[1]?.trim() || '';
        if (loc) {
          const isIgd = /InternetGatewayDevice|WANIPConnection|WANPPPConnection|WANCommonInterfaceConfig/i.test(st + text);
          const prev = locations.get(loc);
          locations.set(loc, { ip: rinfo.address, isIgd: Boolean(prev?.isIgd || isIgd) });
        }
      });
      sock.bind(() => {
        for (const st of [
          'urn:schemas-upnp-org:device:InternetGatewayDevice:1',
          'urn:schemas-upnp-org:device:InternetGatewayDevice:2',
          'upnp:rootdevice',
        ]) {
          const pkt = Buffer.from(
            `M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: "ssdp:discover"\r\nMX: 1\r\nST: ${st}\r\n\r\n`
          );
          try { sock.send(pkt, 1900, '239.255.255.250'); } catch { /* ignore */ }
        }
        setTimeout(done, timeoutMs);
      });
    });

    const entries = [...locations.entries()].slice(0, 20);
    await Promise.all(entries.map(async ([loc, meta]) => {
      if (this.seenLocations.has(loc) && (!meta.isIgd || this.igds.has(loc))) return;
      this.seenLocations.add(loc);
      const xml = await httpGetText(loc, 2000);
      const parsed = parseUpnpDeviceDescription(xml, loc);
      if (!parsed) return;
      if (parsed.friendlyName || parsed.modelName || parsed.manufacturer) {
        this.ssdpDevices.set(meta.ip, {
          name: parsed.friendlyName || parsed.modelName || null,
          model: parsed.modelName || parsed.modelNumber || null,
          maker: parsed.manufacturer || null,
        });
      }
      if (meta.isIgd || parsed.services.some(s => /WAN(?:IP|PPP)Connection|WANCommonInterfaceConfig/i.test(s.serviceType))) {
        this.igds.set(loc, { ...parsed, ip: meta.ip, loc });
      }
    }));
    return [...this.igds.values()];
  }

  async poll(gatewayIp) {
    if (this.igds.size === 0 || Date.now() - this.lastDiscoverAt > 120000) await this.discover(1200);
    // Pick IGD matching gatewayIp if present, else first discovered IGD
    const list = [...this.igds.values()];
    const igd = list.find(x => x.ip === gatewayIp) || list[0];
    if (!igd) return this.lastStats;

    const findSvc = (re) => igd.services.find(s => re.test(s.serviceType));
    const wanConn = findSvc(/WAN(?:IP|PPP)Connection:\d+/i);
    const wanCommon = findSvc(/WANCommonInterfaceConfig:\d+/i);

    const out = {
      ...this.lastStats,
      available: true,
      manufacturer: igd.manufacturer || null,
      model: igd.modelName || igd.modelNumber || igd.friendlyName || null,
      friendlyName: igd.friendlyName || null,
    };

    if (wanConn) {
      const [extXml, stXml] = await Promise.all([
        soapPost(wanConn.controlURL, wanConn.serviceType, 'GetExternalIPAddress'),
        soapPost(wanConn.controlURL, wanConn.serviceType, 'GetStatusInfo'),
      ]);
      const ip4 = xmlTag(extXml, 'NewExternalIPAddress');
      if (ip4) out.ip4 = ip4;
      const connStatus = xmlTag(stXml, 'NewConnectionStatus');
      const uptimeStr = xmlTag(stXml, 'NewUptime');
      if (connStatus) out.up = /connected/i.test(connStatus) && !/disconnected/i.test(connStatus);
      if (uptimeStr && /^\d+$/.test(uptimeStr)) out.uptime_s = Number(uptimeStr);
    }

    if (wanCommon) {
      const [rxXml, txXml, linkXml] = await Promise.all([
        soapPost(wanCommon.controlURL, wanCommon.serviceType, 'GetTotalBytesReceived'),
        soapPost(wanCommon.controlURL, wanCommon.serviceType, 'GetTotalBytesSent'),
        soapPost(wanCommon.controlURL, wanCommon.serviceType, 'GetCommonLinkProperties'),
      ]);
      const rxStr = xmlTag(rxXml, 'NewTotalBytesReceived');
      const txStr = xmlTag(txXml, 'NewTotalBytesSent');
      const maxDown = xmlTag(linkXml, 'NewLayer1DownstreamMaxBitRate');
      const maxUp = xmlTag(linkXml, 'NewLayer1UpstreamMaxBitRate');
      if (maxDown && /^\d+$/.test(maxDown)) out.max_down_bps = Number(maxDown);
      if (maxUp && /^\d+$/.test(maxUp)) out.max_up_bps = Number(maxUp);

      const now = Date.now();
      const rx = rxStr && /^\d+$/.test(rxStr) ? Number(rxStr) : null;
      const tx = txStr && /^\d+$/.test(txStr) ? Number(txStr) : null;
      if (rx !== null) out.rx_bytes = rx;
      if (tx !== null) out.tx_bytes = tx;

      if (this.lastCounters && rx !== null && tx !== null) {
        const dt = (now - this.lastCounters.t) / 1000;
        if (dt > 0.4) {
          const drx = rx >= this.lastCounters.rx ? rx - this.lastCounters.rx : rx;
          const dtx = tx >= this.lastCounters.tx ? tx - this.lastCounters.tx : tx;
          out.down_bps = Math.round((drx * 8) / dt);
          out.up_bps = Math.round((dtx * 8) / dt);
        }
      }
      if (rx !== null && tx !== null) this.lastCounters = { t: now, rx, tx };
    }

    this.lastStats = out;
    return out;
  }
}
