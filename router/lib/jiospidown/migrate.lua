-- migrate: config versions (plan 16.8). `jiospidown.main.config_version` is an integer; STEPS[n]
-- brings a version n-1 config to version n. jiospidownd runs run() at start (never in replay or
-- one-shot mode); the CLI runs it before `jiospidown setup`.
--
-- Version 1 (phase 7): setup exists. A config without a `config setup` section comes from an
-- install made before setup existed (a vendor tarball, an early package): it is marked
-- complete, so that install never sees the wizard, and keeps its key. A key that phase 6 left in
-- <data_dir>/key moves to server.key_file when the config names one (package installs).
--
-- A config newer than this code (a downgrade) is not rewritten: run() reports "newer" and
-- jiospidown runs with it as it is (jiospidownd raises a health item).
--
-- Edits go through settings.lua (uci set, or one option at a time in jiospidown.conf), so comments
-- and everything else in the file stay. The old file is copied to the backup directory first.
--
-- Not versioned: a router that still syncs from <data>/turso.env (plan 17.7) gets the same
-- destination written into its settings as the libsql sink "turso" at level full (what it sent
-- before; the token stays in turso.env). Runs on every start once setup is complete (ctx.cfg).
--
--   CURRENT                      the version this code writes
--   run(base, ctx) -> result     ctx = { data_dir, key_file, now, backup_dir, web_group, cfg }
--     result = { from, to, status = "current" | "migrated" | "newer" | "failed", notes = {}, why }
--   STEPS[n](st, ctx, notes)     st: the settings (settings.lua), changed with S.set
local sys = require "jiospidown.sys"
local S = require "jiospidown.settings"
local M = {}

M.CURRENT = 1

M.STEPS = {
  [1] = function(st, ctx, notes)
    if not S.section(st, "setup") then
      S.set(st, "setup", "setup", "state", "complete")
      S.set(st, "setup", "setup", "completed", tostring(ctx.now or sys.time()))
      S.set(st, "setup", "setup", "wizard_version", "0")   -- 0: done before the wizard existed
      notes[#notes + 1] = "setup marked complete (install from before the setup wizard)"
    end
    -- the key: phase 6 kept it in <data_dir>/key; a package config names /etc/jiospidown/key
    local kf = ctx.key_file
    if kf and ctx.data_dir and kf ~= ctx.data_dir .. "/key" and not sys.exists(kf) then
      local k = sys.readf(ctx.data_dir .. "/key")
      if k and k:match("%S") and sys.writef_private(kf, k) then
        if ctx.web_group then sys.exec("chgrp " .. ctx.web_group .. " '" .. kf .. "' && chmod 640 '" .. kf .. "'") end
        notes[#notes + 1] = "access key moved to " .. kf
      end
    end
  end,
}

-- turso.env -> the sink "turso" (sync/sinks.lua migrate), once setup is complete
local function turso_env(ctx, notes)
  local cfg = ctx.cfg
  if not cfg or not require("jiospidown.config").setup_complete(cfg) then return end
  local SK = require "jiospidown.sync.sinks"
  local ok, list = pcall(SK.list, cfg)
  for _, s in ipairs(ok and list or {}) do
    if s.legacy then
      local okm, r = pcall(SK.migrate, cfg)
      if okm and r and r.done then notes[#notes + 1] = "turso.env moved to the " .. (r.where == "uci" and "UCI config" or "jiospidown.conf") .. " as the sink 'turso' (level full)" end
    end
  end
end

function M.run(base, ctx)
  ctx = ctx or {}
  local st = S.load(base)
  local v = tonumber(S.get(st, "main", "config_version") or "") or 0
  local res = { from = v, to = v, notes = {} }
  if v > M.CURRENT then res.status = "newer"; return res end
  if v == M.CURRENT then res.status = "current"; turso_env(ctx, res.notes); return res end
  local ok, err = pcall(function()
    for n = v + 1, M.CURRENT do M.STEPS[n](st, ctx, res.notes) end
    S.set(st, "main", "jiospidown", "config_version", tostring(M.CURRENT))
  end)
  if not ok then res.status = "failed"; res.why = tostring(err); return res end
  local okc, why = S.commit(st, ctx.backup_dir, "v" .. v)
  if not okc then res.status = "failed"; res.why = why; return res end
  res.to, res.status = M.CURRENT, "migrated"
  turso_env(ctx, res.notes)
  return res
end

return M
