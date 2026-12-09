-- Replay runner helpers. Runs jiospidownd.lua in replay mode with a frozen clock and snapshots
-- the produced files / stdout.
local M = {}
local T = require "t"

M.TZ = "IST-5:30"
M.LOOP_TICKS = 9

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local function prepare(fixture, mode)
  local tmp = T.tmpdir()
  local base, run = tmp .. "/base", tmp .. "/run"
  os.execute("mkdir -p " .. base .. "/data " .. run)
  os.execute("cp -R " .. q(fixture) .. "/data/. " .. base .. "/data/ 2>/dev/null")
  os.execute("cp -R " .. q(fixture) .. "/run/. " .. run .. "/ 2>/dev/null")
  if mode == "loop" then T.writef(run .. "/viewer", "") end
  return tmp, base, run
end

function M.run(kind, mode, fixture, opts)
  opts = opts or {}
  local tmp, base, run = prepare(fixture, mode)
  if opts.setup then opts.setup(base, run) end
  local env = { "TZ=" .. M.TZ }
  local cmd
  env[#env + 1] = "JIOSPIDOWN_REPLAY=" .. q(fixture)
  env[#env + 1] = "JIOSPIDOWN_BASE=" .. base
  env[#env + 1] = "JIOSPIDOWN_RUN=" .. run
  env[#env + 1] = "JIOSPIDOWN_REPLAY_TRACE=" .. tmp .. "/trace"
  env[#env + 1] = mode == "oneshot" and "JIOSPIDOWN_ONESHOT=1" or ("JIOSPIDOWN_TICKS=" .. M.LOOP_TICKS)
  cmd = "lua " .. (opts.src or (T.ROOT .. "/router/jiospidownd.lua"))
  for k, v in pairs(opts.env or {}) do env[#env + 1] = k .. "=" .. q(v) end
  local full = "cd " .. tmp .. " && env " .. table.concat(env, " ") .. " " .. cmd .. " > " .. tmp .. "/stdout 2> " .. tmp .. "/stderr"
  local rc = os.execute(full)
  return { tmp = tmp, base = base, run = run, rc = rc, stderr = T.readf(tmp .. "/stderr") or "", trace = T.readf(tmp .. "/trace") or "" }
end

function M.snapshot(r)
  local s = {}
  local out = T.readf(r.tmp .. "/stdout") or ""
  if out ~= "" then s["stdout.json"] = out end
  local ex = {}
  for line in r.trace:gmatch("[^\n]+") do if line:match("^exec ") then ex[#ex + 1] = line end end
  if #ex > 0 then s["exec.log"] = table.concat(ex, "\n") .. "\n" end
  for _, top in ipairs({ "base", "run" }) do
    local root = r[top]
    for rel in T.sh("cd " .. root .. " && find . -type f | sort"):gmatch("[^\n]+") do
      rel = rel:gsub("^%./", "")
      s[top .. "/" .. rel] = T.readf(root .. "/" .. rel)
    end
  end
  return s
end

function M.cleanup(r) if r and r.tmp and r.tmp:match("^/tmp/jiospidown%-test%.") then os.execute("rm -rf " .. r.tmp) end end
function M.load(dir)
  local s = {}
  for rel in T.sh("cd " .. q(dir) .. " 2>/dev/null && find . -type f | sort"):gmatch("[^\n]+") do
    rel = rel:gsub("^%./", "")
    s[rel] = T.readf(dir .. "/" .. rel)
  end
  return s
end

return M
