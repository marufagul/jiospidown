/* jiospidown Multi-AP & Mesh Satellites view (www/mesh.js):
   - Main router + wired/WDS/802.11s/relayd satellites with backhaul telemetry
   - Real 802.11s peer table (signal dBm, plink, expected Mbps, mpath next-hop)
   - 802.11k / 802.11v / 802.11r (FT mobility domain) roaming parity audit
   - Mesh-aware channel overlap advisor, ping-pong roamers & Add Satellite wizard */
(() => {
const { $, esc, toast } = window.JIOSPIDOWN_KIT;
const { call } = window.JIOSPIDOWN_CALL;

const put = (id, h) => {
  const el = typeof id === 'string' ? $(id) : id;
  if (el && el.__h !== h) { el.innerHTML = h; el.__h = h; }
};

const M = { data: null, busy: false, err: '', lastOk: 0, showAdd: false, built: false };
const active = () => { const s = $('v-mesh'); return !!(s && s.classList.contains('on')); };

function ensureDOM() {
  if (M.built) return;
  const host = $('meshBody');
  if (!host) return;
  M.built = true;
  put(host, `
    <div class="ms-head">
      <div>
        <h2 class="mh">Mesh &amp; satellites</h2>
        <p class="note" id="msSub">Loading access points, 802.11s peers and roaming parity…</p>
      </div>
      <div class="ms-acts">
        <button class="btn2 ghost" id="msRefresh">Refresh</button>
        <button class="btn2 ghost" data-go="topo">Open topology</button>
        <button class="btn2" id="msAddBtn">+ Add satellite</button>
      </div>
    </div>
    <div class="ms-kpis" id="msKpis"></div>
    <div id="msBanner"></div>
    <div id="msAddBox" hidden></div>
    <div class="card2" id="msNodesCard"></div>
    <div class="ms-grid">
      <div class="card2" id="msPeersCard"></div>
      <div class="card2" id="msRoamCard"></div>
    </div>
    <div class="ms-grid">
      <div class="card2" id="msChanCard"></div>
      <div class="card2" id="msCandCard"></div>
    </div>
  `);

  $('msRefresh').addEventListener('click', () => load(true));
  $('msAddBtn').addEventListener('click', () => { M.showAdd = !M.showAdd; renderAdd(); });

  host.addEventListener('click', async e => {
    const t = e.target;
    if (t.closest('#msAddCancel')) { M.showAdd = false; renderAdd(); return; }
    if (t.closest('#msProbeBtn')) {
      const ip4 = ($('msAddIp').value || '').trim();
      if (!ip4) return toast('Enter an IP address first', 'bad');
      try {
        const r = await call('x', 'mesh_probe', { ip4 });
        toast(r.reachable ? `${r.ip4}: ${r.runs} · ${r.rtt_ms ?? '—'} ms` : `${r.ip4} unreachable`, r.reachable ? '' : 'bad');
      } catch (err) { toast('Probe failed', 'bad'); }
      return;
    }
    if (t.closest('#msSaveBtn')) {
      const id = ($('msAddId').value || '').trim().toLowerCase().replace(/[^a-z0-9_-]/g, '');
      const name = ($('msAddName').value || '').trim();
      const ip4 = ($('msAddIp').value || '').trim();
      const mac = ($('msAddMac').value || '').trim();
      const mode = $('msAddMode').value;
      const parent = $('msAddParent').value || 'self';
      if (!id || !name || !ip4) return toast('ID, name and IP are required', 'bad');
      const body = { id, name, ip4, mode, parent };
      if (mac) body.mac = mac;
      try {
        M.data = await call('x', 'mesh_add', body);
        M.showAdd = false; renderAll(); toast(`Added satellite ${name}`);
      } catch (err) { toast((err && err.detail) || (err && err.code) || 'Could not add satellite', 'bad'); }
      return;
    }
    const del = t.closest('[data-msdel]');
    if (del) {
      try { M.data = await call('x', 'mesh_del', { id: del.dataset.msdel }); renderAll(); toast('Removed satellite'); }
      catch (err) { toast('Could not remove satellite', 'bad'); }
      return;
    }
    const cand = t.closest('[data-mscand]');
    if (cand) {
      const [ip, nm, mc] = cand.dataset.mscand.split('|');
      M.showAdd = true; renderAdd({ ip, name: nm, mac: mc });
    }
  });
}

function renderAdd(pre) {
  const box = $('msAddBox');
  if (!box) return;
  if (!M.showAdd) { box.hidden = true; put(box, ''); return; }
  box.hidden = false;
  const nodes = (M.data && M.data.nodes) || [];
  const p = pre || {};
  const defId = (p.name || '').toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_+|_+$/g, '').slice(0, 16) || '';
  put(box, `
    <div class="card2" style="margin-bottom:var(--s4)">
      <div class="th"><h2>Add mesh node or access point</h2><span class="note">Track wired APs, 802.11s mesh peers, WDS repeaters &amp; relayd boxes</span></div>
      <div class="ms-form">
        <input class="xin" id="msAddId" placeholder="Short ID (e.g. ap_bedroom)" maxlength="24" value="${esc(defId)}">
        <input class="xin" id="msAddName" placeholder="Friendly name (e.g. Bedroom AP)" maxlength="32" value="${esc(p.name || '')}">
        <input class="xin" id="msAddIp" placeholder="IPv4 address (e.g. 192.168.1.2)" value="${esc(p.ip || '')}">
        <input class="xin" id="msAddMac" placeholder="MAC (optional)" value="${esc(p.mac || '')}">
        <select class="xin" id="msAddMode">
          <option value="80211s">802.11s Mesh Backhaul</option>
          <option value="wired_ap" selected>Wired AP / Dumb AP</option>
          <option value="wds">WDS / Wireless Repeater</option>
          <option value="relayd">relayd Pseudo-Bridge</option>
          <option value="ping">Ping Monitor Only</option>
        </select>
        <select class="xin" id="msAddParent">
          ${nodes.map(n => `<option value="${esc(n.id)}">Parent: ${esc(n.name)}</option>`).join('') || '<option value="self">Parent: Main Router</option>'}
        </select>
      </div>
      <div class="ms-acts" style="padding-top:var(--s3)">
        <button class="btn2" id="msSaveBtn">Save satellite</button>
        <button class="btn2 ghost" id="msProbeBtn">Probe IP</button>
        <button class="btn2 ghost" id="msAddCancel">Cancel</button>
      </div>
    </div>`);
}

function bhBadge(n) {
  if (n.self) return '<span class="ms-pill ok">Root router</span>';
  const bh = n.backhaul || {};
  const kind = bh.kind || n.mode || 'ping';
  if (kind === '80211s') return `<span class="ms-pill mesh">802.11s${bh.signal_dbm != null ? ` · ${bh.signal_dbm} dBm` : ''}${bh.expected_mbps ? ` · ${bh.expected_mbps} Mbps` : ''}${bh.hops > 1 ? ` · ${bh.hops} hops` : ''}</span>`;
  if (kind === 'wds') return `<span class="ms-pill wds">WDS ${esc(bh.band || '5G')}${bh.signal_dbm != null ? ` · ${bh.signal_dbm} dBm` : ''}</span>`;
  if (kind === 'relayd') return '<span class="ms-pill st-warn">relayd (unrelayed)</span>';
  if (kind === 'wired_ap') {
    const slow = bh.speed_mbps && bh.speed_mbps < 1000;
    return `<span class="ms-pill ${slow ? 'st-warn' : 'ok'}">Wired ${bh.port ? esc(bh.port) + ' · ' : ''}${bh.speed_mbps ? (bh.speed_mbps >= 1000 ? (bh.speed_mbps / 1000) + 'G' : bh.speed_mbps + 'M') : 'link'}${slow ? ' (slow cable)' : ''}</span>`;
  }
  return '<span class="ms-pill">Ping only</span>';
}

function renderAll() {
  ensureDOM();
  const d = M.data;
  if (!d) {
    $('msSub').textContent = M.err || 'Loading mesh topology…';
    return;
  }
  const nodes = d.nodes || [];
  const sats = nodes.filter(n => !n.self);
  const upCnt = nodes.filter(n => n.state === 'ok').length;
  const peers = d.mesh_peers || [];
  const roamIssues = (d.roaming_audit && d.roaming_audit.issues) || [];
  const moves = (d.moves_today || []).length;
  const advice = d.channel_advice || [];
  const cands = d.candidates || [];

  $('msSub').textContent = d.companion
    ? 'Universal Companion mode: read-only satellite visibility (802.11s & LLDP require OpenWrt root)'
    : `${upCnt} of ${nodes.length} nodes online · ${peers.length} 802.11s peer links · ${d.relayed_count || 0} unrelayed clients`;

  put($('msKpis'), `
    <div class="mkpi"><div class="mkpi-l">Nodes online</div><div class="mkpi-v">${upCnt}<small>of ${nodes.length}</small></div><div class="mkpi-s">${sats.length} satellite APs</div></div>
    <div class="mkpi"><div class="mkpi-l">802.11s / LLDP links</div><div class="mkpi-v">${peers.length + (d.lldp || []).length}</div><div class="mkpi-s">${peers.length} mesh · ${(d.lldp || []).length} LLDP</div></div>
    <div class="mkpi"><div class="mkpi-l">Roams today</div><div class="mkpi-v">${moves}</div><div class="mkpi-s">${(d.ping_pong || []).length} ping-pong pairs</div></div>
    <div class="mkpi"><div class="mkpi-l">802.11k/v/r parity</div><div class="mkpi-v">${roamIssues.length ? `${roamIssues.length} warn` : 'Synced'}</div><div class="mkpi-s">${advice.length ? `${advice.length} channel overlap` : 'Clean RF plan'}</div></div>
  `);

  put($('msBanner'), d.companion ? '<div class="inset xr lv-info" style="margin-bottom:var(--s4)"><div><b>Companion mode</b><span class="note">802.11s mesh station dumps, mpath routing, LLDP and relayd unrelaying run natively on OpenWrt routers.</span></div></div>' : '');

  renderAdd();

  // Nodes hierarchy table
  const depthOf = n => {
    let lv = 0, cur = n.parent, guard = 0;
    while (cur && cur !== 'self' && guard < 4) { lv++; guard++; const p = nodes.find(x => x.id === cur); cur = p && p.parent; }
    return n.self ? 0 : Math.min(3, lv + 1);
  };
  put($('msNodesCard'), `
    <div class="th"><h2>Router &amp; satellite APs</h2><span class="note">${nodes.length} nodes</span></div>
    <div class="tblwrap"><table class="log ms-tbl"><thead><tr><th>Node</th><th>Backhaul</th><th>Radios</th><th class="r">Clients</th><th class="r">RTT</th><th class="r">Load / RAM</th><th class="r"></th></tr></thead><tbody>
      ${nodes.map(n => {
        const dp = depthOf(n);
        const radTxt = (n.radios || []).map(r => `${esc(r.band)}G ch${r.channel}${r.busy_pct != null ? ` (${r.busy_pct}%)` : ''}`).join(' · ') || '—';
        return `<tr class="${n.state === 'down' ? 'ms-down' : ''}">
          <td style="padding-left:${10 + dp * 18}px"><b>${esc(n.name)}</b><div class="note sen">${esc(n.model || '')}${n.ip4 ? ` · ${esc(n.ip4)}` : ''}</div></td>
          <td>${bhBadge(n)}</td>
          <td class="note">${radTxt}</td>
          <td class="r mnum nowrap">${n.clients ?? 0}${n.weak_clients ? ` <span class="ms-warn">(${n.weak_clients} weak)</span>` : ''}</td>
          <td class="r mnum">${n.backhaul && n.backhaul.rtt_ms != null ? n.backhaul.rtt_ms + ' ms' : (n.self ? '0 ms' : '—')}</td>
          <td class="r mnum">${n.cpu_pct != null ? n.cpu_pct + '%' : '—'}${n.mem_pct != null ? ` / ${n.mem_pct}%` : ''}</td>
          <td class="r">${n.self ? '' : `<button class="linkbtn" data-msdel="${esc(n.id)}">Remove</button>`}</td>
        </tr>`;
      }).join('')}
    </tbody></table></div>`);

  // 802.11s Mesh Peer Links + LLDP
  const mpaths = d.mesh_mpath || [];
  put($('msPeersCard'), `
    <div class="th"><h2>802.11s mesh peers &amp; paths</h2><span class="note">${peers.length} peers · ${mpaths.length} routes</span></div>
    ${peers.length ? `<div class="tblwrap"><table class="log"><thead><tr><th>Peer MAC</th><th>State</th><th class="r">Signal</th><th class="r">TX/RX</th><th class="r">Expected</th></tr></thead><tbody>
      ${peers.map(p => `<tr><td class="mono sen">${esc(p.mac)}</td><td><span class="${p.plink === 'ESTAB' ? 'ok' : 'ms-warn'}">${esc(p.plink || 'UNKNOWN')}</span></td><td class="r mnum">${p.signal_dbm ?? '—'} dBm</td><td class="r mnum">${p.tx_mbps ?? '—'} / ${p.rx_mbps ?? '—'}</td><td class="r mnum">${p.expected_mbps != null ? p.expected_mbps + ' Mbps' : '—'}</td></tr>`).join('')}
    </tbody></table></div>` : '<p class="note" style="margin:0">No active 802.11s mesh interfaces detected (wired/WDS satellites show in the table above).</p>'}
    ${(d.lldp || []).length ? `<div class="note" style="padding-top:10px"><b>LLDP neighbors:</b> ${d.lldp.map(l => `${esc(l.port)} -> ${esc(l.name || l.ip4 || l.mac)}`).join(' · ')}</div>` : ''}`);

  // 802.11k/v/r Roaming Audit Matrix
  const rm = (d.roaming_audit && d.roaming_audit.matrix) || [];
  put($('msRoamCard'), `
    <div class="th"><h2>802.11k/v/r roaming parity audit</h2><span class="note">${roamIssues.length ? roamIssues.length + ' mismatch' : 'Consistent'}</span></div>
    <div class="tblwrap"><table class="log"><thead><tr><th>AP</th><th>802.11r (FT)</th><th>802.11k</th><th>802.11v</th><th>Steering</th></tr></thead><tbody>
      ${rm.map(r => `<tr><td><b>${esc(r.name)}</b></td><td>${r.ft_r ? `ON${r.md ? ` (${esc(r.md)})` : ''}` : 'OFF'}</td><td>${r.rrm_k ? 'ON' : 'OFF'}</td><td>${r.bss_v ? 'ON' : 'OFF'}</td><td>${esc(r.steering || 'off')}</td></tr>`).join('')}
    </tbody></table></div>
    ${roamIssues.map(i => `<div class="ms-issue ${i.level === 'warn' ? 'st-warn' : ''}"><b>${esc(i.title)}</b><div class="note">${esc(i.detail)}</div></div>`).join('')}`);

  // Channel overlap advisor
  put($('msChanCard'), `
    <div class="th"><h2>Mesh-aware channel advisor</h2><span class="note">${advice.length ? advice.length + ' overlaps' : 'Clean'}</span></div>
    ${advice.length ? advice.map(a => `<div class="ms-issue st-warn"><b>${esc(a.band)} GHz overlap${a.suggest ? ` -> Try Ch ${a.suggest}` : ''}</b><div class="note">${esc(a.detail)}</div></div>`).join('') : '<p class="note" style="margin:0">No non-mesh AP channel collisions detected across 2.4 / 5 / 6 GHz.</p>'}
    ${(d.ping_pong || []).length ? `<div style="padding-top:10px"><b class="note">Ping-pong roamers today:</b> ${d.ping_pong.map(p => `<div class="note sen">${esc(p.label || p.mac)} bouncing ${esc(p.between.join(' ↔ '))} (${p.moves}×)</div>`).join('')}</div>` : ''}`);

  // Discovered AP candidates
  put($('msCandCard'), `
    <div class="th"><h2>Discovered AP / repeater candidates</h2><span class="note">${cands.length} found</span></div>
    ${cands.length ? cands.map(c => `<div class="ms-cand"><div><b class="sen">${esc(c.name)}</b><div class="note sen">${esc(c.ip4 || '')} · ${esc(c.mac)}${c.vendor ? ' · ' + esc(c.vendor) : ''}</div></div><button class="btn2 ghost" data-mscand="${esc((c.ip4 || '') + '|' + c.name + '|' + c.mac)}">Add</button></div>`).join('') : '<p class="note" style="margin:0">No unconfigured routers or mesh repeaters detected on the LAN.</p>'}`);
}

async function load(force) {
  if (M.busy && !force) return;
  M.busy = true;
  try {
    M.data = await call('x', 'mesh_status');
    M.err = '';
    M.lastOk = Date.now();
  } catch (e) {
    M.err = (e && e.detail) || (e && e.message) || 'Mesh telemetry unavailable';
  } finally {
    M.busy = false;
  }
  renderAll();
}

function draw() {
  ensureDOM();
  renderAll();
  if (!M.data || Date.now() - M.lastOk > 10000) load();
}

window.JSP_MESH = { draw, renderAll, load, _state: M };
})();
