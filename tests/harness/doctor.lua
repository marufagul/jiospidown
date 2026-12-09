#!/usr/bin/lua
-- Runs the doctor the way jiospidownd.lua does at start-up and prints the report as JSON (or as
-- text with JIOSPIDOWN_DOCTOR_TEXT=1). Used by the tests with JIOSPIDOWN_REPLAY=<fixture>; phase 6's
-- `jiospidown doctor` CLI does the same against the live system.
--   JIOSPIDOWN_REPLAY=tests/fixtures/airtel JIOSPIDOWN_BASE=/tmp/x/base JIOSPIDOWN_RUN=/tmp/x/run lua tests/harness/doctor.lua
local ROOT = (debug.getinfo(1, "S").source:match("^@(.*)/tests/harness/doctor%.lua$")) or "."
package.path = ROOT .. "/router/lib/?.lua;" .. package.path
local sys = require "jiospidown.sys"
local base = (sys.getenv("JIOSPIDOWN_BASE") or (ROOT .. "/router")):gsub("/+$", "")
local run = sys.getenv("JIOSPIDOWN_RUN")
sys.setup({ own = { BASE = base, RUN = run } })
local cfg = require("jiospidown.config").load({ base = base })
if cfg.run_dir ~= run then sys.add_own("RUN", cfg.run_dir) end
if cfg.data_dir:sub(1, #base + 1) ~= base .. "/" then sys.add_own("DATA", cfg.data_dir) end
local RT = require("jiospidown.runtime").open(base, { cfg = cfg })
local D = require "jiospidown.doctor"
local rep = RT:doctor()
if sys.getenv("JIOSPIDOWN_DOCTOR_TEXT") == "1" then io.write(D.text(rep))
else io.write(sys.json.stringify(rep)) end
