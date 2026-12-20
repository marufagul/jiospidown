/* jiospidown verified auto-update UI (www/update.js):
   Header update pill, Settings > Updates card, sanitized changelog modal,
   strict SHA-256 / optional usign pre-flight notes, skip version & Update now. */
(() => {
const { $, esc, ago, toast, copyText, ui, saveUI } = window.JIOSPIDOWN_KIT;
const { call } = window.JIOSPIDOWN_CALL;

const put = (id, h) => {
  const el = typeof id === 'string' ? $(id) : id;
  if (el && el.__h !== h) { el.innerHTML = h; el.__h = h; }
};

const U = { data: null, busy: false, lastOk: 0, timer: 0 };

const vcmp = (a, b) => {
  const pa = String(a || '').match(/^(\d+)\.(\d+)\.(\d+)$/);
  const pb = String(b || '').match(/^(\d+)\.(\d+)\.(\d+)$/);
  if (!pa || !pb) return null;
  for (let i = 1; i <= 3; i++) {
    const da = +pa[i], db = +pb[i];
    if (da !== db) return da < db ? -1 : 1;
  }
  return 0;
};

function renderBadge() {
  const b = $('updPill');
  if (!b) return;
  const d = U.data;
  const skip = (ui() && ui().updSkip) || '';
  const show = !!(d && d.available && d.latest && d.latest !== skip);
  b.hidden = !show;
  if (show) b.innerHTML = `<span class="upd-pfx">Update </span><span>${esc(d.latest)}</span>`;
}

function renderCard() {
  const el = $('sUpdBody');
  if (!el) return;
  const d = U.data;
  if (!d) {
    put(el, '<div><span class="k">Version</span><span class="v muted">Checking…</span></div>');
    return;
  }
  const sec = d.security || {};
  const badges = [
    sec.sha256_strict ? 'SHA-256 strict' : '',
    sec.usign_pinned ? 'usign signed' : '',
    sec.verify_before_exec ? 'Verify-before-exec' : '',
    sec.dual_rollback_buffer ? 'Rollback buffer' : '',
  ].filter(Boolean).join(' · ');

  const statusHtml = d.companion
    ? '<span class="muted">Companion mode — update via git pull</span>'
    : d.available
      ? `<b style="color:var(--blue)">v${esc(d.latest)} available</b>`
      : d.status === 'error'
        ? `<span class="red2">Check failed (${esc(d.error || 'offline')})</span>`
        : '<span style="color:var(--green-t,var(--green))">Up to date</span>';

  const job = d.install && d.install.job;
  const jobHtml = job && job.state === 'running'
    ? `<div><span class="k">Install progress</span><span class="v" style="color:var(--blue)">${esc(job.step || 'Installing…')}</span></div>`
    : '';

  put(el, `
    <div><span class="k">Current version</span><span class="v mnum">v${esc(d.current || 'dev')} · ${statusHtml}</span></div>
    <div><span class="k">Verification</span><span class="v note">${esc(badges || 'Standard HTTPS')}</span></div>
    <div><span class="k">Last checked</span><span class="v">${d.checked_at ? ago(d.checked_at) : 'Never'}${d.kind ? ` · ${esc(d.kind)}` : ''}</span></div>
    ${jobHtml}
    <div>
      <span class="k">Actions</span>
      <span class="v" style="display:inline-flex;flex-wrap:wrap;gap:6px;justify-content:flex-end">
        <button class="btn2 ghost" id="updCheckBtn"${U.busy ? ' disabled' : ''}>${U.busy ? 'Checking…' : 'Check now'}</button>
        ${d.available ? `<button class="btn2" id="updOpenBtn">View &amp; update</button>` : ''}
      </span>
    </div>
  `);
  const cb = $('updCheckBtn');
  if (cb) cb.addEventListener('click', checkNow);
  const ob = $('updOpenBtn');
  if (ob) ob.addEventListener('click', openModal);
}

function renderModal() {
  const dlg = $('updDlg'), body = $('updDlgBody');
  if (!dlg || !body || !U.data) return;
  const d = U.data;
  const notes = Array.isArray(d.notes) ? d.notes.slice(0, 3) : [];
  const sec = d.security || {};
  const can = d.install && d.install.can;
  const whyMap = {
    dev: 'Running from source checkout',
    running: 'An update is already running',
    up_to_date: 'Already on the latest release',
    low_tmpfs: 'Insufficient RAM (/tmp) for dual rollback staging',
    companion: 'Companion mode updates via git pull',
  };
  const notesHtml = notes.length
    ? notes.map(r => `<div class="upd-rel"><b>v${esc(r.version)}${r.date ? ` <span class="note">${esc(r.date)}</span>` : ''}</b><ul>${(r.items || []).map(x => `<li>${esc(x)}</li>`).join('')}</ul></div>`).join('')
    : '<p class="note">No changelog entries fetched yet.</p>';

  put(body, `
    <div style="display:flex;align-items:baseline;justify-content:space-between;gap:12px">
      <h2 id="updDlgT" style="margin:0">Update to v${esc(d.latest || d.current)}</h2>
      <span class="note mnum">Current v${esc(d.current)}</span>
    </div>
    <p class="note" style="margin:6px 0 0">Pre-flight checks: ${sec.verify_before_exec ? 'exact 64-hex SHA-256 verification before executing installer' : 'HTTPS'}${sec.usign_pinned ? ', pinned usign signature' : ''}, dual-buffer RAM rollback check.</p>
    <div class="upd-notes">${notesHtml}</div>
    ${!can && d.install && d.install.why ? `<p class="note" style="margin:0">${esc(whyMap[d.install.why] || d.install.why)}</p>` : ''}
    <details class="upd-ssh"><summary class="note" style="cursor:pointer">Manual SSH upgrade command</summary>
      <div style="display:flex;gap:8px;align-items:center;margin-top:6px">
        <code style="flex:1;font-size:12px;word-break:break-all">${esc(d.command || '')}</code>
        <button class="btn2 ghost" type="button" id="updCopyCmd">Copy</button>
      </div>
    </details>
    <div class="dlgb" style="margin-top:12px">
      <button class="btn" type="button" id="updSkipBtn">Skip v${esc(d.latest || '')}</button>
      <button class="btn" type="button" id="updCloseBtn">Close</button>
      ${can ? `<button class="btn pri" type="button" id="updGoBtn">Update now</button>` : ''}
    </div>
  `);

  $('updCloseBtn')?.addEventListener('click', () => dlg.close());
  $('updCopyCmd')?.addEventListener('click', async () => {
    await copyText(d.command || '');
    toast('Copied SSH update command');
  });
  $('updSkipBtn')?.addEventListener('click', () => {
    saveUI({ updSkip: d.latest || '' });
    renderBadge();
    dlg.close();
    toast(`Hidden reminder for v${d.latest}`);
  });
  $('updGoBtn')?.addEventListener('click', async () => {
    try {
      await call('x', 'update_install', {});
      toast('Verified update started — router service will restart briefly');
      dlg.close();
      load(true);
      if (!U.timer) U.timer = setInterval(() => load(true), 3000);
    } catch (e) {
      toast((e && e.detail) || (e && e.code) || 'Could not start update', 'bad');
    }
  });
}

function openModal() {
  const dlg = $('updDlg');
  if (!dlg) return;
  renderModal();
  if (dlg.showModal && !dlg.open) dlg.showModal();
  else dlg.setAttribute('open', '');
}

async function checkNow() {
  U.busy = true;
  renderCard();
  try {
    U.data = await call('x', 'update_check', {});
    U.lastOk = Date.now();
    toast(U.data.available ? `Update v${U.data.latest} available` : 'You are on the latest version');
  } catch (e) {
    toast((e && e.detail) || (e && e.code) || 'Update check failed', 'bad');
  } finally {
    U.busy = false;
    renderBadge();
    renderCard();
  }
}

async function load(force) {
  if (!force && U.data && Date.now() - U.lastOk < 30000) {
    renderBadge(); renderCard(); return;
  }
  try {
    U.data = await call('x', 'update_status');
    U.lastOk = Date.now();
    const job = U.data && U.data.install && U.data.install.job;
    if ((!job || job.state !== 'running') && U.timer) {
      clearInterval(U.timer); U.timer = 0;
    }
  } catch (e) {}
  renderBadge();
  renderCard();
}

function init() {
  const pill = $('updPill');
  if (pill && !pill.__wired) {
    pill.__wired = true;
    pill.addEventListener('click', openModal);
  }
  setTimeout(() => load(false), 1200);
}

if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
else init();

window.JSP_UPDATE = { load, draw: () => load(false), openModal, vcmp, _state: U };
})();
