"""op=channels for dev/mock.py: the Channels page's document (lib/jiospidown/wifienv.lua, <run>/channels.json).

Channels, widths, signals and busy shares follow a real AOT5222ZY scan (2026-12-08); names and BSSIDs
are made up. Two BSSIDs one apart on the same channel at the same signal are one router with two names.
  channels(opt) -> dict      opt: the mock's OPT (empty: no neighbours heard; radar: hits this week,
                             0 = the 5 GHz radio is back at its set 160 MHz; radar_min: minutes since
                             the last hit; read-only-channels: no can_change; unread-busy: no busy
                             reading for the 5 GHz block in use or any 2.4 GHz channel, as the
                             AOT5222ZY's driver reads after a reboot)
  change(args, opt) -> (status, body)   op=chan_set, with wifienv.plan's refusals: the radio is gone
                             for the change's eta_s, then comes back on the new channel and width
"""
import time

TWINS = {1: 1, 2: 1, 3: 2, 4: 2, 5: 3, 6: 3, 7: 4, 8: 4, 10: 5, 11: 5, 12: 6, 13: 6}   # BSSID index -> router


def _n(i, ssid, ch, bw, sig, gen, below=False):
    # a router's second name (a hidden twin) has the BSSID one above its first: same middle bytes
    g = TWINS.get(i, 100 + i)
    d = {'bssid': '02:5e:%02x:%02x:10:%02x' % (g // 256, g % 256, i), 'ch': ch, 'width_mhz': bw, 'signal_dbm': sig, 'gen': gen}
    if ssid: d['ssid'] = ssid
    if below: d['below'] = True
    return d


NETS5 = [_n(1, 'Fiber_2.5_5G', 36, 80, -73, 6), _n(2, '', 36, 80, -73, 6), _n(3, 'Sharma_home_5G', 149, 80, -74, 4), _n(4, '', 149, 80, -74, 4),
         _n(5, 'Flat302_5G', 36, 160, -77, 6), _n(6, '', 36, 160, -77, 6), _n(7, 'Yash_5G', 161, 80, -77, 5, True), _n(8, '', 161, 80, -77, 5, True),
         _n(9, '', 36, 160, -78, 6), _n(10, 'GK_5G', 40, 80, -79, 6, True), _n(11, '', 40, 80, -79, 6, True), _n(12, 'Kapoor_5G', 40, 80, -81, 6, True),
         _n(13, '', 40, 80, -81, 6, True), _n(14, 'ACT_5G', 36, 80, -84, 6), _n(15, 'Excitel_5G', 36, 80, -85, 6), _n(16, 'Mehta_5G', 48, 80, -85, 6, True)]
NETS24 = [_n(21, 'Fiber_2.5', 11, 20, -43, 6), _n(22, 'Sharma_home', 1, 20, -59, 4), _n(23, 'Flat302', 6, 20, -61, 6), _n(24, 'AaravS', 4, 20, -62, 4),
          _n(25, 'Deco_9F', 9, 40, -63, 4, True), _n(26, 'Mehta-WiFi', 11, 20, -63, 6), _n(27, '', 9, 40, -66, 4, True), _n(28, 'Neha_0808', 1, 20, -68, 4),
          _n(29, 'GK_1GB', 1, 20, -68, 6), _n(30, 'JioFiber-5a', 5, 20, -68, 4), _n(31, 'Excitel_2G', 11, 20, -69, 4), _n(32, 'TP-Link_4C2', 6, 20, -70, 4),
          _n(33, '', 9, 40, -70, 4, True), _n(34, 'Redmi Note', 10, 20, -70, 4), _n(35, 'Kapoor', 1, 20, -72, 4), _n(36, 'ACT_Fiber', 6, 20, -72, 4)]
BUSY5 = {36: 6, 40: 4, 44: 7, 48: 7, 52: 7, 56: 1, 60: 1, 64: 1, 149: 3, 153: 2, 157: 3, 161: 3}
BUSY24 = {1: 30, 2: 18, 3: 11, 4: 11, 5: 23, 6: 27, 7: 24, 8: 12, 9: 16, 10: 15, 11: 29}


ALLOWED5 = [{'ch': c} | ({'dfs': True} if 52 <= c <= 144 else {}) for c in (36, 40, 44, 48, 52, 56, 60, 64, 149, 153, 157, 161)]
G5 = [[36, 40, 44, 48, 52, 56, 60, 64], [149, 153, 157, 161, 165, 169, 173, 177]]
# what chan_set changed: band -> {ch, width (running), set (width set)}; the last change
SET = {}
LAST = {}


def _week(opt, now):
    radar, first = int(opt.get('radar', 1)), int(opt.get('radar_min', 60)) * 60
    return sorted(({'at': now - 86400 * d - first, 'radio': 'wlan0'} for d in range(radar)), key=lambda e: e['at'])


def channels(opt):
    now = int(time.time())
    radar = int(opt.get('radar', 1))
    empty = bool(opt.get('empty'))
    r5 = {'id': 'wlan0', 'band': '5', 'ssid': 'home-5G', 'channel': 36, 'width_mhz': 80 if radar else 160, 'width_set_mhz': 160,
          'channel_set': 36, 'allowed': ALLOWED5, 'busy': {str(k): v for k, v in BUSY5.items()}, 'busy_src': 'chan_info',
          'nets': [] if empty else NETS5, 'scanned_at': now - 240}
    r24 = {'id': 'wlan1', 'band': '2.4', 'ssid': 'home-2G', 'channel': 11, 'width_mhz': 20, 'width_set_mhz': 40,
           'channel_set': 11, 'allowed': [{'ch': c} for c in range(1, 12)], 'busy': {str(k): v for k, v in BUSY24.items()},
           'busy_src': 'chan_info', 'nets': [] if empty else NETS24, 'scanned_at': now - 250}
    if opt.get('unread-busy'):
        r5['busy'] = {k: v for k, v in r5['busy'].items() if int(k) >= 149}
        r24['busy'] = {}
        del r24['busy_src']
    radios = []
    for r in (r5, r24):
        s = SET.get(r['band'])
        if s:
            r.update({'channel': s['ch'], 'channel_set': s['ch'], 'width_mhz': s['width'], 'width_set_mhz': s['set']})
        if LAST and LAST['band'] == r['band'] and now - LAST['at'] < LAST['eta_s']:
            continue   # the radio is restarting: the driver has nothing to say about it
        radios.append(r)
    doc = {'v': 1, 't': now, 'radios': radios, 'radar_week': _week(opt, now)}
    if not opt.get('read-only-channels'): doc['can_change'] = True
    if LAST and now - LAST['at'] < 300:
        doc['change'] = {k: v for k, v in LAST.items() if v is not None}
    return doc


def change(a, opt):
    """op=chan_set: wifienv.plan's checks, then the change lands after eta_s."""
    if opt.get('read-only-channels'): return 400, {'error': 'unsupported'}
    now = int(time.time())
    if LAST and now - LAST['at'] < 90: return 400, {'error': 'busy'}
    doc = channels({**opt, 'read-only-channels': True})
    R = next((r for r in doc['radios'] if r['band'] == a['band']), None)
    if not R: return 400, {'error': 'band'}
    if a.get('restore'): ch, w = R['channel_set'], R['width_set_mhz']
    else:
        ch = int(a['ch']) if a.get('ch') is not None else None
        w = int(a['width']) if a.get('width') is not None else (R['width_set_mhz'] if R['band'] == '5' else None)
    if ch is None: return 400, {'error': 'channel'}
    if w is not None and w not in ((20, 40, 80, 160) if R['band'] == '5' else (20, 40)): return 400, {'error': 'width'}
    cs = [ch]
    if R['band'] == '5' and w and w > 20:
        g = next((g for g in G5 if ch in g), None)
        if not g: return 400, {'error': 'channel'}
        n = w // 20; i = g.index(ch) // n * n; cs = g[i:i + n]
    al = {x['ch']: x for x in R['allowed']}
    if any(c not in al for c in cs): return 400, {'error': 'channel'}
    dfs = any(al[c].get('dfs') for c in cs)
    if dfs and any(e['radio'] == R['id'] and now - e['at'] < 1800 for e in doc['radar_week']): return 400, {'error': 'radar'}
    eta = 90 if dfs else 30
    LAST.clear(); LAST.update({'at': now, 'radio': R['id'], 'band': R['band'], 'ch': ch, 'width': w, 'restore': True if a.get('restore') else None, 'eta_s': eta})
    run = w or R['width_mhz']
    SET[R['band']] = {'ch': ch, 'width': run if R['band'] == '5' else R['width_mhz'], 'set': w or R['width_set_mhz']}
    return 200, {'ok': True, 'ch': ch, 'width': w, 'eta_s': eta} | ({'restore': True} if a.get('restore') else {})
