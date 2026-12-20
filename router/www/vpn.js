/* jiospidown VPN & Policy Routing view (www/vpn.js):
   - Multi-tunnel dashboard (WireGuard clients, Tailscale Exit Nodes, Inbound Home VPN)
   - Per-device policy routing + Strict Kill Switch + IPv6 Leak Shield + Tunnel DNS
   - App & Domain split-tunneling (e.g. bypass Indian UPI/Banking, route AI via VPN)
   - One-paste WireGuard .conf importer & live RTT probe */
(() => {
const { $, esc, ago, toast, ipPill } = window.JIOSPIDOWN_KIT;
const { call } = window.JIOSPIDOWN_CALL;

const put = (id, h) => {
  const el = typeof id === 'string' ? $(id) : id;
  if (el && el.__h !== h) { el.innerHTML = h; el.__h = h; }
};

const fmtB = b => {
  if (b == null || b === '') return '0 B';
  const v = Number(b);
  if (!Number.isFinite(v) || v < 0) return '0 B';
  if (v < 1024) return Math.round(v) + ' B';
  if (v < 1048576) return (v / 1024).toFixed(1) + ' KB';
  if (v < 1073741824) return (v / 1048576).toFixed(1) + ' MB';
  return (v / 1073741824).toFixed(2) + ' GB';
};

const V = {
  data: null,
  busy: false,
  err: '',
  lastOk: 0,
  pickingFor: null,
  showAdd: false,
  impKind: 'wg',
  leak: null,
  leakBusy: false,
  built: false,
};

const active = () => {
  const sec = $('v-vpn');
  return !!(sec && sec.classList.contains('on'));
};

function allDevices() {
  const D = window.LK && window.LK.D && window.LK.D();
  if (!D) return [];
  return (D.devices || []).concat(D.offline || []);
}

function devByMac(mac) {
  const D = window.LK && window.LK.D && window.LK.D();
  return (D && D.byMac && D.byMac[mac]) || null;
}

function ensureDOM() {
  if (V.built) return;
  const host = $('vpnBody');
  if (!host) return;
  V.built = true;
  put(host, `
    <div class="vhead">
      <div>
        <h2 class="vh">VPN &amp; policy routing</h2>
        <p class="note" id="vSub">Loading router tunnels and per-device rules…</p>
      </div>
      <div class="vacts">
        <button class="btn2 ghost" id="vRefresh">Refresh</button>
        <button class="btn2 ghost" id="vLeakAll">Run Leak &amp; Kill-Switch Test</button>
        <button class="btn2" id="vAddBtn">+ Import VPN</button>
      </div>
    </div>

    <div class="vkpis" id="vKpis"></div>
    <div id="vBanner"></div>
    <div id="vLeakCard" hidden></div>
    <div id="vAddBox" hidden></div>
    <div class="vtuns" id="vTunnels"></div>
    <div class="vgrid">
      <div class="card2" id="vSplitCard"></div>
      <div class="card2" id="vAuditCard"></div>
    </div>
  `);

  $('vRefresh').addEventListener('click', () => load(true));
  $('vLeakAll').addEventListener('click', () => {
    const clients = (V.data && V.data.tunnels || []).filter(x => x.role !== 'server');
    const tgt = clients.find(x => x.up) || clients[0];
    if (!tgt) return toast('Add a client VPN tunnel first to run leak tests', 'bad');
    runLeakTest(tgt.id);
  });
  $('vAddBtn').addEventListener('click', () => {
    V.showAdd = !V.showAdd;
    renderImport();
  });

  host.addEventListener('click', async e => {
    const t = e.target;
    const addClose = t.closest('#vImpCancel');
    if (addClose) { V.showAdd = false; renderImport(); return; }

    const impTab = t.closest('[data-vimpk]');
    if (impTab) { V.impKind = impTab.dataset.vimpk; renderImport(); return; }

    const impSub = t.closest('#vImpSave');
    if (impSub) {
      const id = ($('vImpId').value || '').trim().toLowerCase().replace(/[^a-z0-9_-]/g, '');
      const label = ($('vImpLabel').value || '').trim();
      const conf = $('vImpConf').value || '';
      if (!id || id.length < 2) return toast('Enter a short tunnel name (e.g. wg_work)', 'bad');
      const op = V.impKind === 'awg' ? 'vpn_import_awg' : V.impKind === 'ovpn' ? 'vpn_import_ovpn' : 'vpn_import_wg';
      const lbl = V.impKind === 'awg' ? 'AmneziaWG' : V.impKind === 'ovpn' ? 'OpenVPN' : 'WireGuard';
      try {
        V.data = await call('x', op, { id, label: label || id, conf });
        V.showAdd = false; renderAll(); toast(`Imported ${lbl} tunnel ${id} (policy-only, Route All OFF)`);
      } catch (err) { toast((err && err.detail) || (err && err.code) || 'Could not import config', 'bad'); }
      return;
    }

    const ks = t.closest('[data-vks]');
    if (ks) {
      const id = ks.dataset.vks, on = ks.dataset.on === 'true';
      try { V.data = await call('x', 'vpn_policy', { id, kill_switch: on }); renderAll(); toast(on ? 'Strict Kill Switch armed' : 'Normal fallback restored'); }
      catch (err) { toast('Could not update kill switch', 'bad'); }
      return;
    }

    const v6 = t.closest('[data-vv6]');
    if (v6) {
      const id = v6.dataset.vv6, on = v6.dataset.on === 'true';
      try { V.data = await call('x', 'vpn_policy', { id, ipv6_leak_shield: on }); renderAll(); toast(on ? 'IPv6 leak shield active' : 'IPv6 leak shield off'); }
      catch (err) { toast('Could not update IPv6 guard', 'bad'); }
      return;
    }

    const pickBtn = t.closest('[data-vpick]');
    if (pickBtn) {
      const id = pickBtn.dataset.vpick;
      V.pickingFor = V.pickingFor === id ? null : id;
      renderTunnels();
      return;
    }

    const addDev = t.closest('[data-vadddev]');
    if (addDev) {
      const [id, mac] = addDev.dataset.vadddev.split('|');
      const tun = (V.data && V.data.tunnels || []).find(x => x.id === id);
      const list = Array.from(new Set([...(tun && tun.devices || []), mac]));
      try { V.data = await call('x', 'vpn_policy', { id, devices: list }); V.pickingFor = null; renderAll(); toast('Pinned device to VPN tunnel'); }
      catch (err) { toast('Could not pin device', 'bad'); }
      return;
    }

    const rmDev = t.closest('[data-vrmdev]');
    if (rmDev) {
      const [id, mac] = rmDev.dataset.vrmdev.split('|');
      const tun = (V.data && V.data.tunnels || []).find(x => x.id === id);
      const list = (tun && tun.devices || []).filter(m => m !== mac);
      try { V.data = await call('x', 'vpn_policy', { id, devices: list }); renderAll(); toast('Removed device from VPN'); }
      catch (err) { toast('Could not remove device', 'bad'); }
      return;
    }

    const prb = t.closest('[data-vprobe]');
    if (prb) {
      try {
        const r = await call('x', 'vpn_probe', { id: prb.dataset.vprobe });
        toast(`${r.id}: ${r.up ? `up · RTT ${r.rtt_ms ?? '—'} ms` : 'offline'}`);
      } catch (err) { toast('Tunnel probe failed', 'bad'); }
      return;
    }

    const del = t.closest('[data-vdel]');
    if (del) {
      try { V.data = await call('x', 'vpn_del', { id: del.dataset.vdel }); renderAll(); toast('Removed VPN interface'); }
      catch (err) { toast('Could not remove tunnel', 'bad'); }
      return;
    }

    const lk = t.closest('[data-vleak]');
    if (lk) { runLeakTest(lk.dataset.vleak); return; }

    if (t.closest('#vLeakClose')) { V.leak = null; renderLeak(); return; }

    const fix = t.closest('[data-vfix]');
    if (fix) {
      const [id, key] = fix.dataset.vfix.split('|');
      const patch = { id };
      if (key === 'dot_guard') patch.block_dot = true;
      else if (key === 'kill_switch') patch.kill_switch = true;
      else if (key === 'ipv6') patch.ipv6_leak_shield = true;
      else if (key === 'dns_leak') patch.dns_via_vpn = true;
      try {
        V.data = await call('x', 'vpn_policy', patch);
        renderAll();
        toast('Applied leak protection fix — re-running test…');
        runLeakTest(id);
      } catch (err) { toast('Could not apply fix', 'bad'); }
      return;
    }

    const grp = t.closest('[data-vgrp]');
    if (grp) {
      const sp = (V.data && V.data.split) || {};
      const cur = new Set(sp.enabled_groups || []);
      const gid = grp.dataset.vgrp;
      if (cur.has(gid)) cur.delete(gid); else cur.add(gid);
      try { V.data = await call('x', 'vpn_split_set', { enabled_groups: [...cur] }); renderAll(); toast('Updated app split-tunneling'); }
      catch (err) { toast('Could not update split rules', 'bad'); }
    }
  });

  host.addEventListener('change', async e => {
    const t = e.target;
    if (t.dataset && t.dataset.vtog) {
      const id = t.dataset.vtog, on = t.checked;
      try {
        const res = await call('x', 'vpn_toggle', { id, enabled: on });
        if (res && res.requires_confirm) {
          const askFn = window.LK && window.LK.ask;
          const keepBlocked = askFn
            ? await askFn({
                title: `Disable ${id} safely?`,
                body: `${res.pinned_count || 1} pinned device(s) have Strict Kill Switch on. Choose OK to keep them blocked offline until VPN returns, or Cancel to leave VPN enabled.`,
                ok: 'Keep blocked',
                danger: true,
              })
            : true;
          if (!keepBlocked) {
            // offer secondary choice: allow direct WAN
            const direct = askFn
              ? await askFn({
                  title: 'Allow direct internet instead?',
                  body: `Disable Strict Kill Switch for ${id} and route pinned devices straight through your ISP?`,
                  ok: 'Switch to direct WAN',
                  danger: true,
                })
              : false;
            if (direct) {
              V.data = await call('x', 'vpn_toggle', { id, enabled: false, allow_direct: true });
              toast(`${id} paused — pinned devices routed via WAN`);
            } else {
              load(true);
            }
          } else {
            V.data = await call('x', 'vpn_toggle', { id, enabled: false, keep_blocked: true });
            toast(`${id} paused — kill switch keeps pinned devices blocked`);
          }
          renderAll();
          return;
        }
        V.data = res; renderAll(); toast(`${id} ${on ? 'enabled' : 'paused'}`);
      } catch (err) { load(true); toast('Could not toggle tunnel', 'bad'); }
    } else if (t.dataset && t.dataset.vdns) {
      try { V.data = await call('x', 'vpn_policy', { id: t.dataset.vdns, dns_via_vpn: t.checked }); renderAll(); toast(t.checked ? 'DNS lookups routed inside VPN' : 'Using router DoT / AdGuard DNS'); }
      catch (err) { load(true); toast('Could not change DNS mode', 'bad'); }
    } else if (t.dataset && t.dataset.vdot) {
      try { V.data = await call('x', 'vpn_policy', { id: t.dataset.vdot, block_dot: t.checked }); renderAll(); toast(t.checked ? 'Blocked port 853 DoT/DoQ bypass' : 'Allowed port 853 DoT/DoQ'); }
      catch (err) { load(true); toast('Could not update DoT/DoQ guard', 'bad'); }
    } else if (t.id === 'vSplitTun') {
      try { V.data = await call('x', 'vpn_split_set', { tunnel_id: t.value || null }); renderAll(); toast('Updated split-tunnel target'); }
      catch (err) { toast('Could not update split target', 'bad'); }
    }
  });
}

async function runLeakTest(id) {
  if (V.leakBusy) return;
  V.leakBusy = true;
  V.leak = { id, loading: true };
  renderLeak();
  try {
    V.leak = await call('x', 'vpn_leak_test', { id });
    toast(`${id} leak audit: ${V.leak.grade} (${V.leak.score}%)`);
  } catch (err) {
    V.leak = { id, error: (err && err.detail) || (err && err.code) || 'Leak test unavailable' };
    toast('Leak test failed', 'bad');
  } finally {
    V.leakBusy = false;
    renderLeak();
  }
}

function renderLeak() {
  const el = $('vLeakCard');
  if (!el) return;
  const r = V.leak;
  if (!r) { el.hidden = true; put(el, ''); return; }
  el.hidden = false;
  if (r.loading) {
    put(el, `<div class="card2 vleak" style="margin-bottom:var(--s4)"><div class="th"><h2>Running leak &amp; kill-switch test for ${esc(r.id)}…</h2></div><p class="note" style="margin:0">Checking tunnel handshake, DNS containment, IPv6 leak shield, DoT/DoQ port 853, boot guard and nftables offload bypass.</p></div>`);
    return;
  }
  if (r.error) {
    put(el, `<div class="card2 vleak" style="margin-bottom:var(--s4)"><div class="th"><h2>Leak test unavailable</h2><button class="btn2 ghost vsm" id="vLeakClose">Close</button></div><p class="note" style="margin:0">${esc(r.error)}</p></div>`);
    return;
  }
  const gCls = r.grade === 'A+' || r.grade === 'A' ? 'ok' : r.grade === 'B' ? 'st-warn' : 'bad';
  const fixLabel = { dot_guard: 'Block 853', kill_switch: 'Arm kill switch', ipv6: 'Block IPv6 leak', dns_leak: 'Route DNS via VPN' };
  const checks = (r.checks || []).map(c => {
    const cid = c.id || c.key;
    const stCls = c.status === 'pass' ? 'pass' : c.status === 'warn' ? 'st-warn' : 'fail';
    const canFix = c.status !== 'pass' && fixLabel[cid];
    return `<div class="vleak-row ${stCls}">
      <div class="vleak-st">${c.status === 'pass' ? 'PASS' : c.status === 'warn' ? 'WARN' : 'FAIL'}</div>
      <div class="vleak-bd"><b>${esc(c.label)}</b><div class="note">${esc(c.detail)}</div></div>
      <div class="vleak-rt">${c.counter_pkts != null ? `<span class="note mnum">${Number(c.counter_pkts).toLocaleString()} pkts</span>` : ''}${canFix ? `<button class="btn2 ghost vsm" data-vfix="${esc(r.id)}|${esc(cid)}">${fixLabel[cid]}</button>` : ''}</div>
    </div>`;
  }).join('');
  put(el, `<div class="card2 vleak" style="margin-bottom:var(--s4)">
    <div class="th">
      <div class="vleak-hdr"><span class="vgrade ${gCls}">${esc(r.grade || '—')}</span><div><h2>Leak &amp; kill-switch report · ${esc(r.name || r.id)}</h2><span class="note">Score ${r.score ?? 0}%${r.exit_ip ? ` · Exit <span class="sen">${esc(r.exit_ip)}</span>` : ''}${r.tunnel_dns ? ` · Tunnel DNS <span class="sen">${esc(r.tunnel_dns)}</span>` : ''}</span></div></div>
      <div class="macts"><button class="btn2 ghost vsm" data-vleak="${esc(r.id)}">Re-run</button><button class="btn2 ghost vsm" id="vLeakClose">Close</button></div>
    </div>
    <div class="vleak-list">${checks}</div>
  </div>`);
}

function renderImport() {
  const box = $('vAddBox');
  if (!box) return;
  if (!V.showAdd) { box.hidden = true; put(box, ''); return; }
  box.hidden = false;
  const k = V.impKind || 'wg';
  const ph = k === 'ovpn'
    ? 'client&#10;dev tun&#10;proto udp&#10;remote vpn.example.com 1194&#10;&lt;ca&gt;...&lt;/ca&gt;'
    : k === 'awg'
      ? '[Interface]&#10;PrivateKey = ...&#10;Address = 10.8.0.2/32&#10;Jc = 4&#10;Jmin = 40&#10;Jmax = 70&#10;S1 = 20&#10;S2 = 40&#10;[Peer]&#10;PublicKey = ...&#10;Endpoint = 1.2.3.4:51820'
      : '[Interface]&#10;PrivateKey = ...&#10;Address = 10.2.0.2/32&#10;DNS = 10.2.0.1&#10;&#10;[Peer]&#10;PublicKey = ...&#10;Endpoint = 1.2.3.4:51820&#10;AllowedIPs = 0.0.0.0/0, ::/0';
  put(box, `
    <div class="card2" style="margin-bottom:var(--s4)">
      <div class="th"><div><h2>Import VPN client config</h2><span class="note">Starts enabled for policy routing — never auto-enables Route All</span></div>
        <span class="seg2" role="group" aria-label="Protocol">
          <button type="button" data-vimpk="wg" aria-pressed="${k === 'wg'}">WireGuard</button>
          <button type="button" data-vimpk="awg" aria-pressed="${k === 'awg'}">AmneziaWG</button>
          <button type="button" data-vimpk="ovpn" aria-pressed="${k === 'ovpn'}">OpenVPN</button>
        </span>
      </div>
      <div class="vimp">
        <div class="vimp-row">
          <input class="xin" id="vImpId" placeholder="Interface name (e.g. ${k}_work)" maxlength="15">
          <input class="xin" id="vImpLabel" placeholder="Friendly label (e.g. Mumbai ${k.toUpperCase()})" maxlength="32">
        </div>
        <textarea class="xin" id="vImpConf" rows="7" placeholder="${ph}"></textarea>
        <div class="macts">
          <button class="btn2" id="vImpSave">Save (policy-only)</button>
          <button class="btn2 ghost" id="vImpCancel">Cancel</button>
        </div>
      </div>
    </div>`);
}

function renderTunnels() {
  const d = V.data, el = $('vTunnels');
  if (!el || !d) return;
  const list = d.tunnels || [];
  const allDevs = allDevices();

  if (!list.length) {
    put(el, `<div class="card2"><div class="th"><h2>No VPN interfaces configured yet</h2></div><p class="note" style="margin:0">Click <b>+ Import WireGuard</b> above to paste a WireGuard <code>.conf</code>, or enable Tailscale / built-in <code>wg_home</code> in <b>Settings -> Remote access</b>.</p></div>`);
    return;
  }

  put(el, list.map(t => {
    const isSrv = t.role === 'server';
    const devs = (t.devices || []).map(mac => {
      const info = devByMac(mac);
      const label = (info && info._c && info._c.label) || (info && (info.name || info.host)) || mac;
      const off = !info || info.offline;
      return `<div class="vdev"><div class="vdev-w"><span class="dot ${off ? '' : 'ok'}"></span><span><b>${esc(label)}</b> <small class="muted sen">${esc(mac)}</small></span></div><div class="vdev-r">${off ? '<span class="note">Offline</span>' : ''}<button class="linkbtn" data-vrmdev="${esc(t.id)}|${esc(mac)}">Remove</button></div></div>`;
    }).join('');

    const avail = allDevs.filter(x => !(t.devices || []).includes(x.mac));
    const picker = V.pickingFor === t.id ? `<div class="vpicker">${avail.map(x => `<button class="btn2 ghost vsm" data-vadddev="${esc(t.id)}|${esc(x.mac)}">+ ${esc((x._c && x._c.label) || x.name || x.host || x.mac)}</button>`).join('') || '<span class="note">All known LAN devices are already routed here.</span>'}</div>` : '';

    return `
      <div class="card2 vtun">
        <div class="th">
          <div class="vtun-title">
            <span class="vbadge ${t.up ? 'ok' : ''}">${t.kind === 'tailscale' ? 'TS' : t.kind === 'amneziawg' ? 'AWG' : t.kind === 'openvpn' ? 'OVPN' : 'WG'}</span>
            <div>
              <h2>${esc(t.name)} <span class="note">${isSrv ? 'Inbound Home Server' : 'Policy Client · Route All OFF'}</span></h2>
              <span class="note">${t.up ? `Connected${t.last_handshake ? ` · handshake ${ago(t.last_handshake)}` : ''}` : 'Down / standby'} · ↓ ${fmtB(t.rx_bytes)} · ↑ ${fmtB(t.tx_bytes)}${t.endpoint ? ` · ${ipPill(t.endpoint)}` : ''} · MTU ${t.mtu || 1420}</span>
            </div>
          </div>
          <div class="macts">
            ${!isSrv ? `<button class="btn2 ghost" data-vleak="${esc(t.id)}">Leak test</button>` : ''}
            <button class="btn2 ghost" data-vprobe="${esc(t.id)}">Probe RTT</button>
            ${!isSrv && (t.kind === 'wireguard' || t.kind === 'amneziawg' || t.kind === 'openvpn') ? `<button class="btn2 ghost" data-vdel="${esc(t.id)}" title="Delete interface">Delete</button>` : ''}
            <label class="sw" title="Enable/pause tunnel"><input type="checkbox" data-vtog="${esc(t.id)}"${t.enabled ? ' checked' : ''}><i aria-hidden="true"></i></label>
          </div>
        </div>
        ${isSrv ? `
          <div class="note" style="padding-top:4px">Built-in <code>wg_home</code> inbound server lets roaming phones reach your home LAN, Pi-hole/AdGuard &amp; Voice SIP extensions. <button class="linkbtn" data-go="remote">Manage peers &amp; QR ›</button></div>
        ` : `
          <div class="vtun-grid">
            <div class="vtun-opts">
              <div class="vopt">
                <div class="k">If this VPN stops</div>
                <div class="note">Kill switch blocks direct ISP leaks until the tunnel reconnects.</div>
                <span class="seg2" role="group">
                  <button data-vks="${esc(t.id)}" data-on="true" aria-pressed="${!!t.kill_switch}">Strict kill switch</button>
                  <button data-vks="${esc(t.id)}" data-on="false" aria-pressed="${!t.kill_switch}">Normal fallback</button>
                </span>
              </div>
              <div class="vopt">
                <div class="k">IPv6 Leak Shield</div>
                <div class="note">${t.has_v6 ? 'Tunnel carries IPv6 natively' : 'Drops Jio native IPv6 for pinned devices so v6 cannot bypass an IPv4 tunnel'}</div>
                <span class="seg2" role="group">
                  <button data-vv6="${esc(t.id)}" data-on="true" aria-pressed="${t.ipv6_leak_shield !== false}">Block IPv6 leak</button>
                  <button data-vv6="${esc(t.id)}" data-on="false" aria-pressed="${t.ipv6_leak_shield === false}">Allow IPv6</button>
                </span>
              </div>
              <div class="vopt-sw">
                <div><div class="k">DNS lookups through VPN</div><div class="note">Off preserves local router AdGuard/Adblock + DoT; On forces DNS inside tunnel${t.dns_ip ? ` (<span class="sen">${esc(t.dns_ip)}</span>${t.dns_ip2 ? `, <span class="sen">${esc(t.dns_ip2)}</span>` : ''})` : ''}.</div></div>
                <label class="sw"><input type="checkbox" data-vdns="${esc(t.id)}"${t.dns_via_vpn ? ' checked' : ''}><i aria-hidden="true"></i></label>
              </div>
              <div class="vopt-sw">
                <div><div class="k">Block DoT / DoQ (port 853)</div><div class="note">Stops Android Private DNS &amp; DoQ from bypassing the tunnel's port-53 rule.</div></div>
                <label class="sw"><input type="checkbox" data-vdot="${esc(t.id)}"${t.block_dot ? ' checked' : ''}><i aria-hidden="true"></i></label>
              </div>
            </div>
            <div class="vtun-devs">
              <div class="vtun-dh"><b>Routed devices <span class="muted mnum">${(t.devices || []).length}</span></b><button class="btn2 ghost" data-vpick="${esc(t.id)}">${V.pickingFor === t.id ? 'Done' : '+ Assign devices'}</button></div>
              ${picker}
              <div class="vdev-list">${devs || '<p class="note" style="margin:6px 0">No LAN devices pinned yet — traffic uses normal WAN unless assigned.</p>'}</div>
            </div>
          </div>
        `}
      </div>`;
  }).join(''));
}

function renderSplitAndAudit() {
  const d = V.data, spEl = $('vSplitCard'), auEl = $('vAuditCard');
  if (!d || !spEl || !auEl) return;
  const sp = d.split || {}, au = d.audit || {};
  const clients = (d.tunnels || []).filter(t => t.role !== 'server');
  const enSet = new Set(sp.enabled_groups || []);

  put(spEl, `
    <div class="th"><div><h2>App &amp; domain split-tunneling</h2><span class="note">Prevent UPI, banking &amp; AI tools from breaking behind a full VPN</span></div>
      <select id="vSplitTun" class="xin" style="width:auto;max-width:225px;height:32px;padding:2px 8px">
        <option value="">Select tunnel…</option>
        ${clients.map(c => `<option value="${esc(c.id)}"${sp.tunnel_id === c.id ? ' selected' : ''}>${esc(c.name)}</option>`).join('')}
      </select>
    </div>
    <div class="vsplit-list">
      ${(sp.groups || []).map(g => {
        const on = enSet.has(g.id);
        return `<button class="vsplit-chip ${on ? 'on' : ''}" data-vgrp="${esc(g.id)}"><b>${esc(g.label)}</b><span class="note">${esc((g.domains || []).slice(0, 4).join(', '))}</span></button>`;
      }).join('')}
    </div>`);

  const conflicts = Array.isArray(au.conflicts) ? au.conflicts : [];
  put(auEl, `
    <div class="th"><h2>Routing &amp; offload integrity audit</h2><span class="note">${au.pbr_active ? 'nftables PBR active' : 'Standby'}</span></div>
    <div class="kv">
      <div><span class="k">Kernel nftables PBR</span><span class="v">${au.pbr_active ? 'Active (inet jiospidown_pbr)' : au.pbr_supported ? 'Ready (no pinned devices)' : 'nft binary absent'}</span></div>
      <div><span class="k">Boot-time DNS guard</span><span class="v">${au.boot_guard ? 'Installed (forward + input 53)' : 'Not active'}</span></div>
      <div><span class="k">fw4 hardware offload guard</span><span class="v">${au.fw4_offload ? 'Verified (pinned flows bypass offload)' : 'Offload off'}</span></div>
      <div><span class="k">Active VPN tunnels</span><span class="v mnum">${au.active_tunnels ?? 0} of ${(d.tunnels || []).length}</span></div>
      <div><span class="k">Companion compatibility</span><span class="v">${d.companion ? 'Companion read-only view' : 'Full router control'}</span></div>
      ${conflicts.length ? `<div><span class="k">Detected conflicts</span><span class="v st-warn">${conflicts.map(c => esc(typeof c === 'string' ? c : (c.title || c.detail || c.id))).join(' · ')}</span></div>` : ''}
    </div>`);
}

function renderAll() {
  ensureDOM();
  const d = V.data;
  if (!d) {
    $('vSub').textContent = V.err || 'Loading VPN tunnels…';
    put($('vKpis'), '');
    return;
  }
  const tuns = d.tunnels || [];
  const upCnt = tuns.filter(x => x.up).length;
  const pins = tuns.reduce((s, x) => s + (x.devices ? x.devices.length : 0), 0);
  const rx = tuns.reduce((s, x) => s + (x.rx_bytes || 0), 0);
  const tx = tuns.reduce((s, x) => s + (x.tx_bytes || 0), 0);
  const spCnt = (d.split && d.split.enabled_groups && d.split.enabled_groups.length) || 0;

  $('vSub').textContent = d.companion
    ? 'Universal Companion mode: showing host VPN interfaces (router policy routing requires OpenWrt root)'
    : `${upCnt} of ${tuns.length} tunnels connected · ${pins} pinned devices · zero-leak fw4 guard`;

  put($('vKpis'), `
    <div class="mkpi"><div class="mkpi-l">Tunnels active</div><div class="mkpi-v">${upCnt}<small>of ${tuns.length}</small></div><div class="mkpi-s">WireGuard &amp; Tailscale</div></div>
    <div class="mkpi"><div class="mkpi-l">Pinned LAN devices</div><div class="mkpi-v">${pins}</div><div class="mkpi-s">${pins ? 'Source-routed via fw4' : 'Normal WAN default'}</div></div>
    <div class="mkpi"><div class="mkpi-l">Tunnel transfer</div><div class="mkpi-v">${fmtB(rx + tx)}</div><div class="mkpi-s">↓ ${fmtB(rx)} · ↑ ${fmtB(tx)}</div></div>
    <div class="mkpi"><div class="mkpi-l">Split-tunnel &amp; shield</div><div class="mkpi-v">${spCnt} groups</div><div class="mkpi-s">${d.audit && d.audit.pbr_active ? 'IPv6 + Kill Switch armed' : 'Standby'}</div></div>
  `);

  put($('vBanner'), d.companion ? `<div class="inset xr lv-info" style="margin-bottom:var(--s4)"><div><b>Companion mode detected</b><span class="note">Per-device router kill switch, IPv6 leak shield &amp; WireGuard UCI provisioning require installing JioSpidown on your OpenWrt router.</span></div></div>` : '');

  renderLeak();
  renderImport();
  renderTunnels();
  renderSplitAndAudit();
}

async function load(force) {
  if (V.busy && !force) return;
  V.busy = true;
  try {
    V.data = await call('x', 'vpn_status');
    V.err = '';
    V.lastOk = Date.now();
  } catch (e) {
    V.err = (e && e.detail) || (e && e.message) || 'VPN status unavailable';
  } finally {
    V.busy = false;
  }
  renderAll();
}

function draw() {
  ensureDOM();
  renderAll();
  if (!V.data || Date.now() - V.lastOk > 15000) load();
}

function dashSummary() {
  const d = V.data;
  if (!d || !Array.isArray(d.tunnels)) return [];
  return d.tunnels.filter(t => t.role !== 'server').slice(0, 6).map(t => ({
    id: t.id, name: t.name, kind: t.kind,
    state: !t.enabled ? 'off' : t.up ? 'up' : 'down',
    pinned: (t.devices || []).length,
  }));
}

window.JSP_VPN = { draw, load, dashSummary, _state: V };
})();
