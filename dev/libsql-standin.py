#!/usr/bin/env python3
"""A local stand-in for a libSQL server (Turso), for tests only: Hrana over HTTP, POST /v2/pipeline,
backed by one SQLite file. Never point jiospidown's tests at a real database; this is what they use.

Implements what jiospidown and the history Worker send:
  requests  execute { stmt: { sql, args: [{type, value}] } }
            batch   { batch: { steps: [{ condition?, stmt }] } }   conditions: ok, error, not, and, or,
                                                                     is_autocommit
            close
  answers   { baton: null, base_url: null, results: [ {type: "ok", response: {type, result}} |
                                                       {type: "error", error: {message, code}} ] }
            values are Hrana values: integers as strings ({"type":"integer","value":"7"}), floats as
            numbers, text, null; batch results are { step_results: [...|null], step_errors: [...|null] }
  (format: libSQL "Hrana over HTTP" spec, github.com/tursodatabase/libsql/blob/main/docs/HTTP_V2_SPEC.md
   and HRANA_3_SPEC.md)

Test-only control endpoints (not part of libSQL):
  POST /_reset   body: an SQL script; the database is emptied and the script run
  POST /_query   body: {"sql": "...", "args": [...]}  -> {"cols": [...], "rows": [[...]]} plain JSON values
  POST /_fail    body: a regular expression; any statement matching it fails ("" clears)
  GET  /_log     the statements run since the last reset, one per line

  dev/libsql-standin.py --db FILE [--port N] [--portfile F] [--token T]
--port 0 picks a free port; it is written to --portfile once listening. With --token, requests
without "Authorization: Bearer T" get 401 (as Turso does).
"""
import argparse, base64, json, os, re, sqlite3, sys, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOCK = threading.Lock()


class DB:
    def __init__(self, path):
        self.path = path
        self.fail = None
        self.log = []
        self.open()

    def open(self):
        self.c = sqlite3.connect(self.path, isolation_level=None, check_same_thread=False)

    def reset(self, script):
        self.c.close()
        if os.path.exists(self.path):
            os.remove(self.path)
        self.open()
        self.log = []
        self.fail = None
        if script.strip():
            self.c.executescript(script)


def to_py(v):
    t = v.get("type")
    if t == "null":
        return None
    if t == "integer":
        return int(v["value"])
    if t == "float":
        return float(v["value"])
    if t == "blob":
        return base64.b64decode(v.get("base64", ""))
    return v.get("value")


def to_hrana(x):
    if x is None:
        return {"type": "null"}
    if isinstance(x, bool):
        return {"type": "integer", "value": str(int(x))}
    if isinstance(x, int):
        return {"type": "integer", "value": str(x)}
    if isinstance(x, float):
        return {"type": "float", "value": x}
    if isinstance(x, bytes):
        return {"type": "blob", "base64": base64.b64encode(x).decode()}
    return {"type": "text", "value": str(x)}


class SqlError(Exception):
    pass


def run_stmt(db, stmt):
    sql = stmt.get("sql")
    if not isinstance(sql, str):
        raise SqlError("SQL_PARSE_ERROR: no sql")
    db.log.append(sql)
    if db.fail and re.search(db.fail, sql):
        raise SqlError("SQLITE_ERROR: injected failure (%s)" % db.fail)
    args = [to_py(a) for a in stmt.get("args") or []]
    named = {a["name"].lstrip(":@$"): to_py(a["value"]) for a in stmt.get("named_args") or []}
    try:
        cur = db.c.execute(sql, named or args)
        rows = cur.fetchall() if cur.description else []
    except sqlite3.Error as e:
        raise SqlError("SQLITE_ERROR: %s" % e)
    cols = [{"name": d[0], "decltype": None} for d in (cur.description or [])]
    return {"cols": cols, "rows": [[to_hrana(x) for x in r] for r in rows],
            "affected_row_count": max(cur.rowcount, 0), "last_insert_rowid": None,
            "replication_index": None}


def cond_ok(db, cond, results, errors):
    t = cond.get("type")
    if t == "ok":
        return results[cond["step"]] is not None
    if t == "error":
        return errors[cond["step"]] is not None
    if t == "not":
        return not cond_ok(db, cond["cond"], results, errors)
    if t == "and":
        return all(cond_ok(db, c, results, errors) for c in cond["conds"])
    if t == "or":
        return any(cond_ok(db, c, results, errors) for c in cond["conds"])
    if t == "is_autocommit":
        return db.c.in_transaction is False
    raise SqlError("unknown condition " + str(t))


def run_batch(db, steps):
    results, errors = [None] * len(steps), [None] * len(steps)
    for i, s in enumerate(steps):
        c = s.get("condition")
        if c is not None and not cond_ok(db, c, results, errors):
            continue
        try:
            results[i] = run_stmt(db, s["stmt"])
        except SqlError as e:
            errors[i] = {"message": str(e), "code": "SQLITE_ERROR"}
    return {"step_results": results, "step_errors": errors}


def pipeline(db, body):
    out = []
    for r in body.get("requests", []):
        t = r.get("type")
        try:
            if t == "execute":
                out.append({"type": "ok", "response": {"type": "execute", "result": run_stmt(db, r["stmt"])}})
            elif t == "batch":
                out.append({"type": "ok", "response": {"type": "batch", "result": run_batch(db, r["batch"]["steps"])}})
            elif t == "close":
                out.append({"type": "ok", "response": {"type": "close"}})
            else:
                out.append({"type": "error", "error": {"message": "unsupported request " + str(t), "code": "UNSUPPORTED"}})
        except SqlError as e:
            out.append({"type": "error", "error": {"message": str(e), "code": "SQLITE_ERROR"}})
    if db.c.in_transaction:   # a stream ends with its last request: an open transaction is rolled back
        db.c.execute("ROLLBACK")
    return {"baton": None, "base_url": None, "results": out}


def make_handler(db, token):
    class H(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):
            pass

        def send(self, code, obj, ctype="application/json"):
            data = obj if isinstance(obj, bytes) else json.dumps(obj).encode()
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(data)

        def body(self):
            n = int(self.headers.get("Content-Length") or 0)
            return self.rfile.read(n).decode() if n else ""

        def do_GET(self):
            if self.path == "/_log":
                with LOCK:
                    return self.send(200, ("\n".join(db.log) + "\n").encode(), "text/plain")
            if self.path in ("/health", "/"):
                return self.send(200, b"ok\n", "text/plain")
            self.send(404, {"error": "not found"})

        def do_POST(self):
            raw = self.body()
            with LOCK:
                if self.path == "/_reset":
                    db.reset(raw)
                    return self.send(200, {"ok": True})
                if self.path == "/_fail":
                    db.fail = raw or None
                    return self.send(200, {"ok": True})
                if self.path == "/_query":
                    q = json.loads(raw)
                    cur = db.c.execute(q["sql"], q.get("args") or [])
                    rows = cur.fetchall() if cur.description else []
                    return self.send(200, {"cols": [d[0] for d in cur.description or []], "rows": [list(r) for r in rows]})
                if self.path == "/v2/pipeline":
                    if token and self.headers.get("Authorization") != "Bearer " + token:
                        return self.send(401, {"error": "Unauthorized"})
                    try:
                        body = json.loads(raw)
                    except ValueError:
                        return self.send(400, {"error": "bad json"})
                    return self.send(200, pipeline(db, body))
            self.send(404, {"error": "not found"})
    return H


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", required=True)
    ap.add_argument("--port", type=int, default=0)
    ap.add_argument("--bind", default="127.0.0.1")
    ap.add_argument("--portfile")
    ap.add_argument("--token")
    a = ap.parse_args()
    db = DB(a.db)
    srv = ThreadingHTTPServer((a.bind, a.port), make_handler(db, a.token))
    if a.portfile:
        with open(a.portfile + ".tmp", "w") as f:
            f.write(str(srv.server_address[1]))
        os.rename(a.portfile + ".tmp", a.portfile)
    else:
        print(srv.server_address[1], flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    sys.exit(main())
