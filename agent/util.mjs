import { execFile } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import zlib from 'node:zlib';

const AGENT_DIR = path.dirname(fileURLToPath(import.meta.url));
const OUI_GZ_PATH = path.resolve(AGENT_DIR, '..', 'router', 'oui.gz');
let ouiLoaded = false;
let ouiMap = null;

function loadOuiDb() {
  if (ouiLoaded) return ouiMap;
  ouiLoaded = true;
  try {
    if (!fs.existsSync(OUI_GZ_PATH)) return null;
    const raw = zlib.gunzipSync(fs.readFileSync(OUI_GZ_PATH)).toString('utf8');
    const map = new Map();
    let len = 0;
    let cur = 0;
    for (const line of raw.split(/\r?\n/)) {
      if (!line) continue;
      if (line.charCodeAt(0) === 35) { // '#'
        const m = line.match(/^#(\d+)$/);
        if (m) { len = Number(m[1]); cur = 0; }
        continue;
      }
      if (!len) continue;
      const tab = line.indexOf('\t');
      if (tab <= 0) continue;
      const d = parseInt(line.slice(0, tab), 16);
      if (!Number.isFinite(d)) continue;
      cur += d;
      const key = cur.toString(16).toUpperCase().padStart(len, '0');
      map.set(key, line.slice(tab + 1));
    }
    ouiMap = map.size > 0 ? map : null;
  } catch {
    ouiMap = null;
  }
  return ouiMap;
}

export const nowSec = () => Math.floor(Date.now() / 1000);

export function execCmd(cmd, args = [], timeout = 4000) {
  return new Promise((resolve) => {
    execFile(cmd, args, { timeout, windowsHide: true, maxBuffer: 2 * 1024 * 1024 }, (err, stdout, stderr) => {
      resolve({ ok: !err, stdout: String(stdout || ''), stderr: String(stderr || '') });
    });
  });
}

export function normMac(m) {
  if (!m || typeof m !== 'string') return null;
  const hex = m.trim().toLowerCase().replace(/[^0-9a-f]/g, '');
  if (hex.length !== 12) return null;
  if (hex === '000000000000' || hex === 'ffffffffffff') return null;
  const firstByte = parseInt(hex.slice(0, 2), 16);
  if (firstByte & 0x01) return null; // multicast/broadcast MAC
  return hex.match(/.{2}/g).join(':');
}

export function isRandomMac(mac) {
  const m = normMac(mac);
  if (!m) return false;
  return (parseInt(m.slice(0, 2), 16) & 0x02) !== 0;
}

export function ipToInt(ip) {
  const p = String(ip || '').trim().split('.');
  if (p.length !== 4) return null;
  let n = 0;
  for (const x of p) {
    if (!/^\d+$/.test(x)) return null;
    const v = Number(x);
    if (v < 0 || v > 255) return null;
    n = (n * 256) + v;
  }
  return n >>> 0;
}

export function intToIp(n) {
  return [(n >>> 24) & 255, (n >>> 16) & 255, (n >>> 8) & 255, n & 255].join('.');
}

export function isPrivateIp(ip) {
  const n = ipToInt(ip);
  if (n === null) return false;
  const a = (n >>> 24) & 255;
  const b = (n >>> 16) & 255;
  return a === 10 || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168);
}

export function netmaskToPrefix(mask) {
  if (typeof mask === 'number' && mask >= 0 && mask <= 32) return mask;
  if (/^\d+$/.test(String(mask))) {
    const v = Number(mask);
    if (v >= 0 && v <= 32) return v;
  }
  const n = ipToInt(mask);
  if (n === null) return 24;
  let bits = 0;
  let v = n;
  while ((v & 0x80000000) !== 0) {
    bits++;
    v = (v << 1) >>> 0;
  }
  return bits;
}

export function cidrFromIp(ip, prefix) {
  const n = ipToInt(ip);
  if (n === null) return null;
  const p = Math.max(8, Math.min(30, netmaskToPrefix(prefix)));
  const mask = p === 0 ? 0 : (0xffffffff << (32 - p)) >>> 0;
  return `${intToIp((n & mask) >>> 0)}/${p}`;
}

export function readJsonSafe(file, fallback) {
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch {
    return fallback;
  }
}

export function atomicWriteJson(file, obj) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.tmp.${process.pid}.${Date.now()}`;
  fs.writeFileSync(tmp, JSON.stringify(obj), { mode: 0o600 });
  fs.renameSync(tmp, file);
}

export function sha256Hex(buf) {
  return crypto.createHash('sha256').update(buf).digest('hex');
}

// Curated offline OUI prefix -> vendor map (hardware MACs) + device heuristics
const OUI_VENDOR = {
  'dc:a6:32': 'Raspberry Pi', 'e4:5f:01': 'Raspberry Pi', 'b8:27:eb': 'Raspberry Pi', 'd8:3a:dd': 'Raspberry Pi', '2c:cf:67': 'Raspberry Pi',
  '00:11:32': 'Synology', '90:09:d0': 'Synology', '24:5e:be': 'QNAP',
  'ac:84:c6': 'TP-Link', '50:c7:bf': 'TP-Link', '60:32:b1': 'TP-Link', 'b0:95:75': 'TP-Link', '98:da:c4': 'TP-Link', 'c0:06:c3': 'TP-Link',
  'ec:fa:bc': 'Espressif', '24:0a:c4': 'Espressif', '3c:71:bf': 'Espressif', '84:f3:eb': 'Espressif', 'a4:cf:12': 'Espressif', '48:e7:29': 'Espressif',
  '10:d5:61': 'Tuya', 'd8:f1:5b': 'Espressif', 'c4:dd:57': 'Espressif',
  'f4:cf:a2': 'Shelly', 'c4:5b:be': 'Tuya', '70:89:76': 'Tuya',
  'f8:ab:05': 'Xiaomi', '64:cc:2e': 'Xiaomi', '78:11:dc': 'Xiaomi', '34:ce:00': 'Xiaomi', '04:cf:8c': 'Xiaomi', '50:64:2b': 'Xiaomi',
  '28:6c:07': 'Xiaomi', '7c:49:eb': 'Xiaomi', '54:48:e6': 'Xiaomi',
  'c8:28:32': 'Samsung', '5c:49:7d': 'Samsung', 'bc:14:85': 'Samsung', '84:11:9e': 'Samsung', 'cc:07:ab': 'Samsung', 'ac:5f:3e': 'Samsung',
  'f4:f5:d8': 'Google', '54:60:09': 'Google', '48:d6:d5': 'Google', '30:fd:38': 'Google', 'e4:f0:42': 'Google', '20:df:b9': 'Google',
  '3c:22:fb': 'Apple', 'a4:83:e7': 'Apple', 'f0:18:98': 'Apple', 'ac:bc:32': 'Apple', '88:66:5a': 'Apple', '14:7d:da': 'Apple',
  'b4:f0:ab': 'Apple', 'd0:81:7a': 'Apple', 'f8:ff:c2': 'Apple', '00:cd:fe': 'Apple',
  'dc:ef:ca': 'LG', 'ac:f1:08': 'LG', '78:5d:c8': 'LG', '38:8c:50': 'LG',
  'fc:f1:52': 'Sony', 'a8:e3:ee': 'Sony', '00:d9:d1': 'Sony', '70:9e:29': 'Sony', 'f8:46:1c': 'Sony',
  '98:b6:e9': 'Nintendo', '40:f4:07': 'Nintendo', '7c:bb:8a': 'Nintendo', 'e0:0c:7f': 'Nintendo',
  '00:50:f2': 'Microsoft', '28:18:78': 'Microsoft', '98:5f:d3': 'Microsoft', 'c8:3f:26': 'Microsoft',
  'fc:ec:da': 'Ubiquiti', '74:83:c2': 'Ubiquiti', 'f0:9f:c2': 'Ubiquiti', '24:5a:4c': 'Ubiquiti', '78:45:58': 'Ubiquiti',
  'cc:2d:e0': 'MikroTik', '48:8f:5a': 'MikroTik', 'd4:ca:6d': 'MikroTik', '74:4d:28': 'MikroTik', 'dc:2c:6e': 'MikroTik',
  '0c:9d:92': 'ASUS', '2c:fd:a1': 'ASUS', 'b0:6e:bf': 'ASUS', 'f0:2f:74': 'ASUS', 'ac:9e:17': 'ASUS',
  '00:1a:11': 'Google', '7c:2e:bd': 'Google',
  '00:15:5d': 'Microsoft Hyper-V', '52:54:00': 'QEMU/KVM', '00:0c:29': 'VMware', '08:00:27': 'VirtualBox',
  '18:b4:30': 'Nest', '74:c6:3b': 'OnePlus', '9c:4f:da': 'Google', '2c:3a:e8': 'Espressif',
  'd0:37:45': 'TP-Link', '94:0c:6d': 'TP-Link', '00:e0:4c': 'Realtek', '8c:ae:4c': 'Plugable',
  '94:de:80': 'Gigabyte', '10:7b:44': 'ASUS', 'd8:bb:c1': 'MSI', '00:d8:61': 'MSI',
  '48:a4:72': 'Intel', 'a4:c3:f0': 'Intel', '80:86:f2': 'Intel', 'f4:8c:50': 'Intel', 'dc:41:a9': 'Intel',
  '00:1d:d8': 'Microsoft', '38:f9:d3': 'Apple', 'bc:d0:74': 'Apple',
  'a8:93:4a': 'Realme', 'c0:b5:cd': 'Nothing', '2c:be:eb': 'Nothing',
  'e4:aa:ea': 'HP', '3c:52:82': 'HP', '94:18:82': 'HP', 'f8:b1:56': 'Dell', 'd4:be:d9': 'Dell', 'e8:6a:64': 'Lenovo',
  '40:ec:99': 'Intel', 'ac:e2:d3': 'HP', '70:5a:0f': 'HP',
  'd4:5d:64': 'ASUS', '08:bf:b8': 'ASUS', '24:4b:fe': 'ASUS',
  '00:24:e4': 'Withings', 'e0:76:d0': 'Huawei', '88:3f:4a': 'Huawei', '28:6e:d4': 'Huawei',
  '94:94:26': 'Reliance Jio', 'b4:a2:eb': 'Reliance Jio', '50:0b:91': 'Reliance Jio', '38:d5:7a': 'Reliance Jio',
};

export function vendorFromMac(mac) {
  const m = normMac(mac);
  if (!m) return null;
  if (isRandomMac(m)) return null;
  const local = OUI_VENDOR[m.slice(0, 8)];
  if (local) return local;
  const db = loadOuiDb();
  if (db) {
    const hex = m.replace(/:/g, '').toUpperCase();
    for (const len of [9, 7, 6]) {
      const hit = db.get(hex.slice(0, len));
      if (hit) return hit;
    }
  }
  return null;
}

export function guessDeviceProfile({ mac, hostname, mdns, ssdp, vendor, isSelf, isGateway }) {
  const s = `${hostname || ''} ${mdns?.name || ''} ${mdns?.model || ''} ${mdns?.maker || ''} ${ssdp?.friendlyName || ''} ${ssdp?.modelName || ''} ${vendor || ''}`.toLowerCase();
  const svcs = new Set((mdns?.services || []).map(x => String(x).toLowerCase()));

  if (isGateway) return { os: 'router', kind: 'router' };
  if (/\b(?:iphone|ipad|ios)\b/.test(s)) return { os: 'ios', kind: /\bipad\b/.test(s) ? 'tablet' : 'phone' };
  if (/\b(?:macbook|imac|mac|macpro|macmini)\b/.test(s) || svcs.has('afpovertcp')) return { os: 'macos', kind: 'laptop' };
  if (/apple\s?tv|homepod|airplay/.test(s) && !/samsung|lg|sony|bravia|tcl|roku|mi\s?tv/.test(s)) return { os: 'tvos', kind: /homepod/.test(s) ? 'iot' : 'tv' };
  if (/playstation|\bps[345]\b/.test(s)) return { os: 'playstation', kind: 'console' };
  if (/\bxbox\b/.test(s)) return { os: 'xbox', kind: 'console' };
  if (/nintendo|\bswitch\b/.test(s)) return { os: 'nintendo', kind: 'console' };
  if (/jiostb|set.?top|\bstb\b|fire\s?tv|firestick|chromecast|appletv|\broku\b|nvidia\s?shield|mi\s?box/.test(s)) return { os: 'tv', kind: 'stb' };
  if (/smart\s?tv|bravia|webos|tizen|\btv\b|55c|65c|oled|qled/.test(s) || svcs.has('googlecast')) {
    return { os: /nest|home mini|echo|speaker/.test(s) ? 'iot' : 'tv', kind: /nest|home mini|echo|speaker/.test(s) ? 'iot' : 'tv' };
  }
  if (/printer|epson|brother|canon|laserjet|deskjet|officejet/.test(s) || svcs.has('ipp') || svcs.has('printer')) return { os: 'printer', kind: 'printer' };
  if (/cam|hikvision|dahua|reolink|ezviz|tapo|wyze|ring|blink|cctv/.test(s)) return { os: 'camera', kind: 'camera' };
  if (/synology|qnap|truenas|nas|omv/.test(s)) return { os: 'linux', kind: 'nas' };
  if (/espressif|esp32|esp8266|tuya|shelly|sonoff|tasmota|zigbee|hue|smartplug|bulb/.test(s) || svcs.has('esphomelib') || svcs.has('matter') || svcs.has('hap')) return { os: 'iot', kind: 'iot' };
  if (/cmf|nothing|honor|redmi|poco|xiaomi|oneplus|realme|oppo|vivo|iqoo|pixel|galaxy|sm-|android|moto/.test(s)) return { os: 'android', kind: /tab|pad/.test(s) ? 'tablet' : 'phone' };
  if (/desktop-|laptop-|win-|windows|surface/.test(s) || svcs.has('smb')) return { os: 'windows', kind: /desktop/.test(s) ? 'pc' : 'laptop' };
  if (/ubuntu|debian|arch|fedora|raspberrypi|raspbian|pihole|proxmox|linux/.test(s) || svcs.has('ssh') || (vendor && vendor.includes('Raspberry Pi'))) return { os: 'linux', kind: 'pc' };

  if (isSelf) {
    const p = os.platform();
    return { os: p === 'win32' ? 'windows' : p === 'darwin' ? 'macos' : 'linux', kind: 'laptop' };
  }
  if (vendor === 'Apple') return { os: 'ios', kind: 'phone' };
  if (vendor === 'Samsung' || vendor === 'Xiaomi' || vendor === 'Google' || vendor === 'OnePlus' || vendor === 'Realme' || vendor === 'Nothing') {
    return { os: 'android', kind: 'phone' };
  }
  if (vendor === 'Espressif' || vendor === 'Tuya' || vendor === 'Shelly' || vendor === 'Nest') return { os: 'iot', kind: 'iot' };
  if (vendor === 'HP' || vendor === 'Dell' || vendor === 'Lenovo' || vendor === 'ASUS') return { os: 'windows', kind: 'laptop' };
  if (isRandomMac(mac)) return { os: 'phone', kind: 'phone' };
  return { os: null, kind: 'unknown' };
}

// Keep app catalog aligned with router/lib/jiospidown/analytics/apps.lua (longest domain suffix wins)
export const SYSTEM_APPS = new Set([
  'Apple', 'App Store', 'iCloud', 'Samsung', 'Microsoft', 'Xiaomi', 'Tuya',
  'Google', 'Google Play', 'Speedtest', 'Alexa', 'OneDrive', 'Dropbox',
  'Google Drive', 'Truecaller', 'Tailscale',
]);

const APPMAP = [
  ['YouTube Music', ['music.youtube.com']],
  ['YouTube', ['youtube.com', 'googlevideo.com', 'ytimg.com', 'youtubei.googleapis.com', 'youtube-nocookie.com', 'youtu.be']],
  ['Netflix', ['netflix.com', 'nflxvideo.net', 'nflximg.net', 'nflxso.net', 'nflxext.com']],
  ['Prime Video', ['primevideo.com', 'aiv-cdn.net', 'aiv-delivery.net', 'pv-cdn.net']],
  ['JioHotstar', ['hotstar.com', 'hotstarext.com', 'jiocinema.com', 'jiohotstar.com', 'jiocinema.net']],
  ['JioTV', ['jiotv.com', 'jiotv.jio.com', 'jioengage.com']],
  ['Plex', ['plex.tv', 'plex.direct']],
  ['Jellyfin', ['jellyfin.org']],
  ['Kodi', ['kodi.tv']],
  ['Disney+', ['disneyplus.com', 'disney-plus.net', 'dssott.com', 'bamgrid.com']],
  ['SonyLIV', ['sonyliv.com']],
  ['ZEE5', ['zee5.com']],
  ['Apple TV', ['tv.apple.com', 'hls.itunes.apple.com', 'play.itunes.apple.com', 'uts-api.itunes.apple.com']],
  ['Twitch', ['twitch.tv', 'ttvnw.net', 'live-video.net', 'jtvnw.net']],
  ['Crunchyroll', ['crunchyroll.com']],
  ['Vimeo', ['vimeo.com', 'vimeocdn.com']],
  ['Spotify', ['spotify.com', 'scdn.co', 'spotifycdn.com', 'spotifycdn.net']],
  ['Apple Music', ['music.apple.com', 'aod.itunes.apple.com', 'aod-ssl.itunes.apple.com', 'audio-ssl.itunes.apple.com', 'mvod.itunes.apple.com']],
  ['JioSaavn', ['jiosaavn.com', 'saavn.com', 'saavncdn.com']],
  ['SoundCloud', ['soundcloud.com', 'sndcdn.com']],
  ['Instagram', ['instagram.com', 'cdninstagram.com']],
  ['WhatsApp', ['whatsapp.net', 'whatsapp.com']],
  ['Facebook', ['facebook.com', 'fbcdn.net', 'facebook.net', 'fb.com']],
  ['Messenger', ['messenger.com']],
  ['Threads', ['threads.net', 'threads.com']],
  ['X', ['twitter.com', 'x.com', 'twimg.com']],
  ['Snapchat', ['snapchat.com', 'sc-cdn.net', 'snap-dev.net']],
  ['TikTok', ['tiktok.com', 'tiktokcdn.com', 'tiktokv.com', 'tiktokcdn-us.com', 'byteoversea.com']],
  ['Telegram', ['telegram.org', 't.me']],
  ['Signal', ['signal.org', 'whispersystems.org']],
  ['Discord', ['discord.gg', 'discord.com', 'discordapp.com', 'discordapp.net', 'discord.media']],
  ['Reddit', ['reddit.com', 'redd.it', 'redditmedia.com', 'redditstatic.com']],
  ['Pinterest', ['pinterest.com', 'pinimg.com']],
  ['LinkedIn', ['linkedin.com', 'licdn.com']],
  ['Quora', ['quora.com', 'quoracdn.net']],
  ['Truecaller', ['truecaller.com']],
  ['Wikipedia', ['wikipedia.org', 'wikimedia.org']],
  ['GitHub', ['github.com', 'githubusercontent.com', 'githubassets.com', 'github.io']],
  ['Claude', ['anthropic.com', 'claude.ai', 'claude.com']],
  ['ChatGPT', ['openai.com', 'chatgpt.com', 'oaistatic.com', 'oaiusercontent.com']],
  ['Gemini', ['gemini.google.com', 'bard.google.com']],
  ['Copilot', ['copilot.microsoft.com', 'githubcopilot.com']],
  ['DeepSeek', ['deepseek.com']],
  ['Grok', ['grok.com', 'x.ai']],
  ['Perplexity', ['perplexity.ai']],
  ['Hugging Face', ['huggingface.co', 'hf.co']],
  ['T3 Code', ['t3.codes']],
  ['Cursor', ['cursor.sh', 'cursor.com', 'cursorapi.com']],
  ['VS Code', ['vscode.dev', 'vscode-cdn.net', 'vsassets.io', 'visualstudio.com', 'vscode-unpkg.net']],
  ['Postman', ['postman.com', 'getpostman.com']],
  ['npm', ['npmjs.org', 'npmjs.com']],
  ['Docker', ['docker.com', 'docker.io']],
  ['Vercel', ['vercel.com', 'vercel.app']],
  ['Proton', ['proton.me', 'protonmail.com', 'protonvpn.com']],
  ['Tailscale', ['tailscale.com', 'tailscale.io']],
  ['Slack', ['slack.com', 'slack-edge.com', 'slack-msgs.com', 'slack-imgs.com', 'slackb.com']],
  ['Teams', ['teams.microsoft.com', 'teams.live.com', 'teams.cloud.microsoft']],
  ['Outlook', ['outlook.com', 'outlook.office.com', 'outlook.office365.com', 'outlook.live.com']],
  ['OneDrive', ['onedrive.com', 'onedrive.live.com', '1drv.com', '1drv.ms']],
  ['Zoom', ['zoom.us', 'zoom.com']],
  ['JioMeet', ['jiomeet.jio.com', 'jiomeetpro.jio.com']],
  ['Google Meet', ['meet.google.com']],
  ['Gmail', ['mail.google.com', 'gmail.com']],
  ['Google Drive', ['drive.google.com', 'docs.google.com', 'drive.usercontent.google.com']],
  ['Google Maps', ['maps.google.com', 'maps.googleapis.com', 'maps.gstatic.com']],
  ['Google Play', ['play.google.com', 'play.googleapis.com', 'play-fe.googleapis.com', 'play-lh.googleusercontent.com']],
  ['Dropbox', ['dropbox.com', 'dropboxapi.com', 'dropboxusercontent.com']],
  ['Notion', ['notion.so', 'notion.com', 'notion-static.com']],
  ['Figma', ['figma.com']],
  ['Linear', ['linear.app']],
  ['Atlassian', ['atlassian.com', 'atlassian.net', 'jira.com']],
  ['Grammarly', ['grammarly.com', 'grammarly.io']],
  ['Duolingo', ['duolingo.com']],
  ['Steam', ['steamcontent.com', 'steampowered.com', 'steamstatic.com', 'steamserver.net', 'steamcommunity.com']],
  ['PlayStation', ['playstation.net', 'playstation.com', 'sonyentertainmentnetwork.com']],
  ['Xbox', ['xboxlive.com', 'xbox.com']],
  ['Epic Games', ['epicgames.com', 'unrealengine.com', 'epicgames.dev']],
  ['Riot Games', ['riotgames.com', 'riotcdn.net', 'leagueoflegends.com', 'playvalorant.com']],
  ['BGMI', ['battlegroundsmobileindia.com', 'pubgmobile.com', 'igamecj.com', 'proximabeta.com', 'krafton.com']],
  ['Free Fire', ['freefiremobile.com', 'garena.com']],
  ['Call of Duty', ['callofduty.com', 'activision.com', 'demonware.net']],
  ['Battle.net', ['battle.net', 'blizzard.com']],
  ['EA', ['ea.com', 'origin.com']],
  ['Roblox', ['roblox.com', 'rbxcdn.com']],
  ['Minecraft', ['minecraft.net', 'mojang.com', 'minecraftservices.com']],
  ['Ubisoft', ['ubisoft.com', 'ubi.com']],
  ['Nintendo', ['nintendo.net', 'nintendo.com']],
  ['Supercell', ['supercell.com', 'supercell.net', 'clashofclans.com', 'clashroyale.com', 'brawlstars.com']],
  ['GeForce NOW', ['geforcenow.com', 'nvidiagrid.net', 'nvidia.com']],
  ['Amazon', ['amazon.in', 'amazon.com', 'media-amazon.com', 'ssl-images-amazon.com']],
  ['Flipkart', ['flipkart.com', 'flixcart.com']],
  ['Myntra', ['myntra.com', 'myntassets.com']],
  ['Meesho', ['meesho.com']],
  ['Nykaa', ['nykaa.com', 'nykaa.co']],
  ['Swiggy', ['swiggy.com', 'swiggy.in']],
  ['Zomato', ['zomato.com', 'zmtcdn.com']],
  ['Blinkit', ['blinkit.com', 'grofers.com']],
  ['Zepto', ['zeptonow.com', 'zepto.com']],
  ['BigBasket', ['bigbasket.com', 'bbdaily.com']],
  ['PhonePe', ['phonepe.com']],
  ['Paytm', ['paytm.com', 'paytm.in']],
  ['Google Pay', ['pay.google.com']],
  ['CRED', ['cred.club']],
  ['Razorpay', ['razorpay.com']],
  ['HDFC Bank', ['hdfcbank.com', 'hdfcbank.net']],
  ['SBI', ['sbi.co.in', 'onlinesbi.sbi']],
  ['ICICI Bank', ['icicibank.com']],
  ['IRCTC', ['irctc.co.in', 'irctc.com']],
  ['MakeMyTrip', ['makemytrip.com', 'mmtcdn.com']],
  ['BookMyShow', ['bookmyshow.com', 'bmscdn.com']],
  ['Uber', ['uber.com', 'ubercdn.net']],
  ['Ola', ['olacabs.com']],
  ['Rapido', ['rapido.bike']],
  ['Jio', ['jio.com', 'ril.com']],
  ['Apple', ['apple.com', 'mzstatic.com', 'apple-dns.net', 'aaplimg.com', 'cdn-apple.com', 'itunes.apple.com']],
  ['App Store', ['apps.apple.com', 'iosapps.itunes.apple.com', 'osxapps.itunes.apple.com']],
  ['iCloud', ['icloud.com', 'icloud-content.com', 'apple-cloudkit.com']],
  ['Alexa', ['alexa.amazon.com', 'alexa.amazon.in', 'amazonalexa.com']],
  ['Samsung', ['samsung.com', 'samsungcloud.com', 'samsungapps.com', 'samsungosp.com']],
  ['Microsoft', ['microsoft.com', 'windows.com', 'windowsupdate.com', 'live.com', 'office.com', 'office.net', 'msftconnecttest.com', 'bing.com', 'msn.com', 'azure.com', 'skype.com', 'microsoftonline.com']],
  ['Xiaomi', ['mi.com', 'xiaomi.com', 'miui.com', 'xiaomi.net']],
  ['Tuya', ['tuya.com', 'tuyaeu.com', 'tuyain.com', 'tuyaus.com', 'tuyacn.com']],
  ['Speedtest', ['speedtest.net', 'ookla.com', 'fast.com']],
  ['Google', ['google.com', 'gstatic.com', 'googleapis.com', 'gvt1.com', 'gvt2.com', 'googleusercontent.com', 'google.co.in', 'googletagmanager.com']],
];

const SUFFIX_MAP = new Map();
for (const [app, suffixes] of APPMAP) {
  for (const s of suffixes) SUFFIX_MAP.set(s, app);
}

export function appForDomain(domain) {
  let d = String(domain || '').toLowerCase().replace(/\.$/, '');
  while (d) {
    const app = SUFFIX_MAP.get(d);
    if (app) return app;
    const dot = d.indexOf('.');
    if (dot < 0) break;
    d = d.slice(dot + 1);
  }
  return null;
}

export function isBackgroundDomain(domain) {
  const d = String(domain || '').toLowerCase();
  const h = d.split('.')[0] || '';
  if (/^(logs?|telemetry.*|metrics.*|analytics.*|stats|beacons?\d*|push|events?|crash.*|diag.*)$/.test(h)) return true;
  return /\.(logs?|push|telemetry|metrics)\./.test(d);
}
