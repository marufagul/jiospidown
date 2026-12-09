-- remote/jobs: long remote-access actions (install, sign-in, verification) run as a root
-- background process (remote-job.lua) so the collector's 2-second cycle never waits on them.
-- The jobs live in the job store (jobs.lua) under <run>/remote:
--
--   <run>/remote/                 root, group web user, 0750: job progress the API reads
--     job-<id>.json               { id, kind, verb, done, ok, steps: [ { id, text, status, detail } ],
--                                   auth_url?, result?, needs?, error?, t0, t1, pid }
--     <kind>.lock                 the job id running for that kind (one at a time)
--     last-<kind>                 the last finished job (not checks), for the page after a reload
--     probe-<nonce>               a verification nonce the API answers on /api/remote/probe
--   <run>/remote/private/         root only, 0700: the request of a job that is about to start
--                                 (it may hold a tunnel token or an auth key; deleted on start)
--
--   store(E) -> the job store                            any side (read, busy, last, running)
--   start(E, verb, kind, args, id, steps) -> id | nil, why      root side (spool handler)
--   J = open(E, id) in the job process: J:step(id, status, detail, text, tech), J:set(k, v),
--       J:finish(ok, err, result); J.j the job, J.req its request
--   run(E, id)                                           the body of remote-job.lua
--   PRUNE                                                what the tick prunes (store:prune)
local C = require "jiospidown.remote.common"
local JOBS = require "jiospidown.jobs"
local M = {}

M.PRUNE = { { "^job%-", 86400 }, { "^probe%-", 300 } }

function M.store(E) return JOBS.store({ sys = E.sys, dir = E.rdir, group = C.clean(E.web_user) }) end

-- the steps a verb shows before it runs (texts come from the kind module)
function M.start(E, verb, kind, args, id, steps)
  local S = M.store(E)
  local j, why = S:create(id, kind, { verb = verb, steps = steps or {} })
  if not j then return nil, why end
  S:put_secret(id, { verb = verb, kind = kind, args = args or {} })
  local env = "JIOSPIDOWN_RUN='" .. E.run .. "' JIOSPIDOWN_BASE='" .. E.base .. "' "
  E.sys.exec(env .. "lua '" .. E.base .. "/remote-job.lua' " .. id .. " </dev/null >/dev/null 2>&1 &")
  return id
end

-- in the job process
local J = {}
J.__index = J
function M.open(E, id)
  local S = M.store(E)
  local j = S:read(id)
  if not j then return nil end
  local req = S:take_secret(id)   -- secrets live only in this process from here on
  S:claim(j)
  return setmetatable({ E = E, S = S, j = j, req = req }, J)
end
function J:save() self.S:save(self.j) end
function J:step(id, status, detail, text, tech) self.S:step(self.j, id, status, detail, text, tech) end
function J:set(k, v) self.j[k] = v; self:save() end
-- the page shows how the last action ended, even after a reload (not for checks)
function J:finish(ok, err, result) self.S:finish(self.j, ok, err, result, self.j.verb ~= "check") end

-- the body of remote-job.lua: open the job, run the verb, record the outcome. Raises on a bug
-- (remote-job.lua catches it); no pcall in here, so a test can run it in a coroutine.
local MODS = { tailscale = "jiospidown.remote.tailscale", cloudflare = "jiospidown.remote.cloudflare" }
function M.run(E, id)
  local Jo = M.open(E, id)
  if not Jo then return nil, "no such job" end
  if not Jo.req or not MODS[Jo.j.kind] then Jo:finish(false, "request"); return Jo end
  local mod = require(MODS[Jo.j.kind])
  if Jo.req.verb == "check" then
    local chk = mod.check(E)
    E.sys.writef(E.rdir .. "/check-" .. Jo.j.kind .. ".json", E.sys.json.stringify(chk))
    Jo:finish(true, nil, chk)
    return Jo
  end
  mod.job(Jo, E, Jo.req.verb, Jo.req.args or {})
  if not Jo.j.done then Jo:finish(false, "unfinished") end
  return Jo
end

return M
