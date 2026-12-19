/* jiospidown Router Metrics view (www/metrics.js): synchronized stacked CPU &
   memory-ceiling telemetry graphs across Live 1s (3m) / 1h / 24h windows, plus
   per-subsystem & process attribution, multi-sensor thermals, ZRAM/slab RAM map,
   conntrack HW/SW offload, softnet/sockstat/file-nr, UBI wear, ports & verdicts. */
(() => {
const { $, esc, toast } = window.JIOSPIDOWN_KIT;
const { call } = window.JIOSPIDOWN_CALL;

const put = (id, h) => {
  const el = typeof id === 'string' ? $(id) : id;
  if (el && el.__h !== h) { el.innerHTML = h; el.__h = h; }
};

const fmtB = b => {
  if (b == null || b === '') return '—';
  const v = Number(b);
  if (!Number.isFinite(v) || v < 0) return '—';
  if (v < 1024) return Math.round(v) + ' B';
  if (v < 1048576) return (v / 1024).toFixed(v < 10240 ? 1 : 0) + ' KB';
  if (v < 1073741824) return (v / 1048576).toFixed(v < 10485760 ? 1 : 0) + ' MB';
  return (v / 1073741824).toFixed(2) + ' GB';
};

const fmtMB = b => {
  if (b == null || !Number.isFinite(Number(b))) return '—';
  const mb = Number(b) / 1048576;
  return mb >= 100 ? Math.round(mb) + ' MB' : mb.toFixed(1) + ' MB';
};

const fmtR = bps => {
  if (bps == null || bps === '') return '—';
  const v = Number(bps);
  if (!Number.isFinite(v) || v < 0) return '—';
  if (v >= 1e9) return (v / 1e9).toFixed(2) + ' Gbps';
  if (v >= 1e6) return (v / 1e6).toFixed(1) + ' Mbps';
  if (v >= 1e3) return Math.round(v / 1e3) + ' Kbps';
  return Math.round(v) + ' bps';
};

const fmtPct = v => (v == null || v === '') ? '—' : (Number.isFinite(Number(v)) ? Number(v).toFixed(1) + '%' : '—');
const fmtShort = n => {
  if (n == null || n === '') return '—';
  const v = Number(n);
  if (!Number.isFinite(v)) return '—';
  if (v >= 1e9) return (v / 1e9).toFixed(2) + 'B';
  if (v >= 1e6) return (v / 1e6).toFixed(2) + 'M';
  if (v >= 1e3) return (v / 1e3).toFixed(1) + 'K';
  return String(Math.round(v));
};

const fmtDur = s => {
  s = Math.max(0, Math.floor(Number(s) || 0));
  const d = Math.floor(s / 86400), h = Math.floor((s % 86400) / 3600), m = Math.floor((s % 3600) / 60);
  if (d > 0) return `${d}d ${h}h`;
  if (h > 0) return `${h}h ${m}m`;
  return `${m}m ${s % 60}s`;
};

const fmtClock = ts => {
  if (!ts) return '—';
  return new Date(ts * 1000).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit', second: M.win === '3m' ? '2-digit' : undefined });
};

const cssVar = (name, fb = '#006FFF') => {
  if (typeof getComputedStyle === 'undefined') return fb;
  return getComputedStyle(document.documentElement).getPropertyValue(name).trim() || fb;
};

const rgba = (hex, a) => {
  const m = String(hex || '').replace('#', '');
  if (m.length !== 3 && m.length !== 6) return `rgba(0,111,255,${a})`;
  const f = m.length === 3 ? m.replace(/./g, '$&$&') : m;
  const n = parseInt(f, 16);
  return `rgba(${(n >> 16) & 255},${(n >> 8) & 255},${n & 255},${a})`;
};

const M = {
  rt: null,
  timer: 0,
  busy: false,
  paused: false,
  win: '3m',        // '3m' | '1h' | '24h'
  subChart: 'mem',  // 'mem' | 'temp' | 'wan'
  drill: '',        // '' | 'cpu' | 'mem'
  srvTab: 'sub',    // 'sub' | 'proc'
  srvSort: 'cpu',   // 'cpu' | 'mem'
  expanded: {},     // id -> bool
  hi: null,
  err: '',
  lastOk: 0,
  built: false,
};

const active = () => {
  const sec = $('v-metrics');
  return !!(sec && sec.classList.contains('on'));
};

function currentHist() {
  const rt = M.rt;
  if (!rt) return null;
  const w = rt.windows && rt.windows[M.win];
  if (w && Array.isArray(w.ts) && w.ts.length >= 2) return w;
  return rt.hist || null;
}

function ensureDOM() {
  if (M.built) return;
  const host = $('metricsBody');
  if (!host) return;
  M.built = true;
  put(host, `
    <div class="mhead">
      <div>
        <h2 class="mh">Router metrics</h2>
        <p class="note" id="mSub">Sampling router telemetry…</p>
      </div>
      <div class="macts">
        <button class="btn2 ghost" id="mPause" aria-pressed="false">Live 1s</button>
        <button class="btn2 ghost" id="mExpJson">Export JSON</button>
        <button class="btn2 ghost" id="mExpCsv">Export CSV</button>
      </div>
    </div>

    <div class="card2" id="mHeroCard">
      <div class="th">
        <h2>Processor, memory &amp; thermal telemetry</h2>
        <div class="chips" id="mWinTabs" role="group" aria-label="Time window">
          <button class="chip on" data-mw="3m">Live 3m</button>
          <button class="chip" data-mw="1h">Last hour</button>
          <button class="chip" data-mw="24h">Last 24 hours</button>
        </div>
      </div>
      <div class="mkpis" id="mKpis"></div>
      <div class="mdrills">
        <div class="chips" id="mDrillTabs">
          <button class="chip" data-md="cpu">Processor details ▾</button>
          <button class="chip" data-md="mem">Memory &amp; ZRAM details ▾</button>
        </div>
        <div class="chips" id="mSubChartTabs" role="group" aria-label="Secondary chart trace">
          <button class="chip on" data-mc="mem">Memory ceiling</button>
          <button class="chip" data-mc="temp">Temp °C</button>
          <button class="chip" data-mc="wan">WAN Mbps</button>
        </div>
      </div>
      <div id="mDrillPanel" hidden></div>

      <div class="mcharts-hdr">
        <span class="note"><b>Processor by kernel &amp; scheduler tier</b> · share of all cores</span>
        <div class="mleg" id="mCpuLeg"></div>
      </div>
      <div class="mchart-wrap" id="mCpuWrap" tabindex="0" role="region" aria-label="Processor telemetry chart. Use left and right arrow keys to scrub.">
        <canvas id="mCpuCv"></canvas>
      </div>

      <div class="mcharts-hdr" style="padding-top:var(--s2)">
        <span class="note" id="mSubChartTitle">Memory used</span>
        <span class="note mnum" id="mChartRead">—</span>
      </div>
      <div class="mchart-wrap sm" id="mSubWrap">
        <canvas id="mSubCv"></canvas>
      </div>
    </div>

    <div class="mgrid">
      <div class="mcol">
        <div class="card2" id="mSrvCard"></div>
        <div class="card2" id="mPortsCard"></div>
        <div class="card2" id="mStorageCard"></div>
      </div>
      <div class="mcol">
        <div class="card2" id="mMemCard"></div>
        <div class="card2" id="mPeaksCard"></div>
        <div class="card2" id="mThermalCard"></div>
        <div class="card2" id="mNetCard"></div>
      </div>
    </div>
  `);

  $('mWinTabs').addEventListener('click', e => {
    const b = e.target.closest('[data-mw]'); if (!b) return;
    M.win = b.dataset.mw;
    M.hi = null;
    document.querySelectorAll('#mWinTabs .chip').forEach(x => x.classList.toggle('on', x.dataset.mw === M.win));
    drawCharts();
  });
  $('mSubChartTabs').addEventListener('click', e => {
    const b = e.target.closest('[data-mc]'); if (!b) return;
    M.subChart = b.dataset.mc;
    document.querySelectorAll('#mSubChartTabs .chip').forEach(x => x.classList.toggle('on', x.dataset.mc === M.subChart));
    drawCharts();
  });
  $('mDrillTabs').addEventListener('click', e => {
    const b = e.target.closest('[data-md]'); if (!b) return;
    M.drill = M.drill === b.dataset.md ? '' : b.dataset.md;
    document.querySelectorAll('#mDrillTabs .chip').forEach(x => x.classList.toggle('on', x.dataset.md === M.drill));
    drawDrill();
  });
  $('mPause').addEventListener('click', () => {
    M.paused = !M.paused;
    $('mPause').setAttribute('aria-pressed', String(M.paused));
    $('mPause').textContent = M.paused ? 'Paused' : 'Live 1s';
    if (!M.paused) fetchRt();
  });
  $('mExpJson').addEventListener('click', () => exportData('json'));
  $('mExpCsv').addEventListener('click', () => exportData('csv'));

  $('metricsBody').addEventListener('click', e => {
    const st = e.target.closest('[data-srvtab]');
    if (st) { M.srvTab = st.dataset.srvtab; drawServices(); return; }
    const ss = e.target.closest('[data-srvsort]');
    if (ss) { M.srvSort = ss.dataset.srvsort; drawServices(); return; }
    const row = e.target.closest('[data-srvrow]');
    if (row) { const id = row.dataset.srvrow; M.expanded[id] = !M.expanded[id]; drawServices(); return; }
    const pk = e.target.closest('[data-peakts]');
    if (pk) {
      const h = currentHist(), ts = (h && h.ts) || [];
      const target = Number(pk.dataset.peakts);
      if (ts.length) {
        let best = 0, diff = Infinity;
        for (let i = 0; i < ts.length; i++) {
          const d = Math.abs(ts[i] - target);
          if (d < diff) { diff = d; best = i; }
        }
        M.hi = best; drawCharts();
      }
    }
  });

  const bindScrub = (el) => {
    const scrub = x => {
      const h = currentHist(); const n = h && h.ts ? h.ts.length : 0;
      if (!n) return;
      const rect = el.getBoundingClientRect();
      const padL = 10, padR = 54, w = Math.max(10, rect.width - padL - padR);
      const ratio = Math.max(0, Math.min(1, (x - rect.left - padL) / w));
      M.hi = Math.max(0, Math.min(n - 1, Math.round(ratio * (n - 1))));
      drawCharts();
    };
    el.addEventListener('mousemove', e => scrub(e.clientX));
    el.addEventListener('mouseleave', () => { M.hi = null; drawCharts(); });
  };
  bindScrub($('mCpuCv'));
  bindScrub($('mSubCv'));
  $('mCpuWrap').addEventListener('keydown', e => {
    const h = currentHist(); const n = h && h.ts ? h.ts.length : 0;
    if (!n) return;
    if (e.key === 'ArrowLeft') { e.preventDefault(); M.hi = M.hi == null ? n - 1 : Math.max(0, M.hi - 1); drawCharts(); }
    else if (e.key === 'ArrowRight') { e.preventDefault(); M.hi = M.hi == null ? n - 1 : Math.min(n - 1, M.hi + 1); drawCharts(); }
    else if (e.key === 'Escape') { M.hi = null; drawCharts(); }
  });
  if (typeof ResizeObserver !== 'undefined') {
    new ResizeObserver(() => { if (active() && M.rt) drawCharts(); }).observe($('mCpuWrap'));
  }
}

function prepCanvas(cv, wrap, heightPx) {
  const dpr = Math.min(2, window.devicePixelRatio || 1);
  const w = Math.max(260, wrap.clientWidth || 640);
  if (cv.width !== Math.round(w * dpr) || cv.height !== Math.round(heightPx * dpr)) {
    cv.width = Math.round(w * dpr); cv.height = Math.round(heightPx * dpr);
  }
  const c = cv.getContext('2d');
  c.setTransform(dpr, 0, 0, dpr, 0, 0);
  c.clearRect(0, 0, w, heightPx);
  return { c, w, ht: heightPx };
}

function drawCharts() {
  const cpuCv = $('mCpuCv'), cpuWrap = $('mCpuWrap');
  const subCv = $('mSubCv'), subWrap = $('mSubWrap');
  if (!cpuCv || !cpuWrap || !subCv || !subWrap) return;

  const rt = M.rt;
  const h = currentHist();
  const ts = (h && h.ts) || [];
  const n = ts.length;

  const cTop = prepCanvas(cpuCv, cpuWrap, 190);
  const cBot = prepCanvas(subCv, subWrap, 112);

  const ink2 = cssVar('--t3', '#8c929c');
  const ink1 = cssVar('--t1', '#ffffff');
  const hair = cssVar('--line', 'rgba(128,128,128,.22)');
  const cardBg = cssVar('--card', '#141518');
  const font = (typeof getComputedStyle !== 'undefined' && getComputedStyle(document.body).fontFamily) || 'sans-serif';

  const padL = 10, padR = 54, padT = 18, padB = 22;
  const pw = Math.max(40, cTop.w - padL - padR);
  const ph1 = Math.max(40, cTop.ht - padT - padB);
  const ph2 = Math.max(30, cBot.ht - 12 - padB);

  const cBlue = cssVar('--blue', '#006FFF');
  const cCyan = cssVar('--cyan', '#1DB5C4');
  const cYellow = cssVar('--yellow', '#F2B33D');
  const cRed = cssVar('--red', '#E5484D');
  const cGreen = cssVar('--green', '#38C46A');

  const curCpu = rt && rt.cpu ? rt.cpu : {};
  put($('mCpuLeg'), `
    <span><i style="background:${cBlue}"></i>User <b>${fmtPct(curCpu.user_pct)}</b></span>
    <span><i style="background:${cCyan}"></i>System <b>${fmtPct(curCpu.sys_pct)}</b></span>
    <span><i style="background:${cYellow}"></i>Softirq <b>${fmtPct(curCpu.sirq_pct)}</b></span>
    <span><i style="background:${cRed}"></i>IO wait <b>${fmtPct(curCpu.iow_pct)}</b></span>
  `);

  if (n < 2) {
    cTop.c.fillStyle = ink2; cTop.c.font = `12px ${font}`; cTop.c.textAlign = 'center'; cTop.c.textBaseline = 'middle';
    cTop.c.fillText(M.err || (M.win === '3m' ? 'Collecting live 1s telemetry samples…' : 'Longer window fills automatically as samples accumulate…'), cTop.w / 2, cTop.ht / 2);
    $('mChartRead').textContent = '—';
    return;
  }

  const xp = i => padL + (i / Math.max(1, n - 1)) * pw;

  // --- Chart 1: Stacked Multi-Layer CPU Chart ---
  const cSys = h.sys || [], cSirq = h.sirq || [], cIow = h.iow || [], cTot = h.cpu || [];
  const lUser = [], lSys = [], lSirq = [], lTot = [];
  let maxCpu = 0, peakIdx = 0;
  for (let i = 0; i < n; i++) {
    const tot = Math.max(0, Math.min(100, Number(cTot[i]) || 0));
    const sys = Math.max(0, Number(cSys[i]) || 0);
    const sirq = Math.max(0, Number(cSirq[i]) || 0);
    const iow = Math.max(0, Number(cIow[i]) || 0);
    const usr = (h.user && h.user[i] != null) ? Math.max(0, Number(h.user[i]) || 0) : Math.max(0, tot - sys - sirq - iow);
    const sum = Math.max(tot, usr + sys + sirq + iow);
    lUser.push(usr);
    lSys.push(usr + sys);
    lSirq.push(usr + sys + sirq);
    lTot.push(Math.min(100, sum));
    if (lTot[i] >= maxCpu) { maxCpu = lTot[i]; peakIdx = i; }
  }
  const yMaxCpu = maxCpu > 75 ? 100 : maxCpu > 45 ? 80 : maxCpu > 22 ? 50 : 25;
  const yp1 = v => padT + ph1 - (Math.max(0, Math.min(yMaxCpu, v)) / yMaxCpu) * ph1;

  // Right-aligned dashed horizontal grid lines on Chart 1 (matches crisp Grafana/UniFi look)
  const ct1 = cTop.c;
  ct1.strokeStyle = hair; ct1.lineWidth = 1; ct1.font = `11px ${font}`; ct1.fillStyle = ink2; ct1.textAlign = 'left'; ct1.textBaseline = 'middle';
  for (let i = 0; i <= 4; i++) {
    const y = padT + (ph1 * i / 4);
    const val = Math.round(yMaxCpu - (yMaxCpu * i / 4));
    ct1.setLineDash(i === 4 ? [] : [2, 3]);
    ct1.beginPath(); ct1.moveTo(padL, y); ct1.lineTo(cTop.w - padR, y); ct1.stroke();
    ct1.fillText(`${val}%`, cTop.w - padR + 6, y);
  }
  ct1.setLineDash([]);

  // Stacked fills top-down so layers cleanly stack without muddy additive blends
  const fillBand = (topArr, botArr, hex, alpha) => {
    ct1.beginPath();
    for (let i = 0; i < n; i++) {
      const x = xp(i), y = yp1(topArr[i]);
      if (i === 0) ct1.moveTo(x, y); else ct1.lineTo(x, y);
    }
    for (let i = n - 1; i >= 0; i--) {
      ct1.lineTo(xp(i), botArr ? yp1(botArr[i]) : (padT + ph1));
    }
    ct1.closePath();
    ct1.fillStyle = rgba(hex, alpha);
    ct1.fill();

    ct1.beginPath();
    for (let i = 0; i < n; i++) {
      const x = xp(i), y = yp1(topArr[i]);
      if (i === 0) ct1.moveTo(x, y); else ct1.lineTo(x, y);
    }
    ct1.strokeStyle = hex; ct1.lineWidth = 1.5; ct1.stroke();
  };

  fillBand(lTot, lSirq, cRed, 0.72);
  fillBand(lSirq, lSys, cYellow, 0.75);
  fillBand(lSys, lUser, cCyan, 0.68);
  fillBand(lUser, null, cBlue, 0.55);

  // Signature Peak Callout Dot + Label (shows peak inside visible window or hover cursor)
  const callIdx = M.hi != null ? M.hi : peakIdx;
  const pxX = xp(callIdx), pxY = yp1(lTot[callIdx]);
  ct1.beginPath(); ct1.arc(pxX, pxY, 4, 0, Math.PI * 2);
  ct1.fillStyle = cardBg; ct1.fill();
  ct1.lineWidth = 2; ct1.strokeStyle = cGreen; ct1.stroke();
  ct1.fillStyle = ink1; ct1.font = `600 11px ${font}`; ct1.textAlign = 'center'; ct1.textBaseline = 'bottom';
  ct1.fillText(`${lTot[callIdx].toFixed(1)}%`, Math.max(26, Math.min(cTop.w - padR - 20, pxX)), Math.max(13, pxY - 5));

  // Time labels on Chart 1 bottom
  ct1.fillStyle = ink2; ct1.font = `11px ${font}`; ct1.textBaseline = 'top';
  [0, Math.floor((n - 1) / 3), Math.floor(2 * (n - 1) / 3), n - 1].forEach((i, k) => {
    ct1.textAlign = k === 0 ? 'left' : k === 3 ? 'right' : 'center';
    ct1.fillText(fmtClock(ts[i]), xp(i), padT + ph1 + 5);
  });

  // --- Chart 2: Synchronized Memory Ceiling / Temp / WAN Trace ---
  const ct2 = cBot.c;
  const mm = rt && rt.memory ? rt.memory : {};
  const totMb = mm.total_bytes ? Math.round(mm.total_bytes / 1048576) : 512;
  let arr2 = [], unit2 = 'MB', col2 = cBlue, yMax2 = totMb, yMin2 = 0, arr2B = null;

  if (M.subChart === 'temp') {
    arr2 = (h.temp_c || []).map(v => Number(v) || 0);
    unit2 = '°C'; col2 = cYellow; yMin2 = 20; yMax2 = 100;
    put($('mSubChartTitle'), `<b>Peak temperature</b> · thermal ceiling 85 °C`);
  } else if (M.subChart === 'wan') {
    arr2 = (h.rx_mbps || []).map(v => Number(v) || 0);
    arr2B = (h.tx_mbps || []).map(v => Number(v) || 0);
    unit2 = 'Mbps'; col2 = cGreen;
    yMax2 = Math.ceil(Math.max(10, ...arr2, ...arr2B) * 1.15);
    put($('mSubChartTitle'), `<b>WAN throughput</b> · download &amp; upload Mbps`);
  } else {
    arr2 = (h.mem_used_mb && h.mem_used_mb.length === n)
      ? h.mem_used_mb.map(v => Number(v) || 0)
      : (h.mem_pct || []).map(p => Math.round((Number(p) || 0) * totMb / 100));
    unit2 = 'MB'; col2 = cBlue; yMax2 = totMb;
    put($('mSubChartTitle'), `<b>Memory used</b> · dashed line: all ${totMb} MB`);
  }

  const span2 = Math.max(1, yMax2 - yMin2);
  const yp2 = v => 12 + ph2 - (Math.max(0, Math.min(span2, v - yMin2)) / span2) * ph2;

  ct2.strokeStyle = hair; ct2.lineWidth = 1; ct2.font = `11px ${font}`; ct2.fillStyle = ink2; ct2.textAlign = 'left'; ct2.textBaseline = 'middle';
  [0, 0.5, 1].forEach((f, idx) => {
    const y = 12 + ph2 * f;
    const val = Math.round(yMax2 - span2 * f);
    ct2.setLineDash(idx === 0 ? [3, 3] : idx === 2 ? [] : [2, 3]);
    ct2.strokeStyle = (idx === 0 && M.subChart === 'mem') ? rgba(ink1, 0.35) : hair;
    ct2.beginPath(); ct2.moveTo(padL, y); ct2.lineTo(cBot.w - padR, y); ct2.stroke();
    ct2.fillText(idx === 0 && M.subChart === 'mem' ? `${val} MB` : String(val), cBot.w - padR + 6, y);
  });
  ct2.setLineDash([]);

  const drawCurve2 = (vals, hex, fillA) => {
    ct2.beginPath();
    for (let i = 0; i < n; i++) {
      const x = xp(i), y = yp2(vals[i]);
      if (i === 0) ct2.moveTo(x, y); else ct2.lineTo(x, y);
    }
    ct2.strokeStyle = hex; ct2.lineWidth = 1.8; ct2.stroke();
    if (fillA > 0) {
      ct2.lineTo(xp(n - 1), 12 + ph2); ct2.lineTo(xp(0), 12 + ph2); ct2.closePath();
      const grad = ct2.createLinearGradient(0, 12, 0, 12 + ph2);
      grad.addColorStop(0, rgba(hex, fillA)); grad.addColorStop(1, rgba(hex, 0.03));
      ct2.fillStyle = grad; ct2.fill();
    }
  };
  drawCurve2(arr2, col2, 0.30);
  if (arr2B) drawCurve2(arr2B, cCyan, 0.14);

  ct2.fillStyle = ink2; ct2.font = `11px ${font}`; ct2.textBaseline = 'top';
  [0, Math.floor((n - 1) / 3), Math.floor(2 * (n - 1) / 3), n - 1].forEach((i, k) => {
    ct2.textAlign = k === 0 ? 'left' : k === 3 ? 'right' : 'center';
    ct2.fillText(fmtClock(ts[i]), xp(i), 12 + ph2 + 5);
  });

  // Synchronized crosshair & live readout
  const idx = M.hi != null ? M.hi : n - 1;
  if (M.hi != null) {
    const cx = xp(idx);
    [ [ct1, padT, ph1], [ct2, 12, ph2] ].forEach(([ctx, t0, h0]) => {
      ctx.save(); ctx.strokeStyle = ink2; ctx.lineWidth = 1; ctx.setLineDash([3, 3]);
      ctx.beginPath(); ctx.moveTo(cx, t0); ctx.lineTo(cx, t0 + h0); ctx.stroke(); ctx.restore();
    });
    ct2.beginPath(); ct2.arc(cx, yp2(arr2[idx]), 3.5, 0, Math.PI * 2); ct2.fillStyle = col2; ct2.fill();
  }

  const timeLbl = new Date((ts[idx] || 0) * 1000).toLocaleTimeString([], { hour12: false });
  if (M.subChart === 'wan') {
    $('mChartRead').textContent = `${timeLbl} · ↓ ${arr2[idx].toFixed(2)} Mbps · ↑ ${(arr2B[idx] || 0).toFixed(2)} Mbps`;
  } else if (M.subChart === 'temp') {
    $('mChartRead').textContent = `${timeLbl} · ${arr2[idx].toFixed(1)} °C · CPU ${lTot[idx].toFixed(1)}%`;
  } else {
    $('mChartRead').textContent = `${timeLbl} · CPU ${lTot[idx].toFixed(1)}% · Mem ${Math.round(arr2[idx])} ${unit2}`;
  }
}

function drawDrill() {
  const el = $('mDrillPanel'), rt = M.rt;
  if (!el) return;
  if (!M.drill || !rt) { el.hidden = true; put(el, ''); return; }
  el.hidden = false;
  if (M.drill === 'cpu') {
    const c = rt.cpu || {}, psi = rt.psi;
    const pol = (c.policies || []).map(p => `${p.cur_mhz || '?'} MHz (${p.gov || '?'})`).join(', ');
    const psiStr = psi ? [psi.cpu && `CPU ${psi.cpu.some10}%`, psi.memory && `Mem ${psi.memory.some10}%`, psi.io && `IO ${psi.io.some10}%`].filter(Boolean).join(' · ') : 'Not exposed';
    put(el, `<div class="mdrill-panel">
      <div class="mcores">${(c.core_pct || []).map((v, i) => `
        <div class="mcore"><span>Core ${i}</span><div class="mtrk"><i style="width:${Math.max(0, Math.min(100, v))}%;background:${v > 85 ? 'var(--red)' : v > 60 ? 'var(--yellow)' : 'var(--blue)'}"></i></div><b class="mnum">${fmtPct(v)}</b></div>`).join('')}</div>
      <div class="kv cols2">
        <div><span class="k">CPU clock / gov</span><span class="v">${esc(pol || 'Unknown')}</span></div>
        <div><span class="k">Kernel PSI (10s)</span><span class="v mnum">${esc(psiStr)}</span></div>
        <div><span class="k">Context switches / IRQ</span><span class="v mnum">${c.ctxt_s != null ? `${c.ctxt_s}/s · ${c.intr_s ?? '—'}/s` : '—'}</span></div>
        <div><span class="k">Tasks &amp; throttles</span><span class="v mnum">${c.run_tasks ?? '—'} runnable / ${c.total_tasks ?? '—'} total · ${c.throttle_count || 0} throttles</span></div>
      </div>
    </div>`);
  } else {
    const mm = rt.memory || {}, vm = rt.vmstat || {}, zr = (rt.zram || [])[0];
    put(el, `<div class="mdrill-panel">
      <div class="kv cols2">
        <div><span class="k">Apps (AnonPages)</span><span class="v mnum">${fmtMB(mm.anon_bytes)}</span></div>
        <div><span class="k">Page cache (reclaimable)</span><span class="v mnum">${fmtMB(mm.page_cache_bytes)}</span></div>
        <div><span class="k">/tmp tmpfs (Shmem)</span><span class="v mnum">${fmtMB(mm.tmpfs_shmem_bytes)}</span></div>
        <div><span class="k">Slab (Recl / Unrecl)</span><span class="v mnum">${fmtMB(mm.slab_recl_bytes)} / ${fmtMB(mm.slab_unrecl_bytes)}</span></div>
        <div><span class="k">Swap / ZRAM</span><span class="v mnum">${zr ? `${fmtMB(zr.orig_bytes)} → ${fmtMB(zr.mem_used_bytes)} (${zr.ratio}×)` : mm.swap_total_bytes ? `${fmtMB(mm.swap_used_bytes)} / ${fmtMB(mm.swap_total_bytes)}` : 'Off'}</span></div>
        <div><span class="k">Major faults / Swap rate</span><span class="v mnum">${vm.majflt_s != null ? `${vm.majflt_s}/s · ${(vm.swap_in_s || 0) + (vm.swap_out_s || 0)}/s` : '—'}</span></div>
      </div>
    </div>`);
  }
}

function drawServices() {
  const rt = M.rt, el = $('mSrvCard');
  if (!el) return;
  if (!rt) { put(el, '<div class="th"><h2>Subsystems &amp; processes</h2></div><p class="note">Waiting for first sample…</p>'); return; }
  const subs = Array.isArray(rt.subsystems) && rt.subsystems.length ? rt.subsystems : null;
  const pr = rt.processes || {}, list = Array.isArray(pr.list) ? pr.list.slice() : [];
  const useSub = M.srvTab === 'sub' && subs;
  const rows = (useSub ? subs.slice() : list).sort((a, b) =>
    M.srvSort === 'mem' ? ((b.rss_bytes || 0) - (a.rss_bytes || 0)) : ((b.cpu_pct || 0) - (a.cpu_pct || 0))
  );
  const maxCpu = Math.max(10, ...rows.map(r => r.cpu_pct || 0));
  const maxMem = Math.max(1, ...rows.map(r => r.rss_bytes || 0));

  put(el, `
    <div class="th">
      <div><h2>${useSub ? 'Services &amp; subsystems' : 'Top processes (~10s)'}</h2><span class="note">${useSub ? 'Live attribution across router subsystems' : pr.supported === false ? `Disabled on <${pr.min_ram_mb || 128} MB RAM` : 'Individual Linux PIDs by CPU &amp; RSS'}</span></div>
      <div class="macts">
        <div class="chips">
          ${subs ? `<button class="chip ${M.srvTab === 'sub' ? 'on' : ''}" data-srvtab="sub">Subsystems</button>` : ''}
          <button class="chip ${!useSub ? 'on' : ''}" data-srvtab="proc">PIDs</button>
        </div>
        <div class="chips">
          <button class="chip ${M.srvSort === 'cpu' ? 'on' : ''}" data-srvsort="cpu">Processor</button>
          <button class="chip ${M.srvSort === 'mem' ? 'on' : ''}" data-srvsort="mem">Memory</button>
        </div>
      </div>
    </div>
    <div class="msrv-list">
      <div class="msrv-hd"><span>Service</span><span>Processor</span><span>Avg</span><span class="r">Memory</span><span></span></div>
      ${rows.map(r => {
        const key = String(r.id || r.pid || r.name);
        const col = r.color || 'var(--blue)';
        const pct = M.srvSort === 'mem' ? ((r.rss_bytes || 0) * 100 / maxMem) : ((r.cpu_pct || 0) * 100 / maxCpu);
        const open = !!M.expanded[key];
        const ds = useSub ? (r.note || '') : `PID ${r.pid}${r.state ? ' · ' + r.state : ''}${r.cmd ? ' · ' + r.cmd : ''}`;
        return `<div class="msrv-row" data-srvrow="${esc(key)}">
          <div class="msrv-top">
            <div class="msrv-who"><i class="msrv-dot" style="background:${col}"></i><div style="min-width:0"><div class="msrv-nm">${esc(r.name)}</div><div class="msrv-ds">${esc(ds)}</div></div></div>
            <div class="msrv-bar"><div class="mtrk"><i style="width:${Math.max(2, Math.min(100, pct))}%;background:${col}"></i></div><b class="mnum r">${fmtPct(r.cpu_pct)}</b></div>
            <span class="muted mnum">${r.avg_pct != null ? fmtPct(r.avg_pct) : '—'}</span>
            <span class="mnum r"><b>${r.rss_bytes ? fmtMB(r.rss_bytes) : '—'}</b></span>
            <span class="muted">${open ? '▾' : '›'}</span>
          </div>
          ${open ? `<div class="msrv-ext">${useSub ? `<span><b>PIDs:</b> ${r.pids && r.pids.length ? esc(r.pids.join(', ')) : 'Kernel / netifd'}</span>` : `<span><b>Command:</b> <span class="sen">${esc(r.cmd || r.name)}</span></span>`}<span><b>RSS:</b> ${fmtB(r.rss_bytes || 0)}</span></div>` : ''}
        </div>`;
      }).join('') || '<p class="note">Waiting for first process snapshot…</p>'}
    </div>`);
}

function drawDetails() {
  const rt = M.rt;
  const D = window.LK && window.LK.D && window.LK.D();
  const brd = D && D.router || {};
  if (!rt) {
    $('mSub').textContent = M.err ? `Telemetry unavailable: ${M.err}` : 'Waiting for first telemetry sample…';
    put($('mKpis'), '');
    put($('mSrvCard'), '<div class="th"><h2>Services &amp; subsystems</h2></div><p class="note">Waiting for first sample…</p>');
    put($('mPortsCard'), '<div class="th"><h2>Interfaces, link speeds &amp; drops</h2></div><p class="note">Waiting for first sample…</p>');
    put($('mStorageCard'), '<div class="th"><h2>Storage, UBI &amp; flash budget</h2></div><p class="note">Waiting for first sample…</p>');
    put($('mMemCard'), '<div class="th"><h2>Where memory &amp; ZRAM go</h2></div><p class="note">Waiting for first sample…</p>');
    put($('mPeaksCard'), '<div class="th"><h2>Busiest moments &amp; verdicts</h2></div><p class="note">Waiting for first sample…</p>');
    put($('mThermalCard'), '<div class="th"><h2>Thermals &amp; clocks</h2></div><p class="note">Waiting for first sample…</p>');
    put($('mNetCard'), '<div class="th"><h2>Packet engine &amp; conntrack</h2></div><p class="note">Waiting for first sample…</p>');
    return;
  }

  $('mSub').textContent = `${brd.model || 'OpenWrt router'}${brd.soc ? ' · ' + brd.soc : ''}${brd.kernel ? ' · Linux ' + brd.kernel : ''} · Up ${fmtDur(rt.uptime_s)}`;

  // 4 Hero KPIs
  const c = rt.cpu || {}, mm = rt.memory || {}, th = rt.thermal || {}, ct = rt.conntrack || {}, sn = rt.softnet || {}, zr = (rt.zram || [])[0];
  const h = currentHist() || {};
  const peakCpu = (h.cpu && h.cpu.length) ? Math.max(...h.cpu.map(x => Number(x) || 0)) : (c.busy_pct || 0);
  const usedMb = Math.round(((mm.total_bytes || 0) - (mm.avail_bytes || 0)) / 1048576);
  const totMb = Math.round((mm.total_bytes || 0) / 1048576);
  const availMb = Math.round((mm.avail_bytes || 0) / 1048576);
  const sensStr = (th.sensors || []).slice(0, 3).map(s => `${s.name.split(' ')[0]} ${s.temp_c.toFixed(0)}°`).join(' · ');
  const offTot = (ct.hw || 0) + (ct.sw || 0) + (ct.cpu || 0);
  const offPct = offTot > 0 ? Math.round(((ct.hw || 0) + (ct.sw || 0)) * 100 / offTot) : null;

  put($('mKpis'), `
    <div class="mkpi"><div class="mkpi-l">Processor</div><div class="mkpi-v">${c.busy_pct != null ? Math.round(c.busy_pct) + '%' : '—'}</div><div class="mkpi-s">${c.cores || 1} cores · load ${c.load1 ?? '—'} · peak ${peakCpu.toFixed(0)}%</div></div>
    <div class="mkpi"><div class="mkpi-l">Memory used</div><div class="mkpi-v">${usedMb} MB<small>of ${totMb} MB</small></div><div class="mkpi-s">${availMb} MB available${zr ? ` · ZRAM ${zr.ratio}×` : ''}</div></div>
    <div class="mkpi"><div class="mkpi-l">Temperature</div><div class="mkpi-v">${th.max_c != null ? Math.round(th.max_c) + ' °C' : '—'}</div><div class="mkpi-s">${esc(sensStr || 'Highest reading')}</div></div>
    <div class="mkpi"><div class="mkpi-l">Packet engine</div><div class="mkpi-v">${offPct != null ? offPct + '%' : (ct.count ?? '—')}<small>${offPct != null ? 'offloaded' : 'flows'}</small></div><div class="mkpi-s">${ct.count ?? '—'} / ${ct.max ?? '—'} flows · ${sn.dropped || 0} drops</div></div>
  `);

  drawDrill();
  drawServices();

  // Where Memory & ZRAM Go
  const tot = mm.total_bytes || 1;
  const memSegs = [
    ['Apps (Anon)', mm.anon_bytes || 0, '--blue', 'Active programs & services running in RAM'],
    ['/tmp (Shmem)', mm.tmpfs_shmem_bytes || 0, '--cyan', 'Temporary files & telemetry kept in RAM'],
    ['Kernel & Slab', (mm.slab_bytes || 0) + (mm.kernel_bytes || 0), '--yellow', 'Conntrack flow tables, buffers & kernel stacks'],
    ['Buffers & Cache', (mm.page_cache_bytes || 0) + (mm.buffers_bytes || 0), '--t2', 'Reclaimable disk/page cache returned instantly on demand'],
    ['Free', mm.free_bytes || 0, '--green', 'Immediately unallocated RAM'],
  ];
  const vm = rt.vmstat || {};
  put($('mMemCard'), `
    <div class="th"><h2>Where memory goes</h2><span class="note mnum">${fmtMB(mm.avail_bytes || 0)} free+recl</span></div>
    <div class="mbar-stack lg" role="img" aria-label="Memory breakdown">
      ${memSegs.map(([lbl, b, col]) => `<i style="width:${Math.max(0, b * 100 / tot)}%;background:var(${col})" title="${lbl}: ${fmtB(b)}"></i>`).join('')}
    </div>
    <div class="kv">
      ${memSegs.map(([lbl, b, col, note]) => `<div><span class="k"><i style="display:inline-block;width:8px;height:8px;border-radius:2px;background:var(${col});margin-right:6px"></i>${lbl}</span><span class="v mnum">${fmtMB(b)}</span></div>`).join('')}
      <div><span class="k">Slab (Recl / Unrecl)</span><span class="v mnum">${fmtMB(mm.slab_recl_bytes || 0)} / ${fmtMB(mm.slab_unrecl_bytes || 0)}</span></div>
      <div><span class="k">Dirty / Writeback</span><span class="v mnum">${fmtB(mm.dirty_bytes || 0)} / ${fmtB(mm.writeback_bytes || 0)}</span></div>
      <div><span class="k">${zr ? `ZRAM (${esc(zr.name)} · ${esc(zr.algo || 'lzo')})` : 'Swap usage'}</span><span class="v mnum">${zr ? `${fmtMB(zr.orig_bytes)} → ${fmtMB(zr.mem_used_bytes)} (${zr.ratio}×)` : mm.swap_total_bytes ? `${fmtMB(mm.swap_used_bytes || 0)} / ${fmtMB(mm.swap_total_bytes)}` : 'Off'}</span></div>
      <div><span class="k">Major faults / Swap rate</span><span class="v mnum">${vm.majflt_s != null ? `${vm.majflt_s}/s · ${(vm.swap_in_s || 0) + (vm.swap_out_s || 0)}/s` : '—'}</span></div>
    </div>`);

  // Busiest Moments & Verdicts
  const vlist = rt.verdicts || [], peaks = rt.peaks || [];
  put($('mPeaksCard'), `
    <div class="th"><h2>Busiest moments &amp; verdicts</h2><span class="note">Click peak to jump</span></div>
    <div class="mverdicts">${vlist.map(v => `<div class="verdict lv-${esc(v.level || 'info')}" role="status"><div><b>${esc(v.title)}</b><span class="note">${esc(v.detail)}</span></div></div>`).join('')}</div>
    ${peaks.length ? `<div>${peaks.slice(0, 4).map(p => `
      <div class="mpeak" data-peakts="${p.ts}">
        <div class="mpeak-l"><span class="muted mnum">${fmtClock(p.ts)}</span><i class="msrv-dot" style="margin:0;background:${esc(p.color || 'var(--blue)')}"></i><b>${esc(p.name)}</b></div>
        <span class="mnum">${p.pct}% CPU ›</span>
      </div>`).join('')}</div>` : ''}`);

  // Thermals & Per-Core
  const sens = th.sensors || [], cools = th.cooling || [], fans = th.fans || [];
  put($('mThermalCard'), `
    <div class="th"><h2>Thermals &amp; cores</h2><span class="note mnum">${th.max_c != null ? `Peak ${th.max_c.toFixed(1)} °C` : 'Passive'}</span></div>
    <div class="msens">${sens.map(s => `<div class="mcore"><span>${esc(s.name)}</span><div class="mtrk"><i style="width:${Math.max(0, Math.min(100, s.temp_c))}%;background:${s.temp_c >= 80 ? 'var(--red)' : s.temp_c >= 65 ? 'var(--yellow)' : 'var(--green)'}"></i></div><b class="mnum">${s.temp_c.toFixed(1)} °C</b></div>`).join('') || '<p class="note">No kernel temperature sensor.</p>'}</div>
    <div class="kv">
      ${cools.map(cl => `<div><span class="k">${esc(cl.type)}</span><span class="v mnum">State ${cl.cur} / ${cl.max}</span></div>`).join('')}
      ${fans.map(f => `<div><span class="k">Fan ${esc(f.name)}</span><span class="v mnum">${f.rpm != null ? f.rpm + ' RPM' : f.pwm + ' PWM'}</span></div>`).join('')}
      <div><span class="k">Per-core CPU</span><span class="v mnum">${(c.core_pct || []).map(v => Math.round(v) + '%').join(' · ') || '—'}</span></div>
    </div>`);

  // Packet Engine & Conntrack
  const sk = rt.sockstat || {}, fd = rt.fd || {};
  const ctot = Math.max(1, (ct.hw || 0) + (ct.sw || 0) + (ct.cpu || 0));
  const hasOff = ct.hw != null || ct.sw != null;
  put($('mNetCard'), `
    <div class="th"><h2>Packet engine &amp; conntrack</h2><span class="note mnum">${ct.count ?? '—'} / ${ct.max ?? '—'}</span></div>
    ${hasOff ? `<div class="mbar-stack"><i style="width:${(ct.hw || 0) * 100 / ctot}%;background:var(--green)"></i><i style="width:${(ct.sw || 0) * 100 / ctot}%;background:var(--blue)"></i><i style="width:${(ct.cpu || 0) * 100 / ctot}%;background:var(--yellow)"></i></div>
      <div class="mleg"><span><i style="background:var(--green)"></i>HW <b>${ct.hw || 0}</b></span><span><i style="background:var(--blue)"></i>SW <b>${ct.sw || 0}</b></span><span><i style="background:var(--yellow)"></i>CPU <b>${ct.cpu || 0}</b></span></div>` : ''}
    <div class="kv">
      <div><span class="k">Softnet RX rate</span><span class="v mnum">${sn.pps != null ? `${sn.pps} pkt/s (q=${sn.queue_len ?? 0})` : '—'}</span></div>
      <div><span class="k">Drops / NAPI squeeze</span><span class="v mnum ${(sn.dropped || 0) > 0 ? 'warn' : ''}">${sn.dropped ?? '—'} / ${sn.squeezed ?? '—'}</span></div>
      <div><span class="k">Sockets (TCP / TW / UDP)</span><span class="v mnum">${sk.tcp_inuse ?? '—'} / ${sk.tcp_tw ?? '—'} / ${sk.udp_inuse ?? '—'}</span></div>
      <div><span class="k">Socket memory</span><span class="v mnum">${sk.tcp_mem_bytes != null ? `${fmtB(sk.tcp_mem_bytes)} · ${fmtB(sk.udp_mem_bytes || 0)}` : '—'}</span></div>
      <div><span class="k">File descriptors</span><span class="v mnum">${fd.open != null ? `${fd.open} / ${fd.max} (${fd.pct}%)` : '—'}</span></div>
    </div>`);

  // Interfaces Table
  const ports = rt.ports || [];
  put($('mPortsCard'), `
    <div class="th"><h2>Interfaces, link speed &amp; flaps</h2><span class="note mnum">${ports.length} interfaces</span></div>
    <div class="tblwrap"><table class="log mtbl"><thead><tr><th>Interface</th><th>Link</th><th>Driver</th><th class="r">RX</th><th class="r">TX</th><th class="r">Flaps</th><th class="r">Drops/Err</th></tr></thead><tbody>
      ${ports.map(p => `<tr>
        <td><b>${esc(p.name)}</b>${p.role ? ` <span class="note">${esc(p.role)}</span>` : ''}${p.usb_speed_mbps === 480 && p.speed_mbps >= 1000 ? ' <span class="red small">USB 2.0</span>' : ''}</td>
        <td><span class="${p.up ? 'ok' : 'muted'}">${esc(p.state)}</span>${p.speed_mbps ? ` · ${p.speed_mbps}M${p.duplex ? ' ' + esc(p.duplex) : ''}` : ''}</td>
        <td class="muted">${esc(p.driver || '—')}</td>
        <td class="r mnum">${fmtR(p.rx_bps)}</td><td class="r mnum">${fmtR(p.tx_bps)}</td>
        <td class="r mnum">${p.carrier_downs ?? '—'}</td>
        <td class="r mnum">${(p.rx_drops || 0) + (p.tx_drops || 0)} / ${(p.rx_errs || 0) + (p.tx_errs || 0)}</td>
      </tr>`).join('') || '<tr><td colspan="7" class="note">No interfaces sampled.</td></tr>'}
    </tbody></table></div>`);

  // Storage & UBI Wear
  const sto = rt.storage || [], fl = rt.flash || {}, wr = rt.writes || {}, ubis = fl.ubis || [], mtds = fl.mtds || [];
  put($('mStorageCard'), `
    <div class="th"><h2>Storage, MTD/UBI &amp; flash write budget</h2><span class="note mnum">${fmtB(wr.today_bytes || 0)} / ${wr.budget_mb || 25} MB</span></div>
    <div class="mcores">${sto.map(s => `<div class="mcore"><span title="${esc(s.dev)} (${esc(s.fstype)})">${esc(s.mount)}${s.readonly ? ' [RO]' : ''}</span><div class="mtrk"><i style="width:${Math.min(100, s.used_pct || 0)}%;background:${s.used_pct >= 88 || s.readonly ? 'var(--red)' : 'var(--blue)'}"></i></div><b class="mnum">${s.used_pct}% · ${fmtB(s.free_bytes)} free</b></div>`).join('') || '<p class="note">No mounts.</p>'}</div>
    <div class="kv cols2">
      ${sto.filter(s => s.inodes_total).slice(0, 2).map(s => `<div><span class="k">${esc(s.mount)} inodes free</span><span class="v mnum">${fmtShort(s.inodes_free)} / ${fmtShort(s.inodes_total)}</span></div>`).join('')}
      ${ubis.map(u => `<div><span class="k">${esc(u.id)} wear / bad PEBs</span><span class="v mnum">${u.max_ec ?? '—'} EC · ${u.bad_pebs ?? 0} bad · ${u.avail_pebs ?? '—'} avail</span></div>`).join('')}
      <div><span class="k">MTD partitions</span><span class="v mnum">${mtds.length} detected</span></div>
    </div>`);
}

function exportData(kind) {
  if (!M.rt) { toast('No telemetry data to export yet'); return; }
  let blob, name;
  if (kind === 'json') {
    blob = new Blob([JSON.stringify(M.rt, null, 2)], { type: 'application/json' });
    name = `jiospidown-metrics-${M.rt.ts || 'now'}.json`;
  } else {
    const h = currentHist() || {}, ts = h.ts || [];
    const lines = ['timestamp,cpu_pct,sys_pct,iow_pct,softirq_pct,mem_used_mb,mem_pct,temp_c,wan_rx_mbps,wan_tx_mbps,conntrack,ct_hw,ct_sw'];
    for (let i = 0; i < ts.length; i++) {
      lines.push([ts[i], h.cpu[i], h.sys[i], h.iow[i], h.sirq[i], h.mem_used_mb && h.mem_used_mb[i], h.mem_pct[i], h.temp_c[i], h.rx_mbps[i], h.tx_mbps[i], h.ct[i], h.ct_hw[i], h.ct_sw[i]].join(','));
    }
    blob = new Blob([lines.join('\n') + '\n'], { type: 'text/csv' });
    name = `jiospidown-metrics-${M.rt.ts || 'now'}.csv`;
  }
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a'); a.href = url; a.download = name; a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
  toast(`Downloaded ${name}`);
}

async function fetchRt() {
  if (M.busy || M.paused || !active()) return;
  M.busy = true;
  try {
    const r = await call('x', 'rt');
    M.rt = r; M.err = ''; M.lastOk = Date.now();
    renderAll();
  } catch (e) {
    M.err = (e && e.detail) || (e && e.message) || 'not available';
    renderAll();
  } finally {
    M.busy = false;
  }
}

function renderAll() {
  ensureDOM();
  drawDetails();
  drawCharts();
}

function schedule() {
  if (M.timer) return;
  M.timer = setInterval(() => {
    if (!active() || document.hidden) {
      clearInterval(M.timer); M.timer = 0;
      return;
    }
    fetchRt();
  }, 1000);
}

function draw() {
  ensureDOM();
  renderAll();
  if (!M.paused && active()) {
    if (!M.rt || Date.now() - M.lastOk > 950) fetchRt();
    schedule();
  }
}

document.addEventListener('visibilitychange', () => {
  if (!document.hidden && active() && !M.paused) draw();
});

window.JSP_METRICS = { draw, renderAll, fmtR, fmtPct, _state: M };
})();
