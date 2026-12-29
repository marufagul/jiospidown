/* jiospidown SQM / CAKE Bufferbloat Lab UI (www/sqm.js):
   Renders into #sSqmBody (and #sSqmNote). Exported as window.JSP_SQM = { draw, load, _state }. */
(() => {
const { $, esc, toast } = window.JIOSPIDOWN_KIT;
const { call } = window.JIOSPIDOWN_CALL;

const DEFAULT_PRESETS = [
  { id: 'ipoe_dhcp', label: 'Ethernet / IPoE / 464XLAT', overhead: 22, mpu: 64, autorate_hint: false },
  { id: 'pppoe_vlan', label: 'Fiber PPPoE + VLAN', overhead: 44, mpu: 84, autorate_hint: false },
  { id: 'vdsl_pppoe', label: 'VDSL PPPoE + PTM', overhead: 34, mpu: 64, autorate_hint: false },
  { id: 'cellular_5g', label: '5G / FWA (variable rate)', overhead: 44, mpu: 84, autorate_hint: true },
];

const ERROR_TEXT = {
  sqm_not_installed: 'Install sqm-scripts and kmod-sched-cake on the router first.',
  no_backup: 'No saved snapshot to undo.',
  probe_unreachable: 'Latency target did not answer.',
  bad_ifname: 'Enter a valid interface name (letters, digits, dot, dash, underscore).',
  bad_down_mbps: 'Enter a download speed between 0.1 and 10000 Mbps.',
  bad_up_mbps: 'Enter an upload speed between 0.1 and 10000 Mbps.',
  uci_failed: 'Could not write SQM settings to UCI; previous state restored.',
};

const SQM = {
  data: null,
  draft: null,
  at: 0,
  busy: false,
  action: '',
};

const put = (el, h) => {
  if (el && el.__h !== h) { el.innerHTML = h; el.__h = h; }
};

function presetsOf(s) {
  return (s && Array.isArray(s.presets) && s.presets.length) ? s.presets : DEFAULT_PRESETS;
}

function findPreset(s, id) {
  const list = presetsOf(s);
  return list.find(p => p.id === id) || list[0];
}

function initDraft(s, reset) {
  if (!reset && SQM.draft) return SQM.draft;
  const cfg = (s && s.config) || {};
  const down = s && s.down_mbps != null ? s.down_mbps : (cfg.download ? Math.round(cfg.download / 92) / 10 : '');
  const up = s && s.up_mbps != null ? s.up_mbps : (cfg.upload ? Math.round(cfg.upload / 92) / 10 : '');
  SQM.draft = {
    ifname: (s && s.default_ifname) || cfg.interface || 'wan',
    preset: (s && s.preset) || 'ipoe_dhcp',
    down_mbps: down === '' ? '' : String(down),
    up_mbps: up === '' ? '' : String(up),
    voice_priority: !!(s && s.voice_priority),
    autorate_note: (s && s.autorate_note) || '',
  };
  return SQM.draft;
}

function computePreview(s, d) {
  const dn = Number(d.down_mbps);
  const up = Number(d.up_mbps);
  const preset = findPreset(s, d.preset);
  const factor = preset.autorate_hint ? 0.90 : 0.92;
  const okDn = Number.isFinite(dn) && dn >= 0.1 && dn <= 10000;
  const okUp = Number.isFinite(up) && up >= 0.1 && up <= 10000;
  const voice = !!d.voice_priority;
  return {
    valid: okDn && okUp,
    preset,
    factorPct: Math.round(factor * 100),
    down_kbit: okDn ? Math.floor(dn * 1000 * factor) : null,
    up_kbit: okUp ? Math.floor(up * 1000 * factor) : null,
    script: voice ? 'layer_cake.qos' : 'piece_of_cake.qos',
    diffserv: voice ? 'diffserv4' : 'besteffort',
    eqdisc_opts: voice ? 'diffserv4 nat dual-srchost' : 'besteffort nat dual-srchost',
    iqdisc_opts: voice ? 'diffserv4 nat dual-dsthost ingress' : 'besteffort nat dual-dsthost ingress',
  };
}

function previewMarkup(s, d) {
  const p = computePreview(s, d);
  const rates = p.valid
    ? `<span class="mnum">${esc(p.down_kbit.toLocaleString())} kbit/s down · ${esc(p.up_kbit.toLocaleString())} kbit/s up</span> (${p.factorPct}%)`
    : 'Enter measured download and upload Mbps to compute shaping rates.';
  const opts = `cake · ${p.script} · overhead ${p.preset.overhead} · MPU ${p.preset.mpu} · ${p.diffserv}`;
  const hint = p.preset.autorate_hint
    ? `<div class="note">5G / FWA rate varies with signal. ${s && s.autorate_installed ? 'cake-autorate detected.' : 'Consider pairing with cake-autorate.'}</div>`
    : '';
  return `<div class="note" id="sqmPreviewRates">${rates}</div><div class="note">${esc(opts)}</div>${hint}`;
}

function gradeBadge(last) {
  if (!last || !last.grade) return '<span class="ng-badge">Untested</span>';
  const g = String(last.grade);
  const cls = (g === 'A+' || g === 'A') ? 'ok' : 'st-warn';
  return `<span class="ng-badge ${cls}">Grade ${esc(g)}</span>`;
}

function errMsg(err, fallback) {
  const code = err && (err.code || err.message);
  return (err && err.detail) || ERROR_TEXT[code] || fallback;
}

function updateNote(s) {
  const note = $('sSqmNote');
  if (!note) return;
  if (!s) { note.textContent = 'CAKE queue shaping & bufferbloat check'; return; }
  if (s.companion) { note.textContent = 'Requires router root'; return; }
  if (!s.installed) { note.textContent = 'sqm-scripts not installed'; return; }
  if (s.offload && s.offload.conflict) { note.textContent = 'Offload conflict active'; return; }
  note.textContent = s.enabled ? 'CAKE active on ' + ((s.config && s.config.interface) || s.default_ifname || 'wan') : 'CAKE off';
}

function render() {
  const el = $('sSqmBody');
  if (!el) return;
  const s = SQM.data;
  updateNote(s);
  if (!s) {
    put(el, '<div class="ng-row"><span class="k">SQM / CAKE</span><span class="v note">Loading…</span></div>');
    return;
  }
  if (s.companion) {
    put(el, '<div class="ng-row"><span class="k">SQM / CAKE</span><span class="v note">Requires router root (OpenWrt)</span></div>');
    return;
  }

  const d = initDraft(s, false);
  const off = s.offload || {};
  const last = s.last_test || null;
  const list = presetsOf(s);
  const busy = !!SQM.action;

  const missingBlock = !s.installed ? `
    <div class="ng-row">
      <div class="ng-row-l">
        <b>sqm-scripts is not installed</b>
        <div class="note">${s.install_hint ? `Run on the router: <code>${esc(s.install_hint)}</code>` : (s.firmware === 'vendor' ? 'This firmware does not provide a package manager for SQM packages.' : 'Install sqm-scripts and kmod-sched-cake to enable CAKE shaping.')}</div>
      </div>
      <div class="ng-row-r"><span class="ng-badge st-warn">Missing</span></div>
    </div>` : '';

  const offloadBlock = (off.conflict || off.would_conflict) ? `
    <div class="ng-row">
      <div class="ng-row-l">
        <b class="st-warn">${off.conflict ? 'Offload bypasses CAKE' : 'Offload active'}</b>
        <div class="note">${esc(off.summary || 'Flow offloading or WED bypasses CAKE shaping.')}</div>
        ${off.remediation ? `<div class="note"><code>${esc(off.remediation)}</code></div>` : ''}
      </div>
      <div class="ng-row-r"><span class="ng-badge st-warn">${off.conflict ? 'Conflict' : 'Caution'}</span></div>
    </div>` : '';

  const lastDetail = last
    ? `${esc(last.summary || '')} · idle ${esc(last.idle_ms ?? '—')} ms · burst ${esc(last.loaded_down_ms ?? '—')} ms${last.host ? ` · ${esc(last.host)}` : ''}`
    : 'No latency test run yet.';

  const presetOpts = list.map(p => `<option value="${esc(p.id)}"${p.id === d.preset ? ' selected' : ''}>${esc(p.label)} (ov ${p.overhead}, mpu ${p.mpu})</option>`).join('');

  const curPreset = findPreset(s, d.preset);
  const autorateRow = curPreset.autorate_hint ? `
    <input class="xin" id="sqmAutorateNote" value="${esc(d.autorate_note)}" placeholder="Optional 5G / FWA rate note" maxlength="160">` : '';

  const stateBadge = s.enabled ? '<span class="ng-badge ok">Active</span>' : '<span class="ng-badge">Off</span>';

  put(el, `
    <div class="ng-top">
      <div class="ng-row-r">
        ${gradeBadge(last)}
        ${stateBadge}
      </div>
      <span class="note">${lastDetail}</span>
    </div>
    ${missingBlock}
    ${offloadBlock}
    <div class="ng-form">
      <div class="ng-grid">
        <input class="xin" id="sqmIfname" value="${esc(d.ifname)}" placeholder="WAN interface (e.g. wan)" maxlength="15" aria-label="WAN interface">
        <select class="xin" id="sqmPreset" aria-label="Link overhead preset">${presetOpts}</select>
        <input class="xin" id="sqmDown" type="number" min="0.1" max="10000" step="any" value="${esc(d.down_mbps)}" placeholder="Measured download Mbps" aria-label="Measured download Mbps">
        <input class="xin" id="sqmUp" type="number" min="0.1" max="10000" step="any" value="${esc(d.up_mbps)}" placeholder="Measured upload Mbps" aria-label="Measured upload Mbps">
      </div>
      ${autorateRow}
      <div class="ng-row">
        <div class="ng-row-l">
          <b>Voice Hub / SIP priority</b>
          <div class="note">Uses layer_cake.qos with diffserv4 and dual-srchost / dual-dsthost isolation.</div>
        </div>
        <div class="ng-row-r">
          <label class="sw"><input type="checkbox" id="sqmVoice"${d.voice_priority ? ' checked' : ''} aria-label="Voice Hub SIP priority"><i aria-hidden="true"></i></label>
        </div>
      </div>
      <div id="sqmPreview">${previewMarkup(s, d)}</div>
      <div class="ng-acts">
        <button class="btn2 vsm" id="sqmApply"${(!s.installed || busy) ? ' disabled' : ''}>${SQM.action === 'apply' ? 'Applying…' : 'Apply CAKE'}</button>
        <button class="btn2 ghost vsm" id="sqmProbe"${busy ? ' disabled' : ''}>${SQM.action === 'probe' ? 'Testing…' : 'Run test'}</button>
        ${s.has_backup ? `<button class="btn2 ghost vsm" id="sqmUndo"${busy ? ' disabled' : ''}>${SQM.action === 'undo' ? 'Restoring…' : 'Undo'}</button>` : ''}
        ${s.enabled ? `<button class="btn2 ghost vsm" id="sqmDisable"${busy ? ' disabled' : ''}>${SQM.action === 'disable' ? 'Stopping…' : 'Disable'}</button>` : ''}
      </div>
    </div>
  `);
}

function syncPreviewOnly() {
  const pv = $('sqmPreview');
  if (pv && SQM.data && SQM.draft) pv.innerHTML = previewMarkup(SQM.data, SQM.draft);
}

function readDraftFromDom() {
  if (!SQM.draft) initDraft(SQM.data, true);
  const ifn = $('sqmIfname'), pr = $('sqmPreset'), dn = $('sqmDown'), up = $('sqmUp'), vo = $('sqmVoice'), an = $('sqmAutorateNote');
  if (ifn) SQM.draft.ifname = ifn.value.trim();
  if (pr) SQM.draft.preset = pr.value;
  if (dn) SQM.draft.down_mbps = dn.value.trim();
  if (up) SQM.draft.up_mbps = up.value.trim();
  if (vo) SQM.draft.voice_priority = !!vo.checked;
  if (an) SQM.draft.autorate_note = an.value.trim();
}

function wire() {
  const host = $('sSqmBody');
  if (!host || host.__sqmWired) return;
  host.__sqmWired = true;

  host.addEventListener('input', e => {
    const t = e.target;
    if (!SQM.draft) return;
    if (t.id === 'sqmIfname') SQM.draft.ifname = t.value.trim();
    else if (t.id === 'sqmDown') { SQM.draft.down_mbps = t.value.trim(); syncPreviewOnly(); }
    else if (t.id === 'sqmUp') { SQM.draft.up_mbps = t.value.trim(); syncPreviewOnly(); }
    else if (t.id === 'sqmAutorateNote') SQM.draft.autorate_note = t.value;
  });

  host.addEventListener('change', e => {
    const t = e.target;
    if (!SQM.draft) return;
    if (t.id === 'sqmPreset') {
      SQM.draft.preset = t.value;
      render();
    } else if (t.id === 'sqmVoice') {
      SQM.draft.voice_priority = !!t.checked;
      syncPreviewOnly();
    }
  });

  host.addEventListener('click', async e => {
    const t = e.target;
    if (SQM.action) return;

    if (t.closest('#sqmApply')) {
      readDraftFromDom();
      const d = SQM.draft;
      const dn = Number(d.down_mbps), up = Number(d.up_mbps);
      if (!d.ifname || !/^[A-Za-z0-9._-]{2,15}$/.test(d.ifname)) return toast(ERROR_TEXT.bad_ifname, 'bad');
      if (!Number.isFinite(dn) || dn < 0.1 || dn > 10000) return toast(ERROR_TEXT.bad_down_mbps, 'bad');
      if (!Number.isFinite(up) || up < 0.1 || up > 10000) return toast(ERROR_TEXT.bad_up_mbps, 'bad');
      SQM.action = 'apply'; render();
      try {
        const res = await call('x', 'sqm_apply', {
          ifname: d.ifname,
          down_mbps: dn,
          up_mbps: up,
          preset: d.preset,
          voice_priority: !!d.voice_priority,
          autorate_note: d.autorate_note || '',
        });
        SQM.data = res; initDraft(res, true);
        toast('Applied CAKE shaping');
      } catch (err) {
        toast(errMsg(err, 'Could not apply CAKE shaping'), 'bad');
      } finally {
        SQM.action = ''; render();
      }
    } else if (t.closest('#sqmProbe')) {
      SQM.action = 'probe'; render();
      try {
        const res = await call('x', 'sqm_probe', {});
        if (res && res.grade && SQM.data) {
          SQM.data.last_test = {
            host: res.host,
            idle_ms: res.idle_ms,
            loaded_down_ms: res.loaded_down_ms,
            loaded_up_ms: res.loaded_up_ms,
            grade: res.grade.grade,
            summary: res.grade.summary,
            ts: res.ts,
          };
          toast(`Latency grade ${res.grade.grade} (${res.grade.worst_delta_ms} ms delta)`);
        } else if (res && res.replay) {
          toast('Probe skipped in replay mode');
        } else {
          toast('Latency test finished');
        }
      } catch (err) {
        toast(errMsg(err, 'Latency test failed'), 'bad');
      } finally {
        SQM.action = ''; render();
      }
    } else if (t.closest('#sqmUndo')) {
      SQM.action = 'undo'; render();
      try {
        const res = await call('x', 'sqm_undo', {});
        SQM.data = res; initDraft(res, true);
        toast('Restored previous SQM settings');
      } catch (err) {
        toast(errMsg(err, 'Could not undo SQM settings'), 'bad');
      } finally {
        SQM.action = ''; render();
      }
    } else if (t.closest('#sqmDisable')) {
      SQM.action = 'disable'; render();
      try {
        const res = await call('x', 'sqm_disable', {});
        SQM.data = res; initDraft(res, true);
        toast('Disabled CAKE shaping');
      } catch (err) {
        toast(errMsg(err, 'Could not disable CAKE shaping'), 'bad');
      } finally {
        SQM.action = ''; render();
      }
    }
  });
}

async function load(force) {
  if (SQM.busy && !force) return;
  if (!force && SQM.data && Date.now() - SQM.at < 20000) {
    render(); return;
  }
  SQM.busy = true;
  SQM.at = Date.now();
  try {
    const res = await call('x', 'sqm_status');
    if (res) {
      SQM.data = res;
      if (!SQM.draft || force) initDraft(res, true);
    }
  } catch (err) {
    // Keep prior state or render loading fallback cleanly
  } finally {
    SQM.busy = false;
  }
  render();
}

function draw() {
  wire();
  render();
  load(false);
}

window.JSP_SQM = { draw, load, _state: SQM };
})();
