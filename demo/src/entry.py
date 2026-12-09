"""The public demo: dev/mock.py answering /api/* and /lt/* in a Python Worker.

Each request is handed to mock.H.route() through a stand-in handler that reads the request from
memory and writes the raw HTTP answer to a buffer, which is turned back into a Response. Every
visitor counts as signed in, so the dashboard opens straight away. The mock's state (blocked
devices, renamed devices, settings) lives in the isolate and starts over when it is recycled."""
import io, os, time
from urllib.parse import urlparse
from workers import WorkerEntrypoint, Response

os.environ['TZ'] = 'Asia/Kolkata'   # the fixture is a home in India: its days and evenings line up
try: time.tzset()
except Exception: pass
time.sleep = lambda s: None          # the mock waits to look like a router; a Worker has no reason to

import importlib, sys
import mock

def boot():
    """A Worker's clock reads 0 while modules load, so the mock's start time (T0) and the events
    built from it would sit in 1970: load the mock again inside the first request."""
    for name in [n for n in sys.modules if n.startswith('mock_')] + ['mock']: importlib.reload(sys.modules[name])
    mock.configure([])
    _ins, cache = mock.ins, {}
    def ins(nd=None, skip=0):
        """The insights rollup is the costly answer (33 days of hourly samples); it changes by the minute."""
        if nd or skip: return _ins(nd, skip)
        k = int(time.time() // 60)
        if cache.get('k') != k: cache.update(k=k, v=_ins())
        return cache['v']
    mock.ins = ins
    BOOTED.append(1)
BOOTED = []


class Headers(dict):
    def get(self, k, d=None): return super().get(k.lower(), d)


class Handler(mock.H):   # mock.H's methods read the module's globals, which boot() refreshes
    def __init__(self, method, path, headers, body):
        self.command, self.path, self.headers = method, path, headers
        self.rfile, self.wfile = io.BytesIO(body), io.BytesIO()
        self.request_version, self.requestline = 'HTTP/1.1', f'{method} {path} HTTP/1.1'
        self.client_address, self.close_connection = ('0.0.0.0', 0), True
    def auth(self): return True


def answer(raw):
    head, _, body = raw.partition(b'\r\n\r\n')
    lines = head.decode('latin-1').split('\r\n')
    status = int(lines[0].split(' ')[1])
    hdrs = {}
    for ln in lines[1:]:
        k, _, v = ln.partition(':')
        if k.lower() not in ('server', 'date', 'content-length'): hdrs[k] = v.strip()
    return Response(body, status=status, headers=hdrs)


class Default(WorkerEntrypoint):
    async def fetch(self, request):
        if not BOOTED: boot()
        u = urlparse(request.url)
        body = (await request.text()).encode() if request.method == 'POST' else b''
        h = Headers({k: request.headers.get(k) for k in ('cookie', 'content-type', 'x-jiospidown') if request.headers.get(k) is not None})
        h['content-length'] = str(len(body))
        hd = Handler(request.method, u.path + ('?' + u.query if u.query else ''), h, body)
        try: hd.route(request.method)
        except Exception as e:
            print('demo: route failed', request.method, u.path, u.query, repr(e))
            return Response('{"error": "demo"}', status=500, headers={'Content-Type': 'application/json'})
        return answer(hd.wfile.getvalue())
