/* jiospidown Edge Shield, Dynamic DNS & Uplinks/Modem UI (www/netguard.js):
   Atomic immediate-apply Settings cards (#sShield, #sDdns, #sUplinks) with zero staging friction. */
(() => {
const { $, esc, ago, toast, resetEpochCheck } = window.JIOSPIDOWN_KIT;
const { call } = window.JIOSPIDOWN_CALL;

const put = (id, h) => {
  const el = typeof id === 'string' ? $(id) : id;
  if (el && el.__h !== h) { el.innerHTML = h; el.__h = h; }
};

const NG = { shield: null, ddns: null, uplinks: null, at: 0, busy: false, showDdnsAdd: false };

function renderShield() {
  const el = $('sShieldBody');
  if (!el) return;
  const s = NG.shield;
  if (!s) {
    put(el, '<div><span class="k">Edge Shield</span><span class="v muted">Loading…</span></div>');
    return;
  }
  if (s.companion) {
    put(el, '<div><span class="k">Edge Shield</span><span class="v muted">Requires router root (OpenWrt)</span></div>');
    return;
  }
  const dg = s.dnsguard || {};
  const dgState = dg.fallback ? '<span class="ng-badge st-warn">Fallback active</span>'
    : dg.enabled ? (dg.ok === false ? '<span class="ng-badge st-warn">Probing</span>' : '<span class="ng-badge ok">Healthy' + (dg.rtt_ms != null ? ` · ${dg.rtt_ms}ms` : '') + '</span>')
    : '<span class="ng-badge">Off</span>';
  const stale = Array.isArray(s.stale_v6_routes) ? s.stale_v6_routes : [];
  const mk = s.mark_audit || {};
  const kWarn = s.v6_frag_vuln ? 'Vulnerable kernel — recommended ON' : `Kernel ${s.kernel || 'unknown'} · optional hardening`;
  put(el, `
    <div>
      <span class="k">IPv6 fragment guard <small class="note">(CVE-2026-139281)</small><div class="note">${esc(kWarn)}</div></span>
      <span class="v"><label class="sw"><input type="checkbox" data-ng="v6_frag_guard"${s.v6_frag_guard ? ' checked' : ''}><i aria-hidden="true"></i></label></span>
    </div>
    <div>
      <span class="k">Allow WAN ping (IPv4 ICMP)<div class="note">External echo requests (rate-limited 5/s when on).</div></span>
      <span class="v"><label class="sw"><input type="checkbox" data-ng="wan_ping_v4"${s.wan_ping_v4 ? ' checked' : ''}><i aria-hidden="true"></i></label></span>
    </div>
    <div>
      <span class="k">Allow WAN ping (IPv6 ICMPv6)<div class="note">External IPv6 echo requests (rate-limited 5/s when on).</div></span>
      <span class="v"><label class="sw"><input type="checkbox" data-ng="wan_ping_v6"${s.wan_ping_v6 ? ' checked' : ''}><i aria-hidden="true"></i></label></span>
    </div>
    <div>
      <span class="k">DNS self-heal watchdog (dnsguard)<div class="note">Falls back temporarily if 127.0.0.1:53 stalls; auto-restores cleanly.</div></span>
      <span class="v" style="gap:8px">${dgState}<label class="sw"><input type="checkbox" data-ng="dnsguard"${dg.enabled ? ' checked' : ''}><i aria-hidden="true"></i></label></span>
    </div>
    <div>
      <span class="k">Stale IPv6 unreachable routes<div class="note">${stale.length ? `${stale.length} leftover prefix(es): ${esc(stale.slice(0, 2).join(', '))}` : 'Clean — no leftover PD rotation routes'}</div></span>
      <span class="v"><button class="btn2 ghost vsm" id="ngSweepV6">Sweep routes</button></span>
    </div>
    <div>
      <span class="k">PPPoE fast reconnect (PADT)<div class="note">${(s.pppoe_sessions || []).length ? `${s.pppoe_sessions.length} active PPPoE session(s)` : 'Clears stale BRAS sessions on carrier return (PPPoE fiber ISPs)'}</div></span>
      <span class="v" style="gap:6px"><button class="btn2 ghost vsm" id="ngPadtBtn">Check</button><label class="sw"><input type="checkbox" data-ng="pppoe_padt"${s.pppoe_padt ? ' checked' : ''}><i aria-hidden="true"></i></label></span>
    </div>
    <div>
      <span class="k">mwan3 / Tailscale mark check<div class="note">${mk.conflict ? esc(mk.advice || 'Mark mask conflict detected') : 'No mark collision detected'}</div></span>
      <span class="v"><span class="ng-badge ${mk.conflict ? 'st-warn' : 'ok'}">${mk.conflict ? 'Conflict' : 'Isolated'}</span></span>
    </div>
    <div>
      <span class="k">Reset-safe keep-list (/etc/sysupgrade.conf)<div class="note">${s.keeplist_missing ? `${s.keeplist_missing} recommended path(s) missing (Tailscale, certs, config)` : 'All core binaries & certs preserved across upgrades'}</div></span>
      <span class="v" style="gap:6px"><button class="btn2 ghost vsm" id="ngKeepBtn">${s.keeplist_missing ? 'Sync paths' : 'Verified'}</button></span>
    </div>
    ${Array.isArray(s.advisories) && s.advisories.length ? `<div>
      <span class="k">Security advisories<div class="note">${s.advisories.map(a => `${esc(a.id)}: ${esc(a.package)} (${esc(a.installed)} &lt; ${esc(a.fixed_in)})`).join(' · ')}</div></span>
      <span class="v"><span class="ng-badge st-warn">${s.advisories.length} open</span></span>
    </div>` : `<div>
      <span class="k">Security advisories<div class="note">Checked AmneziaWG &amp; OpenWrt ustream-ssl advisories.</div></span>
      <span class="v"><span class="ng-badge ok">Clear</span></span>
    </div>`}
  `);
}

function renderDdns() {
  const el = $('sDdnsBody'), note = $('sDdnsNote');
  if (!el) return;
  const d = NG.ddns;
  if (!d) {
    put(el, '<div><span class="k">Dynamic DNS</span><span class="v muted">Loading…</span></div>');
    return;
  }
  if (d.companion) {
    put(el, '<div class="ng-row"><span class="k">Dynamic DNS</span><span class="v muted">Requires router root (OpenWrt)</span></div>');
    return;
  }
  const nat = d.nat4 || {};
  const behind = nat.status === 'cgnat' || nat.status === 'private_nat' || nat.status === 'double_nat';
  if (note) note.textContent = behind ? `CGNAT gate: IPv4 paused (${nat.status}) · IPv6 active` : 'Active providers only';
  const entries = d.entries || [];
  const provs = d.providers || [];

  const form = NG.showDdnsAdd ? `
    <div class="ng-form">
      <div class="ng-grid">
        <input class="xin" id="ddId" placeholder="Short ID (e.g. home_duck)" maxlength="24">
        <select class="xin" id="ddProv">${provs.map(p => `<option value="${esc(p.id)}">${esc(p.label)}</option>`).join('')}</select>
        <input class="xin" id="ddHost" placeholder="home.example.com">
        <input class="xin" id="ddZone" placeholder="Zone (optional, CF/Porkbun)">
        <input class="xin" id="ddTok" type="password" placeholder="API token (stored 0640)">
      </div>
      <div class="ng-acts">
        <label class="ng-chk"><input type="checkbox" id="ddV4"${behind ? ' disabled' : ' checked'}> IPv4 A${behind ? ' (blocked: CGNAT)' : ''}</label>
        <label class="ng-chk"><input type="checkbox" id="ddV6" checked> IPv6 AAAA</label>
        <span style="flex:1"></span>
        <button class="btn2 ghost vsm" id="ddCancel">Cancel</button>
        <button class="btn2 vsm" id="ddSave">Save &amp; apply</button>
      </div>
    </div>` : '';

  const ddLbl = st => ({ ready_v6_only: 'IPv6 ready', ready_v4_v6: 'IPv4 + IPv6', skipped_cgnat: 'Paused (CGNAT)', missing_token: 'No token', idle: 'Idle' })[st] || st || 'Ready';
  const rows = entries.map(e => `
    <div class="ng-row">
      <div class="ng-row-l">
        <b class="sen">${esc(e.hostname)}</b>
        <div class="note">${esc(e.provider)} · ${e.ipv4_blocked_reason ? `IPv4 paused (${esc(e.ipv4_blocked_reason)})` : (e.ipv4 ? 'IPv4 ON' : 'IPv4 OFF')} · ${e.ipv6 ? 'IPv6 ON' : 'IPv6 OFF'}${e.last_sync ? ` · ${ago(e.last_sync)}` : ''}</div>
      </div>
      <div class="ng-row-r">
        <span class="ng-badge ${e.has_token ? 'ok' : 'st-warn'}">${e.has_token ? esc(ddLbl(e.last_status)) : 'No token'}</span>
        <button class="btn2 ghost vsm" data-ddsync="${esc(e.id)}">Sync</button>
        <button class="btn2 ghost vsm" data-dddel="${esc(e.id)}">Remove</button>
      </div>
    </div>`).join('');

  put(el, `
    <div class="ng-top">
      <span class="ng-badge ${behind ? 'st-warn' : 'ok'}">${behind ? `CGNAT detected (${esc(nat.status)})` : 'Public IPv4 / Dual-stack'}</span>
      <button class="btn2 ghost vsm" id="ddAddBtn">${NG.showDdnsAdd ? 'Close' : '+ Add hostname'}</button>
    </div>
    ${form}
    ${rows || '<div class="note" style="padding:8px 0">No Dynamic DNS records yet. Retired services (DNS-O-Matic, duiadns) are blocked.</div>'}
  `);
}

function renderUplinks() {
  const el = $('sUplinksBody');
  if (!el) return;
  const u = NG.uplinks;
  if (!u) {
    put(el, '<div><span class="k">Uplinks &amp; Modem</span><span class="v muted">Loading…</span></div>');
    return;
  }
  if (u.companion) {
    put(el, '<div><span class="k">Uplinks &amp; Modem</span><span class="v muted">Requires router root (OpenWrt)</span></div>');
    return;
  }
  const ont = u.last_ont;
  const ontTxt = !u.ont_scan_enabled ? 'Off by default (opt-in)'
    : ont && ont.reachable ? `Found ${ont.ip} · ${ont.rtt_ms ?? '—'} ms`
    : ont ? 'No upstream modem responded' : 'Enabled — press Probe';
  const curLbl = (u.labels && (u.labels.wan || u.labels.wan6)) || '';
  const usb = u.usb_modems || [];
  const pwr = u.usb_power_warnings || [];
  const drops = u.drops || [];
  put(el, `
    <div>
      <span class="k">Friendly WAN label<div class="note">Custom name shown on Dashboard (e.g. Primary Fiber, Backup 5G).</div></span>
      <span class="v" style="gap:6px"><input class="xin ng-in" id="ulLblIn" value="${esc(curLbl)}" placeholder="Primary Fiber" maxlength="32"><button class="btn2 ghost vsm" id="ulLblSave">Save</button></span>
    </div>
    <div>
      <span class="k">2-hop upstream ONT / modem finder<div class="note">${esc(ontTxt)}</div></span>
      <span class="v" style="gap:6px">${u.ont_scan_enabled ? `<button class="btn2 ghost vsm" id="ulOntProbe">Probe</button>` : ''}<label class="sw"><input type="checkbox" id="ulOntTog"${u.ont_scan_enabled ? ' checked' : ''}><i aria-hidden="true"></i></label></span>
    </div>
    ${usb.length ? usb.map(m => {
      const pin = (u.usb_pins || {})[m.ifname];
      return `<div><span class="k">USB tether: ${esc(m.ifname)}<div class="note">${esc(m.state || 'down')}${m.usb_speed_mbps ? ` · ${m.usb_speed_mbps} Mbps` : ''}${pin ? ` · Pinned ${esc(pin.mac)}${pin.ipv6_relay ? ' + v6 relay' : ''}` : ''}</div></span><span class="v"><button class="btn2 ghost vsm" data-usbpin="${esc(m.ifname)}|${esc(m.mac || '')}">Pin MAC</button></span></div>`;
    }).join('') : '<div><span class="k">USB modem / phone tethering</span><span class="v note">No usb0 / wwan0 detected</span></div>'}
    ${pwr.length ? `<div><span class="k" style="color:var(--yellow-t,var(--yellow))">USB power warning</span><span class="v note">${esc(pwr[0].detail)}</span></div>` : ''}
    <div>
      <span class="k">Recent WAN drops<div class="note">${drops.length ? drops.slice(0, 3).map(x => `${esc(x.iface)}: ${esc(x.reason)} (${ago(x.ts)})`).join(' · ') : 'No drops recorded'}</div></span>
      <span class="v mnum">${drops.length}</span>
    </div>
    ${u.pppoe_diag ? `<div>
      <span class="k">PPPoE diagnostics &amp; VLAN finder<div class="note">${(u.pppoe_diag.errors || []).length ? esc(u.pppoe_diag.errors[0].cause + ' — ' + u.pppoe_diag.errors[0].fix) : `Active VLANs: ${(u.pppoe_diag.active_vlans || []).join(', ') || 'none'} · Presets: ${(u.pppoe_diag.presets || []).slice(0, 4).map(p => p.vlan).join(', ')}`}</div></span>
      <span class="v"><span class="ng-badge ${(u.pppoe_diag.errors || []).length ? 'st-warn' : 'ok'}">${(u.pppoe_diag.errors || []).length ? `${u.pppoe_diag.errors.length} issue` : 'Clean'}</span></span>
    </div>` : ''}
  `);
}

function wire(id) {
  const host = $(id);
  if (!host || host.__ngWired) return;
  host.__ngWired = true;
  host.addEventListener('change', async e => {
    const t = e.target;
    if (t.dataset && t.dataset.ng) {
      const body = {}; body[t.dataset.ng] = t.checked;
      try {
        NG.shield = await call('x', 'shield_set', body);
        renderShield();
        toast(`Applied ${t.dataset.ng} immediately`);
      } catch (err) {
        load(true);
        toast((err && err.detail) || (err && err.code) || 'Could not apply Edge Shield rule', 'bad');
      }
    } else if (t.id === 'ulOntTog') {
      try { NG.uplinks = await call('x', 'ont_scan_set', { enabled: t.checked }); renderUplinks(); toast(t.checked ? '2-hop ONT finder enabled' : '2-hop ONT finder off'); }
      catch (err) { load(true); toast('Could not update ONT finder', 'bad'); }
    }
  });
  host.addEventListener('click', async e => {
    const t = e.target;
    if (t.closest('#ngSweepV6')) {
      try { const r = await call('x', 'sweep_v6_routes', {}); toast(`Swept ${r.removed || 0} stale IPv6 unreachable route(s)`); load(true); }
      catch (err) { toast('Route sweep failed', 'bad'); }
    } else if (t.closest('#ngPadtBtn')) {
      try { const r = await call('x', 'pppoe_padt', {}); toast(`${r.sessions || 0} PPPoE session(s) checked (${r.prepared_frames || 0} ready)`); }
      catch (err) { toast('PPPoE check failed', 'bad'); }
    } else if (t.closest('#ngKeepBtn')) {
      try { const r = await call('x', 'keeplist_sync', {}); toast(r.added ? `Added ${r.added} paths to sysupgrade.conf` : 'Keep-list already up to date'); load(true); }
      catch (err) { toast('Could not update keep-list', 'bad'); }
    } else if (t.closest('#ddAddBtn')) {
      NG.showDdnsAdd = !NG.showDdnsAdd; renderDdns();
    } else if (t.closest('#ddCancel')) {
      NG.showDdnsAdd = false; renderDdns();
    } else if (t.closest('#ddSave')) {
      const idv = ($('ddId').value || '').trim().toLowerCase().replace(/[^a-z0-9_-]/g, '');
      const prov = $('ddProv').value;
      const hostv = ($('ddHost').value || '').trim().toLowerCase();
      const zone = ($('ddZone').value || '').trim().toLowerCase();
      const tok = $('ddTok').value || '';
      const ipv4 = !$('ddV4').disabled && $('ddV4').checked;
      const ipv6 = $('ddV6').checked;
      if (!idv || !hostv) return toast('ID and hostname are required', 'bad');
      try {
        NG.ddns = await call('x', 'ddns_save', { id: idv, provider: prov, hostname: hostv, zone, token: tok, ipv4, ipv6, enabled: true });
        NG.showDdnsAdd = false; renderDdns(); toast(`Saved DDNS record ${hostv}`);
      } catch (err) { toast((err && err.detail) || (err && err.code) || 'Could not save DDNS record', 'bad'); }
    } else if (t.closest('[data-ddsync]')) {
      try { NG.ddns = await call('x', 'ddns_sync', { id: t.closest('[data-ddsync]').dataset.ddsync }); renderDdns(); toast('DDNS sync updated'); }
      catch (err) { toast('DDNS sync failed', 'bad'); }
    } else if (t.closest('[data-dddel]')) {
      try { NG.ddns = await call('x', 'ddns_del', { id: t.closest('[data-dddel]').dataset.dddel }); renderDdns(); toast('Removed DDNS entry'); }
      catch (err) { toast('Remove failed', 'bad'); }
    } else if (t.closest('#ulLblSave')) {
      const lbl = ($('ulLblIn').value || '').trim();
      if (!lbl) return toast('Enter a short label', 'bad');
      try { NG.uplinks = await call('x', 'uplink_label', { ifname: 'wan', label: lbl }); renderUplinks(); toast(`Saved WAN label: ${lbl}`); }
      catch (err) { toast('Could not save WAN label', 'bad'); }
    } else if (t.closest('#ulOntProbe')) {
      try { const r = await call('x', 'ont_probe', {}); toast(r.reachable ? `ONT reachable at ${r.ip} (${r.rtt_ms} ms)` : 'No upstream modem found'); load(true); }
      catch (err) { toast('ONT probe failed', 'bad'); }
    } else if (t.closest('[data-usbpin]')) {
      const [ifn, mac] = t.closest('[data-usbpin]').dataset.usbpin.split('|');
      if (!mac) return toast('No MAC reported on USB interface', 'bad');
      try { NG.uplinks = await call('x', 'usb_pin_mac', { ifname: ifn, mac, ipv6_relay: true }); renderUplinks(); toast(`Pinned ${ifn} MAC + IPv6 relay`); }
      catch (err) { toast('Could not pin USB modem MAC', 'bad'); }
    }
  });
}

async function load(force) {
  if (NG.busy && !force) return;
  if (!force && NG.shield && Date.now() - NG.at < 20000) {
    renderShield(); renderDdns(); renderUplinks(); return;
  }
  NG.busy = true;
  NG.at = Date.now();
  try {
    const [sh, dd, ul] = await Promise.all([
      call('x', 'shield_status').catch(() => null),
      call('x', 'ddns_status').catch(() => null),
      call('x', 'uplinks_status').catch(() => null),
    ]);
    if (sh) {
      NG.shield = sh;
      if (sh.reset_epoch != null) resetEpochCheck(sh.reset_epoch);
    }
    if (dd) NG.ddns = dd;
    if (ul) NG.uplinks = ul;
  } finally {
    NG.busy = false;
  }
  renderShield(); renderDdns(); renderUplinks();
}

function draw() {
  wire('sShieldBody');
  wire('sDdnsBody');
  wire('sUplinksBody');
  renderShield(); renderDdns(); renderUplinks();
  load(false);
}

window.JSP_NETGUARD = { draw, load, _state: NG };
})();
