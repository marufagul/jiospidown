#!/usr/bin/env python3
"""Zero-dependency stdio-to-HTTP MCP bridge for jiospidown (/api/mcp).

Environment variables:
  JIOSPIDOWN_MCP_URL    Router MCP endpoint (http:// or https://, ending in /api/mcp).
  JIOSPIDOWN_MCP_TOKEN  Read-only MCP Bearer token (never logged or echoed).

Security properties:
  * Refuses all HTTP redirects so the Authorization header never leaks off-host.
  * Ignores HTTP_PROXY / HTTPS_PROXY / ALL_PROXY environment variables.
  * Enforces an 8 second socket timeout and 128 KiB response size cap.
  * Preserves default strict TLS certificate verification on https:// URLs.
"""

import json
import os
import socket
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Dict, Optional, Tuple

TIMEOUT_S = 8
MAX_REQUEST_BYTES = 16384
MAX_RESPONSE_BYTES = 131072


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Refuse every HTTP 3xx redirect to prevent Bearer token forwarding."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise urllib.error.HTTPError(
            req.full_url,
            code,
            "redirect refused",
            headers,
            fp,
        )


def _validate_url(raw_url: str) -> str:
    url = (raw_url or "").strip()
    if not url or any(ord(c) < 0x20 or ord(c) == 0x7F for c in url):
        raise ValueError("JIOSPIDOWN_MCP_URL is missing or contains control characters")
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme not in ("http", "https"):
        raise ValueError("JIOSPIDOWN_MCP_URL must use http:// or https://")
    if not parsed.hostname:
        raise ValueError("JIOSPIDOWN_MCP_URL must include a hostname")
    if parsed.username is not None or parsed.password is not None:
        raise ValueError("JIOSPIDOWN_MCP_URL must not contain embedded credentials")
    return url


def _validate_token(raw_token: str) -> str:
    tok = (raw_token or "").strip()
    if not tok or len(tok) < 16 or len(tok) > 256:
        raise ValueError("JIOSPIDOWN_MCP_TOKEN is missing or invalid length")
    if any(ord(c) <= 0x20 or ord(c) >= 0x7F for c in tok):
        raise ValueError("JIOSPIDOWN_MCP_TOKEN contains invalid characters")
    return tok


def _build_opener() -> urllib.request.OpenerDirector:
    handlers = [
        urllib.request.ProxyHandler({}),
        _NoRedirectHandler(),
        urllib.request.HTTPSHandler(context=ssl.create_default_context()),
    ]
    return urllib.request.build_opener(*handlers)


def _rpc_error(req_id: Any, code: int, message: str) -> Dict[str, Any]:
    out: Dict[str, Any] = {
        "jsonrpc": "2.0",
        "error": {"code": code, "message": message},
    }
    if isinstance(req_id, (str, int)) and not isinstance(req_id, bool):
        out["id"] = req_id
    return out


def _read_capped(fp, limit: int) -> bytes:
    chunks = []
    total = 0
    while True:
        chunk = fp.read(min(16384, limit + 1 - total))
        if not chunk:
            break
        total += len(chunk)
        if total > limit:
            raise ValueError("response exceeded 128 KiB limit")
        chunks.append(chunk)
    return b"".join(chunks)


def forward_rpc(
    opener: urllib.request.OpenerDirector,
    url: str,
    token: str,
    payload_bytes: bytes,
    req_id: Any,
    is_notification: bool,
) -> Tuple[Optional[Dict[str, Any]], Optional[str]]:
    if len(payload_bytes) > MAX_REQUEST_BYTES:
        err = "request exceeded 16 KiB limit"
        return (None, err) if is_notification else (_rpc_error(req_id, -32600, err), None)

    req = urllib.request.Request(
        url,
        data=payload_bytes,
        method="POST",
        headers={
            "Content-Type": "application/json",
            "Accept": "application/json",
            "X-Jiospidown": "1",
            "Authorization": "Bearer " + token,
            "User-Agent": "jiospidown-mcp-bridge/1.0",
        },
    )
    try:
        with opener.open(req, timeout=TIMEOUT_S) as resp:
            status = getattr(resp, "status", resp.getcode())
            if status in (202, 204):
                return None, None
            raw = _read_capped(resp, MAX_RESPONSE_BYTES)
    except urllib.error.HTTPError as exc:
        if 300 <= exc.code < 400:
            msg = "redirect refused (HTTP %d)" % exc.code
            code = -32000
        elif exc.code == 401:
            msg = "unauthorized (HTTP 401)"
            code = -32001
        elif exc.code == 403:
            msg = "forbidden (HTTP 403)"
            code = -32001
        else:
            msg = "router HTTP error (%d)" % exc.code
            code = -32000
        try:
            exc.close()
        except Exception:
            pass
        return (None, msg) if is_notification else (_rpc_error(req_id, code, msg), None)
    except (urllib.error.URLError, socket.timeout, TimeoutError, OSError):
        msg = "router unreachable or timed out"
        return (None, msg) if is_notification else (_rpc_error(req_id, -32000, msg), None)
    except ValueError:
        msg = "response exceeded 128 KiB limit"
        return (None, msg) if is_notification else (_rpc_error(req_id, -32603, msg), None)

    if not raw.strip():
        return None, None

    try:
        parsed = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        msg = "invalid JSON response from router"
        return (None, msg) if is_notification else (_rpc_error(req_id, -32603, msg), None)

    if not isinstance(parsed, dict):
        msg = "unexpected response shape from router"
        return (None, msg) if is_notification else (_rpc_error(req_id, -32603, msg), None)

    return parsed, None


def _write_json(obj: Dict[str, Any]) -> None:
    sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def main() -> int:
    try:
        url = _validate_url(os.environ.get("JIOSPIDOWN_MCP_URL", ""))
        token = _validate_token(os.environ.get("JIOSPIDOWN_MCP_TOKEN", ""))
    except ValueError as exc:
        sys.stderr.write("jiospidown-mcp: " + str(exc) + "\n")
        return 2

    opener = _build_opener()
    for line in sys.stdin:
        stripped = line.strip()
        if not stripped:
            continue
        raw_bytes = stripped.encode("utf-8")
        if len(raw_bytes) > MAX_REQUEST_BYTES:
            _write_json(_rpc_error(None, -32600, "request exceeded 16 KiB limit"))
            continue
        try:
            msg = json.loads(stripped)
        except json.JSONDecodeError:
            _write_json(_rpc_error(None, -32700, "parse error"))
            continue
        if not isinstance(msg, dict):
            _write_json(_rpc_error(None, -32600, "invalid request"))
            continue

        req_id = msg.get("id")
        is_notification = "id" not in msg or req_id is None
        reply, err = forward_rpc(opener, url, token, raw_bytes, req_id, is_notification)
        if err:
            sys.stderr.write("jiospidown-mcp: " + err + "\n")
        elif reply is not None:
            _write_json(reply)
    return 0


if __name__ == "__main__":
    sys.exit(main())
