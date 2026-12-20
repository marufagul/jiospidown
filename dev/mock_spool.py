"""The dashboard writes' argument check and the command spool's 202 answer for dev/mock.py: the
same refusals as router/lib/jiospidown/spool.lua (validate) and api.lua's act(), held to them by the
contract examples (tests/contract/api.json, dev/contract_test.py).

  validate(action, args) -> (clean, None) | (None, why)
  submit(answer) -> id      --queue: the write is answered 202 { queued: id }; op=result&id= gives
  result(id) -> (status, body) | None     the answer, as the collector would have written it"""
import re, time, itertools

CTL = re.compile(r'[\x00-\x1f\x7f]')

def mac(v):
    v = v.lower() if isinstance(v, str) else None
    return (v, None) if v and re.fullmatch(r'[0-9a-f]{2}(:[0-9a-f]{2}){5}', v) else (None, 'mac')
def ip4(v):
    m = re.fullmatch(r'(\d+)\.(\d+)\.(\d+)\.(\d+)', v) if isinstance(v, str) else None
    if not m or any(int(o) > 255 or (len(o) > 1 and o[0] == '0') for o in m.groups()): return None, 'ip'
    return v, None
def name(v):
    if v is None: v = ''
    if isinstance(v, bool) or not isinstance(v, (str, int, float)): return None, 'name'
    return re.sub(r'[\x00-\x1f\x7f<>"]', '', str(v))[:40], None
def room(v):
    n = re.sub(r'[\x00-\x1f\x7f<>"]', '', str(v if v is not None else '')).strip()[:32]
    return (n, None) if n else (None, 'room')
def domain(v):
    d = v.lower().strip() if isinstance(v, str) else ''
    return (d, None) if len(d) <= 253 and re.fullmatch(r'[a-z0-9][a-z0-9.\-_]*', d) else (None, 'domain')
def boolean(v): return (v, None) if isinstance(v, bool) else (None, 'bool')
def band(v):
    v = '' if v is None else str(v)
    return (v, None) if v in ('2.4', '5', '6') else (None, 'band')
def num(v):
    try: v = float(v)
    except (TypeError, ValueError): return None, 'number'
    return (v, None) if -1e9 < v < 1e9 else (None, 'number')
FEATURES = {'per_device_domains': bool}
def features(v):
    if not isinstance(v, dict): return None, 'features'
    for k, x in v.items():
        if k not in FEATURES: return None, 'unknown feature ' + re.sub(r'[^\w]', '', str(k))[:40]
        if not isinstance(x, FEATURES[k]): return None, f'{k} must be a boolean'
    return (dict(v), None) if v else (None, 'no feature given')
def sinkid(v): return (v, None) if isinstance(v, str) and re.fullmatch(r'[A-Za-z0-9_]{1,24}', v) else (None, 'id')
LEVELS = {'totals': 'totals', 'devices': 'devices', 'full': 'full', 'aggregate': 'totals', 'total': 'totals', 'device': 'devices'}   # sync/levels.lua
def sink(v):
    if not isinstance(v, dict): return None, 'sink'
    o = {}
    if v.get('id') is not None:
        if not sinkid(v['id'])[0]: return None, 'id'
        o['id'] = v['id']
    if v.get('type') is not None:
        if v['type'] not in ('libsql', 'webhook', 'metrics'): return None, 'type'
        o['type'] = v['type']
    for k, mx in (('label', 40), ('url', 300), ('header', 300)):
        x = v.get(k)
        if x is not None:
            if not isinstance(x, str) or len(x) > mx or CTL.search(x) or '\\' in x: return None, k
            o[k] = x
    if o.get('url') and (re.search(r'[\s\'"`$]', o['url']) or not re.match(r'^[A-Za-z][\w+]*://[\w.\-]+', o['url'])): return None, 'url'
    if v.get('level') is not None:
        if not isinstance(v['level'], str) or v['level'].lower() not in LEVELS: return None, 'level'
        o['level'] = LEVELS[v['level'].lower()]
    if v.get('interval') is not None:
        try: n = float(v['interval'])
        except (TypeError, ValueError): return None, 'interval'
        if not 0 <= n <= 1e7: return None, 'interval'
        o['interval'] = int(n)
    if v.get('enabled') is not None:
        if v['enabled'] in (True, False): o['enabled'] = v['enabled']
        elif v['enabled'] in ('1', '0'): o['enabled'] = v['enabled'] == '1'
        else: return None, 'enabled'
    return o, None
def token(v): return (v, None) if isinstance(v, str) and 1 <= len(v) <= 4096 and not re.search(r'[\x00-\x1f\x7f\s]', v) else (None, 'token')
def date(v): return (v, None) if isinstance(v, str) and re.fullmatch(r'\d{4}-\d\d-\d\d', v) else (None, 'date')
def consents(v):
    if not isinstance(v, list) or len(v) > 16 or any(not isinstance(c, str) or len(c) > 40 or not re.fullmatch(r'[\w:\-]+', c) for c in v): return None, 'consents'
    return list(v), None

def dot_preset(v):
    v = v.lower() if isinstance(v, str) else ''
    return (v, None) if v in ('cloudflare', 'quad9', 'adguard') else (None, 'dot_preset')
def vbool(v): return (v, None) if isinstance(v, bool) else (None, 'bool')
def vpn_id(v):
    v = v.strip() if isinstance(v, str) else ''
    return (v, None) if 2 <= len(v) <= 15 and re.fullmatch(r'[A-Za-z0-9_-]+', v) else (None, 'id')
def vpn_label(v):
    if not isinstance(v, str): return None, 'label'
    c = re.sub(r'[\x00-\x1f\x7f<>"]', '', v).strip()[:32]
    return (c, None) if c else (None, 'label')
def vpn_conf(v): return (v, None) if isinstance(v, str) and 20 <= len(v) <= 8192 else (None, 'conf')
def vpn_macs(v):
    if not isinstance(v, list) or len(v) > 64: return None, 'devices'
    out = []
    for x in v:
        c, why = mac(x)
        if c is None: return None, why
        out.append(c)
    return out, None
def vpn_str_list(v):
    if not isinstance(v, list) or len(v) > 64: return None, 'list'
    out = [re.sub(r'[\x00-\x1f\x7f<>"\']', '', x).strip()[:64] for x in v if isinstance(x, str)]
    return [x for x in out if x], None

# spool.lua ACTIONS, the dashboard's part ("?": optional)
ACTIONS = {
    'block': {'mac': mac}, 'unblock': {'mac': mac}, 'kick': {'mac': mac}, 'wake': {'mac': mac}, 'rename': {'mac': mac, 'name?': name}, 'capture': {'mac': mac, 'ip': ip4},
    'adblock': {'on': boolean}, 'adblock_update': {}, 'adblock_allow': {'domain': domain, 'allow?': boolean},
    'wifi_save': {'room': room, 'band?': band, 'sig?': num, 'link?': num, 'rt?': num, 'dev?': mac, 'only?': boolean},
    'wifi_del': {'room': room}, 'features': {'set': features},
    'sync_apply': {'sink': sink, 'token?': token, 'consents?': consents}, 'sync_remove': {'id': sinkid, 'forget_queue?': boolean},
    'sync_test': {'sink': sink, 'token?': token}, 'sync_history': {'from?': date},
    'chan_set': {'band': band, 'ch?': num, 'width?': num, 'restore?': boolean},
    'dot_preset': {'preset': dot_preset},
    'zapret_set': {'enabled': boolean, 'strategy?': num},
    'zapret_find': {'hosts?': name},
    'speedtest_start': {'server_host?': name},
    'parental_save': {'mac': mac, 'name?': name, 'start': name, 'stop': name, 'enabled': boolean},
    'parental_del': {'mac': mac},
    'portspeed_set': {'ifname': name, 'speed': num, 'force?': boolean},
    'mtu_probe': {'ifname?': name},
    'leds_set': {'mode': name},
    'share_ctl': {'service': name, 'enabled': boolean},
    'dlna_rescan': {},
    'wan_dad_set': {'ifname': name, 'disable_dad': boolean},
    'vpn_toggle': {'id': vpn_id, 'enabled': vbool, 'keep_blocked?': vbool, 'allow_direct?': vbool},
    'vpn_policy': {'id': vpn_id, 'kill_switch?': vbool, 'ipv6_leak_shield?': vbool, 'dns_via_vpn?': vbool, 'dns_ip?': ip4, 'dns_ip2?': ip4, 'block_dot?': vbool, 'devices?': vpn_macs},
    'vpn_import_wg': {'id': vpn_id, 'label?': vpn_label, 'conf': vpn_conf},
    'vpn_import_awg': {'id': vpn_id, 'label?': vpn_label, 'conf': vpn_conf},
    'vpn_import_ovpn': {'id': vpn_id, 'label?': vpn_label, 'conf': vpn_conf},
    'vpn_del': {'id': vpn_id},
    'vpn_split_set': {'tunnel_id?': vpn_id, 'enabled_groups?': vpn_str_list, 'custom_bypass?': vpn_str_list, 'custom_vpn?': vpn_str_list},
    'vpn_probe': {'id': vpn_id},
    'vpn_leak_test': {'id': vpn_id},
    'update_check': {},
    'update_install': {},
    'mesh_add': {'id': vpn_id, 'name': vpn_label, 'ip4': ip4, 'mac?': mac, 'mode': name, 'parent?': vpn_id},
    'mesh_del': {'id': vpn_id},
    'mesh_probe': {'ip4': ip4},
    'shield_set': {'v6_frag_guard?': vbool, 'wan_ping_v4?': vbool, 'wan_ping_v6?': vbool, 'dnsguard?': vbool, 'pppoe_padt?': vbool},
    'sweep_v6_routes': {},
    'pppoe_padt': {},
    'keeplist_sync': {},
    'reset_epoch_bump': {},
    'ddns_save': {'id': vpn_id, 'provider': name, 'hostname': domain, 'zone?': name, 'token?': token, 'ipv4?': vbool, 'ipv6?': vbool, 'enabled?': vbool},
    'ddns_del': {'id': vpn_id},
    'ddns_sync': {'id': vpn_id},
    'uplink_label': {'ifname': name, 'label': vpn_label},
    'ont_scan_set': {'enabled': vbool},
    'ont_probe': {},
    'usb_pin_mac': {'ifname': name, 'mac': mac, 'ipv6_relay?': vbool},
}

def validate(action, args):
    spec = ACTIONS.get(action)
    if spec is None: return None, 'action'
    if not isinstance(args, dict): return None, 'args'
    out = {}
    for k, fn in spec.items():
        opt = k.endswith('?'); k = k.rstrip('?')
        if args.get(k) is None and opt: continue
        c, why = fn(args.get(k))
        if c is None: return None, why or k
        out[k] = c
    return out, None

RESULTS = {}
_seq = itertools.count(1)
def submit(answer):
    """Queue a write: answer is the (status, body) the collector will have written."""
    i = f'{int(time.time())}-{next(_seq)}-mock'
    RESULTS[i] = answer
    return i
def result(i): return RESULTS.get(i)
