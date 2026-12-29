"""Local stand-in for the router API so the UI can be tested on the Mac.
Serves ../router/www and answers /api/x like api.lua: op=state is a schema 2 document
(docs/schema/state.v2.schema.json) built from a real snapshot (fixture.json, Airtel, anonymised)
plus synthetic history, DNS stats, events and flows.

  python3 dev/mock.py [port] [switches]
    --device jio|generic      jio (default): JioRouter AX6000 profile
                              generic: a stock OpenWrt router (ports and rates for wired hosts,
                              a guest SSID, a different ISP, no vendor extras, tcpdump missing)
    --sim-router x86|mips64|wifi7|ax6000
                              simulate a hardware profile for capabilities.v1 (also SIM_ROUTER env)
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
        elif a == '--sim-router': OPT['sim_router'] = next(it, 'ax6000')
        elif a.startswith('--sim-router='): OPT['sim_router'] = a.split('=', 1)[1]
        elif a.startswith('--') and a[2:] in SWITCHES: OPT[a[2:]] = True
        elif a.isdigit(): port = int(a)
        else: raise SystemExit(f'mock.py: unknown argument {a}\n' + __doc__)
    if not OPT.get('sim_router') and os.environ.get('SIM_ROUTER'):
        OPT['sim_router'] = os.environ['SIM_ROUTER']
    if OPT.get('sim_router') and OPT['sim_router'] not in ('x86', 'mips64', 'wifi7', 'ax6000'):
        raise SystemExit('mock.py: --sim-router is x86|mips64|wifi7|ax6000')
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
    sim = OPT.get('sim_router')
    if sim == 'x86':
        c['wifi'] = {'ok': False, 'why': 'no_radios'}; c['wifi_retries'] = {'ok': False, 'why': 'no_radios'}
        s['radios'] = []; s['wifi_health'] = {'retry_hist': {}}
        s['router'].update({'model': 'x86_64 Mini-PC (N100)', 'soc': 'Intel N100', 'firmware': 'OpenWrt 25.12.0', 'kernel': '6.12.18'})
        for d in s['devices']:
            d['link'] = {'type': 'wired', 'port': 'enp%ds0' % (int(d['ip4'].split('.')[-1]) % 4 + 1), 'speed_mbps': 2500}; d['rate_src'] = 'port'
    elif sim == 'mips64':
        s['router'].update({'model': 'TP-Link Archer C7 v5', 'soc': 'Qualcomm QCA9563 (MIPS)', 'firmware': 'OpenWrt 23.05.5', 'kernel': '5.15.167',
                            'mem_total_bytes': 64 * 1048576, 'mem_avail_bytes': 11 * 1048576})
        c['adblock'] = {'ok': False, 'why': 'low_ram_tier'}
    elif sim == 'wifi7':
        s['router'].update({'model': 'Banana Pi BPI-R4 (Wi-Fi 7)', 'soc': 'MediaTek MT7988A', 'firmware': 'OpenWrt 25.12.0', 'kernel': '6.12.31'})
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
WRITES = ('rename', 'block', 'unblock', 'kick', 'wake', 'capture', 'adblock', 'adblock_update', 'adblock_allow', 'wifi_save', 'wifi_del',
          'features', 'sync_apply', 'sync_remove', 'sync_test', 'chan_set', 'dot_preset',
          'zapret_set', 'zapret_find', 'speedtest_start',
          'parental_save', 'parental_del', 'portspeed_set', 'mtu_probe', 'leds_set', 'share_ctl', 'dlna_rescan', 'wan_dad_set',
          'voice_ext_add', 'voice_ext_del', 'voice_ext_reveal', 'voice_prefs', 'voice_trunk', 'voice_core_ctl',
          'voice_ai', 'voice_record', 'voice_webhook', 'voice_rec_del',
          'vpn_toggle', 'vpn_policy', 'vpn_import_wg', 'vpn_import_awg', 'vpn_import_ovpn', 'vpn_del', 'vpn_split_set', 'vpn_probe', 'vpn_leak_test',
          'update_check', 'update_install',
          'mesh_add', 'mesh_del', 'mesh_probe',
          'shield_set', 'sweep_v6_routes', 'pppoe_padt', 'keeplist_sync', 'reset_epoch_bump',
          'ddns_save', 'ddns_del', 'ddns_sync',
          'uplink_label', 'ont_scan_set', 'ont_probe', 'usb_pin_mac')
SHIELD_MOCK = {
    'v': 1, 'kernel': '6.6.63', 'v6_frag_vuln': True, 'v6_frag_guard': True,
    'wan_ping_v4': True, 'wan_ping_v6': False,
    'dnsguard': {'enabled': True, 'ok': True, 'rtt_ms': 6.4, 'fails': 0, 'recoveries': 0, 'fallback': False, 'last_check': int(time.time()) - 15},
    'pppoe_padt': False, 'pppoe_sessions': [],
    'stale_v6_routes': ['2409:40d2:114a::/48'],
    'mark_audit': {'mwan3_present': False, 'tailscale_rules': True, 'conflict': False, 'recommended_mask': '0x0F00'},
    'keeplist_missing': 2, 'reset_epoch': 1, 'nft_active': True,
}
DDNS_MOCK = {
    'v': 1,
    'providers': [
        {'id': 'cloudflare', 'label': 'Cloudflare DNS', 'supports_v4': True, 'supports_v6': True, 'needs_zone': True},
        {'id': 'duckdns', 'label': 'DuckDNS', 'supports_v4': True, 'supports_v6': True, 'needs_zone': False},
        {'id': 'noip', 'label': 'No-IP', 'supports_v4': True, 'supports_v6': True, 'needs_zone': False},
        {'id': 'porkbun', 'label': 'Porkbun', 'supports_v4': True, 'supports_v6': True, 'needs_zone': True},
        {'id': 'hetzner', 'label': 'Hetzner DNS', 'supports_v4': True, 'supports_v6': True, 'needs_zone': True},
        {'id': 'gandi', 'label': 'Gandi LiveDNS', 'supports_v4': True, 'supports_v6': True, 'needs_zone': True},
        {'id': 'freemyip', 'label': 'FreeMyIP', 'supports_v4': True, 'supports_v6': True, 'needs_zone': False},
    ],
    'retired_blocked': ['dnsomatic', 'duiadns'],
    'nat4': {'status': 'cgnat', 'wan_ip4': '100.64.18.22'},
    'entries': [
        {'id': 'home_duck', 'provider': 'duckdns', 'hostname': 'home-node.duckdns.org', 'enabled': True,
         'ipv4': False, 'ipv6': True, 'ipv4_effective': False, 'ipv6_effective': True,
         'ipv4_blocked_reason': 'cgnat', 'has_token': True, 'last_sync': int(time.time()) - 900, 'last_status': 'ready_v6_only'},
    ],
}
UPLINKS_MOCK = {
    'v': 1, 'labels': {'wan': 'Primary Fiber'}, 'ont_scan_enabled': False, 'last_ont': None,
    'usb_modems': [], 'usb_pins': {}, 'usb_power_warnings': [],
    'drops': [{'iface': 'wan', 'reason': 'link_down', 'ts': int(time.time()) - 14400}],
}
CAPS_SEQ = [0]
APK_NOTE = "Never run 'apk upgrade' on OpenWrt 25.12; install single packages or use sysupgrade/owut."
def _cap(status, conf, src=None, why=None, why_text=None, cost_ms=4, subcaps=None, signals=None, install_hint=None):
    o = {'status': status, 'confidence': conf, 'src': src, 'why': why, 'cost_ms': cost_ms,
         'subcaps': subcaps or {}, 'signals': signals or []}
    if why_text: o['why_text'] = why_text
    if install_hint: o['install_hint'] = install_hint
    return o
def _build_ui(caps, bud):
    def mode_for(cid, hide_on_budget=False, cta=None):
        c = caps.get(cid) or {}
        st = c.get('status', 'missing')
        if st == 'native': return 'show', None
        if st == 'degraded': return 'degraded', c.get('badge') or 'Limited'
        if st == 'fallback': return 'degraded', c.get('src') or 'Fallback'
        if st == 'budget_disabled': return ('hide', None) if hide_on_budget else ('budget_disabled', 'Paused (RAM)')
        if st == 'missing': return ('cta', None) if cta else ('hide', None)
        return 'hide', None
    def nav_item(nid, label, slot, cid=None, cta=None):
        mode, badge = mode_for(cid, cta=cta) if cid else ('show', None)
        return {'id': nid, 'label': label, 'slot': slot, 'mode': mode, 'badge': badge, 'cap': cid, 'cta': cta if mode == 'cta' else None}
    sens = (caps.get('sensors') or {}).get('subcaps') or {}
    stor = (caps.get('storage') or {}).get('subcaps') or {}
    t_sc = (caps.get('tools') or {}).get('subcaps') or {}
    f_sc = (caps.get('fw') or {}).get('subcaps') or {}
    w_sc = (caps.get('wifi') or {}).get('subcaps') or {}
    return {
        'nav': [
            nav_item('dash', 'Home', 'primary'),
            nav_item('ins', 'Insights', 'primary'),
            nav_item('radios', 'Radios', 'primary', 'wifi'),
            nav_item('channels', 'Channels', 'more', 'wifi_caps'),
            nav_item('clients', 'Devices', 'primary'),
            nav_item('metrics', 'Metrics', 'more', 'sensors'),
            nav_item('topo', 'Topology', 'more', 'net'),
            nav_item('flows', 'Live', 'more', 'flows'),
            nav_item('vpn', 'VPN', 'more', 'vpn'),
            nav_item('mesh', 'Mesh', 'more', 'mesh'),
            nav_item('voice', 'Voice', 'more', 'voice'),
            nav_item('map', 'Map', 'more', 'geo', cta='download_geo'),
            nav_item('logs', 'Logs', 'more'),
            nav_item('settings', 'Settings', 'footer'),
        ],
        'dash_tiles': [
            {'id': 'cardR', 'mode': 'show'},
            {'id': 'cardW', 'mode': mode_for('wifi')[0], 'badge': mode_for('wifi')[1], 'cap': 'wifi'},
            {'id': 'cardA', 'mode': mode_for('adblock', hide_on_budget=False)[0], 'badge': mode_for('adblock', hide_on_budget=False)[1], 'cap': 'adblock'},
            {'id': 'cardQos', 'mode': mode_for('qos')[0], 'badge': mode_for('qos')[1], 'cap': 'qos'},
            {'id': 'vpnStrip', 'mode': mode_for('vpn')[0], 'badge': mode_for('vpn')[1], 'cap': 'vpn'},
        ],
        'metrics_sections': [
            {'id': 'cpu_mem', 'mode': 'show'},
            {'id': 'thermal', 'mode': 'show' if (sens.get('thermal_zones') or sens.get('hwmon_temps')) else 'hide', 'cap': 'sensors.thermal_zones'},
            {'id': 'fans', 'mode': 'show' if sens.get('fans') else 'hide', 'cap': 'sensors.fans'},
            {'id': 'zram', 'mode': 'show' if stor.get('zram') else 'hide', 'cap': 'storage.zram'},
            {'id': 'psi', 'mode': 'show' if sens.get('psi') else 'hide', 'cap': 'sensors.psi'},
            {'id': 'top_procs', 'mode': 'show' if bud.get('top_procs') else 'budget_disabled', 'badge': None if bud.get('top_procs') else 'Paused (RAM)', 'cap': 'budget.top_procs'},
        ],
        'settings_cards': [
            {'id': 'sRouter', 'mode': 'show'},
            {'id': 'sRes', 'mode': 'show'},
            {'id': 'sSwitch', 'mode': mode_for('switch')[0], 'badge': mode_for('switch')[1], 'cap': 'switch'},
            {'id': 'sShield', 'mode': mode_for('fw')[0], 'badge': mode_for('fw')[1], 'cap': 'fw'},
            {'id': 'sDdns', 'mode': 'show', 'cap': 'net'},
            {'id': 'sUplinks', 'mode': 'show', 'cap': 'net'},
            {'id': 'sNas', 'mode': mode_for('nas')[0], 'badge': mode_for('nas')[1], 'cap': 'nas'},
            {'id': 'sModem', 'mode': mode_for('modem')[0], 'badge': mode_for('modem')[1], 'cap': 'modem'},
            {'id': 'sAd', 'mode': mode_for('adblock')[0], 'badge': mode_for('adblock')[1], 'cap': 'adblock'},
            {'id': 'sTools', 'mode': 'show', 'cap': 'tools'},
            {'id': 'sCaps', 'mode': 'show'},
        ],
        'device_actions': [
            {'id': 'rename', 'mode': 'show'},
            {'id': 'block', 'mode': 'show' if f_sc.get('block_mac') else 'hide', 'cap': 'fw.block_mac'},
            {'id': 'kick', 'mode': 'show' if w_sc.get('kick') else 'hide', 'cap': 'wifi.kick'},
            {'id': 'wake', 'mode': 'show' if (caps.get('switch') or {}).get('status') != 'unsupported' else 'hide', 'cap': 'switch'},
            {'id': 'capture', 'mode': 'show' if t_sc.get('capture_tcpdump') else 'cta', 'cap': 'tools.capture_tcpdump', 'cta': None if t_sc.get('capture_tcpdump') else 'install:tcpdump-mini'},
        ],
    }
def build_caps(force=False):
    if force: CAPS_SEQ[0] += 1
    sim = OPT.get('sim_router') or ('x86' if OPT.get('wired-only') else 'ax6000')
    now = int(time.time())
    if sim == 'x86':
        dev = {'model': 'x86_64 Mini-PC (N100)', 'board_name': 'generic', 'arch': 'x86_64', 'kernel': '6.12.18',
               'distro': {'id': 'openwrt', 'name': 'OpenWrt', 'version': '25.12.0', 'fork': None, 'eol_warn': False},
               'pkg_mgr': {'manager': 'apk', 'writable': True, 'safety_note': APK_NOTE},
               'ram_bytes': 4096 * 1048576, 'mem_avail_bytes': 3320 * 1048576, 'cpus': 4, 'switch_arch': 'multi_nic', 'wear_class': 'low'}
        bud = {'tier': 'T4_workstation', 'pressure': 'normal', 'tick_active_s': 1, 'tick_idle_s': 5, 'storage_mode': 'flash', 'top_procs': True}
        caps = {
            'runtime': _cap('native', 1.0, 'procfs+path', cost_ms=3, signals=[{'key': 'lua_ok', 'source': 'vm', 'weight': 0.5, 'present': True}, {'key': 'kernel_ver', 'source': 'procfs', 'weight': 0.5, 'present': True}]),
            'distro': _cap('native', 1.0, 'openwrt_release', cost_ms=2, signals=[{'key': 'openwrt_release', 'source': '/etc/openwrt_release', 'weight': 1.0, 'present': True}]),
            'pkg_mgr': _cap('native', 1.0, 'apk', cost_ms=2, subcaps={'manager': 'apk', 'writable': True, 'safety_note': APK_NOTE}, signals=[{'key': 'pkg_bin', 'source': 'path', 'weight': 1.0, 'present': True}]),
            'system': _cap('native', 1.0, 'procfs', cost_ms=1, signals=[{'key': 'proc_meminfo', 'source': 'procfs', 'weight': 0.6, 'present': True}, {'key': 'board_model', 'source': 'dmi', 'weight': 0.4, 'present': True}]),
            'storage': _cap('native', 1.0, 'procfs', cost_ms=2, subcaps={'root_fstype': 'ext4', 'wear_class': 'low', 'zram': True}),
            'switch': _cap('native', 0.9, 'multi_nic', cost_ms=5, subcaps={'arch': 'multi_nic', 'vlan_filtering': False, 'ethtool': True}),
            'fw': _cap('native', 1.0, 'fw4', cost_ms=6, subcaps={'backend': 'fw4', 'wed': False, 'block_mac': True}),
            'net': _cap('native', 1.0, 'sysfs+uci', cost_ms=4, subcaps={'wan_kinds': ['dhcp', 'dhcpv6'], 'if_count': 4}),
            'wifi': _cap('unsupported', 0.0, None, 'no_radios', 'No wireless PHYs detected.', cost_ms=2),
            'wifi_caps': _cap('unsupported', 0.0, None, 'no_radios', 'Requires wireless hardware.', cost_ms=0),
            'qos': _cap('native', 0.95, 'cake', cost_ms=7, install_hint=None),
            'vpn': _cap('native', 0.95, 'wireguard', cost_ms=8, subcaps={'wireguard': True}),
            'dns': _cap('native', 1.0, 'dnsmasq', cost_ms=3),
            'adblock': _cap('native', 0.9, 'dnsmasq', cost_ms=4),
            'flows': _cap('native', 1.0, 'nlbwmon+conntrack', cost_ms=5),
            'mesh': _cap('unsupported', 0.0, None, 'no_wifi_or_lldp', 'No Wi-Fi radios or LLDP neighbors.', cost_ms=1),
            'modem': _cap('unsupported', 0.0, None, 'no_usb_modem', 'No USB modem detected.', cost_ms=1),
            'nas': _cap('unsupported', 0.0, None, 'no_nas_storage', 'No /mnt USB storage mounted.', cost_ms=1),
            'sensors': _cap('native', 1.0, 'sysfs', cost_ms=4, subcaps={'thermal_zones': True, 'hwmon_temps': True, 'fans': True, 'psi': True}),
            'voice': _cap('unsupported', 0.0, None, 'voice_core_missing', 'Optional jio-voice-core binary not installed.', cost_ms=1),
            'geo': _cap('missing', 0.0, None, 'geo_missing', 'Optional geo.bin database not downloaded yet.', cost_ms=1),
            'tools': _cap('native', 0.85, 'probe', cost_ms=6, subcaps={'capture_tcpdump': False, 'portspeed_ethtool': True, 'zapret': False, 'speedtest': True},
                          install_hint={'pkg': 'tcpdump-mini', 'cmd': 'apk add tcpdump-mini', 'manager': 'apk', 'consent': 'install:tcpdump-mini', 'safety_note': APK_NOTE}),
        }
    elif sim == 'mips64':
        dev = {'model': 'TP-Link Archer C7 v5', 'board_name': 'tplink,archer-c7-v5', 'arch': 'mips_24kc', 'kernel': '5.15.167',
               'distro': {'id': 'openwrt', 'name': 'OpenWrt', 'version': '23.05.5', 'fork': None, 'eol_warn': True},
               'pkg_mgr': {'manager': 'opkg', 'writable': True},
               'ram_bytes': 64 * 1048576, 'mem_avail_bytes': 11 * 1048576, 'cpus': 1, 'switch_arch': 'swconfig', 'wear_class': 'high'}
        bud = {'tier': 'T0_survival', 'pressure': 'critical', 'tick_active_s': 5, 'tick_idle_s': 30, 'storage_mode': 'ram_only', 'top_procs': False}
        caps = {
            'runtime': _cap('native', 1.0, 'procfs+path', cost_ms=14),
            'distro': _cap('native', 0.9, 'openwrt_release', cost_ms=9),
            'pkg_mgr': _cap('native', 0.95, 'opkg', cost_ms=11, subcaps={'manager': 'opkg', 'writable': True}),
            'system': _cap('native', 1.0, 'procfs', cost_ms=5),
            'storage': _cap('native', 0.85, 'procfs', cost_ms=8, subcaps={'root_fstype': 'jffs2', 'wear_class': 'high', 'zram': False}),
            'switch': _cap('degraded', 0.7, 'swconfig', 'legacy_swconfig', 'Legacy swconfig switch (no DSA VLAN filtering).', cost_ms=28, subcaps={'arch': 'swconfig', 'vlan_filtering': False}),
            'fw': _cap('native', 0.9, 'fw4', cost_ms=22, subcaps={'backend': 'fw4', 'block_mac': True}),
            'net': _cap('native', 0.95, 'sysfs+uci', cost_ms=16),
            'wifi': _cap('native', 0.82, 'iwinfo', cost_ms=34, subcaps={'kick': True}),
            'wifi_caps': _cap('degraded', 0.55, 'wpad-basic', 'wpad_basic', 'Basic wpad lacks 802.11r/s mesh features.', cost_ms=19,
                              install_hint={'pkg': 'wpad-mbedtls', 'cmd': 'opkg install wpad-mbedtls', 'manager': 'opkg', 'replaces': 'wpad-basic-mbedtls', 'safety_note': 'Replaces wpad-basic; check free flash before installing.'}),
            'qos': _cap('missing', 0.0, None, 'sqm_missing', 'SQM scripts not installed.', cost_ms=4,
                        install_hint={'pkg': 'sqm-scripts', 'cmd': 'opkg install sqm-scripts', 'manager': 'opkg'}),
            'vpn': _cap('unsupported', 0.0, None, 'low_ram_tier', 'Disabled automatically in 64 MB Survival Mode.', cost_ms=2),
            'dns': _cap('degraded', 0.65, 'dnsmasq', 'log_sampled', 'DNS logging throttled to save RAM.', cost_ms=7),
            'adblock': _cap('budget_disabled', 0.0, None, 'low_ram_tier', 'Paused automatically in T0 Survival Mode to preserve MemAvailable.', cost_ms=1),
            'flows': _cap('degraded', 0.45, 'conntrack', 'acct_off', 'nf_conntrack_acct disabled; byte totals unavailable.', cost_ms=12),
            'mesh': _cap('unsupported', 0.0, None, 'no_mesh_11s', 'No 802.11s or LLDP detected.', cost_ms=3),
            'modem': _cap('unsupported', 0.0, None, 'no_usb_modem', 'No USB modem detected.', cost_ms=2),
            'nas': _cap('unsupported', 0.0, None, 'no_nas_storage', 'No USB storage attached.', cost_ms=2),
            'sensors': _cap('degraded', 0.35, 'sysfs', 'no_thermal_zones', 'No thermal zone sensors exposed by MIPS SoC.', cost_ms=6, subcaps={'thermal_zones': False, 'hwmon_temps': False, 'fans': False, 'psi': False}),
            'voice': _cap('unsupported', 0.0, None, 'voice_core_missing', 'Optional voice binary not installed.', cost_ms=1),
            'geo': _cap('missing', 0.0, None, 'geo_missing', 'Skipped in ram_only mode.', cost_ms=1),
            'tools': _cap('native', 0.6, 'probe', cost_ms=15, subcaps={'capture_tcpdump': False, 'portspeed_ethtool': False},
                          install_hint={'pkg': 'tcpdump-mini', 'cmd': 'opkg install tcpdump-mini', 'manager': 'opkg'}),
        }
    elif sim == 'wifi7':
        dev = {'model': 'Banana Pi BPI-R4 (Wi-Fi 7)', 'board_name': 'bananapi,bpi-r4', 'arch': 'aarch64', 'kernel': '6.12.31',
               'distro': {'id': 'openwrt', 'name': 'OpenWrt', 'version': '25.12.0', 'fork': None, 'eol_warn': False},
               'pkg_mgr': {'manager': 'apk', 'writable': True, 'safety_note': APK_NOTE},
               'ram_bytes': 4096 * 1048576, 'mem_avail_bytes': 3480 * 1048576, 'cpus': 4, 'switch_arch': 'dsa', 'wear_class': 'low'}
        bud = {'tier': 'T4_workstation', 'pressure': 'normal', 'tick_active_s': 1, 'tick_idle_s': 5, 'storage_mode': 'flash', 'top_procs': True}
        caps = {
            'runtime': _cap('native', 1.0, 'procfs+path', cost_ms=3),
            'distro': _cap('native', 1.0, 'openwrt_release', cost_ms=2),
            'pkg_mgr': _cap('native', 1.0, 'apk', cost_ms=2, subcaps={'manager': 'apk', 'writable': True, 'safety_note': APK_NOTE}),
            'system': _cap('native', 1.0, 'procfs', cost_ms=1),
            'storage': _cap('native', 1.0, 'procfs', cost_ms=2, subcaps={'root_fstype': 'f2fs', 'wear_class': 'low', 'zram': True}),
            'switch': _cap('native', 1.0, 'dsa', cost_ms=5, subcaps={'arch': 'dsa', 'vlan_filtering': True, 'ethtool': True}),
            'fw': _cap('native', 1.0, 'fw4', cost_ms=4, subcaps={'backend': 'fw4', 'wed': True, 'block_mac': True}),
            'net': _cap('native', 1.0, 'sysfs+uci', cost_ms=3),
            'wifi': _cap('native', 1.0, 'hostapd+iw', cost_ms=9, subcaps={'kick': True, 'wifi7': True, 'mlo': True, 'band_6g': True}),
            'wifi_caps': _cap('native', 1.0, 'iw', cost_ms=8, subcaps={'mesh_11s': True, 'ft_r': True, 'width_320': True}),
            'qos': _cap('native', 1.0, 'cake', cost_ms=5),
            'vpn': _cap('native', 1.0, 'wireguard+tailscale', cost_ms=6),
            'dns': _cap('native', 1.0, 'adguard+stubby', cost_ms=4),
            'adblock': _cap('native', 1.0, 'dnsmasq', cost_ms=4),
            'flows': _cap('native', 1.0, 'nlbwmon+conntrack', cost_ms=4),
            'mesh': _cap('native', 1.0, '802.11s', cost_ms=7, subcaps={'mesh_11s': True, 'lldp': True}),
            'modem': _cap('unsupported', 0.0, None, 'no_usb_modem', 'No USB modem attached.', cost_ms=1),
            'nas': _cap('native', 1.0, 'procfs', cost_ms=3, subcaps={'usb_drives': True, 'smb': True, 'minidlna': True}),
            'sensors': _cap('native', 1.0, 'sysfs', cost_ms=3, subcaps={'thermal_zones': True, 'hwmon_temps': True, 'fans': True, 'psi': True}),
            'voice': _cap('native', 0.9, 'jio-voice-core', cost_ms=5),
            'geo': _cap('native', 1.0, 'geo.bin', cost_ms=2),
            'tools': _cap('native', 1.0, 'probe', cost_ms=4, subcaps={'capture_tcpdump': True, 'portspeed_ethtool': True, 'zapret': True, 'speedtest': True}),
        }
    else:
        dev = {'model': 'JioRouter AX6000 (JIDU6101)', 'board_name': 'jio,jidu6101', 'arch': 'aarch64', 'kernel': '6.12.31',
               'distro': {'id': 'openwrt', 'name': 'OpenWrt', 'version': '25.12.6', 'fork': None, 'eol_warn': False},
               'pkg_mgr': {'manager': 'apk', 'writable': True, 'safety_note': APK_NOTE},
               'ram_bytes': 512 * 1048576, 'mem_avail_bytes': 360 * 1048576, 'cpus': 4, 'switch_arch': 'dsa', 'wear_class': 'medium'}
        bud = {'tier': 'T3_full', 'pressure': 'normal', 'tick_active_s': 2, 'tick_idle_s': 10, 'storage_mode': 'usb', 'top_procs': True}
        caps = {
            'runtime': _cap('native', 1.0, 'procfs+path', cost_ms=4),
            'distro': _cap('native', 1.0, 'openwrt_release', cost_ms=2),
            'pkg_mgr': _cap('native', 1.0, 'apk', cost_ms=2, subcaps={'manager': 'apk', 'writable': True, 'safety_note': APK_NOTE}),
            'system': _cap('native', 1.0, 'procfs', cost_ms=2),
            'storage': _cap('native', 1.0, 'procfs', cost_ms=3, subcaps={'root_fstype': 'ubifs', 'wear_class': 'medium', 'zram': True}),
            'switch': _cap('native', 1.0, 'dsa', cost_ms=6, subcaps={'arch': 'dsa', 'vlan_filtering': True, 'ethtool': True}),
            'fw': _cap('native', 1.0, 'fw4', cost_ms=5, subcaps={'backend': 'fw4', 'wed': True, 'block_mac': True}),
            'net': _cap('native', 1.0, 'sysfs+uci', cost_ms=4, subcaps={'wan_kinds': ['dhcp', '464xlat'], 'if_count': 7}),
            'wifi': _cap('native', 1.0, 'hostapd+iw', cost_ms=11, subcaps={'kick': True}),
            'wifi_caps': _cap('native', 0.92, 'iw', cost_ms=12, subcaps={'mesh_11s': True, 'ft_r': True}),
            'qos': _cap('native', 0.85, 'cake', cost_ms=8),
            'vpn': _cap('native', 1.0, 'wireguard', cost_ms=7),
            'dns': _cap('native', 1.0, 'dnsmasq+stubby', cost_ms=5),
            'adblock': _cap('native', 0.95, 'dnsmasq', cost_ms=5),
            'flows': _cap('degraded', 0.72, 'nlbwmon+conntrack', 'hw_offload_partial', 'WED active; nlbwmon fills byte totals.', cost_ms=9),
            'mesh': _cap('native', 0.9, '802.11s', cost_ms=8, subcaps={'mesh_11s': True, 'lldp': True}),
            'modem': _cap('unsupported', 0.0, None, 'no_usb_modem', 'No USB modem attached.', cost_ms=2),
            'nas': _cap('native', 0.96, 'procfs', cost_ms=5, subcaps={'usb_drives': True, 'smb': True, 'minidlna': True}),
            'sensors': _cap('native', 0.95, 'sysfs', cost_ms=4, subcaps={'thermal_zones': True, 'hwmon_temps': True, 'fans': False, 'psi': True}),
            'voice': _cap('native', 0.9, 'jio-voice-core', cost_ms=6),
            'geo': _cap('native', 1.0, 'geo.bin', cost_ms=2),
            'tools': _cap('native', 0.8, 'probe', cost_ms=7, subcaps={'capture_tcpdump': False, 'portspeed_ethtool': True, 'zapret': True, 'speedtest': True},
                          install_hint={'pkg': 'tcpdump-mini', 'cmd': 'apk add tcpdump-mini', 'manager': 'apk', 'consent': 'install:tcpdump-mini', 'safety_note': APK_NOTE}),
        }
    return {
        'v': 1,
        'hash': f'fnv:{(0x10a20b30 + CAPS_SEQ[0] + len(sim) * 97) & 0xffffffff:08x}',
        'generated_ts': now,
        'boot_id': 'mock-boot-id',
        'ttl_s': 300,
        'device': dev,
        'budget': bud,
        'caps': caps,
        'ui': _build_ui(caps, bud),
    }
RTOOLS = {'parental': [], 'ports': [{'name': 'lan1', 'up': True, 'speed_mbps': 1000, 'driver': 'mt7530-dsa'}], 'ethtool': True,
          'leds': [{'name': 'blue:status', 'brightness': 255}], 'coexistence': {'wan_dad': '0', 'mwan3': {'present': False}, 'dhcp_master': {'masters': 1, 'ok': True}},
          'shares': {'smb': {'pkg': 'ksmbd', 'running': True}, 'minidlna': {'running': True}}, 'mtu': {'mtu': 1492, 'mss': 1452},
          'nas': {
              'drives': [{'dev': '/dev/sda1', 'mount': '/mnt/sda1', 'fstype': 'ext4', 'readonly': False,
                          'total_bytes': 1_000_204_886_016, 'free_bytes': 412_850_110_464, 'used_pct': 59,
                          'model': 'Samsung T7 Shield', 'usb_speed_mbps': 5000,
                          'smart': {'health': 'PASSED', 'temp_c': 38}}],
              'smb': {'pkg': 'ksmbd', 'running': True, 'clients': ['192.168.1.24']},
              'minidlna': {'running': True, 'name': 'JioSpidown Media', 'port': 8200, 'counts': {'video': 142, 'audio': 68, 'image': 410}},
          }}
UPDATE_MOCK = {
    'v': 1, 'current': '1.2.0', 'latest': '1.3.0', 'available': True, 'status': 'ok',
    'checked_at': int(time.time()) - 1400, 'source': 'https://raw.githubusercontent.com/marufagul/jiospidown/dist',
    'kind': 'release', 'command': 'wget -qO- https://raw.githubusercontent.com/marufagul/jiospidown/main/install.sh | sh',
    'security': {'sha256_strict': True, 'usign_pinned': False, 'dual_rollback_buffer': True, 'verify_before_exec': True},
    'notes': [
        {'version': '1.3.0', 'date': '2026-12-20', 'items': [
            'Verified auto-update with strict 64-hex SHA-256 verification before install.',
            'Interactive VPN Leak & Kill-Switch Self-Test (/vpn) with DoT/DoQ 853 guard.',
            'Multi-AP & 802.11s Mesh Satellites view (/mesh) with 802.11k/v/r audit.',
            'Topology lenses, zoom, search highlight & USB NAS/DLNA Quick Panel.',
        ]},
        {'version': '1.2.0', 'date': '2026-12-18', 'items': [
            'Router Metrics stacked CPU + Memory telemetry & per-device VPN policy routing.',
        ]},
    ],
    'install': {'can': True, 'why': None, 'job': None},
}
MESH_MOCK = {
    'nodes': [
        {'id': 'ap_study', 'name': 'Study AP', 'ip4': '192.168.1.2', 'mac': 'a4:2b:8c:10:20:30', 'mode': 'wired_ap', 'parent': 'self',
         'model': 'OpenWrt Dumb AP', 'state': 'ok', 'clients': 6, 'weak_clients': 0, 'cpu_pct': 7, 'mem_pct': 34,
         'backhaul': {'kind': 'wired_ap', 'port': 'lan2', 'speed_mbps': 2500, 'rtt_ms': 0.8},
         'radios': [{'band': '2.4', 'channel': 6, 'width_mhz': 20, 'busy_pct': 18}, {'band': '5', 'channel': 149, 'width_mhz': 80, 'busy_pct': 12}],
         'roam': {'ft_r': True, 'md': '4f57', 'rrm_k': True, 'bss_v': True, 'steering': 'usteer'}},
        {'id': 'ap_bedroom', 'name': 'Bedroom Mesh', 'ip4': '192.168.1.3', 'mac': 'b4:fb:e4:55:66:77', 'mode': '80211s', 'parent': 'self',
         'model': 'AX3000 Mesh', 'state': 'ok', 'clients': 4, 'weak_clients': 1, 'cpu_pct': 14, 'mem_pct': 46,
         'backhaul': {'kind': '80211s', 'signal_dbm': -58, 'expected_mbps': 612, 'hops': 1, 'rtt_ms': 3.2},
         'radios': [{'band': '2.4', 'channel': 3, 'width_mhz': 20, 'busy_pct': 41}, {'band': '5', 'channel': 36, 'width_mhz': 80, 'busy_pct': 27, 'mesh': True}],
         'roam': {'ft_r': True, 'md': 'a1b2', 'rrm_k': True, 'bss_v': False, 'steering': 'off'}},
    ],
}
def mesh_status():
    main = {'id': 'self', 'name': 'Main Router (JIDU6401)', 'model': 'Jio Router AX6000', 'ip4': '192.168.1.1',
            'self': True, 'state': 'ok', 'clients': len(FX['devices']), 'weak_clients': 1, 'cpu_pct': 11, 'mem_pct': 52,
            'radios': [{'band': '2.4', 'channel': 1, 'width_mhz': 20, 'busy_pct': 22}, {'band': '5', 'channel': 36, 'width_mhz': 80, 'busy_pct': 19, 'mesh': True}],
            'roam': {'ft_r': True, 'md': '4f57', 'rrm_k': True, 'bss_v': True, 'steering': 'usteer'}}
    nodes = [main] + MESH_MOCK['nodes']
    matrix = [{'id': n['id'], 'name': n['name'], **n.get('roam', {})} for n in nodes]
    issues = []
    if any(n.get('roam', {}).get('md') != '4f57' for n in MESH_MOCK['nodes']):
        issues.append({'level': 'warn', 'node': 'ap_bedroom', 'title': 'Bedroom Mesh: FT mobility domain mismatch',
                       'detail': 'Expected 4f57 to match Main Router (currently a1b2). Fast roaming (802.11r) falls back to full re-auth.'})
    return {
        'v': 1, 'nodes': nodes, 'relayed_count': 0,
        'mesh_peers': [{'mac': 'b4:fb:e4:55:66:77', 'plink': 'ESTAB', 'signal_dbm': -58, 'tx_mbps': 866, 'rx_mbps': 780, 'expected_mbps': 612}],
        'mesh_mpath': [{'dst': 'b4:fb:e4:55:66:77', 'next_hop': 'b4:fb:e4:55:66:77', 'iface': 'mesh0', 'metric': 142}],
        'lldp': [{'port': 'lan2', 'name': 'Study AP', 'ip4': '192.168.1.2', 'mac': 'a4:2b:8c:10:20:30'}],
        'roaming_audit': {'matrix': matrix, 'issues': issues},
        'channel_advice': [{'band': '2.4', 'nodes': ['Main Router (JIDU6401)', 'Bedroom Mesh'], 'channels': [1, 3], 'suggest': 11,
                            'detail': 'Main Router (Ch 1) overlaps Bedroom Mesh (Ch 3) on 2.4 GHz — try Ch 11.'}],
        'moves_today': [{'mac': '62:be:31:20:1e:69', 'from': 'Main Router', 'to': 'Study AP', 'ts': int(time.time()) - 2100}],
        'ping_pong': [{'mac': '7e:29:99:fd:af:e5', 'label': 'Pixel 8', 'between': ['Main Router', 'Bedroom Mesh'], 'moves': 4}],
        'candidates': [{'mac': '60:32:b1:88:99:aa', 'ip4': '192.168.1.48', 'name': 'RE305-Repeater', 'vendor': 'TP-Link'}],
    }
ZAPRET = {'enabled': False, 'installed': True, 'running': False, 'strategy_idx': 1, 'hosts': 'thepiratebay.org 1337x.to rutracker.org',
          'strategies': [{'idx': 1, 'name': 'Decoy and split at site name'}, {'idx': 2, 'name': 'Decoy with wrong sequence, then split'}, {'idx': 3, 'name': 'Decoy and split, out of order'}],
          'find': {'state': 'none'}}
SPEEDTEST = {'live': None, 'last': {'ts': int(time.time()) - 1800, 'server': 'Jio Fiber (Mumbai)', 'ping_ms': 4.8, 'jitter_ms': 0.9, 'down_mbps': 294.2, 'up_mbps': 286.5}, 'history': [], 'sqm': {'enabled': False}}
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
VPN_MOCK = {
    'tunnels': [
        {
            'id': 'wg_proton', 'name': 'Proton Mumbai (wg_proton)', 'kind': 'wireguard', 'role': 'client',
            'ifname': 'wg_proton', 'up': True, 'enabled': True, 'endpoint': '193.148.18.42:51820',
            'dns_ip': '10.2.0.1', 'has_v6': False, 'mtu': 1420,
            'last_handshake': int(time.time()) - 42, 'rx_bytes': 1_288_490_188, 'tx_bytes': 319_815_680,
            'peers_count': 1, 'kill_switch': True, 'ipv6_leak_shield': True, 'dns_via_vpn': False, 'block_dot': False, 'dns_ip2': '10.2.0.2',
            'devices': ['62:be:31:20:1e:69', '7e:29:99:fd:af:e5'],
        },
        {
            'id': 'tailscale0', 'name': 'Tailscale Exit (lisbon-pi)', 'kind': 'tailscale', 'role': 'client',
            'ifname': 'tailscale0', 'up': True, 'enabled': True, 'endpoint': 'blr.derp.tailscale.com',
            'dns_ip': '100.100.100.100', 'has_v6': True, 'mtu': 1280,
            'last_handshake': int(time.time()) - 8, 'rx_bytes': 482_344_960, 'tx_bytes': 94_371_840,
            'peers_count': 1, 'kill_switch': False, 'ipv6_leak_shield': True, 'dns_via_vpn': False,
            'devices': ['38:9b:73:a5:4d:ca'],
        },
        {
            'id': 'wg_home', 'name': 'Home Inbound VPN (wg_home)', 'kind': 'wireguard', 'role': 'server',
            'ifname': 'wg_home', 'up': True, 'enabled': True, 'endpoint': None,
            'dns_ip': '192.168.1.1', 'has_v6': True, 'mtu': 1420,
            'last_handshake': int(time.time()) - 115, 'rx_bytes': 64_120_000, 'tx_bytes': 192_450_000,
            'peers_count': 2, 'kill_switch': False, 'ipv6_leak_shield': False, 'dns_via_vpn': False,
            'devices': [],
        },
    ],
    'split': {
        'groups': [
            {'id': 'upi_in', 'label': 'Indian Banking & UPI (bypass VPN)', 'domains': ['upi.npci.org.in', 'onlinesbi.sbi', 'hdfcbank.com', 'icicibank.com', 'axisbank.com', 'paytm.in', 'phonepe.com']},
            {'id': 'ai_tools', 'label': 'AI Assistants (Claude / OpenAI / Gemini)', 'domains': ['claude.ai', 'anthropic.com', 'chatgpt.com', 'openai.com', 'gemini.google.com', 'aistudio.google.com']},
            {'id': 'streaming', 'label': 'Streaming (Netflix / Prime / Hotstar)', 'domains': ['netflix.com', 'nflxvideo.net', 'primevideo.com', 'hotstar.com']},
            {'id': 'work_dev', 'label': 'Developer & Cloud (GitHub / Docker)', 'domains': ['github.com', 'githubusercontent.com', 'docker.io', 'npmjs.org']},
        ],
        'enabled_groups': ['upi_in'],
        'custom_bypass': [],
        'custom_vpn': [],
        'tunnel_id': 'wg_proton',
    },
}
def vpn_status():
    tuns = VPN_MOCK['tunnels']
    active_cnt = sum(1 for t in tuns if t.get('up'))
    pinned = sum(len(t.get('devices') or []) for t in tuns)
    return {
        'v': 1,
        'tunnels': tuns,
        'split': VPN_MOCK['split'],
        'audit': {
            'fw4_offload': True,
            'pbr_active': pinned > 0 and active_cnt > 0,
            'pbr_supported': True,
            'boot_guard': True,
            'conflicts': [],
            'counters': {'jiospidown IPv6 leak shield': {'packets': 148, 'bytes': 19240}, 'jiospidown VPN kill switch': {'packets': 0, 'bytes': 0}},
            'active_tunnels': active_cnt,
            'pinned_devices': pinned,
        },
    }
def mock_rt():
    now = int(time.time())
    if OPT.get('empty'):
        return {
            'v': 1, 'ts': now, 'window_s': 180, 'uptime_s': 95,
            'cpu': {'busy_pct': 0.8, 'user_pct': 0.4, 'sys_pct': 0.3, 'sirq_pct': 0.1, 'iow_pct': 0.0, 'irq_pct': 0.0, 'core_pct': [0.5, 1.0, 0.8, 0.9], 'cores': 4, 'load1': 0.05, 'load5': 0.03, 'load15': 0.01, 'run_tasks': 1, 'total_tasks': 98},
            'thermal': {'max_c': 44.2, 'sensors': [{'id': 'thermal_zone0', 'name': 'SoC / CPU', 'temp_c': 44.2}], 'cooling': [], 'fans': []},
            'memory': {'total_bytes': 520093696, 'avail_bytes': 410000000, 'free_bytes': 330000000, 'anon_bytes': 64000000, 'page_cache_bytes': 52000000, 'buffers_bytes': 14000000, 'tmpfs_shmem_bytes': 6000000, 'slab_bytes': 22000000, 'slab_recl_bytes': 12000000, 'slab_unrecl_bytes': 10000000, 'kernel_bytes': 4000000, 'dirty_bytes': 0, 'writeback_bytes': 0, 'swap_total_bytes': 0, 'swap_used_bytes': 0},
            'conntrack': {'count': 42, 'max': 32768},
            'ports': [], 'storage': [{'mount': '/', 'dev': '/dev/root', 'fstype': 'squashfs', 'total_bytes': 33554432, 'used_bytes': 21000000, 'free_bytes': 12554432, 'used_pct': 62.6}],
            'processes': {'supported': True, 'min_ram_mb': 128, 'list': []},
            'hist': {'ts': [], 'cpu': [], 'sys': [], 'iow': [], 'sirq': [], 'mem_pct': [], 'mem_avail_mb': [], 'temp_c': [], 'rx_mbps': [], 'tx_mbps': [], 'ct': [], 'ct_hw': [], 'ct_sw': [], 'sn_drop': []},
            'verdicts': [{'level': 'ok', 'title': 'Healthy headroom', 'detail': 'Waiting for live traffic and telemetry history.', 'metric': 'all'}],
        }
    r = random.Random(now)
    n = 180
    ts = [now - n + 1 + i for i in range(n)]
    cpu, usr_a, sys_a, iow, sirq, mu_mb, mpct, mavail, tc, rxm, txm, ct, hw, sw, snd = [], [], [], [], [], [], [], [], [], [], [], [], [], [], []
    tot_mb = 496
    for i in range(n):
        c = round(12.0 + 9.0 * math.sin(i / 14.0) + (26.0 if 112 <= i <= 118 else 0.0) + r.uniform(-1.5, 2.0), 1)
        s = round(c * 0.28, 1); sq = round(c * 0.16, 1); iw = round(max(0.0, r.uniform(0.0, 0.8)), 1)
        u = round(max(0.5, c - s - sq - iw), 1)
        cpu.append(c); usr_a.append(u); sys_a.append(s); iow.append(iw); sirq.append(sq)
        m_u = round(138.0 + 8.0 * math.sin(i / 35.0), 1)
        mu_mb.append(m_u); mpct.append(round(m_u * 100.0 / tot_mb, 1)); mavail.append(round(tot_mb - m_u, 1))
        tc.append(round(51.5 + 1.8 * math.sin(i / 25.0), 1))
        rxm.append(round(max(2.0, 42.0 + 28.0 * math.sin(i / 9.0) + r.uniform(-4.0, 6.0)), 2))
        txm.append(round(max(0.5, 6.5 + 4.0 * math.cos(i / 11.0) + r.uniform(-1.0, 1.5)), 2))
        tot_ct = int(1240 + 90 * math.sin(i / 20.0))
        ct.append(tot_ct); hw.append(int(tot_ct * 0.78)); sw.append(int(tot_ct * 0.14)); snd.append(0)
    def mk_win(cnt, step_s, seed):
        rr = random.Random(seed)
        wts, wcpu, wusr, wsys, wsirq, wiow, wmu, wmp, wma, wtc, wrx, wtx, wct, whw, wsw, wsn = [], [], [], [], [], [], [], [], [], [], [], [], [], [], [], []
        for i in range(cnt):
            t_i = now - (cnt - 1 - i) * step_s
            spike = 29.0 if i == int(cnt * 0.65) else (12.0 if i in (int(cnt * 0.25), int(cnt * 0.85)) else 0.0)
            c = round(9.5 + 4.5 * math.sin(i / 5.0) + spike + rr.uniform(0, 2.5), 1)
            s = round(c * 0.27, 1); sq = round(c * 0.18, 1); iw = round(max(0.1, rr.uniform(0.1, 0.9)), 1)
            u = round(max(0.5, c - s - sq - iw), 1)
            m_u = round(141.0 + 11.0 * math.sin(i / 10.0) + (14.0 if spike > 20 else 0.0), 1)
            wts.append(t_i); wcpu.append(c); wusr.append(u); wsys.append(s); wsirq.append(sq); wiow.append(iw)
            wmu.append(m_u); wmp.append(round(m_u * 100.0 / tot_mb, 1)); wma.append(round(tot_mb - m_u, 1))
            wtc.append(round(50.8 + 2.4 * math.sin(i / 7.0) + (2.5 if spike > 20 else 0), 1))
            wrx.append(round(max(2.0, 38.0 + 25.0 * math.sin(i / 6.0)), 2))
            wtx.append(round(max(0.8, 6.2 + 3.0 * math.cos(i / 7.0)), 2))
            wct.append(1200 + int(120 * math.sin(i / 8.0))); whw.append(960); wsw.append(160); wsn.append(0)
        return {'ts': wts, 'cpu': wcpu, 'user': wusr, 'sys': wsys, 'sirq': wsirq, 'iow': wiow,
                'mem_used_mb': wmu, 'mem_pct': wmp, 'mem_avail_mb': wma, 'temp_c': wtc,
                'rx_mbps': wrx, 'tx_mbps': wtx, 'ct': wct, 'ct_hw': whw, 'ct_sw': wsw, 'sn_drop': wsn}
    h3m = {'ts': ts, 'cpu': cpu, 'user': usr_a, 'sys': sys_a, 'iow': iow, 'sirq': sirq, 'mem_used_mb': mu_mb, 'mem_pct': mpct, 'mem_avail_mb': mavail, 'temp_c': tc, 'rx_mbps': rxm, 'tx_mbps': txm, 'ct': ct, 'ct_hw': hw, 'ct_sw': sw, 'sn_drop': snd}
    return {
        'v': 1, 'ts': now, 'window_s': 180, 'uptime_s': 185420 + (now % 3600),
        'cpu': {
            'busy_pct': cpu[-1], 'user_pct': usr_a[-1], 'sys_pct': sys_a[-1], 'sirq_pct': sirq[-1],
            'iow_pct': iow[-1], 'irq_pct': 0.2, 'cores': 4,
            'core_pct': [round(cpu[-1] * 0.9, 1), round(cpu[-1] * 1.1, 1), round(cpu[-1] * 0.7, 1), round(cpu[-1] * 1.2, 1)],
            'load1': 0.32, 'load5': 0.28, 'load15': 0.24, 'run_tasks': 2, 'total_tasks': 142,
            'ctxt_s': 1840, 'intr_s': 2410, 'throttle_count': 0,
            'policies': [{'name': 'policy0', 'cur_mhz': 2000, 'max_mhz': 2000, 'min_mhz': 600, 'gov': 'schedutil'}],
        },
        'psi': {'cpu': {'some10': 0.31, 'some60': 0.18}, 'memory': {'some10': 0.0, 'some60': 0.0}, 'io': {'some10': 0.04, 'some60': 0.02}},
        'thermal': {
            'max_c': tc[-1],
            'sensors': [
                {'id': 'thermal_zone0', 'name': 'SoC / CPU', 'raw_type': 'cpu-thermal', 'temp_c': tc[-1]},
                {'id': 'hwmon1_t1', 'name': 'Wi-Fi 2.4G', 'raw_type': 'mt7915_phy0', 'temp_c': round(tc[-1] - 4.1, 1)},
                {'id': 'hwmon2_t1', 'name': 'Wi-Fi 5G', 'raw_type': 'mt7976_phy1', 'temp_c': round(tc[-1] - 2.3, 1)},
            ],
            'cooling': [{'id': 'cooling_device0', 'type': 'thermal-cpufreq-0', 'cur': 0, 'max': 4}],
            'fans': [],
        },
        'memory': {
            'total_bytes': 520093696, 'avail_bytes': 378200000, 'used_bytes': 141893696, 'free_bytes': 234000000,
            'anon_bytes': 92400000, 'page_cache_bytes': 96200000, 'buffers_bytes': 24600000, 'tmpfs_shmem_bytes': 12400000,
            'slab_bytes': 38200000, 'slab_recl_bytes': 22400000, 'slab_unrecl_bytes': 15800000,
            'kernel_bytes': 8200000, 'dirty_bytes': 65536, 'writeback_bytes': 0,
            'swap_total_bytes': 260046848, 'swap_used_bytes': 8421376,
        },
        'vmstat': {'majflt_s': 0.0, 'swap_in_s': 0.0, 'swap_out_s': 0.0},
        'zram': [{'name': 'zram0', 'algo': 'lzo-rle', 'orig_bytes': 28400000, 'compr_bytes': 7100000, 'mem_used_bytes': 7650000, 'zero_pages': 312, 'same_pages': 84, 'ratio': 4.0}],
        'conntrack': {'count': ct[-1], 'max': 32768, 'buckets': 8192, 'hw': hw[-1], 'sw': sw[-1], 'cpu': ct[-1] - hw[-1] - sw[-1]},
        'softnet': {'processed': 98210412, 'dropped': 0, 'squeezed': 14, 'queue_len': 0, 'pps': 6840, 'drop_s': 0.0, 'squeeze_s': 0.0},
        'sockstat': {'sockets_used': 312, 'tcp_inuse': 68, 'tcp_orphan': 0, 'tcp_tw': 29, 'tcp_alloc': 84, 'tcp_mem_bytes': 1474560, 'udp_inuse': 22, 'udp_mem_bytes': 131072, 'frag_bytes': 0, 'tcp6_inuse': 14, 'udp6_inuse': 6},
        'fd': {'open': 1420, 'max': 50120, 'pct': 2.8},
        'ports': [
            {'name': 'wan', 'role': 'wan', 'state': 'up', 'up': True, 'speed_mbps': 2500, 'duplex': 'full', 'mtu': 1500, 'driver': 'mtk_soc_eth', 'carrier_downs': 0, 'rx_bps': int(rxm[-1] * 1e6), 'tx_bps': int(txm[-1] * 1e6), 'rx_drops': 0, 'tx_drops': 0, 'rx_errs': 0, 'tx_errs': 0},
            {'name': 'lan1', 'role': 'eth', 'state': 'up', 'up': True, 'speed_mbps': 1000, 'duplex': 'full', 'mtu': 1500, 'driver': 'mt7530-dsa', 'carrier_downs': 1, 'rx_bps': 2400000, 'tx_bps': 18500000, 'rx_drops': 0, 'tx_drops': 0, 'rx_errs': 0, 'tx_errs': 0},
            {'name': 'lan2', 'role': 'eth', 'state': 'up', 'up': True, 'speed_mbps': 1000, 'duplex': 'full', 'mtu': 1500, 'driver': 'mt7530-dsa', 'carrier_downs': 0, 'rx_bps': 480000, 'tx_bps': 1250000, 'rx_drops': 0, 'tx_drops': 0, 'rx_errs': 0, 'tx_errs': 0},
            {'name': 'phy0-ap0', 'role': 'wifi', 'state': 'up', 'up': True, 'mtu': 1500, 'driver': 'mt7915e', 'rx_bps': 3100000, 'tx_bps': 19200000, 'rx_drops': 0, 'tx_drops': 2, 'rx_errs': 0, 'tx_errs': 0},
            {'name': 'phy1-ap0', 'role': 'wifi', 'state': 'up', 'up': True, 'mtu': 1500, 'driver': 'mt7915e', 'rx_bps': 4200000, 'tx_bps': 28600000, 'rx_drops': 0, 'tx_drops': 0, 'rx_errs': 0, 'tx_errs': 0},
        ],
        'storage': [
            {'mount': '/overlay', 'dev': '/dev/ubi0_5', 'fstype': 'ubifs', 'total_bytes': 117440512, 'used_bytes': 28311552, 'free_bytes': 89128960, 'used_pct': 24.1, 'inodes_total': 16384, 'inodes_free': 14210},
            {'mount': '/tmp', 'dev': 'tmpfs', 'fstype': 'tmpfs', 'total_bytes': 260046848, 'used_bytes': 12400000, 'free_bytes': 247646848, 'used_pct': 4.8},
            {'mount': '/mnt/sda1', 'dev': '/dev/sda1', 'fstype': 'ext4', 'total_bytes': 128000000000, 'used_bytes': 18400000000, 'free_bytes': 109600000000, 'used_pct': 14.4, 'inodes_total': 7815168, 'inodes_free': 7791000},
        ],
        'flash': {'mtds': [{'id': 'mtd0', 'name': 'bl2'}, {'id': 'mtd1', 'name': 'fip'}, {'id': 'mtd2', 'name': 'ubi'}], 'ubis': [{'id': 'ubi0', 'max_ec': 19, 'bad_pebs': 0, 'avail_pebs': 24, 'total_pebs': 960}]},
        'writes': {'today_bytes': 1843200, 'budget_mb': 25},
        'subsystems': [
            {'id': 'net', 'name': 'Network & Offload', 'note': 'Packet routing, NAPI softirq & netifd', 'color': '#006FFF', 'cpu_pct': 3.4, 'avg_pct': 3.1, 'rss_bytes': 2457600, 'pids': [810]},
            {'id': 'wifi', 'name': 'Wi-Fi Radios', 'note': 'hostapd radios, client steering & crypto', 'color': '#F2B33D', 'cpu_pct': 2.1, 'avg_pct': 1.4, 'rss_bytes': 7801088, 'pids': [940]},
            {'id': 'jsp', 'name': 'jiospidown', 'note': 'Real-time telemetry collector & dashboard', 'color': '#1DB5C4', 'cpu_pct': 1.9, 'avg_pct': 1.5, 'rss_bytes': 9422528, 'pids': [2410, 1892]},
            {'id': 'dns', 'name': 'DNS & Ad blocker', 'note': 'dnsmasq, AdGuard Home & Stubby DoT', 'color': '#38C46A', 'cpu_pct': 1.4, 'avg_pct': 1.9, 'rss_bytes': 18120576, 'pids': [1120]},
            {'id': 'share', 'name': 'USB & Media Sharing', 'note': 'ksmbd & MiniDLNA services', 'color': '#A855F7', 'cpu_pct': 0.8, 'avg_pct': 0.6, 'rss_bytes': 11400000, 'pids': [1540, 1620]},
            {'id': 'sys', 'name': 'Core System', 'note': 'uhttpd, procd, ubusd & kernel tasks', 'color': '#8C929C', 'cpu_pct': 1.1, 'avg_pct': 0.7, 'rss_bytes': 14200000, 'pids': [1, 412]},
        ],
        'peaks': [
            {'ts': ts[115], 'id': 'dns', 'name': 'Ad blocker blocklist sync', 'color': '#38C46A', 'pct': round(cpu[115], 1)},
            {'ts': ts[42], 'id': 'net', 'name': 'Network softirq burst', 'color': '#006FFF', 'pct': round(cpu[42], 1)},
            {'ts': ts[-10], 'id': 'jsp', 'name': 'jiospidown telemetry sweep', 'color': '#1DB5C4', 'pct': round(cpu[-10], 1)},
        ],
        'processes': {
            'supported': True, 'min_ram_mb': 128,
            'list': [
                {'pid': 2410, 'name': 'jiospidownd', 'state': 'S', 'cpu_pct': 2.1, 'rss_bytes': 6422528, 'cmd': 'lua /usr/lib/jiospidown/jiospidownd.lua'},
                {'pid': 1892, 'name': 'jio-voice-core', 'state': 'S', 'cpu_pct': 1.2, 'rss_bytes': 4816896, 'cmd': '/usr/bin/jio-voice-core --ws 9444'},
                {'pid': 1120, 'name': 'dnsmasq', 'state': 'S', 'cpu_pct': 0.9, 'rss_bytes': 4120576, 'cmd': '/usr/sbin/dnsmasq -C /var/etc/dnsmasq.conf'},
                {'pid': 940, 'name': 'hostapd', 'state': 'S', 'cpu_pct': 0.6, 'rss_bytes': 3801088, 'cmd': '/usr/sbin/hostapd -s -g /var/run/hostapd/global'},
                {'pid': 810, 'name': 'netifd', 'state': 'S', 'cpu_pct': 0.3, 'rss_bytes': 2457600, 'cmd': '/sbin/netifd'},
            ],
        },
        'hist': h3m,
        'windows': {'3m': h3m, '1h': mk_win(60, 60, now // 60), '24h': mk_win(96, 900, now // 900)},
        'verdicts': [{'level': 'ok', 'title': 'Healthy headroom', 'detail': 'CPU, thermals, memory, packet queues and storage are all within normal limits.', 'metric': 'all'}],
    }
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
    if op == 'zapret_set':
        ZAPRET['enabled'] = bool(a['enabled']); ZAPRET['running'] = ZAPRET['enabled']
        if a.get('strategy'): ZAPRET['strategy_idx'] = int(a['strategy'])
        return 200, ZAPRET
    if op == 'zapret_find':
        ZAPRET['find'] = {'state': 'done', 'best_idx': 1, 'best': ZAPRET['strategies'][0]['name'], 'score': 6, 'max': 6}
        return 200, ZAPRET['find']
    if op == 'speedtest_start':
        SPEEDTEST['last'] = {'ts': int(time.time()), 'server': 'Jio Fiber (Mumbai)', 'ping_ms': 4.5, 'jitter_ms': 0.7, 'down_mbps': 301.4, 'up_mbps': 291.2}
        SPEEDTEST['live'] = SPEEDTEST['last'] | {'state': 'done'}
        return 200, SPEEDTEST['live']
    if op == 'parental_save':
        RTOOLS['parental'] = [r for r in RTOOLS['parental'] if r['mac'] != a['mac']] + [a]
        return 200, {'ok': True, 'rules': RTOOLS['parental']}
    if op == 'parental_del':
        RTOOLS['parental'] = [r for r in RTOOLS['parental'] if r['mac'] != a['mac']]
        return 200, {'ok': True, 'rules': RTOOLS['parental']}
    if op == 'mtu_probe':
        RTOOLS['mtu'] = {'mtu': 1492, 'mss': 1452, 'ts': int(time.time())}
        return 200, RTOOLS['mtu']
    if op == 'leds_set': return 200, {'ok': True, 'mode': a['mode'], 'count': 1}
    if op == 'share_ctl': return 200, RTOOLS['shares']
    if op == 'dlna_rescan': return 200, {'ok': True, 'ts': int(time.time())}
    if op == 'portspeed_set': return 200, {'ok': True}
    if op == 'wan_dad_set': return 200, {'ok': True}
    if op == 'update_check':
        UPDATE_MOCK['checked_at'] = int(time.time())
        return 200, UPDATE_MOCK
    if op == 'update_install':
        UPDATE_MOCK['install'] = {'can': False, 'why': 'running', 'job': {'state': 'running', 'step': 'Verifying SHA-256 checksum…'}}
        return 200, {'ok': True, 'job': UPDATE_MOCK['install']['job']}
    if op == 'mesh_add':
        MESH_MOCK['nodes'] = [n for n in MESH_MOCK['nodes'] if n['id'] != a['id']]
        MESH_MOCK['nodes'].append({
            'id': a['id'], 'name': a['name'], 'ip4': a['ip4'], 'mac': a.get('mac'), 'mode': a['mode'],
            'parent': a.get('parent') or 'self', 'model': 'Satellite AP', 'state': 'ok', 'clients': 0,
            'backhaul': {'kind': a['mode'], 'rtt_ms': 1.4}, 'radios': [], 'roam': {'ft_r': False, 'rrm_k': False, 'bss_v': False, 'steering': 'off'},
        })
        return 200, mesh_status()
    if op == 'mesh_del':
        MESH_MOCK['nodes'] = [n for n in MESH_MOCK['nodes'] if n['id'] != a['id']]
        return 200, mesh_status()
    if op == 'mesh_probe':
        return 200, {'ip4': a['ip4'], 'reachable': True, 'runs': 'OpenWrt / LuCI', 'rtt_ms': 1.9}
    if op == 'shield_set':
        for k in ('v6_frag_guard', 'wan_ping_v4', 'wan_ping_v6', 'pppoe_padt'):
            if k in a: SHIELD_MOCK[k] = bool(a[k])
        if 'dnsguard' in a: SHIELD_MOCK['dnsguard']['enabled'] = bool(a['dnsguard'])
        return 200, SHIELD_MOCK
    if op == 'sweep_v6_routes':
        n = len(SHIELD_MOCK['stale_v6_routes'])
        SHIELD_MOCK['stale_v6_routes'] = []
        return 200, {'ok': True, 'found': n, 'removed': n, 'prefixes': []}
    if op == 'pppoe_padt':
        return 200, {'ok': True, 'sessions': len(SHIELD_MOCK['pppoe_sessions']), 'prepared_frames': 0}
    if op == 'keeplist_sync':
        added = SHIELD_MOCK['keeplist_missing']
        SHIELD_MOCK['keeplist_missing'] = 0
        return 200, {'ok': True, 'added': added, 'total': 7}
    if op == 'reset_epoch_bump':
        SHIELD_MOCK['reset_epoch'] += 1
        return 200, {'ok': True, 'reset_epoch': SHIELD_MOCK['reset_epoch']}
    if op == 'ddns_save':
        DDNS_MOCK['entries'] = [e for e in DDNS_MOCK['entries'] if e['id'] != a['id']]
        DDNS_MOCK['entries'].append({
            'id': a['id'], 'provider': a['provider'], 'hostname': a['hostname'], 'zone': a.get('zone'),
            'enabled': a.get('enabled', True), 'ipv4': bool(a.get('ipv4', False)), 'ipv6': bool(a.get('ipv6', True)),
            'ipv4_effective': False, 'ipv6_effective': bool(a.get('ipv6', True)),
            'ipv4_blocked_reason': DDNS_MOCK['nat4']['status'] if DDNS_MOCK['nat4']['status'] != 'public' else None,
            'has_token': bool(a.get('token')), 'last_status': 'ready_v6_only', 'last_sync': int(time.time()),
        })
        return 200, DDNS_MOCK
    if op == 'ddns_del':
        DDNS_MOCK['entries'] = [e for e in DDNS_MOCK['entries'] if e['id'] != a['id']]
        return 200, DDNS_MOCK
    if op == 'ddns_sync':
        for e in DDNS_MOCK['entries']:
            if e['id'] == a['id']: e['last_sync'] = int(time.time())
        return 200, DDNS_MOCK
    if op == 'uplink_label':
        UPLINKS_MOCK['labels'][a['ifname']] = a['label']
        return 200, UPLINKS_MOCK
    if op == 'ont_scan_set':
        UPLINKS_MOCK['ont_scan_enabled'] = bool(a['enabled'])
        return 200, UPLINKS_MOCK
    if op == 'ont_probe':
        if not UPLINKS_MOCK['ont_scan_enabled']: return 400, {'error': 'scan_disabled'}
        UPLINKS_MOCK['last_ont'] = {'ip': '192.168.100.1', 'rtt_ms': 1.2, 'reachable': True, 'ts': int(time.time())}
        return 200, UPLINKS_MOCK['last_ont']
    if op == 'usb_pin_mac':
        UPLINKS_MOCK['usb_pins'][a['ifname']] = {'mac': a['mac'], 'ipv6_relay': bool(a.get('ipv6_relay'))}
        return 200, UPLINKS_MOCK
    if op in ('vpn_import_awg', 'vpn_import_ovpn'):
        kind = 'amneziawg' if op == 'vpn_import_awg' else 'openvpn'
        VPN_MOCK['tunnels'] = [x for x in VPN_MOCK['tunnels'] if x['id'] != a['id']]
        VPN_MOCK['tunnels'].append({
            'id': a['id'], 'name': a.get('label') or a['id'], 'kind': kind, 'role': 'client',
            'ifname': a['id'], 'up': False, 'enabled': True, 'endpoint': '198.51.100.20:51820',
            'dns_ip': None, 'has_v6': False, 'mtu': 1380 if kind == 'amneziawg' else 1400, 'route_all': False,
            'last_handshake': 0, 'rx_bytes': 0, 'tx_bytes': 0,
            'peers_count': 1, 'kill_switch': False, 'ipv6_leak_shield': True, 'dns_via_vpn': False, 'devices': [],
        })
        return 200, vpn_status()
    if op == 'vpn_toggle':
        t = next((x for x in VPN_MOCK['tunnels'] if x['id'] == a['id']), None)
        if not t: return 400, {'error': 'not_found'}
        if not a['enabled'] and t.get('kill_switch') and t.get('devices') and not a.get('keep_blocked') and not a.get('allow_direct'):
            return 200, {'requires_confirm': True, 'id': a['id'], 'pinned_count': len(t['devices'])}
        if a.get('allow_direct'): t['kill_switch'] = False
        t['enabled'] = bool(a['enabled']); t['up'] = bool(a['enabled'])
        return 200, vpn_status()
    if op == 'vpn_policy':
        t = next((x for x in VPN_MOCK['tunnels'] if x['id'] == a['id']), None)
        if not t: return 400, {'error': 'not_found'}
        for k in ('kill_switch', 'ipv6_leak_shield', 'dns_via_vpn', 'dns_ip', 'dns_ip2', 'block_dot'):
            if k in a: t[k] = a[k]
        if 'devices' in a:
            mv = set(a['devices'])
            for o in VPN_MOCK['tunnels']:
                if o['id'] != a['id']: o['devices'] = [m for m in o.get('devices', []) if m not in mv]
            t['devices'] = list(a['devices'])
        return 200, vpn_status()
    if op == 'vpn_import_wg':
        if a['id'] in ('wg_home', 'lan', 'wan'): return 400, {'error': 'reserved_ifname'}
        if '[Interface]' not in a['conf'] or 'PrivateKey' not in a['conf'] or 'PublicKey' not in a['conf']:
            return 400, {'error': 'invalid_conf'}
        ex = next((x for x in VPN_MOCK['tunnels'] if x['id'] == a['id']), None)
        if ex:
            ex['name'] = a.get('label') or a['id']; ex['up'] = True; ex['enabled'] = True
        else:
            VPN_MOCK['tunnels'].append({
                'id': a['id'], 'name': a.get('label') or a['id'], 'kind': 'wireguard', 'role': 'client',
                'ifname': a['id'], 'up': True, 'enabled': True, 'endpoint': '198.51.100.10:51820',
                'dns_ip': '10.64.0.1', 'has_v6': False, 'mtu': 1420,
                'last_handshake': int(time.time()), 'rx_bytes': 0, 'tx_bytes': 0,
                'peers_count': 1, 'kill_switch': False, 'ipv6_leak_shield': True, 'dns_via_vpn': False, 'devices': [],
            })
        return 200, vpn_status()
    if op == 'vpn_del':
        VPN_MOCK['tunnels'] = [x for x in VPN_MOCK['tunnels'] if x['id'] != a['id']]
        return 200, vpn_status()
    if op == 'vpn_split_set':
        if 'tunnel_id' in a: VPN_MOCK['split']['tunnel_id'] = a['tunnel_id']
        if 'enabled_groups' in a: VPN_MOCK['split']['enabled_groups'] = list(a['enabled_groups'])
        return 200, vpn_status()
    if op == 'vpn_probe':
        t = next((x for x in VPN_MOCK['tunnels'] if x['id'] == a['id']), None)
        if not t: return 400, {'error': 'not_found'}
        return 200, {'id': t['id'], 'up': t['up'], 'rtt_ms': 28.4 if t['up'] else None, 'rx_bytes': t['rx_bytes'], 'tx_bytes': t['tx_bytes'], 'ts': int(time.time())}
    if op == 'vpn_leak_test':
        t = next((x for x in VPN_MOCK['tunnels'] if x['id'] == a['id']), None)
        if not t: return 400, {'error': 'not_found'}
        checks = [
            {'id': 'exit_ip', 'label': 'Tunnel Exit IPv4', 'status': 'pass' if t['up'] else 'fail', 'detail': f"Tunnel active ({t.get('endpoint') or '10.2.0.2'}) · RTT 28.4 ms", 'counter_pkts': 0},
            {'id': 'dns_leak', 'label': 'DNS Leak & Reachability', 'status': 'pass' if t.get('dns_via_vpn') else 'warn', 'detail': 'Port 53 DNAT forced into tunnel' if t.get('dns_via_vpn') else 'Using router DoT / AdGuard DNS outside tunnel', 'counter_pkts': 412 if t.get('dns_via_vpn') else 0},
            {'id': 'ipv6', 'label': 'IPv6 Leak Shield', 'status': 'pass' if (t.get('has_v6') or t.get('ipv6_leak_shield', True)) else 'fail', 'detail': 'Native Jio IPv6 blocked for pinned devices', 'counter_pkts': 148},
            {'id': 'dot_guard', 'label': 'DoT / DoQ (Port 853) Guard', 'status': 'pass' if t.get('block_dot') else 'warn', 'detail': 'Port 853 blocked so Private DNS follows tunnel' if t.get('block_dot') else 'Port 853 allowed — Private DNS bypasses DNAT', 'counter_pkts': 12 if t.get('block_dot') else 0},
            {'id': 'kill_switch', 'label': 'Kill Switch & Boot Guard', 'status': 'pass' if t.get('kill_switch') else 'warn', 'detail': 'Strict kill switch + forward/input 53 boot guard verified', 'counter_pkts': 0},
            {'id': 'offload', 'label': 'fw4 Offload Mark Guard', 'status': 'pass', 'detail': 'ct mark bypass active — pinned devices skip offload', 'counter_pkts': 0},
        ]
        sc = sum(20 if c['status'] == 'pass' else 10 if c['status'] == 'warn' else 0 for c in checks)
        pct = round(sc * 100 / (20 * len(checks)))
        gr = 'A+' if pct >= 95 else 'A' if pct >= 85 else 'B' if pct >= 70 else 'C' if pct >= 50 else 'FAIL'
        return 200, {'id': t['id'], 'name': t['name'], 'score': pct, 'grade': gr, 'exit_ip': '10.2.0.2', 'tunnel_dns': t.get('dns_ip'), 'checks': checks, 'ts': int(time.time())}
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
    if op == 'kick': return 200, {'ok': True, 'kicked': True}
    if op == 'wake': return 200, {'ok': True, 'targets': ['br-lan'], 'packets': 2}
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
        if op == 'rt': return self.j(200, mock_rt())
        if op == 'zapret_status': return self.j(200, ZAPRET)
        if op == 'speedtest_status': return self.j(200, SPEEDTEST)
        if op == 'tools_status': return self.j(200, RTOOLS)
        if op == 'vpn_status': return self.j(200, vpn_status())
        if op == 'update_status': return self.j(200, UPDATE_MOCK)
        if op == 'mesh_status': return self.j(200, mesh_status())
        if op == 'shield_status': return self.j(200, SHIELD_MOCK)
        if op == 'ddns_status': return self.j(200, DDNS_MOCK)
        if op == 'uplinks_status': return self.j(200, UPLINKS_MOCK)
        if op == 'caps': return self.j(200, build_caps(force=False))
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
        if op == 'caps_refresh': return self.j(200, build_caps(force=True))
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
