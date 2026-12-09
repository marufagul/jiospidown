#!/usr/bin/env python3
"""Replay the API contract (tests/contract/*.json) against the dev mock (dev/mock.py with
mock_setup.py, mock_remote.py and mock_sync.py), so the mock answers what the router answers.
tests/unit/contract_test.lua replays the same examples against the real api.lua.

  python3 dev/contract_test.py              every example; exit status 1 on any mismatch
  python3 dev/contract_test.py setup claim  only examples whose file or name has one of these words
  python3 dev/contract_test.py --format     rewrite the example files in the house layout

Run by dev/test.sh. The reply patterns are in tests/contract/README.md; match() below and
tests/contract/match.lua implement the same rules."""
import json, os, sys, threading, http.client, glob
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
CONTRACT = os.path.join(HERE, '..', 'tests', 'contract')

TYPE = {'<string>': str, '<number>': (int, float), '<bool>': bool, '<object>': dict, '<array>': list}

def match(got, want, path='$'):
    """None, or 'path: what differs' (the rules of tests/contract/match.lua)."""
    if want == '<any>': return f'{path}: missing' if got is None else None
    if isinstance(want, str) and want in TYPE:
        t = TYPE[want]
        if isinstance(got, bool) and want == '<number>': return f'{path}: want {want}, got {got!r}'
        if got in ({}, []) and want in ('<object>', '<array>'): return None   # empty: Lua cannot tell the two apart
        return None if isinstance(got, t) else f'{path}: want {want}, got {got!r}'
    if isinstance(want, dict) and '<each>' in want:
        if got == {}: got = []
        if not isinstance(got, list): return f'{path}: want an array, got {got!r}'
        for i, v in enumerate(got):
            e = match(v, want['<each>'], f'{path}[{i + 1}]')
            if e: return e
        return None
    if isinstance(want, list):
        if got == {}: got = []
        if not isinstance(got, list): return f'{path}: want an array, got {got!r}'
        if len(got) != len(want): return f'{path}: want {len(want)} elements, got {len(got)}'
        for i, (g, w) in enumerate(zip(got, want)):
            e = match(g, w, f'{path}[{i + 1}]')
            if e: return e
        return None
    if isinstance(want, dict):
        if got == []: got = {}
        if not isinstance(got, dict): return f'{path}: want an object, got {got!r}'
        got = {k: v for k, v in got.items() if v is not None}   # luci.jsonc drops null
        for k in sorted(k for k in want if k != '...'):
            e = match(got.get(k), want[k], f'{path}.{k}')
            if e: return e
        if want.get('...') is not True:
            extra = sorted(k for k in got if k not in want)
            if extra: return f'{path}: unexpected {", ".join(extra)}'
        return None
    if got != want or type(got) is bool and type(want) is not bool: return f'{path}: want {want!r}, got {got!r}'
    return None

def examples(words=()):
    for f in sorted(glob.glob(os.path.join(CONTRACT, '*.json'))):
        name = os.path.basename(f)[:-5]
        for ex in json.load(open(f))['examples']:
            if (ex.get('adapters') or {}).get('mock') is False: continue
            if words and not any(w in name or w in ex['name'] for w in words): continue
            yield name, ex

def fmt(f):
    """The house layout: one line per example field, so a diff shows what changed."""
    d = json.load(open(f))
    one = lambda v: json.dumps(v, ensure_ascii=False)
    out = ['{', f'  "about": {one(d["about"])},', '  "examples": [']
    for i, ex in enumerate(d['examples']):
        keys = [k for k in ('name', 'given', 'adapters', 'request', 'reply') if k in ex] + [k for k in ex if k not in ('name', 'given', 'adapters', 'request', 'reply')]
        lines = [f'"{k}": {one(ex[k])}' for k in keys]
        out.append('    { ' + ',\n      '.join(lines) + ' }' + (',' if i < len(d['examples']) - 1 else ''))
    out += ['  ]', '}']
    open(f, 'w').write('\n'.join(out) + '\n')

def main(argv):
    if argv[:1] == ['--format']:
        for f in sorted(glob.glob(os.path.join(CONTRACT, '*.json'))): fmt(f)
        return 0
    import mock, mock_setup
    from http.server import ThreadingHTTPServer
    srv = ThreadingHTTPServer(('127.0.0.1', 0), mock.H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    port = srv.server_address[1]
    subst = lambda s: s.replace('<key>', mock.KEY).replace('<code>', mock_setup.PRETTY_CODE)

    def call(req, cookie=None):
        c = http.client.HTTPConnection('127.0.0.1', port, timeout=30)
        method = req.get('method', 'GET')
        url = req.get('path', '/api/x') + ('?' + req['query'] if req.get('query') else '')
        headers = dict(req.get('headers', {'Content-Type': 'application/json'} if method == 'POST' else {}))
        if cookie: headers['Cookie'] = cookie
        body = req.get('body')
        data = None if body is None else subst(body if isinstance(body, str) else json.dumps(body)).encode()
        if method == 'POST': headers['Content-Length'] = str(len(data or b''))
        c.request(method, url, body=data, headers=headers)
        r = c.getresponse()
        out = (r.status, r.read(), r.headers.get_all('Set-Cookie') or [])
        c.close()
        return out

    fails = n = 0
    for name, ex in examples(argv):
        n += 1
        given = ex.get('given') or {}
        mock.configure(['--device', 'generic'] + (['--setup', 'jio'] if given.get('setup') == 'new' else [])
                       + (['--empty'] if given.get('empty') else []) + (['--queue'] if given.get('queue') else []))
        auth = ex['request'].get('auth')
        cookie = None
        if auth == 'key': cookie = f'jiospidown_key={mock.KEY}'
        elif auth == 'setup':
            st, _, cks = call({'method': 'POST', 'path': '/api/setup/claim', 'body': {'token': '<code>'}})
            cookie = (cks[0] if cks else '').split(';')[0]
        status, raw, cookies = call(ex['request'], cookie)
        why = None
        if status != ex['reply']['status']: why = f'status: want {ex["reply"]["status"]}, got {status} {raw[:200]!r}'
        elif 'body' in ex['reply']:
            try: got = json.loads(raw)
            except ValueError: got = None; why = f'not JSON: {raw[:200]!r}'
            why = why or match(got, ex['reply']['body'])
        want_ck = ex['reply'].get('cookies', [])
        if not why and len(cookies) != len(want_ck): why = f'Set-Cookie: want {len(want_ck)}, got {cookies}'
        for w, g in zip(want_ck, cookies):
            pre, _, post = w.partition('<value>')
            if not why and not (g.startswith(pre) and g.endswith(post) and ';' not in g[len(pre):len(g) - len(post)]): why = f'Set-Cookie: want {w}, got {g}'
        if why:
            fails += 1
            print(f'  FAIL  {name}: {ex["name"]}\n        {why}')
    srv.shutdown()
    print(f'contract (mock): {n - fails} passed, {fails} failed')
    return 1 if fails else 0

if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
