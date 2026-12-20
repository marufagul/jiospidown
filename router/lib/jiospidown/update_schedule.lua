-- jiospidown/update_schedule: lightweight collector-resident auto-update scheduler.
-- Keeps changelog parsing and installer code out of resident RAM until needed.
local M = {
  FIRST_MIN = 600,     -- 10 min after boot
  FIRST_MAX = 1200,    -- 20 min after boot (jittered)
  EVERY = 21600,       -- check every 6 h
  RETRY = 3600,        -- retry errors after 1 h
  SANE = 1700000000,   -- wait until NTP sets wall clock
}

-- parse strict X.Y.Z semver into { major, minor, patch }
function M.ver(s)
  if type(s) ~= "string" then return nil end
  local a, b, c = s:match("^%s*(%d+)%.(%d+)%.(%d+)%s*$")
  if not c then return nil end
  return { tonumber(a), tonumber(b), tonumber(c) }
end

-- compare X.Y.Z versions: -1 (a < b), 0 (equal), 1 (a > b), nil if invalid
function M.vcmp(a, b)
  local pa, pb = M.ver(a), M.ver(b)
  if not pa or not pb then return nil end
  for i = 1, 3 do
    if pa[i] < pb[i] then return -1 end
    if pa[i] > pb[i] then return 1 end
  end
  return 0
end

-- decide whether a background update check should fire now
function M.due(st, now, enabled, pid)
  if enabled == false then return false end
  if not now or now < M.SANE then return false end
  st = st or {}
  if not st.first_at then
    local span = M.FIRST_MAX - M.FIRST_MIN
    local jit = ((now + (pid or 0) * 37) % (span + 1))
    st.first_at = now + M.FIRST_MIN + jit
    return false
  end
  if not st.tried then
    return now >= st.first_at
  end
  -- handle NTP clock step backwards cleanly
  if st.tried > now + 300 then
    st.tried = now
    return false
  end
  local wait = st.status == "error" and M.RETRY or M.EVERY
  return (now - st.tried) >= wait
end

return M
