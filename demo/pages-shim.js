/* Static-site demo fetch shim (used ONLY inside demo/site/ for GitHub Pages preview).
   Intercepts calls to api/* and /lt/* so the production router UI renders interactive
   JioRouter AX6000 sample data without requiring a live router or backend Worker. */
(() => {
  const realFetch = window.fetch.bind(window);
  let DB = null;
  let DATA_ERR = null;
  const ready = realFetch('demo-data.json', { cache: 'no-store' })
    .then(r => { if (!r.ok) throw new Error('demo-data HTTP ' + r.status); return r.json(); })
    .then(j => {
      const now = Math.floor(Date.now() / 1000);
      const offset = now - (j.generated_at || now);
      shiftTimestamps(j.state, offset);
      if (j.rt && j.rt.hist && Array.isArray(j.rt.hist.ts)) {
        j.rt.ts = (j.rt.ts || now) + offset;
        j.rt.hist.ts = j.rt.hist.ts.map(x => x + offset);
        if (j.rt.windows) {
          for (const w of Object.values(j.rt.windows)) {
            if (w && Array.isArray(w.ts)) w.ts = w.ts.map(x => x + offset);
          }
        }
        if (Array.isArray(j.rt.peaks)) {
          for (const pk of j.rt.peaks) if (typeof pk.ts === 'number') pk.ts += offset;
        }
      }
      DB = j;
      return j;
    })
    .catch(err => { DATA_ERR = err; });

  function shiftTimestamps(st, offset) {
    if (!st || !offset) return;
    st.t = (st.t || 0) + offset;
    if (st.wan && st.wan.since) st.wan.since += offset;
    if (Array.isArray(st.feed)) for (const f of st.feed) if (typeof f[0] === 'number') f[0] += offset;
    if (Array.isArray(st.events)) for (const e of st.events) if (typeof e[0] === 'number') e[0] += offset;
    if (Array.isArray(st.health)) for (const h of st.health) if (typeof h.since === 'number') h.since += offset;
  }

  function jitterState(st) {
    const now = Math.floor(Date.now() / 1000);
    const dt = Math.max(0, now - (st.t || now));
    st.t = now;
    if (st.router) st.router.uptime = (st.router.uptime || 0) + dt;
    if (st.wan) {
      const rx = Math.round(14e6 + Math.random() * 28e6);
      const tx = Math.round(1.5e6 + Math.random() * 4.5e6);
      st.wan.rx_bps = rx;
      st.wan.tx_bps = tx;
      st.wan.rx_bytes = (st.wan.rx_bytes || 0) + Math.round(rx * dt / 8);
      st.wan.tx_bytes = (st.wan.tx_bytes || 0) + Math.round(tx * dt / 8);
    }
    if (Array.isArray(st.devices)) {
      for (const d of st.devices) {
        if (!d.online || d.blocked) continue;
        if (d.rx_bps != null) d.rx_bps = Math.max(0, Math.round(d.rx_bps * (0.75 + Math.random() * 0.55)));
        if (d.tx_bps != null) d.tx_bps = Math.max(0, Math.round(d.tx_bps * (0.75 + Math.random() * 0.55)));
      }
    }
  }

  function jsonRes(obj, status = 200) {
    return new Response(JSON.stringify(obj), {
      status,
      headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' },
    });
  }

  const DOT_INFO = {
    cloudflare: { provider: 'Cloudflare', auth_host: 'cloudflare-dns.com' },
    quad9: { provider: 'Quad9', auth_host: 'dns.quad9.net' },
    adguard: { provider: 'AdGuard Public', auth_host: 'dns.adguard-dns.com' },
  };

  function route(urlStr, init) {
    const u = new URL(urlStr, location.href);
    const path = u.pathname;
    const base = location.pathname.replace(/[^/]*$/, '');
    const rel = path.startsWith(base) ? path.slice(base.length) : path.replace(/^\//, '');
    let body = {};
    if (init && typeof init.body === 'string' && init.body) {
      try { body = JSON.parse(init.body); } catch (_) {}
    }

    if (rel === 'api/setup/status') return jsonRes({ state: 'complete', setup: 'complete', need_token: false });
    if (rel.startsWith('api/setup/')) return jsonRes({ state: 'complete', ok: true, router: DB.doctor.router });
    if (rel === 'api/remote/status') return jsonRes({ managed: false, tailscale: { installed: false, running: false }, cloudflare: { installed: false, running: false }, auth_mode: 'router' });
    if (rel.startsWith('api/remote/')) return jsonRes({ ok: true, done: true });

    if (path.endsWith('/lt/hello') || rel === 'lt/hello') return jsonRes(DB.lt.hello);
    if (path.endsWith('/lt/days') || rel === 'lt/days') {
      const from = u.searchParams.get('from') || '';
      const outDays = {};
      for (const [k, v] of Object.entries(DB.lt.days || {})) if (k >= from) outDays[k] = v;
      return jsonRes({ days: outDays, out: [] });
    }

    if (rel !== 'api/x') return null;
    const op = u.searchParams.get('op') || 'state';
    if (op === 'state') { jitterState(DB.state); return jsonRes(DB.state); }
    if (op === 'rt') {
      const rt = DB.rt;
      if (rt && rt.hist && Array.isArray(rt.hist.ts) && rt.hist.ts.length) {
        const now = Math.floor(Date.now() / 1000);
        const h = rt.hist;
        if (now > (h.ts[h.ts.length - 1] || 0)) {
          const clamp = (v, lo, hi) => Math.max(lo, Math.min(hi, Math.round(v * 10) / 10));
          const nc = clamp((h.cpu[h.cpu.length - 1] || 12) + (Math.random() - 0.48) * 3.5, 4, 65);
          const nrx = Math.max(1, Math.round(((h.rx_mbps[h.rx_mbps.length - 1] || 30) + (Math.random() - 0.48) * 14) * 100) / 100);
          h.ts.shift(); h.ts.push(now);
          h.cpu.shift(); h.cpu.push(nc);
          h.sys.shift(); h.sys.push(clamp(nc * 0.28, 0.5, 30));
          h.iow.shift(); h.iow.push(clamp(Math.random() * 0.8, 0, 5));
          h.sirq.shift(); h.sirq.push(clamp(nc * 0.14, 0.2, 20));
          h.mem_pct.shift(); h.mem_pct.push(h.mem_pct[h.mem_pct.length - 1] || 27);
          h.mem_avail_mb.shift(); h.mem_avail_mb.push(h.mem_avail_mb[h.mem_avail_mb.length - 1] || 360);
          h.temp_c.shift(); h.temp_c.push(clamp((h.temp_c[h.temp_c.length - 1] || 51) + (Math.random() - 0.5) * 0.4, 42, 65));
          h.rx_mbps.shift(); h.rx_mbps.push(nrx);
          h.tx_mbps.shift(); h.tx_mbps.push(Math.max(0.5, Math.round(((h.tx_mbps[h.tx_mbps.length - 1] || 6) + (Math.random() - 0.5) * 2) * 100) / 100));
          h.ct.shift(); h.ct.push(h.ct[h.ct.length - 1] || 1200);
          h.ct_hw.shift(); h.ct_hw.push(h.ct_hw[h.ct_hw.length - 1] || 950);
          h.ct_sw.shift(); h.ct_sw.push(h.ct_sw[h.ct_sw.length - 1] || 170);
          h.sn_drop.shift(); h.sn_drop.push(0);
          rt.ts = now; rt.uptime_s = (rt.uptime_s || 0) + 1;
          if (rt.cpu) rt.cpu.busy_pct = nc;
        }
      }
      return jsonRes(rt || {});
    }
    if (op === 'ins') return jsonRes(DB.ins);
    if (op === 'wifi') return jsonRes(DB.wifi);
    if (op === 'wifi_save') {
      const room = body.room;
      const rooms = (DB.wifi.rooms = DB.wifi.rooms || {});
      rooms[room] = rooms[room] || { samples: [] };
      if (!body.only) rooms[room].samples.push({ band: body.band || '5', sig: body.sig || -52, link: body.link || 866, rt: body.rt || 4, t: Math.floor(Date.now() / 1000) });
      return jsonRes(DB.wifi);
    }
    if (op === 'wifi_rename') {
      const rooms = DB.wifi.rooms || {};
      if (rooms[body.room]) { rooms[body.name] = rooms[body.room]; delete rooms[body.room]; }
      return jsonRes(DB.wifi);
    }
    if (op === 'wifi_del') {
      if (DB.wifi.rooms) delete DB.wifi.rooms[body.room];
      return jsonRes(DB.wifi);
    }
    if (op === 'channels') return jsonRes(DB.channels);
    if (op === 'chan_scan' || op === 'chan_set') return jsonRes(DB.channels);
    if (op === 'doctor') return jsonRes(DB.doctor);
    if (op === 'remote') return jsonRes(DB.remote);
    if (op === 'sync' || op === 'sync_preview' || op === 'sync_estimate') return jsonRes(DB.sync);
    if (op === 'sync_test' || op === 'sync_apply' || op === 'sync_remove') return jsonRes({ ok: true });
    if (op === 'history_hello') return jsonRes(DB.history_hello);
    if (op === 'history') {
      const from = u.searchParams.get('from') || '';
      const outDays = {};
      for (const [k, v] of Object.entries(DB.lt.days || {})) if (k >= from) outDays[k] = v;
      return jsonRes({ days: outDays, out: [] });
    }
    if (op === 'day') {
      const d = u.searchParams.get('date') || '';
      return DB.days[d] ? jsonRes(DB.days[d]) : jsonRes({ error: 'no data for that day' }, 404);
    }
    if (op === 'rename') {
      const dev = (DB.state.devices || []).find(x => x.mac === body.mac);
      if (dev) {
        if (body.name !== undefined) dev.name = body.name || dev.hostname || dev.mac;
        if (body.kind) dev.kind = body.kind;
      }
      return jsonRes({ ok: true, name: body.name || '' });
    }
    if (op === 'block' || op === 'unblock') {
      const dev = (DB.state.devices || []).find(x => x.mac === body.mac);
      if (dev) dev.blocked = (op === 'block');
      return jsonRes({ ok: true, blocked: op === 'block' });
    }
    if (op === 'wake') return jsonRes({ ok: true, targets: ['br-lan'], packets: 2 });
    if (op === 'zapret_status') return jsonRes(DB.zapret || { enabled: false, installed: true, running: false, strategy_idx: 1, strategies: [{ idx: 1, name: 'Decoy and split at site name' }, { idx: 2, name: 'Decoy with wrong sequence' }], find: { state: 'none' } });
    if (op === 'zapret_set') {
      DB.zapret = Object.assign(DB.zapret || { strategies: [{ idx: 1, name: 'Decoy and split at site name' }] }, { installed: true, enabled: !!body.enabled, running: !!body.enabled, strategy_idx: body.strategy || 1 });
      return jsonRes(DB.zapret);
    }
    if (op === 'zapret_find') return jsonRes({ state: 'done', best_idx: 1, best: 'Decoy and split at site name', score: 6, max: 6 });
    if (op === 'speedtest_status') return jsonRes(DB.speedtest || { live: null, last: { ts: Math.floor(Date.now() / 1000) - 900, server: 'Jio Fiber (Mumbai)', ping_ms: 4.8, jitter_ms: 0.9, down_mbps: 294.2, up_mbps: 286.5 }, sqm: { enabled: false } });
    if (op === 'speedtest_start') {
      const r = { state: 'done', ts: Math.floor(Date.now() / 1000), server: 'Jio Fiber (Mumbai)', ping_ms: 4.5, jitter_ms: 0.8, down_mbps: 298.4, up_mbps: 289.1 };
      DB.speedtest = { live: r, last: r, sqm: { enabled: false } };
      return jsonRes(r);
    }
    if (op === 'tools_status') return jsonRes(DB.tools || { parental: [], leds: [{ name: 'blue:status', brightness: 255 }], coexistence: { wan_dad: '0', mwan3: { present: false } }, shares: { smb: { pkg: 'ksmbd', running: true }, minidlna: { running: true } }, mtu: { mtu: 1492, mss: 1452 }, nas: { drives: [], smb: null, minidlna: null } });
    if (op === 'dlna_rescan') return jsonRes({ ok: true, ts: Math.floor(Date.now() / 1000) });
    if (op === 'update_status' || op === 'update_check') {
      const u = DB.update || { v: 1, current: '1.2.0', latest: '1.2.0', available: false, status: 'ok', kind: 'demo', notes: [], security: { sha256_strict: true, verify_before_exec: true, dual_rollback_buffer: true }, install: { can: false, why: 'dev' } };
      return jsonRes(u);
    }
    if (op === 'update_install') return jsonRes({ ok: true, job: { state: 'running', step: 'Demo mode — no changes made' } });
    if (op === 'shield_status' || op === 'shield_set') return jsonRes(DB.shield || { v: 1, kernel: '6.6.63', v6_frag_vuln: true, v6_frag_guard: true, wan_ping_v4: true, wan_ping_v6: false, dnsguard: { enabled: true, ok: true, rtt_ms: 6.4, fallback: false }, pppoe_padt: false, pppoe_sessions: [], stale_v6_routes: [], mark_audit: { conflict: false }, keeplist_missing: 0, reset_epoch: 1 });
    if (op === 'sweep_v6_routes' || op === 'pppoe_padt' || op === 'keeplist_sync' || op === 'reset_epoch_bump') return jsonRes({ ok: true, removed: 0, added: 0, sessions: 0 });
    if (op === 'ddns_status' || op === 'ddns_save' || op === 'ddns_del' || op === 'ddns_sync') return jsonRes(DB.ddns || { v: 1, providers: [{ id: 'duckdns', label: 'DuckDNS' }, { id: 'cloudflare', label: 'Cloudflare DNS' }], nat4: { status: 'cgnat' }, entries: [] });
    if (op === 'uplinks_status' || op === 'uplink_label' || op === 'ont_scan_set' || op === 'usb_pin_mac') return jsonRes(DB.uplinks || { v: 1, labels: { wan: 'Primary Fiber' }, ont_scan_enabled: false, last_ont: null, usb_modems: [], usb_pins: {}, usb_power_warnings: [], drops: [] });
    if (op === 'ont_probe') return jsonRes({ reachable: false });
    if (op === 'vpn_import_awg' || op === 'vpn_import_ovpn') {
      const vp = DB.vpn || { v: 1, tunnels: [], split: { groups: [], enabled_groups: [] }, audit: {} };
      vp.tunnels.push({ id: body.id, name: body.label || body.id, kind: op === 'vpn_import_awg' ? 'amneziawg' : 'openvpn', role: 'client', ifname: body.id, up: false, enabled: true, endpoint: '198.51.100.20:51820', mtu: 1380, route_all: false, last_handshake: 0, rx_bytes: 0, tx_bytes: 0, kill_switch: false, ipv6_leak_shield: true, dns_via_vpn: false, devices: [] });
      return jsonRes(vp);
    }
    if (op === 'mesh_status' || op.startsWith('mesh_')) {
      const ms = DB.mesh || (DB.mesh = { v: 1, nodes: [{ id: 'self', name: 'Main Router', self: true, state: 'ok', clients: 8, radios: [], roam: { ft_r: true, md: '4f57', rrm_k: true, bss_v: true, steering: 'usteer' } }], mesh_peers: [], mesh_mpath: [], lldp: [], roaming_audit: { matrix: [], issues: [] }, channel_advice: [], moves_today: [], ping_pong: [], candidates: [] });
      if (op === 'mesh_add' && body.id) {
        ms.nodes = (ms.nodes || []).filter(n => n.id !== body.id);
        ms.nodes.push({ id: body.id, name: body.name || body.id, ip4: body.ip4, mac: body.mac, mode: body.mode || 'wired_ap', parent: body.parent || 'self', state: 'ok', clients: 0, backhaul: { kind: body.mode || 'wired_ap', rtt_ms: 1.5 }, radios: [] });
      } else if (op === 'mesh_del') {
        ms.nodes = (ms.nodes || []).filter(n => n.id !== body.id);
      } else if (op === 'mesh_probe') {
        return jsonRes({ ip4: body.ip4, reachable: true, runs: 'OpenWrt / Demo', rtt_ms: 1.8 });
      }
      return jsonRes(ms);
    }
    if (op === 'parental_save') {
      DB.tools = DB.tools || { parental: [] };
      DB.tools.parental = (DB.tools.parental || []).filter(r => r.mac !== body.mac).concat([body]);
      return jsonRes({ ok: true, rules: DB.tools.parental });
    }
    if (op === 'parental_del') {
      DB.tools = DB.tools || { parental: [] };
      DB.tools.parental = (DB.tools.parental || []).filter(r => r.mac !== body.mac);
      return jsonRes({ ok: true, rules: DB.tools.parental });
    }
    if (op === 'mtu_probe') return jsonRes({ mtu: 1492, mss: 1452, ts: Math.floor(Date.now() / 1000) });
    if (op === 'leds_set' || op === 'share_ctl' || op === 'portspeed_set' || op === 'wan_dad_set') return jsonRes({ ok: true });
    if (op === 'vpn_status' || op.startsWith('vpn_')) {
      const vp = DB.vpn || (DB.vpn = {
        v: 1,
        tunnels: [{ id: 'wg_proton', name: 'Proton Mumbai (wg_proton)', kind: 'wireguard', role: 'client', ifname: 'wg_proton', up: true, enabled: true, endpoint: '193.148.18.42:51820', dns_ip: '10.2.0.1', has_v6: false, mtu: 1420, last_handshake: Math.floor(Date.now() / 1000) - 42, rx_bytes: 1288490188, tx_bytes: 319815680, peers_count: 1, kill_switch: true, ipv6_leak_shield: true, dns_via_vpn: false, devices: ['62:be:31:20:1e:69'] }],
        split: { groups: [{ id: 'upi_in', label: 'Indian Banking & UPI (bypass VPN)', domains: ['upi.npci.org.in', 'hdfcbank.com'] }], enabled_groups: ['upi_in'], custom_bypass: [], custom_vpn: [], tunnel_id: 'wg_proton' },
        audit: { fw4_offload: true, pbr_active: true, pbr_supported: true, active_tunnels: 1, pinned_devices: 1 },
      });
      if (op === 'vpn_toggle') {
        const t = (vp.tunnels || []).find(x => x.id === body.id);
        if (!t) return jsonRes({ error: 'not_found' }, 400);
        if (!body.enabled && t.kill_switch && (t.devices || []).length && !body.keep_blocked && !body.allow_direct) {
          return jsonRes({ requires_confirm: true, id: body.id, pinned_count: t.devices.length });
        }
        if (body.allow_direct) t.kill_switch = false;
        t.enabled = !!body.enabled; t.up = !!body.enabled;
      } else if (op === 'vpn_policy') {
        const t = (vp.tunnels || []).find(x => x.id === body.id);
        if (!t) return jsonRes({ error: 'not_found' }, 400);
        for (const k of ['kill_switch', 'ipv6_leak_shield', 'dns_via_vpn', 'dns_ip', 'dns_ip2', 'block_dot']) if (body[k] !== undefined) t[k] = body[k];
        if (Array.isArray(body.devices)) {
          const mv = new Set(body.devices);
          for (const o of vp.tunnels || []) if (o.id !== body.id) o.devices = (o.devices || []).filter(m => !mv.has(m));
          t.devices = body.devices.slice();
        }
      } else if (op === 'vpn_import_wg') {
        if (!body.id || !String(body.conf || '').includes('[Interface]')) return jsonRes({ error: 'invalid_conf' }, 400);
        vp.tunnels.push({ id: body.id, name: body.label || body.id, kind: 'wireguard', role: 'client', ifname: body.id, up: true, enabled: true, endpoint: '198.51.100.10:51820', dns_ip: '10.64.0.1', has_v6: false, mtu: 1420, last_handshake: Math.floor(Date.now() / 1000), rx_bytes: 0, tx_bytes: 0, peers_count: 1, kill_switch: false, ipv6_leak_shield: true, dns_via_vpn: false, devices: [] });
      } else if (op === 'vpn_del') {
        vp.tunnels = (vp.tunnels || []).filter(x => x.id !== body.id);
      } else if (op === 'vpn_split_set') {
        if (body.tunnel_id !== undefined) vp.split.tunnel_id = body.tunnel_id;
        if (Array.isArray(body.enabled_groups)) vp.split.enabled_groups = body.enabled_groups.slice();
      } else if (op === 'vpn_probe') {
        const t = (vp.tunnels || []).find(x => x.id === body.id);
        return t ? jsonRes({ id: t.id, up: t.up, rtt_ms: t.up ? 28.4 : null, rx_bytes: t.rx_bytes, tx_bytes: t.tx_bytes, ts: Math.floor(Date.now() / 1000) }) : jsonRes({ error: 'not_found' }, 400);
      } else if (op === 'vpn_leak_test') {
        const t = (vp.tunnels || []).find(x => x.id === body.id);
        if (!t) return jsonRes({ error: 'not_found' }, 400);
        const checks = [
          { id: 'exit_ip', label: 'Tunnel Exit IPv4', status: t.up ? 'pass' : 'fail', detail: 'Tunnel active · RTT 28.4 ms', counter_pkts: 0 },
          { id: 'dns_leak', label: 'DNS Leak & Reachability', status: t.dns_via_vpn ? 'pass' : 'warn', detail: t.dns_via_vpn ? 'Port 53 DNAT forced into tunnel' : 'Using router DoT outside tunnel', counter_pkts: t.dns_via_vpn ? 412 : 0 },
          { id: 'ipv6', label: 'IPv6 Leak Shield', status: (t.has_v6 || t.ipv6_leak_shield !== false) ? 'pass' : 'fail', detail: 'IPv6 blocked for pinned devices', counter_pkts: 148 },
          { id: 'dot_guard', label: 'DoT / DoQ (Port 853) Guard', status: t.block_dot ? 'pass' : 'warn', detail: t.block_dot ? 'Port 853 blocked' : 'Port 853 allowed', counter_pkts: t.block_dot ? 12 : 0 },
          { id: 'kill_switch', label: 'Kill Switch & Boot Guard', status: t.kill_switch ? 'pass' : 'warn', detail: 'Boot guard verified', counter_pkts: 0 },
          { id: 'offload', label: 'fw4 Offload Mark Guard', status: 'pass', detail: 'ct mark bypass active', counter_pkts: 0 },
        ];
        const sc = checks.reduce((s, c) => s + (c.status === 'pass' ? 20 : c.status === 'warn' ? 10 : 0), 0);
        const pct = Math.round(sc * 100 / (20 * checks.length));
        return jsonRes({ id: t.id, name: t.name, score: pct, grade: pct >= 95 ? 'A+' : pct >= 85 ? 'A' : pct >= 70 ? 'B' : pct >= 50 ? 'C' : 'FAIL', exit_ip: '10.2.0.2', tunnel_dns: t.dns_ip, checks, ts: Math.floor(Date.now() / 1000) });
      }
      if (vp.audit) {
        vp.audit.active_tunnels = (vp.tunnels || []).filter(x => x.up).length;
        vp.audit.pinned_devices = (vp.tunnels || []).reduce((s, x) => s + (x.devices ? x.devices.length : 0), 0);
        vp.audit.pbr_active = vp.audit.active_tunnels > 0 && vp.audit.pinned_devices > 0;
      }
      return jsonRes(vp);
    }
    if (op === 'adblock') {
      if (DB.state.adblock) DB.state.adblock.on = !!body.on;
      return jsonRes({ ok: true, on: !!body.on });
    }
    if (op === 'adblock_allow') {
      const ab = DB.state.adblock;
      if (ab) {
        const allow = ab.allow || [];
        ab.allow = body.allow === false ? allow.filter(x => x !== body.domain) : Array.from(new Set([...allow, body.domain]));
      }
      return jsonRes({ ok: true });
    }
    if (op === 'adblock_update') return jsonRes({ ok: true });
    if (op === 'dot_preset') {
      const info = DOT_INFO[body.preset] || { provider: body.preset, auth_host: body.preset };
      if (DB.state.jio && DB.state.jio.dot) {
        DB.state.jio.dot.preset = body.preset;
        DB.state.jio.dot.provider = info.provider;
        DB.state.jio.dot.auth_host = info.auth_host;
      }
      return jsonRes({ ok: true, preset: body.preset, provider: info.provider });
    }
    if (op === 'features') {
      DB.state.features = Object.assign(DB.state.features || {}, body);
      return jsonRes({ ok: true, features: DB.state.features });
    }
    if (op === 'capture') return jsonRes({ ok: true, ready_in: 31 });
    if (op === 'login' || op === 'logout' || op === 'auth_set') return jsonRes({ ok: true });
    return jsonRes({ error: 'unknown op in demo' }, 400);
  }

  window.fetch = async (input, init) => {
    const urlStr = typeof input === 'string' ? input : (input && input.url) || '';
    const u = new URL(urlStr, location.href);
    const isApi = u.pathname.includes('/api/') || u.pathname.endsWith('/lt/hello') || u.pathname.endsWith('/lt/days') || u.pathname.startsWith('/lt/');
    if (!isApi) return realFetch(input, init);
    await ready;
    if (DATA_ERR || !DB) return jsonRes({ error: 'demo_load_failed' }, 500);
    return route(urlStr, init) || jsonRes({ error: 'not found' }, 404);
  };
})();
