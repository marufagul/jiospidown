/* jiospidown Wi-Fi coverage: walk to a room with your phone, tap the room, and the router takes
   ten one-second readings of how strongly it hears the phone (api op=wifi). The median is
   saved per room and band in data/wifi.json. Readings are the router's side of the link, so
   rooms compare fairly only when measured with the same phone. */
(() => {
const L = window.LK; if (!L) return;
const { $, esc, arr, obj, si, pcols, toast, copyText } = window.JIOSPIDOWN_KIT, { call, say } = window.JIOSPIDOWN_CALL;
const W = { data: null, at: 0, busy: false, err: '', cur: null, meas: null, adding: false, sig: '' };
const N = 10;                         // readings per measurement, one a second
const GOOD = -67;                     // a common "good for video calls" line for Wi-Fi signal
const pos = d => Math.max(0, Math.min(1, (d + 90) / 60));
const ZN = [[-90, -75, 'Poor'], [-75, -67, 'Weak'], [-67, -55, 'Good'], [-55, -30, 'Excellent']];
const st = d => d >= -55 ? ['ok', 'Excellent'] : d >= -67 ? ['ok', 'Good'] : d >= -75 ? ['slow', 'Weak'] : ['drop', 'Poor'];
const med = a => { const s = a.slice().sort((x, y) => x - y), m = s.length >> 1; return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2; };
const dbm = d => `−${Math.abs(Math.round(d))}`;
// a request that failed: say why, unless it was a sign-in (the sign-in box is already showing)
const failed = (f, what) => { const t = say(f); if (t) toast(`${what} ${t}`, 'bad'); };
const rooms = () => arr(obj(W.data).rooms).filter(r => r && r.n);
const devName = mac => { const D = L.D(), d = D && D.byMac && D.byMac[mac]; return d ? d._c.label : 'this device'; };
const ssidOf = band => { const D = L.D(), r = D && arr(D.radios).find(x => String(x.band) === (band === '5' ? '5' : '2.4')); return r ? r.ssid : ''; };

/* ---------- data ---------- */
async function poll() {
  if (W.busy || W.adding) return; W.busy = true;
  try { W.data = await call('x', 'wifi'); W.err = ''; }
  catch (f) { if (f.kind !== 'auth') W.err = say(f); }
  W.busy = false; W.at = Date.now(); paint(false);
}
async function measure() {
  const room = W.cur; if (!room || W.meas) return;
  W.meas = { room, s: [], tx: [], n: 0, t0: Date.now() }; paint(true);
  for (let i = 0; i < N && W.meas; i++) {
    const t = Date.now();
    try { const r = await call('x', 'wifi'); W.data = r; const s = r.sta;
      if (s && s.sig) { W.meas.s.push(s.sig); if (s.link) W.meas.tx.push(s.link); W.meas.band = s.band; W.meas.dev = r.mac; if (i === 0) W.meas.p0 = [s.txp, s.txr]; W.meas.p1 = [s.txp, s.txr]; } }
    catch (f) { if (f.kind === 'auth') { W.meas = null; return paint(true); } }
    W.meas.n = i + 1; paint(true);
    await new Promise(r => setTimeout(r, Math.max(0, 1000 - (Date.now() - t))));
  }
  const m = W.meas; W.meas = null;
  if (!m || m.s.length < 5) { toast(m ? "Couldn't measure: the router didn't hear this device. Open jiospidown over home Wi-Fi at 192.168.1.1:9080." : 'Measurement stopped', 'bad'); return paint(true); }
  const dp = m.p1 && m.p0 && m.p1[0] - m.p0[0], dr = m.p1 && m.p0 && m.p1[1] - m.p0[1];
  const rt = dp > 20 ? Math.round(Math.max(0, Math.min(100, dr / dp * 100)) * 10) / 10 : null;   // too few packets sent = no retry figure
  try { W.data = await call('x', 'wifi_save', { room, band: m.band, sig: med(m.s), link: m.tx.length ? med(m.tx) : null, rt, dev: m.dev });
    toast(`Saved ${room}: ${dbm(med(m.s))} dBm on ${m.band} GHz`); }
  catch (f) { failed(f, "Couldn't save the reading."); }
  paint(true);
}
async function addRoom(n) {
  n = n.trim().slice(0, 32); W.adding = false;
  if (!n) return paint(true);
  if (rooms().some(r => r.n === n)) { W.cur = n; return paint(true); }
  try { W.data = await call('x', 'wifi_save', { room: n, only: true, band: '5', sig: -50 }); W.cur = n; }
  catch (f) { failed(f, "Couldn't add the room."); }
  paint(true);
}
async function renameRoom(n) {
  const next = await L.ask({ title: 'Rename room', body: `Change the name of ${n}.`, input: true, value: n, hint: 'Room name', label: 'Room name', ok: 'Save' });
  if (next == null) return;
  const to = next.trim().slice(0, 32);
  if (!to || to === n) return;
  try {
    W.data = await call('x', 'wifi_rename', { room: n, name: to });
    if (W.cur === n) W.cur = to;
    toast(`Renamed to ${to}`);
    paint(true);
  } catch (f) { failed(f, "Couldn't rename the room."); }
}
async function delRoom(n) {
  try { W.data = await call('x', 'wifi_del', { room: n }); if (W.cur === n) W.cur = null; toast(`Removed ${n}`); }
  catch (f) { failed(f, "Couldn't remove the room."); }
  paint(true);
}

/* ---------- advice ---------- */
function advice(R) {
  const m5 = R.filter(r => r.a), good = m5.filter(r => r.a.sig >= GOOD), out = [];
  const s24 = ssidOf('2.4');
  if (good.length) out.push(['ok', good.map(r => r.n).join(', '), 'Full speed on 5 GHz. Nothing to do.']);
  R.forEach(r => {
    const a = r.a, b = r.b;
    if (a && a.sig >= GOOD && a.rt != null && a.rt >= 15) out.push(['slow', r.n, `Signal is good but ${Math.round(a.rt)}% of packets had to be resent. That points to interference (a microwave, a neighbour on the same channel), not distance.`]);
    else if (a && a.sig < GOOD && b && b.sig >= GOOD) out.push(['slow', r.n, `5 GHz is weak here (${dbm(a.sig)} dBm). The 2.4 GHz network${s24 ? ` "${s24}"` : ''} is steadier at ${dbm(b.sig)} dBm: use it for devices that stay in this room.`]);
    else if (a && a.sig < GOOD && a.sig >= -75 && !b) out.push(['slow', r.n, `5 GHz is weak here (${dbm(a.sig)} dBm). 2.4 GHz reaches further: join${s24 ? ` "${s24}"` : ' the 2.4 GHz network'} and measure again to compare.`]);
    else if ((a && a.sig < -75 || !a && b && b.sig < GOOD) && !(b && b.sig >= GOOD)) out.push(['drop', r.n, `${a && b ? 'Both bands are' : 'The signal is'} weak. Expect slow speeds and drops. Moving the router closer, or a mesh point between it and ${r.n.toLowerCase()}, would fix it.`]);
    else if (!a && b && b.sig >= GOOD) out.push(['ok', r.n, `Good on 2.4 GHz (${dbm(b.sig)} dBm). Measure on 5 GHz too to see if the faster band reaches.`]);
  });
  return out;
}

/* ---------- page ---------- */
function paint(force) {
  const body = $('wifiBody'); if (!body || !$('v-wifi').classList.contains('on')) return;
  const LD = L.D();
  if (LD && LD.has && !LD.has('wifi')) { W.sig = 'off'; body.innerHTML = `<div class="wait"><div class="xbig">No Wi-Fi on this router</div><div class="sub">${esc(LD.why('wifi'))}</div></div>`; return; }
  const sta = obj(W.data).sta, R0 = rooms();
  const sig = JSON.stringify([W.at, W.cur, W.meas && W.meas.n, W.adding, W.err, R0.length]);
  if (!force && sig === W.sig) return; W.sig = sig;
  if (W.cur && !R0.some(r => r.n === W.cur)) W.cur = null;
  if (!W.cur && R0.length && !W.meas) W.cur = R0[0].n;
  // room chips: keep active #wRoomIn intact so background 2 s polls never clobber typing
  if (!(W.adding && $('wRoomIn'))) {
    const chips = R0.map(r => `<button class="chip ${r.n === W.cur ? 'on' : ''}" data-room="${esc(r.n)}" aria-pressed="${r.n === W.cur}">${esc(r.n)}</button>`).join('')
      + (W.adding ? `<form id="wRoomF" style="display:inline-flex;align-items:center;gap:6px"><input class="chipin" id="wRoomIn" maxlength="32" placeholder="Room name" aria-label="New room name" enterkeyhint="done"><button class="chip add" type="submit">Add</button><button class="chip" type="button" id="wAddX" aria-label="Cancel">Cancel</button></form>`
        : `<button class="chip add" id="wAdd">+ Add room</button>`);
    $('wChips').innerHTML = chips;
    if (W.adding) {
      const f = $('wRoomF'), i = $('wRoomIn');
      i.focus();
      f.onsubmit = e => { e.preventDefault(); addRoom(i.value); };
      i.onkeydown = e => { if (e.key === 'Escape') { W.adding = false; paint(true); } };
      $('wAddX').onclick = () => { W.adding = false; paint(true); };
    }
  }
  if (!W.data) { body.innerHTML = W.err ? `<div class="wait"><div class="xbig">Coverage didn't load</div><div class="sub">${esc(W.err)}</div></div>` : `<div class="wait"><div class="sub">Loading…</div></div>`; return; }
  // live reading
  const live = sta && sta.sig, [k, lb] = live ? st(sta.sig) : ['off', ''];
  const curDev = LD && LD.byMac && W.data.mac && LD.byMac[W.data.mac], onDesk = curDev && (curDev._c.ic === 'laptop' || curDev._c.ic === 'pc');
  const cap = live ? `${W.cur ? `<b>${esc(W.cur)}</b><span class="dt">·</span>` : ''}${si(k, 14).replace('<svg', '<svg style="display:inline-block;vertical-align:-2px;margin-right:4px"')}<b>${lb}</b><span class="dt">·</span>${esc(devName(W.data.mac))} on ${sta.band} GHz${sta.link ? `, ${Math.round(sta.link)} Mbps link` : ''}${onDesk ? ' (this device — use a phone to walk rooms)' : ''}`
    : W.data.mac ? `This device isn't on the router's Wi-Fi (wired, or joined to another access point). Measure from a phone on home Wi-Fi.`
    : `The router can't tell which device this is. Open jiospidown on your phone over home Wi-Fi at <b>192.168.1.1:9080</b>, not through the remote link.`;
  const m = W.meas, prog = m ? m.n / N : 0;
  const R = R0.map(r => ({ n: r.n, a: obj(r.r)['5'] && obj(r.r)['5'].sig ? r.r['5'] : null, b: obj(r.r)['2.4'] && obj(r.r)['2.4'].sig ? r.r['2.4'] : null }));
  const done = R.filter(r => r.a || r.b), good5 = R.filter(r => r.a && r.a.sig >= GOOD).length, n5 = R.filter(r => r.a).length;
  const devs = new Set(done.flatMap(r => [r.a && r.a.dev, r.b && r.b.dev]).filter(Boolean));
  const TD = advice(R);
  const s24 = ssidOf('2.4'), joinTip = `Each band is measured on whichever one the phone is joined to. To measure 2.4 GHz, join ${s24 ? `"${esc(s24)}"` : 'the 2.4 GHz network'} and measure again.`;
  const howTip = `How strongly the router hears this device. A saved reading is the median of ${N} one-second readings. It moves by about ±5 dB with how you hold the phone, so compare rooms measured with the same phone.`;
  const bar = (x, c) => `<div class="bar"><b style="width:${x ? pos(x.sig) * 100 : 0}%;background:${c}"></b><i style="left:${pos(GOOD) * 100}%"></i></div>`;
  const delta = x => {
    if (!x || x.prev_sig == null) return '';
    const d = x.sig - x.prev_sig; if (!d) return '';
    return `<span class="wdelta" style="color:var(--${d > 0 ? 'ok' : 'slow'});font-weight:500" title="Compared to previous reading (${dbm(x.prev_sig)} dBm)">${d > 0 ? '+' : '−'}${Math.abs(d)} dB</span>`;
  };
  const cell = (x, b5) => x ? `<div class="bd"><div class="l1">${si(st(x.sig)[0], 12)}<b>${dbm(x.sig)} dBm</b><span>${st(x.sig)[1]}</span>${delta(x)}</div>${bar(x, b5 ? 'var(--cat-1)' : 'var(--cat-2)')}<small>${[x.link ? `${x.link} Mbps` : '', x.rt != null ? `${x.rt}% resent` : ''].filter(Boolean).join(' · ') || '&nbsp;'}</small></div>`
    : `<div class="bd na" tabindex="0" data-tip="${esc(b5 ? 'Join the 5 GHz network and measure this room to fill it in.' : joinTip)}"><div class="l1"><span>Not measured</span></div>${bar(null, '')}<small>&nbsp;</small></div>`;
  body.innerHTML = `
  <div class="card2 a-live">
    <div class="th"><h2>Signal now</h2><span class="note" tabindex="0" data-tip="${esc(howTip)}">as the router hears this device</span></div>
    <div class="hero"><div class="num ${live ? '' : 'na'}">${live ? `${dbm(sta.sig)}<small>dBm</small>` : '—'}</div><div class="cap">${cap}</div></div>
    <div class="gauge"><div class="gbar">${ZN.slice(1).map(([a]) => `<i style="left:${pos(a) * 100}%"></i>`).join('')}</div><div class="mk" ${live ? '' : 'hidden'} style="left:${live ? pos(sta.sig) * 100 : 0}%"></div>
      <div class="ticks">${[-90, -75, -67, -55, -30].map((d, i) => `<i class="${i === 0 ? 't0' : i === 4 ? 't9' : ''}" style="left:${pos(d) * 100}%">${dbm(d)}</i>`).join('')}${ZN.map(([a, b, l]) => `<span class="${live && sta.sig >= a && sta.sig < b ? 'on' : ''}" style="left:${pos(a) * 100}%;width:${(pos(b) - pos(a)) * 100}%">${l}</span>`).join('')}</div></div>
    <div class="meas end">
      <button class="btn2" id="wMeas" ${!W.cur || !live || m ? 'disabled' : ''} data-tip="Stand where you usually use the phone and hold still for ${N} seconds.">${m ? `Measuring ${esc(m.room)}…` : W.cur ? `Measure ${esc(W.cur)}` : 'Add a room to measure'}</button>
      <div class="prog" role="progressbar" aria-label="Measurement progress" aria-valuenow="${m ? m.n : 0}" aria-valuemax="${N}"><b style="width:${prog * 100}%"></b></div>
      <span class="note">${m ? `${m.n} of ${N} s · hold still` : `Takes ${N} s`}</span>
    </div>
  </div>
  <div class="card2 a-rooms${R0.length ? '' : ' wide'}">
    <div class="th"><h2>Rooms</h2>${done.length ? `<div class="r legend"><span class="lg"><i style="background:var(--cat-1)"></i>5 GHz, faster</span><span class="lg"><i style="background:var(--cat-2)"></i>2.4 GHz, reaches further</span><span class="lg"><i class="dsh"></i>Good above ${dbm(GOOD)} dBm</span></div>` : ''}</div>
    ${done.length ? `<div class="xstat"><div class="xbig">${good5} of ${n5}</div><div class="sub">${n5 === 1 ? 'room gets' : 'rooms get'} a good 5 GHz signal</div></div>
    <div class="pcols rooms end" id="wRooms"></div>`
    : `<div class="wait"><div class="xbig">${R0.length ? 'Nothing measured yet' : 'No rooms yet'}</div><div class="sub">Add the rooms you use, then walk to each one with your phone and tap Measure. Start next to the router so you have a baseline. Advice shows up after the first room is measured.</div></div>`}
  </div>
  ${R0.length ? `<div class="card2 a-read">
    <div class="th"><h2>Saved readings</h2>${devs.size > 1 ? `<span class="note warn" tabindex="0" data-tip="These readings come from ${devs.size} different devices. Rooms compare fairly only when measured with the same phone.">${si('slow', 12)}measured with ${devs.size} devices</span>` : `<span class="note" tabindex="0" data-tip="${esc(howTip)}">median of ${N} readings each</span>`}<button class="btn2 ghost sm r" id="wExport"${done.length ? '' : ' disabled'} style="margin-left:auto">Copy report</button></div>
    <div class="rl2"><div class="rh"><span>Room</span><span><i style="background:var(--cat-1)"></i>5 GHz</span><span><i style="background:var(--cat-2)"></i>2.4 GHz</span><span></span></div>
    ${R.map(r => `<div class="rr${r.n === W.cur ? ' cur' : ''}"><span class="rn">${esc(r.n)}</span>${cell(r.a, true)}${cell(r.b, false)}<span class="rbtns"><button class="icbtn" data-wedit="${esc(r.n)}" aria-label="Rename ${esc(r.n)}" data-tip="Rename ${esc(r.n)}"><svg viewBox="0 0 24 24" aria-hidden="true" style="fill:none;stroke:currentColor;stroke-width:1.6;stroke-linecap:round;stroke-linejoin:round"><path d="M12 20h9M16.5 3.5a2.1 2.1 0 0 1 3 3L7 19l-4 1 1-4Z"/></svg></button><button class="icbtn" data-wdel="${esc(r.n)}" aria-label="Remove ${esc(r.n)}" data-tip="Remove ${esc(r.n)}"><svg viewBox="0 0 24 24" aria-hidden="true" style="fill:none;stroke:currentColor;stroke-width:1.6;stroke-linecap:round;stroke-linejoin:round"><path d="M5 7h14M10 7V5h4v2M7 7l1 12h8l1-12"/></svg></button></span></div>`).join('')}</div>
  </div>` : ''}
  ${TD.length ? `<div class="card2 a-todo">
    <div class="th"><h2>What to do</h2></div>
    <div class="todo">${TD.map(t => `<div class="inset xr">${si(t[0], 18)}<div><b>${esc(t[1])}</b><small>${esc(t[2])}</small></div></div>`).join('')}</div>
  </div>` : ''}`;
  if (done.length) pcols($('wRooms'), R.map(r => { const best = Math.max(r.a ? r.a.sig : -99, r.b ? r.b.sig : -99), k2 = r.a && r.a.sig >= GOOD ? 'ok' : best >= GOOD ? 'slow' : (r.a || r.b) ? st(best)[0] : 'off';
    return { pair: [{ v: r.a ? pos(r.a.sig) : null, c: 'var(--cat-1)' }, { v: r.b ? pos(r.b.sig) : null, c: 'var(--cat-2)' }], ico: si(k2, 14), lb: esc(r.n), cur: r.n === W.cur,
      tip: `<b>${esc(r.n)}</b><br>5 GHz ${r.a ? `${dbm(r.a.sig)} dBm, ${st(r.a.sig)[1]}${r.a.link ? `, ${r.a.link} Mbps` : ''}${r.a.rt != null ? `, ${r.a.rt}% resent` : ''}` : 'not measured'}<br>2.4 GHz ${r.b ? `${dbm(r.b.sig)} dBm, ${st(r.b.sig)[1]}` : 'not measured'}` }; }), { thr: pos(GOOD), thrLb: dbm(GOOD) });
}

function exportReport() {
  const R = rooms().map(r => ({ n: r.n, a: obj(r.r)['5'] && obj(r.r)['5'].sig ? r.r['5'] : null, b: obj(r.r)['2.4'] && obj(r.r)['2.4'].sig ? r.r['2.4'] : null }));
  const done = R.filter(r => r.a || r.b); if (!done.length) return;
  const good5 = R.filter(r => r.a && r.a.sig >= GOOD).length, n5 = R.filter(r => r.a).length;
  const fmt = (lbl, x) => {
    if (!x) return `${lbl}: not measured`;
    const d = x.prev_sig != null && x.sig !== x.prev_sig ? ` (${x.sig - x.prev_sig > 0 ? '+' : ''}${x.sig - x.prev_sig} dB vs previous)` : '';
    const extra = [x.link ? `${x.link} Mbps` : '', x.rt != null ? `${x.rt}% resent` : ''].filter(Boolean).join(', ');
    return `${lbl}: ${x.sig} dBm (${st(x.sig)[1]})${d}${extra ? ` · ${extra}` : ''}`;
  };
  const lines = [
    `Home Wi-Fi Coverage Report (${new Date().toLocaleDateString()})`,
    n5 ? `5 GHz coverage: ${good5} of ${n5} rooms good (>= ${GOOD} dBm)` : '5 GHz coverage: no 5 GHz readings yet',
    '',
    ...R.map(r => `- ${r.n}: ${fmt('5 GHz', r.a)} | ${fmt('2.4 GHz', r.b)}`),
  ];
  const td = advice(R);
  if (td.length) { lines.push('', 'Recommendations:', ...td.map(t => `* ${t[1]}: ${t[2]}`)); }
  copyText(lines.join('\n'), 'Wi-Fi report copied');
}

document.addEventListener('click', e => {
  const t = e.target; if (!t.closest || !t.closest('#v-wifi')) return;
  const c = t.closest('[data-room]'); if (c && !W.meas) { W.cur = c.dataset.room; return paint(true); }
  if (t.closest('#wAdd')) { W.adding = true; return paint(true); }
  if (t.closest('#wMeas')) return measure();
  if (t.closest('#wExport')) return exportReport();
  const eBtn = t.closest('[data-wedit]'); if (eBtn && !W.meas) return renameRoom(eBtn.dataset.wedit);
  const d = t.closest('[data-wdel]'); if (d && !W.meas) return delRoom(d.dataset.wdel);
});
const draw = () => { if (!W.meas && Date.now() - W.at > 2500) poll(); paint(false); };
// keep the live number moving every 2 s while the page is open (app.js only redraws on its own refresh)
setInterval(() => { if ($('v-wifi') && $('v-wifi').classList.contains('on') && !W.meas && !W.adding && !document.hidden) poll(); }, 2000);
// data and load: the Radios page (app.js) shows the saved rooms too
window.LK_WIFI = { draw, data: () => W.data, load: poll };
})();
