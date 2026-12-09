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
