-- remote/verify: is the Cloudflare Tunnel hostname behind Cloudflare Access? (plan 17.4 step 6)
--
-- The router asks for https://<hostname>/api/remote/probe?n=<nonce> as an anonymous visitor.
-- The nonce is a random value the job wrote to <run>/remote/probe-<nonce> a moment before; the
-- API answers it, without a login, only while that file exists. So:
--
--   redirect to *.cloudflareaccess.com            Access is in front            verified
--   (or, without curl, the Access login page)
--   the nonce comes back                          this router's dashboard is     exposed
--                                                 reachable from the internet
--   Cloudflare error (1033/530/502), DNS failure,  the tunnel is not up yet       unreachable
--   timeout
--   anything else                                 shown as is                    unknown
--
--   classify(r, nonce) -> { result, status, location_host, detail }     pure
--   fetch(sys, url, tmp) -> { status, location, body, err }             curl when present (sees the
--                           redirect without following it), else uclient-fetch (follows it, so the
--                           Access login page itself is recognised)
--   check(E, hostname) -> classify(...) plus { nonce }                  writes and removes the nonce file
local C = require "jiospidown.remote.common"
local M = {}

M.RESULTS = { verified = true, exposed = true, unreachable = true, unknown = true }

function M.valid_host(h)
  return type(h) == "string" and #h <= 253 and h:match("^[%w][%w%-%.]*%.[%a][%w%-]*$") ~= nil and not h:find("..", 1, true)
    and not h:match("%.trycloudflare%.com$") and h ~= "trycloudflare.com"
end

local function host_of(url) return type(url) == "string" and (url:match("^https?://([^/:?#]+)") or nil) end

function M.classify(r, nonce)
  r = r or {}
  local body = type(r.body) == "string" and r.body:sub(1, 65536) or ""
  local lh = host_of(r.location)
  local out = { status = r.status, location_host = lh }
  if nonce and nonce ~= "" and body:find(nonce, 1, true) then out.result = "exposed"; return out end
  if r.status and r.status >= 300 and r.status < 400 and lh then
    if lh:match("%.cloudflareaccess%.com$") then out.result = "verified" else out.result = "unknown"; out.detail = "redirect" end
    return out
  end
  -- uclient-fetch follows the redirect: the page it lands on is Access's sign-in page
  if r.status == 200 and (body:find("cloudflareaccess.com", 1, true) or body:find("Cloudflare Access", 1, true) or body:find("CF_Authorization", 1, true)) then
    out.result = "verified"; return out
  end
  if r.err then out.result = "unreachable"; out.detail = r.err; return out end
  if r.status == 530 or r.status == 502 or r.status == 503 or r.status == 504 or r.status == 1033
     or body:find("Error 1033", 1, true) or body:find("Cloudflare Tunnel error", 1, true) or body:find("Argo Tunnel error", 1, true) then
    out.result = "unreachable"; out.detail = "tunnel"; return out
  end
  if r.status == 401 or r.status == 403 then
    -- a Cloudflare Access block page (an Access application that denies anonymous visitors)
    if body:find("cloudflareaccess", 1, true) or body:find("Access denied", 1, true) or body:find("cf-access", 1, true) then out.result = "verified"; return out end
  end
  out.result = "unknown"
  return out
end

-- curl -D - prints every response's headers; only the first one counts (no redirects followed)
function M.parse_curl_head(text)
  local status = tonumber((text or ""):match("^HTTP/[%d%.]+%s+(%d+)"))
  local loc = (text or ""):match("\n[Ll]ocation:%s*([^\r\n]+)")
  return status, loc
end
-- uclient-fetch messages (stderr) -> status or error
function M.parse_uclient(text, rc)
  text = text or ""
  local st = tonumber(text:match("HTTP error (%d+)"))
  if st then return st end
  if rc == 0 then return 200 end
  if text:find("resolve", 1, true) then return nil, "dns" end
  if text:find("timed out", 1, true) or text:find("Connection error", 1, true) or text:find("Connection reset", 1, true) then return nil, "connect" end
  if text:find("certificate", 1, true) or text:find("SSL", 1, true) then return nil, "tls" end
  return nil, "failed"
end

function M.fetch(sys, url, tmp)
  sys.remove(tmp)
  local curl = sys.exists("/usr/bin/curl") or sys.exists("/bin/curl")
  if curl then
    local head = sys.run("curl -sS -o '" .. tmp .. "' -D - --max-time 15 --proto =https -A jiospidown-verify '" .. url .. "' 2>&1; echo \"rc=$?\"") or ""
    local rc = tonumber(head:match("rc=(%d+)%s*$"))
    local status, loc = M.parse_curl_head(head)
    local body = sys.readf(tmp); sys.remove(tmp)
    if not status then
      local err = rc == 6 and "dns" or rc == 28 and "timeout" or (rc == 7 or rc == 35 or rc == 56) and "connect" or (rc == 60 or rc == 51) and "tls" or "failed"
      return { err = err }
    end
    return { status = status, location = loc, body = body }
  end
  local msg = sys.run("uclient-fetch -T 15 -O '" .. tmp .. "' '" .. url .. "' 2>&1; echo \"rc=$?\"") or ""
  local rc = tonumber(msg:match("rc=(%d+)%s*$"))
  local status, err = M.parse_uclient(msg, rc)
  local body = sys.readf(tmp); sys.remove(tmp)
  if err then return { err = err } end
  return { status = status, body = body }
end

function M.check(E, hostname)
  if not M.valid_host(hostname) then return { result = "unknown", detail = "hostname" } end
  local sys = E.sys
  local nonce = C.random_hex(sys, 16)
  sys.mkdir(E.rdir)
  local pf = E.rdir .. "/probe-" .. nonce
  sys.writef(pf, tostring(sys.time()))
  local r = M.fetch(sys, "https://" .. hostname .. "/api/remote/probe?n=" .. nonce, E.pdir .. "/verify.body")
  sys.remove(pf)
  local out = M.classify(r, nonce)
  out.checked_at = sys.time()
  return out
end

return M
