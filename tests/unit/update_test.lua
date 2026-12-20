-- Verified Auto-Update unit tests (update_schedule.lua & update.lua):
-- semantic version comparison, jittered schedule, strict line-anchored SHA-256,
-- dual-buffer tmpfs guard, notes parsing, and masked error output.
local T = ...
local US = require "jiospidown.update_schedule"
local UP = require "jiospidown.update"

T.test("update_schedule: semver parse, compare, and due timing", function()
  T.same(US.ver("1.3.0"), { 1, 3, 0 })
  T.eq(US.ver("1.3"), nil)
  T.eq(US.vcmp("1.3.0", "1.2.9"), 1)
  T.eq(US.vcmp("1.2.0", "1.2.0"), 0)
  T.eq(US.vcmp("1.1.9", "1.2.0"), -1)
  local st = {}
  T.eq(US.due(st, 1000, true, 1), false)
  T.eq(US.due(st, 1800000000, true, 1), false)
  T.ok(st.first_at >= 1800000600 and st.first_at <= 1800001200)
  T.eq(US.due(st, st.first_at + 1, true, 1), true)
  st.tried = 1800000000; st.status = "ok"
  T.eq(US.due(st, 1800022000, true, 1), true)
  st.status = "error"
  T.eq(US.due(st, 1800001000, true, 1), false)
  T.eq(US.due(st, 1800004000, true, 1), true)
  T.eq(US.due(st, 1800030000, false, 1), false)
end)

T.test("update: strict SHA-256 line-anchored match rejects prefix/substring spoofing", function()
  local h = string.rep("a", 64)
  local sums = "0000  other.tar.gz\n" .. h .. "  jiospidown.tar.gz\n"
  T.eq(UP.find_sha256(sums, "jiospidown.tar.gz"), h)
  T.eq(UP.find_sha256(sums, "tar.gz"), nil)
  T.eq(UP.find_sha256("xyz  jiospidown.tar.gz\n", "jiospidown.tar.gz"), nil)
  T.eq(UP.find_sha256(string.rep("A", 64) .. " *jiospidown.tar.gz\n", "jiospidown.tar.gz"), h)
end)

T.test("update: dual-buffer tmpfs check, secret masking & changelog parsing", function()
  T.eq(UP.check_tmpfs(20 * 1048576, 4 * 1048576), true)
  T.eq(UP.check_tmpfs(8 * 1048576, 4 * 1048576), false)
  T.match(UP.mask("token=deadbeef0123456789abcdef failed"), "<key>")
  local notes = UP.parse_notes("## 1.3.0 (2026-12-20)\n- Verified SHA-256\n- Mesh view\n\n## 1.2.0\n- Metrics\n")
  T.eq(#notes, 2)
  T.eq(notes[1].version, "1.3.0")
  T.eq(notes[1].date, "2026-12-20")
  T.eq(#notes[1].items, 2)
end)
