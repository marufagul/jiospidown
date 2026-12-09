#!/usr/bin/lua
-- command-job.lua <id>: one spooled command that may take long (commands.lua spec.background:
-- cloud sync's tests, saves and history read-back, the setup wizard's steps in normal mode),
-- started in the background by the collector (spool.starter) so its cycle never waits on the
-- network or a package manager. Runs as root. Takes its request from
-- <run>/cmd-done/private/<id>.json (deleted at once), checks it against the fixed list again,
-- runs the feature's handler and records the outcome in <run>/cmd-done/<id>.json, where the API
-- reads it as if the collector had run it. Environment: JIOSPIDOWN_BASE, JIOSPIDOWN_RUN.
do
  local here = (arg and arg[0] or ""):match("^(.*)/[^/]*$") or "."
  package.path = here .. "/lib/?.lua;" .. package.path
end
local sys = require "jiospidown.sys"
local SP = require "jiospidown.spool"
local CMD = require "jiospidown.commands"
local id = arg and arg[1]
local base = (sys.getenv("JIOSPIDOWN_BASE") or ((arg and arg[0] or ""):match("^(.*)/[^/]*$")) or "."):gsub("/+$", "")
local cfg = require("jiospidown.config").load({ base = base })
local run = sys.getenv("JIOSPIDOWN_RUN") or cfg.run_dir
if not require("jiospidown.jobs").validid(id) then io.stderr:write("command-job: bad id\n"); os.exit(2) end

local req = SP.claim(run, id)
if not req then os.exit(0) end   -- already taken (or never there): nothing to answer
local action = req.action
local ok, err = pcall(function()
  local clean, why = CMD.validate(action, req.args)
  local spec = clean and CMD.spec(action)
  if not (spec and spec.background) then SP.record(run, id, { ok = false, error = why or "unsupported" }, action); return end
  local mod = CMD.LIST[action]
  local ctx = { cfg = cfg, base = base, data = cfg.data_dir, run = run }
  local SETUPD
  if mod == "jiospidown.setupd" then
    -- the wizard's steps need what the collector would give them: the doctor's report and probes
    SETUPD = require "jiospidown.setupd"
    local RT = require("jiospidown.runtime").open(base, { cfg = cfg })
    local report, probes = RT:doctor()
    ctx.scriptenv = RT.scriptenv
    ctx.report = function() return report or {} end
    ctx.probes = function() return probes or {} end
    ctx.refresh = function()
      local r, p = RT:doctor()
      if r then report = r; probes = p or probes; sys.writef(run .. "/doctor.json", sys.json.stringify(r)) end
    end
  end
  local H = require(mod).handlers(ctx)
  SP.record(run, id, CMD.run(H[action], clean, { id = id, action = action }), action)
  if SETUPD and SETUPD.restart_wanted then SETUPD.ask_restart(SETUPD.paths(cfg)) end
end)
if not ok then SP.record(run, id, { ok = false, error = "failed: " .. tostring(err):sub(1, 200) }, action) end
SP.release(run, req)
os.exit(ok and 0 or 1)
