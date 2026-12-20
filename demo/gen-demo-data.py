"""Generate static JSON payload for the GitHub Pages live demo from dev/mock.py."""
import json
import os
import random
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
DEV = os.path.join(ROOT, 'dev')
sys.path.insert(0, DEV)

import mock  # noqa: E402
import mock_channels  # noqa: E402
import mock_sync  # noqa: E402


def build():
    mock.configure(['--device', 'jio', '--sites', '--sync'])
    # Enable the built-in ad blocker so the demo Home / Settings cards showcase live stats.
    mock.AB['on'] = True
    mock.AB['since'] = time.time() - 600

    state_doc = mock.state()
    state_doc['you'] = {'ip': '192.168.1.15', 'mac': '7e:29:99:fd:af:e5'}

    ins_doc = mock.ins()
    ins_doc['pq'] = {'todo': 0, 'done': 30, 't': int(time.time()), 't0': int(time.time() - 90)}

    lt_ins = mock.ins(200, 30)
    lt_days = lt_ins.get('days', {})

    days = {}
    for d in state_doc.get('days', []):
        r = random.Random(d)
        dev = {}
        for x in mock.FX['devices']:
            doms = mock.DOMS.get(x['ip4'], [])
            app = {}
            for k, v in doms:
                ap = mock.appof(k)
                if ap:
                    app[ap] = app.get(ap, 0) + v * r.randint(5, 40)
            dev[x['mac']] = {
                'b': int(r.random() * 9e9),
                'q': r.randint(50, 9000),
                'dom': {k: v * r.randint(5, 40) for k, v in doms},
                'app': app,
            }
        days[d] = {'day': d, 'dev': dev, 'rx': int(r.random() * 6e10), 'tx': int(r.random() * 5e9), 'dns': r.randint(9000, 40000)}

    sync_status = mock_sync.route('sync', {}, mock.FEATURES, len(mock.FX['devices']))[1]
    hello = mock_sync.route('history_hello', {}, mock.FEATURES, len(mock.FX['devices']))[1]
    channels_doc = mock_channels.channels(mock.OPT)
    wifi_doc = mock.wifi('wifi', {})
    doctor_doc = {'v': 1, 'checks': mock.SETUP[0].checks(), 'router': mock.SETUP[0].sc['router']}
    remote_doc = {'managed': False, 'tailscale': {'installed': False, 'running': False}, 'cloudflare': {'installed': False, 'running': False}}
    now = int(time.time())
    remote_status_doc = {
        'firmware': 'openwrt',
        'pkg_manager': 'apk',
        'port': 9080,
        'auth_mode': 'router',
        'checks': {},
        'tailscale': {'installed': False, 'managed': False, 'running': False, 'state': 'absent'},
        'cloudflare': {'installed': False, 'managed': False, 'running': False, 'state': 'absent'},
        'wireguard': {
            'installed': True, 'pkg_installed': True, 'managed': True, 'running': True, 'enabled': True,
            'iface': 'wg_home', 'port': 51820, 'endpoint': '203.0.113.10',
            'subnet4': '10.66.66.1/24', 'subnet6': 'fd66:66:66::1/64',
            'public_key': 'mDemoServerPubKey0000000000000000000000001=', 'fw_zone': True,
            'peers': [{'name': 'Phone', 'pub': 'mDemoPeerPubKey000000000000000000000000001=', 'ip4': '10.66.66.2', 'mode': 'lan_dns', 'latest_handshake': now - 42, 'rx_bytes': 1240000, 'tx_bytes': 4820000}],
            'state': 'running',
        },
    }
    voice_doc = mock.voice_status()
    rt_doc = mock.mock_rt()
    voice_doc['hosts']['vpn'] = '10.66.66.1'
    voice_doc['secrets'] = {'1001': 'JioDemoSip1001Key'}
    if voice_doc.get('calls'):
        for c in voice_doc['calls']:
            if 'remote' not in c and 'peer' in c:
                c['remote'] = c['peer']

    return {
        'generated_at': now,
        'state': state_doc,
        'ins': ins_doc,
        'wifi': wifi_doc,
        'channels': channels_doc,
        'doctor': doctor_doc,
        'remote': remote_doc,
        'remote_status': remote_status_doc,
        'voice': voice_doc,
        'vpn': mock.vpn_status(),
        'mesh': mock.mesh_status(),
        'update': mock.UPDATE_MOCK,
        'tools': mock.RTOOLS,
        'shield': mock.SHIELD_MOCK,
        'ddns': mock.DDNS_MOCK,
        'uplinks': mock.UPLINKS_MOCK,
        'rt': rt_doc,
        'sync': sync_status,
        'history_hello': hello,
        'days': days,
        'lt': {
            'hello': {'n': len(lt_days), 'first': min(lt_days) if lt_days else '', 'last': max(lt_days) if lt_days else ''},
            'days': lt_days,
        },
    }


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, 'site', 'demo-data.json')
    os.makedirs(os.path.dirname(out), exist_ok=True)
    data = build()
    with open(out, 'w', encoding='utf-8') as f:
        json.dump(data, f, separators=(',', ':'))
    print(f'wrote {out} ({os.path.getsize(out)} bytes)')


if __name__ == '__main__':
    main()
