-- remote/api: /api/remote/<name> for api.lua (plan 17.7). Runs as the web server's user.
-- Everything that changes the router is a remote_* action (remote/handlers.lua) asked for through
-- the command module (commands.lua: the collector runs it, or the request itself as root on a
-- tarball install); the answers to those are the actions' own (remote/handlers.lua COMMANDS).
--
--   handle(req, ctx) -> res    req = { name, method, q(name), body }, res = { status, json }
--                              ctx = { sys, cfg, base, run, commands = the dispatcher }
--   probe(E, nonce) -> status, body
--   GET  status                 { tailscale, cloudflare, firmware, pkg_manager, port, checks }
--   GET  check?kind=[&refresh=1]  the cached check, or { job } for a fresh one (job result = check)
--   POST plan { kind, options, hostname }     { actions: [ { id, text, impact, consent } ], consents }
--   POST apply { kind, options, consents, token?, hostname? }   { job }
--   GET  job?id=                { id, kind, verb, done, ok, steps, auth_url?, needs?, needs_url?, result?, error? }
--                               { id, done: false, queued: true, steps: [] } while the collector has not
--                               taken the request yet; the action's refusal (409/400) if it refused it
--   POST verify { kind, hostname? }  connect | disconnect | run_anyway { kind }  remove { kind, uninstall }   { job }
--   POST authkey { kind: "tailscale", job, authkey }   { ok }
--   GET  logs?kind=             { lines }   (masked)
--   GET  probe?n=<nonce>        no login: { jiospidown_probe: nonce } while a verification is running
-- Tokens and auth keys go in and never come back out.
local C = require "jiospidown.remote.common"
local JOBS = require "jiospidown.remote.jobs"
local M = {}

M.CHECK_FRESH_S = 600

local function mod(kind) return require("jiospidown.remote." .. kind) end

-- the probe answer for verify.lua: only while the job's nonce file is there (2 minutes at most)
function M.probe(E, n)
  if type(n) ~= "string" or not n:match("^%x+$") or #n ~= 32 then return "404 Not Found", { error = "not found" } end
  local st = E.sys.lstat(E.rdir .. "/probe-" .. n)
  if not st or st.type ~= "reg" or E.sys.time() - (st.mtime or 0) > 120 then return "404 Not Found", { error = "not found" } end
  return "200 OK", { jiospidown_probe = n }
end

local function status(E, S)
  local pl = C.platform(E)
  local out = { firmware = pl.firmware, pkg_manager = C.pkg_manager(pl), port = E.port, checks = {} }
  for _, k in ipairs({ "tailscale", "cloudflare", "wireguard" }) do
    out[k] = mod(k).status(E, S:busy(k))
    local last = S:last(k)
    if last then last.pid = nil end
    out[k].last = last
    local chk = E.sys.loadjson(E.rdir .. "/check-" .. k .. ".json", nil)
    if chk then out.checks[k] = chk end
  end
  return out
end

local function res(status, json) return { status = status, json = json } end

function M.handle(req, ctx)
  local E = C.env({ sys = ctx.sys, cfg = ctx.cfg, base = ctx.base, run = ctx.run })
  local S = JOBS.store(E)
  local D = ctx.commands
  local name, method, q, body = req.name, req.method, req.q, req.body or {}
  local function act(action, args) return res(D.dispatch(action, args)) end
  local kind = (method == "POST" and body.kind) or q("kind")
  if name ~= "status" and name ~= "job" and name ~= "wg_peer_add" and name ~= "wg_peer_del" and not C.KINDS[kind or ""] then return res("400 Bad Request", { error = "kind" }) end
  if name == "status" then return res("200 OK", status(E, S)) end
  if name == "job" then
    local id = q("id")
    local j = S:read(id)
    if not j and D and type(id) == "string" then
      -- a job started through the spool has the request's id: while the collector has not taken
      -- the request it is starting; if the collector refused it, that refusal is the answer
      if D.pending(id) then return res("200 OK", { id = id, done = false, queued = true, steps = {} }) end
      local o = D.outcome(id)
      if o and not o.ok then return res(D.result(id)) end
    end
    if not j then return res("404 Not Found", { error = "job" }) end
    j.pid = nil
    return res("200 OK", j)
  end
  if name == "check" then
    local chk = E.sys.loadjson(E.rdir .. "/check-" .. kind .. ".json", nil)
    if C.platform(E).firmware == "vendor" then
      return res("200 OK", { kind = kind, firmware = "vendor", ok = false, why = "vendor_firmware", why_text = C.why_text(kind, "vendor_firmware"), can_install = false, installed = mod(kind).status(E).installed })
    end
    if chk and q("refresh") ~= "1" and E.sys.time() - (chk.checked_at or 0) < M.CHECK_FRESH_S then return res("200 OK", chk) end
    local running = S:busy(kind)
    if running then return res("202 Accepted", { job = running }) end
    return act("remote_job", { kind = kind, verb = "check" })
  end
  if name == "logs" then return act("remote_logs", { kind = kind }) end
  if method ~= "POST" then return res("405 Method Not Allowed", { error = "POST" }) end
  if name == "plan" then
    local chk = E.sys.loadjson(E.rdir .. "/check-" .. kind .. ".json", nil)
    local o = kind == "cloudflare" and { hostname = body.hostname } or (type(body.options) == "table" and body.options or {})
    local p = mod(kind).plan(E, o, chk)
    p.check = chk and { ok = chk.ok, why = chk.why, why_text = chk.why_text, installed = chk.installed } or nil
    return res("200 OK", p)
  end
  if name == "apply" then
    if kind == "cloudflare" then
      local CF = mod("cloudflare")
      local st = CF.status(E)
      if body.token ~= nil and not CF.valid_token(body.token) then return res("400 Bad Request", { error = "token" }) end
      if body.token == nil and not (st.managed and st.token_set) then return res("400 Bad Request", { error = "token" }) end
      if not require("jiospidown.remote.verify").valid_host(body.hostname) then return res("400 Bad Request", { error = "hostname" }) end
    end
    local opts = (kind == "tailscale" or kind == "wireguard") and (body.options or {}) or nil
    return act("remote_apply", { kind = kind, options = opts,
      consents = type(body.consents) == "table" and body.consents or {}, token = kind == "cloudflare" and body.token or nil,
      hostname = kind == "cloudflare" and body.hostname or nil })
  end
  if name == "wg_peer_add" then
    return act("remote_wg_peer_add", { name = body.name, mode = body.mode, endpoint = body.endpoint })
  end
  if name == "wg_peer_del" then
    return act("remote_wg_peer_del", { pub = body.pub })
  end
  if name == "authkey" then return act("remote_authkey", { kind = kind, job = body.job, authkey = body.authkey }) end
  local VERB = { verify = "verify", connect = "connect", disconnect = "disconnect", disable = "disconnect", remove = "remove", run_anyway = "run_anyway" }
  if VERB[name] then
    return act("remote_job", { kind = kind, verb = VERB[name], uninstall = body.uninstall == true or nil,
      hostname = name == "verify" and body.hostname or nil })
  end
  return res("400 Bad Request", { error = "op" })
end

return M
