-- Schema v2 golden helpers (phase 3). A native run now produces v2 (stdout.json in one-shot
-- mode, run/state.json in loop mode). split() takes the v2 documents out of a snapshot,
-- replaces each with the v1 document api.lua would serve for it (lib/jiospidown/v1.lua), so the
-- rest of the snapshot is compared with the v1 golden files as before, and returns the v2
-- documents with the run's temp dirs written as $BASE / $RUN for the v2 golden files.
local M = {}
local T = require "t"
local json = require "luci.jsonc"

M.V2FILES = { "stdout.json", "run/state.json" }
M.DIR = "tests/golden/airtel-v2"

local function replace(s, from, to)
  local out, i = {}, 1
  while true do
    local a, b = s:find(from, i, true)
    if not a then break end
    out[#out + 1] = s:sub(i, a - 1); out[#out + 1] = to; i = b + 1
  end
  out[#out + 1] = s:sub(i)
  return table.concat(out)
end

function M.untemp(s, r)
  for _, p in ipairs({ { r.base, "$BASE" }, { r.run, "$RUN" } }) do
    s = replace(s, p[1], p[2]); s = replace(s, (p[1]:gsub("/", "\\/")), p[2])
  end
  return s
end

function M.split(snap, r)
  local V1 = require "jiospidown.v1"
  local v2 = {}
  for _, k in ipairs(M.V2FILES) do
    if snap[k] then
      v2[k] = M.untemp(snap[k], r)
      snap[k] = json.stringify(V1.from_v2(json.parse(snap[k])))
    end
  end
  return v2
end

-- the doctor report for a fixture (tests/harness/doctor.lua in replay), temp dirs untemped
function M.doctor(fixture, env)
  local tmp = T.tmpdir()
  local r = { base = tmp .. "/base", run = tmp .. "/run" }
  os.execute("mkdir -p " .. r.base .. "/data " .. r.run)
  os.execute("cp -R '" .. fixture .. "'/data/. " .. r.base .. "/data/ 2>/dev/null; cp -R '" .. fixture .. "'/run/. " .. r.run .. "/ 2>/dev/null")
  local e = { "JIOSPIDOWN_REPLAY='" .. fixture .. "'", "JIOSPIDOWN_BASE=" .. r.base, "JIOSPIDOWN_RUN=" .. r.run, "TZ=IST-5:30" }
  for k, v in pairs(env or {}) do e[#e + 1] = k .. "='" .. v .. "'" end
  local out = T.sh("env " .. table.concat(e, " ") .. " lua " .. T.ROOT .. "/tests/harness/doctor.lua 2>" .. tmp .. "/err")
  local err = T.readf(tmp .. "/err") or ""
  os.execute("rm -rf " .. tmp)
  return M.untemp(out, r), err
end

return M
