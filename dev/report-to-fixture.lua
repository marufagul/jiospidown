#!/usr/bin/lua
-- Turn a router report (`jiospidown doctor --report > report.json`, plan 16.11) into a replay
-- fixture folder:
--   lua dev/report-to-fixture.lua report.json tests/fixtures/<profile id>
-- Every "inputs" entry is a fixture file already (cmd/<mangled command>, fs/<path>; a name ending
-- in "/" is a directory, an empty file is one the probes only checked for). The doctor
-- report is kept beside them as report-doctor.json, for comparison with a replay run:
--   JIOSPIDOWN_REPLAY=tests/fixtures/<id> lua tests/harness/doctor.lua
-- Run it with Lua 5.1 and luci.jsonc (a test image: docker run ... jiospidown-test:25.12.6 lua ...).
-- Read the result before committing it: the report is redacted, but check anyway.
local IN, OUT = arg[1], arg[2]
assert(IN and OUT, "usage: report-to-fixture.lua <report.json> <fixture dir>")
local json = require "luci.jsonc"
local f = assert(io.open(IN, "rb")); local text = f:read("*a"); f:close()
local doc = json.parse(text)
assert(type(doc) == "table" and doc.jiospidown_report, "not a jiospidown router report")
if doc.redacted == false then io.stderr:write("warning: this report is NOT redacted; do not commit it\n") end
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
local n = 0
for key, data in pairs(doc.inputs or {}) do
  assert(key:match("^cmd/[%w%.%-_]+$") or key:match("^fs/[%w%.%-_/@:,+]+$"), "unexpected input name: " .. key)
  assert(not key:find("..", 1, true), "unexpected input name: " .. key)
  local p = OUT .. "/" .. key
  os.execute("mkdir -p " .. q(p:match("^(.*)/")))
  if key:sub(-1) ~= "/" then local o = assert(io.open(p, "wb")); o:write(data); o:close() end   -- "fs/<dir>/": a directory
  n = n + 1
end
local o = assert(io.open(OUT .. "/report-doctor.json", "wb")); o:write(json.stringify(doc.doctor or {}, true)); o:close()
print(string.format("wrote %d files to %s (jiospidown %s, %s)", n, OUT, tostring(doc.jiospidown), doc.redacted == false and "NOT redacted" or "redacted"))
