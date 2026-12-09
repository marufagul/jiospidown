-- lib/jiospidown/jobs.lua: the one job store (setup applies, remote access) and its prune (also the
-- command spool's results). Real files in a temp dir.
local T = ...
local sys = require "jiospidown.sys"
local JOBS = require "jiospidown.jobs"

local function dead_pid()   -- a process that has exited
  local p = tonumber(T.sh("sh -c 'echo $$'"):match("%d+"))
  T.ok(p and not sys.kill(p, 0), "pid gone")
  return p
end

T.test("jobs: create takes the kind's lock, steps and finish, the last one, busy and running", function()
  local S = JOBS.store({ dir = T.tmpdir() .. "/remote" })
  local j = assert(S:create("a-1", "tailscale", { verb = "apply", steps = { { id = "install", text = "Install", status = "pending" } } }))
  T.eq(j.done, false); T.eq(S:read("a-1").verb, "apply")
  T.eq(select(2, S:create("a-2", "tailscale")), "busy", "one job at a time per kind")
  T.ok(S:create("c-1", "cloudflare"), "another kind is free")
  T.eq(select(2, S:create("../x", "tailscale")), "id")
  T.eq(S:busy("tailscale"), "a-1"); T.eq(S:running("tailscale"), "a-1", "starting: no process recorded yet")
  S:claim(j)
  T.eq(S:read("a-1").pid, sys.getpid())
  S:step(j, "install", "running"); S:step(j, "service", "pending", nil, "Start the service")
  T.eq(#S:read("a-1").steps, 2)
  S:finish(j, true, nil, { verified = true }, true)
  local f = S:read("a-1")
  T.eq(f.done, true); T.eq(f.ok, true); T.same(f.result, { verified = true })
  T.eq(f.steps[1].status, "skipped", "left running: skipped"); T.eq(f.steps[2].status, "skipped")
  T.eq(S:busy("tailscale"), nil); T.eq(S:running("tailscale"), nil)
  T.eq(S:last("tailscale").id, "a-1")
  T.ok(S:create("a-3", "tailscale"), "the lock is free again")
  T.eq(S:read("../../etc/passwd"), nil)
end)

T.test("jobs: a job whose process is gone is finished as stopped (lost), on the root side only", function()
  local S = JOBS.store({ dir = T.tmpdir() .. "/setup" })
  local j = assert(S:create("0123abcd", "setup", { steps = { { id = "write_config", status = "running" } } }))
  j.pid = dead_pid(); S:save(j)
  T.eq(S:busy("setup"), "0123abcd", "the web side cannot tell; it reads what root wrote")
  T.eq(S:running("setup"), nil)
  local f = S:read("0123abcd")
  T.eq(f.done, true); T.eq(f.ok, false); T.eq(f.error, "stopped"); T.eq(f.steps[1].status, "skipped")
  -- stale: no process ever recorded, long ago
  local k = assert(S:create("0123abce", "setup"))
  k.t0 = sys.time() - JOBS.STALE_S - 5; S:save(k)
  T.eq(S:busy("setup"), nil); T.eq(S:running("setup"), nil); T.eq(S:read("0123abce").error, "stopped")
end)

T.test("jobs: a secret is handed over once, through a root-only file", function()
  local S = JOBS.store({ dir = T.tmpdir() .. "/remote" })
  T.ok(S:put_secret("a-1", { token = "s3cret" }))
  T.eq((T.sh("ls -ld " .. S.pdir):match("^(%S+)")), "drwx------")
  T.ok(not (T.readf(S.dir .. "/job-a-1.json") or ""):find("s3cret", 1, true))
  T.same(S:take_secret("a-1"), { token = "s3cret" })
  T.eq(S:take_secret("a-1"), nil, "deleted on read")
  T.eq(S:put_secret("../x", {}), false)
end)

T.test("jobs: prune by name and age (the spool's results use the same)", function()
  local d = T.tmpdir()
  for _, n in ipairs({ "job-old.json", "job-new.json", "probe-old", "keep-old" }) do T.writef(d .. "/" .. n, "x") end
  for _, n in ipairs({ "job-old.json", "probe-old", "keep-old" }) do os.execute("touch -d @" .. (os.time() - 90000) .. " " .. d .. "/" .. n) end
  JOBS.store({ dir = d }):prune({ { "^job%-", 86400 }, { "^probe%-", 300 } })
  local left = sys.ls(d); table.sort(left)
  T.same(left, { "job-new.json", "keep-old" })
  JOBS.prune(sys, d, 60)
  T.same(sys.ls(d), { "job-new.json" })
end)
