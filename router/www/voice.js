/* jiospidown Voice page (www/voice.js): HTTPS mic check, live AudioWorklet WSS calling, SIP extensions
   with QR + manual credentials, upstream Jio/SIP trunk setup, and call history.
   Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License. */
(() => {
const { $, esc, toast, copyText, ago } = window.JIOSPIDOWN_KIT;
const { call, say } = window.JIOSPIDOWN_CALL;
const QR = window.JIOSPIDOWN_QR;

const VO = {
  st: null,
  err: '',
  at: 0,
  num: '',
  revealed: null,
  showPass: false,
  epMode: 'lan',
  busy: false,
  mic: { on: false, lvl: 0, err: '', stream: null, ctx: null, raf: 0 },
  ws: null,
  wsOk: false,
  call: { state: 'idle', dir: '', remote: '', ext: '', muted: false, ai_handled: false, recording: false, dur: 0, timer: 0, since: 0 },
  audio: { ctx: null, stream: null, worklet: null, proc: null, playNext: 0 },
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

function fmtDur(s) {
  const n = Math.max(0, Math.floor(Number(s) || 0));
  const m = Math.floor(n / 60), r = n % 60;
  return `${String(m).padStart(2, '0')}:${String(r).padStart(2, '0')}`;
}

function resampleTo16k(floatBuf, inRate) {
  if (!floatBuf || !floatBuf.length || !inRate) return new Int16Array(0);
  if (inRate === 16000) {
    const out = new Int16Array(floatBuf.length);
    for (let i = 0; i < floatBuf.length; i++) {
      const s = Math.max(-1, Math.min(1, floatBuf[i]));
      out[i] = s < 0 ? Math.round(s * 32768) : Math.round(s * 32767);
    }
    return out;
  }
  const ratio = inRate / 16000;
  const outLen = Math.max(1, Math.floor(floatBuf.length / ratio));
  const out = new Int16Array(outLen);
  for (let i = 0; i < outLen; i++) {
    const pos = i * ratio;
    const idx = Math.floor(pos), frac = pos - idx;
    const a = floatBuf[idx] || 0;
    const b = floatBuf[Math.min(idx + 1, floatBuf.length - 1)] || a;
    const v = Math.max(-1, Math.min(1, a + (b - a) * frac));
    out[i] = v < 0 ? Math.round(v * 32768) : Math.round(v * 32767);
  }
  return out;
}

function httpsUrl(port) {
  return `https://${location.hostname}:${port || 9443}/voice`;
}

function gwSummary(st) {
  const g = (st && st.gateway) || {};
  const c = (st && st.core) || {};
  if (c.running && c.trunk && c.trunk.registered) return ['ok', `Engine + ${c.trunk.mode.toUpperCase()} online`];
  if (c.running) return ['ok', 'Voice core online'];
  if (g.juice) return ['ok', 'Jio JUICE gateway (:5068)'];
  if (g.core_installed || g.core) return ['warn', 'Voice core stopped'];
  if (g.sip_ready) return ['ok', 'SIP port active'];
  return ['off', 'SIP provisioning mode'];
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
    const stream = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true } });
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

// Inline AudioWorklet processor capturing 16 kHz mono Int16 in 320-sample (20 ms) frames
const WORKLET_CODE = `
class JvcCapture extends AudioWorkletProcessor {
  constructor(opts) {
    super();
    this.ratio = sampleRate / 16000;
    this.frac = 0;
    this.last = 0;
    this.buf = new Int16Array(320);
    this.pos = 0;
  }
  process(inputs) {
    const ch = inputs && inputs[0] && inputs[0][0];
    if (!ch) return true;
    while (this.frac < ch.length) {
      const idx = Math.floor(this.frac), f = this.frac - idx;
      const a = idx >= 0 ? ch[idx] : this.last;
      const b = idx + 1 < ch.length ? ch[idx + 1] : a;
      const s = Math.max(-1, Math.min(1, a + (b - a) * f));
      this.buf[this.pos++] = s < 0 ? (s * 32768) | 0 : (s * 32767) | 0;
      if (this.pos >= 320) {
        const send = this.buf;
        this.buf = new Int16Array(320);
        this.pos = 0;
        this.port.postMessage(send.buffer, [send.buffer]);
      }
      this.frac += this.ratio;
    }
    this.frac -= ch.length;
    this.last = ch[ch.length - 1] || 0;
    return true;
  }
}
registerProcessor('jvc-capture', JvcCapture);
`;

function stopCallAudio() {
  if (VO.call.timer) { clearInterval(VO.call.timer); VO.call.timer = 0; }
  if (VO.audio.worklet) { try { VO.audio.worklet.disconnect(); } catch (e) {} VO.audio.worklet = null; }
  if (VO.audio.proc) { try { VO.audio.proc.disconnect(); } catch (e) {} VO.audio.proc = null; }
  if (VO.audio.stream) VO.audio.stream.getTracks().forEach(t => t.stop());
  VO.audio.stream = null;
  if (VO.audio.ctx) VO.audio.ctx.close().catch(() => {});
  VO.audio.ctx = null;
  VO.audio.playNext = 0;
}

async function startCallAudio() {
  if (VO.audio.ctx) return true;
  if (!window.isSecureContext || !navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
    toast('Open HTTPS :' + ((VO.st && VO.st.https && VO.st.https.port) || 9443) + ' for live call audio', 'bad');
    return false;
  }
  stopMic();
  try {
    const stream = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true } });
    const AC = window.AudioContext || window.webkitAudioContext;
    const ctx = new AC();
    if (ctx.state === 'suspended') await ctx.resume();
    const src = ctx.createMediaStreamSource(stream);
    const sendFrame = buf => {
      if (VO.ws && VO.ws.readyState === 1 && VO.call.state === 'active' && !VO.call.muted) VO.ws.send(buf);
    };
    if (ctx.audioWorklet) {
      const url = URL.createObjectURL(new Blob([WORKLET_CODE], { type: 'application/javascript' }));
      await ctx.audioWorklet.addModule(url);
      URL.revokeObjectURL(url);
      const node = new AudioWorkletNode(ctx, 'jvc-capture');
      node.port.onmessage = ev => sendFrame(ev.data);
      src.connect(node);
      node.connect(ctx.destination); // silent pass to keep graph active without feedback because output=0 channels
      VO.audio.worklet = node;
    } else {
      const sp = ctx.createScriptProcessor(1024, 1, 1);
      let acc = [];
      sp.onaudioprocess = ev => {
        const pcm = resampleTo16k(ev.inputBuffer.getChannelData(0), ctx.sampleRate);
        for (let i = 0; i < pcm.length; i++) acc.push(pcm[i]);
        while (acc.length >= 320) {
          const out = new Int16Array(acc.splice(0, 320));
          sendFrame(out.buffer);
        }
      };
      src.connect(sp);
      sp.connect(ctx.destination);
      VO.audio.proc = sp;
    }
    VO.audio.stream = stream;
    VO.audio.ctx = ctx;
    VO.audio.playNext = ctx.currentTime + 0.04;
    return true;
  } catch (e) {
    toast('Microphone error: ' + (e.message || 'blocked'), 'bad');
    return false;
  }
}

function playIncomingPcm(abuf) {
  const ctx = VO.audio.ctx;
  if (!ctx) return;
  const i16 = new Int16Array(abuf);
  if (!i16.length) return;
  const buf = ctx.createBuffer(1, i16.length, 16000);
  const f32 = buf.getChannelData(0);
  for (let i = 0; i < i16.length; i++) f32[i] = i16[i] / 32768;
  const src = ctx.createBufferSource();
  src.buffer = buf;
  src.connect(ctx.destination);
  const now = ctx.currentTime;
  if (VO.audio.playNext < now || VO.audio.playNext > now + 0.35) VO.audio.playNext = now + 0.02;
  src.start(VO.audio.playNext);
  VO.audio.playNext += buf.duration;
}

function connectWs() {
  const st = VO.st;
  const c = st && st.core;
  if (!window.isSecureContext || !c || !c.running || !c.ws_port || !c.ws_token) return;
  if (VO.ws && (VO.ws.readyState === 0 || VO.ws.readyState === 1)) return;
  try {
    const ws = new WebSocket(`wss://${location.hostname}:${c.ws_port}/?token=${encodeURIComponent(c.ws_token)}`);
    ws.binaryType = 'arraybuffer';
    ws.onopen = () => {
      VO.wsOk = true;
      ws.send(JSON.stringify({ type: 'hello' }));
      paint(true);
    };
    ws.onmessage = async ev => {
      if (ev.data instanceof ArrayBuffer) {
        playIncomingPcm(ev.data);
        return;
      }
      try {
        const msg = JSON.parse(ev.data);
        if (msg.type === 'status' && msg.call) {
          const prev = VO.call.state;
          VO.call.state = msg.call.state || 'idle';
          VO.call.dir = msg.call.dir || '';
          VO.call.remote = msg.call.remote || '';
          VO.call.muted = !!msg.call.muted;
          VO.call.ai_handled = !!msg.call.ai_handled;
          VO.call.recording = !!msg.call.recording;
          VO.call.dur = Number(msg.call.dur || 0);
          if (VO.call.state === 'active' && prev !== 'active') {
            VO.call.since = Date.now() - VO.call.dur * 1000;
            if (!VO.call.timer) VO.call.timer = setInterval(() => {
              const d = $('voCallDur');
              if (d && VO.call.state === 'active') d.textContent = fmtDur((Date.now() - VO.call.since) / 1000);
            }, 500);
            await startCallAudio();
          }
          if (VO.call.state === 'idle' && prev !== 'idle') {
            stopCallAudio();
            load(true);
          }
          paint(true);
        } else if (msg.type === 'error' && msg.message) {
          toast(msg.message, 'bad');
        }
      } catch (e) {}
    };
    ws.onclose = () => { VO.ws = null; VO.wsOk = false; stopCallAudio(); paint(true); };
    ws.onerror = () => { VO.wsOk = false; };
    VO.ws = ws;
  } catch (e) {}
}

function sendWs(obj) {
  if (VO.ws && VO.ws.readyState === 1) {
    VO.ws.send(JSON.stringify(obj));
    return true;
  }
  return false;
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

function paintCallBanner(st) {
  const c = VO.call;
  const cs = c.state || 'idle';
  if (cs === 'idle') return '';
  const dur = fmtDur(c.since ? (Date.now() - c.since) / 1000 : c.dur);
  const incoming = cs === 'ringing' && c.dir === 'in';
  const canTakeOver = incoming || (cs === 'active' && c.ai_handled && !VO.audio.ctx);
  return `<div class="vocall ${incoming ? 'in' : ''}">
    <div class="vocall-top">
      <div>
        <b>${incoming ? 'Incoming call' : cs === 'ringing' ? 'Ringing…' : c.ai_handled ? 'AI handling call' : 'In call'}</b>
        <div class="mono sen">${esc(c.remote || 'Unknown')}</div>
      </div>
      <div class="voplay">
        ${c.recording ? '<span class="tag ok">REC</span>' : ''}
        <code class="mono" id="voCallDur">${esc(dur)}</code>
      </div>
    </div>
    <div class="vobar">
      ${canTakeOver ? `<button type="button" class="btn2" data-vact="answer">${cs === 'active' ? 'Take over call' : 'Answer'}</button>` : ''}
      ${cs === 'active' && !canTakeOver ? `<button type="button" class="btn2 ghost" data-vact="mute">${c.muted ? 'Unmute' : 'Mute'}</button>` : ''}
      <button type="button" class="btn2 ghost dng" data-vact="hangup">${incoming ? 'Decline' : 'Hang up'}</button>
    </div>
  </div>`;
}

function paint(force) {
  const el = $('voiceBody'); if (!el || !$('v-voice').classList.contains('on')) return;
  const sig = JSON.stringify([VO.st, VO.err, VO.revealed, VO.showPass, VO.epMode, VO.busy, VO.mic.on, VO.mic.err, VO.wsOk, VO.call.state, VO.call.muted, VO.call.ai_handled, VO.call.recording, VO.call.remote]);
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
  const core = st.core || {};
  const trk = st.trunk || {};
  const ai = st.ai || {};
  const rec = st.record || {};
  const wh = st.webhook || {};
  const exts = Array.isArray(st.extensions) ? st.extensions : [];
  const calls = Array.isArray(st.calls) ? st.calls : [];
  const onlineSet = new Set((core.registered_exts || []).map(x => String(x.ext)));
  const [gk, gt] = gwSummary(st);
  const secure = window.isSecureContext && navigator.mediaDevices && navigator.mediaDevices.getUserMedia;
  const canCall = !!(secure && core.running && VO.wsOk);

  const micBanner = !secure
    ? `<div class="inset xr act lv-warn" role="status">
        <div>
          <b>Browser microphone needs HTTPS</b>
          <small>${https.listening
            ? `Open the router's secure address on port ${https.port} to call from your browser.`
            : 'Enable HTTPS on port ' + (https.port || 9443) + ' in router settings to unlock browser calls.'}</small>
        </div>
        ${https.listening ? `<a class="btn2" href="${esc(httpsUrl(https.port))}">Open HTTPS :${esc(String(https.port))}</a>` : ''}
      </div>`
    : `<div class="vomic">
        <div class="vomic-top">
          <span><b>Microphone &amp; WebRTC</b> <small class="dim">${VO.wsOk ? 'WSS audio linked' : core.running ? 'Connecting WSS…' : 'Ready on HTTPS'}</small></span>
          <button type="button" class="btn2 ghost vsm" id="voMicBtn" data-vact="mic">${VO.mic.on ? 'Stop test' : 'Test mic'}</button>
        </div>
        <div class="bar"><b id="voMicFill" style="width:${VO.mic.lvl}%"></b></div>
        ${VO.mic.err ? `<p class="red2">${esc(VO.mic.err)}</p>` : ''}
      </div>`;

  const engineAction = (st.gateway && st.gateway.core_installed && !core.running)
    ? `<div class="inset xr act lv-warn"><div><b>Voice Core installed but stopped</b><small>Start jio-voice-core for browser calling &amp; SIP registrar.</small></div><button type="button" class="btn2 vsm" data-vact="core-start" ${VO.busy ? 'disabled' : ''}>Start engine</button></div>`
    : (!(st.gateway && st.gateway.core_installed)
      ? `<p class="note">Install the optional <code>jio-voice-core</code> engine (<code>jiospidown voice install</code>, ~1.9 MB) for browser calling &amp; local SIP bridging; extensions on the right work immediately with Asterisk / Linphone / Zoiper.</p>`
      : '');

  const dialSide = `<div class="side">
    <div class="card2">
      <div class="th"><h2>Voice &amp; Dialer</h2><div class="r"><span class="rpill">${esc(gt)}</span></div></div>
      ${micBanner}
      ${paintCallBanner(st)}
      <div class="vodial">
        <div class="voinput-row">
          <input class="xin ${keepNum ? 'sen ' : ''}mono" id="voNum" type="tel" inputmode="tel" autocomplete="off" spellcheck="false" placeholder="Phone number or ext (e.g. 1001)" aria-label="Phone number" value="${esc(keepNum)}">
          <button type="button" class="btn2 ghost vsm" data-vact="bksp" aria-label="Backspace">Del</button>
        </div>
        <div class="vopad" role="group" aria-label="Dial pad">
          ${padKeys.map(([d, sub]) => `<button type="button" class="vokey" data-vd="${esc(d)}"><b>${esc(d)}</b>${sub ? `<small>${sub}</small>` : ''}</button>`).join('')}
        </div>
        <div class="vobar">
          <button type="button" class="btn2" data-vact="dial" ${canCall && VO.call.state === 'idle' ? '' : 'disabled'}>Call from browser</button>
          <button type="button" class="btn2 ghost" data-vact="clear">Clear</button>
        </div>
        ${engineAction}
      </div>
    </div>

    <div class="card2">
      <div class="th"><h2>Upstream SIP / Jio trunk</h2>${core.trunk && core.trunk.registered ? '<div class="r"><span class="tag ok">Registered</span></div>' : ''}</div>
      <form class="votrk" id="voTrunkForm" novalidate>
        <label><span>Gateway mode</span>
          <select class="xin" id="vtMode">
            <option value="none"${trk.mode === 'none' ? ' selected' : ''}>Local intercom only (no ISP trunk)</option>
            <option value="hgw"${trk.mode === 'hgw' ? ' selected' : ''}>Jio AirFiber JUICE (:5068 TLS)</option>
            <option value="sip"${trk.mode === 'sip' ? ' selected' : ''}>JioFiber / Asterisk / SIP trunk</option>
          </select>
        </label>
        <div class="voform-grid">
          <label><span>Trunk host / IP</span><input class="xin sen" id="vtHost" type="text" placeholder="127.0.0.1 or ims.jio.com" value="${esc(trk.host || '')}"></label>
          <label><span>Port</span><input class="xin" id="vtPort" type="number" min="1024" max="65535" value="${esc(String(trk.port || 5060))}"></label>
        </div>
        <div class="voform-grid">
          <label><span>Transport</span>
            <select class="xin" id="vtTrans">
              <option value="udp"${trk.transport === 'udp' ? ' selected' : ''}>UDP</option>
              <option value="tcp"${trk.transport === 'tcp' ? ' selected' : ''}>TCP</option>
              <option value="tls"${trk.transport === 'tls' ? ' selected' : ''}>TLS</option>
            </select>
          </label>
          <label><span>SIP domain / realm</span><input class="xin sen" id="vtDom" type="text" placeholder="Optional" value="${esc(trk.domain || '')}"></label>
        </div>
        <div class="voform-grid">
          <label><span>SIP number / user</span><input class="xin sen" id="vtUser" type="text" placeholder="+91..." value="${esc(trk.user || '')}"></label>
          <label><span>Trunk password</span><input class="xin sen" id="vtPass" type="password" placeholder="${trk.has_password ? '•••••• (saved)' : 'Optional'}" value=""></label>
        </div>
        <div class="vobar">
          <button type="submit" class="btn2 ghost" ${VO.busy ? 'disabled' : ''}>Save trunk</button>
          ${core.running ? `<button type="button" class="btn2 ghost" data-vact="core-restart" ${VO.busy ? 'disabled' : ''}>Restart engine</button>` : ''}
        </div>
      </form>
    </div>

    <div class="card2">
      <div class="th"><h2>Local SIP server</h2></div>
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
        <label class="vofl"><span>Custom host / DDNS (optional)</span><input class="xin${prefs.gateway_host ? ' sen' : ''}" id="voHost" type="text" autocomplete="off" spellcheck="false" placeholder="${esc((st.hosts && st.hosts.lan) || '192.168.1.1')}" value="${esc(prefs.gateway_host || '')}"></label>
        <div class="vobar"><button type="submit" class="btn2 ghost" ${VO.busy ? 'disabled' : ''}>Save settings</button></div>
      </form>
      <p class="note vofoot">Voice core &amp; provisioning by <b>marufagul</b> · Personal, Non-Commercial License.</p>
    </div>
  </div>`;

  const extRows = exts.length
    ? `<ul class="rows">${exts.map(e => {
        const up = onlineSet.has(String(e.ext));
        return `<li class="voext">
          <span class="who">
            <code class="mono sen">${esc(e.ext)}</code>
            <span><b>${esc(e.label || 'SIP device')}</b></span>
            <span class="voext-st ${up ? 'on' : ''}"><i></i>${up ? 'Online' : 'Offline'}</span>
          </span>
          <span class="voext-acts">
            <button type="button" class="btn2 ghost vsm" data-vact="reveal" data-vext="${esc(e.ext)}">QR &amp; credentials</button>
            <button type="button" class="btn2 ghost dng vsm" data-vact="del-ext" data-vext="${esc(e.ext)}">Remove</button>
          </span>
        </li>`;
      }).join('')}</ul>`
    : `<div class="nod">No SIP extensions yet. Add one above to generate a QR code and manual login fields.</div>`;

  const callRows = calls.length
    ? `<div class="tblwrap"><table class="t-mid"><thead><tr><th>Time</th><th>Direction</th><th>Number</th><th>Device</th><th class="r">Duration</th><th>Recording</th><th>Status</th></tr></thead><tbody>
        ${calls.slice(0, 50).map(c => {
          const when = c.time || (c.ts && ago ? ago(c.ts) : '—');
          const dir = c.direction || c.dir || '—';
          const num = c.remote || c.peer || '—';
          const dur = c.duration != null ? c.duration : c.dur;
          const rf = c.rec_file ? String(c.rec_file) : '';
          const recCell = rf
            ? `<span class="voplay"><audio class="vowav" controls preload="none" src="api/x?op=voice_rec&amp;file=${encodeURIComponent(rf)}"></audio><button type="button" class="btn2 ghost dng vsm" data-vact="del-rec" data-vrec="${esc(rf)}" title="Delete recording">Del</button></span>`
            : '<span class="dim">—</span>';
          return `<tr>
            <td>${esc(when)}</td>
            <td>${esc(dir)}</td>
            <td class="sen">${esc(num)}</td>
            <td class="sen">${esc(c.ext || '—')}</td>
            <td class="r">${dur != null ? esc(String(dur)) + 's' : '—'}</td>
            <td>${recCell}</td>
            <td><span class="tag">${esc(c.status || 'logged')}</span>${c.ai_handled ? ' <span class="tag ok">AI</span>' : ''}</td>
          </tr>`;
        }).join('')}
      </tbody></table></div>`
    : `<div class="nod">No calls logged yet. Calls across browser, softphones, and trunk appear here automatically.</div>`;

  const recInfo = rec.dir
    ? `${rec.usb_available ? 'USB detected' : 'Router storage'}: ${rec.dir} · ${rec.file_count || 0} files (${((rec.used_kb || 0) / 1024).toFixed(1)} MB)`
    : 'Recording disabled';

  const rightMain = `<div class="mainc">
    <div class="card2">
      <div class="th"><h2>SIP extensions &amp; softphone setup</h2><span class="note">Connect Linphone, Zoiper Free, or MicroSIP over Wi-Fi or WireGuard VPN</span></div>
      <form class="voext-add" id="voExtForm" novalidate>
        <input class="xin" id="voNewExt" type="text" inputmode="numeric" pattern="[0-9]{3,5}" maxlength="5" placeholder="Ext (e.g. 1001)" aria-label="Extension number" value="${esc(keepExt)}">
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

    <div class="card2">
      <div class="th"><h2>AI call assistant, USB recording &amp; webhooks</h2>${ai.enabled && ai.provider !== 'none' ? `<div class="r"><span class="tag ok">${esc(ai.provider)}</span></div>` : ''}</div>
      <form class="votrk" id="voAiForm" novalidate>
        <div class="voform-grid">
          <label><span>AI provider</span>
            <select class="xin" id="vaProv">
              <option value="none"${(!ai.enabled || ai.provider === 'none') ? ' selected' : ''}>Off (ring browser &amp; phones only)</option>
              <option value="openai"${ai.provider === 'openai' ? ' selected' : ''}>OpenAI Realtime (G.711)</option>
              <option value="elevenlabs"${ai.provider === 'elevenlabs' ? ' selected' : ''}>ElevenLabs ConvAI</option>
              <option value="gemini"${ai.provider === 'gemini' ? ' selected' : ''}>Google Gemini Live</option>
            </select>
          </label>
          <label><span>API key (kept 0640 on router)</span><input class="xin sen" id="vaKey" type="password" autocomplete="off" placeholder="${ai.has_api_key ? '•••••• (saved)' : 'Paste provider key'}" value=""></label>
        </div>
        <div class="voform-grid">
          <label><span>Model / Agent ID</span><input class="xin" id="vaModel" type="text" placeholder="gpt-4o-realtime-preview / agent_..." value="${esc(ai.provider === 'elevenlabs' ? (ai.agent_id || ai.model || '') : (ai.model || ''))}"></label>
          <label><span>Answer after (seconds ringing)</span><input class="xin" id="vaDelay" type="number" min="0" max="30" value="${esc(String(ai.answer_after_s != null ? ai.answer_after_s : 6))}"></label>
        </div>
        <label><span>Assistant instructions</span><input class="xin sen" id="vaPrompt" type="text" maxlength="512" placeholder="Greet caller politely, ask their name and purpose, and offer to connect." value="${esc(ai.system_prompt || '')}"></label>
        <div class="vobar">
          <button type="submit" class="btn2 ghost" ${VO.busy ? 'disabled' : ''}>Save AI assistant</button>
          <span class="note">Click <b>Take over call</b> anytime while AI is talking to bridge straight into your browser.</span>
        </div>
      </form>

      <form class="votrk vodiv" id="voRecForm" novalidate>
        <div class="vorec-meta">
          <label class="vocheck"><input type="checkbox" id="vrEnabled"${rec.enabled ? ' checked' : ''}> <b>Record calls as WAV (8 kHz mono)</b></label>
          <span class="sen">${esc(recInfo)}</span>
        </div>
        <div class="voform-grid">
          <label><span>Recording storage</span>
            <select class="xin" id="vrTarget">
              <option value="usb"${rec.target === 'usb' ? ' selected' : ''}>USB drive (auto /mnt/sd* -> fallback flash)</option>
              <option value="custom"${rec.target === 'custom' ? ' selected' : ''}>Custom path</option>
              <option value="off"${rec.target === 'off' ? ' selected' : ''}>Off</option>
            </select>
          </label>
          <label><span>Custom folder (optional)</span><input class="xin sen" id="vrDir" type="text" placeholder="/mnt/sda1/jiospidown/rec" value="${esc(rec.custom_dir || '')}"></label>
        </div>
        <div class="voform-grid">
          <label><span>Call event webhook URL (POST JSON)</span><input class="xin sen" id="vwUrl" type="url" placeholder="https://example.com/voice-hook" value="${esc(wh.url || '')}"></label>
          <label><span>Webhook HMAC secret (optional)</span><input class="xin sen" id="vwSec" type="password" autocomplete="off" placeholder="${wh.has_secret ? '•••••• (saved)' : 'Optional'}" value=""></label>
        </div>
        <div class="vobar">
          <button type="submit" class="btn2 ghost" ${VO.busy ? 'disabled' : ''}>Save recording &amp; webhook</button>
        </div>
      </form>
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
    connectWs();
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
    if (VO.call.state === 'active') sendWs({ type: 'dtmf', digit: d });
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

  if (a === 'dial') {
    const target = cleanPhone(($('voNum')?.value || VO.num)).trim();
    if (!target) { toast('Enter a phone number or extension', 'bad'); return $('voNum')?.focus(); }
    if (await startCallAudio()) {
      if (!sendWs({ type: 'dial', target })) toast('Audio bridge not connected (HTTPS required)', 'bad');
    }
    return;
  }
  if (a === 'answer') { if (await startCallAudio()) sendWs({ type: 'answer' }); return; }
  if (a === 'hangup') { sendWs({ type: 'hangup' }); stopCallAudio(); return; }
  if (a === 'mute') { sendWs({ type: 'mute', on: !VO.call.muted }); return; }

  if (a === 'core-start' || a === 'core-restart') {
    VO.busy = true; paint(true);
    try {
      await call('x', 'voice_core_ctl', { action: a === 'core-start' ? 'start' : 'restart' });
      toast('Voice engine updated');
      await load(true);
    } catch (f) { toast(say(f) || 'Could not update engine.', 'bad'); }
    finally { VO.busy = false; paint(true); }
  }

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

  if (a === 'del-rec') {
    const file = act.dataset.vrec;
    VO.busy = true; paint(true);
    try {
      await call('x', 'voice_rec_del', { file });
      toast('Deleted call recording');
      await load(true);
    } catch (f) { toast(say(f) || 'Could not delete recording.', 'bad'); }
    finally { VO.busy = false; paint(true); }
  }
});

document.addEventListener('submit', async e => {
  const f = e.target;
  if (f.id === 'voExtForm') {
    e.preventDefault();
    const ext = ($('voNewExt')?.value || '').trim();
    const label = ($('voNewLbl')?.value || '').trim();
    if (!/^\d{3,5}$/.test(ext)) { toast('Enter a 3 to 5 digit extension (e.g. 1001).', 'bad'); return $('voNewExt')?.focus(); }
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

  if (f.id === 'voTrunkForm') {
    e.preventDefault();
    const mode = $('vtMode')?.value || 'none';
    const host = ($('vtHost')?.value || '').trim();
    const port = Number($('vtPort')?.value || 5060);
    const transport = $('vtTrans')?.value || 'udp';
    const domain = ($('vtDom')?.value || '').trim();
    const user = ($('vtUser')?.value || '').trim();
    const password = $('vtPass')?.value || '';
    VO.busy = true; paint(true);
    try {
      await call('x', 'voice_trunk', {
        mode, host, port, transport, domain, user,
        ...(password ? { password } : {}),
      });
      toast('Saved upstream SIP trunk');
      await load(true);
    } catch (err) {
      toast(say(err) || 'Could not save trunk.', 'bad');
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
      toast('Saved local SIP settings');
      await load(true);
    } catch (err) {
      toast(say(err) || 'Could not save voice settings.', 'bad');
    } finally { VO.busy = false; paint(true); }
  }

  if (f.id === 'voAiForm') {
    e.preventDefault();
    const prov = $('vaProv')?.value || 'none';
    const enabled = prov !== 'none';
    const api_key = $('vaKey')?.value || '';
    const modVal = ($('vaModel')?.value || '').trim();
    const answer_after_s = Number($('vaDelay')?.value || 6);
    const system_prompt = ($('vaPrompt')?.value || '').trim();
    VO.busy = true; paint(true);
    try {
      await call('x', 'voice_ai', {
        enabled, provider: prov, answer_after_s, system_prompt,
        ...(api_key ? { api_key } : {}),
        ...(prov === 'elevenlabs' ? { agent_id: modVal } : { model: modVal }),
      });
      toast(enabled ? `Saved ${prov} AI assistant` : 'AI call assistant disabled');
      await load(true);
    } catch (err) {
      toast(say(err) || 'Could not save AI settings.', 'bad');
    } finally { VO.busy = false; paint(true); }
  }

  if (f.id === 'voRecForm') {
    e.preventDefault();
    const enabled = !!$('vrEnabled')?.checked;
    const target = $('vrTarget')?.value || 'usb';
    const custom_dir = ($('vrDir')?.value || '').trim();
    const whUrl = ($('vwUrl')?.value || '').trim();
    const whSec = $('vwSec')?.value || '';
    VO.busy = true; paint(true);
    try {
      await call('x', 'voice_record', { enabled, target, custom_dir });
      await call('x', 'voice_webhook', { enabled: !!whUrl, url: whUrl, ...(whSec ? { secret: whSec } : {}) });
      toast('Saved recording & webhook settings');
      await load(true);
    } catch (err) {
      toast(say(err) || 'Could not save recording / webhook settings.', 'bad');
    } finally { VO.busy = false; paint(true); }
  }
});

document.addEventListener('input', e => {
  if (e.target && e.target.id === 'voNum') VO.num = cleanPhone(e.target.value);
});

window.JSP_VOICE = { draw, cleanPhone, activeCreds, resampleTo16k, stopMic, data: () => VO.st };
})();
