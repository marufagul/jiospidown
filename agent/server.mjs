import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { pingHost, sendWolPacket } from './probe-host.mjs';
import { buildChannelsDocument, buildInsightsDocument, buildRtDocument } from './state.mjs';
import { nowSec } from './util.mjs';

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.ico': 'image/x-icon',
};

function readBody(req, maxBytes = 64 * 1024) {
  return new Promise((resolve) => {
    const chunks = [];
    let tot = 0;
    req.on('data', (c) => {
      tot += c.length;
      if (tot <= maxBytes) chunks.push(c);
    });
    req.on('end', () => {
      const txt = Buffer.concat(chunks).toString('utf8');
      if (!txt) return resolve({});
      try { resolve(JSON.parse(txt)); } catch { resolve({}); }
    });
    req.on('error', () => resolve({}));
  });
}

function sendJson(res, status, obj, headers = {}) {
  const b = Buffer.from(JSON.stringify(obj), 'utf8');
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': b.length,
    'Cache-Control': 'no-store',
    ...headers,
  });
  res.end(b);
}

export function startWebServer({ port, wwwDir, store, runtime }) {
  const hashes = new Map();
  if (fs.existsSync(wwwDir)) {
    for (const f of fs.readdirSync(wwwDir)) {
      if (f.endsWith('.js') || f.endsWith('.css')) {
        const h = crypto.createHash('md5').update(fs.readFileSync(path.join(wwwDir, f))).digest('hex').slice(0, 8);
        hashes.set(f, h);
      }
    }
  }

  const indexRaw = fs.existsSync(path.join(wwwDir, 'index.html'))
    ? fs.readFileSync(path.join(wwwDir, 'index.html'), 'utf8')
    : '<h1>JioSpidown UI missing</h1>';

  let indexStamped = indexRaw;
  for (const [f, h] of hashes.entries()) {
    const esc = f.replace(/\./g, '\\.');
    indexStamped = indexStamped
      .replace(new RegExp(`src="${esc}"`, 'g'), `src="${f}?v=${h}"`)
      .replace(new RegExp(`href="${esc}"`, 'g'), `href="${f}?v=${h}"`);
  }

  const isAuthorized = (req) => {
    if (store.data.settings.authMode !== 'password') return true;
    const ck = String(req.headers.cookie || '');
    return ck.includes(`jiospidown_key=${store.sessionKey}`);
  };

  const srv = http.createServer(async (req, res) => {
    const u = new URL(req.url, `http://${req.headers.host || '127.0.0.1'}`);
    const p = u.pathname;

    if (p.startsWith('/api/setup/')) {
      return sendJson(res, 200, { state: 'complete', setup: 'complete', need_token: false });
    }

    if (p === '/api/remote/status') {
      return sendJson(res, 200, {
        managed: false,
        tailscale: { installed: false, running: false },
        cloudflare: { installed: false, running: false },
        auth_mode: store.data.settings.authMode === 'password' ? 'key' : 'router',
      });
    }
    if (p.startsWith('/api/remote/')) return sendJson(res, 200, { ok: true });

    if (p === '/lt/hello' || p === '/lt/days') return sendJson(res, 404, { error: 'no cloud history configured' });

    if (p === '/api/x') {
      const op = u.searchParams.get('op') || 'state';
      const method = req.method || 'GET';

      if (op === 'login' && method === 'POST') {
        const body = await readBody(req);
        if (!store.verifyPassword(body.password || body.key, body.username)) {
          await new Promise(r => setTimeout(r, 800));
          return sendJson(res, 401, { error: 'key' });
        }
        return sendJson(res, 200, { ok: true }, {
          'Set-Cookie': `jiospidown_key=${store.sessionKey}; Path=/; Max-Age=31536000; HttpOnly; SameSite=Strict`,
        });
      }
      if (op === 'logout' && method === 'POST') {
        return sendJson(res, 200, { ok: true }, {
          'Set-Cookie': 'jiospidown_key=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict',
        });
      }

      if (!isAuthorized(req)) return sendJson(res, 401, { error: 'key' });

      if (op === 'state') {
        const st = runtime.getState();
        const remoteIp = req.socket?.remoteAddress?.replace(/^::ffff:/, '') || st.you?.ip || null;
        return sendJson(res, 200, {
          ...st,
          you: { ip: remoteIp, mac: remoteIp === st.you?.ip ? st.you?.mac : null },
        });
      }
      if (op === 'rt') {
        if (runtime.getRt) return sendJson(res, 200, runtime.getRt());
        return sendJson(res, 200, buildRtDocument({ store, hostIface: runtime.hostIface, routerInfo: { model: 'Companion' } }));
      }
      if (op === 'zapret_status' || op === 'speedtest_status' || op === 'tools_status') {
        return sendJson(res, 200, { unsupported: true, reason: 'requires_router_root' });
      }
      if (op === 'vpn_status') {
        const ifs = os.networkInterfaces();
        const tunnels = Object.entries(ifs)
          .filter(([name]) => /^(wg|tun|tap|tailscale|utun|ppp)/i.test(name))
          .map(([name, addrs]) => {
            const v4 = (addrs || []).find(a => a.family === 'IPv4' && !a.internal);
            const v6 = (addrs || []).find(a => a.family === 'IPv6' && !a.internal && !a.address.startsWith('fe80'));
            return {
              id: name,
              name,
              kind: /tailscale/i.test(name) ? 'tailscale' : 'wireguard',
              role: 'client',
              ifname: name,
              up: true,
              enabled: true,
              endpoint: v4 ? v4.address : (v6 ? v6.address : null),
              dns_ip: null,
              has_v6: Boolean(v6),
              mtu: /tailscale/i.test(name) ? 1280 : 1420,
              last_handshake: 0,
              rx_bytes: 0,
              tx_bytes: 0,
              peers_count: 0,
              kill_switch: false,
              ipv6_leak_shield: true,
              dns_via_vpn: false,
              devices: [],
            };
          });
        return sendJson(res, 200, {
          v: 1,
          companion: true,
          tunnels,
          split: { groups: [], enabled_groups: [], custom_bypass: [], custom_vpn: [], tunnel_id: null },
          audit: {
            fw4_offload: false,
            pbr_active: false,
            pbr_supported: false,
            boot_guard: false,
            conflicts: [],
            counters: {},
            active_tunnels: tunnels.length,
            pinned_devices: 0,
          },
        });
      }
      if (op === 'update_status') {
        return sendJson(res, 200, {
          v: 1,
          companion: true,
          current: 'companion',
          latest: null,
          available: false,
          status: 'ok',
          kind: 'companion',
          notes: [],
          command: 'git pull',
          security: { sha256_strict: true, usign_pinned: false, dual_rollback_buffer: false, verify_before_exec: true },
          install: { can: false, why: 'companion', job: null },
        });
      }
      if (op === 'mesh_status') {
        const st = runtime.getState();
        const gw = st.router || {};
        return sendJson(res, 200, {
          v: 1,
          companion: true,
          nodes: [{
            id: 'self',
            name: gw.model || 'Main Router',
            model: gw.soc || 'Gateway',
            ip4: gw.lan_ip || runtime.gatewayIp || null,
            self: true,
            state: 'ok',
            clients: (st.devices || []).length,
            weak_clients: 0,
            radios: [],
            roam: { ft_r: false, rrm_k: false, bss_v: false, steering: 'off' },
          }],
          relayed_count: 0,
          mesh_peers: [],
          mesh_mpath: [],
          lldp: [],
          roaming_audit: { matrix: [], issues: [] },
          channel_advice: [],
          moves_today: [],
          ping_pong: [],
          candidates: [],
        });
      }
      if (op === 'shield_status') return sendJson(res, 200, { v: 1, companion: true, reset_epoch: 1 });
      if (op === 'ddns_status') return sendJson(res, 200, { v: 1, companion: true, providers: [], nat4: { status: 'unknown' }, entries: [] });
      if (op === 'uplinks_status') return sendJson(res, 200, { v: 1, companion: true, labels: {}, ont_scan_enabled: false, usb_modems: [], usb_pins: {}, usb_power_warnings: [], drops: [] });
      if (op === 'ins') return sendJson(res, 200, buildInsightsDocument({ store, dnsSrv: runtime.dnsSrv, wanGeo: runtime.wanGeo }));
      if (op === 'wifi') {
        return sendJson(res, 200, {
          rooms: store.data.rooms,
          ip: runtime.hostIface?.ip4 || null,
          mac: runtime.hostIface?.mac || null,
          sta: runtime.wifiEnv?.sta ? {
            sig: runtime.wifiEnv.sta.sig,
            band: runtime.wifiEnv.sta.band,
            ssid: runtime.wifiEnv.sta.ssid,
            link: runtime.wifiEnv.sta.link_mbps,
          } : null,
        });
      }
      if (op === 'channels') return sendJson(res, 200, buildChannelsDocument(runtime.wifiEnv));
      if (op === 'doctor') {
        return sendJson(res, 200, {
          v: 1,
          router: runtime.getState().router,
          checks: runtime.getDoctorChecks(),
        });
      }
      if (op === 'remote') {
        return sendJson(res, 200, {
          managed: false,
          tailscale: { installed: false, running: false },
          cloudflare: { installed: false, running: false },
        });
      }
      if (op === 'sync' || op === 'history_hello') return sendJson(res, 404, { error: 'cloud sync not configured' });
      if (op === 'day') {
        const d = u.searchParams.get('date') || '';
        const day = store.data.days[d];
        return day ? sendJson(res, 200, { day: d, ...day }) : sendJson(res, 404, { error: 'no data for that day' });
      }

      if (method !== 'POST') return sendJson(res, 405, { error: 'POST required' });
      const body = await readBody(req);

      if (op === 'rename') {
        const mac = String(body.mac || '').toLowerCase();
        if (!mac) return sendJson(res, 400, { error: 'mac required' });
        if (body.name) store.data.names[mac] = String(body.name).slice(0, 40);
        else delete store.data.names[mac];
        if (body.kind) store.data.kinds[mac] = String(body.kind).slice(0, 24);
        store.dirty = true;
        store.save(true);
        return sendJson(res, 200, { ok: true, name: store.data.names[mac] || '' });
      }
      if (op === 'wifi_save') {
        const room = String(body.room || '').trim().slice(0, 32);
        if (!room) return sendJson(res, 400, { error: 'room required' });
        let rec = store.data.rooms.find(x => x.n === room);
        if (!rec) { rec = { n: room, r: {} }; store.data.rooms.push(rec); }
        if (!body.only && body.sig != null) {
          const band = String(body.band || runtime.wifiEnv?.sta?.band || '5');
          const rt = await pingHost(runtime.gatewayIp);
          rec.r[band] = {
            sig: Math.round(Number(body.sig)),
            link: body.link != null ? Number(body.link) : null,
            rt: rt ?? (body.rt != null ? Number(body.rt) : null),
            dev: runtime.hostIface?.mac || null,
            t: nowSec(),
          };
        }
        store.save(true);
        return sendJson(res, 200, { rooms: store.data.rooms });
      }
      if (op === 'wifi_rename') {
        const from = String(body.room || '');
        const to = String(body.name || '').trim().slice(0, 32);
        const rec = store.data.rooms.find(x => x.n === from);
        if (rec && to) rec.n = to;
        store.save(true);
        return sendJson(res, 200, { rooms: store.data.rooms });
      }
      if (op === 'wifi_del') {
        store.data.rooms = store.data.rooms.filter(x => x.n !== body.room);
        store.save(true);
        return sendJson(res, 200, { rooms: store.data.rooms });
      }
      if (op === 'chan_scan') {
        await runtime.refreshWifi();
        return sendJson(res, 200, buildChannelsDocument(runtime.wifiEnv));
      }
      if (op === 'features') {
        if (body.per_device_domains !== undefined) {
          store.data.settings.per_device_domains = Boolean(body.per_device_domains);
          store.save(true);
        }
        return sendJson(res, 200, { ok: true, features: { per_device_domains: store.data.settings.per_device_domains } });
      }
      if (op === 'adblock') {
        if (!runtime.dnsSrv?.running) return sendJson(res, 400, { error: 'dns_not_enabled' });
        runtime.dnsSrv.adblockOn = Boolean(body.on);
        store.data.settings.adblockOn = runtime.dnsSrv.adblockOn;
        if (runtime.dnsSrv.adblockOn && runtime.dnsSrv.blockSet.size === 0) {
          runtime.dnsSrv.updateBlocklist().catch(() => {});
        }
        store.save(true);
        return sendJson(res, 200, { ok: true, on: runtime.dnsSrv.adblockOn });
      }
      if (op === 'adblock_update') {
        if (!runtime.dnsSrv?.running) return sendJson(res, 400, { error: 'dns_not_enabled' });
        const ok = await runtime.dnsSrv.updateBlocklist();
        return ok ? sendJson(res, 200, { ok: true }) : sendJson(res, 502, { error: 'download_failed' });
      }
      if (op === 'adblock_allow') {
        if (!runtime.dnsSrv?.running) return sendJson(res, 400, { error: 'dns_not_enabled' });
        const dom = String(body.domain || '').toLowerCase().trim();
        if (dom) {
          if (body.allow === false) runtime.dnsSrv.allowSet.delete(dom);
          else runtime.dnsSrv.allowSet.add(dom);
          store.data.settings.allowDomains = [...runtime.dnsSrv.allowSet];
          store.save(true);
        }
        return sendJson(res, 200, { ok: true });
      }
      if (op === 'dot_preset') {
        const preset = String(body.preset || 'cloudflare');
        if (runtime.dnsSrv) runtime.dnsSrv.dotPreset = preset;
        store.data.settings.dotPreset = preset;
        store.save(true);
        return sendJson(res, 200, { ok: true, preset, provider: preset });
      }
      if (op === 'auth_set') {
        if (body.mode === 'router') {
          store.data.settings.authMode = 'open';
          store.save(true);
          return sendJson(res, 200, { ok: true });
        }
        if (body.password && store.setPassword(body.username, body.password)) {
          return sendJson(res, 200, { ok: true });
        }
        return sendJson(res, 400, { error: 'invalid_password' });
      }
      if (op === 'wake') {
        const resWol = await sendWolPacket(body.mac, runtime.hostIface);
        return resWol.ok ? sendJson(res, 200, resWol) : sendJson(res, 400, { error: resWol.error || 'mac' });
      }
      if (['block', 'unblock', 'kick', 'capture', 'zapret_set', 'zapret_find', 'speedtest_start',
           'parental_save', 'parental_del', 'portspeed_set', 'mtu_probe', 'leds_set', 'share_ctl', 'dlna_rescan', 'wan_dad_set',
           'vpn_toggle', 'vpn_policy', 'vpn_import_wg', 'vpn_import_awg', 'vpn_import_ovpn', 'vpn_del', 'vpn_split_set', 'vpn_probe', 'vpn_leak_test',
           'update_check', 'update_install', 'mesh_add', 'mesh_del', 'mesh_probe',
           'shield_set', 'sweep_v6_routes', 'pppoe_padt', 'keeplist_sync', 'reset_epoch_bump',
           'ddns_save', 'ddns_del', 'ddns_sync', 'uplink_label', 'ont_scan_set', 'ont_probe', 'usb_pin_mac'].includes(op)) {
        return sendJson(res, 400, { error: 'requires_router_root' });
      }
      return sendJson(res, 400, { error: 'op' });
    }

    // Serve static files from router/www/
    const cleanRel = p === '/' ? 'index.html' : p.replace(/^\/+/, '');
    const resolved = path.resolve(wwwDir, cleanRel);
    if (resolved.startsWith(path.resolve(wwwDir)) && fs.existsSync(resolved) && fs.statSync(resolved).isFile()) {
      if (cleanRel === 'index.html') {
        res.writeHead(200, { 'Content-Type': MIME['.html'], 'Cache-Control': 'no-store' });
        return res.end(indexStamped);
      }
      const ext = path.extname(resolved);
      res.writeHead(200, {
        'Content-Type': MIME[ext] || 'application/octet-stream',
        'Cache-Control': u.searchParams.has('v') ? 'public, max-age=86400' : 'no-store',
      });
      return fs.createReadStream(resolved).pipe(res);
    }

    // SPA page routes (/devices, /insights, /map, /wifi, /channels, etc.)
    if (!path.extname(cleanRel)) {
      res.writeHead(200, { 'Content-Type': MIME['.html'], 'Cache-Control': 'no-store' });
      return res.end(indexStamped);
    }
    res.writeHead(404);
    res.end('Not found');
  });

  return new Promise((resolve, reject) => {
    srv.on('error', reject);
    srv.listen(port, '0.0.0.0', () => resolve(srv));
  });
}
