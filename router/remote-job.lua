#!/usr/bin/lua
-- remote-job.lua <id>: one remote-access job (lib/jiospidown/remote/jobs.lua), started in the
-- background by the collector's spool handler (or api.lua on a tarball install). Runs as root.
-- Reads its request from <run>/remote/private/<id>.json (deleted at once), reports progress in
-- <run>/remote/job-<id>.json, and exits. Environment: JIOSPIDOWN_BASE, JIOSPIDOWN_RUN.
do
  local here = (arg and arg[0] or ""):match("^(.*)/[^/]*$") or "."
  package.path = here .. "/lib/?.lua;" .. package.path
end
local sys = require "jiospidown.sys"
local id = arg and arg[1]
local base = (sys.getenv("JIOSPIDOWN_BASE") or ((arg and arg[0] or ""):match("^(.*)/[^/]*$")) or "."):gsub("/+$", "")
local cfg = require("jiospidown.config").load({ base = base })
local C = require "jiospidown.remote.common"
local JOBS = require "jiospidown.remote.jobs"
local E = C.env({ sys = sys, cfg = cfg, base = base, run = sys.getenv("JIOSPIDOWN_RUN") or cfg.run_dir })
if not require("jiospidown.jobs").validid(id) then io.stderr:write("remote-job: bad id\n"); os.exit(2) end
local ok, err = pcall(JOBS.run, E, id)
if not ok then
  -- a bug: record it on the job so the page does not wait forever
  local S = JOBS.store(E)
  local j = S:read(id)
  if j and not j.done then S:finish(j, false, "failed: " .. C.mask(tostring(err)):sub(1, 200)) end
  os.exit(1)
end
