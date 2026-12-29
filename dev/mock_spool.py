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
def vext(v):
    return (v, None) if isinstance(v, str) and re.fullmatch(r'\d{3,5}', v) else (None, 'ext')
def vlabel(v):
    if not isinstance(v, str): return None, 'label'
    c = re.sub(r'[\x00-\x1f\x7f<>"\']', '', v).strip()
    return (c, None) if 1 <= len(c) <= 32 else (None, 'label')
def vport(v):
    try: n = int(v)
    except (TypeError, ValueError): return None, 'sip_port'
    return (n, None) if 1024 <= n <= 65535 else (None, 'sip_port')
def vtrans(v):
    return (v, None) if v in ('udp', 'tcp', 'tls') else (None, 'transport')
def vhost(v):
    return (v, None) if isinstance(v, str) and len(v) <= 128 and re.fullmatch(r'[\w.\-:]*', v) else (None, 'gateway_host')
def vtmode(v):
    return (v, None) if v in ('none', 'hgw', 'sip') else (None, 'mode')
def vtstr(v):
    if not isinstance(v, str) or len(v) > 128 or re.search(r'[\x00-\x1f\x7f<>"\']', v): return None, 'trunk'
    return v.strip(), None
def vtpass(v):
    if not isinstance(v, str) or len(v) > 128 or re.search(r'[\x00-\x1f\x7f]', v): return None, 'password'
    return v, None
def vaction(v):
    return (v, None) if v in ('start', 'stop', 'restart', 'reload') else (None, 'action')
def vbool(v):
    return (v, None) if isinstance(v, bool) else (None, 'bool')
def vai_prov(v):
    return (v, None) if v in ('none', 'openai', 'elevenlabs', 'gemini') else (None, 'provider')
def vai_mode(v):
    return (v, None) if v in ('assistant', 'screen') else (None, 'mode')
def vai_sec(v):
    try: n = int(v)
    except (TypeError, ValueError): return None, 'answer_after_s'
    return (n, None) if 0 <= n <= 30 else (None, 'answer_after_s')
def vprompt(v):
    if not isinstance(v, str) or len(v) > 512 or re.search(r'[\x00-\x1f\x7f]', v): return None, 'system_prompt'
    return v.strip(), None
def vrec_target(v):
    return (v, None) if v in ('usb', 'custom', 'off') else (None, 'target')
def vrec_dir(v):
    if not isinstance(v, str): return None, 'custom_dir'
    if v == '' or (len(v) <= 128 and re.fullmatch(r'/[\w./\-]+', v) and '..' not in v): return v, None
    return None, 'custom_dir'
def vrec_mb(v):
    try: n = int(v)
    except (TypeError, ValueError): return None, 'max_mb'
    return (n, None) if 10 <= n <= 50000 else (None, 'max_mb')
def vurl(v):
    if not isinstance(v, str): return None, 'url'
    if v == '' or (len(v) <= 256 and re.match(r'^https?://[\w.\-_\[\]:]+', v) and not re.search(r'[\s\x00-\x1f\x7f<>"]', v)): return v, None
    return None, 'url'
def vrec_file(v):
    return (v, None) if isinstance(v, str) and re.fullmatch(r'call_[A-Za-z0-9_-]+\.wav', v) else (None, 'file')
def vpn_id(v):
    v = v.strip() if isinstance(v, str) else ''
    return (v, None) if 2 <= len(v) <= 15 and re.fullmatch(r'[A-Za-z0-9_-]+', v) else (None, 'id')
def vpn_label(v):
    if not isinstance(v, str): return None, 'label'
    c = re.sub(r'[\x00-\x1f\x7f<>"]', '', v).strip()[:32]
    return (c, None) if c else (None, 'label')
def vpn_conf(v):
    return (v, None) if isinstance(v, str) and 20 <= len(v) <= 8192 else (None, 'conf')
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
    'voice_ext_add': {'ext': vext, 'label?': vlabel},
    'voice_ext_del': {'ext': vext},
    'voice_ext_reveal': {'ext': vext},
    'voice_prefs': {'sip_port?': vport, 'transport?': vtrans, 'gateway_host?': vhost},
    'voice_trunk': {
        'mode': vtmode, 'host?': vhost, 'port?': vport, 'transport?': vtrans,
        'user?': vtstr, 'password?': vtpass, 'domain?': vhost, 'realm?': vtstr,
        'outbound_proxy?': vhost, 'user_agent?': vtstr,
    },
    'voice_core_ctl': {'action': vaction},
    'voice_ai': {
        'enabled': vbool, 'provider': vai_prov, 'api_key?': vtpass, 'model?': vtstr,
        'agent_id?': vtstr, 'voice?': vtstr, 'system_prompt?': vprompt,
        'answer_after_s?': vai_sec, 'mode?': vai_mode,
    },
    'voice_record': {'enabled': vbool, 'target?': vrec_target, 'custom_dir?': vrec_dir, 'max_mb?': vrec_mb},
    'voice_webhook': {'enabled': vbool, 'url?': vurl, 'secret?': vtpass},
    'voice_rec_del': {'file': vrec_file},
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
    'sqm_apply': {'ifname': name, 'down_mbps': lambda v: float(v) if 0.1 <= float(v) <= 10000 else None, 'up_mbps': lambda v: float(v) if 0.1 <= float(v) <= 10000 else None, 'preset': name, 'voice_priority?': vbool, 'autorate_note?': vpn_label},
    'sqm_disable': {},
    'sqm_undo': {},
    'sqm_probe': {'host?': name},
    'mcp_enable': {'groups?': vpn_str_list},
    'mcp_rotate': {'groups?': vpn_str_list},
    'mcp_disable': {},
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
