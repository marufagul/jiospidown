import { DOT_PRESETS } from './probes/dns.mjs';
import { ipToInt, isPrivateIp, nowSec, vendorFromMac } from './util.mjs';

export function classifyNat4(wanIp) {
  if (!wanIp) return null;
  const n = ipToInt(wanIp);
  if (n === null) return null;
  const a = (n >>> 24) & 255;
  const b = (n >>> 16) & 255;
  if (a === 100 && b >= 64 && b <= 127) return { status: 'cgnat', wan_ip4: wanIp };
  if (isPrivateIp(wanIp)) return { status: 'double_nat', wan_ip4: wanIp };
  return { status: 'public', wan_ip4: wanIp };
}

export function buildStateDocument({
  store,
  hostIface,
  gatewayIp,
  hostRes,
  upnpStats,
  snmpStats,
  routerInfo,
  adapterTele,
  lanDevices,
  wifiEnv,
  dnsSrv,
  geoDb,
  latency,
  sparks,
}) {
  const ts = nowSec();
  const s = store.data;
  const dnsOn = Boolean(dnsSrv?.running);
  const upnpOk = Boolean(upnpStats?.available);
  const snmpOk = Boolean(snmpStats?.available);
  const adapterOk = Boolean(adapterTele?.authOk);
  const wifiSta = wifiEnv?.sta || null;

  const model = adapterTele?.model || routerInfo?.model || upnpStats?.model || 'Stock Router (LAN Auto-Detect)';
  const vendor = routerInfo?.brand || upnpStats?.manufacturer || null;
  const firmware = adapterTele?.firmware
    || (snmpStats?.sysDescr ? snmpStats.sysDescr.slice(0, 64) : null)
    || (routerInfo?.adapter && routerInfo.adapter !== 'none' ? `Auto-detected (${routerInfo.adapter})` : 'Vendor / Non-Rooted Router');

  const wanIp = upnpStats?.ip4 || adapterTele?.wanIp || null;
  const wanGeo = wanIp && geoDb?.loaded ? geoDb.lookupIp4(wanIp) : { cc: null, org: null };

  const downBps = upnpStats?.down_bps ?? snmpStats?.wanIf?.down_bps ?? null;
  const upBps = upnpStats?.up_bps ?? snmpStats?.wanIf?.up_bps ?? null;
  const wanRxBytes = upnpStats?.rx_bytes ?? snmpStats?.wanIf?.rx_bytes ?? null;
  const wanTxBytes = upnpStats?.tx_bytes ?? snmpStats?.wanIf?.tx_bytes ?? null;
  const todayRx = wanRxBytes !== null && s.todayBaseRx !== null ? Math.max(0, wanRxBytes - s.todayBaseRx) : null;
  const todayTx = wanTxBytes !== null && s.todayBaseTx !== null ? Math.max(0, wanTxBytes - s.todayBaseTx) : null;

  const radios = [];
  if (wifiSta) {
    radios.push({
      id: hostIface?.name || 'wlan0',
      phy: 'companion-wifi',
      band: wifiSta.band || '5',
      channel: wifiSta.channel || null,
      freq_mhz: wifiSta.freq_mhz || null,
      width_mhz: wifiSta.band === '2.4' ? 20 : 80,
      txpower_dbm: null,
      noise_dbm: null,
      standard: wifiSta.standard || null,
      wifi_tx_bps: wifiSta.link_mbps ? Math.round(wifiSta.link_mbps * 1e6) : null,
      bss: [{
        ifname: hostIface?.name || 'wlan0',
        ssid: wifiSta.ssid || null,
        bssid: wifiSta.bssid || null,
        segment: 'lan',
        stations: lanDevices.length,
        hidden: false,
      }],
    });
  }

  const onlineMacs = new Set();
  const devices = lanDevices.map((d) => {
    onlineMacs.add(d.mac);
    const saved = s.known[d.mac] || {};
    const firstSeen = saved.first_seen || d.first_seen || ts;
    s.known[d.mac] = {
      mac: d.mac,
      ip4: d.ip4 || saved.ip4 || null,
      host: d.host || saved.host || null,
      first_seen: firstSeen,
      last_seen: ts,
      mdns: d.mdns || saved.mdns || null,
    };

    const link = { ...(d.link || { type: 'unknown' }) };
    if (d.isSelf && wifiSta) {
      link.type = 'wifi';
      link.radio = hostIface?.name || 'wlan0';
      link.ifname = hostIface?.name || 'wlan0';
      link.ssid = wifiSta.ssid || null;
      link.band = wifiSta.band || '5';
      link.channel = wifiSta.channel || null;
      link.signal_dbm = wifiSta.sig ?? null;
      link.tx_rate_bps = wifiSta.link_mbps ? Math.round(wifiSta.link_mbps * 1e6) : null;
      link.rx_rate_bps = wifiSta.rx_mbps ? Math.round(wifiSta.rx_mbps * 1e6) : null;
      link.standard = wifiSta.standard || null;
    } else if (d.isGateway) {
      link.type = 'wired';
      link.port = 'gateway';
    }

    let devDns = null;
    let usingApps = [];
    if (dnsOn && d.ip4) {
      const aMap = dnsSrv.clientApps.get(d.ip4);
      const dMap = dnsSrv.clientDomains.get(d.ip4);
      const appsArr = aMap ? [...aMap.entries()].sort((a, b) => b[1].count - a[1].count).slice(0, 12) : [];
      const domsArr = s.settings.per_device_domains && dMap
        ? [...dMap.entries()].sort((a, b) => b[1].count - a[1].count).slice(0, 20).map(([k, v]) => [k, v.count])
        : undefined;
      devDns = {
        apps: appsArr.map(([k, v]) => [k, v.count]),
        blocked_today: 0,
        ...(domsArr ? { domains: domsArr } : {}),
      };
      usingApps = appsArr.filter(([, v]) => ts - v.last <= 180).slice(0, 8).map(([k, v]) => [k, v.count, v.last, 0]);
    }

    return {
      mac: d.mac,
      ip4: d.ip4 || null,
      ip6: d.ip6 || [],
      host: d.host || null,
      name: s.names[d.mac] || null,
      vendor: d.vendor || vendorFromMac(d.mac) || null,
      kind: s.kinds[d.mac] || d.detectedKind || null,
      os: d.os || null,
      segment: 'lan',
      first_seen: firstSeen,
      blocked: false,
      link,
      down_bps: null,
      up_bps: null,
      rate_src: null,
      spark_down_mbps: [],
      act: [],
      sig_hist: [],
      dns: devDns,
      flows: dnsOn && d.ip4 ? dnsSrv.recentFeed.filter(f => f[1] === d.ip4).slice(-12).map(f => [f[2], f[3], f[4], null, null]) : [],
      using: {
        apps: usingApps,
        sites: [],
        ips: null,
        p2p: null,
        cast: null,
        castto: null,
      },
      mdns: d.mdns || null,
    };
  });

  const offline = [];
  for (const [mac, k] of Object.entries(s.known)) {
    if (!onlineMacs.has(mac)) {
      offline.push({
        mac,
        last_seen: k.last_seen || ts,
        name: s.names[mac] || null,
        vendor: vendorFromMac(mac) || null,
        ip4: k.ip4 || null,
        blocked: false,
        mdns: k.mdns || null,
        host: k.host || null,
      });
    }
  }
  offline.sort((a, b) => b.last_seen - a.last_seen);
  if (offline.length > 64) offline.length = 64;

  const caps = {
    profile: `universal:${routerInfo?.id || 'generic-gateway'}`,
    vendor: [],
    wifi: wifiSta ? { ok: true, src: 'companion_wifi' } : { ok: false, why: 'no_wifi_adapter' },
    wifi_retries: { ok: false, why: 'companion_mode' },
    wired_hosts: { ok: true, src: snmpOk ? 'snmp+arp' : 'arp+lan_sweep' },
    host_rates: { ok: false, why: upnpOk || snmpOk ? 'wan_only_stock_router' : 'companion_mode', wired: null },
    flows: dnsOn ? { ok: true, src: 'companion_dns' } : { ok: false, why: 'dns_disabled' },
    flow_bytes: { ok: false, why: 'no_router_conntrack' },
    dns: dnsOn ? { ok: true, src: 'companion_dns', all_clients: true } : { ok: false, src: 'companion_dns', why: dnsSrv?.error || 'dns_not_enabled' },
    dns_blocked: dnsOn ? { ok: true, src: 'companion_dns' } : { ok: false, why: 'dns_not_enabled' },
    adblock: dnsOn ? { ok: true, src: 'companion_adblock', managed: true } : { ok: false, why: 'dns_not_enabled' },
    block: { ok: false, why: 'requires_router_root' },
    capture: { ok: false, why: 'requires_router_root' },
    crash: { ok: false, why: 'requires_router_root' },
    mdns: { ok: true, src: 'lan_mdns' },
    geo: geoDb?.loaded ? { ok: true, src: 'geo.bin' } : { ok: false, why: 'geo_db_missing' },
    sync: { ok: false, why: 'not_configured' },
    ipv6: { ok: false, why: 'ipv4_companion' },
  };

  const health = [];
  if (!upnpOk && !snmpOk && !adapterOk) {
    health.push({
      id: 'router_limited_api',
      level: 'info',
      since: ts,
      text: `Stock router detected (${model}). LAN devices & ping work automatically; enable UPnP on router or set SNMP/Web login in Settings for live WAN throughput.`,
      fix: 'Settings -> Universal Router',
      action: null,
    });
  }
  if (!dnsOn) {
    health.push({
      id: 'dns_companion_hint',
      level: 'info',
      since: ts,
      text: dnsSrv?.error === 'port_53_requires_admin_or_setcap'
        ? 'Local DNS Server (:53) needs Administrator / cap_net_bind_service privileges to track Apps & Sites.'
        : 'Start with --dns and point router DHCP DNS to this host IP to unlock live Apps, Domains, Ad Blocker, and Data Map on non-rooted routers.',
      fix: 'Run with --dns',
      action: null,
    });
  }
  if (!geoDb?.loaded) {
    health.push({
      id: 'geo_db_missing',
      level: 'info',
      since: ts,
      text: 'Offline location table (geo.bin) is missing; Data Map country & ASN lookup needs geo.bin.',
      fix: 'Run: node agent/index.mjs geo-update',
      action: null,
    });
  }

  const dnsToday = dnsOn
    ? { ...dnsSrv.today }
    : { queries: null, cached: null, forwarded: null, failed: null, blocked: null };

  const days = Object.keys(s.days).sort();
  const storage = [];
  if (hostRes.disk) {
    storage.push({
      role: 'data',
      path: store.dir,
      tier: 'other',
      total_bytes: hostRes.disk.total_bytes,
      used_bytes: hostRes.disk.used_bytes,
      free_bytes: hostRes.disk.free_bytes,
      mode: 'flash',
    });
  }

  return {
    schema: 2,
    ts,
    interval_s: 2,
    you: { ip: hostIface?.ip4 || null, mac: hostIface?.mac || null },
    caps,
    router: {
      model,
      vendor,
      soc: hostRes.arch || null,
      firmware,
      openwrt: null,
      target: hostRes.arch || null,
      kernel: hostRes.kernel || null,
      hostname: routerInfo?.title || gatewayIp || hostRes.hostname,
      uptime_s: adapterTele?.uptime_s ?? upnpStats?.uptime_s ?? snmpStats?.sysUpTime ?? hostRes.uptime_s,
      cpu_pct: adapterTele?.cpu_pct ?? hostRes.cpu_pct,
      load1: adapterTele?.load1 ?? hostRes.load1,
      temp_c: null,
      mem_total_bytes: adapterTele?.mem_total_bytes ?? hostRes.mem_total_bytes,
      mem_avail_bytes: adapterTele?.mem_avail_bytes ?? hostRes.mem_avail_bytes,
      swap_total_bytes: hostRes.mem_detail?.swap_total_bytes || null,
      swap_used_bytes: hostRes.mem_detail?.swap_used_bytes || null,
      conntrack: null,
      cpu_hist: sparks.cpu,
      mem_hist: sparks.mem,
      storage,
      self: {
        collector_rss_bytes: hostRes.rss_bytes,
        httpd_rss_bytes: hostRes.rss_bytes,
        data_bytes: null,
        run_bytes: null,
        written_today_bytes: null,
        write_budget_bytes: null,
      },
    },
    wan: {
      ifname: snmpStats?.wanIf?.name || (upnpOk ? 'upnp-igd' : hostIface?.name || 'wan'),
      l3_ifname: upnpOk ? 'upnp-igd' : (snmpStats?.wanIf?.name || null),
      phys_ifname: null,
      proto: upnpOk ? 'upnp-igd' : (snmpOk ? 'snmp' : 'lan-companion'),
      up: adapterTele?.wanUp ?? upnpStats?.up ?? (latency.cloudflare !== null || latency.google !== null),
      since: upnpStats?.uptime_s ? ts - upnpStats.uptime_s : null,
      ip4: wanIp,
      ip6: null,
      prefix6: null,
      peer: null,
      isp: wanGeo.org || vendor || null,
      down_bps: downBps,
      up_bps: upBps,
      today_rx_bytes: todayRx,
      today_tx_bytes: todayTx,
      spark_down_mbps: sparks.wanDown,
      latency_ms: {
        cloudflare: latency.cloudflare,
        google: latency.google,
        isp: latency.gateway,
      },
      gateway: gatewayIp || null,
      home_cc: wanGeo.cc || null,
      nat4: classifyNat4(wanIp),
    },
    lan: {
      segments: [{
        id: 'lan',
        ifname: hostIface?.name || 'lan',
        role: 'lan',
        ip4: gatewayIp || hostIface?.ip4 || null,
        cidr4: hostIface?.cidr4 || null,
        prefixes6: [],
      }],
    },
    radios,
    devices,
    offline,
    wifi_health: { retry_hist: {} },
    dns: {
      source: dnsOn ? 'companion_dns' : null,
      logging: dnsOn,
      all_clients: true,
      today: dnsToday,
      apps: dnsOn ? [...dnsSrv.globalApps.entries()].sort((a, b) => b[1] - a[1]).slice(0, 20) : [],
    },
    ...(dnsOn ? {
      adblock: {
        on: dnsSrv.adblockOn,
        managed: true,
        count: dnsSrv.blockSet.size,
        updated: dnsSrv.blockUpdated,
        busy: false,
        msg: null,
        allow: [...dnsSrv.allowSet],
        blocked_today: dnsSrv.today.blocked,
        top: [...dnsSrv.blockedCounts.entries()].sort((a, b) => b[1] - a[1]).slice(0, 12),
        link: null,
      },
    } : {}),
    feed: dnsOn ? dnsSrv.recentFeed : [],
    history: s.history,
    days,
    events: s.events,
    sync: { on: false, queued: 0, last_ok: null, err: null, sinks: [] },
    setup: { state: 'complete', topology: 'router', tier: 'standard' },
    health,
    vendor: {
      universal: {
        mode: 'companion',
        brand: routerInfo?.brand || null,
        router_id: routerInfo?.id || 'generic-gateway',
        adapter: routerInfo?.adapter || 'none',
        upnp: upnpOk,
        snmp: snmpOk,
        dns_port: dnsOn ? dnsSrv.port : null,
      },
    },
    ...(dnsOn ? {
      jio: {
        dot: {
          installed: true,
          running: true,
          preset: dnsSrv.dotPreset || 'cloudflare',
          auth_host: DOT_PRESETS[dnsSrv.dotPreset || 'cloudflare']?.servername || null,
        },
      },
    } : {}),
    features: { per_device_domains: Boolean(s.settings.per_device_domains) },
  };
}

export function buildChannelsDocument(wifiEnv) {
  const ts = nowSec();
  const sta = wifiEnv?.sta;
  const rawNets = Array.isArray(wifiEnv?.nets) ? wifiEnv.nets : [];
  if (!sta && rawNets.length === 0) {
    return { v: 1, t: ts, unsupported: true, radios: [] };
  }

  const byBand = { '2.4': [], '5': [] };
  for (const n of rawNets) {
    if (!n.bssid || !n.ch) continue;
    const item = {
      bssid: n.bssid,
      ...(n.ssid ? { ssid: n.ssid } : {}),
      ch: n.ch,
      width_mhz: [20, 40, 80, 160, 320].includes(n.width_mhz) ? n.width_mhz : 20,
      ...(typeof n.signal_dbm === 'number' ? { signal_dbm: Math.min(0, Math.round(n.signal_dbm)) } : {}),
      ...([4, 5, 6, 7].includes(n.gen) ? { gen: n.gen } : {}),
    };
    (n.ch <= 14 ? byBand['2.4'] : byBand['5']).push(item);
  }

  const radios = [];
  if (sta || byBand['2.4'].length > 0) {
    const ch24 = sta && sta.band === '2.4' && sta.channel ? sta.channel : 6;
    radios.push({
      id: 'radio24',
      band: '2.4',
      ...(sta && sta.band === '2.4' && sta.ssid ? { ssid: sta.ssid } : {}),
      channel: ch24,
      width_mhz: 20,
      nets: byBand['2.4'],
      scanned_at: wifiEnv?.scanned_at || ts,
    });
  }
  if ((sta && sta.band === '5') || byBand['5'].length > 0) {
    const ch5 = sta && sta.band === '5' && sta.channel ? sta.channel : 36;
    radios.push({
      id: 'radio5',
      band: '5',
      ...(sta && sta.band === '5' && sta.ssid ? { ssid: sta.ssid } : {}),
      channel: ch5,
      width_mhz: 80,
      nets: byBand['5'],
      scanned_at: wifiEnv?.scanned_at || ts,
    });
  }

  return { v: 1, t: ts, radios };
}

export function buildRtDocument({
  store,
  hostIface,
  hostRes,
  upnpStats,
  snmpStats,
  adapterTele,
  routerInfo,
  lanDevices,
  rtHist,
}) {
  const ts = nowSec();
  const memTotal = adapterTele?.mem_total_bytes ?? hostRes?.mem_total_bytes ?? 0;
  const memAvail = adapterTele?.mem_avail_bytes ?? hostRes?.mem_avail_bytes ?? 0;
  const md = hostRes?.mem_detail;
  const cpuPct = adapterTele?.cpu_pct ?? hostRes?.cpu_pct ?? 0;
  const thMax = hostRes?.thermal?.max_c ?? null;
  const disk = hostRes?.disk;
  const storage = disk ? [{
    mount: store?.dir || 'data',
    dev: 'companion-host',
    fstype: 'hostfs',
    total_bytes: disk.total_bytes,
    used_bytes: disk.used_bytes,
    free_bytes: disk.free_bytes,
    used_pct: disk.total_bytes > 0 ? Math.round((disk.used_bytes / disk.total_bytes) * 1000) / 10 : 0,
  }] : [];

  const ports = [];
  if (snmpStats?.wanIf || upnpStats?.available) {
    ports.push({
      name: snmpStats?.wanIf?.name || 'wan',
      role: 'wan',
      state: (upnpStats?.up ?? true) ? 'up' : 'down',
      up: upnpStats?.up ?? true,
      driver: upnpStats?.available ? 'upnp-igd' : 'snmp',
      rx_bps: upnpStats?.down_bps ?? snmpStats?.wanIf?.down_bps ?? 0,
      tx_bps: upnpStats?.up_bps ?? snmpStats?.wanIf?.up_bps ?? 0,
      rx_drops: 0,
      tx_drops: 0,
      rx_errs: 0,
      tx_errs: 0,
    });
  }
  if (hostIface?.name) {
    ports.push({
      name: hostIface.name,
      role: 'lan',
      state: 'up',
      up: true,
      driver: 'companion-nic',
      mtu: 1500,
    });
  }

  const verdicts = [];
  if (thMax !== null && thMax >= 85) {
    verdicts.push({ level: 'crit', title: `High thermal sensor (${thMax.toFixed(1)} °C)`, detail: 'Companion host thermal sensor is running hot.', metric: 'thermal' });
  }
  if (memTotal > 0 && memAvail / memTotal < 0.1) {
    verdicts.push({ level: 'warn', title: 'Low free memory', detail: `Only ${Math.round(memAvail / 1048576)} MiB available on companion host.`, metric: 'memory' });
  }
  if (!verdicts.length) {
    verdicts.push({
      level: 'ok',
      title: `Universal companion healthy (${routerInfo?.model || 'LAN mode'})`,
      detail: 'Showing live host CPU/RAM, UPnP/SNMP WAN rates, and LAN discovery without router root.',
      metric: 'all',
    });
  }

  const memObj = md || {
    total_bytes: memTotal,
    avail_bytes: memAvail,
    used_bytes: Math.max(0, memTotal - memAvail),
    free_bytes: memAvail,
    anon_bytes: Math.max(0, memTotal - memAvail),
    page_cache_bytes: 0,
    buffers_bytes: 0,
    tmpfs_shmem_bytes: 0,
    slab_bytes: 0,
    slab_recl_bytes: 0,
    slab_unrecl_bytes: 0,
    kernel_bytes: 0,
    dirty_bytes: 0,
    writeback_bytes: 0,
    swap_total_bytes: 0,
    swap_used_bytes: 0,
  };

  return {
    v: 1,
    ts,
    window_s: 180,
    uptime_s: adapterTele?.uptime_s ?? upnpStats?.uptime_s ?? snmpStats?.sysUpTime ?? hostRes?.uptime_s ?? 0,
    cpu: {
      busy_pct: cpuPct,
      user_pct: hostRes?.user_pct ?? cpuPct,
      sys_pct: hostRes?.sys_pct ?? 0,
      sirq_pct: 0,
      iow_pct: 0,
      irq_pct: hostRes?.irq_pct ?? 0,
      cores: hostRes?.cores ?? 1,
      core_pct: hostRes?.core_pct ?? [cpuPct],
      load1: adapterTele?.load1 ?? hostRes?.load1 ?? 0,
      load5: hostRes?.load5 ?? 0,
      load15: hostRes?.load15 ?? 0,
      policies: hostRes?.cpu_mhz ? [{ name: 'host', cur_mhz: hostRes.cpu_mhz, gov: 'host-os' }] : [],
    },
    thermal: hostRes?.thermal || { max_c: null, sensors: [], cooling: [], fans: [] },
    memory: memObj,
    conntrack: { count: lanDevices?.length || 0, max: null },
    ports,
    storage,
    flash: { mtds: [], ubis: [] },
    writes: { today_bytes: 0, budget_mb: 25 },
    subsystems: [
      { id: 'agent', name: 'jiospidown companion', note: 'Node.js LAN poller, mDNS/UPnP/SNMP & HTTP server', color: '#1DB5C4', cpu_pct: cpuPct, avg_pct: cpuPct, rss_bytes: hostRes?.rss_bytes || 0, pids: [process.pid] },
      { id: 'lan', name: 'LAN & DNS probes', note: 'Subnet ARP/NBNS discovery & gateway ping', color: '#006FFF', cpu_pct: hostRes?.sys_pct || 0, avg_pct: hostRes?.sys_pct || 0, rss_bytes: 0, pids: [] },
    ],
    peaks: [],
    processes: { supported: false, min_ram_mb: 128, reason: 'companion_mode', list: [] },
    hist: rtHist || { ts: [], cpu: [], user: [], sys: [], iow: [], sirq: [], mem_used_mb: [], mem_pct: [], mem_avail_mb: [], temp_c: [], rx_mbps: [], tx_mbps: [], ct: [], ct_hw: [], ct_sw: [], sn_drop: [] },
    windows: { '3m': rtHist || { ts: [], cpu: [], user: [], sys: [], iow: [], sirq: [], mem_used_mb: [], mem_pct: [], mem_avail_mb: [], temp_c: [], rx_mbps: [], tx_mbps: [], ct: [], ct_hw: [], ct_sw: [], sn_drop: [] } },
    verdicts,
  };
}

export function buildInsightsDocument({ store, dnsSrv, wanGeo }) {
  const s = store.data;
  const ts = nowSec();
  const cObj = Object.fromEntries(dnsSrv?.geoCountries || []);
  const oObj = Object.fromEntries(dnsSrv?.geoOrgs || []);
  const topList = dnsSrv ? [...dnsSrv.geoTop.values()].sort((a, b) => b.s - a.s).slice(0, 20) : [];
  return {
    v: 1,
    days: s.days,
    out: [],
    home_org: wanGeo?.org || null,
    now: {
      t: ts,
      v: 2,
      c: cObj,
      o: oObj,
      ca: {},
      dg: {},
      sr: { lat: Object.values(cObj).reduce((a, b) => a + b, 0) },
      ai: 0,
      top: topList,
      pq: { todo: 0, done: topList.length, t: ts, t0: ts },
    },
  };
}
