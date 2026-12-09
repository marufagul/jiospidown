-- dev/capture-fixtures.sh on a busybox-minimal shell (the Airtel firmware): no `command`,
-- `dirname`, `du` or `sort`, and never a Wi-Fi survey or scan (rtk_wifi6 is crash-prone).
-- The script runs here under a PATH that holds only what the Airtel router has (tests/lib/minpath.lua).
local T = ...
local MP = require "minpath"
local SCRIPT = T.ROOT .. "/dev/capture-fixtures.sh"
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

T.test("capture-fixtures.sh: no tools the Airtel shell lacks, no survey or scan", function()
  local s = T.readf(SCRIPT)
  -- the "== tools" line only prints a list of names
  local bad = MP.offenders(s, { '^%s*echo "== tools"' })
  T.eq(table.concat(bad, "\n"), "", "calls to missing tools")
  for line in s:gmatch("[^\n]+") do
    local code = line:gsub("^%s*#.*$", "")
    T.ok(not code:find("survey") and not code:find("%f[%w]scan%f[%W]"), "survey/scan call: " .. line)
  end
end)

T.test("capture-fixtures.sh runs under the Airtel PATH and writes the fixture layout", function()
  local bin = MP.dir()
  local out = T.tmpdir() .. "/cap"
  local log = T.sh("PATH=" .. q(bin) .. " /bin/sh " .. q(SCRIPT) .. " " .. q(out) .. " 2>&1; echo rc=$?")
  T.match(log, "rc=0\n$", "exit status")
  T.match(log, "captured to ")
  for _, f in ipairs({ "clock", "fs/proc/net/dev", "fs/proc/meminfo", "cmd/ip_-4_addr_show", "cmd/df_-k_tmp",
                       "frames/2/fs/proc/net/dev", "unknowns.txt" }) do
    T.ok(T.readf(out .. "/" .. f), "missing " .. f)
  end
  -- the per-mount df loop used `sort -u`; with the awk dedupe it covers / as well
  T.ok(T.readf(out .. "/cmd/df_-k"), "df of / (per-mount loop)")
  local u = T.readf(out .. "/unknowns.txt")
  T.match(u, "== which\n")
  T.match(u, "\nlua: /")                 -- found by the PATH walk, not `command -v`
  T.match(u, "== busybox applets\n")
  T.ok(not T.sh("ls " .. q(out .. "/cmd")):find("survey"), "no survey output")
  os.execute("rm -rf " .. q(out:match("^(.*)/cap$")) .. " " .. q(bin:match("^(.*)/bin$")))
end)
