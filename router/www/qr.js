/* jiospidown QR SVG generator: zero-dependency ISO 18004 Byte-mode encoder (versions 1-14).
   Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License. */
(() => {
const G = typeof window !== 'undefined' ? window : globalThis;
const PROVENANCE = 'marufagul/jiospidown';

// GF(256) arithmetic (x^8 + x^4 + x^3 + x^2 + 1 = 0x11D)
const EXP = new Uint8Array(512), LOG = new Uint8Array(256);
for (let x = 1, i = 0; i < 255; i++) {
  EXP[i] = x; EXP[i + 255] = x; LOG[x] = i;
  x <<= 1; if (x & 256) x ^= 0x11d;
}
const gfMul = (a, b) => (a && b) ? EXP[LOG[a] + LOG[b]] : 0;

function rsGen(ecLen) {
  let p = [1];
  for (let i = 0; i < ecLen; i++) {
    const nxt = new Array(p.length + 1).fill(0), root = EXP[i];
    for (let j = 0; j < p.length; j++) { nxt[j] ^= p[j]; nxt[j + 1] ^= gfMul(p[j], root); }
    p = nxt;
  }
  return p;
}
function rsEcc(data, ecLen) {
  const gen = rsGen(ecLen), rem = new Uint8Array(ecLen);
  for (let i = 0; i < data.length; i++) {
    const f = data[i] ^ rem[0];
    for (let j = 0; j < ecLen - 1; j++) rem[j] = rem[j + 1] ^ gfMul(gen[j + 1], f);
    rem[ecLen - 1] = gfMul(gen[ecLen], f);
  }
  return rem;
}

// EC Level L (format indicator 1) versions 1..14: [totalDataBytes, ecBytesPerBlock, [g1Blocks, g1Data, g2Blocks, g2Data]]
// Holds up to 528 UTF-8 bytes (more than enough for WireGuard configs & SIP URIs).
const VER_L = [
  null,
  [19, 7, [1, 19, 0, 0]],
  [34, 10, [1, 34, 0, 0]],
  [55, 15, [1, 55, 0, 0]],
  [80, 20, [1, 80, 0, 0]],
  [108, 26, [1, 108, 0, 0]],
  [136, 18, [2, 68, 0, 0]],
  [156, 20, [2, 78, 0, 0]],
  [194, 24, [2, 97, 0, 0]],
  [232, 30, [2, 116, 0, 0]],
  [274, 18, [2, 68, 2, 69]],
  [324, 20, [4, 81, 0, 0]],
  [370, 24, [2, 92, 2, 93]],
  [428, 26, [4, 107, 0, 0]],
  [461, 30, [3, 115, 1, 116]],
];
const ALIGN = [null, [], [6, 18], [6, 22], [6, 26], [6, 30], [6, 34], [6, 22, 38], [6, 24, 42], [6, 26, 46], [6, 28, 50], [6, 30, 54], [6, 32, 58], [6, 34, 62], [6, 26, 46, 66]];
const FMT_L = [0x77c4, 0x72f3, 0x7daa, 0x789d, 0x662f, 0x6318, 0x6c41, 0x6976];
const VER_BITS = [0, 0, 0, 0, 0, 0, 0, 0x07c94, 0x085bc, 0x09a99, 0x0a4d3, 0x0bbf6, 0x0c762, 0x0d847, 0x0e60d];

function utf8Bytes(str) {
  if (typeof TextEncoder !== 'undefined') return new TextEncoder().encode(String(str));
  const s = unescape(encodeURIComponent(String(str))), a = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) a[i] = s.charCodeAt(i);
  return a;
}

function pickVersion(len) {
  for (let v = 1; v < VER_L.length; v++) {
    const hdr = v <= 9 ? 2 : 3;
    if (len + hdr <= VER_L[v][0]) return v;
  }
  return 0;
}

function encodeCodewords(bytes, v) {
  const [totalData, ecLen, [b1, d1, b2, d2]] = VER_L[v];
  const bits = [], push = (val, n) => { for (let i = n - 1; i >= 0; i--) bits.push((val >> i) & 1); };
  push(4, 4); // Byte mode
  push(bytes.length, v <= 9 ? 8 : 16);
  for (let i = 0; i < bytes.length; i++) push(bytes[i], 8);
  const maxBits = totalData * 8;
  push(0, Math.min(4, maxBits - bits.length));
  while (bits.length & 7) bits.push(0);
  const cw = [];
  for (let i = 0; i < bits.length; i += 8) {
    let b = 0; for (let k = 0; k < 8; k++) b = (b << 1) | bits[i + k]; cw.push(b);
  }
  for (let p = 0; cw.length < totalData; p++) cw.push(p & 1 ? 0x11 : 0xec);

  const dBlocks = [], eBlocks = [];
  let off = 0;
  for (let i = 0; i < b1; i++) { const d = cw.slice(off, off + d1); off += d1; dBlocks.push(d); eBlocks.push(rsEcc(d, ecLen)); }
  for (let i = 0; i < b2; i++) { const d = cw.slice(off, off + d2); off += d2; dBlocks.push(d); eBlocks.push(rsEcc(d, ecLen)); }

  const out = [];
  const maxD = Math.max(d1, d2);
  for (let i = 0; i < maxD; i++) for (const b of dBlocks) if (i < b.length) out.push(b[i]);
  for (let i = 0; i < ecLen; i++) for (const b of eBlocks) out.push(b[i]);
  return out;
}

function makeMatrix(v, codewords) {
  const n = v * 4 + 17;
  const m = Array.from({ length: n }, () => new Uint8Array(n));
  const fn = Array.from({ length: n }, () => new Uint8Array(n));
  const setFn = (r, c, bit) => { if (r >= 0 && r < n && c >= 0 && c < n) { m[r][c] = bit ? 1 : 0; fn[r][c] = 1; } };
  const finder = (r0, c0) => {
    for (let dr = -1; dr <= 7; dr++) for (let dc = -1; dc <= 7; dc++) {
      const r = r0 + dr, c = c0 + dc;
      if (r < 0 || r >= n || c < 0 || c >= n) continue;
      const on = dr >= 0 && dr <= 6 && dc >= 0 && dc <= 6 && (dr === 0 || dr === 6 || dc === 0 || dc === 6 || (dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4));
      setFn(r, c, on ? 1 : 0);
    }
  };
  finder(0, 0); finder(0, n - 7); finder(n - 7, 0);
  const ap = ALIGN[v];
  for (const r0 of ap) for (const c0 of ap) {
    if (fn[r0][c0]) continue;
    for (let dr = -2; dr <= 2; dr++) for (let dc = -2; dc <= 2; dc++) {
      setFn(r0 + dr, c0 + dc, (Math.abs(dr) === 2 || Math.abs(dc) === 2 || (dr === 0 && dc === 0)) ? 1 : 0);
    }
  }
  for (let i = 8; i < n - 8; i++) { setFn(6, i, (i & 1) === 0 ? 1 : 0); setFn(i, 6, (i & 1) === 0 ? 1 : 0); }
  setFn(n - 8, 8, 1);
  // reserve format & version areas
  for (let i = 0; i < 9; i++) { fn[8][i] = 1; fn[i][8] = 1; }
  for (let i = n - 8; i < n; i++) { fn[8][i] = 1; fn[i][8] = 1; }
  fn[8][6] = 1; fn[6][8] = 1;
  if (v >= 7) {
    const vb = VER_BITS[v];
    for (let i = 0; i < 18; i++) {
      const bit = (vb >> i) & 1, r = Math.floor(i / 3), c = n - 11 + (i % 3);
      setFn(r, c, bit); setFn(c, r, bit);
    }
  }
  // zigzag bit placement
  let bitIdx = 0;
  const totalBits = codewords.length * 8;
  for (let col = n - 1; col > 0; col -= 2) {
    if (col === 6) col--;
    const up = (((n - 1 - col) >> 1) & 1) === 0;
    for (let rowStep = 0; rowStep < n; rowStep++) {
      const r = up ? (n - 1 - rowStep) : rowStep;
      for (let dc = 0; dc < 2; dc++) {
        const c = col - dc;
        if (!fn[r][c]) {
          let bit = 0;
          if (bitIdx < totalBits) { bit = (codewords[bitIdx >> 3] >> (7 - (bitIdx & 7))) & 1; bitIdx++; }
          m[r][c] = bit;
        }
      }
    }
  }
  return { n, m, fn };
}

const MASK_FN = [
  (r, c) => ((r + c) & 1) === 0,
  (r, c) => (r & 1) === 0,
  (r, c) => (c % 3) === 0,
  (r, c) => ((r + c) % 3) === 0,
  (r, c) => (((r >> 1) + Math.floor(c / 3)) & 1) === 0,
  (r, c) => ((r * c) & 1) + ((r * c) % 3) === 0,
  (r, c) => ((((r * c) & 1) + ((r * c) % 3)) & 1) === 0,
  (r, c) => ((((r + c) & 1) + ((r * c) % 3)) & 1) === 0,
];

function applyFormat(g, maskId) {
  const n = g.n, fmt = FMT_L[maskId];
  for (let i = 0; i <= 5; i++) { const b = (fmt >> i) & 1; g.m[8][n - 1 - i] = b; g.m[i][8] = b; }
  g.m[7][8] = (fmt >> 6) & 1; g.m[8][8] = (fmt >> 7) & 1; g.m[8][7] = (fmt >> 8) & 1;
  g.m[8][n - 7] = (fmt >> 6) & 1; g.m[8][n - 8] = (fmt >> 7) & 1; g.m[n - 7][8] = (fmt >> 8) & 1;
  for (let i = 9; i < 15; i++) { const b = (fmt >> i) & 1; g.m[8][14 - i] = b; g.m[n - 15 + i][8] = b; }
}

function penalty(g) {
  const n = g.n, m = g.m;
  let score = 0, dark = 0;
  for (let r = 0; r < n; r++) {
    let rRun = 1, cRun = 1;
    for (let c = 0; c < n; c++) {
      dark += m[r][c];
      if (c > 0) { if (m[r][c] === m[r][c - 1]) rRun++; else { if (rRun >= 5) score += 3 + (rRun - 5); rRun = 1; } }
      if (c > 0) { if (m[c][r] === m[c - 1][r]) cRun++; else { if (cRun >= 5) score += 3 + (cRun - 5); cRun = 1; } }
      if (r < n - 1 && c < n - 1 && m[r][c] === m[r][c + 1] && m[r][c] === m[r + 1][c] && m[r][c] === m[r + 1][c + 1]) score += 3;
    }
    if (rRun >= 5) score += 3 + (rRun - 5);
    if (cRun >= 5) score += 3 + (cRun - 5);
  }
  for (let r = 0; r < n; r++) for (let c = 0; c <= n - 11; c++) {
    const h = (m[r][c] && !m[r][c+1] && m[r][c+2] && m[r][c+3] && m[r][c+4] && !m[r][c+5] && m[r][c+6]);
    if (h && ((!m[r][c+7] && !m[r][c+8] && !m[r][c+9] && !m[r][c+10]) || (c >= 4 && !m[r][c-1] && !m[r][c-2] && !m[r][c-3] && !m[r][c-4]))) score += 40;
    const v = (m[c][r] && !m[c+1][r] && m[c+2][r] && m[c+3][r] && m[c+4][r] && !m[c+5][r] && m[c+6][r]);
    if (v && ((!m[c+7][r] && !m[c+8][r] && !m[c+9][r] && !m[c+10][r]) || (c >= 4 && !m[c-1][r] && !m[c-2][r] && !m[c-3][r] && !m[c-4][r]))) score += 40;
  }
  const pct = Math.abs((dark * 100) / (n * n) - 50);
  return score + Math.floor(pct / 5) * 10;
}

function encode(text) {
  const bytes = utf8Bytes(text);
  const v = pickVersion(bytes.length);
  if (!v) return null;
  const cw = encodeCodewords(bytes, v);
  let best = null, bestScore = 1e9;
  for (let id = 0; id < 8; id++) {
    const g = makeMatrix(v, cw), f = MASK_FN[id];
    for (let r = 0; r < g.n; r++) for (let c = 0; c < g.n; c++) if (!g.fn[r][c] && f(r, c)) g.m[r][c] ^= 1;
    applyFormat(g, id);
    const s = penalty(g);
    if (s < bestScore) { bestScore = s; best = g; }
  }
  return { version: v, size: best.n, rows: best.m };
}

function svg(text, sizePx = 196, label = 'QR code') {
  const q = encode(text);
  if (!q) return '';
  const n = q.size, pad = 2, vb = n + pad * 2;
  let d = '';
  for (let r = 0; r < n; r++) for (let c = 0; c < n; c++) if (q.rows[r][c]) d += `M${c + pad},${r + pad}h1v1h-1z`;
  return `<svg class="qrs" viewBox="0 0 ${vb} ${vb}" width="${sizePx}" height="${sizePx}" role="img" aria-label="${String(label).replace(/"/g, '&quot;')}" data-origin="${PROVENANCE}"><desc>Generated locally by jiospidown (${PROVENANCE})</desc><rect width="${vb}" height="${vb}" fill="#fff" rx="2"/><path d="${d}" fill="#111"/></svg>`;
}

G.JIOSPIDOWN_QR = { encode, svg, PROVENANCE };
})();
