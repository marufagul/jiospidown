import http from 'node:http';
import https from 'node:https';
import { normMac } from '../util.mjs';

export function httpRequest(urlStr, { method = 'GET', headers = {}, body = null, timeoutMs = 2200 } = {}) {
  return new Promise((resolve) => {
    let u;
    try { u = new URL(urlStr); } catch { return resolve(null); }
    const mod = u.protocol === 'https:' ? https : http;
    const reqHeaders = { 'User-Agent': 'JioSpidown-Universal/1.0', ...headers };
    if (body !== null && reqHeaders['Content-Length'] == null) {
      reqHeaders['Content-Length'] = Buffer.byteLength(body);
    }
    const req = mod.request({
      hostname: u.hostname,
      port: u.port || (u.protocol === 'https:' ? 443 : 80),
      path: u.pathname + u.search,
      method,
      timeout: timeoutMs,
      rejectUnauthorized: false,
      headers: reqHeaders,
    }, (res) => {
      const chunks = [];
      let total = 0;
      res.on('data', (c) => {
        total += c.length;
        if (total <= 256 * 1024) chunks.push(c);
      });
      res.on('end', () => resolve({
        status: res.statusCode,
        headers: res.headers,
        body: Buffer.concat(chunks).toString('utf8'),
        url: urlStr,
      }));
    });
    req.on('timeout', () => { req.destroy(); resolve(null); });
    req.on('error', () => resolve(null));
    if (body !== null) req.write(body);
    req.end();
  });
}

export function fingerprintRouter({ html = '', headers = {}, upnp = null, snmp = null, gatewayVendor = null }) {
  const titleMatch = html.match(/<title[^>]*>([\s\S]*?)<\/title>/i);
  const title = titleMatch ? titleMatch[1].replace(/\s+/g, ' ').trim() : '';
  const server = String(headers.server || '');
  const loc = String(headers.location || '');
  const hay = `${title}\n${server}\n${loc}\n${html.slice(0, 6000)}\n${upnp?.manufacturer || ''}\n${upnp?.model || ''}\n${snmp?.sysDescr || ''}\n${gatewayVendor || ''}`.toLowerCase();

  let brand = null;
  let id = 'generic-gateway';
  let adapter = 'none';

  if (/luci|openwrt/.test(hay) && (/cgi-bin\/luci/.test(hay) || /luci-static/.test(hay))) {
    id = 'openwrt-luci'; brand = 'OpenWrt (LuCI Web RPC)'; adapter = 'luci';
  } else if (/gl\.?inet|glinet/.test(hay)) {
    id = 'glinet'; brand = 'GL.iNet'; adapter = /cgi-bin\/luci/.test(hay) ? 'luci' : 'none';
  } else if (/jiocentrum|jiofiber|jiohomegateway|jiorouter|jidu6|reliance jio/.test(hay)) {
    id = 'jio-stock'; brand = 'Reliance Jio'; adapter = 'jio-http';
  } else if (/asus|asuswrt|appget\.cgi|main_login\.asp/.test(hay)) {
    id = 'asus'; brand = 'ASUS'; adapter = 'asus';
  } else if (/tp-link|tplink|archer|deco\s|mercusys/.test(hay)) {
    id = 'tplink'; brand = 'TP-Link';
  } else if (/airtel|g-2425|g-140w|nokia|alcatel-lucent/.test(hay)) {
    id = 'nokia-airtel'; brand = hay.includes('airtel') ? 'Airtel / Nokia' : 'Nokia';
  } else if (/huawei|echolife|optixstar|hg8\d|eg8\d/.test(hay)) {
    id = 'huawei'; brand = 'Huawei';
  } else if (/zte|zxhn|f660|f670|sercomm/.test(hay)) {
    id = 'zte'; brand = hay.includes('sercomm') ? 'Sercomm' : 'ZTE';
  } else if (/mikrotik|routeros|webfig/.test(hay)) {
    id = 'mikrotik'; brand = 'MikroTik'; adapter = 'mikrotik-rest';
  } else if (/ubiquiti|unifi|edgeos|edgerouter/.test(hay)) {
    id = 'ubiquiti'; brand = 'Ubiquiti';
  } else if (/netgear|nighthawk|orbi/.test(hay)) {
    id = 'netgear'; brand = 'NETGEAR';
  } else if (/d-link|dlink|dir-|covr/.test(hay)) {
    id = 'dlink'; brand = 'D-Link';
  } else if (/tenda|mw\d|tx\d|rx\d/.test(hay)) {
    id = 'tenda'; brand = 'Tenda';
  } else if (/fritz!box|avm/.test(hay)) {
    id = 'fritzbox'; brand = 'AVM FRITZ!Box';
  }

  // Extract cleanest human-readable model name
  let model = upnp?.model || null;
  if (!model && snmp?.sysDescr) model = snmp.sysDescr.split(/[\r\n,;]+/)[0].slice(0, 64).trim();
  if (!model && title && !/^login|index|untitled|router|home$/i.test(title)) model = title.slice(0, 64);
  if (!model) model = brand ? `${brand} Router` : 'Stock Router (LAN Auto-Detect)';

  return {
    id,
    brand: brand || upnp?.manufacturer || gatewayVendor || null,
    model,
    title: title || null,
    server: server || null,
    adapter,
  };
}

// Adapter 1: OpenWrt LuCI HTTP/ubus adapter (works without SSH, using web admin password)
export async function pollLuciAdapter(baseUrl, creds) {
  if (!creds?.username || !creds?.password) return null;
  const ubusUrl = `${baseUrl}/ubus`;
  const callUbus = async (session, obj, method, params = {}) => {
    const res = await httpRequest(ubusUrl, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'call', params: [session, obj, method, params] }),
      timeoutMs: 2500,
    });
    if (!res || res.status !== 200) return null;
    try {
      const j = JSON.parse(res.body);
      return Array.isArray(j.result) && j.result[0] === 0 ? j.result[1] : null;
    } catch { return null; }
  };

  const login = await callUbus('00000000000000000000000000000000', 'session', 'login', {
    username: creds.username,
    password: creds.password,
  });
  const sid = login?.ubus_rpc_session;
  if (!sid) return { authOk: false };

  const [board, info, ifaces, hints] = await Promise.all([
    callUbus(sid, 'system', 'board'),
    callUbus(sid, 'system', 'info'),
    callUbus(sid, 'network.interface', 'dump'),
    callUbus(sid, 'luci-rpc', 'getHostHints'),
  ]);

  const clients = [];
  if (hints && typeof hints === 'object') {
    for (const [m, v] of Object.entries(hints)) {
      const mac = normMac(m);
      if (mac) {
        clients.push({
          mac,
          ip4: (v.ipaddrs && v.ipaddrs[0]) || null,
          host: v.name || null,
        });
      }
    }
  }

  let wanIp = null;
  let wanUp = null;
  for (const i of ifaces?.interface || []) {
    if (i.interface === 'wan' || i.interface === 'wan6') {
      if (i.up !== undefined) wanUp = Boolean(i.up);
      const a4 = i['ipv4-address']?.[0]?.address;
      if (a4) wanIp = a4;
    }
  }

  return {
    authOk: true,
    model: board?.model || null,
    firmware: board?.release?.description || null,
    uptime_s: info?.uptime || null,
    mem_total_bytes: info?.memory?.total || null,
    mem_avail_bytes: info?.memory?.free != null && info?.memory?.buffered != null
      ? info.memory.free + info.memory.buffered + (info.memory.cached || 0)
      : info?.memory?.available || info?.memory?.free || null,
    load1: Array.isArray(info?.load) ? Math.round((info.load[0] / 65536) * 100) / 100 : null,
    wanIp,
    wanUp,
    clients,
  };
}

// Adapter 2: MikroTik RouterOS REST API (works with web/REST login, no SSH)
export async function pollMikrotikRest(baseUrl, creds) {
  if (!creds?.username) return null;
  const auth = Buffer.from(`${creds.username}:${creds.password || ''}`).toString('base64');
  const headers = { Authorization: `Basic ${auth}` };
  const [resRes, arpRes] = await Promise.all([
    httpRequest(`${baseUrl}/rest/system/resource`, { headers, timeoutMs: 2000 }),
    httpRequest(`${baseUrl}/rest/ip/arp`, { headers, timeoutMs: 2000 }),
  ]);
  if (!resRes) return null;
  if (resRes.status === 401) return { authOk: false };
  if (resRes.status !== 200) return null;
  try {
    const sys = JSON.parse(resRes.body);
    const arp = arpRes?.status === 200 ? JSON.parse(arpRes.body) : [];
    const clients = [];
    for (const row of Array.isArray(arp) ? arp : []) {
      const mac = normMac(row['mac-address']);
      if (mac && row.address) clients.push({ mac, ip4: row.address });
    }
    return {
      authOk: true,
      model: sys['board-name'] || null,
      firmware: sys.version ? `RouterOS ${sys.version}` : null,
      cpu_pct: typeof sys['cpu-load'] === 'number' ? sys['cpu-load'] : Number(sys['cpu-load']) || null,
      mem_total_bytes: Number(sys['total-memory']) || null,
      mem_avail_bytes: Number(sys['free-memory']) || null,
      clients,
    };
  } catch {
    return null;
  }
}

// Adapter 3: Stock Jio web status read-only probe (common CGI/JSON endpoints on unrooted Jio gateways)
export async function pollJioStockHttp(baseUrl) {
  for (const path of ['/platform.cgi', '/api/v1/system', '/scgi-bin/platform.cgi']) {
    const r = await httpRequest(`${baseUrl}${path}`, { timeoutMs: 1500 });
    if (r && r.status === 200 && /jio|router|firmware/i.test(r.body)) {
      const modelM = r.body.match(/"(?:model|product_name|board)"\s*:\s*"([^"]+)"/i);
      const fwM = r.body.match(/"(?:firmware|sw_version|version)"\s*:\s*"([^"]+)"/i);
      if (modelM || fwM) return { authOk: true, model: modelM?.[1] || null, firmware: fwM?.[1] || null, clients: [] };
    }
  }
  return null;
}

export function parseAsusAppGet(body) {
  let j;
  try { j = typeof body === 'string' ? JSON.parse(body) : body; } catch { return null; }
  if (!j || typeof j !== 'object') return null;

  const cpu = j.cpu_usage || j.cpuUsage || null;
  const cpuPct = cpu && typeof cpu.cpu_total === 'number' ? Number(cpu.cpu_total) : null;
  const mem = j.memory_usage || j.memoryUsage || null;
  const memTotalKb = mem && Number(mem.mem_total);
  const memUsedKb = mem && Number(mem.mem_used);
  const memFreeKb = mem && Number(mem.mem_free);
  const memTotalBytes = Number.isFinite(memTotalKb) ? memTotalKb * 1024 : null;
  const memAvailBytes = Number.isFinite(memFreeKb)
    ? memFreeKb * 1024
    : (Number.isFinite(memTotalKb) && Number.isFinite(memUsedKb) ? Math.max(0, memTotalKb - memUsedKb) * 1024 : null);

  const clients = [];
  const cl = j.get_clientlist || j.clientlist || {};
  for (const [key, v] of Object.entries(cl)) {
    const mac = normMac(v?.mac || key);
    if (!mac || !v || typeof v !== 'object') continue;
    if (v.isOnline === '0' || v.isOnline === 0) continue;
    clients.push({
      mac,
      ip4: v.ip || null,
      host: v.nickName || v.name || null,
    });
  }

  return {
    authOk: true,
    model: j.productid || null,
    firmware: j.firmver ? `${j.firmver}${j.buildno ? '.' + j.buildno : ''}` : null,
    uptime_s: Number(j.uptime) || null,
    cpu_pct: cpuPct,
    mem_total_bytes: memTotalBytes,
    mem_avail_bytes: memAvailBytes,
    wanIp: j.wan_ipaddr || j.wan0_ipaddr || null,
    wanUp: j.wan_state_t != null ? Number(j.wan_state_t) === 2 : null,
    clients,
  };
}

// Adapter 4: ASUS / Asuswrt-Merlin HTTP adapter (login.cgi + appGet.cgi without SSH)
export async function pollAsusAdapter(baseUrl, creds) {
  if (!creds?.username || !creds?.password) return null;
  const loginAuth = Buffer.from(`${creds.username}:${creds.password}`).toString('base64');
  const form = `login_authorization=${encodeURIComponent(loginAuth)}&group_id=&action_mode=&action_script=&action_wait=5&current_page=Main_Login.asp&next_page=index.asp`;
  const loginRes = await httpRequest(`${baseUrl}/login.cgi`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded', Referer: `${baseUrl}/Main_Login.asp` },
    body: form,
    timeoutMs: 2500,
  });
  if (!loginRes) return null;
  const cookies = []
    .concat(loginRes.headers['set-cookie'] || [])
    .map(c => String(c).split(';')[0])
    .filter(Boolean);
  const asusToken = cookies.find(c => /^asus_token=/i.test(c));
  if (!asusToken) return { authOk: false };

  const hook = 'cpu_usage(appobj);memory_usage(appobj);get_clientlist();nvram_get(productid);nvram_get(firmver);nvram_get(buildno);nvram_get(wan0_ipaddr);nvram_get(wan_state_t)';
  const res = await httpRequest(`${baseUrl}/appGet.cgi?hook=${encodeURIComponent(hook)}`, {
    headers: { Cookie: asusToken, Referer: `${baseUrl}/index.asp` },
    timeoutMs: 2500,
  });
  if (!res || res.status !== 200) return null;
  return parseAsusAppGet(res.body);
}
