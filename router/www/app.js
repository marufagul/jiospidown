/* jiospidown UI: renders /api/x?op=state, refreshes every 2 s. The state document is read only by
   model.js (JIOSPIDOWN_MODEL.load); everything here works on the view model it returns. */
(() => {
const { $, esc, plural, dkey, ago, toast, copyText, saveUI: saveKit, setTheme: kitTheme, downloadCSV, ipPill } = window.JIOSPIDOWN_KIT;   // kit.js
const { call, say } = window.JIOSPIDOWN_CALL;   // call.js
const ICON = {
  pc:'<rect x="3" y="4" width="18" height="12" rx="1.5"/><path d="M8 20h8M12 16v4"/>',
  laptop:'<rect x="4" y="5" width="16" height="10" rx="1.5"/><path d="M2 19h20"/>',
  phone:'<rect x="7" y="2.5" width="10" height="19" rx="2.5"/><path d="M11 18.5h2"/>',
  tablet:'<rect x="4.5" y="2.5" width="15" height="19" rx="2"/><path d="M11 18.5h2"/>',
  tv:'<rect x="2.5" y="4" width="19" height="13" rx="1.5"/><path d="M8 21h8"/>',
  stb:'<rect x="2" y="8" width="20" height="8" rx="2"/><path d="M6 12h4M15 12h.01M18 12h.01"/>',
  camera:'<path d="M3 8a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8z"/><path d="m16 10 5-3v10l-5-3v-4z"/><circle cx="9" cy="12" r="2"/>',
  printer:'<path d="M6 9V4h12v5M6 18H4a2 2 0 0 1-2-2v-5a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v5a2 2 0 0 1-2 2h-2"/><rect x="6" y="14" width="12" height="7" rx="1"/>',
  console:'<rect x="2" y="6" width="20" height="12" rx="4"/><path d="M6 12h4M8 10v4M15.5 11h.01M17.5 13h.01"/>',
  iot:'<rect x="7" y="7" width="10" height="10" rx="2"/><path d="M10 3v4M14 3v4M10 17v4M14 17v4M3 10h4M3 14h4M17 10h4M17 14h4"/>',
  unknown:'<circle cx="12" cy="12" r="9"/><path d="M9.5 9.5a2.5 2.5 0 1 1 3.5 2.3c-.6.3-1 .9-1 1.6v.6M12 17h.01"/>',
  radio:'<circle cx="12" cy="12" r="8.5"/><circle cx="12" cy="12" r="3"/>',
  gw:'<rect x="2.5" y="8" width="19" height="8" rx="1.5"/><path d="M6 12h.01M9 12h.01"/>',
  globe:'<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c3 3 3 15 0 18M12 3c-3 3-3 15 0 18"/>',
  p2p:'<circle cx="6" cy="6" r="2.5"/><circle cx="18" cy="6" r="2.5"/><circle cx="12" cy="18" r="2.5"/><path d="M8.5 6h7M7.3 8.2l3.4 7.6M16.7 8.2l-3.4 7.6"/>',
  link:'<path d="M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1"/>',
  eth:'<rect x="3.5" y="5" width="17" height="14" rx="1.5"/><path d="M8 19v-4h8v4M8.5 9.5h.01M12 9.5h.01M15.5 9.5h.01"/>'
};
const svgI = (k, s = 20) => `<svg class="li" viewBox="0 0 24 24" width="${s}" height="${s}">${ICON[k] || ICON.unknown}</svg>`;
const APPS = window.JIOSPIDOWN_APPS || {}, BRAND = window.JIOSPIDOWN_BRAND || {};   // icons.js (always shipped); an app missing from it gets coloured initials
const initials = n => { const w = String(n).trim().split(/[\s._-]+/).filter(Boolean); return w.length > 1 ? (w[0][0] + w[1][0]).toUpperCase() : String(n).trim().slice(0, 2); };
const initBg = n => { let h = 0; for (const c of String(n)) h = (h * 31 + c.charCodeAt(0)) >>> 0; return `hsl(${h % 360} 46% 46%)`; };
const brandSvg = (b, s) => { const x = BRAND[b]; if (!x) return '';
  return x.img ? `<img src="${x.img}" width="${s}" height="${s}" alt="" class="bimg">`
    : `<svg class="brand" viewBox="0 0 24 24" width="${s}" height="${s}" style="fill:${x.c}"><path d="${x.p}"/></svg>`; };
const appLogo = (n, s, onTile) => { const a = APPS[n];
  if (!a) return `<span class="ltr${onTile ? ' c' : ''}" style="font-size:${Math.round(s * .6)}px">${esc(initials(n))}</span>`;
  if (a.g) return window.JIOSPIDOWN_GOOGLE_G.replace(/SZ/g, s);
  if (a.img) return `<img src="${a.img}" width="${s}" height="${s}" alt="" class="bimg">`;
  return `<svg class="brand" viewBox="0 0 24 24" width="${s}" height="${s}" style="fill:${a.fg || '#fff'}"><path d="${a.p}"/></svg>`; };
const appTile = (n, s, cls = '') => { const a = APPS[n];
  const bg = !a ? initBg(n) : a.img ? 'var(--card)' : (a.bg || 'var(--soft)');
  return `<span class="atile ${cls} ${a && (a.border || a.img) ? 'bd' : ''}" style="background:${bg}">${appLogo(n, s, true)}</span>`; };

/* ---------- formatting ---------- */
const mbps = bps => { const v = bps / 1e6; return v >= 100 ? v.toFixed(0) : v >= 10 ? v.toFixed(1) : v >= 1 ? v.toFixed(1) : v >= .01 ? v.toFixed(2) : v > 0 ? '<0.01' : '0'; };
const bytes = b => b >= 1e12 ? (b / 1e12).toFixed(2) + ' TB' : b >= 1e9 ? (b / 1e9).toFixed(1) + ' GB' : b >= 1e6 ? (b / 1e6).toFixed(1) + ' MB' : b >= 1e3 ? Math.round(b / 1e3) + ' KB' : b + ' B';
const dur = s => { s = Math.max(0, Math.floor(s)); const d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60);
  return d ? `${d}d ${h}h ${m}m` : h ? `${h}h ${String(m).padStart(2, '0')}m` : `${m}m ${String(s % 60).padStart(2, '0')}s`; };
const clock = ts => new Date(ts * 1000).toTimeString().slice(0, 8);
const isRandom = mac => /^.[26ae]/i.test(mac);
const kb = k => { const v = k / 1000; return v >= 1000 ? (v / 1000).toFixed(1) + ' GB' : v >= 100 ? Math.round(v) + ' MB' : v >= 1 ? v.toFixed(1) + ' MB' : Math.round(k) + ' KB'; };
const num = v => typeof v === 'number' && isFinite(v);
const mbpsOr = v => v == null ? '—' : mbps(v);   // a device with no rate source shows a dash, never 0
const mb = b => kb(b / 1024);                      // bytes, shown the way the kB figures always were
const BANDS = ['5', '2.4', '6'];
const widths = b => b === '2.4' ? [20, 40] : b === '6' ? [20, 40, 80, 160, 320] : [20, 40, 80, 160];
const CONN = { '5': '5 GHz', '2.4': '2.4 GHz', '6': '6 GHz', wired: 'Wired', unknown: 'Other' };
const connOf = d => d.link === 'wifi' ? d.band || 'unknown' : d.link;
const WIFI_GEN = { be: 'Wi-Fi 7', ax: 'Wi-Fi 6', ac: 'Wi-Fi 5', n: 'Wi-Fi 4', g: 'Wi-Fi 3', a: 'Wi-Fi 3' };
const wifiMode = d => [d.standard && (WIFI_GEN[d.standard] || d.standard.toUpperCase()), d.nss ? `${d.nss}×${d.nss}` : ''].filter(Boolean).join(' · ');
const linkTxt = d => d.link === 'wifi' ? `${d.band} GHz${d.sig ? `, ${d.sig} dBm` : ''}` : d.link === 'wired' ? `Wired${d.port ? `, port ${d.port}` : ''}` : 'Connection type not known';
const wifiDevs = () => D.devices.filter(d => d.link === 'wifi');
/* the ISP: wan.isp (config, else the owner of the WAN address); its logo when icons.js has one, else initials */
const ispName = () => D.isp || 'Your internet provider';
const ispShort = () => D.isp || 'Provider';
const ispKey = () => { const n = D.isp; if (!n) return null; const w = n.split(/\s+/)[0]; return APPS[n] ? n : APPS[w] ? w : null; };
const ispTile = s => D.isp ? appTile(ispKey() || ispShort(), s, 'mini') : svgI('globe', s + 4);   // no name known: a plain globe, not initials of a placeholder
const ispGlyph = (s, inSvg) => { const k = ispKey(), a = k && APPS[k];
  if (!D.isp) return svgI('globe', s);
  if (k && BRAND[k.toLowerCase()]) { const h = brandSvg(k.toLowerCase(), s); return inSvg ? h.replace('<img', '<image').replace(/class="bimg"|alt=""/g, '').replace('src=', 'href=') : h; }
  if (a && !a.img && !a.g) return `<svg width="${s}" height="${s}" viewBox="0 0 24 24"><rect width="24" height="24" rx="6" fill="${a.bg || 'var(--soft)'}"/><path d="${a.p}" transform="translate(4 4) scale(.667)" fill="${a.fg || '#fff'}"/></svg>`;
  return `<svg width="${s}" height="${s}" viewBox="0 0 24 24"><rect width="24" height="24" rx="6" fill="${initBg(ispShort())}"/><text x="12" y="16" text-anchor="middle" font-size="11" font-weight="700" fill="#fff">${esc(initials(ispShort()))}</text></svg>`; };

/* ---------- device identity ---------- */
const OUI = { '38:9b:73': 'tcl', 'd8:d6:68': 'tuya', '60:32:b1': 'tplink' };
// hostnames read better with spaces: MacBookPro -> MacBook Pro, Family-room-TV -> Family room TV
const prettyHost = h => h ? h.replace(/^(MacBook)(Pro|Air)/i, '$1 $2').replace(/^(iPhone|iPad|iMac)(?=[A-Z0-9])/, '$1 ').replace(/[-_]+/g, ' ').trim() : h;
// what a device says about itself over mDNS (name, model, services) beats any guess
const SVC = { airplay: 'AirPlay', raop: 'AirPlay audio', cast: 'Google Cast', homekit: 'HomeKit', spotify: 'Spotify Connect', printer: 'printing', firetv: 'Fire TV', androidtv: 'Android TV remote', smb: 'SMB files', http: 'web interface', esphome: 'ESPHome', matter: 'Matter', ssh: 'SSH' };
const DEV_TYPES = {
  phone: { ic: 'phone', kind: 'Phone' },
  laptop: { ic: 'laptop', kind: 'Laptop' },
  pc: { ic: 'pc', kind: 'Desktop PC' },
  tablet: { ic: 'tablet', kind: 'Tablet' },
  tv: { ic: 'tv', kind: 'Smart TV' },
  stb: { ic: 'stb', kind: 'Set-top box' },
  iot: { ic: 'iot', kind: 'Smart-home / IoT' },
  camera: { ic: 'camera', kind: 'Camera' },
  printer: { ic: 'printer', kind: 'Printer' },
  console: { ic: 'console', kind: 'Game console' },
  gw: { ic: 'gw', kind: 'Router / AP' }
};
function mdKind(md) {
  if (!md) return null;
  const m = md.model || '', s = new Set(md.services || []), mf = (md.maker || '').trim();
  if (/^AppleTV/i.test(m)) return { ic: 'tv', brand: 'apple', kind: 'Apple TV' };
  if (/^AudioAccessory/i.test(m)) return { ic: 'iot', brand: 'apple', kind: 'HomePod' };
  if (/^MacBookAir/i.test(m)) return { ic: 'laptop', brand: 'apple', kind: 'MacBook Air' };
  if (/^MacBookPro/i.test(m)) return { ic: 'laptop', brand: 'apple', kind: 'MacBook Pro' };
  if (/^(iMac|Macmini|MacPro|MacStudio)/i.test(m)) return { ic: 'pc', brand: 'apple', kind: 'Mac' };
  if (/^(MacBook|Mac\d)/i.test(m)) return { ic: 'laptop', brand: 'apple', kind: 'Mac' };
  if (/^iPhone/i.test(m)) return { ic: 'phone', brand: 'apple', kind: 'iPhone' };
  if (/^iPad/i.test(m)) return { ic: 'tablet', brand: 'apple', kind: 'iPad' };
  if (s.has('cast')) return /mini|audio|home|speaker|hub/i.test(m) && !/tv/i.test(m) ? { ic: 'iot', brand: null, kind: m || 'Google speaker' } : { ic: 'tv', brand: null, kind: m || 'Chromecast' };
  if (s.has('firetv')) return { ic: 'tv', brand: null, kind: 'Fire TV' };
  if (s.has('companion')) return { ic: null, brand: 'apple', kind: 'Apple device' };
  if (s.has('airplay') && mf) { const b = mf.toLowerCase(); return { ic: 'tv', brand: BRAND[b] ? b : null, kind: `${mf} TV` }; }
  if (s.has('airplay')) return { ic: 'tv', brand: null, kind: 'AirPlay TV' };
  if (s.has('androidtv')) return { ic: 'tv', brand: 'android', kind: 'Android TV' };
  if (s.has('printer')) return { ic: 'printer', brand: null, kind: 'Printer' };
  if (s.has('esphome')) return { ic: 'iot', brand: 'espressif', kind: 'ESPHome device' };
  if (s.has('matter')) return { ic: 'iot', brand: null, kind: 'Matter device' };
  if (s.has('homekit')) return { ic: 'iot', brand: null, kind: 'HomeKit device' };
  if (s.has('smb')) return { ic: 'pc', brand: null, kind: 'Network storage' };
  return null;
}
function vendorHint(vnd) {
  const s = (vnd || '').toLowerCase();
  if (!s) return null;
  if (s.includes('apple')) return { ic: 'phone', brand: 'apple', kind: 'Apple device' };
  if (s.includes('samsung')) return { ic: 'phone', brand: 'android', kind: 'Samsung device' };
  if (s.includes('google')) return { ic: 'phone', brand: 'android', kind: 'Google device' };
  if (s.includes('oneplus')) return { ic: 'phone', brand: 'oneplus', kind: 'OnePlus device' };
  if (s.includes('xiaomi')) return { ic: 'phone', brand: 'xiaomi', kind: 'Xiaomi device' };
  if (s.includes('nothing')) return { ic: 'phone', brand: 'android', kind: 'Nothing phone' };
  if (s.includes('honor') || s.includes('huawei') || s.includes('oppo') || s.includes('vivo') || s.includes('realme') || s.includes('motorola') || s.includes('tecno') || s.includes('infinix')) return { ic: 'phone', brand: 'android', kind: `${vnd} phone` };
  if (s.includes('sony')) return { ic: 'console', brand: 'playstation', kind: 'Sony device' };
  if (s.includes('nintendo')) return { ic: 'console', brand: null, kind: 'Nintendo console' };
  if (s.includes('microsoft')) return { ic: 'laptop', brand: 'windows', kind: 'Microsoft device' };
  if (s.includes('intel') || s.includes('dell') || s.includes('hp ') || s === 'hp' || s.includes('lenovo') || s.includes('asus')) return { ic: 'laptop', brand: 'windows', kind: `${vnd} PC` };
  if (s.includes('raspberry')) return { ic: 'pc', brand: 'linux', kind: 'Raspberry Pi' };
  if (s.includes('synology') || s.includes('qnap')) return { ic: 'pc', brand: null, kind: `${vnd} NAS` };
  if (s.includes('espressif')) return { ic: 'iot', brand: 'espressif', kind: 'ESP smart device' };
  if (s.includes('tuya')) return { ic: 'iot', brand: 'tuya', kind: 'Tuya smart device' };
  if (s.includes('tp-link')) return { ic: 'gw', brand: 'tplink', kind: 'TP-Link device' };
  if (s.includes('ubiquiti') || s.includes('netgear') || s.includes('zyxel') || s.includes('mikrotik')) return { ic: 'gw', brand: null, kind: `${vnd} network device` };
  if (s.includes('epson') || s.includes('brother') || s.includes('canon')) return { ic: 'printer', brand: null, kind: `${vnd} printer` };
  if (s.includes('roku') || s.includes('tcl')) return { ic: 'tv', brand: s.includes('tcl') ? 'tcl' : null, kind: `${vnd} TV` };
  if (s.includes('sonos')) return { ic: 'iot', brand: null, kind: 'Sonos speaker' };
  return { ic: null, brand: null, kind: `${vnd} device` };
}
function classify(d) {
  const h = (d.name || d.host || '').toLowerCase();
  const apps = new Set((d.apps || []).map(a => a[0]));
  const doms = (d.domains || []).map(x => x[0]).concat((d.flows || []).map(f => f[0])).join(' ').toLowerCase();
  const vh = vendorHint(d.vendor);
  let ic = (vh && vh.ic) || 'unknown', brand = (vh && vh.brand) || OUI[(d.mac || '').slice(0, 8)] || null, kind = (vh && vh.kind) || 'Unknown device', guess = false, byDom = false;
  if (/iphone/.test(h)) { ic = 'phone'; brand = 'apple'; kind = 'iPhone'; }
  else if (/ipad/.test(h)) { ic = 'tablet'; brand = 'apple'; kind = 'iPad'; }
  else if (/ipod/.test(h)) { ic = 'phone'; brand = 'apple'; kind = 'iPod touch'; }
  else if (/apple[-_ ]?tv/.test(h)) { ic = 'tv'; brand = 'apple'; kind = 'Apple TV'; }
  else if (/homepod/.test(h)) { ic = 'iot'; brand = 'apple'; kind = 'HomePod'; }
  else if (/macbook|imac|mac[-_ ]?(mini|pro|studio)|(^|[^a-z])mac([^a-z]|$)/.test(h)) { ic = /imac|mini|studio|macpro/.test(h) ? 'pc' : 'laptop'; brand = 'apple'; kind = 'Mac'; }
  else if (/oneplus/.test(h)) { ic = 'phone'; brand = 'oneplus'; kind = 'OnePlus phone'; }
  else if (/cmf[-_ ]?phone|nothing[-_ ]?phone|\bhonor|\bhuawei|\bhma-|\blya-|\bjsn-|\bredmi|\bpoco|xiaomi|\bmi[-_ ]?(note|mix|pad|\d)|samsung|galaxy|\bsm-[a-z]\d|pixel|nexus|vivo|iqoo|oppo|realme|\brmx\d|\bcph\d|motorola|\bmoto\b|nokia|xperia|tecno|infinix|itel|lava|zenfone|rog[-_ ]?phone|android|\bphone\b|lenovo.*tab|galaxy[-_ ]?tab/.test(h) && !/iphone|windows/.test(h)) {
    ic = /tab|\bpad\b/.test(h) ? 'tablet' : 'phone'; brand = 'android'; kind = ic === 'tablet' ? 'Android tablet' : 'Android phone';
  }
  else if (/chromebook|chromeos/.test(h)) { ic = 'laptop'; brand = 'chrome'; kind = 'Chromebook'; }
  else if (/ubuntu|debian|fedora|archlinux|manjaro|linuxmint|pop[-_ ]?os|opensuse|nixos|kali|raspberrypi|raspbian|\brpi\b|linux|steamdeck|steamos|proxmox|truenas/.test(h)) {
    ic = /raspberrypi|raspbian|\brpi\b|proxmox|truenas/.test(h) ? 'pc' : 'laptop'; brand = 'linux'; kind = /raspberrypi|raspbian|\brpi\b/.test(h) ? 'Raspberry Pi' : 'Linux PC';
  }
  else if (/^desktop-|^laptop-|windows|\bwin(10|11)\b|surface[-_ ]?(pro|laptop|go|book|studio)|thinkpad|ideapad|legion|pavilion|inspiron|latitude|vostro|elitebook|probook|envy|spectre|xps[-_ ]?\d|zenbook|vivobook|victus|omen|predator|nitro/.test(h)) {
    ic = /^laptop-|thinkpad|ideapad|pavilion|inspiron|latitude|vostro|elitebook|probook|envy|spectre|xps|zenbook|vivobook|victus|surface/.test(h) ? 'laptop' : 'pc';
    brand = 'windows'; kind = 'Windows PC';
  }
  else if (/jiostb|jio[-_ ]?settopbox|reliance[-_ ]?jio|bravia|roku|firetv|chromecast|androidtv|mitv|webos|tizen|\btv\b/.test(h)) {
    ic = 'tv'; kind = /jio/.test(h) ? 'Jio Set-Top Box' : 'TV'; brand = /jio|androidtv|mitv/.test(h) ? 'android' : (brand || null);
  }
  else if (/epson|canon|brother|laserjet|deskjet|printer/.test(h)) { ic = 'iot'; kind = 'Printer'; }
  else if (/espressif|esp[_-]|shelly|sonoff|tasmota/.test(h)) { ic = 'iot'; brand = /esp|espressif/.test(h) ? 'espressif' : null; kind = 'Smart-home device'; }
  else if (/zhimi|xiaomi|yeelink|lumi/.test(h)) { ic = 'iot'; brand = 'xiaomi'; kind = 'Xiaomi device'; }
  else if (/^ps[345]|playstation/.test(h) || apps.has('PlayStation') || /playstation\.(net|com)/.test(doms)) { ic = 'tv'; brand = 'playstation'; kind = /ps5/.test(h + ' ' + doms) ? 'PlayStation 5' : /ps4/.test(h + ' ' + doms) ? 'PlayStation 4' : 'PlayStation'; byDom = !h; }
  else if (/(^|[^a-z])nas([^a-z]|$)|diskstation|synology|qnap/.test(h)) { ic = 'pc'; kind = 'Network storage'; }
  else if (brand === 'tuya') { ic = 'iot'; kind = 'Tuya smart device'; }
  else if (brand === 'tcl') { ic = 'tv'; kind = 'TCL TV'; }
  else if (brand === 'tplink') { ic = 'gw'; kind = 'TP-Link router'; }
  else {
    guess = true;
    if ((apps.has('iCloud') || apps.has('Apple') || /icloud\.com|push\.apple\.com|gs-loc\.apple\.com|mesu\.apple\.com|gdmf\.apple\.com|captive\.apple\.com|mzstatic\.com/.test(doms)) && !/gstatic|android|windows/.test(doms)) { brand = 'apple'; ic = 'phone'; kind = 'Likely an Apple device'; }
    else if (apps.has('Google Play') || /connectivitycheck|android\.|android\.clients\.google|mtalk\.google\.com|fcm\.googleapis\.com|epdg\.epc\.|hicloud\.com|hihonor|heytap|miui\.com|samsungcloud|nothing\.tech|oneplus\.|play\.googleapis/.test(doms)) { brand = 'android'; ic = 'phone'; kind = 'Likely an Android phone'; }
    else if (apps.has('Microsoft') || /msftconnecttest|msftncsi|windowsupdate|update\.microsoft|delivery\.mp\.microsoft|wns\.windows\.com/.test(doms)) { brand = 'windows'; ic = 'laptop'; kind = 'Likely a Windows PC'; }
    else if (/connectivity-check\.ubuntu|changelogs\.ubuntu|archive\.ubuntu|security\.ubuntu|fedoraproject\.org|deb\.debian\.org|archlinux\.org|snapcraft\.io/.test(doms)) { brand = 'linux'; ic = 'laptop'; kind = 'Likely a Linux PC'; }
    else if (apps.has('Grammarly') || /signaler-pa|clients6\.google|chrome/.test(doms)) { brand = 'chrome'; ic = 'laptop'; kind = 'Likely a laptop with Chrome'; }
    else if (apps.has('Tuya')) { brand = 'tuya'; ic = 'iot'; kind = 'Likely a Tuya smart device'; }
    else if (apps.has('Xiaomi')) { brand = 'xiaomi'; ic = 'iot'; kind = 'Likely a Xiaomi device'; }
    else guess = false;
  }
  const mk = mdKind(d.mdns);
  if (mk) { if (mk.ic) ic = mk.ic; if (mk.brand) brand = mk.brand; kind = mk.kind; guess = false; }
  const autoKind = kind;
  const dt = d.dtype && DEV_TYPES[d.dtype];
  if (dt) { ic = dt.ic; kind = dt.kind; brand = null; guess = false; }
  const label = d.name || (d.mdns && d.mdns.name) || prettyHost(d.host) || (byDom ? kind : null) || (dt ? kind : null) || (guess ? kind.replace('Likely ', '').replace(/^an? /, '').replace(/^./, c => c.toUpperCase()) : null) || `Device ${d.mac.slice(-8)}`;
  return { ic, brand, kind, autoKind, label, guess };
}
const devIcon = (d, s = 20) => d._c.brand && BRAND[d._c.brand] ? brandSvg(d._c.brand, s) : svgI(d._c.ic, s);

/* ---------- state ---------- */
const VIEWS = ['dash', 'ins', 'map', 'metrics', 'vpn', 'mesh', 'wifi', 'channels', 'topo', 'radios', 'clients', 'flows', 'logs', 'settings', 'sync', 'remote'];
const S = { view: 'dash', range: 'd1', series: 'wan', hi: null, show: { d: true, u: true, c: true }, sel: null, md: false, fopen: false, tab: 'logs', q: '', bands: {}, rband: 'all', types: {}, status: { on: true, off: false }, caps: {} };   // bands: connection filter, key -> false when hidden
const root = document.documentElement;
let D = null, failCount = 0, busy = false;
{ const v = window.JIOSPIDOWN_KIT.ui(); if (['h1', 'd1', 'w1', 'm1'].includes(v.range)) S.range = v.range; if (v.redact) root.classList.add('redact'); }   // the page comes from the address (routes below)
if (!root.dataset.theme) root.dataset.theme = 'light';
const saveUI = () => saveKit({ range: S.range });

/* ---------- in-page dialog (replaces prompt/confirm) ---------- */
const dlg = $('dlg');
let pend = null;
const fin = v => { const r = pend; pend = null; if (dlg.open) dlg.close(); if (r) r(v); };
function ask(o) {
  if (!dlg.showModal) return Promise.resolve(o.input ? prompt(o.title + '\n' + o.body, o.value || '') : (confirm(o.title + '\n' + o.body) || null));
  fin(null);
  return new Promise(res => {
    $('dlgT').textContent = o.title; $('dlgB').textContent = o.body;
    const inp = $('dlgI'), sel = $('dlgSel'), ok = $('dlgOk');
    inp.hidden = !o.input; inp.value = o.value || ''; inp.placeholder = o.hint || ''; inp.setAttribute('aria-label', o.label || o.title);
    if (sel) {
      sel.hidden = !o.select;
      if (o.select) {
        sel.setAttribute('aria-label', o.select.label || 'Type');
        sel.innerHTML = o.select.options.map(([v, t]) => `<option value="${esc(v)}">${esc(t)}</option>`).join('');
        sel.value = o.select.value || '';
      }
    }
    ok.textContent = o.ok || 'OK'; ok.className = 'btn ' + (o.danger ? 'dngf' : 'pri');
    pend = res; dlg.showModal();
    if (o.input) { inp.focus(); inp.select(); } else (o.danger ? $('dlgX') : ok).focus();
  });
}
$('dlgF').addEventListener('submit', e => {
  e.preventDefault();
  const sel = $('dlgSel');
  if (sel && !sel.hidden) return fin({ value: $('dlgI').hidden ? true : $('dlgI').value, select: sel.value });
  fin($('dlgI').hidden ? true : $('dlgI').value);
});
$('dlgX').addEventListener('click', () => fin(null));
dlg.addEventListener('cancel', e => { e.preventDefault(); fin(null); });
dlg.addEventListener('close', () => fin(null));
dlg.addEventListener('mousedown', e => { if (e.target === dlg) fin(null); });

/* ---------- sign-in ---------- */
// POST op=login sets an HttpOnly cookie, so page scripts never hold the key. Any request answered
// 401 brings this box up (call.js onAuth); requests and their failures are call.js's.
let AUTH = { mode: 'key', has_user: false, username: '', router_login: false, luci: false };
async function loadAuthInfo() {
  try {
    const r = await fetch('api/x?op=auth_info', { cache: 'no-store', credentials: 'same-origin' });
    if (r.ok) { const j = await r.json(); if (j && j.mode) AUTH = j; }
  } catch (e) {}
  return AUTH;
}
function applyKeyboxMeta() {
  const isRouter = AUTH.mode === 'router', showUser = isRouter || AUTH.has_user;
  $('keyUserRow').hidden = !showUser;
  if (isRouter) {
    $('keyT').textContent = 'Sign in';
    $('keyHint').textContent = 'Enter your OpenWrt router username and password.' + (AUTH.luci ? ' Or open from LuCI Status → jiospidown.' : '');
    if (!$('keyuser').value) $('keyuser').value = 'root';
    $('keyin').placeholder = 'Router password';
  } else if (AUTH.has_user) {
    $('keyT').textContent = 'Sign in';
    $('keyHint').textContent = 'Enter your JioSpidown dashboard username and password.' + (AUTH.luci ? ' Or open from LuCI Status → jiospidown.' : '');
    if (!$('keyuser').value && AUTH.username) $('keyuser').value = AUTH.username;
    $('keyin').placeholder = 'Dashboard password';
  } else {
    $('keyT').textContent = 'Enter access key';
    $('keyHint').innerHTML = 'Run <code>jiospidown key</code> on the router to see it.' + (AUTH.luci ? ' With LuCI, <b>Status → jiospidown</b> signs you in without it.' : '');
    $('keyin').placeholder = 'Access key';
  }
}
function showKey(err) {
  fin(null);
  const was = $('keybox').hidden; $('keybox').hidden = false; $('app').inert = true; $('keyerr').textContent = err || '';
  applyKeyboxMeta();
  loadAuthInfo().then(() => { if (!$('keybox').hidden) applyKeyboxMeta(); });
  if (was || err) setTimeout(() => { ($('keyUserRow').hidden || $('keyuser').value ? $('keyin') : $('keyuser')).focus(); }, 50);
}
window.JIOSPIDOWN_CALL.onAuth(() => showKey(''));
const signedIn = () => { $('keyin').value = ''; $('keyerr').textContent = ''; $('keybox').hidden = true; $('app').inert = false; poll(); };
$('keyshow').addEventListener('click', () => {
  const show = $('keyin').type === 'password';
  $('keyin').type = show ? 'text' : 'password';
  $('keyshow').textContent = show ? 'Hide' : 'Show';
  $('keyshow').setAttribute('aria-pressed', show);
});
$('keyform').addEventListener('submit', async e => {
  e.preventDefault();
  const isRouter = AUTH.mode === 'router', needUser = isRouter || AUTH.has_user;
  const username = needUser ? $('keyuser').value.trim() : '';
  const k = $('keyin').value.trim();
  if (needUser && !username) { $('keyerr').textContent = 'Enter your username.'; return $('keyuser').focus(); }
  if (!k) { $('keyerr').textContent = needUser ? 'Enter your password.' : 'Enter the access key.'; return $('keyin').focus(); }
  $('keyerr').textContent = 'Checking…';
  try {
    await window.JIOSPIDOWN_CALL.login(needUser ? { username, password: k } : { key: k });
  } catch (f) {
    $('keyerr').textContent = f.kind === 'auth'
      ? (isRouter ? 'Incorrect router username or password.' : needUser ? 'Incorrect dashboard username or password.' : 'That key was not accepted. Check it and try again.')
      : `Could not sign in. ${say(f)}`;
    return $('keyin').select();
  }
  signedIn();
});
// LuCI's Status → jiospidown opens the page with a one-time code in the fragment (luci-app-jiospidown)
const luciCode = (location.hash.match(/^#luci=([0-9a-f]{32})$/) || [])[1];
if (luciCode) {
  history.replaceState(null, '', location.pathname + location.search);
  window.JIOSPIDOWN_CALL.login({ handoff: luciCode }).then(signedIn,
    () => showKey('The sign-in link from LuCI has expired. Open jiospidown from LuCI again, or sign in below.'));
}

const setLive = (bad, txt) => { const l = $('live'); if (l.dataset.s === txt) return; l.dataset.s = txt; l.className = 'pill' + (bad ? ' bad' : ''); l.innerHTML = '<span class="d"></span>' + txt; };
async function poll() {
  if (busy) return; busy = true;
  try {
    D = window.JIOSPIDOWN_MODEL.load(await call('x', 'state')); failCount = 0; prep();
    const s = getSelection(); // don't wipe text the user is selecting to copy
    if (!(s && !s.isCollapsed && $('main').contains(s.anchorNode))) render();
    setLive(false, 'Live');
  } catch (f) {
    if (f.kind !== 'auth' && ++failCount > 1) setLive(true, f.code === 'collector not running' ? 'jiospidown stopped' : 'Reconnecting');
  }
  busy = false;
}
setInterval(() => { if (!document.hidden && $('keybox').hidden) poll(); }, 2000);
document.addEventListener('visibilitychange', () => { if (!document.hidden && $('keybox').hidden) poll(); });

const byTraffic = (a, b) => ((b._s ?? b._t) - (a._s ?? a._t)) || a._c.label.localeCompare(b._c.label) || a.mac.localeCompare(b.mac);
// the device list is ordered by traffic, but holds its order while someone is using it so rows don't jump
// the list re-sorts by speed every poll, except while you're pointing at it or just touched/scrolled it
let ord = [], usedAt = 0, overList = false;
const EMA = {};
$('clist').addEventListener('pointerenter', e => { if (e.pointerType === 'mouse') overList = true; });
$('clist').addEventListener('pointerleave', () => { overList = false; if (D && S.view === 'clients') drawList(); });
['pointerdown', 'wheel', 'touchmove', 'keydown'].forEach(ev => $('clist').addEventListener(ev, () => usedAt = Date.now(), { passive: true }));
function prep() {   // UI-only derived fields on top of the view model: classification and smoothed speed
  D.devices.forEach(d => { d._c = classify(d); d._t = (d.down_bps || 0) + (d.up_bps || 0); d._s = EMA[d.mac] = EMA[d.mac] == null ? d._t : EMA[d.mac] * .6 + d._t * .4; });
  D.offline.forEach(d => { d._c = classify(d); d._t = 0; });
  redactNames();
  if (!S.sel || !D.byMac[S.sel]) S.sel = [...D.devices].sort(byTraffic)[0]?.mac || null;
}

const setOn = (sel, f) => document.querySelectorAll(sel).forEach(b => { const on = f(b); b.classList.toggle('on', on); b.setAttribute('aria-pressed', on); });

/* ---------- router health ---------- */
// one row per resource: k label, v text, p percent used (null = unknown), tip for Settings
const STIER = { flash: ['Flash storage', 'History and settings, kept across reboots.'], usb: ['USB storage', 'History and settings on the USB stick, kept across reboots.'], ram: ['RAM disk', 'Temporary storage held in memory. It is wiped when the router reboots.'] };
function healthRows(r) {
  const used = num(r.mem_total_bytes) && num(r.mem_avail_bytes) && r.mem_total_bytes > 0 ? r.mem_total_bytes - r.mem_avail_bytes : null, ct = r.conntrack;
  const part = (a, b) => num(a) && num(b) && b > 0 ? Math.min(100, Math.max(0, a / b * 100)) : null;
  return {
    cpu: { k: 'CPU', sk: 'Processor', v: num(r.cpu_pct) ? Math.round(r.cpu_pct) + '%' : '—', p: r.cpu_pct, tip: 'Load average. Above the number of cores means work is queueing.' },
    mem: { k: 'Memory', sk: 'Memory used', v: used != null ? `${mb(used)} of ${mb(r.mem_total_bytes)}` : '—', p: part(used, r.mem_total_bytes) },
    store: r.storage.filter(s => num(s.total_bytes)).map(s => { const [k, tip] = STIER[s.tier] || ['Storage', ''], u = num(s.free_bytes) != null ? s.total_bytes - s.free_bytes : null;
      return { k, sk: k, tip: tip + (s.path ? ` ${s.path}` : ''), v: u == null ? '—' : s.tier === 'ram' ? `${mb(u)} of ${mb(s.total_bytes)}` : `${mb(s.free_bytes)} free of ${mb(s.total_bytes)}`, p: part(u, s.total_bytes) }; }),
    conn: { k: 'Connections', sk: 'Connections tracked', v: num(ct.count) && ct.max > 0 ? `${ct.count.toLocaleString()} of ${ct.max.toLocaleString()}` : '—', p: part(ct.count, ct.max),
      tip: D.has('flows') ? '' : esc(D.why('flows')) }
  };
}
const syncTxt = s => !s || !s.on ? (D.cap('sync').why === 'not_configured' ? 'Not set up' : 'Off') : s.err ? 'Uploads failing, retrying' : s.last_ok ? `On, last sent ${ago(s.last_ok)}` : 'On, nothing sent yet';
const ndTxt = r => { const n = r.self, ram = (n.collector_rss_bytes || 0) + (n.httpd_rss_bytes || 0) + (n.run_bytes || 0); const t = (r.storage.find(s => s.role === 'data') || {}).tier;
  return ram || n.data_bytes ? `${mb(ram)} RAM, ${mb(n.data_bytes || 0)} of ${t === 'usb' ? 'the USB stick' : t === 'ram' ? 'memory' : 'flash'}` : '—'; };

/* ---------- ad blocker ---------- */
const adPend = { on: null, at: 0 };  // show the toggle as flipped until the router confirms
function adState() {   // null: no ad blocker on this router
  const a = D.adblock; if (!a || !D.has('adblock')) return null;
  if (adPend.on != null && (a.on === adPend.on || Date.now() - adPend.at > 20000)) adPend.on = null;
  return adPend.on == null ? a : { ...a, on: adPend.on, busy: adPend.on && !a.count };
}
const AD_RO = 'Managed by AdGuard Home. Change it there; jiospidown only shows it.';
// a card for a feature this router can't provide: the card keeps its title and says why (caps.<f>.why)
function offCard(el, title, why) {
  el = typeof el === 'string' ? $(el) : el; const off = !!why; el.classList.toggle('off', off);
  let n = el.querySelector(':scope > .capnote'); if (!off) { if (n) n.remove(); return off; }
  if (!n) { n = document.createElement('div'); n.className = 'capnote'; el.prepend(n); }
  put(n, `<div class="th"><h2>${esc(title)}</h2></div><div class="wait"><div class="xbig">Not available</div><div class="sub">${esc(why)}</div></div>`);
  return off;
}
const adDomains = a => `${(a.count || 0).toLocaleString()} domains${a.updated ? `, list updated ${ago(a.updated)}` : ''}`;
const sRow = (k, v, tip, id) => `<div${tip ? ` tabindex="0" data-k="${id}" data-tip="${tip}"` : ''}><span class="k">${k}</span><span class="v">${v}</span></div>`;   // data-k lets keep() give focus back
const sSt = (k, t) => `${SI(k)}<span>${t}</span>`;
const adUpd = { at: 0, focus: false };   // Update now: show it as running for a few seconds even if the router finishes between two refreshes
function drawAdSettings() {
  const a = adState(), q = D.dns.today;
  offCard($('adOn2').closest('.card2'), 'Ad blocker', a ? '' : D.why('adblock')); offCard($('allowForm').closest('.card2'), 'Allowed domains', a ? '' : D.why('adblock'));
  if (!a) return;
  const loading = a.on && a.busy && !a.count, busy = a.busy || Date.now() - adUpd.at < 4000, ro = !a.managed; $('adOn2').checked = a.on; $('adOn2').disabled = ro;
  $('allowForm').hidden = ro;
  if (!a.on) put('sAdTop', `<div class="xstat"><div class="xbig xstate">Off</div><div class="sub">Blocks ads, trackers and malware sites for every device on your network.</div></div>`);
  else if (loading) put('sAdTop', `<div class="xstat"><div class="xbig xstate">Starting</div><div class="sub">Downloading the block list. This takes a few seconds.</div></div>`);
  else { const pct = q.queries ? a.blocked_today / q.queries * 100 : 0;
    put('sAdTop', `<div class="duo"><div class="xstat"${a.blocked_today && q.queries ? ` tabindex="0" data-k="today" data-tip="${pct < 10 ? pct.toFixed(1) : Math.round(pct)}% of today's ${q.queries.toLocaleString()} lookups"` : ''}><div class="k">Blocked today</div><div class="xbig">${(a.blocked_today || 0).toLocaleString()}</div></div>
      <div class="xstat"><div class="k">Domains on the list</div><div class="xbig">${(a.count || 0).toLocaleString()}</div></div></div>`); }
  const ae = document.activeElement, upd = ae && ae.id === 'adUpdate' || adUpd.focus && !busy && S.view === 'settings' && (!ae || ae === document.body);   // a disabled button drops focus; hand it back
  if (!busy) adUpd.focus = false;
  if (put('sAdKv', (a.on && !loading ? sRow('Status', sSt('ok', 'On')) : '')
    + (ro ? sRow('Managed by', '<span>AdGuard Home</span>', AD_RO, 'ro')
      : sRow('Block list', `<a href="https://github.com/StevenBlack/hosts" target="_blank" rel="noopener">StevenBlack Unified ↗</a>`, 'Ads and malware. Refreshed daily around 4 AM.', 'list')
      + `<div><span class="k">List updated</span><span class="v"><span${a.updated && !busy ? '' : ' class="dimv"'}>${busy ? 'Updating' : a.updated ? esc(ago(a.updated)) : 'Not yet'}</span><button class="btn2 ghost" id="adUpdate"${busy ? ' disabled' : ''}>${busy ? 'Updating' : 'Update now'}</button></span></div>`
      + sRow('Router memory', '<span>About 17 MB while on</span>'))) && upd && $('adUpdate')) $('adUpdate').focus({ preventScroll: true });
  put('sAdMsg', a.msg ? esc(a.msg) : '');
  const l = a.allow || [];
  put('alNote', ro ? 'set in AdGuard Home' : l.length ? `${plural(l.length, 'domain')}, never blocked` : 'never blocked');
  put('allowList', l.map(d => `<li><span class="dm" data-tip="${esc(esc(d))}">${esc(d)}</span>${ro ? '' : `<button class="btn2 ghost" data-unallow="${esc(d)}" aria-label="Block ${esc(d)} again">Block again</button>`}</li>`).join(''));
  $('allowList').hidden = !l.length; $('allowNone').hidden = !!l.length; put('allowNone', ro ? esc(AD_RO) : 'None yet.');
}
async function toggleAd(on) {
  adPend.on = on; adPend.at = Date.now(); drawAd(); drawAdSettings();
  try { await call('x', 'adblock', { on }); toast(on ? 'Ad blocker turned on' : 'Ad blocker turned off'); }
  catch (f) { adPend.on = null; failed(f, "Couldn't change the ad blocker."); }
  drawAd(); drawAdSettings();
}
const DOMAIN = /^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$/;
async function allowDomain(d, allow) {
  const a = D.adblock || {};
  try {
    await call('x', 'adblock_allow', { domain: d, allow });
    a.allow = (a.allow || []).filter(x => x !== d).concat(allow ? [d] : []);
    if (allow) a.top = (a.top || []).filter(x => x[0] !== d);
    toast(allow ? `${d} is allowed` : `${d} is blocked again`);
  } catch (f) { failed(f); }
  drawAd(); drawAdSettings();
}

/* ---------- Home ---------- */
/* write only when something changed, so a 2 s refresh touches a handful of nodes */
/* download / upload arrows drawn like the icon set, not font glyphs */
const ADN = '<svg class="arr" viewBox="0 0 24 24" aria-label="down"><path d="M12 4v15M5.5 13l6.5 6.5 6.5-6.5"/></svg>', AUP = '<svg class="arr" viewBox="0 0 24 24" aria-label="up"><path d="M12 20V5M5.5 11 12 4.5l6.5 6.5"/></svg>';
const put = (el, h) => { el = typeof el === 'string' ? $(el) : el; if (el.__h !== h) { el.innerHTML = h; el.__h = h; return true; } return false; };
const nowS = () => Date.now() / 1000;
const SI = k => window.JIOSPIDOWN_KIT.SI[k];   // status glyphs (kit.js)
// a request that failed: say why, unless it was a sign-in (the sign-in box is already showing)
const failed = (f, what = "That didn't work.") => { const t = say(f); if (t) toast(`${what} ${t}`, 'bad'); };
const SW = { ok: 'OK', slow: 'Needs a look', drop: 'Problem', off: 'Off' };
const gl = k => `<span class="gl">${SI(k)}<span class="sr">${SW[k]}: </span></span>`;
const clk = ts => { const d = new Date(ts * 1000), h = d.getHours(); return `${h % 12 || 12}:${String(d.getMinutes()).padStart(2, '0')} ${h < 12 ? 'am' : 'pm'}`; };
const hourLb = ts => { const h = new Date(ts * 1000).getHours(); return `${h % 12 || 12} ${h < 12 ? 'am' : 'pm'}`; };
const dayLb = ts => new Date(ts * 1000).toLocaleDateString('en-GB', { weekday: 'short', day: 'numeric', month: 'short' });
const durH = s => { s = Math.max(0, Math.floor(s)); const d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60); return d ? `${d} d ${h} h` : h ? `${h} h ${m} min` : `${m} min`; };
const SPK = h => `<svg viewBox="0 0 100 ${h}" preserveAspectRatio="none" aria-hidden="true"><polygon/><polyline/></svg><i></i>`;
function sparkInto(box, a, lo) {
  a = (a || []).filter(num); box.style.visibility = a.length > 1 ? '' : 'hidden'; if (a.length < 2) return;
  const m = Math.max(...a, .001), mn = lo == null ? 0 : Math.min(...a, lo), W = 100, H = +box.querySelector('svg').getAttribute('viewBox').split(' ')[3];
  const y = v => H - 2 - (v - mn) / (m - mn || 1) * (H - 6), p = a.map((v, i) => `${(i / (a.length - 1) * W).toFixed(2)},${y(v).toFixed(1)}`).join(' ');
  box.querySelector('polyline').setAttribute('points', p); box.querySelector('polygon').setAttribute('points', `0,${H} ${p} ${W},${H}`);
  box.querySelector('i').style.top = (y(a.at(-1)) / H * 100) + '%';
}
const crashList = () => D.events.filter(e => e.who === 'router' && e.kind === 'crash' && nowS() - e.ts < 86400).sort((a, b) => b[0] - a[0]);
/* the cause is read out of the crash event's own text ("Kernel crash in the Wi-Fi driver (<module>), function ..."); no match, no claim */
const crashWhy = e => { const m = /crash in (?:the )?(.+?)(?:,| function\b|\.\s|\.$|$)/i.exec(e && e.text || ''); return m && m[1] ? m[1].trim() : ''; };

/* 1. router card: the answer first, then what the line is doing, then identity */
function drawHero() {
  const w = D.wan, r = D.router, L = w.latency_ms, ls = [L.cloudflare, L.google, L.isp].filter(num).sort((a, b) => a - b), med = ls.length ? ls[Math.floor(ls.length / 2)] : null;
  const st = med == null ? 'drop' : med > 60 ? 'slow' : 'ok', sp = w.spark_down_mbps;
  put('gName', esc(r.model || 'Router')); put('gSub', `up ${esc(durH(r.uptime_s || 0))}`);
  put('hNum', med == null ? '—<small>no ping reply</small>' : `${Math.round(med)}<small>ms ping</small>`);
  $('hNum').dataset.tip = 'The middle of the three ping times below, measured from the router every few seconds.';
  put('hCap', `<span>${gl(st)}<b>${st === 'drop' ? 'Internet looks down' : st === 'slow' ? 'Internet is up, but slow to answer' : 'Internet is working'}</b></span>`
    );   // crashes are told once, in Router health just below
  const lt = v => num(v) ? Math.round(v) + ' ms' : '—';
  put('hPings', [['Cloudflare', '1.1.1.1', L.cloudflare, appTile('Cloudflare', 11, 'mini')], ['Google', '8.8.8.8', L.google, appTile('Google', 11, 'mini')],
    [esc(ispShort()), `the first hop in ${D.isp ? esc(D.isp) + "'s" : 'your provider’s'} network`, L.isp, ispTile(11)]].map(([n, to, v, tile]) =>
    `<span tabindex="0" data-tip="${n}, ${to}: ${num(v) ? v.toFixed(1) + ' ms' : 'no reply'}" aria-label="${n} ${lt(v)}">${tile}${lt(v)}</span>`).join(''));
  put('hDn', mbps(w.down_bps || 0)); put('hUp', mbps(w.up_bps || 0));
  sparkInto($('hSpark'), sp);
  $('hSpark').dataset.tip = sp.length > 1 ? `Download over the last ${sp.length} samples, peak ${Math.max(...sp).toFixed(1)} Mbps` : '';
  const c = r.conntrack.count;
  const jw = D.jio && D.jio.wan, jparts = [];
  if (jw) {
    if (jw.vlan) jparts.push(`VLAN ${jw.vlan}`);
    if (jw.clat && jw.clat.up) jparts.push('464XLAT');
    else if (jw.ipv6_pd) jparts.push('IPv6 PD');
    if (jw.offload && jw.offload.wed) jparts.push('WED');
  }
  const ngSt = window.JSP_NETGUARD && window.JSP_NETGUARD._state;
  const wanCustom = ngSt && ngSt.uplinks && ngSt.uplinks.labels && ngSt.uplinks.labels.wan;
  const wanUp = num(w.uptime_s) ? durH(w.uptime_s) : (num(r.uptime_s) ? durH(r.uptime_s) : null);
  put('hKv', `<div tabindex="0" data-tip="Since midnight: ↓ ${bytes(w.today_rx_bytes || 0)} ↑ ${bytes(w.today_tx_bytes || 0)}"><span class="k">Data used today</span><span class="v tnum">${bytes((w.today_rx_bytes || 0) + (w.today_tx_bytes || 0))}</span></div>
    <div><span class="k">Online</span><span class="v tnum">${plural(D.devices.length, 'device')}${num(c) ? `, ${c >= 1e4 ? (c / 1e3).toFixed(1) + 'k' : c.toLocaleString()} connections` : ''}</span></div>
    <div><span class="k">${ispTile(11)}${esc(wanCustom || ispName())}</span><span class="v">${wanUp ? `<span class="dim small tnum">${esc(wanUp)}</span> · ` : ''}<a href="https://speed.cloudflare.com/" target="_blank" rel="noopener">Speed test ↗</a></span></div>
    ${jparts.length ? `<div><span class="k">WAN link</span><span class="v tnum">${esc(jparts.join(' · '))}</span></div>` : ''}
    ${w.ip4 ? `<div><span class="k">WAN IP</span><span class="v sen tnum">${esc(w.ip4)}${w.nat4 && w.nat4.status === 'cgnat' ? ' · CGNAT' : w.nat4 && w.nat4.status === 'double_nat' ? ' · Double NAT' : ''}</span></div>` : ''}
    ${w.ip6 ? `<div tabindex="0" data-tip="${esc(w.ip6 + (w.prefix6 ? ` (prefix ${w.prefix6})` : '') + (jw && jw.clat && jw.clat.up ? ' · IPv4 uses 464XLAT' : ''))}"><span class="k">${w.ip4 ? 'WAN IPv6' : 'WAN IP'}</span><span class="v tnum">${ipPill(w.ip6)}</span></div>` : (!w.ip4 ? '<div><span class="k">WAN IP</span><span class="v sen tnum">—</span></div>' : '')}
    <div><span class="k">Gateway IP</span><span class="v sen tnum">${esc(r.lan_ip || '—')}</span></div>`);
  put('hFoot', [r.firmware, r.soc].filter(Boolean).map(esc).join(' · '));
}

/* 2. traffic chart (canvas) */
const HR = { h1: [60, 60, 'Last hour'], d1: [144, 600, 'Last 24 hours'], w1: [168, 3600, 'Last 7 days'], m1: [120, 21600, 'Last 30 days'] };
const G = {};   // geometry of the last draw, for hover
const dashV = $('v-dash'), cv = $('cCv'), xtip = $('xtip');
const cssv = n => getComputedStyle(dashV).getPropertyValue(n).trim() || getComputedStyle(root).getPropertyValue(n).trim();
const rgba = (hex, a) => { const m = hex.replace('#', ''), n = parseInt(m.length === 3 ? m.replace(/./g, '$&$&') : m, 16); return `rgba(${n >> 16 & 255},${n >> 8 & 255},${n & 255},${a})`; };
function hser() {
  const N = HR[S.range][0], h = D.history[S.range], cut = a => a.slice(-N), s = S.series;
  if (s === 'flows') return [{ k: 'd', a: cut(h.c), col: '--cat-1', name: 'Open connections', unit: '', fill: true }];
  if (s === 'wifi') return [{ k: 'd', a: cut(h.w), col: '--cat-3', name: 'Wi-Fi to devices', unit: 'Mbps', fill: true }];
  return [{ k: 'd', a: cut(h.d), col: '--cat-1', name: 'Download', unit: 'Mbps', fill: true }, { k: 'u', a: cut(h.u), col: '--cat-2', name: 'Upload', unit: 'Mbps' }];
}
function drawChartHead() {
  if ((S.series === 'flows' && !D.has('flows')) || (S.series === 'wifi' && !D.has('wifi'))) S.series = 'wan';
  document.querySelectorAll('#cTab .chip').forEach(b => b.hidden = (b.dataset.s === 'flows' && !D.has('flows')) || (b.dataset.s === 'wifi' && !D.has('wifi')));
  const [N, step, name] = HR[S.range], tt = D.history.totals[S.range], ser = hser(), a = ser[0].a, r = D.router, w = D.wan, ct = r.conntrack;
  $('cRange').children[1].textContent = name;
  setOn('#cTab .chip', b => b.dataset.s === S.series);
  // a young install has less than the full range: say how much the total really covers
  const low = !tt || tt.span_s >= N * step * .95 ? name.toLowerCase() : tt.span_s < 7200 ? `last ${Math.max(1, Math.round(tt.span_s / 60))} min` : tt.span_s < 172800 ? `last ${Math.round(tt.span_s / 3600)} h` : `last ${(tt.span_s / 86400).toFixed(1)} days`;
  const dt = '<span class="dt"> · </span>', when = t => S.range === 'h1' || S.range === 'd1' ? clk(t) : dayLb(t);
  let pk = ''; if (a.length) { const m = Math.max(...a), t = nowS() - (a.length - 1 - a.indexOf(m)) * step; pk = `${dt}peak ${m.toLocaleString()}${S.series === 'flows' ? '' : ' Mbps'} at ${when(t)}`; }
  if (S.series === 'flows') { put('cBig', num(ct.count) ? ct.count.toLocaleString() : '—'); put('cSub', `connections open now${ct.max > 0 ? ` of ${ct.max.toLocaleString()} allowed` : ''}${pk}`); }
  else if (S.series === 'wifi') { put('cBig', tt && num(tt.wifi_bytes) ? bytes(tt.wifi_bytes) : '—'); put('cSub', `sent to Wi-Fi devices in the ${low}${pk}`); }
  else if (tt) { put('cBig', bytes(tt.rx_bytes + tt.tx_bytes)); put('cSub', `in the ${low}${dt}${ADN}${bytes(tt.rx_bytes)} ${AUP}${bytes(tt.tx_bytes)}${pk}`); }
  else { put('cBig', bytes((w.today_rx_bytes || 0) + (w.today_tx_bytes || 0))); put('cSub', `today${pk}`); }
  const lg = ser.map(s => [s.k, s.name, s.col, '']); if (S.series !== 'flows' && D.has('flows')) lg.push(['c', 'Connections', '--cat-o', 'bar']);
  put('cLeg', lg.map(([k, n, c, cls]) => `<button class="lgt" data-k="${k}" aria-pressed="${S.show[k]}" style="--c:var(${c})"><i class="${cls}"></i>${n}</button>`).join(''));
}
function drawChart() {
  const box = $('cPlot'), W = box.clientWidth, H = box.clientHeight; if (!W || !D) return;
  const dpr = Math.min(3, window.devicePixelRatio || 1); if (cv.width !== Math.round(W * dpr) || cv.height !== Math.round(H * dpr)) { cv.width = Math.round(W * dpr); cv.height = Math.round(H * dpr); }
  const c = cv.getContext('2d'); c.setTransform(dpr, 0, 0, dpr, 0, 0); c.clearRect(0, 0, W, H);
  const [N, step, name] = HR[S.range], h = D.history[S.range], conn = S.series === 'flows', all = hser(), ser = all.filter(s => S.show[s.k]), cc = h.c.slice(-N), now = nowS();
  const strip = !conn && S.show.c && cc.length > 1 && D.has('flows'), L = 0, R = 40, T = 28, B = 22, SH = strip ? 44 : 0, y0 = H - B - SH - (strip ? 14 : 0), x1 = W - R;
  const t3 = cssv('--t3'), t1 = cssv('--t1'), hair = cssv('--hair'), tile = cssv('--tile'), font = cssv('--font') || 'Inter, sans-serif';
  const max = Math.max(10, ...ser.flatMap(s => s.a)) * 1.12, pow = 10 ** Math.floor(Math.log10(max / 4));
  const stp = [1, 2, 5, 10].map(m => m * pow).find(s => max / s <= 4), top = Math.ceil(max / stp) * stp;
  const x = i => L + 4 + (i / (N - 1)) * (x1 - L - 8), y = v => T + (y0 - T) * (1 - v / top);
  Object.assign(G, { N, step, x, y, x1, y0, ser, strip, cc, lo: N - Math.max(1, ...all.map(s => s.a.length), strip ? cc.length : 0) });
  c.font = `11px ${font}`; c.textBaseline = 'middle';
  // one axis: hairline grid, labels in the right gutter
  for (let v = 0; v <= top + stp / 2; v += stp) { const yy = Math.round(y(v)) + .5; c.strokeStyle = hair; c.lineWidth = 1; c.beginPath(); c.moveTo(L, yy); c.lineTo(x1, yy); c.stroke();
    c.fillStyle = t3; c.textAlign = 'left'; c.fillText(v >= 1e4 ? v / 1e3 + 'k' : String(+v.toFixed(1)), x1 + 8, yy); }
  c.textAlign = 'right'; c.fillStyle = t3; c.fillText(conn ? 'Open' : 'Mbps', W, 8);
  const xl = S.range === 'h1' ? ['60 min ago', '45', '30', '15', 'Now'] : S.range === 'd1' ? [0, 1, 2, 3].map(i => hourLb(now - (4 - i) * 21600)).concat('Now')
    : S.range === 'w1' ? ['7 days ago', '5 d', '3.5 d', '2 d', 'Now'] : ['30 days ago', '22 d', '15 d', '7 d', 'Now'];
  xl.forEach((t, i) => { c.textAlign = i === 0 ? 'left' : i === 4 ? 'right' : 'center'; c.fillStyle = i === 4 ? t1 : t3; c.fillText(t, i === 0 ? L : i === 4 ? x1 : x(i / 4 * (N - 1)), H - 8); });
  // connections: its own small panel under the chart, sharing the time axis (no second y-axis on the main plot)
  if (strip) { const cm = Math.max(...cc, 1), sy = H - B, bw = Math.max(1.5, Math.min(4, (x1 - L) / N * .5)), o = N - cc.length;
    c.fillStyle = cssv('--cat-o'); cc.forEach((v, i) => { if (!v) return; const hh = Math.max(2, (SH - 16) * v / cm); c.beginPath(); if (c.roundRect) c.roundRect(x(i + o) - bw / 2, sy - hh, bw, hh, bw / 2); else c.rect(x(i + o) - bw / 2, sy - hh, bw, hh); c.fill(); });
    c.fillStyle = t3; c.textAlign = 'left'; c.fillText('Open connections', L, sy - SH + 6); c.fillText(cm >= 1e3 ? (cm / 1e3).toFixed(1) + 'k' : cm, x1 + 8, sy - (SH - 16)); }
  // crash markers: a dashed line down the plot, glyph on top (the glyph is a real button over the canvas)
  const marks = D.events.filter(e => e.who === 'router' && e.kind === 'crash' && now - e.ts < (N - 1) * step).map(e => [e, Math.round(x((N - 1) * (1 - (now - e.ts) / ((N - 1) * step)))) + .5]);
  marks.forEach(([, xx]) => { c.strokeStyle = rgba(cssv('--drop'), .7); c.setLineDash([3, 3]); c.beginPath(); c.moveTo(xx, 22); c.lineTo(xx, y0); c.stroke(); c.setLineDash([]); });
  const mk = marks.map(([e]) => e.ts).join(), mtip = e => { const why = crashWhy(e); return `<b>Router crashed</b> at ${clk(e.ts)}, ${esc(ago(e.ts))}.${why ? ` ${esc(why.replace(/^./, s => s.toUpperCase()))}.` : ''} Details in Logs.`; };
  if (box.__m !== mk) { box.__m = mk; box.querySelectorAll('.mark').forEach(n => n.remove());
    box.insertAdjacentHTML('beforeend', marks.map(([e]) => `<button class="mark" data-go="logs" data-lf="crash" data-at="${e.ts}" aria-label="Router crashed at ${clk(e.ts)}">${SI('drop')}</button>`).join('')); }
  box.querySelectorAll('.mark').forEach((b, i) => { b.style.left = marks[i][1] + 'px'; b.dataset.tip = mtip(marks[i][0]); });
  // the series: thin lines, a soft fill under the main one
  ser.forEach(s => { const a = s.a, o = N - a.length, col = cssv(s.col); if (a.length < 2) return;
    c.beginPath(); a.forEach((v, i) => i ? c.lineTo(x(i + o), y(v)) : c.moveTo(x(i + o), y(v)));
    if (s.fill) { const p = new Path2D(); a.forEach((v, i) => i ? p.lineTo(x(i + o), y(v)) : p.moveTo(x(i + o), y(v))); p.lineTo(x(N - 1), y0); p.lineTo(x(o), y0); p.closePath();
      const g = c.createLinearGradient(0, T, 0, y0); g.addColorStop(0, rgba(col, .26)); g.addColorStop(1, rgba(col, .02)); c.fillStyle = g; c.fill(p); }
    c.strokeStyle = col; c.lineWidth = 1.5; c.lineJoin = 'round'; c.lineCap = 'round'; c.stroke(); });
  if (all[0].a.length < 2) { c.font = `13px ${font}`; c.textAlign = 'center'; c.fillStyle = t3;
    c.fillText(`No history yet. First point in ${S.range === 'h1' ? 'a minute' : S.range === 'd1' ? '10 minutes' : S.range === 'w1' ? 'an hour' : '6 hours'}.`, (L + x1) / 2, (T + y0) / 2, x1 - L - 16); c.font = `11px ${font}`; }
  // direct label on the peak of the main series
  const m = ser.find(s => s.k === 'd');
  if (m && m.a.length > 1 && S.hi == null) { const mx = Math.max(...m.a), px = x(m.a.indexOf(mx) + N - m.a.length), py = y(mx), tx = conn ? mx.toLocaleString() : mx + ' Mbps';
    c.fillStyle = cssv(m.col); c.strokeStyle = tile; c.lineWidth = 2; c.beginPath(); c.arc(px, py, 3.5, 0, 7); c.fill(); c.stroke();
    c.font = `500 11px ${font}`; const tw = c.measureText(tx).width, lx = Math.min(x1 - tw / 2 - 2, Math.max(L + tw / 2 + 2, px)); c.textAlign = 'center'; c.lineWidth = 4; c.strokeStyle = tile; c.strokeText(tx, lx, py - 12); c.fillStyle = t1; c.fillText(tx, lx, py - 12); }
  // hover / keyboard cursor
  if (S.hi != null) { const xx = Math.round(x(S.hi)) + .5; c.strokeStyle = cssv('--hair-2'); c.lineWidth = 1; c.beginPath(); c.moveTo(xx, T - 6); c.lineTo(xx, strip ? H - B : y0); c.stroke();
    ser.forEach(s => { const v = s.a[S.hi - (N - s.a.length)]; if (v == null) return; c.fillStyle = cssv(s.col); c.strokeStyle = tile; c.lineWidth = 2; c.beginPath(); c.arc(x(S.hi), y(v), 4, 0, 7); c.fill(); c.stroke(); }); }
  const tt = D.history.totals[S.range], low = name.toLowerCase();
  cv.setAttribute('aria-label', (conn ? `Open connections, ${low}.` : `${S.series === 'wifi' ? 'Wi-Fi' : 'Internet'} traffic, ${low}${tt ? `: ${bytes(tt.rx_bytes)} down, ${bytes(tt.tx_bytes)} up` : ''}.`) + ' Use the left and right arrow keys to read values.');
}
function chartTip() {
  if (S.hi == null) return xtip.classList.remove('on');
  const { N, step, x, y, ser, cc } = G, t = nowS() - (N - 1 - S.hi) * step, r = cv.getBoundingClientRect(), at = a => a[S.hi - (N - a.length)];
  const when = S.range === 'm1' || S.range === 'w1' ? dayLb(t) + ', ' + hourLb(t) : clk(t);
  xtip.innerHTML = `<b>${when}</b>` + ser.filter(s => at(s.a) != null).map(s => `<br>${s.name} ${at(s.a).toLocaleString()}${s.unit ? ' ' + s.unit : ''}`).join('') + (G.strip && at(cc) != null ? `<br>${at(cc).toLocaleString()} connections` : '');
  xtip.classList.add('on'); const w = xtip.offsetWidth, vw = root.clientWidth, top = Math.min(...ser.map(s => y(at(s.a) ?? 0)), G.y0);
  xtip.style.left = Math.max(8, Math.min(vw - w - 8, r.left + x(S.hi) - w / 2)) + 'px'; xtip.style.top = Math.max(8, r.top + top - xtip.offsetHeight - 12) + 'px';
}
const hover = i => { if (i === S.hi || !G.N) return; S.hi = i; drawChart(); chartTip(); };
const hclamp = i => Math.max(G.lo, Math.min(G.N - 1, i));
cv.addEventListener('pointermove', e => { if (!G.N) return; const r = cv.getBoundingClientRect(), f = (e.clientX - r.left - 4) / (G.x1 - 8); hover(f < -.01 || f > 1.02 ? null : hclamp(Math.round(f * (G.N - 1)))); });
cv.addEventListener('pointerleave', () => hover(null));
cv.addEventListener('blur', () => hover(null));
cv.addEventListener('keydown', e => { const d = { ArrowLeft: -1, ArrowRight: 1, Home: -1e9, End: 1e9 }[e.key]; if (e.key === 'Escape') return hover(null); if (!d || !G.N) return; e.preventDefault(); hover(hclamp((S.hi ?? G.N - 1) + (S.hi == null && d === -1 ? 0 : d))); });

/* 3. radios, top devices, top apps */
const tilesN = el => Math.max(3, Math.min(10, Math.floor((el.clientWidth + 4) / 74)));
/* the same rule as usingNow(): name an app only when the device pulls 1 Mbps or more and has one of the
   HEAVY apps open (or seen in the last 5 minutes). Anything less makes no claim. */
const likelyApp = d => { if (!(d.down_bps >= 1e6)) return null; const apps = (d.using && d.using.apps) || [];
  return HEAVY.find(([n]) => apps.some(a => a[0] === n && (a[1] > 0 || (!a[3] && nowS() - a[2] < 300)))) || null; };
const IDLE_BPS = 8e4;   // 10 KB/s
function drawWho() {
  const devs = D.devices;
  const wired = devs.filter(d => d.link === 'wired').length;
  put('tRn', D.radios.length ? plural(D.radios.length, 'radio') : '');
  put('tRad', D.radios.map(x => { const b = x.band, n = devs.filter(d => d.band === b).length, opts = widths(b);
    return `<button data-go="radios" aria-label="${b} GHz, ${esc(x.ssid)}, channel ${esc(x.channel)}, ${esc(x.width_mhz)} MHz wide, ${plural(n, 'device')}"><span class="sq">${svgI('radio', 18)}</span>
      <span class="l1"><b>${b} GHz</b><span>${plural(n, 'device')}</span></span>
      <span class="l2"><span><span class="sen">${esc(x.ssid)}</span> · channel ${esc(x.channel)}</span></span>
      <span class="l2" style="justify-content:flex-start"><span class="wsel" role="img" aria-label="Channel width ${esc(x.width_mhz)} MHz" data-tip="Channel width in use: ${esc(x.width_mhz)} MHz">${opts.map(v => `<span class="${v === x.width_mhz ? 'on' : ''}">${v}</span>`).join('')}<span style="padding-left:2px">MHz</span></span></span></button>`; }).join('')
    + (wired ? `<button data-go="clients" aria-label="Wired, ${plural(wired, 'device')}"><span class="sq">${svgI('eth', 18)}</span><span class="l1"><b>Wired</b><span>${plural(wired, 'device')}</span></span><span class="l2"><span>connected by cable</span></span></button>` : '')
    || `<span class="note">${D.has('wifi') ? 'No radios reported.' : esc(D.why('wifi'))}</span>`);
  const nd = tilesN($('tDev')), top = [...devs].sort((a, b) => (b.down_bps || 0) - (a.down_bps || 0) || b._t - a._t || a.mac.localeCompare(b.mac)).slice(0, nd * 2);
  $('tDev').style.setProperty('--n', nd);
  put('tDn', devs.length ? 'download speed now' : '');
  put('tDev', top.map(d => { const nr = d.down_bps == null, idle = !nr && d.down_bps < IDLE_BPS, lk = likelyApp(d), lb = esc(d._c.label);
    return `<button class="tile${idle || nr ? ' idle' : ''}" data-dev="${esc(d.mac)}" data-tip="${esc(`<b>${lb}</b>${d.me ? ' (this device)' : ''}<br>${nr ? 'No speed reading for this device' : `↓ ${mbps(d.down_bps)} ↑ ${mbpsOr(d.up_bps)} Mbps`}${lk ? `<br>${lk[1]} ${esc(lk[0])}, probably` : ''}<br>${esc(linkTxt(d))}`)}"><span class="sq dv">${devIcon(d, 22)}${d.me ? '<i class="you">You</i>' : ''}${lk ? appTile(lk[0], 12, 'badge') : ''}</span><span class="v">${nr ? '—' : idle ? 'idle' : mbps(d.down_bps) + ' Mbps'}</span><span class="nm">${lb}</span></button>`; }).join('') || '<span class="note" style="grid-column:1 / -1">No devices online.</span>');
  // apps: how many devices have a live connection to each; the decayed lookup count only breaks ties
  const q = D.dns, look = Object.fromEntries(q.apps), agg = {};
  devs.forEach(d => ((d.using && d.using.apps) || []).forEach(([n, c]) => { if (c > 0) (agg[n] = agg[n] || []).push(d._c.label); }));
  const na = tilesN($('tApp')), apps = Object.entries(agg).sort((a, b) => b[1].length - a[1].length || (look[b[0]] || 0) - (look[a[0]] || 0) || a[0].localeCompare(b[0])).slice(0, na * 2);
  $('tApp').style.setProperty('--n', na);
  put('tAn', apps.length ? 'devices connected to each' : '');
  put('tApp', apps.map(([n, ds]) => `<button class="tile" data-app="${esc(n)}" data-tip="${esc(`<b>${esc(n)}:</b> ${ds.map(esc).join(', ')}`)}">${appTile(n, 24, 'sq')}<span class="v">${plural(ds.length, 'device')}</span><span class="nm">${esc(n)}</span></button>`).join('')
    || `<span class="note" style="grid-column:1 / -1">${!D.has('dns') ? esc(D.why('dns')) : !D.has('flows') ? esc(D.why('flows')) : q.logging ? 'No device has a named app open right now.' : 'App names come from DNS logging, which is switched off.'}</span>`);
}

/* 4. Wi-Fi: retries per device, four health checks, every device along the signal axis */
function drawWifi() {
  if (offCard('cardW', 'Wi-Fi', D.has('wifi') ? '' : D.why('wifi'))) return;
  const devs = wifiDevs(), q = D.dns.today, n = devs.length, pct = (a, b) => b ? a / b * 100 : 100, asked = q.forwarded + q.cached;
  const good = devs.filter(d => d.sig > -70).length, fast = devs.filter(d => (d.tx_bps || 0) >= 1e8).length, ipok = devs.filter(d => d.ip).length, weak = devs.filter(d => d.sig != null && d.sig <= -70).length;
  const dnsok = D.has('dns') && asked ? pct(asked - q.failed, asked) : 100;
  const all = Math.round((pct(good, n) + pct(fast, n) + pct(ipok, n) + dnsok) / 4), g = v => v >= 90 ? 'ok' : v >= 50 ? 'slow' : 'drop';   // amber for partial, red only when under half
  put('wBig', `${all}%<span class="sr"> Wi-Fi health</span>`);
  put('wSub', `<span class="itx">${weak ? `${gl('slow')}<span>${weak} ${weak > 1 ? 'devices are' : 'device is'} far from the router (−70 dBm or weaker).</span>` : `${gl('ok')}<span>Every device has a good signal.</span>`}</span>`);   // .itx: wrapped lines start under the text, not under the icon
  $('wBig').dataset.tip = 'Wi-Fi health: the average of the four checks below.'; $('wBig').tabIndex = 0;
  put('wChk', [['Good signal', pct(good, n), `${good} of ${n}`, 'Stronger than −70 dBm'], ['Fast link', pct(fast, n), `${fast} of ${n}`, 'Linked at 100 Mbps or more'], ['Has IP', pct(ipok, n), `${ipok} of ${n}`, 'Got an address from the router'], ['DNS answered', dnsok, !D.has('dns') ? '—' : (dnsok >= 99.95 ? '100' : dnsok.toFixed(1)) + '%', D.has('dns') ? `${q.failed} of ${asked.toLocaleString()} lookups went unanswered` : esc(D.why('dns')).replace(/\.$/, '')]]
    .map(([k, v, t, tip]) => `<div tabindex="0" data-tip="${k}: ${Math.round(v)}%. ${tip}."><div class="k"><span>${k}</span></div><div class="bar"><b style="width:${v}%;background:var(--${g(v)})"></b></div><div class="v">${SI(g(v))}<span class="sr">${SW[g(v)]}: </span>${t}</div></div>`).join(''));
  // signal: one marker per device on a dBm axis; markers that would collide stack upwards
  const tr = $('wSwarm'), TW = tr.clientWidth; if (!TW) return;
  const dia = innerWidth <= 760 ? 24 : 28, PAD = dia / 2 + 2, GAP = dia + 4, f = s => Math.min(1, Math.max(0, (s + 90) / 60)), px = s => PAD + f(s) * (TW - 2 * PAD), end = [];
  const pts = devs.filter(d => d.sig).sort((a, b) => a.sig - b.sig || a.mac.localeCompare(b.mac)).map(d => { const x = px(d.sig); let l = 0; while (end[l] != null && x - end[l] < GAP) l++; end[l] = x; return { d, x, l }; });
  const lanes = Math.max(1, end.length), hgt = lanes * GAP + 40;
  const ph = `${TW}|` + pts.map(({ d, x, l }) => { const far = d.sig <= -70, lb = esc(d._c.label);
    return `<button class="pt${d.band === '2.4' ? ' b24' : ''}${far ? ' weak' : ''}${d.me ? ' me' : ''}" style="left:${x.toFixed(1)}px;bottom:${8 + l * GAP}px" data-dev="${esc(d.mac)}" data-tip="${esc(`<b>${lb}</b>${d.me ? ' (you)' : ''}<br>${d.sig} dBm, ${d.band} GHz${far ? '<br>Far from the router' : ''}`)}" aria-label="${lb}, ${d.sig} dBm, ${d.band} GHz${far ? ', far from the router' : ''}">${devIcon(d, 14)}</button>`; }).join('');
  if (tr.__h !== ph) { tr.__h = ph; tr.querySelectorAll('.pt').forEach(x => x.remove()); tr.insertAdjacentHTML('beforeend', ph.slice(ph.indexOf('|') + 1));
    tr.style.minHeight = hgt + 'px'; tr.querySelector('.far').style.width = px(-70) + 'px';
    $('wTicks').innerHTML = [-90, -80, -70, -60, -50, -40, -30].map(s => `<span class="${s === -70 ? 'cur' : ''}" style="left:${px(s)}px">${s === -90 ? 'Weaker' : s === -30 ? 'Stronger' : String(s).replace('-', '−')}</span>`).join(''); }
}
function drawRetry() {
  // one row per band on a shared scale; one dot per device, so one device still reads as a position on the scale
  if (!D.has('wifi')) return;
  if (!D.has('wifi_retries')) { put('wRet', ''); return put('wRetN', esc(D.why('wifi_retries'))); }
  const TH = [0, 5, 10, 15, 20, 25, 35], LB = ['0%', '5%', '10%', '15%', '20%', '25%', '35%+'], devs = wifiDevs();
  put('wRet', '<span></span>' + LB.map(l => `<span class="h">${l}</span>`).join('') + D.radios.map(x => { const b = x.band, ds = devs.filter(d => d.band === b);
    return `<span class="bn">${b} GHz</span>` + TH.map((t, i) => { const a = ds.filter(d => (d.retry || 0) >= t && (i === 6 || (d.retry || 0) < TH[i + 1])), cls = i >= 5 ? ' d' : i >= 2 ? ' s' : '', show = a.slice(0, a.length > 8 ? 7 : 8);
      return `<span class="c${a.length ? ' on' : ''}${cls}" role="img" aria-label="${b} GHz, ${LB[i]} retries: ${plural(a.length, 'device')}">${show.map(d => `<i tabindex="0" data-tip="${esc(`<b>${esc(d._c.label)}</b><br>${(d.retry || 0).toFixed(1)}% of packets resent, ${b} GHz`)}"></i>`).join('')}${a.length > show.length ? `<span style="font-size:8px">+${a.length - show.length}</span>` : ''}</span>`; }).join(''); }).join(''));
  const bad = devs.filter(d => (d.retry || 0) >= 10).sort((a, b) => b.retry - a.retry), low = devs.filter(d => (d.retry || 0) < 5).length;
  put('wRetN', !devs.length ? 'Nothing is connected over Wi-Fi.' : bad.length ? `${esc(bad[0]._c.label)} resends ${Math.round(bad[0].retry)}% of its packets on ${bad[0].band} GHz${bad.length > 1 ? `, and ${plural(bad.length - 1, 'other')} 10% or more` : ''}. ${low} of ${devs.length} stay under 5%.` : `${low} of ${devs.length} devices resend under 5% of packets.`);
}

/* 5. router health, ad blocker */
const ssh = () => D.ssh_guard;   // vendor extra (caps.vendor has 'ssh_guard'), absent on stock OpenWrt
function drawHealth() {
  const r = D.router, rows = healthRows(r), crashes = crashList(), why = crashWhy(crashes[0]), used = num(r.mem_total_bytes) && num(r.mem_avail_bytes) ? r.mem_total_bytes - r.mem_avail_bytes : null, mp = rows.mem.p, g = ssh();
  put('rWarn', (crashes.length ? `<div class="inset xr act">${SI('drop')}<div><b><span class="sr">Problem: </span>${crashes.length} ${crashes.length === 1 ? 'crash' : 'crashes'} in the last 24 h</b><small>Last at ${clk(crashes[0].ts)}. ${why ? `Cause: ${esc(why)}.` : 'The cause was not recorded.'}</small></div><button class="btn2 ghost" data-go="logs" data-lf="crash">Logs</button></div>` : '')
    + (g && g.ok === false ? `<div class="inset xr">${SI('drop')}<div><b><span class="sr">Problem: </span>SSH is down</b><small>${esc(sshTxt(g))}</small></div></div>` : ''));
  $('rWarn').hidden = !$('rWarn').__h;
  put('rDuo', `<div class="xstat"><div class="k"><span>CPU</span></div><div class="bn2"><span class="xbig">${num(r.cpu_pct) ? Math.round(r.cpu_pct) + '%' : '—'}</span>${num(r.load1) ? `<span class="note" tabindex="0" data-tip="Load average. Above the number of cores means work is queueing.">load ${r.load1.toFixed(2)}</span>` : ''}</div><div class="spk sm q t" id="rCpu" tabindex="0" data-tip="CPU, last ${r.cpu_hist.length} samples">${SPK(28)}</div></div>
    <div class="xstat"><div class="k"><span>Memory</span></div><div class="bn2"><span class="xbig">${mp == null ? '—' : Math.round(mp) + '%'}</span>${used == null ? '' : `<span class="note">${mb(used).replace(/ MB$/, / MB$/.test(mb(r.mem_total_bytes)) ? '' : ' MB')} of ${mb(r.mem_total_bytes)}</span>`}</div><div class="spk sm q t" id="rMem" tabindex="0" data-tip="Memory, last ${r.mem_hist.length} samples">${SPK(28)}</div></div>`);
  sparkInto($('rCpu'), r.cpu_hist); sparkInto($('rMem'), r.mem_hist, 50);
  put('rBars', [rows.conn, ...rows.store].map(({ k, v, p }) => `<div><span>${k}</span><span class="v">${esc(v)}</span><span class="bar" role="img" aria-label="${k} ${p == null ? 'unknown' : Math.round(p) + '% used'}"><b style="width:${p == null ? 0 : Math.max(1, p)}%${p == null ? ';min-width:0' : ''}" class="${p >= 90 ? 'r' : p >= 75 ? 'y' : ''}"></b></span></div>`).join(''));
}
function drawAd() {
  const a = adState(), q = D.dns.today;
  if (offCard('cardA', 'Ad blocker', a ? '' : D.why('adblock'))) return;
  $('adOn').checked = a.on; $('adOn').disabled = !a.managed;
  let list = '', sub;
  $('adBig').classList.toggle('xstate', !a.on || !!(a.busy && !a.count));
  if (!a.on) { put('adBig', 'Off'); sub = 'Blocks ads, trackers and malware sites for every device on your network.'; }
  else if (a.busy && !a.count) { put('adBig', 'On'); sub = 'Downloading the block list. This takes a few seconds.'; }
  else { const pct = q.queries ? a.blocked_today / q.queries * 100 : 0;
    put('adBig', (a.blocked_today || 0).toLocaleString()); sub = `ads and trackers blocked today${a.blocked_today && q.queries ? `, ${pct < 10 ? pct.toFixed(1) : Math.round(pct)}% of all lookups` : ''}`;
    list = a.top.slice(0, 3).map(([d, c]) => `<div><span class="dm" data-tip="${esc(esc(d))}">${esc(d)}</span><span class="v">${c.toLocaleString()}</span>${a.managed ? `<button class="btn2 ghost" data-allow="${esc(d)}" aria-label="Allow ${esc(d)}">Allow</button>` : ''}</div>`).join('') || '<div><span class="note">Nothing blocked yet today.</span></div>'; }
  put('adSub', sub + (a.managed ? '' : `<br>${esc(AD_RO)}`) + (a.msg ? `<span class="itx">${gl('drop')}<span>${esc(a.msg)}</span></span>` : '')); put('adList', list); $('adList').hidden = !list;
  const tip = a.on && a.count ? `Block list: ${adDomains(a)}${a.busy ? ', updating' : ''}.` : ''; $('adBig').dataset.tip = tip; if (tip) $('adBig').tabIndex = 0; else $('adBig').removeAttribute('tabindex');
  put('adDuo', `<div class="xstat"><div class="k">Lookups today</div><div class="xbig">${D.has('dns') ? q.queries.toLocaleString() : '—'}</div></div><div class="xstat"><div class="k">Answered from cache</div><div class="xbig">${D.has('dns') && q.cached + q.forwarded ? Math.round(q.cached / (q.cached + q.forwarded) * 100) + '%' : '—'}</div></div>`);
}
let dashPrefetched = false;
function drawDashVpn() {
  const el = $('dashVpnStrip');
  if (!el) return;
  if (!dashPrefetched) {
    dashPrefetched = true;
    if (window.JSP_VPN && window.JSP_VPN.load && !window.JSP_VPN._state.data) window.JSP_VPN.load(false).then(() => { if (S.view === 'dash') drawDashVpn(); }).catch(() => {});
    if (window.JSP_NETGUARD && window.JSP_NETGUARD.load && !window.JSP_NETGUARD._state.shield) window.JSP_NETGUARD.load(false).then(() => { if (S.view === 'dash') { drawHero(); drawBanner(); } }).catch(() => {});
  }
  const items = window.JSP_VPN && window.JSP_VPN.dashSummary ? window.JSP_VPN.dashSummary() : [];
  if (!items.length) { el.hidden = true; return; }
  el.hidden = false;
  put(el, `<span class="dvpn-l">VPN</span>` + items.map(x => `<button type="button" class="dvpn-chip ${x.state}" data-go="vpn" title="${esc(x.name)} · ${x.pinned} pinned"><i></i>${esc(x.name.replace(/\s*\([^)]*\)/, ''))}${x.pinned ? ` <small>${x.pinned}</small>` : ''}</button>`).join(''));
}
function drawDash() { drawHero(); drawDashVpn(); drawChartHead(); drawChart(); drawWho(); drawWifi(); drawRetry(); drawHealth(); drawAd(); }

/* ---------- clients ---------- */
function visible() {
  const q = S.q.toLowerCase();
  return [...D.devices, ...D.offline].filter(d => (d.offline ? S.status.off : S.status.on && S.bands[connOf(d)] !== false) && S.types[d._c.kind] !== false &&
    (!q || [d._c.label, d.ip, d.mac, d._c.kind, d.host, d.port, ...d.apps.map(x => x[0]), ...(d.domains || []).map(x => x[0])].join(' ').toLowerCase().includes(q)))
    .sort((a, b) => (a.offline - b.offline) || (pos(a) - pos(b)) || byTraffic(a, b));
}
const pos = d => { const i = ord.indexOf(d.mac); return i < 0 ? 1e9 : i; };
function drawFilters() {
  const devs = D.devices;
  $('fOn').textContent = devs.length; $('fOff').textContent = D.offline.length;
  // connection: the Wi-Fi bands this router has, then wired and unknown when any device is
  const cn = {}; devs.forEach(d => { const k = connOf(d); cn[k] = (cn[k] || 0) + 1; });
  const ck = ['5', '2.4', '6', 'wired', 'unknown'].filter(k => cn[k] || D.radios.some(x => x.band === k) || (k === 'wired' && D.has('wired_hosts') && D.cap('wired_hosts').ok));
  const ch = ck.map(k => `<label><input type="checkbox" data-band="${k}" ${S.bands[k] !== false ? 'checked' : ''}>${CONN[k]} <span>${cn[k] || 0}</span></label>`).join('');
  if (drawFilters.c !== ch) $('fConn').innerHTML = drawFilters.c = ch;
  const kinds = {}; [...devs, ...(S.status.off ? D.offline : [])].forEach(d => kinds[d._c.kind] = (kinds[d._c.kind] || 0) + 1);
  const html = Object.entries(kinds).sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0])).map(([k, n]) => `<label><input type="checkbox" data-type="${esc(k)}" ${S.types[k] !== false ? 'checked' : ''}>${esc(k)} <span>${n}</span></label>`).join('');
  if (drawFilters.h !== html) $('fType').innerHTML = drawFilters.h = html;
  $('fType').parentNode.hidden = !html;   // no devices yet: no empty Device type heading
  document.querySelectorAll('#fpane input[data-status]').forEach(i => i.checked = S.status[i.dataset.status]);
  document.querySelectorAll('#fpane input[data-band]').forEach(i => i.checked = S.bands[i.dataset.band] !== false);
  const n = (!S.status.on) + S.status.off + Object.values(S.bands).filter(v => v === false).length + Object.values(S.types).filter(v => v === false).length;
  $('fToggle').textContent = n ? `Filters (${n})` : 'Filters'; $('fToggle').setAttribute('aria-expanded', S.fopen); $('fReset').hidden = !n;
  $('v-clients').classList.toggle('fopen', S.fopen); $('v-clients').classList.toggle('showd', S.md);
}
function drawList() {
  const held = overList || Date.now() - usedAt < 4000 || $('clist').contains(document.activeElement);
  if (!held || !ord.length) ord = [...D.devices].sort(byTraffic).map(d => d.mac);
  const v = visible();
  $('clist').innerHTML = v.map(d => `<li data-dev="${esc(d.mac)}" tabindex="0" class="${d.mac === S.sel ? 'sel' : ''} ${d.offline ? 'offl' : ''} ${d.me ? 'me' : ''}" role="option" aria-selected="${d.mac === S.sel}">
    <span class="st ${d.offline ? 'off' : d.blocked ? 'blk' : ''}"></span><span class="ic">${devIcon(d, 16)}</span><b>${esc(d._c.label)}</b>${d.me ? '<span class="you">You</span>' : ''}<em>${d.blocked ? 'Blocked' : d.offline ? (d.last_seen ? ago(d.last_seen) : 'Offline') : d.down_bps == null ? (d.link === 'wired' ? 'Wired' : '—') : mbps(d._s ?? d._t) + ' Mbps'}</em><svg class="chev" viewBox="0 0 24 24" aria-hidden="true"><path d="m9 6 6 6-6 6"/></svg></li>`).join('')
    || `<li class="empty-li">${S.q ? `Nothing matches “${esc(S.q)}”.` : D.devices.length + D.offline.length ? 'No devices match these filters.' : 'No devices yet.'}</li>`;
  $('v-clients').classList.toggle('nodev', !(D.devices.length + D.offline.length));
  $('clistCount').textContent = `${v.length} shown`;
}
/* ---------- using now (open connections + lookups in the last 10 min) ---------- */
const HEAVY = [['Speedtest', 'Running a speed test on'], ['Netflix', 'Streaming'], ['YouTube Music', 'Listening on'], ['YouTube', 'Watching'], ['Prime Video', 'Streaming'], ['JioHotstar', 'Streaming'], ['JioTV', 'Streaming'], ['Plex', 'Streaming'], ['Jellyfin', 'Streaming'],
  ['Disney+', 'Streaming'], ['SonyLIV', 'Streaming'], ['ZEE5', 'Streaming'], ['Apple TV', 'Streaming'], ['Twitch', 'Watching'], ['Crunchyroll', 'Streaming'], ['Vimeo', 'Watching'],
  ['Steam', 'Downloading from'], ['Epic Games', 'Downloading from'], ['Xbox', 'Downloading from'], ['PlayStation', 'Gaming on'], ['Battle.net', 'Downloading from'],
  ['EA', 'Downloading from'], ['Ubisoft', 'Downloading from'], ['GeForce NOW', 'Cloud gaming on'], ['App Store', 'Downloading from'],
  ['Riot Games', 'Playing'], ['BGMI', 'Playing'], ['Call of Duty', 'Playing'], ['Roblox', 'Playing'], ['Minecraft', 'Playing'], ['Free Fire', 'Playing'], ['Supercell', 'Playing'],
  ['Spotify', 'Listening on'], ['Apple Music', 'Listening on'], ['JioSaavn', 'Listening on'], ['SoundCloud', 'Listening on'],
  ['Zoom', 'On a call in'], ['Google Meet', 'On a call in'], ['Teams', 'On a call in'], ['Discord', 'On'], ['Instagram', 'Scrolling'], ['TikTok', 'Scrolling'],
  ['iCloud', 'Syncing with'], ['OneDrive', 'Syncing with'], ['Google Drive', 'Syncing with'], ['Dropbox', 'Syncing with']];
const PLUMBING = /(^|\.)(akadns|akamaiedge|akamai|akamaized|edgekey|edgesuite|cloudfront|amazonaws|cloudflare|fastly|azureedge|trafficmanager|googleusercontent|1e100|gvt1|gvt2)\.(net|com)$/;
function usingNow(d) {
  if (d.offline) return '';
  if (!D.has('flows')) return `<div class="card unow"><div class="hhead"><b>Using now</b></div><p class="dim small upad unote">${esc(D.why('flows'))}</p></div>`;
  const u = d.using || {}, all = u.apps || [], apps = all.filter(a => a[1] > 0).slice(0, 9), looked = all.filter(a => !(a[1] > 0)).slice(0, 6), sites = (u.sites || []).filter(s => !PLUMBING.test(s[0])).slice(0, 4);
  const conn = n => n ? plural(n, 'connection') : '';
  let likely = '';
  const castName = k => k === 'AirPlay' ? 'AirPlay' : 'a cast stream', other = m => esc((D.byMac[m] || {})._c?.label || 'another device');
  if (u.cast) likely = `<span class="atile md soft">${svgI('tv', 16)}</span><span>Receiving ${castName(u.cast.kind)} from ${other(u.cast.from)}, probably. ${mbpsOr(d.down_bps)} Mbps is coming from that device over Wi-Fi.</span>`;
  else if (u.castto) likely = `<span class="atile md soft">${svgI('tv', 16)}</span><span>Sending ${castName(u.castto.kind)} to ${other(u.castto.to)}, probably. ${mbpsOr(d.up_bps)} Mbps is going to it over Wi-Fi.</span>`;
  else if (d.down_bps >= 1e6) {
    const h = HEAVY.find(([n]) => apps.some(a => a[0] === n && (a[1] > 0 || (!a[3] && Date.now() / 1000 - a[2] < 300))));
    if (h) likely = `${appTile(h[0], 14, 'md')}<span>${h[1]} ${esc(h[0])}, probably. The device is pulling ${mbps(d.down_bps)} Mbps.</span>`;
    else if (u.p2p) likely = `<span class="atile md soft">${svgI('p2p', 16)}</span><span>Probably peer-to-peer traffic (like torrents) at ${mbps(d.down_bps)} Mbps.</span>`;
  }
  const chip = (ic, name, sub, on, tip) => `<div class="uchip${on ? ' on' : ''}" title="${esc(tip || name)}">${ic}<div><b>${esc(name)}</b><span>${on ? '<i class="ud" aria-hidden="true"></i>' : ''}${esc(sub)}</span></div></div>`;
  const chips = [
    ...apps.map(([n, c]) => chip(appTile(n, 14, 'md'), n, `${c} open now`, true, `${n}: ${conn(c)} open right now`)),
    ...sites.map(([s, c]) => chip(`<span class="atile md soft">${svgI('globe', 16)}</span>`, s, `${c} open now`, true, `${s}: ${conn(c)} open right now`)),
    u.p2p ? chip(`<span class="atile md soft">${svgI('p2p', 16)}</span>`, 'Peer-to-peer', `${plural(u.p2p[1], 'peer')}, port ${u.p2p[0]}`, true, 'Many connections to plain IP addresses from one port. Usually torrents or game peer traffic.') : '',
    u.ips && !u.p2p ? chip(`<span class="atile md soft">${svgI('link', 16)}</span>`, 'Other connections', `${u.ips} unnamed`, false, 'Connections to IP addresses the router has no DNS name for yet.') : ''
  ].filter(Boolean).join('');
  return `<div class="card unow">
      <div class="hhead"><b>Using now</b><span class="grow"></span><span class="dim small">${d.down_bps == null ? 'no speed reading' : `${ADN}${mbps(d.down_bps)} Mbps ${AUP}${mbpsOr(d.up_bps)} Mbps`}</span></div>
      ${likely ? `<div class="ulikely">${likely}</div>` : ''}
      ${chips ? `<div class="ugrid">${chips}</div>` : `<p class="dim small upad">${D.has('dns') ? 'Nothing active right now.' : esc(D.why('dns'))}</p>`}
      ${looked.length ? `<p class="dim small upad ulook">Looked up, no connection: ${looked.map(([n, , ts, bg]) => `<span class="inl" title="${esc(n)}: ${bg ? 'background check-in' : 'looked up'} ${ago(ts)}">${appLogo(n, 13)}${esc(n)}${bg ? ' (background)' : ''}</span>`).join(', ')}</p>` : ''}
      <p class="dim small upad unote">Apps with open connections right now. Lookups alone (like a browser preloading a page) don't count. The router can't measure speed per app.</p>
    </div>`;
}
function mdLine(md) {
  if (!md) return '';
  const ss = md.services, svc = ss.filter(k => !(k === 'raop' && ss.includes('airplay'))).map(k => SVC[k]).filter(Boolean), model = [md.maker, md.model].filter(Boolean).join(' ');
  const parts = [svc.length ? `Offers ${svc.length > 1 ? svc.slice(0, -1).join(', ') + ' and ' + svc.at(-1) : svc[0]}.` : '', model ? `Model ${model}.` : ''].filter(Boolean);
  return parts.length ? `<p class="dim small mdl" title="What the device announces about itself on the network (mDNS)">${esc(parts.join(' '))}</p>` : '';
}
function drawDetail() {
  const d = D.byMac[S.sel], box = $('detail');
  if (!d) { box.innerHTML = D.devices.length + D.offline.length ? '<div class="card pad dim">Pick a device from the list.</div>'
    : '<div class="card pad dnone"><b>No devices seen yet</b><p>Phones, laptops and TVs show up here within a minute of joining Wi-Fi or plugging in, with their speed, signal and apps.</p></div>'; return; }
  const r = D.radios.find(x => x.band === d.band) || {}, wifi = d.link === 'wifi', wired = d.link === 'wired';
  const act = d.act, sig = wifi ? d.sig_hist : [];
  const W = 1000, H = 110;
  const line = (a, f, cls) => a.length > 1 ? `<path d="${a.map((v, i) => `${i ? 'L' : 'M'}${(W - (a.length - 1 - i) * (W / 95)).toFixed(1)} ${(H - 6 - f(v) * (H - 16)).toFixed(1)}`).join(' ')}" class="${cls}"/>` : '';
  const am = Math.max(1, ...act);
  const health = act.length > 1 || sig.length > 1 ? `<svg viewBox="0 0 ${W} ${H}" preserveAspectRatio="none" role="img" aria-label="${wifi ? 'Signal and activity' : 'Activity'}, last 24 hours">${line(act, v => v / am, 'ln-d') + line(sig, v => v ? Math.min(1, Math.max(0, (v + 90) / 60)) : 0, 'ln-g')}</svg>`
    : `<p>${d.rate_src || wifi ? 'The 24-hour chart fills in every 15 minutes.' : 'No activity reading for this device: the router does not measure its traffic.'}</p>`;
  const evs = D.events.filter(e => e.who === d.mac).slice(-30).reverse();
  const warnI = '<svg class="warn" viewBox="0 0 24 24" aria-label="Warning"><path d="M12 3 2 21h20L12 3zM12 10v4M12 17.5h.01"/></svg>';
  const fb = D.has('flow_bytes'), noSites = !D.has('dns') ? esc(D.why('dns')) : d.domains == null ? 'Per-device site lists are off, so only app totals are kept. <button class="linkbtn blue" data-go="settings">Change in Settings</button>' : '';
  const tbl = S.tab === 'logs'
    ? `<table><thead><tr><th>Description</th><th class="r">When</th></tr></thead><tbody>${evs.map(e => `<tr><td>${e.kind === 'warn' ? warnI : ''}${esc(e.text)}</td><td class="r dim nowrap">${ago(e.ts)}</td></tr>`).join('') || '<tr><td colspan="2" class="dim">Nothing logged for this device yet.</td></tr>'}</tbody></table>`
    : S.tab === 'flows'
    ? `<table><thead><tr><th>Destination</th><th>App</th><th>Protocol</th><th class="r">Port</th><th class="r"${fb ? '' : ` tabindex="0" data-tip="${esc(D.why('flow_bytes'))}"`}>Data</th></tr></thead><tbody>${D.has('flows') ? d.flows.map(f => `<tr><td class="brk">${esc(f[0])}</td><td>${f[4] ? `<span class="inl">${appTile(f[4], 10, 'mini')}${esc(f[4])}</span>` : '<span class="dim">—</span>'}</td><td>${esc(f[1]).toUpperCase()}</td><td class="r">${esc(f[2])}</td><td class="r nowrap">${fb && num(f[3]) ? bytes(f[3]) : '<span class="dim">—</span>'}</td></tr>`).join('') || '<tr><td colspan="5" class="dim">No open internet connections right now.</td></tr>' : `<tr><td colspan="5" class="dim">${esc(D.why('flows'))}</td></tr>`}</tbody></table>`
    : `<table><thead><tr><th>Domain</th><th class="r">Lookups (recent)</th></tr></thead><tbody>${noSites ? `<tr><td colspan="2" class="dim">${noSites}</td></tr>` : d.domains.map(x => `<tr><td class="brk">${esc(x[0])}</td><td class="r">${esc(x[1])}</td></tr>`).join('') || `<tr><td colspan="2" class="dim">${D.dns.logging ? 'No lookups recently.' : 'Turns on with DNS logging.'}</td></tr>`}</tbody></table>`;
  const cap = S.caps[d.mac], left = cap ? Math.ceil((cap - Date.now()) / 1000) : 0, canCap = D.has('capture'), canBlock = D.has('block');
  const hop = (ic, t, ...sub) => `<div class="hop"><div class="hi">${ic}</div><div class="hx"><b>${t}</b>${sub.filter(Boolean).map(x => `<span>${x}</span>`).join('')}</div></div>`;
  const sx = box.querySelector('.tblwrap')?.scrollLeft || 0;
  const rate = v => d.offline || v == null ? '—' : mbps(v) + ' Mbps';
  const wm = wifi ? wifiMode(d) : '';
  const stats = wifi ? `<span>Signal<b class="${d.sig <= -70 ? 'yellow' : ''}">${d.sig ? d.sig + ' dBm' : '—'}</b></span><span>Link<b>${d.tx_bps ? Math.round(d.tx_bps / 1e6) + ' Mbps' : '—'}</b></span>${wm ? `<span>Wi-Fi<b>${esc(wm)}</b></span>` : ''}${d.airtime_pct != null ? `<span>Airtime<b>${d.airtime_pct.toFixed(1)}%</b></span>` : ''}`
    : wired ? `<span>Port<b>${esc(d.port || '—')}</b></span><span>Link<b>${d.speed_mbps ? d.speed_mbps + ' Mbps' : '—'}</b></span>`
    : `<span>Connection<b>${d.offline ? '—' : 'Not known'}</b></span><span>Link<b>—</b></span>`;
  const via = d.offline ? hop(svgI('radio'), 'Network', 'Not connected')
    : wifi ? hop(svgI('radio'), `${d.band} GHz radio`, `Ch. ${esc(d.channel || r.channel || '—')}, ${esc(r.width_mhz || '—')} MHz`)
    : wired ? hop(svgI('eth'), 'Wired', d.port ? `Port ${esc(d.port)}` : 'Connected by cable')
    : hop(svgI('unknown'), 'Local network', D.has('wifi') ? 'Wi-Fi or cable, not known' : esc(D.why('wifi')));
  const wire1 = wifi && d.tx_bps ? Math.round(d.tx_bps / 1e6) + ' Mbps' : wired && d.speed_mbps ? d.speed_mbps + ' Mbps' : '';
  box.innerHTML = `
    <button class="linkbtn dback" data-back><svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 6-6 6 6 6"/></svg>Devices</button>
    <div class="card dhead">
      <div class="dtitle"><span class="bigico">${devIcon(d, 28)}</span><div><h2>${esc(d._c.label)}</h2><p>${esc(d._c.kind)}${d._c.guess ? ' (guessed from its traffic)' : ''}${d.me ? ' <span class="tag blu">This device</span>' : ''}${d.blocked ? ' <span class="tag red">Blocked</span>' : ''}${d.offline ? ' <span class="tag">Offline</span>' : ''}</p>${mdLine(d.mdns)}</div></div>
      <div class="dstats">
        <span>Download<b>${rate(d.down_bps)}</b></span><span>Upload<b>${rate(d.up_bps)}</b></span>
        ${stats}
      </div>
    </div>
    <div class="card path" role="group" aria-label="Path to the internet">
      ${hop(devIcon(d), esc(d._c.label), esc(d.ip || '—'), `<span class="mono">${esc(d.mac)}</span>${d.vendor ? ` · ${esc(d.vendor)}` : ''}${isRandom(d.mac) ? ' (private)' : ''}`)}
      <div class="wire dash"><span>${wire1}</span></div>
      ${via}
      <div class="wire"></div>
      ${hop(svgI('gw'), esc(D.router.model || 'Router'), esc(D.router.lan_ip || ''))}
      <div class="wire"><span>${num(D.wan.latency_ms.isp) ? Math.round(D.wan.latency_ms.isp) + ' ms' : ''}</span></div>
      ${hop(ispGlyph(20), esc(ispName()), esc(D.wan.ip4 || ''))}
    </div>
    ${usingNow(d)}
    <div class="card">
      <div class="hhead"><b>Last 24 hours</b>${wifi ? '<span class="chipx"><i class="sw-g"></i>Signal</span>' : ''}<span class="chipx"><i class="sw-d"></i>Activity</span><span class="grow"></span><span class="dim small">${d.offline ? (d.last_seen ? 'Last seen ' + ago(d.last_seen) : 'Offline') : d.connected_s ? 'Connected ' + dur(d.connected_s) : d.first_seen ? 'First seen ' + ago(d.first_seen) : ''}</span></div>
      <div class="health">${health}</div>${act.length > 1 || sig.length > 1 ? '<div class="hax" aria-hidden="true"><span>24 h ago</span><span>12 h ago</span><span>Now</span></div>' : ''}
      <div class="appsrow">${d.apps.slice(0, 8).map(([n, c]) => `<span title="${esc(n)}: ${esc(c)} lookups">${appTile(n, 10, 'mini')}${esc(n)} <em>${esc(c)}</em></span>`).join('') || `<span class="dim">${!D.has('dns') ? esc(D.why('dns')) : D.dns.logging ? 'No app traffic recently.' : 'App breakdown turns on with DNS logging.'}</span>`}</div>
    </div>
    <div class="card">
      <div class="tabsx" role="tablist">${[['logs', 'Connectivity logs'], ['flows', 'Connections'], ['doms', 'Talks to']].map(([k, l]) => `<button role="tab" data-tab="${k}" class="${S.tab === k ? 'on' : ''}" aria-selected="${S.tab === k}">${l}</button>`).join('')}</div>
      <div class="tblwrap" role="tabpanel">${tbl}</div>
      <div class="btns">
        ${d.offline ? '' : `<button class="btn pri" data-act="capture" ${left > 0 || !canCap ? 'aria-disabled="true"' : ''}${canCap ? '' : ` data-tip="${esc(D.why('capture'))}"`}>${left > 0 ? `Capturing… ${left} s` : 'Capture 30 seconds'}</button>`}
        ${cap && left <= 0 ? `<a class="btn" data-dl href="api/x?op=pcap&mac=${encodeURIComponent(d.mac)}" download="${d.mac.replace(/:/g, '')}.pcap">Download capture</a>` : ''}
        <button class="btn" data-act="rename">Rename</button>
        ${d.offline || d.link === 'wired' ? '<button class="btn" data-act="wake">Wake (WoL)</button>' : ''}
        <span class="grow"></span>
        ${canBlock || d.blocked ? `<button class="btn ${d.blocked ? '' : 'dng'}" data-act="${d.blocked ? 'unblock' : 'block'}">${d.blocked ? 'Unblock' : 'Block internet'}</button>`
          : `<button class="btn" aria-disabled="true" data-tip="${esc(D.why('block'))}">Block internet</button>`}
      </div>
    </div>`;
  if (sx) box.querySelector('.tblwrap').scrollLeft = sx;
}

/* ---------- topology: fixed-size nodes on a tree, laid out to fit the width ---------- */
/* text that fits a width in the page font, ending in "…" when it doesn't (binary search + cache) */
const fitCache = new Map();
const fitTxt = (t, max, f) => {
  t = String(t);
  const ck = `${f}|${Math.floor(max)}|${t}`;
  const hit = fitCache.get(ck);
  if (hit !== undefined) return hit;
  let res = t;
  if (fitTxt.w(t, f) > max) {
    let lo = 1, hi = t.length;
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1;
      if (fitTxt.w(t.slice(0, mid).trimEnd() + '…', f) <= max) lo = mid; else hi = mid - 1;
    }
    res = t.slice(0, lo).trimEnd() + '…';
  }
  if (fitCache.size > 600) fitCache.clear();
  fitCache.set(ck, res);
  return res;
};
fitTxt.w = (t, f) => { const c = fitTxt.c || (fitTxt.c = document.createElement('canvas').getContext('2d')); c.font = `${f} ${getComputedStyle(document.body).fontFamily}`; return c.measureText(t).width; };
const TOPO = { lens: 'traffic', q: '', zoom: 1, prefetched: false };
const sigLensCls = s => !s ? 'f5' : s >= -60 ? 'fs-ok' : s >= -70 ? 'fs-mid' : 'fs-bad';
function drawTopo() {
  const box = $('topoBox'), cw = Math.floor(box.clientWidth - 44); if (cw < 120 || !D) return;
  if (!TOPO.prefetched) {
    TOPO.prefetched = true;
    if (window.JSP_MESH && !window.JSP_MESH._state.data && window.JSP_MESH.load) window.JSP_MESH.load(false).then(() => { if (S.view === 'topo') drawTopo(); }).catch(() => {});
    if (!TOOLS.rt) loadTools().then(() => { if (S.view === 'topo') drawTopo(); }).catch(() => {});
  }
  const NH = 44, G = 22, RG = 12, BUS = 26, R = 7, RW = 196;
  let NW = 168, links = '', out = '', edgeLabels = '';
  const now = performance.now() / 1000;
  const q = TOPO.q.trim().toLowerCase();
  const isHit = txt => !q || String(txt || '').toLowerCase().includes(q);
  const byName = (a, b) => a._c.label.localeCompare(b._c.label) || a.mac.localeCompare(b.mac);
  const groups = [['5', 'f5'], ['2.4', 'f24'], ['6', 'f5'], ['wired', 'fw'], ['unknown', 'fw']].map(([b, cls]) => { const r = D.radios.find(x => x.band === b);
    return { b, label: b === 'wired' ? 'Wired' : b === 'unknown' ? 'Other devices' : b + ' GHz radio', cls, r, glyph: r || BANDS.includes(b) ? ICON.radio : b === 'wired' ? ICON.eth : ICON.unknown,
      list: D.devices.filter(d => connOf(d) === b).sort(byName) }; }).filter(g => g.r || g.list.length);
  const meshData = window.JSP_MESH && window.JSP_MESH._state && window.JSP_MESH._state.data;
  const satNodes = (meshData && Array.isArray(meshData.nodes) ? meshData.nodes : []).filter(n => !n.self);
  const overlapNames = new Set((meshData && meshData.channel_advice || []).flatMap(a => a.nodes || []));
  const nasData = TOOLS.rt && TOOLS.rt.nas;
  const hasNas = !!(nasData && ((nasData.drives && nasData.drives.length) || (nasData.minidlna && nasData.minidlna.running)));
  const gsvg = inner => `<svg width="20" height="20" viewBox="0 0 24 24" class="li">${inner}</svg>`;
  const glyphFor = d => { const br = d._c.brand && BRAND[d._c.brand];
    return br ? (br.img ? `<image href="${br.img}" width="20" height="20"/>` : `<svg width="20" height="20" viewBox="0 0 24 24"><path d="${br.p}" style="fill:${br.c}"/></svg>`) : gsvg(ICON[d._c.ic] || ICON.unknown); };
  const node = (x, y, w, label, sub, glyph, attrs = '', tail = '', extraCls = '') => {
    const match = isHit(label + ' ' + sub);
    const cls = `node${extraCls ? ' ' + extraCls : ''}${q ? (match ? ' hit' : ' dim') : ''}`;
    return `<g class="${cls}" ${attrs} transform="translate(${x} ${y})"><title>${esc(label + tail + (sub ? ' · ' + sub : ''))}</title>
    <rect x=".5" y=".5" width="${w - 1}" height="${NH - 1}" rx="9"/><g transform="translate(11 12)">${glyph}</g>
    <svg x="40" width="${w - 48}" height="${NH}"><text y="19" class="nt">${esc(fitTxt(label, w - 48 - (tail ? fitTxt.w(tail, '500 12px') + 4 : 0), '500 12px') + tail)}</text><text y="33" class="ns">${esc(fitTxt(sub, w - 48, '400 11px'))}</text></svg></g>`;
  };
  const rp = pts => { let d = `M${pts[0][0]} ${pts[0][1]}`;
    for (let i = 1; i < pts.length - 1; i++) { const [x0, y0] = pts[i - 1], [x1, y1] = pts[i], [x2, y2] = pts[i + 1], a = Math.hypot(x1 - x0, y1 - y0), b = Math.hypot(x2 - x1, y2 - y1), q2 = Math.min(R, a / 2, b / 2);
      if (q2 > 0) d += ` L${x1 - (x1 - x0) / a * q2} ${y1 - (y1 - y0) / a * q2} Q${x1} ${y1} ${x1 + (x2 - x1) / b * q2} ${y1 + (y2 - y1) / b * q2}`; }
    const l = pts[pts.length - 1]; return d + ` L${l[0]} ${l[1]}`; };
  const link = (p, bps, cls, staticOnly = false) => {
    const sp = staticOnly ? 0 : bps > 50e6 ? .45 : bps > 5e6 ? .9 : bps > 2e5 ? 1.8 : bps > 2e4 ? 3.5 : 0;
    links += `<path class="link" d="${p}"/>${sp ? `<path class="flow ${cls}" d="${p}" style="animation-duration:${sp}s;animation-delay:-${(now % sp).toFixed(3)}s"/>` : (TOPO.lens === 'signal' || cls === 'fap' || cls === 'fnas' || cls === 'fwarn') ? `<path class="flow ${cls}" d="${p}" style="stroke-dasharray:none;opacity:.75;animation:none"/>` : ''}`;
  };
  const block = (g, bx, top, cols, dropX) => {
    const unit = NW + G, n = g.list.length, busY = top + BUS / 2, tx = c => bx + G / 2 + c * unit, used = Math.min(cols, n);
    if (!n) return top + RG;
    link(rp([[dropX, top], [dropX, busY], ...(dropX === tx(0) ? [] : [[tx(0), busY]])]), g.bps, g.cls, TOPO.lens === 'backhaul');
    if (used > 1 || dropX > tx(0)) links += `<path class="link" d="M${tx(0)} ${busY} H${Math.max(dropX, tx(used - 1))}"/>`;
    g.list.forEach((d, i) => {
      const row = Math.floor(i / cols), c = i % cols, y = top + BUS + row * (NH + RG), yc = y + NH / 2;
      const eCls = TOPO.lens === 'signal' ? (d.link === 'wifi' ? sigLensCls(d.sig) : 'fw') : (d.down_bps > 50e6 ? 'fhot' : g.cls);
      link(rp([[tx(c), row ? yc - NH - RG - R : busY], [tx(c), yc], [tx(c) + G / 2, yc]]), d._t, eCls, TOPO.lens === 'backhaul');
      const at = d.sig ? d.sig + ' dBm, ' : d.port ? d.port + ', ' : '';
      const sub = TOPO.lens === 'signal' ? (d.sig ? `${d.sig} dBm · ${sigSt(d.sig)[1]}` : d.link === 'wired' ? 'Wired · 0 loss' : '—')
        : d.down_bps == null ? at.replace(/, $/, '') || 'no speed reading' : `${at}↓ ${mbps(d.down_bps)} Mbps`;
      out += node(tx(c) + G / 2, y, NW, d._c.label, sub, glyphFor(d), `data-dev="${esc(d.mac)}" tabindex="0" role="button" aria-label="${esc(d._c.label + ', ' + sub)}"`, d.me ? ' (you)' : '', d.me ? 'me' : '');
    });
    return top + BUS + Math.ceil(n / cols) * (NH + RG);
  };
  groups.forEach(g => g.bps = g.list.reduce((s, d) => s + d._t, 0));
  const isp = ispGlyph(20, true), ispN = ispName();
  const rsub = g => g.r ? `Ch. ${g.r.channel}, ${g.r.width_mhz} MHz, ${g.list.length} online` : `${g.list.length} online`;
  const satSub = n => {
    const bh = n.backhaul || {};
    if (TOPO.lens === 'channels') return (n.radios || []).map(r => `${r.band}G ch${r.channel}`).join(' · ') || 'No radio info';
    if (bh.kind === '80211s') return `802.11s${bh.expected_mbps ? ' · ' + bh.expected_mbps + 'M' : ''} · ${n.clients ?? 0} cl`;
    if (bh.kind === 'wds') return `WDS${bh.signal_dbm != null ? ' ' + bh.signal_dbm + 'dBm' : ''} · ${n.clients ?? 0} cl`;
    if (bh.kind === 'relayd') return `relayd · ${n.clients ?? 0} cl`;
    if (bh.speed_mbps) return `${bh.speed_mbps >= 1000 ? (bh.speed_mbps / 1000) + 'G' : bh.speed_mbps + 'M'} wired · ${n.clients ?? 0} cl`;
    return `${n.mode || 'AP'} · ${n.clients ?? 0} cl`;
  };
  const nasSummary = () => {
    if (!nasData) return { title: 'USB NAS', sub: '' };
    const d0 = (nasData.drives || [])[0];
    const free = d0 && d0.free_bytes != null ? bytes(d0.free_bytes) + ' free' : '';
    const sp = d0 && d0.usb_speed_mbps ? (d0.usb_speed_mbps >= 5000 ? 'USB 3.0' : 'USB 2.0') : '';
    const dlna = nasData.minidlna && nasData.minidlna.running ? 'DLNA on' : '';
    return { title: (d0 && d0.model) || 'USB Storage', sub: [sp, free, dlna].filter(Boolean).join(' · ') || 'External drive' };
  };
  const GAP = 26, unit = NW + G, maxCols = Math.floor((cw - G / 2 - GAP * (groups.length - 1)) / unit);
  let hgt;
  if (groups.length && maxCols >= groups.length && cw >= 600) {
    groups.forEach(g => g.cols = 1);
    for (let left = maxCols - groups.length; left > 0; left--) {
      const g = groups.filter(g => g.cols < g.list.length).sort((a, b) => Math.ceil(b.list.length / b.cols) - Math.ceil(a.list.length / a.cols))[0];
      if (!g) break; g.cols++;
    }
    const total = groups.reduce((s, g) => s + g.cols * unit, 0) + GAP * (groups.length - 1), TW = 196, cx = Math.round(cw / 2);
    let bx = Math.max(0, Math.round((cw - total - G / 2) / 2));
    const rY = NH + 29, rMid = rY + NH / 2;
    out += node(cx - TW / 2, 1, TW, ispN, D.wan.ip4 || '', isp) + node(cx - TW / 2, rY, TW, D.router.model || 'Router', `${D.router.lan_ip || ''}, ${D.devices.length} online`, gsvg(ICON.gw));
    link(`M${cx} ${NH + 1} V${rY}`, (D.wan.down_bps || 0) + (D.wan.up_bps || 0), 'f5', TOPO.lens === 'backhaul');
    const sideGap = 34, sW = 176;
    satNodes.slice(0, 2).forEach((sn, idx) => {
      const leftSide = idx === 0;
      const sx = leftSide ? cx - TW / 2 - sideGap - sW : cx + TW / 2 + sideGap;
      if (sx < 4 || sx + sW > cw - 4) return;
      const bh = sn.backhaul || {};
      const slow = (bh.kind === 'wired_ap' && bh.speed_mbps && bh.speed_mbps < 1000) || (TOPO.lens === 'channels' && overlapNames.has(sn.name));
      const p = leftSide ? `M${sx + sW} ${rMid} H${cx - TW / 2}` : `M${cx + TW / 2} ${rMid} H${sx}`;
      link(p, slow ? 1e6 : 8e6, slow ? 'fwarn' : 'fap', false);
      const exLbl = bh.kind === '80211s' ? (bh.expected_mbps ? bh.expected_mbps + 'M' : 'mesh') : bh.speed_mbps ? (bh.speed_mbps >= 1000 ? (bh.speed_mbps / 1000) + 'G' : bh.speed_mbps + 'M') : (bh.kind || '');
      if (exLbl) edgeLabels += `<text x="${leftSide ? sx + sW + sideGap / 2 : cx + TW / 2 + sideGap / 2}" y="${rMid - 6}" text-anchor="middle" class="elbl${slow ? ' st-warn' : ''}">${esc(exLbl)}</text>`;
      out += node(sx, rY, sW, sn.name, satSub(sn), gsvg(ICON.radio), 'data-go="mesh" tabindex="0" role="button"', '', slow ? 'ap st-warn' : 'ap');
    });
    if (hasNas) {
      const nx = cx + TW / 2 + sideGap;
      if (nx + sW <= cw - 4) {
        const ns = nasSummary();
        link(`M${cx + TW / 2} ${rY + 10} C${cx + TW / 2 + 24} ${rY + 10}, ${nx - 24} ${NH / 2 + 1}, ${nx} ${NH / 2 + 1}`, 5e5, 'fnas', true);
        out += node(nx, 1, sW, ns.title, ns.sub, gsvg(ICON.eth), 'data-go-nas tabindex="0" role="button"', '', 'nas');
      }
    }
    const gy = 2 * NH + 29, ry = gy + 52; hgt = ry + NH;
    groups.forEach(g => {
      const rcx = Math.round(bx + G + (g.cols * unit - G) / 2), my = (gy + ry) / 2;
      const gWarn = TOPO.lens === 'channels' && g.r && overlapNames.has(D.router.model || 'Main Router');
      link(`M${cx} ${gy} C${cx} ${my + 8}, ${rcx} ${my - 8}, ${rcx} ${ry}`, g.bps, gWarn ? 'fwarn' : g.cls, TOPO.lens === 'backhaul');
      out += node(rcx - RW / 2, ry, RW, g.label, rsub(g), gsvg(g.glyph), '', '', gWarn ? 'warn' : '');
      hgt = Math.max(hgt, block(g, bx, ry + NH, g.cols, rcx)); bx += g.cols * unit + GAP;
    });
  } else {
    let cols = Math.max(1, Math.floor((cw - G) / unit));
    if (cols === 1) NW = Math.max(120, Math.min(300, cw - 2 * G));
    out += node(0, 1, NW, ispN, D.wan.ip4 || '', isp) + node(0, NH + RG + 9, NW, D.router.model || 'Router', `${D.router.lan_ip || ''}, ${D.devices.length} online`, gsvg(ICON.gw));
    link(`M${G} ${NH + 1} V${NH + RG + 9}`, (D.wan.down_bps || 0) + (D.wan.up_bps || 0), 'f5', TOPO.lens === 'backhaul');
    let y = 2 * NH + RG + 9, prev = y; hgt = y + RG;
    satNodes.forEach(sn => {
      const top = hgt, yc = top + NH / 2, bh = sn.backhaul || {};
      const slow = bh.kind === 'wired_ap' && bh.speed_mbps && bh.speed_mbps < 1000;
      link(rp([[G / 2, prev - R], [G / 2, yc], [G, yc]]), 5e6, slow ? 'fwarn' : 'fap', false); prev = yc;
      out += node(G, top, Math.min(cw - G, Math.max(NW, RW)), sn.name, satSub(sn), gsvg(ICON.radio), 'data-go="mesh" tabindex="0" role="button"', '', slow ? 'ap warn' : 'ap');
      hgt = top + NH + RG;
    });
    if (hasNas) {
      const top = hgt, yc = top + NH / 2, ns = nasSummary();
      link(rp([[G / 2, prev - R], [G / 2, yc], [G, yc]]), 5e5, 'fnas', true); prev = yc;
      out += node(G, top, Math.min(cw - G, Math.max(NW, RW)), ns.title, ns.sub, gsvg(ICON.eth), 'data-go-nas tabindex="0" role="button"', '', 'nas');
      hgt = top + NH + RG;
    }
    groups.forEach((g, i) => { const top = (i || satNodes.length || hasNas ? hgt : y + RG), yc = top + NH / 2;
      link(rp([[G / 2, prev - R], [G / 2, yc], [G, yc]]), g.bps, g.cls, TOPO.lens === 'backhaul'); prev = yc;
      out += node(G, top, Math.min(cw - G, Math.max(NW, RW)), g.label, rsub(g), gsvg(g.glyph));
      hgt = Math.max(top + NH + RG, block(g, G, top + NH, cols, G + G / 2)); });
  }
  hgt = Math.ceil(hgt - RG + 2);
  const svg = $('topo');
  svg.setAttribute('viewBox', `0 0 ${cw + 2} ${hgt}`);
  svg.setAttribute('width', cw + 2);
  svg.setAttribute('height', hgt);
  svg.style.transform = TOPO.zoom === 1 ? '' : `scale(${TOPO.zoom})`;
  const lHtml = links + edgeLabels;
  const sig = `${cw}|${hgt}|${TOPO.lens}|${satNodes.length}|${hasNas ? 1 : 0}|${lHtml.length}`;
  if ($('topoL').__sig !== sig) { $('topoL').innerHTML = lHtml; $('topoL').__sig = sig; }
  $('topoN').innerHTML = out;
  const zf = $('tZoomFit'); if (zf) zf.textContent = Math.round(TOPO.zoom * 100) + '%';
  $('legW').hidden = !groups.some(g => g.cls === 'fw');
}

/* ---------- radios, flows, logs, settings ---------- */
/* Radios: a card per band, the coverage entry beside them, every Wi-Fi device underneath */
const dbm = d => `−${Math.abs(Math.round(d))}`, sigPos = d => Math.max(0, Math.min(1, (d + 90) / 60)), SIG_GOOD = -67;
const sigSt = d => d >= -55 ? ['ok', 'Excellent'] : d >= -67 ? ['ok', 'Good'] : d >= -75 ? ['slow', 'Weak'] : ['drop', 'Poor'];   // the same zones wifi.js uses
const rid = b => b === '5' ? 5 : b === '6' ? 6 : 2;
// channel map: which channels of the band a radio sits on, worked out from its channel and width
const CH5 = [[36, 40, 44, 48, 52, 56, 60, 64], [100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144], [149, 153, 157, 161, 165]];
const CH24 = Array.from({ length: 13 }, (_, i) => i + 1);
const CH6 = [[1, 93], [97, 113], [117, 185], [189, 233]].map(([a, b]) => Array.from({ length: (b - a) / 4 + 1 }, (_, i) => a + 4 * i));
const chMhz = (b, c) => b === '5' ? 5000 + 5 * c : b === '6' ? 5950 + 5 * c : 2407 + 5 * c;
function chOn(r) {
  const ch = +r.channel, w = +r.width_mhz || 20;
  if (r.band === '6') { const g = CH6.find(x => x.includes(ch)); if (!g) return [ch]; const n = Math.min(g.length, w / 20), i = Math.floor(g.indexOf(ch) / n) * n; return g.slice(i, i + n); }
  if (r.band !== '5') { const lo = w >= 40 && ch > 7 ? ch - 6 : ch - 2, hi = w >= 40 && ch <= 7 ? ch + 6 : ch + 2; return CH24.filter(c => c >= lo && c <= hi); }
  const g = CH5.find(x => x.includes(ch)); if (!g) return [ch];
  const n = w / 20, i = Math.floor(g.indexOf(ch) / n) * n; return g.slice(i, i + n);
}
function chMap(r) {
  const five = r.band === '5', ch = +r.channel, on = chOn(r), groups = five ? CH5 : r.band === '6' ? CH6 : [CH24], mhz = c => chMhz(r.band, c);
  const cells = groups.map(g => `<div class="g" style="--n:${g.length}">${g.map(c => { const o = on.includes(c);
    return `<i class="c${o ? ' on' : ''}${o && c === on[0] ? ' f' : ''}${o && c === on[on.length - 1] ? ' l' : ''}${c === ch ? ' pri' : ''}" tabindex="0" data-tip="${esc(`<b>Channel ${c}</b> · ${mhz(c)} MHz<br>${c === ch ? 'Primary channel of this radio' : o ? `In use: part of the ${esc(r.width_mhz)} MHz channel` : 'Not used by this radio'}${five && c >= 52 && c <= 144 ? '<br>Shared with weather radar (DFS)' : ''}`)}"></i>`; }).join('')}</div>`).join('');
  const labs = groups.map(g => `<div class="g" style="--n:${g.length}">${g.map(c => `<span class="${c === ch ? 'pri' : ''}">${c === ch || (five ? [36, 52, 100, 116, 132, 149, 165].includes(c) && Math.abs(c - ch) > 4 : r.band === '6' ? c === g[0] && Math.abs(c - ch) > 8 : true) ? c : ''}</span>`).join('')}</div>`).join('');
  return `<div class="spec" role="img" aria-label="Channels ${on[0]} to ${on[on.length - 1]} in use, primary channel ${esc(r.channel)}">${cells}</div><div class="specl" aria-hidden="true">${labs}</div>`;
}
function drawRadioBands() {
  const TH = [0, 5, 10, 15, 20, 25, 35], LB = ['0%', '5%', '10%', '15%', '20%', '25%', '35%+'], devs = wifiDevs(), none = !D.radios.length;
  $('rCov').hidden = none; $('rDevs').closest('.card2').hidden = none;
  if (none) return put('rBands', `<div class="card2" style="grid-column:1 / 3"><div class="th"><h2>Wi-Fi radios</h2></div><div class="wait"><div class="xbig">${D.has('wifi') ? 'No radios reported' : 'Not available'}</div><div class="sub">${D.has('wifi') ? 'The router did not list any Wi-Fi radios.' : esc(D.why('wifi'))}</div></div></div>`);
  put('rBands', D.radios.map(r => { const b = r.band, ds = devs.filter(d => d.band === b), ws = ds.filter(d => d.sig), avg = ws.length ? Math.round(ws.reduce((s, d) => s + d.sig, 0) / ws.length) : null;
    const dn = ds.reduce((s, d) => s + (d.down_bps || 0), 0), up = ds.reduce((s, d) => s + (d.up_bps || 0), 0), on = chOn(r), opts = widths(b), mhz = r.freq_mhz || chMhz(b, r.channel);
    const far = ws.filter(d => d.sig <= -70).length, bad = ds.filter(d => (d.retry || 0) >= 10).sort((x, y) => y.retry - x.retry);
    const ret = LB.map(l => `<span class="h">${l}</span>`).join('') + TH.map((t, i) => { const a = ds.filter(d => (d.retry || 0) >= t && (i === 6 || (d.retry || 0) < TH[i + 1])), cls = i >= 5 ? ' d' : i >= 2 ? ' s' : '', show = a.slice(0, a.length > 8 ? 7 : 8);
      return `<span class="c${a.length ? ' on' : ''}${cls}" role="img" aria-label="${LB[i]} retries: ${plural(a.length, 'device')}">${show.map(d => `<i tabindex="0" data-tip="${esc(`<b>${esc(d._c.label)}</b><br>${(d.retry || 0).toFixed(1)}% of packets resent`)}"></i>`).join('')}${a.length > show.length ? `<span style="font-size:8px">+${a.length - show.length}</span>` : ''}</span>`; }).join('');
    return `<div class="card2 bandc${b === '5' ? '' : ' b24'}" role="group" aria-label="${b} GHz radio">
      <div class="th"><span class="bsq" aria-hidden="true">${svgI('radio', 16)}</span><h2>${b} GHz</h2><span class="note sen"${r.bss.length > 1 ? ` tabindex="0" data-tip="${esc(r.bss.map(x => esc(x.ssid || 'hidden')).join(', '))}"` : ''}>${esc(r.ssid)}${r.bss.length > 1 ? ` +${r.bss.length - 1}` : ''}</span>
        <div class="r"><span class="wsel" role="img" aria-label="Channel width ${esc(r.width_mhz)} MHz" tabindex="0" data-tip="Channel width in use: ${esc(r.width_mhz)} MHz. Wider is faster up close; narrower reaches further and dodges neighbours.">${opts.map(v => `<span class="${v === +r.width_mhz ? 'on' : ''}">${v}</span>`).join('')}<span style="padding-left:2px">MHz</span></span></div></div>
      <div class="st6">
        <div tabindex="0" data-tip="Primary channel ${esc(r.channel)}, centred on ${mhz} MHz"><span class="k">Channel</span><span class="v">${esc(r.channel)}</span></div>
        <div><span class="k">Width</span><span class="v">${esc(r.width_mhz)}<small>MHz</small></span></div>
        <div tabindex="0" data-tip="Transmit power the radio is set to${r.txpower_dbm != null ? `: ${esc(r.txpower_dbm)} dBm, about ${Math.round(Math.pow(10, r.txpower_dbm / 10))} mW` : ''}"><span class="k">Power</span><span class="v">${r.txpower_dbm != null ? `${esc(r.txpower_dbm)}<small>dBm</small>` : '—'}</span></div>
        <div><span class="k">Devices</span><span class="v">${ds.length}</span></div>
        <div tabindex="0" data-tip="${avg == null ? 'No device is connected on this band' : `Average of ${plural(ws.length, 'device')}: ${sigSt(avg)[1]}${far ? `. ${far} ${far > 1 ? 'are' : 'is'} far from the router (−70 dBm or weaker)` : ''}`}"><span class="k">Avg signal</span><span class="v">${avg == null ? '—' : `${dbm(avg)}<small>dBm</small>${SI(sigSt(avg)[0])}<span class="sr">${sigSt(avg)[1]}</span>`}</span></div>
        <div tabindex="0" data-tip="↓ ${mbps(dn)} Mbps to devices, ↑ ${mbps(up)} Mbps from them"><span class="k">Traffic now</span><span class="v">${mbps(dn + up)}<small>Mbps</small></span></div>
      </div>
      <div class="sec"><div class="k"><span>Channel map</span><span class="legend"><span class="lg"><i class="sq2" style="background:color-mix(in srgb, var(--bc) 32%, var(--tile))"></i>In use, ${on[0]}–${on[on.length - 1]}</span><span class="lg"><i class="sq2" style="background:var(--bc)"></i>Primary</span></span></div>
        ${chMap(r)}<button class="linkbtn blue chlink" data-go="channels" data-band="${b}">See the channels nearby</button></div>
      <div class="sec grow"><div class="k"><span>Signal by device</span><span class="legend">${far ? `<span class="lg"><i class="weak"></i>${far} far from the router</span>` : ws.length ? `<span class="lg">${SI('ok')}all in range</span>` : ''}</span></div>
        <div class="swarm" id="rSw${rid(b)}"><div class="far"><span>Far, below −70</span></div><div class="ax"></div></div>
        <div class="sticks" id="rSt${rid(b)}" aria-hidden="true"></div></div>
      <div class="sec"><div class="k"><span>Retries by device</span><span class="note" tabindex="0" data-tip="Share of packets the radio had to send again. One dot per device. High retries with a good signal point to interference, not distance.">${!D.has('wifi_retries') ? 'not measured here' : !ds.length ? 'Nothing connected.' : bad.length ? `${esc(bad[0]._c.label)} resends ${Math.round(bad[0].retry)}%` : 'all under 10%'}</span></div>
        <div class="rgrid">${ret}</div></div>
    </div>`; }).join(''));
  drawRadioSwarms();
}
function drawRadioSwarms() {
  // one marker per device on a dBm axis; markers that would collide stack upwards. Both cards get the taller card's height.
  const plans = D.radios.map(r => { const b = r.band, tr = $('rSw' + rid(b)), TW = tr && tr.clientWidth; if (!TW) return null;
    const dia = innerWidth <= 760 ? 24 : 28, PAD = dia / 2 + 2, GAP = dia + 4, px = s => PAD + sigPos(s) * (TW - 2 * PAD), end = [];
    const pts = wifiDevs().filter(d => d.band === b && d.sig).sort((x, y) => x.sig - y.sig || x.mac.localeCompare(y.mac)).map(d => { const x = px(d.sig); let l = 0; while (end[l] != null && x - end[l] < GAP) l++; end[l] = x; return { d, x, l }; });
    return { b, tr, TW, GAP, px, pts, lanes: Math.max(1, end.length) }; }).filter(Boolean);
  const stack = innerWidth > 760, lanesAll = Math.max(1, ...plans.map(p => p.lanes));
  plans.forEach(({ b, tr, TW, GAP, px, pts, lanes }) => {
    const ph = `${TW}|${lanesAll}|` + pts.map(({ d, x, l }) => { const far = d.sig <= -70, lb = esc(d._c.label);
      return `<button class="pt${far ? ' weak' : ''}${d.me ? ' me' : ''}" style="left:${x.toFixed(1)}px;bottom:${8 + l * GAP}px" data-dev="${esc(d.mac)}" data-tip="${esc(`<b>${lb}</b>${d.me ? ' (you)' : ''}<br>${d.sig} dBm, ${sigSt(d.sig)[1].toLowerCase()}${far ? '<br>Far from the router' : ''}`)}" aria-label="${lb}, ${d.sig} dBm${far ? ', far from the router' : ''}">${devIcon(d, 14)}</button>`; }).join('');
    if (tr.__h === ph && tr.querySelector('.far')) return;
    const act = document.activeElement, fm = act && act.parentNode === tr ? act.dataset.dev : null;
    tr.__h = ph; tr.querySelectorAll('.pt').forEach(x => x.remove()); tr.insertAdjacentHTML('beforeend', ph.slice(ph.lastIndexOf('|') + 1));
    if (fm) [...tr.querySelectorAll('.pt')].find(x => x.dataset.dev === fm)?.focus({ preventScroll: true });
    tr.style.minHeight = ((stack ? lanesAll : lanes) * GAP + 28) + 'px'; tr.querySelector('.far').style.width = px(-70) + 'px';
    $('rSt' + rid(b)).innerHTML = [-90, -80, -70, -60, -50, -40, -30].map(s => `<span class="${s === -70 ? 'cur' : ''}" style="left:${px(s)}px">${s === -90 ? 'Weaker' : s === -30 ? 'Stronger' : String(s).replace('-', '−')}</span>`).join(''); });
}
// coverage entry: the saved room readings, the same numbers and rule as the coverage page (wifi.js keeps them)
let covAt = 0;
function drawRadioCov() {
  const el = $('rCov'), WF = window.LK_WIFI, wd = WF && WF.data(), ins = window.JIOSPIDOWN_KIT;
  if (WF && Date.now() - covAt > 30000) { covAt = Date.now(); WF.load().then(() => { if (D && S.view === 'radios') keep(drawRadioCov); }); }
  const rd = (r, k) => r.r && r.r[k] && r.r[k].sig ? r.r[k] : null;
  const R = (wd && Array.isArray(wd.rooms) ? wd.rooms : []).filter(r => r && r.n).map(r => ({ n: r.n, a: rd(r, '5'), b: rd(r, '2.4') }));
  const done = R.filter(r => r.a || r.b), n5 = R.filter(r => r.a).length, good5 = R.filter(r => r.a && r.a.sig >= SIG_GOOD).length, todo = R.length - done.length;
  const best = r => Math.max(r.a ? r.a.sig : -99, r.b ? r.b.sig : -99), worst = done.filter(r => !(r.a && r.a.sig >= SIG_GOOD)).sort((x, y) => best(x) - best(y))[0];
  const key = JSON.stringify([!!wd, R, el.clientWidth, el.clientHeight]);
  if (el.__k === key) return; el.__k = key;
  el.innerHTML = `<div class="th"><h2>Coverage by room</h2>${done.length ? `<span class="note" tabindex="0" data-tip="Blue is 5 GHz (faster), orange is 2.4 GHz (reaches further). The dashed line is ${dbm(SIG_GOOD)} dBm: above it is good for video calls.">${plural(done.length, 'room')} measured${todo ? `, ${todo} to go` : ''}</span>` : ''}</div>
    ${done.length && ins ? `<div class="xstat"><div class="xbig">${good5} of ${n5}</div><div class="sub">${n5 === 1 ? 'room gets' : 'rooms get'} a good 5 GHz signal</div></div>
      <div class="pcols rooms fill" id="rRooms"></div>
      ${worst ? `<div class="inset xr">${ins.si(worst.a && worst.a.sig < -75 && !(worst.b && worst.b.sig >= SIG_GOOD) ? 'drop' : 'slow', 18)}<div><b>${esc(worst.n)}</b><small>${worst.a ? `5 GHz is weak here, ${dbm(worst.a.sig)} dBm` : `Only measured on 2.4 GHz, ${dbm(worst.b.sig)} dBm`}${worst.b && worst.b.sig >= SIG_GOOD ? `. 2.4 GHz is steadier at ${dbm(worst.b.sig)} dBm.` : '.'}</small></div></div>` : ''}`
    : `<div class="wait" style="flex:1; align-content:center">${wd ? `<div class="xbig">${R.length ? 'Nothing measured yet' : 'No rooms yet'}</div>` : ''}<div class="sub">Walk to each room with your phone and the router records how strongly it hears it. You get a bar per room and advice for the weak ones.</div></div>`}
    <button class="btn2 end" data-go="wifi">Measure coverage by room</button>`;
  if (done.length) ins.pcols($('rRooms'), R.map(r => { const k2 = r.a && r.a.sig >= SIG_GOOD ? 'ok' : best(r) >= SIG_GOOD ? 'slow' : (r.a || r.b) ? sigSt(best(r))[0] : 'off';
    return { pair: [{ v: r.a ? sigPos(r.a.sig) : null, c: 'var(--cat-1)' }, { v: r.b ? sigPos(r.b.sig) : null, c: 'var(--cat-2)' }], ico: ins.si(k2, 14), lb: esc(r.n),
      tip: `<b>${esc(r.n)}</b><br>5 GHz ${r.a ? `${dbm(r.a.sig)} dBm, ${sigSt(r.a.sig)[1]}${r.a.link ? `, ${esc(r.a.link)} Mbps` : ''}${r.a.rt != null ? `, ${esc(r.a.rt)}% resent` : ''}` : 'not measured'}<br>2.4 GHz ${r.b ? `${dbm(r.b.sig)} dBm, ${sigSt(r.b.sig)[1]}` : 'not measured'}` }; }), { thr: sigPos(SIG_GOOD), thrLb: dbm(SIG_GOOD) });
}
function drawRadioDevs() {
  const UP = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 20V5M5.5 11 12 4.5l6.5 6.5"/></svg>', DN = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 4v15M5.5 13l6.5 6.5 6.5-6.5"/></svg>';
  const all = wifiDevs(), bands = D.radios.map(x => x.band);
  if (S.rband !== 'all' && !bands.includes(S.rband)) S.rband = 'all';
  put('rChips', [['all', 'All', all.length], ...bands.map(b => [b, b + ' GHz', all.filter(d => d.band === b).length])].map(([k, l, n]) => `<button class="chip${S.rband === k ? ' on' : ''}" data-rb="${k}" aria-pressed="${S.rband === k}">${l} <span style="opacity:.6; font-weight:400">${n}</span></button>`).join(''));
  const list = all.filter(d => S.rband === 'all' || d.band === S.rband).sort((a, b) => (a.band === b.band ? 0 : a.band === '5' ? -1 : 1) || b._t - a._t || (b.sig || -99) - (a.sig || -99) || a.mac.localeCompare(b.mac));
  const rate = v => v == null ? '<span class="idle">—</span>' : v < 8e4 ? `<span class="idle">${v > 0 ? '<0.1' : '0'}</span>` : mbps(v);
  put('rDevs', `<div class="hd"><span>Device</span><span>Band</span><span>Signal</span><span>Link speed</span><span>Retries</span><span class="rt">Traffic now, Mbps</span></div>` + (list.map(d => { const [k, w] = d.sig ? sigSt(d.sig) : ['off', 'No reading'], rt = d.retry || 0, rk = rt >= 25 ? 'drop' : rt >= 10 ? 'slow' : 'ok', lb = esc(d._c.label), wm = wifiMode(d), at = d.airtime_pct != null ? `${d.airtime_pct.toFixed(1)}% airtime` : '';
    const tag = `<span class="btag${d.band === '5' ? '' : ' b24'}"><i></i>${d.band} GHz</span>`;
    const lkSub = [wm, at].filter(Boolean).join(' · ');
    return `<button class="dr" data-dev="${esc(d.mac)}" aria-label="${lb}, ${d.band} GHz, ${d.sig ? d.sig + ' dBm, ' : ''}${w}. Open in Devices.">
      <span class="nm"><span class="ic">${devIcon(d, 16)}</span><span class="nmt"><b>${lb}</b>${d.me ? '<i class="you">You</i>' : ''}${tag}</span></span>
      ${tag}
      <span class="sg"><span class="bar"><b style="width:${d.sig ? sigPos(d.sig) * 100 : 0}%;background:var(--${k});${d.sig ? '' : 'min-width:0'}"></b></span><span class="n">${d.sig ? `${dbm(d.sig)} <span class="u">dBm</span>` : '—'}</span><span class="w">${d.sig ? SI(k).replace('class="si"', 'class="si" style="width:12px;height:12px"') : ''}${w}</span></span>
      <span class="lk" data-tip="The rate the router is sending to this device at${lkSub ? ' · ' + esc(lkSub) : ''}">${d.tx_bps ? `${Math.round(d.tx_bps / 1e6)} <span class="u">Mbps</span>` : '—'}${lkSub ? `<small class="u" style="display:block">${esc(lkSub)}</small>` : ''}</span>
      <span class="rtc"><span class="bar"><b style="width:${Math.min(100, rt / 35 * 100)}%;background:var(--${rk});${rt ? '' : 'min-width:0'}"></b></span><span class="n${rt ? '' : ' idle'}">${rt ? rt.toFixed(1) + '%' : '0%'}</span></span>
      <span class="rt"><span class="dn">${DN}${rate(d.down_bps)}</span><span class="up">${UP}${rate(d.up_bps)}</span></span>
      <span class="ex">${d.tx_bps ? `${Math.round(d.tx_bps / 1e6)} Mbps link · ` : ''}${wm ? `${esc(wm)} · ` : ''}${at ? `${esc(at)} · ` : ''}${rt ? rt.toFixed(1) + '% resent' : 'no retries'}</span></button>`; }).join('') || `<span class="note" style="padding:var(--s3) 0">Nothing is connected on ${S.rband === 'all' ? 'Wi-Fi' : S.rband + ' GHz'}.</span>`));
}
function drawRadios() { drawRadioBands(); drawRadioCov(); drawRadioDevs(); }
let seenFlows = null;
const FLOWS_UI = { q: '', proto: 'all', vpnOnly: false, paused: false, snap: null };
function vpnMacSet() {
  const s = new Set();
  const vd = window.JSP_VPN && window.JSP_VPN._state && window.JSP_VPN._state.data;
  if (vd && Array.isArray(vd.tunnels)) vd.tunnels.forEach(t => (t.devices || []).forEach(m => s.add(String(m).toLowerCase())));
  return s;
}
function drawFlows() {
  if (!D.has('flows')) { $('log').innerHTML = `<tr><td colspan="6" class="dim">${esc(D.why('flows'))}</td></tr>`; return; }
  const src = FLOWS_UI.paused && FLOWS_UI.snap ? FLOWS_UI.snap : D.feed.slice().reverse();
  if (!FLOWS_UI.paused) FLOWS_UI.snap = src;
  const ip2 = {}, now = new Set(), fb = D.has('flow_bytes'); D.devices.forEach(d => { if (d.ip) ip2[d.ip] = d; });
  const q = FLOWS_UI.q.trim().toLowerCase(), proto = FLOWS_UI.proto, vset = FLOWS_UI.vpnOnly ? vpnMacSet() : null;
  const f = src.filter(r => {
    const d = ip2[r[1]];
    if (proto !== 'all' && String(r[3] || '').toLowerCase() !== proto) return false;
    if (vset && (!d || !vset.has(String(d.mac || '').toLowerCase()))) return false;
    if (q) {
      const hay = `${d ? d._c.label : ''} ${r[1] || ''} ${r[2] || ''} ${r[3] || ''} ${r[4] || ''}`.toLowerCase();
      if (!hay.includes(q)) return false;
    }
    return true;
  });
  $('flowData').dataset.tip = fb ? '' : D.why('flow_bytes'); if (fb) $('flowData').removeAttribute('tabindex'); else $('flowData').tabIndex = 0;
  $('log').innerHTML = f.map(r => { const d = ip2[r[1]], k = r.join('|'); now.add(k);
    return `<tr class="${seenFlows && !seenFlows.has(k) ? 'new' : ''}"><td class="dim nowrap">${clock(r[0])}</td><td class="nowrap">${d ? `<button class="linkbtn" data-dev="${esc(d.mac)}"><span class="inl">${devIcon(d, 14)}${esc(d._c.label)}</span></button>` : esc(r[1])}</td><td class="brk">${esc(r[2])}</td><td><span class="tag">${esc(r[3]).toUpperCase()}</span></td><td class="r muted">${esc(r[4])}</td><td class="r nowrap">${fb && num(r[5]) ? bytes(r[5]) : '<span class="dim">—</span>'}</td></tr>`; }).join('')
    || '<tr><td colspan="6" class="dim">No matching connections.</td></tr>';
  $('log').closest('table').classList.toggle('nodata', !(fb && f.some(r => num(r[5]))));
  seenFlows = now;
}
/* ---------- Logs: Events (newest 200, MACs in the text shown as device names) as a filtered list ---------- */
const LG = { f: 'all', q: '', pane: 'day', key: '' };
const isCrash = e => e.who === 'router' && e.kind === 'crash';
const FILTERS = [['all', 'All', () => true], ['crash', 'Crashes', e => e.kind === 'crash'], ['warn', 'Warnings', e => e.kind === 'warn'],
  ['router', 'Router', e => e.who === 'router' && e.kind !== 'crash'], ['conn', 'Joins and leaves', e => e.kind === 'join' || e.kind === 'leave' || e.kind === 'ip']];
const KIND = { crash: ['drop', 'Crash', 'red'], warn: ['slow', 'Warning', 'yel'], reboot: ['off', 'Restart', ''], ssh: ['slow', 'SSH', 'red'], fw: ['slow', 'Firmware', 'red'], wan: ['drop', '', ''] };
const KSR = { join: 'Joined', leave: 'Left', ip: 'Address', wan: 'Outage' };
const names = t => String(t).replace(/\b([0-9a-f]{2}:){5}[0-9a-f]{2}\b/gi, m => (D.byMac[m.toLowerCase()] || {})._c?.label || m);
const whoName = e => e.who === 'router' ? (D.router.model || 'Router') : D.byMac[e.who] ? D.byMac[e.who]._c.label : e.who;
/* a crash entry reads "<what happened>. Kernel crash in <where>[, function <fn>]. [Just before: <what the Wi-Fi was doing>.]" (collector.lua);
   each part gets its own line, and anything that does not parse is shown as written */
function crashParts(text) {
  const m = /^(.*?\.)\s+(.*)$/.exec(text), head = m ? m[1] : text; let rest = m ? m[2] : '';
  const c = /(?:Kernel )?crash in (?:the )?(.+?)(?:, function ([\w.]+))?\.(?:\s|$)/i.exec(rest), jb = /Just before: (.+?)\.?$/i.exec(rest);
  if (jb) rest = rest.replace(jb[0], ''); if (c) rest = rest.replace(c[0], '');
  return { head, where: c && c[1], fn: c && c[2], before: jb && jb[1], rest: rest.trim() };
}
const evList = () => D.events.slice().reverse().slice(0, 200);
const evShown = () => { const f = FILTERS.find(x => x[0] === LG.f)[2], s = LG.q.trim().toLowerCase();
  return evList().filter(e => f(e) && (!s || (whoName(e) + ' ' + names(e.text) + ' ' + ((KIND[e.kind] || [])[1] || '')).toLowerCase().includes(s))); };
function setPane(p) { LG.pane = p; $('lg2').dataset.pane = p; document.querySelectorAll('#v-logs .ptabs button').forEach(b => { const on = b.dataset.pane === p; b.classList.toggle('on', on); b.setAttribute('aria-selected', on); }); }
function drawEvents() {
  const lf = window.LK && window.LK.logsFilter;   // set by Home's crash links: open on that filter, once
  if (lf) { window.LK.logsFilter = null; if (FILTERS.some(f => f[0] === lf)) { LG.f = lf; LG.q = $('eQ').value = ''; setPane('ev'); } }
  const all = evList(), ev = evShown(), c24 = crashList().length;   // the Crashes chip counts the last 24 h, the same number Home shows
  put('eChips', FILTERS.map(([k, l, f]) => { const n = k === 'crash' ? c24 : all.filter(f).length, has = n || (k === 'crash' && all.some(f));
    return `<button class="chip${LG.f === k ? ' on' : ''}${has ? '' : ' z'}" data-f="${k}" aria-pressed="${LG.f === k}"${k === 'crash' ? ' data-tip="The number is crashes in the last 24 h. The list shows every crash still in the log."' : ''}>${k === 'crash' && n ? SI('drop') : ''}${l}<span class="n">${n}</span></button>`; }).join(''));
  put('eNote', ev.length === all.length ? 'newest first' : `${ev.length} of ${all.length}`);
  put('tabN', c24 ? `<span class="n">${SI('drop')}${c24}</span>` : '');
  let h = '', day = '';
  ev.forEach(e => { const dt = new Date(e.ts * 1000), k = dkey(dt), K = KIND[e.kind] || [], d = D.byMac[e.who];
    if (k !== day) { day = k; h += `<div class="evd" role="heading" aria-level="3"><b>${esc(dayName(k))}</b><span>${plural(ev.filter(x => dkey(new Date(x.ts * 1000)) === k).length, 'event')}</span></div>`; }
    const g = K[0] ? SI(K[0]) : `<span class="kd ${esc(e.kind)}"><i></i></span>`, sr = `<span class="sr">${esc(K[1] || KSR[e.kind] || 'Event')}: </span>`;
    const who = e.who === 'router' ? `${svgI('gw', 14)}<span>${esc(D.router.model || 'Router')}</span>` : d ? `${devIcon(d, 14)}<button class="sen" data-dev="${esc(e.who)}">${esc(d._c.label)}</button>` : `<span class="mono sen" style="font-weight:400">${esc(e.who)}</span>`;
    const tag = K[1] ? `<span class="tagx ${K[2]}" aria-hidden="true">${K[1]}</span>` : '';
    let body;
    if (e.kind === 'crash') { const p = crashParts(names(e.text));
      body = `<div class="msg">${sr}${tag}${esc(p.head)}${p.rest ? ' ' + esc(p.rest) : ''}</div><dl class="why"><dt>Cause</dt><dd>${p.where ? esc(p.where[0].toUpperCase() + p.where.slice(1)) : '<span class="dim">Not recorded</span>'}</dd>${p.fn ? `<dt>Function</dt><dd class="mono">${esc(p.fn)}</dd>` : ''}${p.before ? `<dt>Just before</dt><dd class="sen">${esc(p.before)}</dd>` : ''}</dl>
        <button class="btn2 ghost" data-copy="${e.ts}">Copy details</button>`;
    } else body = `<div class="msg">${sr}${tag}${esc(names(e.text))}</div>`;
    h += `<div class="ev${e.kind === 'crash' ? ' crash' : ''}">${g}<time datetime="${dt.toISOString()}" tabindex="0" data-tip="${esc(dt.toLocaleString())}, ${ago(e.ts)}">${clk(e.ts)}</time><div class="bd"><div class="who">${who}</div>${body}</div></div>`; });
  const fl = FILTERS.find(x => x[0] === LG.f)[1].toLowerCase();
  const none = !all.length ? 'Events appear as devices join, leave, or have trouble.' : LG.q.trim() ? `Nothing matches "${LG.q.trim()}"${LG.f === 'all' ? '' : ' in ' + fl}.` : `No ${fl} in the last ${plural(all.length, 'event')}.`;
  put('eList', h || `<div class="nod"><span class="note">${esc(none)}</span></div>`);
  const key = LG.f + '|' + LG.q; if (key !== LG.key) { LG.key = key; $('eList').scrollTop = 0; }   // a new filter starts at the top; a refresh keeps your place
}
const evText = e => `${new Date(e.ts * 1000).toLocaleString()}  ${whoName(e)}  ${names(e.text)}`;
function evDownload() {
  const ev = evShown();
  downloadCSV(`jiospidown-events-${dkey(new Date())}.csv`, ['time', 'device', 'mac', 'kind', 'text'], ev.map(e => [new Date(e.ts * 1000).toISOString(), whoName(e), e.who, e.kind, names(e.text)]));
  toast(`Exported ${plural(ev.length, 'event')} to CSV`);
}
/* ---------- Logs: daily usage (the day files on the router) ---------- */
const DAYC = {};
let dayPick = null, dayBusy = false;
const dayName = d => { const t = new Date(), y = new Date(t - 864e5);
  return d === dkey(t) ? 'Today' : d === dkey(y) ? 'Yesterday' : new Date(d + 'T00:00').toLocaleDateString(undefined, { weekday: 'short', day: 'numeric', month: 'short' }); };
const ARW = { dn: '<svg viewBox="0 0 24 24" aria-hidden="true" style="stroke:var(--cat-1)"><path d="M12 4v15M5.5 13l6.5 6.5 6.5-6.5"/></svg>', up: '<svg viewBox="0 0 24 24" aria-hidden="true" style="stroke:var(--cat-2)"><path d="M12 20V5M5.5 11 12 4.5l6.5 6.5"/></svg>' };
const setDay = d => { dayPick = d; $('dTbl').scrollTop = 0; drawDays(); };
async function drawDays() {
  const days = D.days.slice().reverse();
  if (!dayPick || !days.includes(dayPick)) dayPick = days[0] || null;
  const i = days.indexOf(dayPick); $('dPrev').disabled = i < 0 || i >= days.length - 1; $('dNext').disabled = i <= 0;
  put('dPickT', esc(dayPick ? dayName(dayPick) : 'No days yet'));
  const show = (note, tip, sum, rows) => { const n = $('dNote'); put(n, esc(note)); if (tip) { n.dataset.tip = tip; n.tabIndex = 0; } else { delete n.dataset.tip; n.removeAttribute('tabindex'); } put('dSum', sum); $('dSum').hidden = !sum; put('dTbl', rows); };
  const empty = t => `<div class="full"><div class="nod"><span class="note">${esc(t)}</span></div></div>`;
  if (!dayPick) return show('', '', '', empty('No history yet. The first day shows up after jiospidown has run for a while.'));
  let j = DAYC[dayPick];
  if (!j || (dayPick === days[0] && Date.now() - j._at > 6e4)) {
    if (dayBusy) return; dayBusy = true; const want = dayPick;
    try { const r = await call('x', 'day', null, { date: want }); r._at = Date.now(); DAYC[want] = r; }
    catch (f) { if (f.kind !== 'auth' && !DAYC[want]) DAYC[want] = { _at: Date.now(), _err: f.code === 'no data for that day' ? (want === days[0] ? 'Nothing saved for today yet. The router writes it every 30 minutes.' : 'No usage was saved for this day.') : 'Could not load this day. Try again in a moment.' }; }
    dayBusy = false; if (S.view !== 'logs') return; if (want !== dayPick) return drawDays(); j = DAYC[want]; if (!j) return;
  }
  if (j._err) return show('', '', '', empty(j._err));
  const devs = Object.entries(j.dev || {}).filter(([, x]) => x && (x.b > 0 || x.q > 0)).sort((a, b) => (b[1].b || 0) - (a[1].b || 0));
  const top = (o, n) => Object.entries(o && !Array.isArray(o) ? o : {}).filter(([k]) => k !== '(other)').sort((a, b) => b[1] - a[1]).slice(0, n);
  const sum = `<div class="xstat"><div class="k">${ARW.dn}Downloaded</div><div class="xbig">${bytes(j.rx || 0)}</div></div>
    <div class="xstat"><div class="k">${ARW.up}Uploaded</div><div class="xbig">${bytes(j.tx || 0)}</div></div>
    <div class="xstat"><div class="k">DNS lookups</div><div class="xbig">${(j.dns || 0).toLocaleString()}</div></div>`;
  const max = Math.max(1, ...devs.map(([, x]) => x.b || 0)), all = devs.reduce((s, [, x]) => s + (x.b || 0), 0) || 1;
  let rows = `<div class="hd" role="row"><span role="columnheader">Device</span><span class="dv" role="columnheader">Data</span><span role="columnheader" tabindex="0" data-tip="The apps each device looked up most, by DNS lookups.">Apps</span><span role="columnheader" tabindex="0" data-tip="${D.sites ? 'The sites each device looked up most.' : 'Per-device site lists are off, so sites are not kept per device.'}">Top sites</span></div>`
    + (devs.map(([mac, x]) => { const d = D.byMac[mac], b = x.b || 0, pc = Math.round(b / all * 100);
      const who = d ? `<span class="dvt" aria-hidden="true">${devIcon(d, 16)}</span><button class="nm sen" data-dev="${esc(mac)}">${esc(d._c.label)}</button>` : `<span class="dvt" aria-hidden="true">${svgI('unknown', 16)}</span><span class="nm mono sen" style="font-weight:400">${esc(mac)}</span>`;
      const apps = top(x.app, 4).map(([n, c]) => `<span tabindex="0" data-tip="<b>${esc(esc(n))}</b>: ${c.toLocaleString()} lookups">${appTile(n, 12, 'mini')}<span class="an">${esc(n)}</span></span>`).join('');
      const st = top(x.dom, 4), sites = st.map(([k]) => esc(k)).join(', ');
      return `<div role="row">${who}<span class="bar" role="img" aria-label="${pc}% of the day's device data" data-tip="${pc}% of the data devices used that day"><b style="width:${(b / max * 100).toFixed(1)}%"></b></span><span class="v">${bytes(b)}</span>
        <div class="dapps">${apps || '<span class="dim dash">—</span>'}</div>${sites ? `<span class="dsites sen" tabindex="0" data-tip="${st.map(([k, c]) => `${esc(esc(k))}: ${c.toLocaleString()} lookups`).join('<br>')}">${sites}</span>` : '<span class="dsites dim dash">—</span>'}</div>`; }).join('')
      || empty('No device traffic recorded for this day.'));
  const noSites = devs.length && !devs.some(([, x]) => top(x.dom, 1).length);   // site lists off (or none that day): no column of dashes
  $('dTbl').classList.toggle('nosites', !!noSites);
  if (noSites && !sitesOn()) rows += empty('Top sites show here when per-device site lists are on in Settings.');
  show(plural(devs.length, 'device'), dayPick === days[0] ? 'Today updates every 30 minutes. The router keeps the last 30 days.' : 'The router keeps the last 30 days.', sum, rows);
}
const sshTxt = g => !g ? 'Not checked yet' : g.ok === false
  ? (g.iface && g.iface !== 'LAN' ? `Switched off (${g.iface}). jiospidown is switching it back on.` : 'Not answering on port 22. jiospidown restarts it after 2 minutes.')
  : `On for the LAN, port ${g.port || 22}${g.listening ? ', answering' : ''}. Checked ${ago(g.checked)}.`;
function drawTheme() { const dark = root.dataset.theme === 'dark'; document.querySelectorAll('#thSeg button').forEach(b => b.setAttribute('aria-pressed', (b.dataset.th === 'dark') === dark)); }
const sitesPend = { on: null, at: 0 };   // the switch shows the new state until the router reports it
const sitesOn = () => { if (sitesPend.on != null && (D.sites === sitesPend.on || Date.now() - sitesPend.at > 20000)) sitesPend.on = null; return sitesPend.on ?? D.sites; };
async function setSites(on) {
  sitesPend.on = on; sitesPend.at = Date.now(); drawSettings();
  try { await call('x', 'features', { per_device_domains: on }); toast(on ? 'Per-device site lists turned on' : 'Per-device site lists turned off. App totals are still kept.'); }
  catch (f) { sitesPend.on = null; const t = say(f, { op: "This router can't change that from the dashboard yet. Set features.per_device_domains in /etc/config/jiospidown." }); if (t) toast(f.code === 'op' ? t : `Couldn't change it. ${t}`, 'bad'); }
  drawSettings();
}
function drawJio() {
  const box = $('sJioC'), el = $('sJio'), j = D.jio;
  if (!box || !el) return;
  if (!j || (!j.wan && !j.dot && !j.storage && !j.homelab)) { box.hidden = true; return; }
  box.hidden = false;
  let rows = '';
  const w = j.wan;
  if (w) {
    const bits = [];
    if (w.vlan) bits.push(`VLAN ${w.vlan}`);
    if (w.clat && w.clat.present) bits.push(`464XLAT ${w.clat.up ? 'up' : 'down'}`);
    if (w.ipv6_pd) bits.push(`PD ${w.ipv6_pd}`);
    if (bits.length) rows += sRow('WAN link', `<span class="sen">${esc(bits.join(' · '))}</span>`, w.ifname ? `Interface ${w.ifname}` : '', 'jwan');
    const o = w.offload || {};
    const olbl = o.wed ? 'Flow + WED offload' : o.hardware ? 'Hardware flow offload' : o.software ? 'Software flow offload' : 'Off';
    rows += sRow('Offload', sSt(o.wed || o.hardware || o.software ? 'ok' : 'off', esc(olbl + (o.nlbwmon ? ' · nlbwmon' : ''))), '', 'joff');
  }
  const dt = j.dot;
  if (dt && dt.installed) {
    const sel = `<select id="dotPreset" aria-label="Encrypted DNS provider" class="xin" style="width:auto;padding:2px 6px;height:auto">${
      [['cloudflare', 'Cloudflare (1.1.1.1)'], ['quad9', 'Quad9 (9.9.9.9)'], ['quad9_unfiltered', 'Quad9 Unfiltered'], ['adguard', 'AdGuard Public'], ['custom', 'Custom DoT']]
        .filter(([v]) => v !== 'custom' || dt.preset === 'custom')
        .map(([v, lbl]) => `<option value="${v}"${dt.preset === v ? ' selected' : ''}>${lbl}</option>`).join('')
    }</select>`;
    const rWarn = Array.isArray(dt.retired_warnings) && dt.retired_warnings.length ? ` · Retired resolver detected` : '';
    rows += sRow('Encrypted DNS (DoT)', `${sSt(dt.running ? 'ok' : 'drop', dt.running ? 'Stubby running' : 'Stopped')} ${sel}`, (dt.auth_host ? `TLS: ${esc(dt.auth_host)}` : '') + rWarn, 'jdot');
  }
  const st = j.storage;
  if (st) {
    if (st.usb_mounts && st.usb_mounts.length) {
      const free = st.usb_mounts.reduce((a, m) => a + (num(m.free_bytes) ? m.free_bytes : 0), 0);
      rows += sRow('USB storage', `<span>${plural(st.usb_mounts.length, 'mount')}, ${bytes(free)} free${st.db_on_usb ? ' · History DB' : ''}</span>`, st.usb_mounts.map(m => m.path).join(', '), 'jusb');
    }
    if (st.smb) rows += sRow('File sharing', sSt(st.smb.running ? 'ok' : 'off', `${esc(st.smb.kind || 'SMB')} · ${plural(st.smb.shares || 0, 'share')}`), '', 'jsmb');
    if (st.dlna) {
      const url = `${location.protocol}//${location.hostname}:${st.dlna.port || 8200}/`;
      rows += sRow('Media server', `${sSt(st.dlna.running ? 'ok' : 'off', esc(st.dlna.name || 'MiniDLNA'))} <a href="${esc(url)}" target="_blank" rel="noopener">:${st.dlna.port || 8200} ↗</a>`, '', 'jdlna');
    }
  }
  const hl = j.homelab;
  if (hl) {
    if (hl.voice) rows += sRow('SIP Voice', sSt(hl.voice.running ? 'ok' : 'off', hl.voice.running ? `Active${hl.voice.sip_port ? ' :' + hl.voice.sip_port : ''}` : 'Stopped'), '', 'jvoice');
    if (hl.printer) rows += sRow('USB printer', sSt(hl.printer.running ? 'ok' : 'off', hl.printer.running ? `Port ${hl.printer.port || 9100}` : 'Stopped'), '', 'jprt');
    if (hl.tunnels && hl.tunnels.length) rows += sRow('Tunnels', `<span>${hl.tunnels.map(t => `${esc(t.ifname)} (${t.up ? 'up' : 'down'})`).join(', ')}</span>`, '', 'jtun');
  }
  put(el, rows);
}
const TOOLS = { st: null, zp: null, rt: null, at: 0, timer: 0 };
async function loadTools() {
  TOOLS.at = Date.now();
  try {
    const [st, zp, rt] = await Promise.all([
      call('x', 'speedtest_status').catch(() => null),
      call('x', 'zapret_status').catch(() => null),
      call('x', 'tools_status').catch(() => null),
    ]);
    if (st) TOOLS.st = st;
    if (zp) TOOLS.zp = zp;
    if (rt) TOOLS.rt = rt;
    drawTools();
    const busyRun = (st && st.live && st.live.state === 'running') || (zp && zp.find && zp.find.state === 'running');
    if (busyRun && S.view === 'settings' && !TOOLS.timer) {
      TOOLS.timer = setTimeout(() => { TOOLS.timer = 0; loadTools(); }, 1500);
    }
  } catch (e) {}
}
function drawNas() {
  const el = $('sNasBody'), note = $('sNasNote');
  if (!el) return;
  const nas = TOOLS.rt && TOOLS.rt.nas;
  if (!nas) {
    put(el, '<div><span class="k">External storage</span><span class="v muted">' + (TOOLS.rt && TOOLS.rt.unsupported ? 'Requires router root' : 'No USB NAS telemetry yet') + '</span></div>');
    return;
  }
  const drives = nas.drives || [];
  if (note) note.textContent = drives.length ? `${plural(drives.length, 'drive')} mounted` : 'No USB drives mounted';
  let h = '';
  if (drives.length) {
    h += drives.map(d => {
      const pct = d.used_pct != null ? d.used_pct : (d.total_bytes ? Math.round((d.total_bytes - (d.free_bytes || 0)) * 100 / d.total_bytes) : null);
      const bCls = pct >= 90 ? 'bad' : pct >= 75 ? 'st-warn' : '';
      const sp = d.usb_speed_mbps ? (d.usb_speed_mbps >= 5000 ? `USB 3.0 (${(d.usb_speed_mbps / 1000).toFixed(0)} Gbps)` : `USB 2.0 (${d.usb_speed_mbps} Mbps)`) : '';
      const sm = d.smart;
      const smOk = sm && (sm.health === 'PASSED' || sm.passed === true);
      const smFail = sm && (sm.health === 'FAIL' || sm.passed === false);
      const smTxt = sm ? `${smFail ? 'SMART WARN' : smOk ? 'SMART OK' : 'SMART'}${sm.temp_c != null ? ` · ${sm.temp_c}°C` : ''}` : '';
      return `<div class="nas-drv">
        <div class="nas-top"><b>${esc(d.model || d.mount)} <span class="note sen">${esc(d.mount)}</span></b><span style="display:inline-flex;gap:6px;flex-wrap:wrap">${sp ? `<span class="nas-badge ${d.usb_speed_mbps >= 5000 ? 'ok' : 'st-warn'}">${esc(sp)}</span>` : ''}${smTxt ? `<span class="nas-badge ${smFail ? 'st-warn' : 'ok'}">${esc(smTxt)}</span>` : ''}</span></div>
        ${pct != null ? `<div class="nas-bar"><b class="${bCls}" style="width:${Math.max(2, Math.min(100, pct))}%"></b></div>` : ''}
        <div class="note">${esc(d.fstype || '')}${d.readonly ? ' · Read-only' : ''}${d.free_bytes != null ? ` · ${bytes(d.free_bytes)} free` : ''}${d.total_bytes != null ? ` of ${bytes(d.total_bytes)}` : ''}</div>
      </div>`;
    }).join('');
  } else {
    h += '<div><span class="k">USB drives</span><span class="v muted">None mounted under /mnt</span></div>';
  }
  if (nas.smb) {
    const cls = nas.smb.clients || [];
    h += sRow('SMB file server', `${sSt(nas.smb.running ? 'ok' : 'off', esc(nas.smb.pkg || 'SMB'))} <button class="btn2 ghost vsm" data-share="${esc(nas.smb.pkg)}" data-on="${!nas.smb.running}">${nas.smb.running ? 'Stop' : 'Start'}</button>`, cls.length ? `${plural(cls.length, 'client')}: ${cls.map(c => esc(typeof c === 'string' ? c : (c.ip || c.user || c.machine))).join(', ')}` : 'No active SMB clients', 'j_nas_smb');
  }
  if (nas.minidlna) {
    const c = nas.minidlna.counts || {};
    const cntTxt = (c.video || c.audio || c.image) ? `${c.video || 0} videos · ${c.audio || 0} audio · ${c.image || 0} photos` : 'Media library ready';
    const url = `${location.protocol}//${location.hostname}:${nas.minidlna.port || 8200}/`;
    h += sRow('MiniDLNA media', `<span class="nas-acts">${sSt(nas.minidlna.running ? 'ok' : 'off', esc(nas.minidlna.name || 'DLNA'))}${nas.minidlna.running ? `<button class="btn2 ghost vsm" id="dlnaRescan">Rescan</button><a class="btn2 ghost vsm" href="${esc(url)}" target="_blank" rel="noopener">Open ↗</a>` : ''}</span>`, cntTxt, 'j_nas_dlna');
  }
  put(el, h);
}
function drawTools() {
  drawNas();
  const el = $('sToolsBody');
  if (!el) return;
  if (Date.now() - TOOLS.at > 15000) loadTools();
  const st = TOOLS.st, zp = TOOLS.zp, rt = TOOLS.rt;
  let rows = '';
  if (st && st.unsupported) {
    rows += sRow('Router speedtest', sSt('off', 'Requires router root'), st.reason || 'Install JioSpidown on the router for Ookla CLI speedtests.', 'j_st');
  } else if (st) {
    const lv = st.live, ls = st.last;
    const busy = lv && lv.state === 'running';
    const desc = busy ? `${lv.phase || 'testing'}… ${lv.down_mbps ? `↓ ${lv.down_mbps} Mbps` : ''} ${lv.up_mbps ? `↑ ${lv.up_mbps} Mbps` : ''}`
      : ls ? `↓ ${ls.down_mbps ?? '—'} Mbps · ↑ ${ls.up_mbps ?? '—'} Mbps · ${ls.ping_ms ?? '—'} ms (${ls.jitter_ms ?? '—'} ms jitter)`
      : 'No test run on router yet';
    const sqmCap = st.sqm && st.sqm.enabled && st.sqm.down_mbps ? `SQM cap ${st.sqm.down_mbps} / ${st.sqm.up_mbps || '?'} Mbps` : (ls && ls.server ? ls.server : '');
    rows += sRow('Router speedtest', `${busy ? 'Running…' : `<button class="btn2 ghost" id="stRun">Run test</button>`}`, `${esc(desc)}${sqmCap ? ' · ' + esc(sqmCap) : ''}`, 'j_st');
  } else {
    rows += sRow('Router speedtest', '<button class="btn2 ghost" id="stRun">Run test</button>', 'Userspace multi-stream Ookla test', 'j_st');
  }
  if (zp && zp.unsupported) {
    rows += sRow('Zapret DPI bypass', sSt('off', 'Requires router root'), zp.reason || 'Kernel nfqueue / fw4 bypass runs on router firmware.', 'j_zp');
  } else if (zp) {
    const opts = (zp.strategies || []).map(x => `<option value="${x.idx}"${x.idx === zp.strategy_idx ? ' selected' : ''}>${esc(x.name)}</option>`).join('');
    const findBusy = zp.find && zp.find.state === 'running';
    const stTxt = !zp.installed ? sSt('off', 'nfqws not installed') : zp.running ? sSt('ok', 'Bypass active') : sSt('off', 'Off');
    const ctl = `${stTxt}${zp.installed ? ` <label class="sw"><input type="checkbox" id="zpOn"${zp.enabled ? ' checked' : ''}><i aria-hidden="true"></i></label>` : ''}`;
    rows += sRow('Zapret DPI bypass', ctl, zp.installed ? 'SNI desync with flow offload bypass for packets 1–12' : 'Install zapret / nfqws to enable SNI desync with flow offload bypass.', 'j_zp');
    if (zp.installed) {
      rows += sRow('DPI strategy', `<span style="display:inline-flex;flex-wrap:wrap;gap:6px;align-items:center;justify-content:flex-end"><select id="zpStrat" class="xin" style="width:auto;max-width:210px;height:32px;padding:2px 8px">${opts}</select><button class="btn2 ghost" id="zpFind"${findBusy ? ' disabled' : ''}>${findBusy ? `Testing ${zp.find.step}/${zp.find.total}…` : 'Find best'}</button></span>`, 'Auto-probe tests strategies without dropping hardware offload.', 'j_zps');
    }
  }
  if (rt && !rt.unsupported) {
    const mtu = rt.mtu;
    rows += sRow('Path MTU probe', `<button class="btn2 ghost" id="mtuProbe">Probe MTU</button>`, mtu ? `Measured ${mtu.mtu} bytes (MSS ${mtu.mss})` : 'Check PPPoE / tunnel fragmentation', 'j_mtu');
    if (rt.leds && rt.leds.length) {
      const anyOn = rt.leds.some(l => (l.brightness || 0) > 0 || l.trigger === 'default-on');
      rows += sRow('Router LEDs', `<span class="seg2" role="group" aria-label="LED mode"><button data-led="on" aria-pressed="${anyOn}">On</button><button data-led="dim" aria-pressed="false">Dim</button><button data-led="off" aria-pressed="${!anyOn}">Off</button></span>`, `${rt.leds.length} platform LED${rt.leds.length > 1 ? 's' : ''}`, 'j_led');
    }
    const cx = rt.coexistence || {};
    if (cx.wan_dad != null || (cx.mwan3 && cx.mwan3.present)) {
      const dadOff = cx.wan_dad === '0';
      const mwWarn = cx.mwan3 && cx.mwan3.tailscale_conflict ? `mwan3 mask ${cx.mwan3.mmx_mask} conflicts with Tailscale (use 0x0F00)` : (cx.mwan3 && cx.mwan3.present ? 'mwan3 mask OK' : '');
      rows += sRow('WAN IPv6 & Multi-WAN', `${cx.wan_dad != null ? `<button class="btn2 ghost" id="dadToggle">${dadOff ? 'accept_dad=0' : 'Set accept_dad=0'}</button>` : 'OK'}`, mwWarn || 'Prevents upstream ONT DAD failures on IPv6 WAN', 'j_cx');
    }
    const sh = rt.shares || {};
    if (sh.smb || sh.minidlna) {
      const btns = [];
      if (sh.smb) btns.push(`<button class="btn2 ghost" data-share="${esc(sh.smb.pkg)}" data-on="${!sh.smb.running}">${esc(sh.smb.pkg)}: ${sh.smb.running ? 'Stop' : 'Start'}</button>`);
      if (sh.minidlna) btns.push(`<button class="btn2 ghost" data-share="minidlna" data-on="${!sh.minidlna.running}">MiniDLNA: ${sh.minidlna.running ? 'Stop' : 'Start'}</button>`);
      rows += sRow('Local sharing', `<span style="display:inline-flex;flex-wrap:wrap;gap:6px">${btns.join('')}</span>`, 'Control USB SMB & DLNA services', 'j_sh');
    }
    const pc = rt.parental || [];
    const pcBtns = pc.map(r => `<button class="btn2 ghost" data-pcdel="${esc(r.mac)}" title="Remove schedule">${esc(r.name || r.mac)} ${esc(r.start)}–${esc(r.stop)} ×</button>`).join('');
    const pcTip = pc.length ? `${pc.length} scheduled bedtime rule${pc.length > 1 ? 's' : ''} active (click rule to remove)` : 'No scheduled bedtime rules.';
    rows += sRow('Parental schedules', `<span style="display:inline-flex;flex-wrap:wrap;gap:6px;justify-content:flex-end">${pcBtns}<button class="btn2 ghost" id="pcAdd">Add rule</button></span>`, pcTip, 'j_pc');
  } else if (rt && rt.unsupported) {
    rows += sRow('Hardware & schedules', sSt('off', 'Requires router root'), rt.reason || 'MTU probe, LEDs, port caps & parental schedules require router root.', 'j_rt');
  }
  put(el, rows || '<div><span class="k">Loading…</span><span class="v"></span></div>');
}
function drawAuthSummary() {
  if (!$('authCur')) return;
  $('authCur').textContent = AUTH.mode === 'router'
    ? 'Router login (OpenWrt)'
    : AUTH.has_user ? `Dashboard login (${AUTH.username})` : 'Dashboard access key';
}
function drawSettings() {
  drawAdSettings(); drawTheme(); drawJio(); drawTools(); drawAuthSummary(); loadAuthInfo().then(drawAuthSummary); if (window.JSP_REMOTE) window.JSP_REMOTE.summary(); if (window.JSP_UPDATE) window.JSP_UPDATE.draw(); if (window.JSP_NETGUARD) window.JSP_NETGUARD.draw();
  const r = D.router, g = ssh(), down = g && g.ok === false, s = D.sync, bad = s && s.on && s.err, log = D.has('dns'), son = sitesOn();
  const sh = !g ? ['off', 'Not checked yet', ''] : down ? ['drop', g.iface && g.iface !== 'LAN' ? 'Switched off' : 'Not answering', '']
    : ['ok', `On for the LAN, port ${g.port || 22}${g.listening ? ', answering' : ''}`, `Checked ${ago(g.checked)}.`];
  put('sKv', sRow('Model', `<span>${esc(r.model || '—')}</span>`) + sRow('Chip', `<span>${esc(r.soc || '—')}</span>`) + sRow('Firmware', `<span>${esc(r.firmware || '—')}</span>`)
    + sRow('Uptime', `<span>${durH(r.uptime_s || 0)}</span>`) + (g ? sRow('SSH', sSt(sh[0], esc(sh[1])), esc(sh[2]), 'ssh') : ''));
  put('sWarn', down ? `<div class="inset xr" role="status">${SI('drop')}<div><b><span class="sr">Problem: </span>SSH is down</b><small class="q">${esc(sshTxt(g))}</small></div></div>` : '');
  $('sWarn').hidden = !down;
  const hr = healthRows(r);
  put('sBars', [hr.cpu, hr.mem, ...hr.store, hr.conn].map(({ sk: k, v, p, tip }, i) => { const val = esc(v) + (i || v === '—' ? '' : ' busy' + (num(r.load1) ? ', load ' + r.load1.toFixed(2) : ''));
    return `<div${tip ? ` tabindex="0" data-k="r${i}" data-tip="${tip}"` : ''}><span class="k">${k}</span><span class="v">${val}</span><span class="bar" role="img" aria-label="${k} ${p == null ? 'unknown' : Math.round(p) + '%'}"><b style="width:${p == null ? 0 : Math.max(1, p)}%" class="${p >= 90 ? 'r' : p >= 75 ? 'y' : ''}"></b></span></div>`; }).join(''));
  const sitesTip = 'Keeps the list of sites each device looked up (Devices → Talks to, Logs → Top sites). Anyone with the dashboard key can read them. Off keeps only app totals.';
  put('sData', sRow('DNS logging', sSt(log ? 'ok' : 'off', log ? 'On' : 'Off'), log ? 'The router notes which apps and sites devices look up. App stats come from this.' : esc(D.why('dns')), 'dns')
    + `<div><span class="k" tabindex="0" data-k="sites" data-tip="${sitesTip}">Per-device site lists</span><span class="v"><span class="${log ? 'swst' : ''}${son && log ? '' : ' dimv'}">${!log ? 'Needs DNS logging' : son ? 'On' : 'Off'}</span><label class="sw"><input type="checkbox" id="sitesOn" role="switch" aria-label="Per-device site lists"${son ? ' checked' : ''}${log ? '' : ' disabled'}><i aria-hidden="true"></i></label></span></div>`
    + sRow('Cloud sync', sSt(!s.on ? 'off' : bad ? 'slow' : 'ok', syncTxt(s)) + '<button class="btn2 ghost" data-go="sync" aria-label="Manage cloud sync">Manage</button>', !s.on ? 'Nothing leaves the router until you add a destination.' : bad ? 'A destination is failing. jiospidown retries on its own. Open Manage to see why.' : (n => `Sending to ${n === 1 ? 'one destination' : n + ' destinations'}.`)((s.sinks || []).filter(x => x.on || x.enabled).length || 1), 'sync')
    + sRow('Dashboard footprint', `<span>${ndTxt(r)}</span>`, 'Memory and storage jiospidown itself uses on the router.' + (num(r.self.written_today_bytes) ? ` Written to storage today: ${mb(r.self.written_today_bytes)}.` : ''), 'nd')
    + sRow('Data last updated', `<span>${clk(D.ts)}</span>`, 'This page refreshes from the router every 2 seconds.', 'ts'));
  const l = D.devices.concat(D.offline).filter(d => d.blocked);
  put('bNote', l.length ? plural(l.length, 'device') : '');
  put('bList', l.map(d => `<li><span class="who"><span class="sq">${devIcon(d, 16)}</span><span><span class="dm">${esc(d._c.label)}</span><small class="sen">${esc(d.mac)}</small></span></span><button class="btn2 ghost" data-dev="${esc(d.mac)}" aria-label="Open ${esc(d._c.label)} in Devices">Open</button></li>`).join(''));
  $('bList').hidden = !l.length; $('bNone').hidden = !!l.length;
  sIdx();
}

/* ---------- redact (hide IPs, MACs, names, domains for screenshots; kit.js does the hiding) ---------- */
const redaction = window.JIOSPIDOWN_KIT.redaction();
// the names to hide besides addresses: device names and hostnames, and the Wi-Fi names (SSIDs)
function redactNames() {
  const n = new Set();
  D.devices.concat(D.offline).forEach(d => { if (d.name || d.host || /^Device /.test(d._c.label)) n.add(d._c.label); if (d.name) n.add(d.name); if (d.host) n.add(d.host); if (d.mdns && d.mdns.name) n.add(d.mdns.name); });
  D.radios.forEach(r => (r.bss || []).concat(r).forEach(x => x.ssid && n.add(String(x.ssid))));
  const GENERIC = /^(i?phone|ipad|ipod|mac|imac|mac ?mini|macbook( pro| air)?|apple tv|android( phone| tv)?|tv|smart tv|laptop|desktop|pc|tablet|watch|printer|camera|speaker)$/i;
  redaction.names([...n].filter(x => x && !GENERIC.test(x.trim())));
}
const setRedact = on => redaction.set(on);

/* ---------- render + wiring ---------- */
// re-rendering replaces nodes, so remember which control had focus and give it back
function fkey(el) {
  if (!el || el === document.body || el.id) return null;
  const host = el.parentElement && el.parentElement.closest('[id]'); if (!host) return null;
  const a = [...el.attributes].filter(x => /^data-/.test(x.name) && x.name !== 'data-tip').map(x => `[${x.name}="${x.value.replace(/["\\]/g, '\\$&')}"]`).join('');
  return a ? `#${host.id} ${el.tagName.toLowerCase()}${a}` : null;
}
const keep = fn => { const k = fkey(document.activeElement); fn(); if (k && (!document.activeElement || document.activeElement === document.body)) document.querySelector(k)?.focus({ preventScroll: true }); };
function render() {
  setOn('.rail button[data-view]', b => b.dataset.view === ({ wifi: 'radios', channels: 'radios', sync: 'settings', remote: 'settings' }[S.view] || S.view));
  { const inMore = ['map', 'metrics', 'vpn', 'mesh', 'topo', 'flows', 'logs', 'settings', 'sync', 'remote'].includes(S.view), on = inMore && document.querySelector('.rail button.on[data-view] span');
    $('navMore').classList.toggle('on', inMore); $('navMore').querySelector('span').textContent = on ? on.textContent : 'More'; }   // New design, phone: More names the page you're on
  document.querySelectorAll('.rail button[data-view]').forEach(b => { b.removeAttribute('aria-pressed'); if (b.classList.contains('on')) b.setAttribute('aria-current', 'page'); else b.removeAttribute('aria-current'); });
  document.querySelectorAll('.view').forEach(v => v.classList.toggle('on', v.id === 'v-' + S.view));
  if (!D) return;
  $('brandTitle').textContent = D.router.model || '';
  // a section this router can't fill stays reachable (it says why) but its button is greyed
  const NEED = { radios: 'wifi', wifi: 'wifi', channels: 'wifi', flows: 'flows', map: 'geo' };
  document.querySelectorAll('.rail button[data-view]').forEach(b => { const f = NEED[b.dataset.view], off = !!f && !D.has(f); b.classList.toggle('off', off);
    b.dataset.tip = b.getAttribute('aria-label') + (off ? ' (not available here)' : ''); });
  drawBanner();
  keep({ dash: drawDash, clients: () => { drawFilters(); drawList(); drawDetail(); }, topo: drawTopo, radios: drawRadios, flows: drawFlows, metrics: () => window.JSP_METRICS && window.JSP_METRICS.draw(), vpn: () => window.JSP_VPN && window.JSP_VPN.draw(), mesh: () => window.JSP_MESH && window.JSP_MESH.draw(), logs: () => { drawEvents(); drawDays(); }, settings: drawSettings, ins: () => window.LK_INS && window.LK_INS.draw(), map: () => window.LK_MAP && window.LK_MAP.draw(), wifi: () => window.LK_WIFI && window.LK_WIFI.draw(), channels: () => window.LK_CHAN && window.LK_CHAN.draw(), sync: () => window.LK_SYNC && window.LK_SYNC.draw(), remote: () => window.JSP_REMOTE && window.JSP_REMOTE.draw() }[S.view]);
}
/* ---------- health banner: state.health[] (regressions since setup, plan 16.8). Dismissed items stay hidden until they clear and come back. ---------- */
const HB = (() => { try { return JSON.parse(localStorage.getItem('jiospidown_health') || '{}'); } catch (e) { return {}; } })();
// Fix opens the setup step that owns the problem (setup.html#step=...); h.action 'setup:<step>' from the router wins over this table
const HSTEP = { storage_missing: 'storage', storage_full: 'storage', iface_missing: 'interfaces', iface_new: 'interfaces', dns_silent: 'features', offload_hides: 'router', firmware_changed: 'router', low_memory: 'features', clock_unset: 'router' };
const hstep = h => typeof h.action === 'string' && /^setup:[a-z]+$/.test(h.action) ? h.action.slice(6) : HSTEP[h.id];
const hview = h => typeof h.action === 'string' && /^view:[a-z]+$/.test(h.action) && VIEWS.includes(h.action.slice(5)) ? h.action.slice(5) : '';   // 'view:remote': Fix opens that page
function drawBanner() {
  const live = D.health.slice();
  const ng = window.JSP_NETGUARD && window.JSP_NETGUARD._state;
  if (ng && ng.shield && ng.shield.dnsguard && ng.shield.dnsguard.fallback) {
    live.push({ id: 'dnsguard_fallback', level: 'warn', since: ng.shield.dnsguard.last_check || 1, text: 'DNS self-heal active: local resolver stalled, temporary fallback servers are serving queries.', action: 'view:settings', fix: 'Inspect Edge Shield' });
  }
  if (ng && ng.uplinks && Array.isArray(ng.uplinks.usb_power_warnings) && ng.uplinks.usb_power_warnings.length) {
    live.push({ id: 'usb_power', level: 'warn', since: 1, text: `USB power warning detected: ${ng.uplinks.usb_power_warnings[0].detail}`, action: 'view:settings', fix: 'Inspect Uplinks & Modem' });
  }
  const ids = new Set(live.map(h => h.id));
  Object.keys(HB).forEach(k => { if (!ids.has(k)) delete HB[k]; });
  const show = live.filter(h => HB[h.id] !== (h.since || 0)), el = $('hBanner');
  el.hidden = !show.length;
  put(el, show.map(h => `<div class="inset xr act hb lv-${h.level === 'error' ? 'err' : h.level === 'info' ? 'info' : 'warn'}" role="status">${SI(h.level === 'error' ? 'drop' : h.level === 'info' ? 'ok' : 'slow')}<div><b><span class="sr">${h.level === 'error' ? 'Problem' : 'Note'}: </span>${esc(h.text)}</b></div>
    <span class="hbb">${hview(h) ? `<button class="btn2 ghost" data-go="${hview(h)}" data-tip="${esc(h.fix || '')}">Fix</button>` : hstep(h) ? `<a class="btn2 ghost" href="setup.html#step=${hstep(h)}" data-tip="${esc(h.fix || 'Open the setup step for this')}">Fix</a>` : h.fix ? `<button class="btn2 ghost" data-go="settings" data-tip="${esc(h.fix)}">Fix</button>` : ''}<button class="icbtn" data-hdis="${esc(h.id)}" aria-label="Dismiss"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18"/></svg></button></span></div>`).join(''));
}
/* ---------- routes: Home is the bare address (/), every other page has its own (/devices, /settings, ...), so the browser's back and
   forward, the mouse back button and back gestures move between pages. The open device rides in
   history.state, not the address, so a MAC address never shows in the address bar. Each entry remembers
   where the page was scrolled (#main scrolls, not the window) and which page it came from (from: view,
   '+' when a device was open), so the in-page back buttons step back through history instead of piling
   up new entries. The web server answers a page address with index.html (uhttpd -E, packaging/values.conf;
   router/httpd.lua; dev/mock.py), and index.html sends /devices/ and deeper addresses back to /devices. ---------- */
const SLUG = { dash: '', ins: 'insights', map: 'map', metrics: 'metrics', vpn: 'vpn', mesh: 'mesh', wifi: 'wifi', channels: 'channels', topo: 'topology', radios: 'radios', clients: 'devices', flows: 'live', logs: 'logs', settings: 'settings', sync: 'sync', remote: 'remote' };
const BYSLUG = { ...Object.fromEntries(Object.entries(SLUG).map(([v, s]) => [s, v])), home: 'dash', 'index.html': 'dash' };   // /home and /index.html are Home too
// the page is the address's last part; what comes before it is where the dashboard lives (/ on a router)
const BASE = location.pathname.replace(/[^/]*$/, '');
const routeView = () => location.pathname.startsWith(BASE) ? BYSLUG[location.pathname.slice(BASE.length)] : undefined;
const routeURL = view => BASE + SLUG[view] + location.search;
const here = () => S.view + (S.view === 'clients' && S.md ? '+' : '');
const entry = (from, top) => ({ lk: 1, view: S.view, sel: S.view === 'clients' ? S.sel : null, md: S.view === 'clients' && S.md, from, top });
// leaving a page: write its scroll position into its entry, then add the new page's entry
function record(push, from) {
  const url = routeURL(S.view) + (push ? '' : location.hash), st = history.state && history.state.lk ? history.state : null;
  if (push) history.pushState(entry(from, 0), '', url);
  else history.replaceState(entry(st ? st.from : null, $('main').scrollTop), '', url);
}
const remember = () => { if (history.state && history.state.lk) history.replaceState({ ...history.state, top: $('main').scrollTop }, ''); };
let listTop = 0;
const go = (view, mac) => {
  const from = here(), push = view !== S.view || !!mac !== S.md || (!!mac && mac !== S.sel);
  if (push) remember();
  S.view = view; S.fopen = false; S.md = !!mac; if (mac) S.sel = mac; render(); $('main').scrollTop = 0; $('detail').scrollTop = 0;
  record(push, from);
  if (view === 'clients' && mac) document.querySelector('#clist li.sel')?.scrollIntoView({ block: 'nearest' });
};
// in-page back buttons: step back when the page before this one is where they lead, else go there
const back = (view, md = false) => { const st = history.state; if (st && st.lk && st.from === view + (md ? '+' : '')) history.back(); else go(view); };
// a device: on a phone it covers the list, so it gets its own entry (back returns to the list); side by side
// with the list, picking another device only updates the current entry
const pick = mac => { const cover = !S.md && !$('detail').offsetParent; if (cover) remember();
  S.sel = mac; S.md = true; listTop = $('main').scrollTop; drawFilters(); drawList(); drawDetail(); $('detail').scrollTop = 0; if ($('detail').offsetParent && !$('clist').offsetParent) $('main').scrollTop = 0;
  record(cover, 'clients'); };
addEventListener('popstate', e => {
  const st = e.state && e.state.lk ? e.state : null, view = st ? st.view : routeView();
  if (!view || !VIEWS.includes(view)) return record(false);   // an address no page owns: show it as the page on screen
  if (dlg.open) fin(null); setMore(false);
  const closing = S.view === 'clients' && S.md && !(st && st.md);
  S.view = view; S.fopen = false; S.md = !!(st && st.md); if (S.md && st.sel) S.sel = st.sel; render();   // back to the list keeps the last device marked
  if (!st) record(false);   // a fragment typed after the address: give the entry the page's state
  $('main').scrollTop = st ? st.top || 0 : 0; $('detail').scrollTop = 0;
  if (closing) (document.querySelector('#clist li.sel') || $('q')).focus({ preventScroll: true });
});
if ('scrollRestoration' in history) history.scrollRestoration = 'manual';

async function act(kind) {
  const d = D.byMac[S.sel]; if (!d) return;
  const mac = d.mac, back = k => document.querySelector(`#detail [data-act="${k}"]`)?.focus();
  try {
    if (kind === 'rename') {
      const opts = [['', `Automatic (${d._c.autoKind})`], ...Object.entries(DEV_TYPES).map(([k, v]) => [k, v.kind])];
      const r = await ask({
        title: `Rename ${d._c.label}`,
        body: `${mac}${d.ip ? ' · ' + d.ip : ''}. Leave name empty to use the automatic name.`,
        input: true, label: 'Device name', hint: d.host || d._c.label, value: d.name || '',
        select: { label: 'Device type', value: d.dtype || '', options: opts },
        ok: 'Save'
      });
      if (r === null) return back(kind);
      const n = String(typeof r === 'object' ? r.value : r).replace(/[\x00-\x1f<>"]/g, '').trim().slice(0, 40);
      const devKind = typeof r === 'object' ? (r.select || '') : '';
      await call('x', 'rename', { mac, name: n, kind: devKind });
      const target = D.byMac[mac] || d;
      target.name = n || null; target.dtype = devKind || null;
      toast(n ? `Saved ${n}` : devKind ? `Updated device type` : 'Name & type reset');
    } else if ((kind === 'block' && !D.has('block')) || (kind === 'capture' && !D.has('capture'))) {
      return toast(D.why(kind), 'bad');
    } else if (kind === 'block' || kind === 'unblock') {
      if (kind === 'block' && !await ask({ title: `Block internet for ${d._c.label}?`, body: 'It gets kicked off Wi-Fi and can reconnect, but nothing reaches the internet until you unblock it.', ok: 'Block', danger: true })) return back(kind);
      await call('x', kind, { mac }); (D.byMac[mac] || d).blocked = kind === 'block'; toast(`${d._c.label} ${kind}ed`);
    } else if (kind === 'wake') {
      const r = await call('x', 'wake', { mac });
      toast(`Magic packet sent to ${d._c.label} (${(r && r.targets ? r.targets.join(', ') : 'LAN')})`);
    } else if (kind === 'capture') {
      if (!d.ip) return toast('This device has no IP address yet.', 'bad');
      if (S.caps[mac] > Date.now()) return;
      await call('x', 'capture', { mac, ip: d.ip }); const until = S.caps[mac] = Date.now() + 31000; toast('Capturing 30 seconds of traffic');
      const t = setInterval(() => {
        const done = Date.now() >= until, here = S.view === 'clients' && S.sel === mac && !dlg.open;
        if (here) keep(drawDetail);
        if (done) { clearInterval(t); toast(`Capture of ${D.byMac[mac]?._c.label || mac} is ready to download`); }
      }, 1000);
    }
    prep(); render(); back(kind === 'block' ? 'unblock' : kind === 'unblock' ? 'block' : kind);
  } catch (f) { failed(f); }
}

document.addEventListener('click', e => {
  const t = e.target; if (!t.closest) return;
  if (t.closest('#navMore')) return setMore(!$('navMore').closest('.rail').classList.contains('open'));
  const v = t.closest('.rail button[data-view]'); if (v) { setMore(false); return go(v.dataset.view); }
  const g = t.closest('[data-go]'); if (g) { if (g.dataset.lf) window.LK.logsFilter = g.dataset.lf; if (g.dataset.band) window.LK.chanBand = g.dataset.band; return g.classList.contains('bk') ? back(g.dataset.go) : go(g.dataset.go); }   // data-lf: which filter Logs should open with; data-band: the Channels page's band
  const lp = t.closest('#v-logs .ptabs button'); if (lp) return setPane(lp.dataset.pane);
  const lc = t.closest('#eChips .chip'); if (lc) { LG.f = lc.dataset.f; drawEvents(); return $('eChips').querySelector('.on')?.focus(); }
  const ls = t.closest('#dPrev,#dNext'); if (ls) { const days = D.days.slice().reverse(), n = days[days.indexOf(dayPick) + (ls.id === 'dPrev' ? 1 : -1)]; if (n) setDay(n); return; }
  const ipc = t.closest('[data-ipcopy]'); if (ipc) return copyText(ipc.dataset.ipcopy, 'Copied full address');
  const hd = t.closest('[data-hdis]'); if (hd) { const h = D.health.find(x => x.id === hd.dataset.hdis); if (h) { HB[h.id] = h.since || 0; try { localStorage.setItem('jiospidown_health', JSON.stringify(HB)); } catch (e) {} } return drawBanner(); }
  const cp = t.closest('#eList [data-copy]'); if (cp) { const ev = D.events.find(x => String(x.ts) === cp.dataset.copy && x.kind === 'crash'); return ev && copyText(evText(ev), 'Crash details copied'); }
  const rb = t.closest('#rChips .chip'); if (rb) { S.rband = rb.dataset.rb; drawRadioDevs(); return $('rChips').querySelector('.on')?.focus(); }
  const c = t.closest('#cTab .chip'); if (c) { S.series = c.dataset.s; S.hi = null; drawChartHead(); return drawChart(); }
  const lg = t.closest('#cLeg .lgt'); if (lg) { const k = lg.dataset.k; S.show[k] = !S.show[k]; drawChartHead(); drawChart(); return $('cLeg').querySelector(`[data-k="${k}"]`)?.focus(); }
  const tb = t.closest('[data-tab]'); if (tb) { S.tab = tb.dataset.tab; drawDetail(); return document.querySelector(`#detail [data-tab="${S.tab}"]`)?.focus(); }
  const a = t.closest('[data-act]'); if (a) return act(a.dataset.act);
  if (t.closest('[data-back]')) { const st = history.state; if (st && st.lk && st.md && st.from === 'clients') return history.back();
    S.md = false; drawFilters(); $('main').scrollTop = listTop; record(false); return (document.querySelector('#clist li.sel') || $('q')).focus({ preventScroll: true }); }
  if (t.closest('#fToggle')) { S.fopen = true; drawFilters(); return $('fDone').focus(); }
  if (t.closest('#fDone')) { S.fopen = false; drawFilters(); return $('fToggle').focus(); }
  if (t.closest('#fReset')) { S.status = { on: true, off: false }; S.bands = {}; S.types = {}; drawFilters.h = drawFilters.c = ''; drawFilters(); return drawList(); }
  const al = t.closest('[data-allow]'); if (al) return allowDomain(al.dataset.allow, true);
  const un = t.closest('[data-unallow]'); if (un) return allowDomain(un.dataset.unallow, false);
  const th = t.closest('#thSeg button'); if (th) return setTheme(th.dataset.th);
  if (t.closest('#adUpdate')) { adUpd.at = Date.now(); adUpd.focus = document.activeElement === t.closest('#adUpdate'); drawAdSettings();
    return call('x', 'adblock_update', {}).then(() => toast('Updating the block list'), f => { adUpd.at = 0; drawAdSettings(); failed(f); }); }
  if (t.closest('#stRun')) return call('x', 'speedtest_start', {}).then(() => { toast('Speedtest started on router'); loadTools(); }, f => failed(f, 'Speedtest failed.'));
  if (t.closest('#zpFind')) return call('x', 'zapret_find', {}).then(() => { toast('Testing DPI bypass strategies…'); loadTools(); }, f => failed(f, 'Strategy test failed.'));
  if (t.closest('#mtuProbe')) return call('x', 'mtu_probe', {}).then(r => { toast(`Measured MTU ${r.mtu || 1500} (MSS ${r.mss || 1460})`); loadTools(); }, f => failed(f, 'MTU probe failed.'));
  const led = t.closest('[data-led]'); if (led) return call('x', 'leds_set', { mode: led.dataset.led }).then(() => { toast(`Router LEDs set to ${led.dataset.led}`); loadTools(); }, f => failed(f, 'LED update failed.'));
  const shr = t.closest('[data-share]'); if (shr) return call('x', 'share_ctl', { service: shr.dataset.share, enabled: shr.dataset.on === 'true' }).then(() => { toast(`Updated ${shr.dataset.share}`); loadTools(); }, f => failed(f, 'Could not toggle sharing service.'));
  if (t.closest('#dlnaRescan')) return call('x', 'dlna_rescan', {}).then(() => { toast('MiniDLNA library rescan started'); loadTools(); }, f => failed(f, 'DLNA rescan failed.'));
  if (t.closest('[data-go-nas]')) { go('settings'); setTimeout(() => $('sNas')?.scrollIntoView({ behavior: 'smooth', block: 'start' }), 60); return; }
  if (t.closest('#devCsv')) {
    const rows = visible().map(x => [x._c.label, x.mac, x.ip || '', x.vendor || '', x.link || '', x.band || '', x.sig ?? '', x.down_bps != null ? mbps(x.down_bps) : '', x.up_bps != null ? mbps(x.up_bps) : '', x.blocked ? 'yes' : 'no', x.offline ? 'offline' : 'online']);
    downloadCSV(`jiospidown-devices-${dkey(new Date())}.csv`, ['name', 'mac', 'ip', 'vendor', 'link', 'band', 'signal_dbm', 'down_mbps', 'up_mbps', 'blocked', 'status'], rows);
    return toast(`Exported ${plural(rows.length, 'device')} to CSV`);
  }
  if (t.closest('#dayCsv')) {
    const j = dayPick && DAYC[dayPick];
    if (!j || !j.dev) return toast('No usage data loaded for this day', 'bad');
    const rows = Object.entries(j.dev).map(([mac, x]) => { const dm = D.byMac[mac]; return [dayPick, dm ? dm._c.label : mac, mac, x.b || 0, x.q || 0]; });
    downloadCSV(`jiospidown-usage-${dayPick}.csv`, ['date', 'device', 'mac', 'bytes', 'dns_lookups'], rows);
    return toast(`Exported ${plural(rows.length, 'row')} to CSV`);
  }
  const tl = t.closest('#topoLens [data-tlens]'); if (tl) { TOPO.lens = tl.dataset.tlens; document.querySelectorAll('#topoLens .chip').forEach(b => b.classList.toggle('on', b === tl)); return drawTopo(); }
  if (t.closest('#tZoomOut')) { TOPO.zoom = Math.max(0.6, +(TOPO.zoom - 0.15).toFixed(2)); return drawTopo(); }
  if (t.closest('#tZoomIn')) { TOPO.zoom = Math.min(1.8, +(TOPO.zoom + 0.15).toFixed(2)); return drawTopo(); }
  if (t.closest('#tZoomFit')) { TOPO.zoom = 1; return drawTopo(); }
  if (t.closest('#flowVpn')) { FLOWS_UI.vpnOnly = !FLOWS_UI.vpnOnly; $('flowVpn').classList.toggle('on', FLOWS_UI.vpnOnly); $('flowVpn').setAttribute('aria-pressed', FLOWS_UI.vpnOnly); if (FLOWS_UI.vpnOnly && window.JSP_VPN && !window.JSP_VPN._state.data) window.JSP_VPN.draw(); return drawFlows(); }
  if (t.closest('#flowPause')) { FLOWS_UI.paused = !FLOWS_UI.paused; $('flowPause').textContent = FLOWS_UI.paused ? 'Resume' : 'Pause'; $('flowPause').setAttribute('aria-pressed', FLOWS_UI.paused); return drawFlows(); }
  if (t.closest('#dadToggle')) return call('x', 'wan_dad_set', { ifname: (D.wan && D.wan.phys_ifname) || (D.wan && D.wan.ifname) || 'wan', disable_dad: true }).then(() => { toast('Set accept_dad=0 on WAN'); loadTools(); }, f => failed(f, 'Could not update WAN DAD.'));
  const pcd = t.closest('[data-pcdel]'); if (pcd) return call('x', 'parental_del', { mac: pcd.dataset.pcdel }).then(() => { toast('Removed schedule'); loadTools(); }, f => failed(f, 'Remove failed.'));
  if (t.closest('#pcAdd')) return (async () => {
    const opts = (D.devices || []).concat(D.offline || []).map(x => [x.mac, `${x._c ? x._c.label : x.mac} (${x.mac})`]);
    if (!opts.length) return toast('No known devices to schedule.');
    const r = await ask({ title: 'Add parental schedule', body: 'Blocks forwarded internet access for this device daily between 22:00 and 06:30.', select: { label: 'Device', value: opts[0][0], options: opts }, ok: 'Block 22:00–06:30' });
    if (!r || !r.select) return;
    await call('x', 'parental_save', { mac: r.select, name: (D.byMac[r.select]?._c?.label || r.select).slice(0, 32), start: '22:00', stop: '06:30', enabled: true });
    toast('Saved parental schedule (22:00–06:30)'); loadTools();
  })().catch(f => failed(f, 'Could not save rule.'));
  const ap = t.closest('[data-app]'); if (ap) { S.q = $('q').value = ap.dataset.app; go('clients'); const f = visible()[0]; if (f) { S.sel = f.mac; drawList(); drawDetail(); } return toast(`Showing devices that use ${ap.dataset.app}`); }
  const d = t.closest('[data-dev]'); if (d) { if (S.view === 'clients') pick(d.dataset.dev); else go('clients', d.dataset.dev); }
});
/* New design, phone: the More sheet. A tap outside closes it and does nothing else; Escape closes it too */
function setMore(open) { const r = $('navMore').closest('.rail'), was = r.classList.contains('open'); r.classList.toggle('open', open); $('navMore').setAttribute('aria-expanded', open);
  if (open && !was) r.querySelector('button[data-view="map"]').focus(); }
document.addEventListener('click', e => { const r = $('navMore').closest('.rail'); if (r.classList.contains('open') && !r.contains(e.target)) { e.stopPropagation(); e.preventDefault(); setMore(false); } }, true);
document.addEventListener('keydown', e => { if (e.key === 'Escape' && $('navMore').closest('.rail').classList.contains('open')) { setMore(false); $('navMore').focus(); } });
document.addEventListener('keydown', e => {
  const t = e.target; if (!t.matches || !t.matches('li[data-dev], g[data-dev]')) return;
  if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); t.dispatchEvent(new MouseEvent('click', { bubbles: true })); document.querySelector(`#clist li[data-dev="${t.dataset.dev}"]`)?.focus(); }
  else if (t.tagName === 'LI' && (e.key === 'ArrowDown' || e.key === 'ArrowUp')) { e.preventDefault(); (e.key === 'ArrowDown' ? t.nextElementSibling : t.previousElementSibling)?.focus(); }
});
document.addEventListener('change', e => {
  const t = e.target;
  if (t.id === 'adOn' || t.id === 'adOn2') return toggleAd(t.checked);
  if (t.id === 'sitesOn') return setSites(t.checked);
  if (t.id === 'zpOn' || t.id === 'zpStrat') {
    const en = $('zpOn') ? $('zpOn').checked : false;
    const st = Number($('zpStrat') ? $('zpStrat').value : 1) || 1;
    return call('x', 'zapret_set', { enabled: en, strategy: st }).then(r => { TOOLS.zp = r; drawTools(); toast(en ? 'Zapret DPI bypass enabled' : 'Zapret DPI bypass disabled'); }, f => { loadTools(); failed(f, 'Could not change Zapret.'); });
  }
  if (t.id === 'dotPreset') {
    const preset = t.value; if (!preset || preset === 'custom') return;
    return call('x', 'dot_preset', { preset }).then(r => { toast(`Switched Stubby DoT to ${r.provider || preset}`); }, f => failed(f, "Couldn't switch DoT provider."));
  }
  if (t.dataset.band) S.bands[t.dataset.band] = t.checked;
  else if (t.dataset.type) S.types[t.dataset.type] = t.checked;
  else if (t.dataset.status) S.status[t.dataset.status] = t.checked;
  else return;
  drawFilters(); drawList();
});
$('q').addEventListener('input', e => { S.q = e.target.value.trim(); drawList(); });
$('topoQ')?.addEventListener('input', e => { TOPO.q = e.target.value; if (D && S.view === 'topo') drawTopo(); });
$('flowQ')?.addEventListener('input', e => { FLOWS_UI.q = e.target.value; if (D && S.view === 'flows') drawFlows(); });
$('flowProto')?.addEventListener('change', e => { FLOWS_UI.proto = e.target.value; if (D && S.view === 'flows') drawFlows(); });
$('eQ').addEventListener('input', e => { LG.q = e.target.value; drawEvents(); });
$('eQ').addEventListener('keydown', e => { if (e.key === 'Escape' && LG.q) { e.target.value = LG.q = ''; drawEvents(); } });
['dTbl', 'eList'].forEach(id => $(id).addEventListener('scroll', () => $('main').dispatchEvent(new Event('scroll')), { passive: true }));   // the lists scroll inside their cards: close the tooltip and menu as the page scroll does
$('redact').addEventListener('click', () => setRedact(!root.classList.contains('redact')));
const setTheme = t => { kitTheme(t); drawTheme(); if (S.view === 'dash' && D) drawChart(); };   // the topbar button and the Settings control both come here
$('theme').addEventListener('click', () => setTheme(root.dataset.theme === 'dark' ? 'light' : 'dark'));
// Settings section index (New design): jump to a section without touching the URL hash, and mark the one in view
function sIdx() { if (S.view !== 'settings') return;
  const m = $('main'), top = m.getBoundingClientRect().top + 48, ls = [...$('sIdx').children];
  let on = ls[0]; for (const a of ls) { const c = $(a.hash.slice(1)); if (c && !c.hidden && c.getBoundingClientRect().top <= top) on = a; }
  if (m.scrollTop + m.clientHeight >= m.scrollHeight - 2) on = ls[ls.length - 1];   // the last short sections can't reach the top
  ls.forEach(a => a.classList.toggle('on', a === on)); }
$('sIdx').addEventListener('click', e => { const a = e.target.closest('a'); if (!a) return; e.preventDefault();
  const c = $(a.hash.slice(1)); c.scrollIntoView({ block: 'start', behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' });
  (c.querySelector('h2') || c).setAttribute('tabindex', '-1'); (c.querySelector('h2') || c).focus({ preventScroll: true }); });
$('main').addEventListener('scroll', sIdx, { passive: true });
$('allowForm').addEventListener('submit', e => {
  e.preventDefault(); const d = $('allowIn').value.trim().toLowerCase().replace(/^https?:\/\//, '').replace(/[/:].*$/, '');
  if (!DOMAIN.test(d) || d.length > 253) { $('allowErr').textContent = 'Enter a domain like example.com.'; $('allowIn').setAttribute('aria-invalid', 'true'); return $('allowIn').focus(); }
  $('allowErr').textContent = ''; $('allowIn').removeAttribute('aria-invalid'); $('allowIn').value = ''; allowDomain(d, true);
});
$('allowIn').addEventListener('input', () => { $('allowErr').textContent = ''; $('allowIn').removeAttribute('aria-invalid'); });
$('signout').addEventListener('click', async () => {
  try { await call('x', 'logout', {}); } catch (f) { if (f.kind === 'network') return toast('The router is not answering, so you are still signed in', 'bad'); }
  $('keyin').value = ''; showKey('Signed out. Sign back in below.');
});
const authDlg = $('authDlg');
if ($('authEdit') && authDlg) {
  const syncAuthDlg = () => { $('authKeyFields').hidden = $('amRouter').checked; };
  $('amRouter').addEventListener('change', syncAuthDlg);
  $('amKey').addEventListener('change', syncAuthDlg);
  $('authDlgShow').addEventListener('click', () => {
    const show = $('authDlgPass').type === 'password';
    $('authDlgPass').type = show ? 'text' : 'password';
    $('authDlgShow').textContent = show ? 'Hide' : 'Show';
    $('authDlgShow').setAttribute('aria-pressed', show);
  });
  $('authDlgX').addEventListener('click', () => authDlg.close());
  $('authEdit').addEventListener('click', async () => {
    await loadAuthInfo();
    $('amRouter').disabled = !AUTH.router_login;
    $('amRouter').checked = AUTH.mode === 'router' && AUTH.router_login;
    $('amKey').checked = !$('amRouter').checked;
    $('authDlgUser').value = AUTH.username || 'admin';
    $('authDlgPass').value = '';
    $('authDlgErr').textContent = '';
    syncAuthDlg();
    authDlg.showModal();
  });
  $('authF').addEventListener('submit', async e => {
    e.preventDefault();
    const mode = $('amRouter').checked ? 'router' : 'key';
    const username = mode === 'key' ? $('authDlgUser').value.trim() : '';
    const password = mode === 'key' ? $('authDlgPass').value.trim() : '';
    if (mode === 'key') {
      if (!/^[A-Za-z0-9._@-]{1,32}$/.test(username)) { $('authDlgErr').textContent = 'Enter a valid username (letters, digits, dot, dash, or @).'; return $('authDlgUser').focus(); }
      if ((AUTH.mode === 'router' || password !== '') && (password.length < 10 || /[\s"';,\\]/.test(password))) {
        $('authDlgErr').textContent = 'Password needs 10+ characters without spaces or quotes.'; return $('authDlgPass').focus();
      }
    }
    $('authDlgOk').disabled = true; $('authDlgErr').textContent = 'Saving…';
    try {
      await call('x', 'auth_set', mode === 'router' ? { mode: 'router' } : { mode: 'key', username, ...(password ? { password } : {}) });
      if (mode === 'key' && password) await window.JIOSPIDOWN_CALL.login({ username, password }).catch(() => {});
      await loadAuthInfo(); drawAuthSummary();
      authDlg.close();
      toast(mode === 'router' ? 'Switched to OpenWrt router login' : `Saved dashboard login (${username})`);
    } catch (f) {
      $('authDlgErr').textContent = say(f, { password: 'Password needs 10+ characters without spaces or quotes.', username: 'Invalid username.' });
    } finally { $('authDlgOk').disabled = false; }
  });
}
// charts and the map are drawn in real pixels, so redraw them when their box changes width
const watch = (el, fn) => { let w = 0; const f = () => { const n = el.clientWidth; if (n && n !== w) { w = n; if (D) fn(); } };
  if (window.ResizeObserver) new ResizeObserver(f).observe(el); else addEventListener('resize', f); };
watch($('topoBox'), drawTopo);
// Home: the chart fills the height the left column leaves it, so any size change redraws it; tile counts follow the width
if (window.ResizeObserver) new ResizeObserver(() => { if (D && S.view === 'dash') { drawChart(); drawWifi(); drawWho(); } }).observe($('cPlot'));
if (window.ResizeObserver) new ResizeObserver(() => { if (D && S.view === 'radios') { drawRadioSwarms(); drawRadioCov(); } }).observe($('rCov').parentNode);
if (document.fonts && document.fonts.ready) document.fonts.ready.then(() => { if (D && S.view === 'dash') { drawChart(); drawWifi(); } if (D && S.view === 'radios') { drawRadioSwarms(); drawRadioCov(); } });
// what the newer pages (insights.js) use from here
// menus: other pages add theirs (see insights.js). logsFilter: set by a Home crash link, read and cleared by Logs.
window.LK = { ask, appTile, svgI, devIcon, D: () => D, isp: () => D && D.isp, homeCC: () => D && D.wan && D.wan.home_cc, logsFilter: null, chanBand: null,
  menus: { day: () => D.days.slice().reverse().map(d => ({ t: dayName(d), on: d === dayPick, go: () => setDay(d) })),
    evmore: () => [{ t: LG.f === 'all' && !LG.q.trim() ? 'Download events (CSV)' : `Download these ${evShown().length} (CSV)`, go: evDownload },
      { t: 'Copy as text', go: () => copyText(evShown().map(evText).join('\n'), `${plural(evShown().length, 'event')} copied`) }],
    hrange: () => Object.keys(HR).map(k => ({ t: HR[k][2], on: S.range === k, go: () => { S.range = k; S.hi = null; saveUI(); drawChartHead(); drawChart(); } })) } };
// the address picks the page (an address no page owns shows Home and becomes /); on a reload history.state
// still holds the open device. A fragment (#setup=<code> for the wizard) stays for the code below.
{ const v = routeView() || 'dash', st = history.state && history.state.lk && history.state.view === v ? history.state : null;
  S.view = v; if (st) { if (st.sel) S.sel = st.sel; S.md = !!st.md; } record(false); }
kitTheme(root.dataset.theme, false); setRedact(root.classList.contains('redact')); render();
// first run (plan 16.2): until setup is complete the dashboard is the wizard; #setup=<code> (installer
// or the LuCI hand-off during setup) goes along. Otherwise poll, unless a LuCI hand-off (#luci=) polls
// once it has signed in.
call('setup', 'status').catch(() => null)
  .then(s => { if (s && s.state && s.state !== 'complete') location.replace('setup.html' + location.hash); else if (!luciCode) poll(); });
})();
