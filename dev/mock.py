"""Local stand-in for the router API so the UI can be tested on the Mac.
Serves ../router/www and answers /api/x like api.lua: op=state is a schema 2 document
(docs/schema/state.v2.schema.json) built from a real snapshot (fixture.json, Airtel, anonymised)
plus synthetic history, DNS stats, events and flows.

  python3 dev/mock.py [port] [switches]
    --device jio|generic      jio (default): JioRouter AX6000 profile
                              generic: a stock OpenWrt router (ports and rates for wired hosts,
                              a guest SSID, a different ISP, no vendor extras, tcpdump missing)
    --no-wifi        Wi-Fi probe unavailable: no radios, hosts seen only in ARP (link unknown)
    --wired-only     no radios at all (an x86 box): every device is wired
    --no-dns         DNS query logging off: no apps, no lookups, no "using now"
    --no-flows       no conntrack: no live connections, no per-device connections
    --no-flow-bytes  conntrack bytes unusable (hardware offload)
    --no-adblock     ad blocker not installed      --adguard   ad blocker read-only (AdGuard Home)
    --no-block       device blocking unavailable   --no-capture  packet capture unavailable
    --no-geo         geo database missing (Map)
    --remote[=state] Settings → Remote access (dev/mock_remote.py): bare --remote is both set up outside
                     jiospidown; states: fresh running ts-login ts-approval ts-serve ts-serve-failed ts-stopped
                     ts-routes cf-public cf-anyway cf-unreachable cf-connect missing lowmem offline static vendor
    --sites          per-device site lists on (off by default, the public default)
    --health         a regression in health[] (the dashboard banner)
    --sync           Settings → Cloud sync with three destinations (a failing webhook, Prometheus);
                     default: jio has sample Turso if enabled, generic none (dev/mock_sync.py)
    --state=FILE     op=state serves FILE, a real collector's document (plan 12.1), for example
                     tests/golden/airtel-v2/oneshot/stdout.json or `dev/oneshot.sh tests/fixtures/generic/jio-pppoe`;
                     the other calls stay synthetic
    --empty          a brand-new install: no devices, history, events or insights yet (Channels: no neighbours)
    --radar=N        Channels: radar hits on 5 GHz this week (default 1; 0: back at the set 160 MHz)
    --radar-min=N    Channels: the last radar hit N minutes ago (default 60; under 30: Restore must wait)
    --read-only-channels  Channels: a router that cannot change channels (no buttons)
    --unread-busy    Channels: no busy reading for the 5 GHz channels in use or any 2.4 GHz channel (after a reboot)
    --queue          a package install whose collector is slow: every write answers 202 { queued }
                     and the page asks op=result&id= for the outcome (dev/mock_spool.py)
    --setup jio|ap|bare      first run: the dashboard is the setup wizard (www/setup.html) until
                     it is applied; setup code 7kq2m-9xd4w-fpr3t-zh8cn-v6jep2 (dev/mock_setup.py).
                     Without it, /api/setup/* still answers (state complete) for "Run setup again".
  MOCK_INS=fresh|none, MOCK_WIFI=none, MOCK_LT=none work as before.
Writes refuse bad arguments as spool.validate does (dev/mock_spool.py). The answers are held to the
router's by the contract examples (tests/contract/, dev/contract_test.py).
Sign-in works like api.lua: POST op=login {key} or {handoff} sets an HttpOnly cookie, op=logout
clears it, and every POST needs the X-Jiospidown: 1 header
or a JSON content type. The LuCI hand-off code is
00000000000000000000000000000000 (once per mock start): open /#luci=<that>.
`dev/check-schema.py` imports this file and validates state() in every switch combination."""
import json, random, re, time, math, os, sys, struct
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mock_setup, mock_sync, mock_remote, mock_spool, mock_channels
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
from urllib.parse import urlparse, parse_qs
HERE = os.path.dirname(os.path.abspath(__file__))
WWW = os.path.join(HERE, '..', 'router', 'www')
KEY = 'devkey'
FX = json.load(open(os.path.join(HERE, 'fixture.json')))
SWITCHES = ['no-wifi', 'wired-only', 'no-dns', 'no-flows', 'no-flow-bytes', 'no-adblock', 'adguard', 'no-block', 'no-capture', 'no-geo', 'remote', 'sites', 'health', 'sync', 'empty', 'queue', 'read-only-channels', 'unread-busy']
OPT = {'device': 'jio'}
def configure(argv):
    """Set the switches (a list like ['--device', 'generic', '--no-dns']); returns the port, if one was given."""
    OPT.clear(); OPT['device'] = 'jio'; port = None; it = iter(argv)
    for a in it:
        if a == '--setup': OPT['setup'] = next(it, 'jio')
        elif a.startswith('--setup='): OPT['setup'] = a.split('=', 1)[1]
        elif a.startswith('--remote='): OPT['remote'] = a.split('=', 1)[1]
        elif a.startswith('--state='): OPT['state'] = a.split('=', 1)[1]
        elif a.startswith('--radar='): OPT['radar'] = int(a.split('=', 1)[1])
        elif a.startswith('--radar-min='): OPT['radar_min'] = int(a.split('=', 1)[1])
        elif a == '--device': OPT['device'] = next(it, 'jio')
        elif a.startswith('--device='): OPT['device'] = a.split('=', 1)[1]
        elif a.startswith('--') and a[2:] in SWITCHES: OPT[a[2:]] = True
        elif a.isdigit(): port = int(a)
        else: raise SystemExit(f'mock.py: unknown argument {a}\n' + __doc__)
    if OPT['device'] not in ('jio', 'generic'): raise SystemExit('mock.py: --device is jio or generic')
    if OPT.get('setup', 'jio') not in mock_setup.SCEN: raise SystemExit('mock.py: --setup is ' + '|'.join(mock_setup.SCEN))
    FEATURES['per_device_domains'] = bool(OPT.get('sites'))
    mock_sync.reset(OPT['device'], bool(OPT.get('sync')), FX)
    if OPT.get('remote') is True: OPT['remote'] = 'outside'
    REMOTE[0] = mock_remote.Remote(OPT.get('remote') or 'fresh', vendor=False)
    SETUP[0] = mock_setup.Setup(OPT.get('setup') or 'jio', bool(OPT.get('setup')))
    return port
SETUP = [None]
REMOTE = [None]
FEATURES = {'per_device_domains': False}
HANDOFF = ['0' * 32]   # the one LuCI hand-off code this mock accepts (once)
HOMEORG = lambda: 'JioFiber' if OPT['device'] == 'jio' else 'Example Fibre'   # who the WAN address belongs to (map: "inside <ISP>")
rnd = random.Random(7)
T0 = time.time()
names, blocked, caps = {}, {}, {}
DOMS = {
 '192.168.1.11': [('cache8-del1.steamcontent.com', 420), ('api.steampowered.com', 80), ('gateway.discord.gg', 40), ('www.msftconnecttest.com', 6)],
 '192.168.1.5': [('api.anthropic.com', 210), ('github.com', 90), ('www.google.com', 60), ('gateway.icloud.com', 33)],
 '192.168.1.8': [('www.youtube.com', 140), ('rr4---sn-ci5gup.googlevideo.com', 120), ('www.netflix.com', 30)],
 '192.168.1.12': [('accounts.google.com', 40), ('signaler-pa.clients6.google.com', 30), ('config.extension.grammarly.com', 12)],
 '192.168.1.15': [('ssl.gstatic.com', 30), ('api-pm.stayfreeapps.com', 14), ('i.instagram.com', 60), ('mmg.whatsapp.net', 22)],
 '192.168.1.13': [('i.instagram.com', 120), ('graph.whatsapp.net', 44), ('gateway.icloud.com', 20)],
 '192.168.1.14': [('www.youtube.com', 40), ('connectivitycheck.gstatic.com', 10)],
 '192.168.1.6': [('gateway.icloud.com', 20), ('open.spotify.com', 18)],
 '192.168.1.2': [('a1.tuyain.com', 6)],
}
APP = {'steam':'Steam','discord':'Discord','msftconnecttest':'Microsoft','anthropic':'Claude','github':'GitHub','google':'Google','gstatic':'Google','icloud':'iCloud',
       'youtube':'YouTube','googlevideo':'YouTube','netflix':'Netflix','grammarly':'Grammarly','instagram':'Instagram','whatsapp':'WhatsApp','spotify':'Spotify','tuya':'Tuya'}
def appof(d):
    for k, v in APP.items():
        if k in d: return v
def series(n, step, peak):
    out = {'d': [], 'u': [], 'w': [], 'c': []}
    for i in range(n):
        h = ((time.time() - (n - i) * step) / 3600 + 5.5) % 24
        b = 1.5 + rnd.random() * 3
        if (19 <= h < 23.5 or 6 <= h < 10): b += (20 + rnd.random() * peak) if rnd.random() < .35 else 5 + rnd.random() * 25
        out['d'].append(round(b, 1)); out['u'].append(round(b * .08 + rnd.random() * 3, 1)); out['w'].append(round(b * 1.1, 1)); out['c'].append(int(700 + b * 4 + rnd.random() * 200))
    return out
HIST = {'h1': series(60, 60, 170), 'd1': series(144, 600, 170), 'w1': series(168, 3600, 120), 'm1': series(120, 21600, 90)}
SEC = {'h1': 60, 'd1': 600, 'w1': 3600, 'm1': 21600}
TOT = {k: {'rx_bytes': int(sum(h['d']) * 1e6 / 8 * SEC[k]), 'tx_bytes': int(sum(h['u']) * 1e6 / 8 * SEC[k]), 'wifi_bytes': int(sum(h['w']) * 1e6 / 8 * SEC[k]),
           'span_s': len(h['d']) * SEC[k] if k != 'm1' else 11 * 86400} for k, h in list(HIST.items())}
# what devices announce over mDNS (see mdns_parse in collector.lua)
MDNS = {'192.168.1.8': {'name': 'Living room TV', 'model': '55C6K', 'maker': 'TCL', 'services': ['airplay']},
        '192.168.1.5': {'name': 'Studio MacBook Air', 'model': 'Mac16,12', 'maker': None, 'services': ['airplay', 'companion', 'raop']},
        '192.168.1.12': {'name': 'Bedroom speaker', 'model': 'Google Nest Mini', 'maker': None, 'services': ['cast']},
        '192.168.1.10': {'name': 'Kitchen iPad', 'model': 'iPad13,18', 'maker': None, 'services': ['companion']}}
EVENTS = []
for d in FX['devices']:
    k = d['link']
    EVENTS.append([int(T0 - rnd.randint(600, 8000)), d['mac'], 'join', f"Connected to {k['ssid']} at {k['signal_dbm']} dBm on channel {k['channel']}." if k['type'] == 'wifi' else 'Connected by cable.'])
EVENTS.append([int(T0 - 1500), 'f8:ab:05:93:25:3c', 'warn', 'Heavy download: 196 Mbps.'])
EVENTS.append([int(T0 - 900), '3e:72:1f:cb:19:71', 'warn', 'Weak signal: -76 dBm. Link rate 144 Mbps.'])
EVENTS.append([int(T0 - 5400), 'router', 'crash', 'Router crashed and restarted. Kernel crash in the Wi-Fi driver (rtk_wifi6), function rtw_core_upd_txreq_ts.'])
EVENTS.append([int(T0 - 86400 * 3), 'router', 'ssh', 'SSH was switched off (setting was "Disable"). jiospidown switched it back on for the LAN.'])
EVENTS.append([int(T0 - 86400 * 2), 'router', 'reboot', 'Router restarted after a power cut or a press of the power button.'])
EVENTS.sort()
FEED = []

# insights rollups (see "insights" in collector.lua). MOCK_INS=fresh pretends jiospidown was
# installed two hours ago; MOCK_INS=none answers 404 like a brand-new install.
def ins(nd=None, skip=0):
    mode = os.environ.get('MOCK_INS', '')
    r = random.Random(11 + skip); now = time.time(); lt = time.localtime(now)
    nd = nd or (1 if mode == 'fresh' else 33)
    PROF = {'f8:ab:05:93:25:3c': (lambda w, h: (h >= 14 or h <= 2) and r.random() > .2, {'Steam': 4, 'Riot Games': 3, 'YouTube': 1.5, 'Discord': 1, '~bulk': 2}),
            '62:be:31:20:1e:69': (lambda w, h: w < 5 and 10 <= h <= 19 and r.random() > .15 or 21 <= h <= 23 and r.random() > .6, {'GitHub': 3, 'Claude': 3, 'T3 Code': 2, 'Spotify': 1.5, 'Slack': 1.2, 'YouTube': 1}),
            '38:9b:73:a5:4d:ca': (lambda w, h: 19 <= h <= 23 and r.random() > .25 or w >= 5 and 9 <= h <= 12 and r.random() > .5, {'YouTube': 3, 'Netflix': 1.2, 'JioHotstar': 1}),
            '7e:29:99:fd:af:e5': (lambda w, h: (h >= 8 or h <= 1) and r.random() > .45, {'Instagram': 2, 'YouTube': 1, 'WhatsApp': 1, 'Spotify': .8, 'X': .5, '~other': 1}),
            'd6:49:3c:9d:5c:34': (lambda w, h: 21 <= h <= 23 and r.random() > .5, {'YouTube': 1, 'Netflix': .4}),
            'd8:d6:68:99:7f:5c': (lambda w, h: r.random() > .97, {})}
    days, out = {}, []
    for j in range(nd - 1, skip - 1, -1):
        t0 = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday - j, 0, 0, 0, 0, 0, -1)); dl = time.localtime(t0); w = (dl.tm_wday)
        last = lt.tm_hour if j == 0 else 23
        firsth = max(0, lt.tm_hour - 2) if mode == 'fresh' else 0
        p, pn, pl, ii, ia = [0] * 24, [0] * 24, [0] * 24, [0] * 24, [0] * 24
        dev = {}
        for h in range(firsth, last + 1):
            ev = 20 <= h <= 22
            n = 120 if h < last or j else max(1, int(lt.tm_min * 2))
            base = 8 + r.random() * 2 + (4 + r.random() * 6 + (14 if j % 5 == 1 else 0) if ev else (3 if h in (19, 23) else 0))
            p[h] = round(base * n, 1); pn[h] = n; pl[h] = int(n * (.006 if ev else 0) * r.random() * 2)
            ii[h] = round((2 + r.random()) * n, 1); ia[h] = n
            for mac, (f, apps) in PROF.items():
                if f(w, h):
                    v = dev.setdefault(mac, {'h': [0] * 24, 's': {}}); v['h'][h] = r.randint(15, 60)
                    for a, wt in apps.items():
                        if r.random() < .5: v['s'][a] = v['s'].get(a, 0) + int(wt * r.randint(200, 900))
        frac = (last + 1) / 24
        geo = geomock(r, dev)
        days[time.strftime('%Y-%m-%d', dl)] = {'p': p, 'pn': pn, 'pl': pl, 'i': ii, 'ia': ia, 'dev': dev, 'geo': geo,
                                              'rx': int((25e9 + r.random() * 30e9) * frac), 'tx': int((2e9 + r.random() * 3e9) * frac)}
    if mode != 'fresh' and not skip:
        for ago, h, m, mins, kind, how in [(25, 8, 25, 31, 'power', 'boot'), (16, 21, 12, 6, 'drop', 'line'), (11, 3, 12, 2, 'restart', 'boot'), (6, 23, 47, 3, 'drop', 'noinet'), (3, 10, 33, 41, 'power', 'boot')]:
            s0 = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday - ago, h, m, 0, 0, 0, -1)); out.append([int(s0), int(s0 + mins * 60), kind, how])
    if skip: return {'days': days, 'out': out}
    nowdev = {m: {'s': {a: v // 40 for a, v in x['s'].items()}} for m, x in list(days[time.strftime('%Y-%m-%d', lt)]['dev'].items())[:4]}
    now_ = geomock(r, nowdev); now_['t'] = int(now)
    now_['top'] = [{'d': 'rr4---sn-ci5gup-qxas.googlevideo.com', 'a': 'YouTube', 's': 900, 'cc': 'IN', 'h': 'rdns', 'ms': 5, 'k': 'DEL', 'o': 'Google'},
                   {'d': 'valve904.steamcontent.com', 'a': 'Steam', 's': 700, 'cc': 'SG', 'h': 'regl', 'ms': 62, 'o': 'Valve'},
                   {'d': 'x.com', 'a': 'X', 's': 300, 'cc': 'IN', 'h': 'hdr', 'ms': 3.8, 'k': 'DEL', 'o': 'Cloudflare'},
                   {'d': 'chatgpt.com', 'a': 'ChatGPT', 's': 250, 'cc': 'IN', 'h': 'hdr', 'ms': 52, 'k': 'HYD', 'o': 'Cloudflare'},
                   {'d': 'api.anthropic.com', 'a': 'Claude', 's': 200, 'cc': 'IN', 'h': 'lat', 'ms': 2.4},
                   {'d': 'auth.grammarly.com', 'a': 'Grammarly', 's': 120, 'cc': 'US', 'h': 'rdns', 'ms': 270, 'k': 'us-east-1', 'o': 'Amazon'},
                   {'d': 'gateway.icloud.com', 'a': 'iCloud', 's': 90, 'cc': '?N', 'h': 'lat', 'ms': 48, 'o': 'Apple'},
                   {'d': 'api.github.com', 'a': 'GitHub', 's': 60, 'cc': 'IN', 'h': 'regl', 'ms': 36, 'o': 'Microsoft'}]
    return {'v': 1, 'days': days, 'out': out, 'now': now_, 'home_org': HOMEORG()}
# where each app's data goes in the mock: [(country, owner, share)]; '~' = owner not in the curated list
GEOAPP = {'YouTube': [('IN', 'Jio', .55), ('IN', 'Google', .4), ('SG', 'Google', .05)], 'Netflix': [('IN', 'Jio', .8), ('IN', 'Netflix', .2)],
          'JioHotstar': [('IN', 'Akamai', .7), ('IN', 'Jio', .3)], 'Steam': [('IN', 'Valve', .3), ('SG', 'Valve', .5), ('US', 'Akamai', .2)],
          'Riot Games': [('SG', 'Riot Games', .7), ('IN', 'Amazon', .3)], 'Discord': [('IN', 'Cloudflare', .5), ('US', 'Google', .5)],
          'GitHub': [('US', 'GitHub', .4), ('US', 'Fastly', .3), ('US', 'Cloudflare', .3)], 'Claude': [('US', 'Google', .7), ('US', 'Cloudflare', .3)], 'T3 Code': [('US', 'Amazon', .6), ('DE', 'Hetzner', .4)],
          'Spotify': [('NL', 'Google', .5), ('IN', 'Fastly', .5)], 'Slack': [('IN', 'Amazon', .5), ('US', 'Amazon', .5)], 'Instagram': [('IN', 'Meta', .6), ('SG', 'Meta', .4)],
          'WhatsApp': [('IN', 'Meta', .5), ('SG', 'Meta', .5)], 'X': [('US', 'X', .5), ('IN', 'Fastly', .3), ('IN', 'Apple', .2)], '~other': [('IN', 'Jio', .3), ('IE', 'Microsoft', .3), ('JP', 'Oracle', .1), ('?N', '~', .1), ('?M', 'Cloudflare', .1), ('?A', '~', .1)],
          '~bulk': [('US', 'Microsoft', .6), ('IN', 'Akamai', .4)]}
def geomock(r, dev):
    g = {'v': 2, 'c': {}, 'o': {}, 'ca': {}, 'dg': {}, 'sr': {}, 'ai': 0}
    for mac, x in dev.items():
        dg = g['dg'].setdefault(mac, {'c': {}, 'o': {}})
        for a, v in x['s'].items():
            for cc, o, sh in GEOAPP.get(a, [('IN', '~', 1)]):
                b = int(v * 2e5 * sh * (.7 + r.random() * .6))
                if o == 'Jio': o = HOMEORG()
                for d in (g, dg): d['c'][cc] = d['c'].get(cc, 0) + b; d['o'][o] = d['o'].get(o, 0) + b
                src = 'hdr' if o in ('Cloudflare', 'Fastly') else 'rdns' if o in ('Google', 'Meta') and cc != 'IN' else 'wait' if cc[0] == '?' else 'regl' if cc != 'IN' else 'lat'
                g['sr'][src] = g['sr'].get(src, 0) + b
                if o == HOMEORG() and cc == 'IN': g['ai'] += b; dg['ai'] = dg.get('ai', 0) + b
                ca = g['ca'].setdefault(cc, {}); ca[a] = ca.get(a, 0) + b
    return g
# Wi-Fi coverage: the phone "walks" between rooms; MOCK_WIFI=none pretends the page is opened remotely
WIFI = {'rooms': [{'n': 'Living room', 'r': {'5': {'sig': -41, 'link': 1201, 'rt': 2.1, 'dev': '7e:29:99:fd:af:e5', 't': 0}, '2.4': {'sig': -35, 'dev': '7e:29:99:fd:af:e5', 't': 0}}},
                  {'n': 'Bedroom', 'r': {'5': {'sig': -63, 'link': 720, 'rt': 4.0, 'dev': '7e:29:99:fd:af:e5', 't': 0}}},
                  {'n': "Roommate's room", 'r': {'5': {'sig': -74, 'link': 156, 'rt': 14.2, 'dev': '7e:29:99:fd:af:e5', 't': 0}, '2.4': {'sig': -64, 'dev': '7e:29:99:fd:af:e5', 't': 0}}},
                  {'n': 'Balcony', 'r': {}}]}
WTX = [1000, 40]
PQ = {}
LT = {}
def wifi(op, body):
    if op == 'wifi_save':
        n = str(body.get('room', ''))[:32]; r = next((x for x in WIFI['rooms'] if x['n'] == n), None)
        if not r: r = {'n': n, 'r': {}}; WIFI['rooms'].append(r)
        if not body.get('only'): r['r'][str(body.get('band'))] = {'sig': round(body['sig']), 'link': body.get('link'), 'rt': body.get('rt'), 'dev': body.get('dev'), 't': int(time.time())}
        return WIFI
    if op == 'wifi_del':
        WIFI['rooms'] = [x for x in WIFI['rooms'] if x['n'] != body.get('room')]; return WIFI
    if os.environ.get('MOCK_WIFI') == 'none': return {'rooms': WIFI['rooms']}
    WTX[0] += random.randint(40, 120); WTX[1] += random.randint(0, 9)
    return {'rooms': WIFI['rooms'], 'ip': '192.168.1.15', 'mac': '7e:29:99:fd:af:e5',
            'sta': {'sig': random.randint(-73, -68), 'band': '5', 'ssid': 'wifi-6-5G', 'link': random.choice([292, 324, 360]), 'txp': WTX[0], 'txr': WTX[1], 'idle': 20}}
GENERIC_WIRED = {'00:11:32:a7:41:0e': ('lan2', 1000, 4e6), 'b4:0a:d8:5e:19:62': ('lan3', 1000, 2.2e7)}
def device_profile(s):
    """--device jio|generic: JioRouter AX6000 or stock OpenWrt router."""
    if OPT['device'] not in ('jio', 'generic'): return
    c = s['caps']; c['profile'] = 'jiorouter-ax6000' if OPT['device'] == 'jio' else 'generic'; c['vendor'] = []
    c['wifi'] = {'ok': True, 'src': 'hostapd+iw'}; c['wired_hosts'] = {'ok': True, 'src': 'neigh+fdb'}
    c['host_rates'] = {'ok': True, 'src': 'station,port', 'wired': 'port'}
    c['flow_bytes'] = {'ok': True, 'coverage_pct': 97, 'measured': int(time.time() - 120), 'offload': {'software': True, 'hardware': False, 'wed': False}}
    c['block'] = {'ok': True, 'src': 'nft'}; c['capture'] = {'ok': False, 'why': 'tcpdump_missing'}; c['sync'] = {'ok': False, 'why': 'not_configured'}
    s['router'].update({'model': 'JioRouter AX6000 (JIDU6101)', 'soc': 'MediaTek MT7986A', 'firmware': 'OpenWrt 25.12.6', 'kernel': '6.12.31', 'hostname': 'OpenWrt', 'temp_c': 48.5})
    s['router']['storage'] = [{'role': 'data', 'path': '/srv/jiospidown', 'tier': 'flash', 'mode': 'flash', 'total_bytes': 146800640, 'free_bytes': 120000000},
                              {'role': 'run', 'path': '/tmp/jiospidown', 'tier': 'ram', 'total_bytes': 260046848, 'free_bytes': 255000000}]
    s['wan'].update({'ifname': 'pppoe-wan', 'phys_ifname': 'wan', 'isp': 'Example Fibre', 'ip6': '2001:db8::7', 'prefix6': '2001:db8:1200::/56', 'home_cc': 'IN'})
    s['router'].setdefault('self', {})['write_budget_bytes'] = 25 * 1048576
    s['lan']['segments'] = [{'id': 'lan', 'ifname': 'br-lan', 'role': 'lan', 'ip4': '192.168.1.1', 'cidr4': '192.168.1.0/24', 'prefixes6': ['2001:db8:1200::/64']},
                            {'id': 'guest', 'ifname': 'br-guest', 'role': 'guest', 'ip4': '192.168.5.1', 'cidr4': '192.168.5.0/24', 'prefixes6': []}]
    for i, r in enumerate(s['radios']):
        r['phy'] = f'phy{i}'; r['noise_dbm'] = -92
        for j, b in enumerate(r['bss']): b['ifname'] = f'phy{i}-ap{j}'; b['ssid'] = 'Home'
    s['radios'][0]['bss'].append({'ifname': 'phy0-ap1', 'ssid': 'Home-guest', 'bssid': None, 'segment': 'guest', 'hidden': False, 'stations': 0})
    for d in s['devices']:
        k = d['link']
        if k['type'] == 'wifi': k['ssid'] = 'Home'; k['ifname'] = 'phy%s-ap0' % k['radio'][-1]
        elif d['mac'] in GENERIC_WIRED: k['port'], k['speed_mbps'], _ = GENERIC_WIRED[d['mac']]; d['rate_src'] = 'port'
    s['vendor'] = {}
def caps_switches(s):
    c = s['caps']
    if OPT.get('no-wifi') or OPT.get('wired-only'):
        c['wifi'] = {'ok': False, 'why': 'no_radios' if OPT.get('wired-only') else 'wifi_none'}; c['wifi_retries'] = {'ok': False, 'why': 'no_radios'}
        s['radios'] = []; s['wifi_health'] = {'retry_hist': {}}
        for d in s['devices']:
            if OPT.get('wired-only'): d['link'] = {'type': 'wired', 'port': 'lan%d' % (int(d['ip4'].split('.')[-1]) % 4 + 1), 'speed_mbps': 1000}; d['rate_src'] = 'port'
            else: d['link'] = {'type': 'unknown'}; d['rate_src'] = 'flows'
    if OPT.get('no-dns'):
        c['dns'] = {'ok': False, 'src': 'dnsmasq', 'why': 'logging_off'}; c['dns_blocked'] = {'ok': False, 'why': 'logging_off'}
    if OPT.get('no-flows'): c['flows'] = {'ok': False, 'why': 'conntrack_missing'}; c['flow_bytes'] = {'ok': False, 'why': 'conntrack_missing'}
    if OPT.get('no-flow-bytes'): c['flow_bytes'] = {'ok': False, 'why': 'hw_offload', 'coverage_pct': 12, 'offload': {'software': True, 'hardware': True, 'wed': True}}
    if OPT.get('no-adblock'): c['adblock'] = {'ok': False, 'why': 'not_installed'}
    if OPT.get('adguard'): c['adblock'] = {'ok': True, 'src': 'adguard', 'managed': False}
    if OPT.get('no-block'): c['block'] = {'ok': False, 'why': 'firewall_unsupported'}
    if OPT.get('no-capture'): c['capture'] = {'ok': False, 'why': 'tcpdump_missing'}
    if OPT.get('no-geo'): c['geo'] = {'ok': False, 'why': 'geo_db_missing'}
    if OPT.get('empty'): s['devices'] = []
def state():
    t = time.time()
    s = json.loads(json.dumps(FX))
    device_profile(s); caps_switches(s)
    c, empty, logging, flows_ok = s['caps'], OPT.get('empty'), not OPT.get('no-dns'), not OPT.get('no-flows')
    s['ts'] = int(t)
    r = s['router']
    r['uptime_s'] = int(FX['router']['uptime_s'] + t - T0)
    r['cpu_pct'] = round(8 + rnd.random() * 8, 1)
    r['cpu_hist'] = [round(7 + rnd.random() * 10, 1) for _ in range(60)]
    r['mem_hist'] = [round(54 + rnd.random() * 2, 1) for _ in range(60)]
    tot = 0
    apps = {}
    for d in s['devices']:
        k, ip = d['link'], d['ip4']
        base = {'192.168.1.11': 190e6, '192.168.1.5': 3e6, '192.168.1.8': 6e6, '192.168.1.13': 1.5e6}.get(ip, 2e4 + rnd.random() * 3e5)
        if d['mac'] in GENERIC_WIRED: base = GENERIC_WIRED[d['mac']][2]
        if d['rate_src']:
            d['down_bps'] = int(base * (0.85 + rnd.random() * .3)); d['up_bps'] = int(d['down_bps'] * .05)
            d['spark_down_mbps'] = [round(base * (0.8 + rnd.random() * .4) / 1e6, 2) for _ in range(30)]
            d['act'] = [round(max(0, (base / 1e6) * (0.2 + rnd.random()) * (1 if rnd.random() < .7 else .1)), 2) for _ in range(96)]
        else: d['down_bps'] = d['up_bps'] = None; base = 0
        tot += base
        if k['type'] == 'wifi':
            d['sig_hist'] = [k['signal_dbm'] + rnd.randint(-4, 4) for _ in range(96)]
            k['connected_s'] = int(t - T0 + rnd.randint(300, 7000))
        d['name'] = names.get(d['mac']); d['blocked'] = blocked.get(d['mac'], False)
        doms = DOMS.get(ip, []) if logging else []
        a = {}
        for dom, v in doms:
            ap = appof(dom)
            if ap: a[ap] = a.get(ap, 0) + v; apps[ap] = apps.get(ap, 0) + v
        d['dns'] = {'apps': sorted([[n, v] for n, v in a.items()], key=lambda x: -x[1]), 'blocked_today': rnd.randint(0, 40) if AB['on'] else 0}
        if FEATURES['per_device_domains']: d['dns']['domains'] = [[n, v] for n, v in doms]
        ua = [[n, rnd.randint(1, 6) if i < 2 else 0, int(t - (0 if i < 2 else rnd.randint(30, 500))), 0] for i, (n, _) in enumerate(d['dns']['apps'])]
        d['using'] = {'apps': ua if flows_ok else [], 'sites': [['warp.dev', 3], ['akadns.net', 1]] if ip == '192.168.1.5' and flows_ok else [], 'ips': rnd.randint(0, 20) if flows_ok else None,
                      'p2p': [6881, 84] if ip == '192.168.1.11' and flows_ok else None, 'cast': None, 'castto': None}
        if not flows_ok: d['flows'] = []
        elif not c['flow_bytes']['ok']: d['flows'] = [f[:3] + [None] + f[4:] for f in d['flows']]
        if ip in MDNS and c['mdns']['ok']: d['mdns'] = MDNS[ip]
    # the Mac is mirroring to the TV over AirPlay
    by = {d['ip4']: d for d in s['devices']}
    if '192.168.1.8' in by and '192.168.1.5' in by and flows_ok:
        tv, mac = by['192.168.1.8'], by['192.168.1.5']
        if tv['down_bps'] is not None: mac['up_bps'] = int(tv['down_bps'] * 1.05)
        tv['using']['cast'] = {'from': mac['mac'], 'kind': 'AirPlay'}; mac['using']['castto'] = {'to': tv['mac'], 'kind': 'AirPlay'}
    s['offline'] = [] if empty else [
        {'mac': 'f8:ab:05:17:44:94', 'ip4': '192.168.1.7', 'last_seen': int(t - 5400), 'name': names.get('f8:ab:05:17:44:94'), 'blocked': blocked.get('f8:ab:05:17:44:94', False)},
        {'mac': '60:32:b1:18:25:30', 'ip4': '192.168.1.3', 'last_seen': int(t - 20000), 'name': None, 'blocked': False}]
    w = s['wan']
    tot = tot or 2.4e6
    w['down_bps'] = int(tot * 1.02); w['up_bps'] = int(tot * .05)
    w['today_rx_bytes'] = int(48e9 + (t - T0) * 2e7); w['today_tx_bytes'] = int(3.1e9)
    w['spark_down_mbps'] = [round(tot / 1e6 * (0.9 + rnd.random() * .2), 1) for _ in range(60)]
    r['conntrack'] = {'count': 929, 'max': 40960} if flows_ok else None
    if empty:
        s['history'] = {k: {'d': [], 'u': [], 'w': [], 'c': []} for k in SEC}; s['history']['totals'] = {}
    else:
        s['history'] = dict(HIST); s['history']['totals'] = TOT
    s['dns'] = {'source': 'dnsmasq', 'logging': logging,
                'today': {'queries': 18402 + int(t - T0), 'cached': 9100, 'forwarded': 6200, 'failed': 12, 'blocked': 1873 if AB['on'] else 0} if logging else
                         {'queries': None, 'cached': None, 'forwarded': None, 'failed': None, 'blocked': None},
                'apps': sorted([[k, v] for k, v in apps.items()], key=lambda x: -x[1])}
    if flows_ok and not empty and rnd.random() < .7 and any(DOMS.get(x['ip4']) for x in s['devices']):
        d = rnd.choice([x for x in s['devices'] if DOMS.get(x['ip4'])])
        dom = rnd.choice(DOMS[d['ip4']])[0]
        FEED.append([int(t), d['ip4'], dom, 'tcp' if rnd.random() < .8 else 'udp', 443, rnd.randint(500, 9_000_000)]); del FEED[:-80]
    s['feed'] = [] if not flows_ok else [f[:5] + [f[5] if c['flow_bytes']['ok'] else None] for f in FEED]
    s['days'] = [] if empty else ['2026-11-29', '2026-11-30', '2026-12-01', '2026-12-02', '2026-12-03', '2026-12-04', '2026-12-05']
    s['events'] = [] if empty else [e for e in EVENTS if e[2] not in ('ssh',)]
    if c['adblock']['ok']: s['adblock'] = adstate()
    else: s.pop('adblock', None)
    # per-app bytes (phase 8): only while the connection counters are measured usable
    if c['flow_bytes']['ok'] and not empty:
        s['app_bytes'] = [['YouTube', 2_400_000_000], ['Netflix', 1_100_000_000], ['Instagram', 380_000_000], ['WhatsApp', 52_000_000]]
        for d in s['devices']:
            if d.get('dns') and d['dns'].get('apps'): d['app_bytes'] = [[n, v * 9_000_000] for n, v in d['dns']['apps'][:3]]
    else: s.pop('app_bytes', None)
    s['sync'] = mock_sync.state_sync() if c['sync']['ok'] else {'sinks': []}
    s['wifi_health'] = {'retry_hist': {'5': [0, 0, 0, 1, 1, 2, 6], '2.4': [0, 0, 0, 0, 0, 0, 1]} if s['radios'] else {}}
    s['health'] = [{'id': 'offload_hides', 'level': 'warn', 'since': int(T0 - 600), 'text': 'Hardware offload is hiding traffic from the counters. Per-app data is estimated.',
                    'fix': 'Settings → Health', 'action': None}] if OPT.get('health') else []
    if REMOTE[0]: s['health'] += REMOTE[0].health()
    s['features'] = dict(FEATURES)   # the Settings switches as in effect (op=features changes them)
    if OPT['device'] == 'jio':
        s['jio'] = {
            'wan': {'ifname': 'wan.1015', 'proto': 'dhcp', 'vlan': 1015, 'ipv6_pd': '2001:db8:aa::/56',
                    'clat': {'present': True, 'up': True, 'ifname': '464-clat', 'ip4': '192.0.0.2'},
                    'offload': {'software': True, 'hardware': True, 'wed': True, 'nlbwmon': True}},
            'dot': {'installed': True, 'running': True, 'provider': DOT_PRESET['provider'], 'preset': DOT_PRESET['preset'],
                    'auth_host': DOT_PRESET['auth_host']},
            'storage': {'usb_mounts': [{'path': '/mnt/sda1', 'fstype': 'ext4', 'total_bytes': 128000000000, 'free_bytes': 84000000000, 'at_boot': True}],
                        'smb': {'kind': 'samba4', 'shares': 2, 'running': True},
                        'dlna': {'enabled': True, 'running': True, 'port': 8200, 'name': 'JioMedia'}, 'db_on_usb': True},
            'homelab': {'voice': {'installed': True, 'running': True, 'sip_port': 5061},
                        'printer': {'installed': True, 'running': True, 'port': 9100},
                        'tunnels': [{'ifname': 'wg0', 'kind': 'wireguard', 'up': True}]}
        }
    else:
        s.pop('jio', None)
    return s
DOT_PRESET = {'preset': 'cloudflare', 'provider': 'Cloudflare', 'auth_host': 'cloudflare-dns.com'}
DOT_MAP = {'cloudflare': ('Cloudflare', 'cloudflare-dns.com'), 'quad9': ('Quad9', 'dns.quad9.net'), 'adguard': ('AdGuard Public', 'dns.adguard-dns.com')}
AB = {'on': False, 'since': 0, 'allow': ['spclient.wg.spotify.com']}
ABTOP = [['googleads.g.doubleclick.net', 412], ['app-measurement.com', 298], ['graph.facebook.com', 0], ['ads.mopub.com', 141], ['analytics.tiktok.com', 96], ['securepubads.g.doubleclick.net', 77], ['data.mistat.xiaomi.com', 61]]
def adstate():
    managed = OPT.get('adguard') is None
    on = AB['on'] or not managed; busy = on and time.time() - AB['since'] < 4
    top = [x for x in ABTOP if x[1] and x[0] not in AB['allow']]
    return {'on': on, 'managed': managed, 'busy': busy, 'count': 0 if busy or not on else 80608 - len(AB['allow']), 'updated': int(time.time() - 3 * 3600),
            'blocked_today': 1873 if on and not busy else 0, 'top': top if on and not busy else [], 'allow': AB['allow'] if managed else [], 'msg': None,
            'link': None if managed else 'http://192.168.1.1:3000'}
WRITES = ('rename', 'block', 'unblock', 'capture', 'adblock', 'adblock_update', 'adblock_allow', 'wifi_save', 'wifi_del',
          'features', 'sync_apply', 'sync_remove', 'sync_test', 'chan_set', 'dot_preset',
          'voice_ext_add', 'voice_ext_del', 'voice_ext_reveal', 'voice_prefs', 'voice_trunk', 'voice_core_ctl',
          'voice_ai', 'voice_record', 'voice_webhook', 'voice_rec_del')
VOICE = {
    'prefs': {'sip_port': 5060, 'ws_port': 9444, 'transport': 'udp', 'gateway_host': ''},
    'trunk': {
        'mode': 'hgw', 'host': '127.0.0.1', 'port': 5068, 'transport': 'tls',
        'user': '+911140001234', 'password': 'JioMockTrunkSecret',
        'domain': 'ims.jio.com', 'realm': '', 'outbound_proxy': '', 'user_agent': 'JUICEJFV-1.4.11',
    },
    'ai': {
        'enabled': True, 'provider': 'openai', 'api_key': 'sk-demo-key',
        'model': 'gpt-4o-realtime-preview', 'agent_id': '', 'voice': 'alloy',
        'system_prompt': 'Greet caller politely and ask how to help.', 'answer_after_s': 6, 'mode': 'assistant',
    },
    'record': {
        'enabled': True, 'target': 'usb', 'custom_dir': '',
        'dir': '/mnt/sda1/jiospidown/voice/rec', 'max_mb': 200,
    },
    'webhook': {
        'enabled': False, 'url': '', 'secret': '',
    },
    'core_running': True,
    'extensions': [{'ext': '1001', 'label': 'Primary Phone', 'secret': 'JioMockSip1001Sec', 'created_at': int(time.time()) - 86400}],
    'calls': [
        {'id': 'c1', 'ts': int(time.time()) - 3200, 'dir': 'out', 'peer': '+911122334455', 'ext': '1001', 'dur': 142, 'status': 'answered', 'rec_file': 'call_demo1.wav'},
        {'id': 'c2', 'ts': int(time.time()) - 9800, 'dir': 'in', 'peer': '+919876543210', 'ext': 'ai:openai', 'dur': 28, 'status': 'answered', 'rec_file': 'call_demo2.wav', 'ai_handled': True},
    ],
}
def voice_sample_wav():
    sr, n = 8000, 8000
    samples = bytearray()
    for i in range(n):
        v = int(6500 * math.sin(2 * math.pi * 440.0 * i / sr) * (0.4 + 0.6 * abs(math.sin(math.pi * i / 2000))))
        samples += struct.pack('<h', max(-32768, min(32767, v)))
    hdr = b'RIFF' + struct.pack('<I', 36 + len(samples)) + b'WAVEfmt ' + struct.pack('<IHHIIHH', 16, 1, 1, sr, sr * 2, 2, 16) + b'data' + struct.pack('<I', len(samples))
    return hdr + bytes(samples)
def voice_status():
    vpn_ip = '10.66.66.1' if REMOTE[0] and REMOTE[0].wg.get('managed') else None
    tr = VOICE['trunk']
    ai = VOICE['ai']
    rec = VOICE['record']
    wh = VOICE['webhook']
    running = bool(VOICE.get('core_running', True))
    sip_port = int(VOICE['prefs'].get('sip_port') or 5060)
    ws_port = int(VOICE['prefs'].get('ws_port') or 9444)
    recs = sum(1 for c in VOICE['calls'] if c.get('rec_file'))
    return {
        'v': 1,
        'origin': {'author': 'marufagul', 'repo': 'https://github.com/marufagul/jiospidown', 'module': 'jiospidown-voice-v1'},
        'user_agent': 'JioSpidown-Voice/1.0 (marufagul)',
        'https': {'port': 9443, 'enabled': True, 'listening': True, 'has_tls_lib': True},
        'hosts': {'lan': VOICE['prefs']['gateway_host'] or '192.168.1.1', 'vpn': vpn_ip},
        'gateway': {'kind': 'core' if running else ('juice' if OPT['device'] == 'jio' else 'none'),
                    'juice': OPT['device'] == 'jio', 'core': True, 'core_installed': True, 'core_running': running,
                    'sip_ready': running or OPT['device'] == 'jio',
                    'ports': {'sip_5060': running, 'sip_tls_5061': True, 'juice_5068': OPT['device'] == 'jio', 'juice_https_8443': OPT['device'] == 'jio'}},
        'core': {
            'installed': True, 'running': running, 'version': '1.0.0' if running else None, 'uptime_s': 420 if running else 0,
            'sip_port': sip_port, 'ws_port': ws_port, 'ws_token': 'demo_ws_token_0000',
            'registered_exts': [{'ext': e['ext'], 'ip': '192.168.1.15', 'ua': 'Linphone/5.2'} for e in VOICE['extensions']] if running else [],
            'trunk': {'mode': tr['mode'], 'registered': running and tr['mode'] != 'none', 'code': 200 if (running and tr['mode'] != 'none') else 0},
            'call': {'state': 'idle'},
        },
        'prefs': dict(VOICE['prefs']),
        'trunk': {
            'mode': tr['mode'], 'host': tr['host'], 'port': tr['port'], 'transport': tr['transport'],
            'user': tr['user'], 'has_password': bool(tr.get('password')), 'domain': tr['domain'],
            'realm': tr['realm'], 'outbound_proxy': tr['outbound_proxy'], 'user_agent': tr['user_agent'],
        },
        'ai': {
            'enabled': bool(ai['enabled']), 'provider': ai['provider'], 'has_api_key': bool(ai.get('api_key')),
            'model': ai['model'], 'agent_id': ai['agent_id'], 'voice': ai['voice'],
            'system_prompt': ai['system_prompt'], 'answer_after_s': ai['answer_after_s'], 'mode': ai['mode'],
        },
        'record': {
            'enabled': bool(rec['enabled']), 'target': rec['target'], 'custom_dir': rec['custom_dir'],
            'dir': '' if rec['target'] == 'off' else rec['dir'], 'usb_available': True,
            'max_mb': rec['max_mb'], 'file_count': recs, 'used_kb': recs * 96,
        },
        'webhook': {
            'enabled': bool(wh['enabled']), 'url': wh['url'], 'has_secret': bool(wh.get('secret')),
        },
        'extensions': [{'ext': e['ext'], 'label': e['label'], 'created_at': e['created_at'], 'has_secret': True} for e in VOICE['extensions']],
        'calls': VOICE['calls'],
    }
def write(op, a):
    """(status, body) of a write whose arguments passed mock_spool.validate (actions.lua's answers)."""
    if op == 'voice_ext_add':
        if len(VOICE['extensions']) >= 16: return 400, {'error': 'limit'}
        if any(e['ext'] == a['ext'] for e in VOICE['extensions']): return 400, {'error': 'exists'}
        entry = {'ext': a['ext'], 'label': a.get('label') or f'Device {a["ext"]}', 'secret': f'JioMock{a["ext"]}SecretKey', 'created_at': int(time.time())}
        VOICE['extensions'].append(entry)
        return 200, {'ok': True, 'origin': {'author': 'marufagul', 'repo': 'https://github.com/marufagul/jiospidown', 'module': 'jiospidown-voice-v1'}, 'extension': entry}
    if op == 'voice_ext_del':
        before = len(VOICE['extensions'])
        VOICE['extensions'] = [e for e in VOICE['extensions'] if e['ext'] != a['ext']]
        return (200, {'ok': True, 'removed': a['ext']}) if len(VOICE['extensions']) < before else (400, {'error': 'not_found'})
    if op == 'voice_ext_reveal':
        entry = next((e for e in VOICE['extensions'] if e['ext'] == a['ext']), None)
        return (200, {'ok': True, 'user_agent': 'JioSpidown-Voice/1.0 (marufagul)', 'extension': entry}) if entry else (400, {'error': 'not_found'})
    if op == 'voice_prefs':
        for k in ('sip_port', 'transport', 'gateway_host'):
            if k in a: VOICE['prefs'][k] = a[k]
        return 200, {'ok': True, 'prefs': dict(VOICE['prefs'])}
    if op == 'voice_trunk':
        tr = VOICE['trunk']
        for k in ('mode', 'host', 'port', 'transport', 'user', 'domain', 'realm', 'outbound_proxy', 'user_agent'):
            if k in a and a[k] is not None:
                if k == 'user_agent' and not a[k]: continue
                tr[k] = a[k]
        if a.get('password'): tr['password'] = a['password']
        return 200, {'ok': True, 'mode': tr['mode'], 'origin': {'author': 'marufagul', 'repo': 'https://github.com/marufagul/jiospidown', 'module': 'jiospidown-voice-v1'}}
    if op == 'voice_core_ctl':
        act = a['action']
        if act == 'stop': VOICE['core_running'] = False
        elif act in ('start', 'restart'): VOICE['core_running'] = True
        return 200, {'ok': True, 'action': act}
    if op == 'voice_ai':
        ai = VOICE['ai']
        ai['enabled'] = a['enabled']
        ai['provider'] = a['provider']
        for k in ('model', 'agent_id', 'voice', 'system_prompt', 'answer_after_s', 'mode'):
            if k in a and a[k] is not None: ai[k] = a[k]
        if a.get('api_key'): ai['api_key'] = a['api_key']
        return 200, {'ok': True, 'enabled': ai['enabled'], 'provider': ai['provider'], 'origin': {'author': 'marufagul', 'repo': 'https://github.com/marufagul/jiospidown', 'module': 'jiospidown-voice-v1'}}
    if op == 'voice_record':
        rec = VOICE['record']
        rec['enabled'] = a['enabled']
        for k in ('target', 'custom_dir', 'max_mb'):
            if k in a and a[k] is not None: rec[k] = a[k]
        return 200, {'ok': True, 'enabled': rec['enabled'], 'dir': '' if rec['target'] == 'off' else rec['dir'], 'origin': {'author': 'marufagul', 'repo': 'https://github.com/marufagul/jiospidown', 'module': 'jiospidown-voice-v1'}}
    if op == 'voice_webhook':
        wh = VOICE['webhook']
        wh['enabled'] = a['enabled']
        if 'url' in a: wh['url'] = a['url']
        if a.get('secret'): wh['secret'] = a['secret']
        return 200, {'ok': True, 'enabled': wh['enabled'], 'origin': {'author': 'marufagul', 'repo': 'https://github.com/marufagul/jiospidown', 'module': 'jiospidown-voice-v1'}}
    if op == 'voice_rec_del':
        fn = a['file']
        found = any(c.get('rec_file') == fn for c in VOICE['calls'])
        if not found: return 400, {'error': 'not_found'}
        for c in VOICE['calls']:
            if c.get('rec_file') == fn: c.pop('rec_file', None)
        return 200, {'ok': True, 'removed': fn}
    if op == 'dot_preset':
        p = a['preset']; prov, host = DOT_MAP[p]
        DOT_PRESET.update({'preset': p, 'provider': prov, 'auth_host': host})
        return 200, {'ok': True, 'preset': p, 'provider': prov}
    if op in ('wifi_save', 'wifi_del'): return 200, wifi(op, a)
    if op == 'chan_set': return mock_channels.change(a, OPT)   # dev/mock_channels.py
    if op.startswith('sync_'): return mock_sync.route(op, a, FEATURES, len(FX['devices']))
    if op == 'features':   # Settings switches
        FEATURES.update(a['set']); return 200, {'ok': True, 'features': FEATURES}
    if op.startswith('adblock') and OPT.get('adguard'): return 400, {'error': 'the ad blocker is managed by AdGuard Home'}
    if op == 'adblock': AB['on'] = a['on']; AB['since'] = time.time(); return 200, {'ok': True, 'on': AB['on']}
    if op == 'adblock_update': return 200, {'ok': True}
    if op == 'adblock_allow':
        d = a['domain']; AB['allow'] = [x for x in AB['allow'] if x != d] + ([d] if a.get('allow', True) else []); return 200, {'ok': True}
    m = a['mac']
    if op == 'rename': names[m] = a.get('name') or None; return 200, {'ok': True, 'name': a.get('name', '')}
    if op in ('block', 'unblock') and OPT.get('no-block'): return 400, {'error': 'blocking is not available on this router'}
    if op == 'capture' and OPT.get('no-capture'): return 400, {'error': 'tcpdump is not installed'}
    if op == 'block': blocked[m] = True; return 200, {'ok': True, 'blocked': True}
    if op == 'unblock': blocked.pop(m, None); return 200, {'ok': True, 'blocked': False}
    caps[m] = time.time(); return 200, {'ok': True, 'ready_in': 31}
class H(SimpleHTTPRequestHandler):
    def __init__(self, *a, **k): super().__init__(*a, directory=WWW, **k)
    def log_message(self, *a): pass
    def end_headers(self):   # restarting with other switches (--no-icons) must not be hidden by the browser cache
        self.send_header('Cache-Control', 'no-store'); super().end_headers()
    def j(self, code, obj, extra=None):
        b = json.dumps(obj).encode(); self.send_response(code); self.send_header('Content-Type', 'application/json'); self.send_header('Content-Length', str(len(b)))
        for k, v in (extra or {}).items(): self.send_header(k, v)
        self.end_headers(); self.wfile.write(b)
    def auth(self):
        ck = self.headers.get('Cookie', '')
        return f'jiospidown_key={KEY}' in ck or f'nd_key={KEY}' in ck  # nd_key: rename-shim, one release
    def route(self, method):
        u = urlparse(self.path)
        if u.path.startswith('/lt/'):   # stands in for the history Worker (worker/src/index.ts)
            if os.environ.get('MOCK_LT') == 'none': return self.j(404, {'error': 'not found'})
            H = LT.get('h') or LT.setdefault('h', ins(200, 30))
            ks = sorted(H['days'])
            if u.path == '/lt/hello': return self.j(200, {'n': len(ks), 'first': ks[0], 'last': ks[-1]})
            if u.path == '/lt/days':
                f = parse_qs(u.query).get('from', [''])[0]; time.sleep(.6)
                return self.j(200, {'days': {k: v for k, v in H['days'].items() if k >= f}, 'out': [[int(time.time()) - 86400 * 120, int(time.time()) - 86400 * 120 + 1500, 'drop', 'line']]})
            return self.j(404, {})
        if not u.path.startswith('/api/'):
            if method != 'GET': return self.j(405, {})
            # a page address (/devices, /settings) is the dashboard, like uhttpd's -E /index.html on the router
            if '.' not in u.path and not os.path.isfile(os.path.join(WWW, u.path.lstrip('/'))): self.path = '/index.html' + (('?' + u.query) if u.query else '')
            return super().do_GET()
        if u.path.startswith('/api/setup/'):   # first-run wizard (plan 16.9), dev/mock_setup.py
            def body():
                n = int(self.headers.get('Content-Length', 0) or 0); return json.loads(self.rfile.read(n) or b'{}')
            return mock_setup.route(self, SETUP[0], method, u.path, parse_qs(u.query), body, self.auth())
        if SETUP[0].state != 'complete': return self.j(403, {'error': 'setup'})   # until setup is applied only /api/setup/* answers
        if u.path.startswith('/api/remote/'):   # Settings → Remote access (lib/jiospidown/remote/api.lua), dev/mock_remote.py
            name = u.path[len('/api/remote/'):]
            if name != 'probe':
                if method == 'POST' and self.headers.get('X-Jiospidown') != '1' and not (self.headers.get('Content-Type') or '').lower().startswith('application/json'): return self.j(403, {'error': 'header'})
                if not self.auth(): return self.j(401, {'error': 'key'})
            def rbody():
                n = int(self.headers.get('Content-Length', 0) or 0); return json.loads(self.rfile.read(n) or b'{}')
            return mock_remote.route(self, REMOTE[0], method, name, parse_qs(u.query), rbody)
        q = parse_qs(u.query); op = q.get('op', ['state'])[0]
        if method == 'POST' and self.headers.get('X-Jiospidown') != '1' and not (self.headers.get('Content-Type') or '').lower().startswith('application/json'): return self.j(403, {'error': 'header'})
        if op == 'metrics':   # the Prometheus scrape (sync/metrics.lua): its own bearer token, never the cookie
            if not any(x['type'] == 'metrics' and x.get('enabled') for x in mock_sync.S['sinks']): return self.j(404, {'error': 'metrics are off (Settings → Cloud sync)'})
            return self.j(401, {'error': 'token'})
        if op in ('login', 'logout'):   # like api.lua: the key never lives in a script-readable cookie
            if method != 'POST': return self.j(405, {'error': 'POST'})
            n = int(self.headers.get('Content-Length', 0) or 0); body = json.loads(self.rfile.read(n) or b'{}')
            if op == 'logout': return self.j(200, {'ok': True}, {'Set-Cookie': 'jiospidown_key=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict'})
            ok = body.get('key') == KEY or (body.get('handoff') == HANDOFF[0] and HANDOFF[0] != '')
            if body.get('handoff') == HANDOFF[0]: HANDOFF[0] = ''
            if not ok: time.sleep(1); return self.j(401, {'error': 'key'})
            return self.j(200, {'ok': True}, {'Set-Cookie': f'jiospidown_key={KEY}; Path=/; Max-Age=31536000; HttpOnly; SameSite=Strict'})
        if not self.auth(): return self.j(401, {'error': 'key'})
        if op == 'result':   # a queued write's outcome (--queue)
            i = q.get('id', [''])[0]
            if not re.fullmatch(r'[A-Za-z0-9-]{1,64}', i): return self.j(400, {'error': 'id'})
            r = mock_spool.result(i)
            return self.j(*r) if r else self.j(202, {'queued': i})
        if op == 'state':   # api.lua adds the device that asks
            doc = json.load(open(OPT['state'])) if OPT.get('state') else state()
            return self.j(200, doc | {'you': {'ip': '192.168.1.15', 'mac': '7e:29:99:fd:af:e5'}})
        if op == 'wifi': return self.j(200, wifi(op, {}))
        if op == 'channels': return self.j(200, mock_channels.channels(OPT))   # dev/mock_channels.py
        if op == 'history':   # the router reading old days back from a libSQL destination (sync/admin.lua)
            f = q.get('from', [''])[0]
            if not re.fullmatch(r'\d{4}-\d\d-\d\d', f): return self.j(400, {'error': 'from=YYYY-MM-DD'})
            if not any(x['type'] == 'libsql' and x['enabled'] for x in mock_sync.S['sinks']): answer = (404, {'error': 'no libSQL destination'})
            else:
                H = LT.get('h') or LT.setdefault('h', ins(200, 30)); time.sleep(.4)
                answer = (200, {'days': {k: v for k, v in H['days'].items() if k >= f}, 'out': []})
            return self.j(202, {'queued': mock_spool.submit(answer)}) if OPT.get('queue') else self.j(*answer)
        if op in ('sync', 'history_hello'): return self.j(*mock_sync.route(op, {}, FEATURES, len(FX['devices'])))
        if op == 'voice_status': return self.j(200, voice_status())
        if op == 'voice_rec':
            fn = q.get('file', [''])[0]
            if not re.fullmatch(r'call_[A-Za-z0-9_-]+\.wav', fn): return self.j(400, {'error': 'file'})
            if not any(c.get('rec_file') == fn for c in VOICE['calls']): return self.j(404, {'error': 'not_found'})
            b = voice_sample_wav()
            self.send_response(200); self.send_header('Content-Type', 'audio/wav'); self.send_header('Content-Length', str(len(b)))
            self.send_header('Content-Disposition', f'inline; filename="{fn}"'); self.end_headers(); self.wfile.write(b); return
        if op == 'remote':   # lib/jiospidown/remote_status.lua: read only
            if not OPT.get('remote'): return self.j(200, {'managed': False, 'tailscale': {'installed': False, 'running': False}, 'cloudflare': {'installed': False, 'running': False}})
            return self.j(200, {'managed': False,
                'tailscale': {'installed': True, 'running': True, 'rss_kb': 24576, 'state': 'Running', 'version': '1.80.3', 'name': 'home-router.tail1234.ts.net', 'ip4': '100.101.102.103'},
                'cloudflare': {'installed': True, 'running': True, 'rss_kb': 30112, 'connections': 4, 'version': '2025.1.0'}})
        if op == 'ins':
            if os.environ.get('MOCK_INS') == 'none' or OPT.get('empty'): return self.j(404, {'error': 'no insights yet'})
            o = ins()
            if q.get('map', [''])[0] == '1':   # pretend a location check: 30 servers, one every 2 s, from the first map request
                PQ.setdefault('t0', time.time()); k = min(30, int((time.time() - PQ['t0']) / 2))
                o['pq'] = {'todo': 30 - k, 'done': k, 't': int(time.time()), 't0': int(PQ['t0'])}
            return self.j(200, o)
        if op == 'doctor':   # the collector's doctor report (plan 16.3), here the setup scenario's checks
            if OPT.get('empty'): return self.j(404, {'error': 'no doctor report yet'})
            return self.j(200, {'v': 1, 'checks': SETUP[0].checks(), 'router': SETUP[0].sc['router']})
        if op == 'day':
            d = q.get('date', [''])[0]
            if not re.fullmatch(r'\d{4}-\d\d-\d\d', d): return self.j(400, {'error': 'date'})
            if d == '2026-11-29': return self.j(404, {'error': 'no data for that day'})
            r = random.Random(d); dev = {}
            for x in FX['devices']:
                doms = DOMS.get(x['ip4'], [])
                app = {}
                for k, v in doms:
                    ap = appof(k)
                    if ap: app[ap] = app.get(ap, 0) + v * r.randint(5, 40)
                dev[x['mac']] = {'b': int(r.random() * 9e9), 'q': r.randint(50, 9000), 'dom': {k: v * r.randint(5, 40) for k, v in doms} if FEATURES['per_device_domains'] else {}, 'app': app}
            dev['f8:ab:05:17:44:94'] = {'b': 12_000_000, 'q': 40, 'dom': [], 'app': []}
            return self.j(200, {'day': d, 'dev': dev, 'rx': int(r.random() * 6e10), 'tx': int(r.random() * 5e9), 'dns': r.randint(9000, 40000)})
        if op == 'pcap':
            m = mock_spool.mac(q.get('mac', [''])[0])[0]
            if not m: return self.j(400, {'error': 'mac'})
            if m not in caps: return self.j(404, {'error': 'no capture'})
            b = bytes.fromhex('d4c3b2a1020004000000000000000000ffff000001000000')
            self.send_response(200); self.send_header('Content-Type', 'application/vnd.tcpdump.pcap'); self.send_header('Content-Disposition', f'attachment; filename="{m.replace(":","")}.pcap"'); self.end_headers(); self.wfile.write(b); return
        if method != 'POST': return self.j(405, {'error': 'POST required'})
        n = int(self.headers.get('Content-Length', 0) or 0); body = json.loads(self.rfile.read(n) or b'{}')
        if op in WRITES:   # like api.lua's act(): checked, then run (or queued with --queue)
            clean, why = mock_spool.validate(op, {'set': body} if op == 'features' else body)
            if clean is None: return self.j(400, {'error': why})
            answer = write(op, clean)
            return self.j(202, {'queued': mock_spool.submit(answer)}) if OPT.get('queue') else self.j(*answer)
        r = mock_sync.route(op, body, FEATURES, len(FX['devices'])) if op in ('sync_preview', 'sync_estimate') else None
        return self.j(*r) if r else self.j(400, {'error': 'op'})
    def do_GET(self): self.route('GET')
    def do_POST(self): self.route('POST')
if __name__ == '__main__':
    port = configure(sys.argv[1:]) or 8765
    on = ' '.join(f'--{k}' for k in OPT if k != 'device')
    print(f'http://127.0.0.1:{port}/  (key: {KEY})  device={OPT["device"]} {on}', flush=True)
    if OPT.get('setup'): print(f'setup: http://127.0.0.1:{port}/#setup={mock_setup.PRETTY_CODE}', flush=True)
    ThreadingHTTPServer(('127.0.0.1', port), H).serve_forever()
