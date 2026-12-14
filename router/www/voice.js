/* jiospidown Voice page (www/voice.js): HTTPS mic check, dialpad, SIP extensions with QR + manual credentials,
   and call history. Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License. */
(() => {
const { $, esc, toast, copyText } = window.JIOSPIDOWN_KIT;
const { call, say } = window.JIOSPIDOWN_CALL;
const QR = window.JIOSPIDOWN_QR;

const VO = {
  st: null,
  err: '',
  at: 0,
  num: '',
  revealed: null,    // { ext, label, secret }
  showPass: false,
  epMode: 'lan',     // 'lan' | 'vpn'
  busy: false,
  mic: { on: false, lvl: 0, err: '', stream: null, ctx: null, raf: 0 },
  sig: '',
};

const padKeys = [
  ['1', ''], ['2', 'ABC'], ['3', 'DEF'],
  ['4', 'GHI'], ['5', 'JKL'], ['6', 'MNO'],
  ['7', 'PQRS'], ['8', 'TUV'], ['9', 'WXYZ'],
  ['*', ''], ['0', '+'], ['#', ''],
];

function cleanPhone(v) {
  return String(v || '').replace(/[^\d+*# -]/g, '').slice(0, 24);
}

function httpsUrl(port) {
  const p = port || 9443;
  const h = location.hostname;
  return `https://${h}:${p}/voice`;
}

function gwSummary(st) {
  const g = (st && st.gateway) || {};
  if (g.core) return ['ok', 'Voice core ready'];
  if (g.juice) return ['ok', 'Jio JUICE gateway detected (:5068)'];
  if (g.sip_ready) return ['ok', 'SIP port active'];
  return ['off', 'Local intercom / SIP config mode'];
}

function toneFor(digit) {
  const MAP = {
    '1': [697, 1209], '2': [697, 1336], '3': [697, 1477],
    '4': [770, 1209], '5': [770, 1336], '6': [770, 1477],
    '7': [852, 1209], '8': [852, 1336], '9': [852, 1477],
    '*': [941, 1209], '0': [941, 1336], '#': [941, 1477],
  };
  const f = MAP[digit]; if (!f) return;
  try {
    const AC = window.AudioContext || window.webkitAudioContext; if (!AC) return;
    const ac = new AC(), o1 = ac.createOscillator(), o2 = ac.createOscillator(), g = ac.createGain();
    o1.frequency.value = f[0]; o2.frequency.value = f[1]; g.gain.value = 0.04;
    o1.connect(g); o2.connect(g); g.connect(ac.destination);
    o1.start(); o2.start();
    setTimeout(() => { o1.stop(); o2.stop(); ac.close().catch(() => {}); }, 90);
  } catch (e) {}
}

function stopMic() {
  if (VO.mic.raf) cancelAnimationFrame(VO.mic.raf);
  VO.mic.raf = 0;
  if (VO.mic.stream) VO.mic.stream.getTracks().forEach(t => t.stop());
  VO.mic.stream = null;
  if (VO.mic.ctx) VO.mic.ctx.close().catch(() => {});
  VO.mic.ctx = null;
  VO.mic.on = false; VO.mic.lvl = 0;
}

async function toggleMic() {
  if (VO.mic.on) { stopMic(); return paint(true); }
  VO.mic.err = '';
  if (!window.isSecureContext || !navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
    VO.mic.err = 'Open the HTTPS address to let the browser use your microphone.';
    return paint(true);
  }
  try {
    const stream = await navigator.mediaDevices.getUserMedia({ audio: true });
    const AC = window.AudioContext || window.webkitAudioContext;
    const ctx = new AC();
    const src = ctx.createMediaStreamSource(stream);
    const an = ctx.createAnalyser(); an.fftSize = 256;
    src.connect(an);
    const buf = new Uint8Array(an.frequencyBinCount);
    VO.mic.stream = stream; VO.mic.ctx = ctx; VO.mic.on = true;
    const tick = () => {
      if (!VO.mic.on) return;
      an.getByteTimeDomainData(buf);
      let peak = 0;
      for (let i = 0; i < buf.length; i++) { const d = Math.abs(buf[i] - 128); if (d > peak) peak = d; }
      VO.mic.lvl = Math.min(100, Math.round((peak / 64) * 100));
      const bar = $('voMicFill'); if (bar) bar.style.width = VO.mic.lvl + '%';
      VO.mic.raf = requestAnimationFrame(tick);
    };
    tick();
    paint(true);
  } catch (e) {
    VO.mic.err = e && e.name === 'NotAllowedError'
      ? 'Microphone permission was blocked in browser settings.'
      : 'No working microphone was found on this device.';
    paint(true);
  }
}

function activeCreds(st, rev) {
  const hosts = (st && st.hosts) || {};
  const prefs = (st && st.prefs) || {};
  const useVpn = VO.epMode === 'vpn' && hosts.vpn;
  const server = (useVpn ? hosts.vpn : hosts.lan) || location.hostname || '192.168.1.1';
  const port = prefs.sip_port || 5060;
  const transport = (prefs.transport || 'udp').toUpperCase();
  const ext = rev.ext;
  const pass = rev.secret || '';
  const sipUri = `sip:${ext}:${encodeURIComponent(pass)}@${server}:${port};transport=${transport.toLowerCase()}`;
  const textBlock = [
    `# SIP Credentials — Provisioned by jiospidown (marufagul)`,
    `Account Label: ${rev.label || ext}`,
    `Server / Domain: ${server}`,
    `Port: ${port}`,
    `Transport: ${transport}`,
    `Username: ${ext}`,
    `Auth ID: ${ext}`,
    `Password: ${pass}`,
    `Route: ${useVpn ? 'Home WireGuard VPN' : 'Home Wi-Fi / LAN'}`,
  ].join('\n');
  return { server, port, transport, ext, pass, sipUri, textBlock, useVpn, hasVpn: !!hosts.vpn };
}

function credRow(label, value, id, mask = false, canShow = false) {
  const disp = mask && !VO.showPass ? '••••••••••••••••' : esc(value);
  return `<div>
    <span class="k">${esc(label)}</span>
    <span class="v">
      <code class="mono ${mask ? 'sen' : ''}" id="${id}">${disp}</code>
      ${canShow ? `<button class="btn2 ghost vsm" type="button" data-vact="toggle-pass">${VO.showPass ? 'Hide' : 'Show'}</button>` : ''}
      <button class="btn2 ghost vsm" type="button" data-vcopy="${esc(value)}" data-vlabel="${esc(label)}">Copy</button>
    </span>
  </div>`;
}

function paintCredBox(st) {
  const r = VO.revealed; if (!r) return '';
  const c = activeCreds(st, r);
  const qrHtml = QR ? QR.svg(c.sipUri, 168, `SIP extension ${c.ext} QR code`) : '';
  return `<div class="vocred" id="voCredBox">
    <div class="vocred-h">
      <div>
        <h3>Setup for ${esc(r.label || ('Extension ' + c.ext))}</h3>
        <p class="note">Scan the QR code in Linphone / Zoiper Free, or enter these SIP fields manually.</p>
      </div>
      <div class="vocred-acts">
        ${c.hasVpn ? `<span class="seg2" role="group" aria-label="Network address">
          <button type="button" data-vep="lan" aria-pressed="${!c.useVpn}">Home LAN</button>
          <button type="button" data-vep="vpn" aria-pressed="${c.useVpn}">WireGuard VPN</button>
        </span>` : ''}
        <button type="button" class="btn2 ghost vsm" data-vact="hide-cred">Close</button>
      </div>
    </div>
    <div class="vocred-grid">
      <div class="voqr-wrap">
        ${qrHtml}
        <small class="note">Works with Linphone, Zoiper Free, MicroSIP, or built-in SIP dialers.</small>
      </div>
      <div class="kv vocred-kv">
        ${credRow('Server / Domain', c.server, 'vcSrv')}
        ${credRow('Port', String(c.port), 'vcPort')}
        ${credRow('Transport', c.transport, 'vcTr')}
        ${credRow('Username', c.ext, 'vcUsr')}
        ${credRow('Auth ID', c.ext, 'vcAuth')}
        ${credRow('Password', c.pass, 'vcPwd', true, true)}
        <div class="vocred-all">
          <button type="button" class="btn2" data-vcopy="${esc(c.textBlock)}" data-vlabel="All SIP credentials">Copy all credentials</button>
        </div>
      </div>
    </div>
  </div>`;
}

function paint(force) {
  const el = $('voiceBody'); if (!el || !$('v-voice').classList.contains('on')) return;
  const sig = JSON.stringify([VO.st, VO.err, VO.revealed, VO.showPass, VO.epMode, VO.busy, VO.mic.on, VO.mic.err]);
  if (!force && sig === VO.sig) return;
  VO.sig = sig;

  const focused = document.activeElement && el.contains(document.activeElement) ? document.activeElement.id : null;
  const keepNum = $('voNum') ? $('voNum').value : VO.num;
  const keepExt = $('voNewExt') ? $('voNewExt').value : '';
  const keepLbl = $('voNewLbl') ? $('voNewLbl').value : '';

  if (!VO.st) {
    el.innerHTML = VO.err
      ? `<div class="card2"><div class="wait"><div class="xbig">Voice settings didn't load</div><div class="sub">${esc(VO.err)}</div></div></div>`
      : `<div class="card2"><div class="wait"><div class="sub">Loading…</div></div></div>`;
    return;
  }

  const st = VO.st;
  const https = st.https || {};
  const prefs = st.prefs || {};
  const exts = Array.isArray(st.extensions) ? st.extensions : [];
  const calls = Array.isArray(st.calls) ? st.calls : [];
  const [gk, gt] = gwSummary(st);
  const secure = window.isSecureContext && navigator.mediaDevices && navigator.mediaDevices.getUserMedia;

  const micBanner = !secure
    ? `<div class="inset xr act lv-warn" role="status">
        <div>
          <b>Browser microphone needs HTTPS</b>
          <small>${https.listening
            ? `Open the router's secure address on port ${https.port} to test or use your microphone.`
            : 'Enable HTTPS on port ' + (https.port || 9443) + ' in router settings to unlock browser microphone access.'}</small>
        </div>
        ${https.listening ? `<a class="btn2" href="${esc(httpsUrl(https.port))}">Open HTTPS :${esc(String(https.port))}</a>` : ''}
      </div>`
    : `<div class="vomic">
        <div class="vomic-top">
          <span><b>Microphone</b> <small class="dim">${VO.mic.on ? 'Listening live' : 'Ready on HTTPS'}</small></span>
          <button type="button" class="btn2 ghost vsm" id="voMicBtn" data-vact="mic">${VO.mic.on ? 'Stop test' : 'Test mic'}</button>
        </div>
        <div class="bar"><b id="voMicFill" style="width:${VO.mic.lvl}%"></b></div>
        ${VO.mic.err ? `<p class="red2">${esc(VO.mic.err)}</p>` : ''}
      </div>`;

  const dialSide = `<div class="side">
    <div class="card2">
      <div class="th"><h2>Voice &amp; Dialer</h2><div class="r"><span class="rpill">${esc(gt)}</span></div></div>
      ${micBanner}
      <div class="vodial">
        <div class="voinput-row">
          <input class="xin sen mono" id="voNum" type="tel" inputmode="tel" autocomplete="off" spellcheck="false" placeholder="Enter phone or extension" aria-label="Phone number" value="${esc(keepNum)}">
          <button type="button" class="btn2 ghost vsm" data-vact="bksp" aria-label="Backspace">Del</button>
        </div>
        <div class="vopad" role="group" aria-label="Dial pad">
          ${padKeys.map(([d, sub]) => `<button type="button" class="vokey" data-vd="${esc(d)}"><b>${esc(d)}</b>${sub ? `<small>${sub}</small>` : ''}</button>`).join('')}
        </div>
        <div class="vobar">
          <button type="button" class="btn2" data-vact="dial" ${st.gateway && st.gateway.core ? '' : 'disabled'}>Call from browser</button>
          <button type="button" class="btn2 ghost" data-vact="clear">Clear</button>
        </div>
        ${!(st.gateway && st.gateway.core) ? `<p class="note">Browser-to-PSTN audio bridge installs separately; SIP extensions on the right work immediately with Linphone, Zoiper Free, or MicroSIP.</p>` : ''}
      </div>
    </div>

    <div class="card2">
      <div class="th"><h2>Gateway settings</h2></div>
      <form class="voprefs" id="voPrefsForm" novalidate>
        <div class="voform-grid">
          <label><span>SIP port</span><input class="xin" id="voPort" type="number" min="1024" max="65535" value="${esc(String(prefs.sip_port || 5060))}"></label>
          <label><span>Transport</span>
            <select class="xin" id="voTrans">
              <option value="udp"${prefs.transport === 'udp' ? ' selected' : ''}>UDP</option>
              <option value="tcp"${prefs.transport === 'tcp' ? ' selected' : ''}>TCP</option>
              <option value="tls"${prefs.transport === 'tls' ? ' selected' : ''}>TLS</option>
            </select>
          </label>
        </div>
        <label class="vofl"><span>Custom host / DDNS (optional)</span><input class="xin" id="voHost" type="text" autocomplete="off" spellcheck="false" placeholder="${esc((st.hosts && st.hosts.lan) || '192.168.1.1')}" value="${esc(prefs.gateway_host || '')}"></label>
        <div class="vobar"><button type="submit" class="btn2 ghost" ${VO.busy ? 'disabled' : ''}>Save settings</button></div>
      </form>
      <p class="note vofoot">Voice &amp; provisioning module by <b>marufagul</b> · Personal, Non-Commercial License.</p>
    </div>
  </div>`;

  const extRows = exts.length
    ? `<ul class="rows">${exts.map(e => `<li class="voext">
        <span class="who"><code class="mono sen">${esc(e.ext)}</code><span><b>${esc(e.label || 'SIP device')}</b></span></span>
        <span class="voext-acts">
          <button type="button" class="btn2 ghost vsm" data-vact="reveal" data-vext="${esc(e.ext)}">QR &amp; credentials</button>
          <button type="button" class="btn2 ghost dng vsm" data-vact="del-ext" data-vext="${esc(e.ext)}">Remove</button>
        </span>
      </li>`).join('')}</ul>`
    : `<div class="nod">No SIP extensions yet. Add one above to generate a QR code and manual login fields.</div>`;

  const callRows = calls.length
    ? `<div class="tblwrap"><table class="t-mid"><thead><tr><th>Time</th><th>Direction</th><th>Number</th><th>Device</th><th class="r">Duration</th><th>Status</th></tr></thead><tbody>
        ${calls.slice(0, 50).map(c => `<tr>
          <td>${esc(c.time || '—')}</td>
          <td>${esc(c.direction || '—')}</td>
          <td class="sen">${esc(c.remote || '—')}</td>
          <td>${esc(c.ext || '—')}</td>
          <td class="r">${c.duration != null ? esc(String(c.duration)) + 's' : '—'}</td>
          <td><span class="tag">${esc(c.status || 'logged')}</span></td>
        </tr>`).join('')}
      </tbody></table></div>`
    : `<div class="nod">No calls logged yet. Call logs and recordings appear here once calls are placed.</div>`;

  const rightMain = `<div class="mainc">
    <div class="card2">
      <div class="th"><h2>SIP extensions &amp; softphone setup</h2><span class="note">Connect Linphone, Zoiper Free, or MicroSIP over Wi-Fi or WireGuard VPN</span></div>
      <form class="voext-add" id="voExtForm" novalidate>
        <input class="xin" id="voNewExt" type="text" inputmode="numeric" pattern="[0-9]{3,5}" maxlength="5" placeholder="Ext (e.g. 101)" aria-label="Extension number" value="${esc(keepExt)}">
        <input class="xin" id="voNewLbl" type="text" maxlength="32" placeholder="Device label (e.g. Pixel 8)" aria-label="Device label" value="${esc(keepLbl)}">
        <button type="submit" class="btn2" ${VO.busy ? 'disabled' : ''}>Create extension</button>
      </form>
      ${extRows}
      ${paintCredBox(st)}
    </div>

    <div class="card2">
      <div class="th"><h2>Call history</h2><div class="r"><button type="button" class="btn2 ghost vsm" data-vact="refresh">Refresh</button></div></div>
      ${callRows}
    </div>
  </div>`;

  el.innerHTML = `<div class="fw lr" data-gk="${gk}">${dialSide}${rightMain}</div>`;
  if (focused && $(focused)) $(focused).focus();
}

async function load(force) {
  try {
    VO.st = await call('x', 'voice_status');
    VO.err = '';
    VO.at = Date.now();
  } catch (f) {
    VO.err = say(f) || 'Could not load voice status.';
  }
  paint(force);
}

function draw() {
  paint();
  if (!VO.st || Date.now() - VO.at > 15000) load(true);
}

document.addEventListener('click', async e => {
  const t = e.target; if (!t.closest || !t.closest('#voiceBody')) return;
  const kp = t.closest('[data-vd]');
  if (kp) {
    const inp = $('voNum'); if (!inp) return;
    const d = kp.dataset.vd;
    VO.num = cleanPhone(inp.value + d);
    inp.value = VO.num;
    toneFor(d);
    return inp.focus();
  }
  const ep = t.closest('[data-vep]');
  if (ep) { VO.epMode = ep.dataset.vep; return paint(true); }
  const cp = t.closest('[data-vcopy]');
  if (cp) return copyText(cp.dataset.vcopy, `${cp.dataset.vlabel || 'Value'} copied`);

  const act = t.closest('[data-vact]'); if (!act) return;
  const a = act.dataset.vact;
  if (a === 'bksp') { const inp = $('voNum'); if (inp) { VO.num = inp.value = inp.value.slice(0, -1); inp.focus(); } return; }
  if (a === 'clear') { const inp = $('voNum'); if (inp) { VO.num = inp.value = ''; inp.focus(); } return; }
  if (a === 'mic') return toggleMic();
  if (a === 'refresh') return load(true);
  if (a === 'hide-cred') { VO.revealed = null; VO.showPass = false; return paint(true); }
  if (a === 'toggle-pass') { VO.showPass = !VO.showPass; return paint(true); }

  if (a === 'reveal') {
    const ext = act.dataset.vext;
    VO.busy = true; paint(true);
    try {
      const r = await call('x', 'voice_ext_reveal', { ext });
      VO.revealed = r.extension || null;
      VO.showPass = false;
    } catch (f) { toast(say(f) || 'Could not load extension credentials.', 'bad'); }
    finally { VO.busy = false; paint(true); }
  }

  if (a === 'del-ext') {
    const ext = act.dataset.vext;
    VO.busy = true; paint(true);
    try {
      await call('x', 'voice_ext_del', { ext });
      if (VO.revealed && VO.revealed.ext === ext) VO.revealed = null;
      toast(`Removed extension ${ext}`);
      await load(true);
    } catch (f) { toast(say(f) || 'Could not remove extension.', 'bad'); }
    finally { VO.busy = false; paint(true); }
  }
});

document.addEventListener('submit', async e => {
  const f = e.target;
  if (f.id === 'voExtForm') {
    e.preventDefault();
    const ext = ($('voNewExt')?.value || '').trim();
    const label = ($('voNewLbl')?.value || '').trim();
    if (!/^\d{3,5}$/.test(ext)) { toast('Enter a 3 to 5 digit extension (e.g. 101).', 'bad'); return $('voNewExt')?.focus(); }
    VO.busy = true; paint(true);
    try {
      const r = await call('x', 'voice_ext_add', { ext, ...(label ? { label } : {}) });
      VO.revealed = r.extension || null;
      VO.showPass = true;
      if ($('voNewExt')) $('voNewExt').value = '';
      if ($('voNewLbl')) $('voNewLbl').value = '';
      toast(`Extension ${ext} created`);
      await load(true);
    } catch (err) {
      toast(say(err, { exists: 'That extension already exists.', limit: 'Extension limit reached.' }) || 'Could not create extension.', 'bad');
    } finally { VO.busy = false; paint(true); }
  }

  if (f.id === 'voPrefsForm') {
    e.preventDefault();
    const sip_port = Number($('voPort')?.value || 5060);
    const transport = $('voTrans')?.value || 'udp';
    const gateway_host = ($('voHost')?.value || '').trim();
    VO.busy = true; paint(true);
    try {
      await call('x', 'voice_prefs', { sip_port, transport, gateway_host });
      toast('Saved voice gateway settings');
      await load(true);
    } catch (err) {
      toast(say(err) || 'Could not save voice settings.', 'bad');
    } finally { VO.busy = false; paint(true); }
  }
});

document.addEventListener('input', e => {
  if (e.target && e.target.id === 'voNum') VO.num = cleanPhone(e.target.value);
});

window.JSP_VOICE = { draw, cleanPhone, activeCreds, stopMic, data: () => VO.st };
})();
