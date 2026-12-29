/* jiospidown dynamic capabilities.v1 UI wiring (www/caps.js):
   - Fetches GET api/x?op=caps (and POST api/x?op=caps_refresh on Refresh)
   - apply(): adapts nav items, dashboard tiles, Settings cards & device actions per manifest.ui
   - draw(): renders Settings → Capabilities & Budget (#sCapsBody) with summary strip,
     status pills, confidence bars, evidence source, probe ms, apk/opkg install hints,
     OpenWrt 25.12 apk safety note, and client-side redacted Download Anonymous Report. */
(() => {
const { $, esc, arr, toast, copyText } = window.JIOSPIDOWN_KIT;
const { call } = window.JIOSPIDOWN_CALL;

const put = (id, h) => {
  const el = typeof id === 'string' ? $(id) : id;
  if (el && el.__h !== h) { el.innerHTML = h; el.__h = h; return true; }
  return false;
};

const qAll = sel => (typeof document !== 'undefined' && document.querySelectorAll) ? [...document.querySelectorAll(sel)] : [];

const TILE_EL = { vpnStrip: 'dashVpnStrip' };
const CAP_ORDER = ['runtime', 'distro', 'pkg_mgr', 'system', 'storage', 'switch', 'fw', 'net', 'wifi', 'wifi_caps', 'qos', 'vpn', 'dns', 'adblock', 'flows', 'mesh', 'modem', 'nas', 'sensors', 'voice', 'geo', 'tools'];
const TIER_LBL = {
  T0_survival: 'T0 · Survival',
  T1_light: 'T1 · Light',
  T2_standard: 'T2 · Standard',
  T3_full: 'T3 · Full',
  T4_workstation: 'T4 · Workstation',
};
const APK_DEFAULT_NOTE = "Never run 'apk upgrade' on OpenWrt 25.12; install single packages or use sysupgrade/owut.";

const C = {
  data: null,
  loaded: false,
  loading: false,
  refreshing: false,
  unavailable: false,
  err: '',
  loadedAt: 0,
};

const fmtRam = b => {
  const v = Number(b);
  if (!Number.isFinite(v) || v <= 0) return '—';
  const mb = v / 1048576;
  return mb >= 1024 ? `${(mb / 1024).toFixed(mb % 1024 === 0 ? 0 : 1)} GB` : `${Math.round(mb)} MB`;
};

const capBadgeCls = status => {
  if (status === 'native') return 'ok';
  if (status === 'degraded' || status === 'fallback' || status === 'budget_disabled') return 'st-warn';
  if (status === 'missing') return 'st-miss';
  return 'st-off';
};

const pressureCls = p => p === 'normal' ? 'ok' : (p === 'elevated' || p === 'critical') ? 'st-warn' : p === 'emergency' ? 'st-bad' : '';

const isLowRamBudget = bud => !!bud && (bud.tier === 'T0_survival' || bud.pressure === 'critical' || bud.pressure === 'emergency');

function ensureBadge(host, attr, text, cls, title) {
  if (!host || !host.querySelector) return;
  let old = host.querySelector(`[${attr}="1"]`);
  if (!text) { if (old && old.remove) old.remove(); return; }
  if (typeof document === 'undefined' || !document.createElement) return;
  if (!old) {
    old = document.createElement('span');
    old.setAttribute(attr, '1');
    const r = host.querySelector(':scope > .r');
    if (r && host.insertBefore) host.insertBefore(old, r);
    else if (host.appendChild) host.appendChild(old);
  }
  old.className = `cap-badge ${cls}`;
  old.textContent = text;
  if (title) old.setAttribute('title', title);
}

function setTip(el, suffix) {
  if (!el || !el.dataset) return;
  if (el.dataset.capOrigTip == null) el.dataset.capOrigTip = el.dataset.tip || el.getAttribute('aria-label') || '';
  const base = el.dataset.capOrigTip;
  el.dataset.tip = suffix ? `${base} (${suffix})` : base;
  if (suffix) el.setAttribute('title', suffix);
  else if (el.hasAttribute && el.hasAttribute('title') && el.dataset.capSetTitle) {
    el.removeAttribute('title');
    delete el.dataset.capSetTitle;
  }
  if (suffix) el.dataset.capSetTitle = '1';
}

function setElMode(el, mode, badge, opts = {}) {
  if (!el) return;
  const hide = mode === 'hide';
  if (hide) {
    el.hidden = true;
    if (el.setAttribute) el.setAttribute('data-cap-hidden', '1');
  } else if (el.getAttribute && el.getAttribute('data-cap-hidden') === '1') {
    el.removeAttribute('data-cap-hidden');
    el.hidden = false;
  }
  if (el.classList) {
    el.classList.toggle('cap-degraded', mode === 'degraded');
    el.classList.toggle('cap-budget', mode === 'budget_disabled');
    el.classList.toggle('cap-cta', mode === 'cta');
  }

  let badgeText = '', badgeCls = 'st-warn', tipText = '';
  if (mode === 'budget_disabled') {
    badgeText = 'Low RAM';
    badgeCls = 'st-warn';
    tipText = badge ? `Low RAM · ${badge}` : 'Low RAM · Paused to preserve memory';
  } else if (mode === 'degraded') {
    badgeText = badge || 'Limited';
    badgeCls = 'st-warn';
    tipText = badge ? `Limited (${badge})` : 'Limited capability';
  } else if (mode === 'cta') {
    badgeText = 'Setup';
    badgeCls = 'st-info';
    tipText = badge || 'Optional component not installed';
  }

  if (opts.isNav) {
    setTip(el, tipText);
    if (el.dataset) {
      if (badgeText) el.dataset.capBadge = badgeText;
      else delete el.dataset.capBadge;
    }
    return;
  }

  const th = el.querySelector ? el.querySelector(':scope > .th') : null;
  if (th) ensureBadge(th, 'data-cap-badge', badgeText, badgeCls, tipText);
  else if (opts.isIdx) ensureBadge(el, 'data-cap-badge', badgeText, badgeCls, tipText);
}

function apply() {
  if (!C.data || !C.data.ui) return false;
  const ui = C.data.ui;
  const bud = C.data.budget || {};
  const lowRam = isLowRamBudget(bud);

  for (const item of arr(ui.nav)) {
    if (!item || !item.id) continue;
    const mode = item.mode || 'show';
    qAll(`.rail button[data-view="${item.id}"]`).forEach(el => setElMode(el, mode, item.badge, { isNav: true }));
    qAll(`button[data-go="${item.id}"], a[data-go="${item.id}"]`).forEach(el => {
      if (el.classList && el.classList.contains('bk')) return;
      setElMode(el, mode, item.badge, { isNav: true });
    });
  }

  for (const item of arr(ui.dash_tiles)) {
    if (!item || !item.id) continue;
    const el = $(TILE_EL[item.id] || item.id);
    if (el) setElMode(el, item.mode || 'show', item.badge, { isCard: true });
  }

  for (const item of arr(ui.settings_cards)) {
    if (!item || !item.id) continue;
    const mode = item.mode || 'show';
    const el = $(item.id);
    if (el) setElMode(el, mode, item.badge, { isCard: true });
    qAll(`#sIdx a[href="#${item.id}"]`).forEach(a => setElMode(a, mode, item.badge, { isIdx: true }));
    if (item.id === 'sAd') {
      const allowEl = $('sAllow');
      if (allowEl) setElMode(allowEl, mode === 'hide' ? 'hide' : 'show', mode === 'budget_disabled' ? 'Low RAM' : null, { isCard: true });
    }
  }

  for (const item of arr(ui.device_actions)) {
    if (!item || !item.id) continue;
    const ids = item.id === 'block' ? ['block', 'unblock'] : [item.id];
    for (const aid of ids) {
      qAll(`#detail [data-act="${aid}"]`).forEach(el => setElMode(el, item.mode || 'show', item.badge, { isNav: true }));
    }
  }

  const ramBadge = lowRam ? 'Low RAM' : (bud.pressure === 'elevated' ? 'RAM pressure' : '');
  const ramTip = lowRam
    ? `Low RAM mode (${bud.tier || 'T0_survival'} · pressure ${bud.pressure || 'normal'})`
    : (bud.pressure === 'elevated' ? `Memory pressure elevated (${bud.tier || ''})` : '');
  for (const cid of ['cardR', 'cardH', 'sRouter', 'sCaps']) {
    const card = $(cid);
    const th = card && card.querySelector ? card.querySelector(':scope > .th') : null;
    if (th) ensureBadge(th, 'data-cap-ram-badge', ramBadge, 'st-warn', ramTip);
  }
  qAll('#sIdx a[href="#sCaps"]').forEach(a => ensureBadge(a, 'data-cap-ram-badge', lowRam ? 'Low RAM' : '', 'st-warn', ramTip));
  return true;
}

function buildAnonReport(manifest) {
  const m = manifest || C.data;
  if (!m || typeof m !== 'object') return null;
  const dev = m.device || {};
  const bud = m.budget || {};
  const ds = dev.distro || {};
  const pm = dev.pkg_mgr || {};
  const scrub = s => s == null ? null : String(s)
    .replace(/\b[0-9a-f]{2}(?::[0-9a-f]{2}){5}\b/gi, '[redacted]')
    .replace(/\b(?:\d{1,3}\.){3}\d{1,3}(?:\/\d{1,2})?\b/g, '[redacted]')
    .replace(/(?:[0-9a-f]{0,4}:){2,7}[0-9a-f]{0,4}(?:%[\w.-]+)?(?:\/\d{1,3})?/gi, '[redacted]');

  const caps = {};
  for (const [k, v] of Object.entries(m.caps || {})) {
    if (!v || typeof v !== 'object') continue;
    caps[k] = {
      status: v.status || 'missing',
      confidence: typeof v.confidence === 'number' ? Math.max(0, Math.min(1, v.confidence)) : 0,
      src: v.src ? scrub(v.src) : null,
      why: v.why || null,
      cost_ms: typeof v.cost_ms === 'number' ? v.cost_ms : null,
      signals: arr(v.signals).map(sg => ({
        key: sg && sg.key ? String(sg.key) : null,
        source: sg && sg.source ? String(sg.source) : null,
        present: !!(sg && sg.present),
        weight: sg && typeof sg.weight === 'number' ? sg.weight : 0,
      })),
      install_manager: v.install_hint ? (v.install_hint.manager || null) : null,
    };
  }

  return {
    schema: 'hw_fingerprint.v1',
    v: 1,
    hash: m.hash ? String(m.hash) : null,
    device: {
      model: scrub(dev.model || 'Unknown'),
      board_name: scrub(dev.board_name || null),
      arch: scrub(dev.arch || null),
      kernel: scrub(dev.kernel || null),
      distro_id: ds.id || null,
      distro_version: ds.version || null,
      distro_fork: ds.fork || null,
      pkg_mgr: pm.manager || 'none',
      ram_mb: dev.ram_bytes ? Math.round(dev.ram_bytes / 1048576) : 0,
      cpus: dev.cpus || 1,
      switch_arch: dev.switch_arch || 'unknown',
      wear_class: dev.wear_class || 'medium',
    },
    budget: {
      tier: bud.tier || 'T2_standard',
      pressure: bud.pressure || 'normal',
      storage_mode: bud.storage_mode || 'ram',
      tick_active_s: bud.tick_active_s ?? null,
      tick_idle_s: bud.tick_idle_s ?? null,
    },
    caps,
  };
}

function downloadReport() {
  const rep = buildAnonReport(C.data);
  if (!rep) return toast('No capability manifest loaded yet.', 'bad');
  const txt = JSON.stringify(rep, null, 2);
  if (typeof Blob === 'undefined' || typeof URL === 'undefined' || typeof document === 'undefined') return txt;
  const a = document.createElement('a');
  a.href = URL.createObjectURL(new Blob([txt], { type: 'application/json;charset=utf-8' }));
  a.download = `jiospidown-hw-fingerprint-${(rep.device.arch || 'router').replace(/[^a-z0-9_-]/gi, '_')}.json`;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(a.href), 1000);
  toast('Downloaded anonymous report (no IPs, MACs, or SSIDs)');
  return txt;
}

function orderedCapKeys(capsObj) {
  const keys = Object.keys(capsObj || {});
  const rank = k => { const i = CAP_ORDER.indexOf(k); return i < 0 ? 999 : i; };
  return keys.sort((a, b) => (rank(a) - rank(b)) || a.localeCompare(b));
}

function wire(host) {
  if (!host || host.__capWired || !host.addEventListener) return;
  host.__capWired = true;
  host.addEventListener('click', e => {
    const t = e.target;
    if (!t || !t.closest) return;
    if (t.closest('#capRefreshBtn')) return refresh();
    if (t.closest('#capExportBtn')) return downloadReport();
    const cp = t.closest('[data-cap-copy]');
    if (cp) return copyText(cp.dataset.capCopy, 'Install command copied');
  });
}

function draw() {
  const el = $('sCapsBody');
  if (!el) return;
  wire(el);
  const noteEl = $('sCapsNote');
  if (!C.data) {
    if (noteEl) noteEl.textContent = '';
    if (C.unavailable) {
      put(el, `<div class="cap-root"><div class="cap-empty"><div class="note">Capabilities detection (<code>op=caps</code>) is not available on this router yet.</div><button class="btn2 ghost vsm" id="capRefreshBtn" type="button">Retry scan</button></div></div>`);
      return;
    }
    put(el, '<div class="cap-root"><div class="note">Detecting hardware capabilities…</div></div>');
    if (!C.loading) load();
    return;
  }

  const m = C.data;
  const dev = m.device || {};
  const bud = m.budget || {};
  const ds = dev.distro || {};
  const pm = dev.pkg_mgr || {};
  const caps = m.caps || {};
  const pmName = pm.manager || 'none';
  const lowRam = isLowRamBudget(bud);
  const distroStr = ds.name
    ? `${ds.name}${ds.version ? ' ' + ds.version : ''}${ds.fork ? ` (${ds.fork})` : ''}`
    : (ds.version ? `OpenWrt ${ds.version}` : 'OpenWrt');
  const tierRaw = bud.tier || 'T2_standard';
  const tierStr = TIER_LBL[tierRaw] || tierRaw;
  const safetyNote = pm.safety_note || (pmName === 'apk' ? APK_DEFAULT_NOTE : '');

  if (noteEl) noteEl.textContent = `${fmtRam(dev.ram_bytes)} RAM · ${dev.cpus || 1} CPU${(dev.cpus || 1) > 1 ? 's' : ''}`;

  const summary = [
    ['Model', dev.model || '—', ''],
    ['Arch', dev.arch || '—', ''],
    ['Distro', distroStr, ds.eol_warn ? 'st-warn' : ''],
    ['Switch', dev.switch_arch || '—', ''],
    ['Pkg Mgr', pmName + (pm.writable === false ? ' (ro)' : ''), pmName === 'none' ? 'st-off' : ''],
    ['Tier', `${tierStr}${lowRam ? ' · Low RAM' : ''}`, lowRam ? 'st-warn' : ''],
    ['Pressure', bud.pressure || 'normal', pressureCls(bud.pressure || 'normal')],
    ['Storage Mode', bud.storage_mode || '—', dev.wear_class === 'high' ? 'st-warn' : ''],
  ];

  const rows = orderedCapKeys(caps).map(id => {
    const c = caps[id] || {};
    const st = c.status || 'missing';
    const pct = Math.max(0, Math.min(100, Math.round((Number(c.confidence) || 0) * 100)));
    const barCls = pct >= 75 ? 'ok' : pct >= 40 ? 'st-warn' : 'low';
    const sigCount = arr(c.signals).length;
    const srcTxt = c.src || c.provider || '—';
    const msTxt = typeof c.cost_ms === 'number' ? `${c.cost_ms} ms` : '—';
    const hint = c.install_hint && c.install_hint.cmd ? c.install_hint : null;
    const whyTxt = c.why_text || c.why || '';
    const extraParts = [];
    if (whyTxt) extraParts.push(`<span class="cap-why">${esc(whyTxt)}</span>`);
    if (hint) {
      extraParts.push(
        `<div class="cap-hint">` +
          `<code class="cap-cmd">${esc(hint.cmd)}</code>` +
          `<button class="btn2 ghost vsm cap-copy" type="button" data-cap-copy="${esc(hint.cmd)}">Copy</button>` +
          (hint.replaces ? `<span class="cap-meta">replaces ${esc(hint.replaces)}</span>` : '') +
          (hint.blocked_reason ? `<span class="cap-b st-warn">${esc(hint.blocked_reason)}</span>` : '') +
        `</div>` +
        (hint.safety_note && hint.safety_note !== safetyNote ? `<div class="cap-hint-note">${esc(hint.safety_note)}</div>` : '')
      );
    }
    const lowBadge = st === 'budget_disabled' ? ' <span class="cap-badge st-warn">Low RAM</span>' : '';
    const sigTip = sigCount ? `${sigCount} signal${sigCount === 1 ? '' : 's'} · ${pct}% confidence` : `${pct}% confidence`;
    return `<div class="cap-row" data-cap-id="${esc(id)}">
      <div class="cap-main">
        <div class="cap-id">
          <span class="cap-name">${esc(id)}</span>
          <span class="cap-b ${capBadgeCls(st)}">${esc(st)}</span>${lowBadge}
        </div>
        <div class="cap-metrics">
          <div class="cap-conf" role="meter" aria-valuemin="0" aria-valuemax="100" aria-valuenow="${pct}" aria-label="${esc(id)} confidence ${pct}%" title="${esc(sigTip)}">
            <span class="cap-conf-bar"><b class="${barCls}" style="width:${pct}%"></b></span>
            <span class="cap-conf-pct">${pct}%</span>
          </div>
          <span class="cap-src" title="Evidence source">${esc(srcTxt)}</span>
          <span class="cap-ms" title="Probe latency">${esc(msTxt)}</span>
        </div>
      </div>
      ${extraParts.length ? `<div class="cap-extra">${extraParts.join('')}</div>` : ''}
    </div>`;
  }).join('');

  const h = `<div class="cap-root">
    <div class="cap-toolbar">
      <div class="cap-meta">
        <span>Manifest <code>${esc(m.hash || '—')}</code></span>
        <span>·</span>
        <span>Wear: <b>${esc(dev.wear_class || 'medium')}</b></span>
        <span>·</span>
        <span>Tick: ${esc(bud.tick_active_s ?? '—')}s / ${esc(bud.tick_idle_s ?? '—')}s</span>
      </div>
      <div class="cap-acts">
        <button class="btn2 ghost vsm" type="button" id="capRefreshBtn"${C.refreshing ? ' disabled' : ''}>${C.refreshing ? 'Scanning…' : 'Re-scan hardware'}</button>
        <button class="btn2 ghost vsm" type="button" id="capExportBtn">Download Anonymous Report</button>
      </div>
    </div>
    ${safetyNote ? `<div class="cap-safety st-warn" role="note"><svg class="cap-ico" viewBox="0 0 24 24" aria-hidden="true"><path d="M12 3 2.5 20h19L12 3zM12 9v5M12 17h.01"/></svg><span>${esc(safetyNote)}</span></div>` : ''}
    <div class="cap-summary">${summary.map(([k, v, cls]) => `<div class="cap-sum-cell"><span class="cap-sum-k">${esc(k)}</span><b class="cap-sum-v ${cls}">${esc(v)}</b></div>`).join('')}</div>
    <div class="cap-list" role="region" aria-label="Detected capabilities">
      <div class="cap-head"><span>Capability</span><span>Confidence · Source · Latency</span></div>
      ${rows || '<div class="note" style="padding:10px 0">No capabilities reported.</div>'}
    </div>
  </div>`;
  put(el, h);
}

async function load(force = false) {
  if (C.loading && !force) return C.data;
  if (!force && C.loaded && (C.unavailable || (C.data && Date.now() - C.loadedAt < 300000))) return C.data;
  C.loading = true;
  C.err = '';
  try {
    const res = await call('x', 'caps');
    if (res && typeof res === 'object' && res.caps && res.ui) {
      C.data = res;
      C.unavailable = false;
      C.loaded = true;
      C.loadedAt = Date.now();
      apply();
      if ($('v-settings') && $('v-settings').classList && $('v-settings').classList.contains('on')) draw();
    } else {
      C.unavailable = true;
      C.loaded = true;
    }
  } catch (f) {
    if (f && f.kind === 'auth') {
      C.loaded = false;
    } else {
      C.unavailable = true;
      C.loaded = true;
      C.err = (f && f.code) || 'unavailable';
    }
  } finally {
    C.loading = false;
  }
  return C.data;
}

async function refresh() {
  if (C.refreshing) return C.data;
  C.refreshing = true;
  draw();
  try {
    const res = await call('x', 'caps_refresh', {});
    if (res && typeof res === 'object' && res.caps && res.ui) {
      C.data = res;
      C.unavailable = false;
      C.loaded = true;
      C.loadedAt = Date.now();
      C.err = '';
      apply();
      toast('Hardware capabilities re-scanned');
    } else {
      toast('Received invalid capabilities response.', 'bad');
    }
  } catch (f) {
    if (f && f.kind !== 'auth') toast((f && f.detail) || 'Could not re-scan hardware.', 'bad');
  } finally {
    C.refreshing = false;
    draw();
  }
  return C.data;
}

(typeof window !== 'undefined' ? window : globalThis).JIOSPIDOWN_CAPS = { load, apply, draw, refresh, buildAnonReport, _state: C };
})();
