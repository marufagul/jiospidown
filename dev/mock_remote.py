"""Remote access API for dev/mock.py (/api/remote/*, router/lib/jiospidown/remote/api.lua). Stateful:
setup jobs walk through their steps a second at a time, so the page's progress, sign-in and
verification screens can be seen. Start state with mock.py --remote=<state>:

  fresh            neither is set up (the default)            outside     both set up outside jiospidown
  running          both set up by jiospidown, connected, Access verified
  ts-login         a Tailscale setup waiting for you to sign in (signs in by itself after 20 s)
  ts-approval      waiting for approval in the admin console   ts-serve    waiting for HTTPS to be turned on
  ts-serve-failed  tailscale serve failed: offers the Tailscale address instead
  ts-stopped       Tailscale turned off                        ts-routes   home network shared, route not approved
  cf-public        the hostname was public: tunnel stopped (and the health item)
  cf-anyway        running without Access, as the owner chose  cf-unreachable  verified never: not reachable yet
  cf-connect       setup failed: no connection to Cloudflare (a bad token)
  missing          both removed by a firmware upgrade (health items)
  lowmem           a 48 MB router: setup refused             offline     the package server is unreachable
  static           no cloudflared in the feed: the pinned official build is offered
  vendor           vendor firmware (Airtel): read-only, cloudflared set up outside jiospidown
Bare --remote is `outside` (its meaning before phase 10). MOCK_VERIFY=public|unreachable makes a new
tunnel setup end that way. No real network, tokens or keys: any token-shaped value is accepted."""
import base64, json, re, time

HOST = 'router.example.com'
TS_URL = 'https://login.tailscale.com/a/0f1e2d3c4b5a'
STATES = ['fresh', 'outside', 'running', 'ts-login', 'ts-approval', 'ts-serve', 'ts-serve-failed', 'ts-stopped', 'ts-routes',
          'cf-public', 'cf-anyway', 'cf-unreachable', 'cf-connect', 'missing', 'lowmem', 'offline', 'static', 'vendor']
NAMES = {'tailscale': 'Tailscale', 'cloudflare': 'Cloudflare Tunnel', 'wireguard': 'WireGuard'}

def ts_running(**k):
    s = {'installed': True, 'managed': True, 'running': True, 'rss_bytes': 31 << 20, 'expose': 'serve', 'ssh': True, 'fw_zone': True, 'enabled': True,
         'version': '1.104.6', 'dns_name': 'home-router.tail1234.ts.net', 'name': 'home-router', 'ip4': '100.101.102.103', 'ip6': 'fd7a:115c:a1e0::1',
         'backend': 'Running', 'routes': [], 'url': 'https://home-router.tail1234.ts.net/', 'state': 'running'}
    s.update(k); return s
def cf_running(**k):
    now = int(time.time())
    s = {'installed': True, 'managed': True, 'running': True, 'rss_bytes': 34 << 20, 'connections': 4, 'version': '2026.10.6', 'hostname': HOST, 'enabled': True,
         'verified': True, 'verified_at': now - 7200, 'checked_at': now - 7200, 'verify': 'verified', 'public_stopped': False, 'allow_public': False,
         'source': 'feed', 'mem_limit_mb': 32, 'token_set': True, 'state': 'running'}
    s.update(k); return s
def wg_running(**k):
    now = int(time.time())
    s = {'installed': True, 'pkg_installed': True, 'managed': True, 'running': True, 'enabled': True,
         'iface': 'wg_home', 'port': 51820, 'endpoint': '203.0.113.10', 'subnet4': '10.66.66.1/24', 'subnet6': 'fd66:66:66::1/64',
         'public_key': 'mMockServerPubKey00000000000000000000000001=', 'fw_zone': True,
         'peers': [{'name': 'Phone', 'pub': 'mMockPeerPubKey0000000000000000000000000001=', 'ip4': '10.66.66.2', 'mode': 'lan_dns', 'latest_handshake': now - 45, 'rx_bytes': 1240000, 'tx_bytes': 4820000}],
         'state': 'running'}
    s.update(k); return s
ABSENT = {'installed': False, 'managed': False, 'running': False, 'state': 'absent'}

def why_text(kind, why, mbytes=0):
    n = NAMES[kind]
    return {'vendor_firmware': "This router's firmware can't add packages, so jiospidown can only show remote access that's already set up.",
            'low_memory': f'This router has too little free memory to run {n} safely.',
            'offline': "Couldn't reach the package server. Check the router's internet connection, then check again.",
            'no_space': f"There isn't enough free storage for {n} (about {mbytes} MB). Free up space, then check again."}.get(why, why)

class Remote:
    def __init__(self, state='fresh', vendor=False):
        if state not in STATES: raise SystemExit('mock.py: --remote is one of ' + ' '.join(STATES))
        self.scn = state; self.jobs = {}; self.seq = 0; self.firmware = 'vendor' if state == 'vendor' or vendor else 'openwrt'
        self.ts, self.cf, self.wg = dict(ABSENT), dict(ABSENT), dict(ABSENT)
        now = int(time.time())
        if state in ('outside', 'vendor'):
            self.cf = {'installed': True, 'managed': False, 'running': True, 'rss_bytes': 30 << 20, 'connections': 4, 'version': '2025.1.0', 'state': 'outside'}
            if state == 'outside': self.ts = {'installed': True, 'managed': False, 'running': True, 'rss_bytes': 24 << 20, 'version': '1.80.3', 'dns_name': 'home-router.tail1234.ts.net', 'ip4': '100.101.102.103', 'backend': 'Running', 'state': 'outside'}
        if state in ('running', 'ts-stopped', 'ts-routes', 'cf-public', 'cf-anyway', 'cf-unreachable'):
            self.ts = ts_running(); self.cf = cf_running(); self.wg = wg_running()
        if state == 'ts-stopped': self.ts.update(running=False, enabled=False, state='stopped', rss_bytes=None, backend=None)
        if state == 'ts-routes': self.ts['routes'] = [{'cidr': '192.168.1.0/24', 'approved': False}]
        if state == 'cf-public': self.cf.update(running=False, verified=False, verify='exposed', public_stopped=True, state='paused_public', rss_bytes=None, connections=None, checked_at=now - 600)
        if state == 'cf-anyway': self.cf.update(verified=False, verify='exposed', allow_public=True, checked_at=now - 600)
        if state == 'cf-unreachable': self.cf.update(verified=False, verify='unreachable', verified_at=None, checked_at=now - 300)
        if state == 'missing':
            self.ts = {'installed': False, 'managed': True, 'running': False, 'state': 'missing', 'routes': [], 'ssh': True, 'expose': 'serve'}
            self.cf = {'installed': False, 'managed': True, 'running': False, 'state': 'missing', 'hostname': HOST, 'token_set': True}
        if state in ('ts-login', 'ts-approval', 'ts-serve'):
            j = self.job('tailscale', 'apply', {'options': {'dashboard': True, 'ssh': True}}); j['t'] = time.time() - 6
            for s in j['steps'][:3]: s['status'] = 'ok'
        if state == 'ts-serve-failed':
            self.ts = ts_running(url=None)
            j = self.job('tailscale', 'apply', {'options': {'dashboard': True}}); self.finish(j, False, 'serve'); j['needs'] = 'bind_fallback'
            for s in j['steps']: s['status'] = 'ok'
            j['steps'][-1].update(status='failed', detail="Tailscale couldn't share the dashboard. You can open it at the router's Tailscale address instead.", tech='error: serve: this node is not allowed to use serve')
        if state == 'cf-connect':
            j = self.job('cloudflare', 'apply', {'hostname': HOST}); self.finish(j, False, 'connect')
            for s in j['steps'][:4]: s['status'] = 'ok'
            j['steps'][4].update(status='failed', detail="Couldn't connect to Cloudflare. Check the token and try again.", tech='no ha_connections within 60 s')
            j['steps'][5]['status'] = 'skipped'
            self.cf = cf_running(connections=0, state='connecting', verified=False, verify=None, verified_at=None, checked_at=None)

    def tool(self, kind):
        return {'tailscale': self.ts, 'cloudflare': self.cf, 'wireguard': self.wg}[kind]

    # ---------------------------------------------------------------- checks and plans
    def check(self, kind):
        now = int(time.time())
        st = self.tool(kind)
        c = {'kind': kind, 'firmware': self.firmware, 'pkg_manager': None if self.firmware == 'vendor' else 'apk', 'ram_total_kb': 49152 if self.scn == 'lowmem' else 1015808,
             'installed': bool(st.get('installed')), 'checked_at': now, 'ram_kb': 1024 if kind == 'wireguard' else (40 if kind == 'tailscale' else 35) * 1024, 'ram_warn': False,
             'lan_routes': ['192.168.1.0/24'], 'dropbear': {'ports': [22], 'ifaces': []}}
        if kind == 'wireguard':
            c['pkg_installed'] = bool(st.get('pkg_installed', st.get('installed')))
            c['installed'] = c['pkg_installed']
            c['wan'] = {'ip4': '203.0.113.10', 'ip6': '2001:db8:aa::1', 'cgnat4': False, 'suggested': '203.0.113.10'}
        why = 'vendor_firmware' if self.firmware == 'vendor' else ('low_memory' if (self.scn == 'lowmem' and kind != 'wireguard') else 'offline' if self.scn == 'offline' else None)
        if not why and not c['installed']:
            if kind == 'tailscale':
                c['install'] = {'pkg': 'tailscale', 'source': 'feed', 'manager': 'apk', 'download_bytes': 10748116, 'installed_bytes': 28423147,
                                'packages': [{'name': 'kmod-tun', 'version': '6.12.112-r1'}, {'name': 'tailscale', 'version': '1.104.6-r1'}]}
            elif kind == 'wireguard':
                c['install'] = {'pkg': 'wireguard-tools', 'source': 'feed', 'manager': 'apk', 'download_bytes': 128000, 'installed_bytes': 340000,
                                'packages': [{'name': 'kmod-wireguard', 'version': '6.12.112-r1'}, {'name': 'wireguard-tools', 'version': '1.0.20250521-r1'}]}
            elif self.scn == 'static':
                c['install'] = {'pkg': 'cloudflared', 'source': 'static', 'version': '2026.11.2', 'arch': 'arm64', 'download_bytes': 37820665, 'installed_bytes': 37820665, 'packages': []}
            else:
                c['install'] = {'pkg': 'cloudflared', 'source': 'feed', 'manager': 'apk', 'download_bytes': 9102776, 'installed_bytes': 25738179,
                                'packages': [{'name': 'cloudflared', 'version': '2026.10.6-r1'}]}
        c.update(ok=why is None, why=why, why_text=why and why_text(kind, why), can_install=why is None and not c['installed'])
        return c

    def plan(self, kind, o, host):
        chk = self.checks.get(kind) if hasattr(self, 'checks') else None
        chk = chk or self.check(kind)
        a, need = [], []
        def add(id, text, impact, consent=None, tech=None):
            a.append({'id': id, 'text': text, 'impact': impact, 'consent': consent, 'tech': tech})
            if consent: need.append(consent)
        mb = lambda b: f'{round(b / 1048576)} MB'
        d = chk.get('install')
        if kind == 'tailscale':
            if d and not chk['installed']:
                add('install', 'Install Tailscale', f"Downloads {mb(d['download_bytes'])} and uses about {mb(d['installed_bytes'])} of storage, plus about 40 MB of memory while it runs. A firmware upgrade removes it; your settings are kept.",
                    'install', 'apk add tailscale (kmod-tun 6.12.112-r1, tailscale 1.104.6-r1)')
            add('start', 'Start Tailscale and sign in', "Tailscale won't change this router's DNS settings. Nothing else restarts.", None, 'tailscale up --accept-dns=false')
            if o.get('dashboard', True):
                if o.get('expose') == 'bind': add('dashboard', "Open this dashboard at the router's Tailscale address", 'The dashboard restarts for about a second and still asks for your password.', None, 'listen on <Tailscale IPv4>:9080')
                else: add('dashboard', 'Open this dashboard from your tailnet over HTTPS', 'Only devices in your tailnet can open it. The dashboard restarts for about a second and still asks for your password.', None, 'tailscale serve --bg http://127.0.0.1:9080')
            if o.get('ssh'): add('ssh', 'Allow SSH to this router from your tailnet', 'Your SSH keys and password keep working.', None, 'dropbear port 22')
            if o.get('routes'): add('routes', 'Make your home network reachable from your tailnet', 'Every device on 192.168.1.0/24 becomes reachable from your tailnet. You also need to approve the route in the Tailscale admin console.', 'routes', '--advertise-routes=192.168.1.0/24')
            if o.get('ssh') or o.get('routes') or (o.get('dashboard', True) and o.get('expose') == 'bind'):
                add('fw_zone', 'Add a firewall zone for Tailscale', 'It lets in only what you chose above. The firewall reloads; existing connections should continue.', 'fw_zone', 'zone jiospidown_ts on tailscale0, input REJECT')
        elif kind == 'wireguard':
            port = int(o.get('port') or 51820)
            if d and not chk.get('pkg_installed'):
                kb = max(1, d['installed_bytes'] // 1024)
                add('install', 'Install WireGuard kernel support and tools', f'Small OpenWrt packages (~{kb} KB total, under 0.5 MB). Runs in the Linux kernel.', 'install', 'kmod-wireguard wireguard-tools')
            add('iface', 'Create Home WireGuard interface (wg_home)', 'Assigns private VPN subnet 10.66.66.1/24 without changing your existing LAN or any existing wg0 tunnel.', None, f'uci network.wg_home listen_port={port}')
            add('fw_zone', f'Allow WireGuard UDP port {port} and home access', 'Lets your paired WireGuard devices reach the dashboard, local SIP voice extensions, and home LAN.', 'fw_zone', f'firewall.jiospidown_wg, rule jiospidown_wg_in udp/{port}')
        else:
            add('token', 'Save the tunnel token on the router', "Only the router's administrator account can read it. jiospidown never shows it again or writes it to a log.", None, '/etc/jiospidown/cloudflared.token, mode 600')
            if d and not chk['installed']:
                if d['source'] == 'static':
                    add('install', f"Download Cloudflare Tunnel from Cloudflare ({mb(d['download_bytes'])})", "Your firmware's package list doesn't include it, so jiospidown downloads Cloudflare's official build and installs it only if its checksum matches. A firmware upgrade removes it.",
                        'install', 'cloudflared 2026.11.2 linux-arm64, SHA-256 04a7b7f08bce85d56b26ffe1fdbfbb21a074495a363d16f0783c40e25b5c5281 → /usr/libexec/jiospidown/cloudflared')
                else:
                    add('install', 'Install Cloudflare Tunnel', f"Downloads {mb(d['download_bytes'])} and uses about {mb(d['installed_bytes'])} of storage. A firmware upgrade removes it; your settings are kept.", 'install', 'apk add cloudflared')
            add('service', 'Run the tunnel as part of jiospidown', 'Uses about 35 MB of memory. Nothing else restarts.', None, "service jiospidown-tunnel (GOMEMLIMIT=32MiB, token in its environment); the package's own cloudflared service stays off")
            ok = bool(host and re.match(r'^[a-z0-9][a-z0-9.-]*\.[a-z][a-z0-9-]*$', host))
            add('verify', f"Check that {host if ok else 'your hostname'} asks for a Cloudflare Access sign-in", "If anyone on the internet can reach the dashboard's sign-in page without Access, jiospidown stops the tunnel and tells you.", None, 'anonymous GET https://<hostname>/api/remote/probe')
        return {'actions': a, 'consents': need, 'check': {'ok': chk['ok'], 'why': chk['why'], 'why_text': chk['why_text'], 'installed': chk['installed']}}

    # ---------------------------------------------------------------- jobs (each step about a second)
    STEPS = {
        ('tailscale', 'apply'): [('check', 'Check this router'), ('install', 'Install Tailscale'), ('firewall', 'Add the firewall zone'), ('service', 'Start Tailscale'), ('signin', 'Sign in to Tailscale'), ('dashboard', 'Open the dashboard from your tailnet')],
        ('tailscale', 'connect'): [('service', 'Start Tailscale'), ('signin', 'Sign in to Tailscale')],
        ('tailscale', 'disconnect'): [('stop', 'Turn off Tailscale')],
        ('tailscale', 'remove'): [('logout', 'Sign out of Tailscale'), ('cleanup', "Remove jiospidown's firewall zone and settings"), ('uninstall', 'Uninstall Tailscale')],
        ('cloudflare', 'apply'): [('check', 'Check this router'), ('token', 'Save the tunnel token'), ('install', 'Install Cloudflare Tunnel'), ('service', 'Start the tunnel'), ('connect', 'Connect to Cloudflare'), ('verify', 'Check that Cloudflare Access protects the dashboard')],
        ('cloudflare', 'connect'): [('service', 'Start the tunnel'), ('connect', 'Connect to Cloudflare'), ('verify', 'Check that Cloudflare Access protects the dashboard')],
        ('cloudflare', 'run_anyway'): [('service', 'Start the tunnel'), ('connect', 'Connect to Cloudflare'), ('verify', 'Check that Cloudflare Access protects the dashboard')],
        ('cloudflare', 'verify'): [('verify', 'Check that Cloudflare Access protects the dashboard')],
        ('cloudflare', 'disconnect'): [('stop', 'Stop the tunnel')],
        ('cloudflare', 'remove'): [('stop', 'Stop the tunnel'), ('cleanup', "Delete the token and jiospidown's settings"), ('uninstall', 'Uninstall Cloudflare Tunnel')],
        ('wireguard', 'apply'): [('check', 'Check router & WireGuard support'), ('install', 'Ensure WireGuard packages'), ('iface', 'Configure Home WireGuard interface'), ('firewall', 'Configure WireGuard firewall zone')],
        ('wireguard', 'connect'): [('service', 'Start WireGuard Home VPN')],
        ('wireguard', 'disconnect'): [('stop', 'Stop WireGuard Home VPN')],
        ('wireguard', 'remove'): [('cleanup', 'Remove Home WireGuard interface and firewall zone'), ('uninstall', 'Uninstall WireGuard packages')],
    }
    def job(self, kind, verb, args):
        self.seq += 1; jid = f'{int(time.time())}-{self.seq}-mock'
        steps = [{'id': i, 'text': t, 'status': 'pending'} for i, t in self.STEPS.get((kind, verb), [])]
        if kind == 'tailscale' and verb == 'apply':
            o = args.get('options') or {}
            if not (o.get('ssh') or o.get('routes') or o.get('expose') == 'bind'): steps = [s for s in steps if s['id'] != 'firewall']
            if o.get('dashboard') is False: steps = [s for s in steps if s['id'] != 'dashboard']
        j = {'id': jid, 'kind': kind, 'verb': verb, 'done': False, 'steps': steps, 't0': int(time.time()), 't': time.time(), 'args': args}
        self.jobs[jid] = j; return j
    def finish(self, j, ok, err=None, result=None):
        j.update(done=True, ok=ok, error=err, t1=int(time.time()))
        if result is not None: j['result'] = result
        for s in j['steps']:
            if s['status'] in ('pending', 'running'): s['status'] = 'skipped'
    def running(self, kind):
        for j in self.jobs.values():
            if j['kind'] == kind and not j['done']: return j['id']

    def advance(self):
        """Move every live job on by however much time has passed: one step a second."""
        for j in list(self.jobs.values()):
            if j['done']: continue
            if j['verb'] == 'check':
                if time.time() - j['t'] > 1.5: self.checks = getattr(self, 'checks', {}); self.checks[j['kind']] = self.check(j['kind']); self.finish(j, True, None, self.checks[j['kind']])
                continue
            while not j['done'] and time.time() - j['t'] >= 1:
                cur = next((s for s in j['steps'] if s['status'] in ('pending', 'running')), None)
                if not cur: self.complete(j); break
                if cur['status'] == 'pending': cur['status'] = 'running'; j['t'] += 1; continue
                if not self.step_done(j, cur): break   # waiting for the person (sign-in, approval, HTTPS)
                j['t'] += 1
    def step_done(self, j, s):
        k, scn, a = j['kind'], self.scn, j['args']
        if k == 'tailscale' and s['id'] == 'signin':
            if scn == 'ts-approval' and not j.get('approved'):
                j['needs'] = 'approval'; s['detail'] = 'Waiting for approval in the Tailscale admin console'
                if time.time() - j['t'] > 25: j['approved'] = j['signed'] = True
                return False
            if not j.get('signed'):
                j['auth_url'] = TS_URL; s['detail'] = 'Waiting for you to sign in'
                if time.time() - j['t'] > 20: j['signed'] = True
                return False
            j.pop('auth_url', None); j.pop('needs', None); s['status'] = 'ok'; s['detail'] = 'Signed in as home-router.tail1234.ts.net'; return True
        if k == 'tailscale' and s['id'] == 'dashboard' and scn == 'ts-serve' and not j.get('https'):
            j['needs'] = 'serve_enable'; j['needs_url'] = 'https://login.tailscale.com/f/serve?node=nFAKE'
            s['detail'] = "Turn on HTTPS certificates in the Tailscale admin console. Setup continues once they're on."
            if time.time() - j['t'] > 25: j['https'] = True
            return False
        if k == 'tailscale' and s['id'] == 'dashboard': j.pop('needs', None); j.pop('needs_url', None); s['detail'] = None
        if s['id'] == 'install' and self.tool(k).get('installed'): s['status'] = 'skipped'; s['detail'] = 'Already installed'; return True
        if s['id'] == 'uninstall' and not a.get('uninstall'): s['status'] = 'skipped'; s['detail'] = f'{NAMES[k]} stays installed'; return True
        if s['id'] == 'connect': s['detail'] = '4 connections to Cloudflare'
        if s['id'] == 'verify':
            res = 'exposed' if j['verb'] == 'run_anyway' and self.cf.get('verify') == 'exposed' else os_verify() if j['verb'] == 'apply' else 'verified'
            host = a.get('hostname') or self.cf.get('hostname') or HOST
            j['result'] = {'result': res, 'status': 302 if res == 'verified' else 200, 'checked_at': int(time.time())}
            s['tech'] = 'HTTP 302 → team.cloudflareaccess.com' if res == 'verified' else 'HTTP 200'
            if res == 'verified': s['status'] = 'ok'; s['detail'] = 'Protected by Cloudflare Access'
            elif res == 'exposed' and j['verb'] == 'run_anyway': s['status'] = 'failed'; s['detail'] = f"Anyone on the internet can reach the dashboard's sign-in page at {host}. The tunnel keeps running because you chose Run anyway."
            elif res == 'exposed': s['status'] = 'failed'; s['detail'] = f"Anyone on the internet could reach the dashboard's sign-in page, so jiospidown stopped the tunnel. Add a Cloudflare Access application for {host}, then check again."
            else: s['status'] = 'failed'; s['detail'] = f"Couldn't reach {host} from the internet yet. Check its public hostname route in the Cloudflare dashboard, then check again."
            return True
        s['status'] = 'ok'; return True
    def complete(self, j):
        k, v, a = j['kind'], j['verb'], j['args']
        now = int(time.time())
        if k == 'tailscale':
            if v in ('apply', 'connect'):
                o = a.get('options') or {}
                prev = self.ts if self.ts.get('managed') else {}
                self.ts = ts_running(ssh=bool(o.get('ssh', prev.get('ssh'))), routes=[{'cidr': '192.168.1.0/24', 'approved': False}] if o.get('routes') else prev.get('routes', []),
                                     expose=o.get('expose') or 'serve', fw_zone=bool(o.get('ssh') or o.get('routes') or o.get('expose') == 'bind'))
                if o.get('expose') == 'bind': self.ts['url'] = 'http://100.101.102.103:9080/'
                if o.get('dashboard') is False: self.ts['url'] = None
            if v == 'disconnect': self.ts.update(running=False, enabled=False, state='stopped', rss_bytes=None)
            if v == 'remove': self.ts = dict(ABSENT) if a.get('uninstall') else {'installed': True, 'managed': False, 'running': False, 'state': 'outside', 'version': '1.104.6'}
        elif k == 'wireguard':
            if v in ('apply', 'connect'):
                o = a.get('options') or {}
                prev = self.wg if self.wg.get('managed') else {}
                self.wg = wg_running(port=int(o.get('port') or prev.get('port') or 51820), endpoint=o.get('endpoint') or prev.get('endpoint') or '203.0.113.10', peers=list(prev.get('peers', [])))
            if v == 'disconnect': self.wg.update(running=False, enabled=False, state='stopped')
            if v == 'remove': self.wg = dict(ABSENT)
        else:
            res = (j.get('result') or {}).get('result')
            if j.get('outside'): return self.finish(j, res == 'verified', None, j.get('result'))   # someone else's tunnel: nothing changes
            if v in ('apply', 'connect', 'run_anyway', 'verify') and res:
                c = self.cf if self.cf.get('managed') else cf_running(source='static' if self.scn == 'static' else 'feed')
                c.update(hostname=a.get('hostname') or c.get('hostname') or HOST, checked_at=now, verify=res, verified=res == 'verified', enabled=True)
                if res == 'verified': c.update(verified_at=now, public_stopped=False, allow_public=False)
                if v == 'run_anyway': c.update(allow_public=True, public_stopped=False)
                if res == 'exposed' and not c.get('allow_public'): c.update(public_stopped=True, running=False, connections=None, rss_bytes=None)
                else: c.update(running=True, connections=4, rss_bytes=34 << 20)
                c['state'] = 'paused_public' if c.get('public_stopped') and not c.get('allow_public') else 'running'
                self.cf = c
                ok = res == 'verified' or v == 'run_anyway'
                return self.finish(j, ok, None if res == 'verified' else res)
            if v == 'disconnect': self.cf.update(running=False, enabled=False, state='stopped', rss_bytes=None, connections=None)
            if v == 'remove': self.cf = dict(ABSENT) if a.get('uninstall') else {'installed': True, 'managed': False, 'running': False, 'state': 'outside'}
        self.finish(j, True)

    def health(self):
        out, now = [], int(time.time())
        gone = [NAMES[k] for k, x in (('tailscale', self.ts), ('cloudflare', self.cf), ('wireguard', self.wg)) if x.get('state') == 'missing']
        if gone:   # one item for both, as remote/handlers.lua does
            many = len(gone) > 1
            out.append({'id': 'remote_missing', 'level': 'warn', 'since': now - 3600, 'action': 'view:remote', 'fix': f"Reinstall {'them' if many else 'it'} from Settings → Remote access.",
                        'text': f"{' and '.join(gone)} {'are' if many else 'is'} no longer installed, so remote access through {'them' if many else 'it'} is off. Firmware upgrades remove added packages."})
        if self.cf.get('verify') == 'exposed' and self.cf.get('managed'):
            paused = self.cf.get('public_stopped') and not self.cf.get('allow_public')
            out.append({'id': 'remote_public', 'level': 'error', 'since': self.cf.get('checked_at') or now, 'action': 'view:remote', 'fix': f'Add a Cloudflare Access application for {self.cf.get("hostname")}, then check again in Settings → Remote access.',
                        'text': "jiospidown stopped the Cloudflare Tunnel because anyone on the internet could reach your dashboard's sign-in page." if paused else f"Anyone on the internet can reach your dashboard's sign-in page at {self.cf.get('hostname')} without a Cloudflare Access sign-in."})
        return out

    # ---------------------------------------------------------------- the routes
    def status(self):
        self.advance()
        out = {'firmware': self.firmware, 'pkg_manager': None if self.firmware == 'vendor' else 'apk', 'port': 9080, 'checks': getattr(self, 'checks', {})}
        for k, s in (('tailscale', self.ts), ('cloudflare', self.cf), ('wireguard', self.wg)):
            s = dict(s); jid = self.running(k)
            if jid and self.jobs[jid]['verb'] != 'check': s['state'] = 'working'; s['job'] = jid
            done = [j for j in self.jobs.values() if j['kind'] == k and j['done'] and j['verb'] != 'check']
            if done: s['last'] = {x: v for x, v in done[-1].items() if x not in ('t', 'args', 'approved', 'signed', 'https', 'outside')}
            out[k] = s
        return out

def os_verify():
    import os
    return {'public': 'exposed', 'unreachable': 'unreachable'}.get(os.environ.get('MOCK_VERIFY', ''), 'verified')

def valid_token(t):
    """remote/cloudflare.lua valid_token: a tunnel token is base64 JSON with the account, tunnel and secret."""
    if not isinstance(t, str) or not 80 <= len(t) <= 4096 or not re.fullmatch(r'eyJ[\w+/=-]+', t): return False
    try: j = base64.b64decode(t + '=' * (-len(t) % 4), altchars=b'-_' if '-' in t or '_' in t else None).decode('utf-8', 'replace')
    except ValueError: return False
    return all(re.search(f'"{k}"\\s*:', j) for k in 'ats')

def route(h, R, method, name, q, body):
    """h: the request handler (h.j(code, obj)); R: the Remote state; name: /api/remote/<name>."""
    R.advance()
    g = lambda k: (q.get(k) or [None])[0]
    if name == 'probe': return h.j(404, {'error': 'not found'})
    b = body() if method == 'POST' else {}
    kind = b.get('kind') if method == 'POST' else g('kind')
    if name not in ('status', 'job', 'wg_peer_add', 'wg_peer_del') and kind not in NAMES: return h.j(400, {'error': 'kind'})
    if name == 'status': return h.j(200, R.status())
    if name == 'job':
        j = R.jobs.get(g('id') or '')
        if not j: return h.j(404, {'error': 'job'})
        return h.j(200, {k: v for k, v in j.items() if k not in ('t', 'args', 'approved', 'signed', 'https')})
    if name in ('wg_peer_add', 'wg_peer_del'):
        if method != 'POST': return h.j(405, {'error': 'POST'})
        if name == 'wg_peer_add':
            pname = re.sub(r'[\x00-\x1f\x7f<>"]', '', str(b.get('name') or '')).strip()
            if not 1 <= len(pname) <= 32: return h.j(400, {'error': 'name'})
            if not R.wg.get('managed'): return h.j(409, {'error': 'not_set_up'})
            mode = 'full_tunnel' if b.get('mode') == 'full_tunnel' else 'lan_dns'
            peers = R.wg.setdefault('peers', [])
            used = {int(p['ip4'].rsplit('.', 1)[1]) for p in peers if p.get('ip4', '').startswith('10.66.66.')} | {1}
            oct_n = next((i for i in range(2, 255) if i not in used), None)
            if not oct_n: return h.j(400, {'error': 'subnet_full'})
            pub = base64.b64encode(f'mockpeer-{oct_n:03d}'.ljust(32, '0').encode()).decode()
            priv = base64.b64encode(f'mockpriv-{oct_n:03d}'.ljust(32, '0').encode()).decode()
            psk = base64.b64encode(f'mockpsk--{oct_n:03d}'.ljust(32, '0').encode()).decode()
            ip4, ip6 = f'10.66.66.{oct_n}', f'fd66:66:66::{oct_n}'
            peer = {'name': pname, 'pub': pub, 'ip4': ip4, 'ip6': ip6, 'mode': mode}
            peers.append(peer)
            ep = str(b.get('endpoint') or R.wg.get('endpoint') or '203.0.113.10')
            if ':' in ep and not ep.startswith('['): ep = f'[{ep}]'
            allowed = '0.0.0.0/0, ::/0' if mode == 'full_tunnel' else '10.66.66.0/24, fd66:66:66::/64, 192.168.1.0/24'
            conf = '\n'.join([
                '# Provisioned by jiospidown (marufagul) — https://github.com/marufagul/jiospidown',
                '[Interface]', f'PrivateKey = {priv}', f'Address = {ip4}/32, {ip6}/128', 'DNS = 192.168.1.1', '',
                '[Peer]', f'PublicKey = {R.wg.get("public_key", "")}', f'PresharedKey = {psk}',
                f'Endpoint = {ep}:{R.wg.get("port", 51820)}', f'AllowedIPs = {allowed}', 'PersistentKeepalive = 25', ''
            ])
            return h.j(200, {'ok': True, 'peer': peer, 'conf': conf})
        pub = str(b.get('pub') or '')
        if not re.fullmatch(r'[A-Za-z0-9+/=]{40,56}', pub): return h.j(400, {'error': 'pub'})
        if not R.wg.get('managed'): return h.j(409, {'error': 'not_set_up'})
        peers = R.wg.get('peers', [])
        keep = [p for p in peers if p.get('pub') != pub]
        if len(keep) == len(peers): return h.j(400, {'error': 'not_found'})
        R.wg['peers'] = keep
        return h.j(200, {'ok': True, 'removed': pub})
    st = R.tool(kind)
    if name == 'check':
        if R.firmware == 'vendor': return h.j(200, R.check(kind))
        chk = getattr(R, 'checks', {}).get(kind)
        if chk and g('refresh') != '1' and time.time() - chk['checked_at'] < 600: return h.j(200, chk)
        jid = R.running(kind)
        if jid: return h.j(202, {'job': jid})
        return h.j(202, {'job': R.job(kind, 'check', {})['id']})
    if name == 'logs':
        if not st.get('installed'): return h.j(200, {'lines': []})
        if kind == 'tailscale': return h.j(200, {'lines': ['Mon Dec  7 10:02:11 2026 daemon.notice tailscaled[2211]: logtail started',
            'Mon Dec  7 10:02:12 2026 daemon.notice tailscaled[2211]: control: login for …@… nodekey:…', 'Mon Dec  7 10:02:40 2026 daemon.notice tailscaled[2211]: magicsock: home is now derp-12 (bom)',
            'Mon Dec  7 10:02:41 2026 daemon.notice tailscale[2240]: To authenticate, visit: https://login.tailscale.com/…']})
        if kind == 'wireguard': return h.j(200, {'lines': ['Mon Dec  7 10:08:01 2026 daemon.notice netifd: Interface wg_home is up (10.66.66.1/24)',
            'Mon Dec  7 10:08:02 2026 kern.info kernel: wireguard: wg_home: peer … handshake completed']})
        return h.j(200, {'lines': ['Mon Dec  7 10:05:01 2026 daemon.err cloudflared[3101]: INF Starting tunnel tunnelID=… token=eyJ…',
            'Mon Dec  7 10:05:02 2026 daemon.err cloudflared[3101]: INF Registered tunnel connection connIndex=0 location=bom01 protocol=http2',
            'Mon Dec  7 10:05:02 2026 daemon.err cloudflared[3101]: INF Registered tunnel connection connIndex=1 location=bom02 protocol=http2']})
    if method != 'POST': return h.j(405, {'error': 'POST'})
    if name == 'plan': return h.j(200, R.plan(kind, b.get('options') or {}, b.get('hostname')))
    if R.running(kind) and name != 'authkey': return h.j(409, {'error': 'busy'})
    if name == 'apply':
        if R.firmware == 'vendor': return h.j(409, {'error': 'vendor_firmware'})
        if st.get('installed') and not st.get('managed'): return h.j(409, {'error': 'outside'})
        if kind == 'cloudflare':
            t = b.get('token')
            if t is not None and not valid_token(t): return h.j(400, {'error': 'token'})
            if t is None and not st.get('token_set'): return h.j(400, {'error': 'token'})
            if not re.match(r'^[a-z0-9][a-z0-9.-]*\.[a-z][a-z0-9-]*$', b.get('hostname') or '') or (b.get('hostname') or '').endswith('trycloudflare.com'): return h.j(400, {'error': 'hostname'})
        return h.j(202, {'job': R.job(kind, 'apply', {'options': b.get('options'), 'hostname': b.get('hostname')})['id']})   # the token is dropped here, as on the router
    if name == 'authkey':   # spool.validate first (jobid, secret), as the router does
        if not re.fullmatch(r'[A-Za-z0-9-]{1,64}', str(b.get('job') or '')): return h.j(400, {'error': 'job'})
        if not re.fullmatch(r'[\w+/=-]{8,4096}', str(b.get('authkey') or '')): return h.j(400, {'error': 'secret'})
        j = R.jobs.get(b.get('job') or '')
        if not j or j['done']: return h.j(400, {'error': 'job'})
        if not re.match(r'^tskey-[\w-]+$', b.get('authkey') or ''): return h.j(400, {'error': 'authkey'})
        j['signed'] = True; j['approved'] = True; return h.j(200, {'ok': True})
    verb = {'verify': 'verify', 'connect': 'connect', 'disconnect': 'disconnect', 'disable': 'disconnect', 'remove': 'remove', 'run_anyway': 'run_anyway'}.get(name)
    if not verb: return h.j(400, {'error': 'op'})
    if verb == 'run_anyway' and kind != 'cloudflare': return h.j(400, {'error': 'verb'})
    if st.get('installed') and not st.get('managed') and not (verb == 'verify' and kind == 'cloudflare'): return h.j(409, {'error': 'outside'})
    if verb not in ('verify',) and not st.get('managed'): return h.j(409, {'error': 'not_set_up'})
    if verb == 'verify' and not st.get('managed'):   # someone else's tunnel: a read-only check
        j = R.job(kind, 'verify', {'hostname': b.get('hostname')}); j['outside'] = True
        return h.j(202, {'job': j['id']})
    return h.j(202, {'job': R.job(kind, verb, {'uninstall': bool(b.get('uninstall')), 'hostname': b.get('hostname')})['id']})
