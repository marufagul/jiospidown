#!/usr/bin/env python3
"""A local webhook receiver for jiospidown's tests (sink_webhook): it checks every POST the way a
real receiver should (docs/cloud-sync.md) and records what it saw. Never used against anything real.

  dev/webhook-receiver.py --secret S [--port N] [--portfile F] [--window 300]

A POST to any path other than the controls below is verified:
  X-Jiospidown-Timestamp   unix seconds, at most --window seconds from this machine's clock
  X-Jiospidown-Signature   "sha256=" + hex HMAC-SHA256(secret, timestamp + "." + body), compared in
                        constant time
Verified: 200 {"ok":true} (or the status set with /_status). Not verified: 401 {"error": why}.

Test-only controls:
  POST /_status   body: an HTTP status to answer verified POSTs with from now on ("" = 200)
  POST /_reset    forget everything received, status back to 200
  GET  /_log      {"received": [{"ok", "why", "status", "body", "headers"}...]}
"""
import argparse, hashlib, hmac, json, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOCK = threading.Lock()
STATE = {"received": [], "status": 200}


def verify(secret, ts, body, sig, window, now=None):
    """The check a receiver makes. Returns (True, "") or (False, why)."""
    if not ts or not ts.isdigit():
        return False, "no timestamp"
    if abs((now or time.time()) - int(ts)) > window:
        return False, "timestamp outside the window"
    want = "sha256=" + hmac.new(secret.encode(), ts.encode() + b"." + body, hashlib.sha256).hexdigest()
    if not hmac.compare_digest(want, sig or ""):
        return False, "bad signature"
    return True, ""


def make_handler(secret, window):
    class H(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):
            pass

        def reply(self, status, obj):
            b = json.dumps(obj).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(b)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(b)
            self.close_connection = True

        def do_GET(self):
            if self.path == "/_log":
                with LOCK:
                    return self.reply(200, {"received": STATE["received"]})
            self.reply(404, {"error": "not found"})

        def do_POST(self):
            n = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(n)
            if self.path == "/_status":
                with LOCK:
                    STATE["status"] = int(body.decode() or 200)
                return self.reply(200, {"ok": True})
            if self.path == "/_reset":
                with LOCK:
                    STATE["received"] = []
                    STATE["status"] = 200
                return self.reply(200, {"ok": True})
            ok, why = verify(secret, self.headers.get("X-Jiospidown-Timestamp"), body, self.headers.get("X-Jiospidown-Signature"), window)
            with LOCK:
                status = STATE["status"] if ok else 401
                STATE["received"].append({"ok": ok, "why": why, "status": status, "body": body.decode("utf-8", "replace"),
                                          "headers": {k: v for k, v in self.headers.items() if k.lower().startswith("x-") or k.lower() == "authorization"}})
            if ok:
                return self.reply(status, {"ok": status < 300})
            self.reply(401, {"error": why})

    return H


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--secret", required=True)
    ap.add_argument("--port", type=int, default=0)
    ap.add_argument("--portfile")
    ap.add_argument("--window", type=int, default=300)
    a = ap.parse_args()
    srv = ThreadingHTTPServer(("0.0.0.0", a.port), make_handler(a.secret, a.window))
    if a.portfile:
        with open(a.portfile, "w") as f:
            f.write(str(srv.server_address[1]))
    srv.serve_forever()


if __name__ == "__main__":
    main()
