/* jiospidown model: the only code in the UI that reads the raw state document (api/x?op=state) and
   the one loader of the insights rollups (api/x?op=ins, shared by Insights and the map, with the
   older days from the cloud copy). Everything else (app.js, insights.js, map.js, wifi.js) reads
   what this builds, so a schema change is a change to this one file. The schema is docs/schema/state.v2.schema.json (plan
   section 5); JIOSPIDOWN_MODEL.load(raw) returns the view model described below.

   Choices made where the plan leaves room (keep in step with the backend):
   - A schema 1 document (`v: 1`, what the router served before phase 3, and op=state&v=1) is
     upgraded to schema 2 first, so the static files can be deployed ahead of the collector.
     It has no `caps` and no `wan.isp`; the ISP is then shown as "your internet provider".
   - caps: a feature present in `caps` is available only when `ok === true`. A feature missing
     from `caps` altogether is inferred from the data (radios present, adblock object present,
     ...), so a backend that does not report every key yet does not hide working features.
   - Per-device site lists: on when any device carries `dns.domains` (the plan: absent when the
     switch is off). A `features.per_device_domains` boolean, if a backend adds one, wins.
     The Settings switch posts op=features {per_device_domains}; phase 7 replaces that call.
   - `sync`: plan 5.3 keeps the v1 shape ({on, queued, last_ok, err}), 5.2 and 17.7 show
     { sinks: [ {id, type, on, level, queued, last_ok, err, dropped} ] }. Both are read.
   - `link.type` other than wifi/wired is treated as "unknown". Wi-Fi fields are read only for
     wifi links. Bands are the strings "2.4", "5", "6"; numbers (v1) are converted.
   - Rates: `down_bps`/`up_bps` null (or `rate_src` null) means "no rate here" and is shown as
     a dash, never as 0.
   - The gateway address is the IPv4 address of the first `lan` segment (else the first segment).
   - Empty collections may arrive as {} from Lua; every collection is read through arr().

   View model (the names the views use):
     D.schema D.ts D.interval_s D.you {ip, mac}|null D.profile
     D.has(f) -> bool, D.why(f) -> sentence ('' when ok), D.cap(f) -> the raw caps entry or {}
     D.router {model soc firmware kernel hostname uptime_s cpu_pct load1 temp_c mem_total_bytes
               mem_avail_bytes conntrack{count,max} cpu_hist mem_hist storage[] self{} lan_ip}
     D.wan {ifname phys_ifname proto up since ip4 ip6 prefix6 peer isp down_bps up_bps
            today_rx_bytes today_tx_bytes spark_down_mbps[] latency_ms{cloudflare google isp}}
     D.isp (string or null) D.segments[] D.radios[] {id phy band channel freq_mhz width_mhz
            txpower_dbm noise_dbm standard wifi_tx_bps bss[] ssid}
     D.devices[] (online) and D.offline[]: {mac ip ip6 host name segment first_seen last_seen
            blocked offline me link('wifi'|'wired'|'unknown') band ssid channel radio sig noise
            tx_bps rx_bps retry inactive_ms connected_s standard port speed_mbps down_bps up_bps
            rate_src spark act sig_hist apps domains(null = site lists off) blocked_today flows
            using mdns{name model maker services}}
     D.byMac D.retry_hist D.dns {source logging today{queries cached forwarded failed blocked} apps}
     D.adblock (null when there is none) {on managed count updated busy msg allow top blocked_today}
     D.feed D.history {h1 d1 w1 m1: {d u w c}, totals{<range>: {rx_bytes tx_bytes wifi_bytes span_s}}}
     D.days D.events[] {ts who kind text} (who: a MAC or 'router'; oldest first)
     D.sync {on queued last_ok err sinks[]} D.setup D.health[] D.sites
     D.ssh_guard (vendor extra; null on stock OpenWrt) {ok iface port listening checked firmware}

   Insights: JIOSPIDOWN_MODEL.ins (needs call.js)
     ins.load({ map, maxAge }) -> Promise; then ins.data (the op=ins reply, or null), ins.err ('' |
       'none' before the first rollup | a sentence), ins.at. map: true asks with map=1 (the router
       measures server locations only while the map is open) and always fetches; otherwise a reply
       younger than maxAge ms is reused, whichever page fetched it.
     ins.hello() -> Promise<summary | false>   is there a cloud copy (the router's database
       destination first, else the hosted Worker at /lt/)?
     ins.days(n) -> Promise<{ days, out }>    the cloud copy's last n days
     ins.merge(local, cloud)                  router days win (fresher); outages joined
     ins.off                                  why there is no more than 35 days */
(() => {
const arr = x => Array.isArray(x) ? x : [];
const obj = x => x && typeof x === 'object' && !Array.isArray(x) ? x : {};
const num = v => typeof v === 'number' && isFinite(v) ? v : null;
const str = v => typeof v === 'string' && v !== '' ? v : null;
const nums = a => arr(a).filter(v => typeof v === 'number' && isFinite(v));
const band = b => { const s = b == null ? '' : String(b); return s === '5' || s === '6' || s === '2.4' ? s : null; };
const mac = m => typeof m === 'string' ? m.toLowerCase() : '';

/* ---------- schema 1 -> schema 2 ---------- */
function upgrade(v) {
  const r = obj(v.router), w = obj(v.wan), lat = obj(w.lat), h = obj(v.hist), q = obj(v.dns), kB = k => num(k) == null ? null : k * 1024;
  const radios = arr(v.radios).map((x, i) => ({ id: 'radio' + i, band: band(x.band), channel: x.channel, width_mhz: x.width, txpower_dbm: x.txpower,
    bss: [{ ifname: x.ifname, ssid: x.ssid }] }));
  const rid = b => (radios.find(x => x.band === b) || {}).id || null, mbit = v => num(v) == null ? null : v * 1e6;
  const fs = (x, role, tier) => x && num(x.total) ? { role, path: '', tier, total_bytes: kB(x.total), free_bytes: kB(x.free) } : null, nd = r.nd;
  const ab = v.adblock && typeof v.adblock === 'object' ? { ...v.adblock, managed: true, blocked_today: v.adblock.today } : undefined;
  return {
    schema: 2, ts: v.ts, you: v.you ? { ip: v.you, mac: null } : null, caps: { profile: 'schema-1' },
    router: { model: r.model, soc: r.soc, firmware: r.fw, uptime_s: r.uptime, cpu_pct: r.cpu, load1: r.load == null ? null : parseFloat(r.load),
      mem_total_bytes: kB(r.mem_total), mem_avail_bytes: kB(r.mem_avail), conntrack: { count: r.conntrack, max: r.conntrack_max },
      cpu_hist: r.cpu_hist, mem_hist: r.mem_hist, storage: [fs(r.flash, 'data', 'flash'), fs(r.ramdisk, 'run', 'ram')].filter(Boolean),
      self: nd ? { collector_rss_bytes: kB(nd.collector_kb), httpd_rss_bytes: kB(nd.httpd_kb), data_bytes: kB(nd.data_kb), run_bytes: kB(nd.tmp_kb) } : null },
    wan: { ifname: w.ifname, ip4: w.ip, peer: w.peer, isp: null, down_bps: w.down, up_bps: w.up, today_rx_bytes: w.today_rx, today_tx_bytes: w.today_tx,
      spark_down_mbps: w.spark, latency_ms: { cloudflare: lat.cf, google: lat.g, isp: lat.isp } },
    lan: { segments: r.lan_ip ? [{ id: 'lan', role: 'lan', ip4: r.lan_ip }] : [] },
    radios,
    devices: arr(v.devices).map(d => ({ mac: d.mac, ip4: d.ip, host: d.host, name: d.name, dtype: str(d.dtype), first_seen: d.first, blocked: d.blocked,
      link: { type: 'wifi', radio: rid(band(d.band)), ssid: d.ssid, band: band(d.band), channel: d.channel, signal_dbm: d.sig || null,
        tx_rate_bps: mbit(d.link_tx), rx_rate_bps: mbit(d.link_rx), retry_pct: d.retry, inactive_ms: d.inactive, connected_s: d.conn },
      down_bps: d.down, up_bps: d.up, rate_src: 'station', spark_down_mbps: d.spark, act: d.act, sig_hist: d.sigh,
      dns: { apps: d.apps, domains: d.doms, blocked_today: d.blk }, flows: d.flows, using: d.using,
      mdns: d.md ? { name: d.md.n, model: d.md.m, maker: d.md.mf, services: d.md.s } : null })),
    offline: arr(v.offline).map(o => ({ mac: o.mac, ip4: o.ip, last_seen: o.last, name: o.name, blocked: o.blocked })),
    wifi_health: { retry_hist: v.retry },
    dns: { logging: q.logging, today: { queries: q.today, cached: q.cached, forwarded: q.fwd, failed: q.fail }, apps: q.apps },
    adblock: ab,
    history: { h1: h.h1, d1: h.d1, w1: h.w1, m1: h.m1, totals: Object.fromEntries(Object.entries(obj(h.tot)).map(([k, t]) => [k, { rx_bytes: t.rx, tx_bytes: t.tx, wifi_bytes: t.w, span_s: t.span }])) },
    feed: v.feed, days: v.days, events: v.events, sync: v.sync,
    vendor: r.ssh ? { ssh_guard: { ...r.ssh, firmware: r.ssh.sw } } : {}
  };
}

/* ---------- capabilities ---------- */
// caps.<feature>.why -> what the UI says. Unknown reasons fall back to a plain sentence.
const WHY = {
  tcpdump_missing: 'Packet capture needs tcpdump, which is not installed on the router.',
  geo_db_missing: 'The map needs location data, which has not been downloaded yet.',
  not_configured: 'Not set up.',
  disabled: 'Switched off in settings.',
  hw_fastpath: "The router's hardware fast path hides per-connection byte counts, so data per connection is not measured.",
  hw_offload: 'Hardware offload hides most traffic from the connection counters, so data per connection is not measured.',
  logging_off: 'DNS query logging is off on the router, so there are no app or site names.',
  no_radios: 'This router has no Wi-Fi radios.',
  wifi_none: "jiospidown can't read this router's Wi-Fi radios. Devices are listed from the network instead.",
  conntrack_missing: "The router doesn't expose its connection table, so live connections can't be shown.",
  not_installed: 'Not installed on this router.',
  firewall_unsupported: "jiospidown can't manage this router's firewall, so devices can't be blocked from here.",
  no_dns: 'No DNS source was found on the router.',
  ap_mode: 'This router is an access point; another device handles the internet connection.'
};
function caps(raw, D) {
  const c = obj(raw.caps), has = (f, k) => k ? D.devices.some(d => d[f] === k) : false;
  // used only when a feature is missing from caps altogether
  const INFER = {
    wifi: () => D.radios.length > 0, wifi_retries: () => D.devices.some(d => d.retry != null),
    wired_hosts: () => has('link', 'wired'), host_rates: () => D.devices.some(d => d.rate_src),
    flows: () => Array.isArray(raw.feed), flow_bytes: () => true, dns: () => raw.dns != null && raw.dns.logging !== false,
    dns_blocked: () => !!(raw.adblock && raw.adblock.on), adblock: () => !!raw.adblock && typeof raw.adblock === 'object',
    block: () => true, capture: () => true, crash: () => true, mdns: () => true, geo: () => true,
    sync: () => D.sync.on, ipv6: () => true
  };
  D.cap = f => obj(c[f]);
  D.has = f => { const x = c[f]; return x && typeof x === 'object' ? x.ok === true : INFER[f] ? !!INFER[f]() : false; };
  D.why = f => { if (D.has(f)) return ''; const w = str(obj(c[f]).why); return (w && WHY[w]) || 'Not available on this router.'; };
  D.profile = str(c.profile);
  D.vendorCaps = arr(c.vendor);
}

/* ---------- the view model ---------- */
function device(x, online, you) {
  const k = obj(x.link), type = k.type === 'wifi' || k.type === 'wired' ? k.type : 'unknown', wifi = type === 'wifi', dns = obj(x.dns), md = x.mdns && typeof x.mdns === 'object' ? x.mdns : null;
  const d = {
    mac: mac(x.mac), ip: str(x.ip4), ip6: arr(x.ip6), host: str(x.host), name: str(x.name), vendor: str(x.vendor), dtype: str(x.dtype), segment: str(x.segment),
    first_seen: num(x.first_seen), last_seen: num(x.last_seen), blocked: !!x.blocked, offline: !online,
    link: online ? type : 'unknown', band: wifi ? band(k.band) : null, ssid: wifi ? str(k.ssid) : null, channel: wifi ? num(k.channel) : null, radio: wifi ? str(k.radio) : null,
    sig: wifi ? num(k.signal_dbm) : null, noise: wifi ? num(k.noise_dbm) : null, tx_bps: num(k.tx_rate_bps), rx_bps: num(k.rx_rate_bps),
    retry: wifi ? num(k.retry_pct) : null, inactive_ms: num(k.inactive_ms), connected_s: num(k.connected_s),
    standard: str(k.standard), nss: wifi ? num(k.nss) : null, airtime_pct: wifi ? num(k.airtime_pct) : null,
    port: type === 'wired' ? str(k.port) : null, speed_mbps: type === 'wired' ? num(k.speed_mbps) : null,
    down_bps: num(x.down_bps), up_bps: num(x.up_bps), rate_src: str(x.rate_src),
    spark: nums(x.spark_down_mbps), act: nums(x.act), sig_hist: arr(x.sig_hist),
    apps: arr(dns.apps), domains: 'domains' in dns ? arr(dns.domains) : null, blocked_today: num(dns.blocked_today),
    flows: arr(x.flows), using: x.using && typeof x.using === 'object' ? x.using : null,
    mdns: md ? { name: str(md.name), model: str(md.model), maker: str(md.maker), services: arr(md.services) } : null
  };
  if (online && d.rate_src == null && x.rate_src === undefined && (d.down_bps != null || d.up_bps != null)) d.rate_src = 'unknown';
  if (d.rate_src == null) d.down_bps = d.up_bps = null;   // no source: no rate, whatever the numbers say
  d.me = !!you && ((you.mac && you.mac === d.mac) || (you.ip && you.ip === d.ip));
  return d;
}
function syncOf(s) {
  s = obj(s);
  if ('sinks' in s) { const sinks = arr(s.sinks).map(obj), on = sinks.filter(x => x.on || x.enabled), last = Math.max(0, ...on.map(x => num(x.last_ok) || 0));
    return { on: on.length > 0, sinks, queued: on.reduce((a, x) => a + (num(x.queued) || 0), 0), last_ok: last || null, err: (on.find(x => x.err) || {}).err || null }; }
  return { on: !!s.on, sinks: [], queued: num(s.queued), last_ok: num(s.last_ok), err: s.err || null };
}
function sshGuard(g) {
  if (!g || typeof g !== 'object' || Array.isArray(g)) return null;
  return { ok: g.ok == null ? null : !!g.ok, iface: str(g.iface), port: num(g.port), listening: !!g.listening, checked: num(g.checked), firmware: str(g.firmware) };
}
function series(x) { x = obj(x); return { d: nums(x.d), u: nums(x.u), w: nums(x.w), c: nums(x.c) }; }
function load(raw) {
  raw = obj(raw);
  if (raw.schema !== 2 && raw.v === 1) raw = upgrade(raw);
  const r = obj(raw.router), w = obj(raw.wan), lat = obj(w.latency_ms), you = raw.you && typeof raw.you === 'object' ? { ip: str(raw.you.ip), mac: str(raw.you.mac) && mac(raw.you.mac) } : null;
  const segments = arr(obj(raw.lan).segments).map(obj), lanSeg = segments.find(s => s.role === 'lan') || segments[0] || {}, ct = obj(r.conntrack), h = obj(raw.history);
  const q = obj(raw.dns), qt = obj(q.today), ab = raw.adblock && typeof raw.adblock === 'object' ? raw.adblock : null;
  const D = {
    schema: 2, ts: num(raw.ts) || Math.floor(Date.now() / 1000), interval_s: num(raw.interval_s), you,
    router: { model: str(r.model), soc: str(r.soc), firmware: str(r.firmware), kernel: str(r.kernel), hostname: str(r.hostname), uptime_s: num(r.uptime_s),
      cpu_pct: num(r.cpu_pct), load1: num(r.load1), temp_c: num(r.temp_c), mem_total_bytes: num(r.mem_total_bytes), mem_avail_bytes: num(r.mem_avail_bytes),
      conntrack: { count: num(ct.count), max: num(ct.max) }, cpu_hist: nums(r.cpu_hist), mem_hist: nums(r.mem_hist),
      storage: arr(r.storage).map(obj).map(s => ({ role: str(s.role), path: str(s.path), tier: str(s.tier), mode: str(s.mode), fallback: !!s.fallback, total_bytes: num(s.total_bytes), free_bytes: num(s.free_bytes) })),
      self: obj(r.self), lan_ip: str(lanSeg.ip4) },
    wan: { ifname: str(w.ifname), phys_ifname: str(w.phys_ifname), proto: str(w.proto), up: w.up == null ? null : !!w.up, since: num(w.since), ip4: str(w.ip4), ip6: str(w.ip6),
      prefix6: str(w.prefix6), peer: str(w.peer), isp: str(w.isp), home_cc: str(w.home_cc), nat4: w.nat4 && typeof w.nat4 === 'object' ? { status: str(w.nat4.status), wan_ip4: str(w.nat4.wan_ip4), public_ip4: str(w.nat4.public_ip4) } : null, down_bps: num(w.down_bps), up_bps: num(w.up_bps), today_rx_bytes: num(w.today_rx_bytes),
      today_tx_bytes: num(w.today_tx_bytes), spark_down_mbps: nums(w.spark_down_mbps), latency_ms: { cloudflare: num(lat.cloudflare), google: num(lat.google), isp: num(lat.isp) } },
    segments,
    radios: arr(raw.radios).map(obj).map(x => { const bss = arr(x.bss).map(obj);
      return { id: str(x.id), phy: str(x.phy), band: band(x.band), channel: num(x.channel), freq_mhz: num(x.freq_mhz), width_mhz: num(x.width_mhz), txpower_dbm: num(x.txpower_dbm),
        noise_dbm: num(x.noise_dbm), standard: str(x.standard), wifi_tx_bps: num(x.wifi_tx_bps), bss, ssid: str((bss.find(b => b.ssid && !b.hidden) || bss[0] || {}).ssid) }; })
      .filter(x => x.band),
    retry_hist: obj(obj(raw.wifi_health).retry_hist),
    dns: { source: str(q.source), logging: q.logging == null ? null : !!q.logging, apps: arr(q.apps),
      today: { queries: num(qt.queries) || 0, cached: num(qt.cached) || 0, forwarded: num(qt.forwarded) || 0, failed: num(qt.failed) || 0, blocked: num(qt.blocked) } },
    adblock: ab && { on: !!ab.on, managed: ab.managed !== false, count: num(ab.count) || 0, updated: num(ab.updated), busy: !!ab.busy, msg: str(ab.msg),
      allow: arr(ab.allow), top: arr(ab.top), blocked_today: num(ab.blocked_today) || 0 },
    feed: arr(raw.feed), days: arr(raw.days),
    events: arr(raw.events).filter(e => Array.isArray(e) && num(e[0]) != null && str(e[1]) && str(e[2])).map(e => ({ ts: e[0], who: e[1], kind: e[2], text: String(e[3] ?? '') })),
    history: { h1: series(h.h1), d1: series(h.d1), w1: series(h.w1), m1: series(h.m1),
      totals: Object.fromEntries(Object.entries(obj(h.totals)).map(([k, t]) => [k, { rx_bytes: num(obj(t).rx_bytes) || 0, tx_bytes: num(obj(t).tx_bytes) || 0, wifi_bytes: num(obj(t).wifi_bytes), span_s: num(obj(t).span_s) || 0 }])) },
    sync: syncOf(raw.sync), setup: obj(raw.setup), health: arr(raw.health).map(obj).filter(x => str(x.id) && str(x.text)), ssh_guard: sshGuard(obj(raw.vendor).ssh_guard),
    jio: raw.jio && typeof raw.jio === 'object' ? raw.jio : null
  };
  D.isp = D.wan.isp;
  D.devices = arr(raw.devices).map(obj).filter(x => str(x.mac)).map(x => device(x, true, you));
  D.offline = arr(raw.offline).map(obj).filter(x => str(x.mac)).map(x => device({ ...x, link: null }, false, you));
  D.byMac = {}; D.devices.concat(D.offline).forEach(d => D.byMac[d.mac] = d);
  const feat = obj(raw.features).per_device_domains;
  D.sites = typeof feat === 'boolean' ? feat : D.devices.some(d => d.domains != null);
  caps(raw, D);
  return D;
}

/* ---------- insights (op=ins) and the cloud copy's older days ---------- */
const CALL = () => (typeof window !== 'undefined' ? window : globalThis).JIOSPIDOWN_CALL;
const ins = { data: null, err: '', at: 0, off: 'Add a database in Settings → Cloud sync to see more than 35 days' };
let insBusy = null;
ins.load = (o = {}) => {
  if (insBusy) return insBusy;
  if (!o.map && ins.data && Date.now() - ins.at < (o.maxAge || 0)) return Promise.resolve(ins);
  const C = CALL();
  return insBusy = C.call('x', 'ins', null, o.map ? { map: 1 } : null)
    .then(j => { ins.data = obj(j); ins.err = ''; },
      f => { if (f.kind !== 'auth') ins.err = f.code === 'no insights yet' ? 'none' : C.say(f); })
    .then(() => { ins.at = Date.now(); insBusy = null; return ins; });
};
// The router keeps 35 days. Older days come from the cloud copy. First choice (plan 17.6): the router
// reads them back from its database destination (Settings → Cloud sync; op=history), so this works on
// the router's own address too. Otherwise the hosted Worker serves them at /lt/ on the dashboard's
// Cloudflare address (worker/). Neither: only 35 days are offered.
const HC = { hello: null, hat: 0, days: null, from: '', dat: 0, src: '' };
const isHello = j => j && typeof j.n === 'number';
const cloud = (q, query) => { const C = CALL();
  return (HC.src === 'router' ? C.call('x', q, null, query) : C.call('lt', q, null, query))
    .catch(f => { throw f.kind === 'auth' ? f : new C.Failure('refused', HC.src !== 'router' && f.status === 403 ? 'cloud_signin' : 'cloud_down'); }); };
ins.hello = () => {
  if (HC.hello && Date.now() - HC.hat < 600e3) return HC.hello; HC.hat = Date.now();
  const C = CALL();
  return HC.hello = C.call('x', 'history_hello').then(j => { if (!isHello(j)) throw 0; HC.src = 'router'; return j; })
    .catch(() => C.call('lt', 'hello').then(j => { if (!isHello(j)) return false; HC.src = 'lt'; return j; })).catch(() => false);
};
ins.days = n => {
  const t = new Date(), d = new Date(t.getFullYear(), t.getMonth(), t.getDate() - (n - 1));
  const from = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
  if (HC.days && HC.from <= from && Date.now() - HC.dat < 600e3) return HC.days;
  HC.from = from; HC.dat = Date.now();
  return HC.days = cloud(HC.src === 'router' ? 'history' : 'days', { from }).catch(e => { HC.days = null; throw e; });
};
ins.merge = (X, h) => {
  if (!X || !h) return X;
  const days = Object.assign({}, obj(h.days), obj(X.days)), seen = new Set(arr(X.out).map(o => o[0] + '|' + o[2]));
  const out = arr(h.out).filter(o => Array.isArray(o) && !seen.has(o[0] + '|' + o[2])).concat(arr(X.out)).sort((a, b) => a[0] - b[0]);
  return Object.assign({}, X, { days, out });
};

(typeof window !== 'undefined' ? window : globalThis).JIOSPIDOWN_MODEL = { load, upgrade, WHY, ins };
})();
