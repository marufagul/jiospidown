-- health: the dashboard banner's items (state.health, plan 16.8), every source in one place.
--
--   register(source, fn)   fn(ctx) -> { item, ... } for one of SOURCES (replaces an earlier fn)
--   items(ctx) -> health[] the registered sources in SOURCES order; a source that fails is left out
--   IDS                    every id an item can have -> its source ("lost_*": one per doctor check
--                          that worked at setup and no longer does)
--   known(id) -> bool
--   item = { id, level = "error" | "warn" | "info", text, fix?, action?, since? }
--
-- storage (store.lua) and sync (sync/queue.lua) are registered here. setup (setupd.health, the
-- doctor report against the one saved at setup) and remote (remote/handlers.lua) are registered
-- by jiospidownd, which holds their state. ctx = { data_free = bytes free where history is kept }
-- (normalize.build).
--
-- Plan 16.8 ids not produced yet: iface_missing (needs a fallback interface, which config.load
-- does not have), iface_new (needs clients per new segment against the setup baseline),
-- dns_silent (needs the time of the last DNS line, analytics), offload_hides (coverage).
local M = {}

M.SOURCES = { "storage", "setup", "remote", "sync" }

M.IDS = {
  storage_missing = "storage", write_budget = "storage", storage_full = "storage",
  config_newer = "setup", setup_unfinished = "setup", firmware_changed = "setup", ["lost_*"] = "setup",
  clock_unset = "setup", low_memory = "setup",
  remote_missing = "remote", remote_public = "remote",
  sync_backlog = "sync",
}

function M.known(id)
  return type(id) == "string" and (M.IDS[id] ~= nil or (id:match("^lost_[%w_]+$") ~= nil))
end

local FN = {
  storage = function(ctx) return require("jiospidown.store").health(ctx) end,
  sync = function() return require("jiospidown.sync.queue").health() end,
}

function M.register(source, fn)
  local ok = false
  for _, s in ipairs(M.SOURCES) do if s == source then ok = true end end
  assert(ok, "health source " .. tostring(source))
  FN[source] = fn
end

function M.items(ctx)
  ctx = ctx or {}
  local out = {}
  for _, s in ipairs(M.SOURCES) do
    if FN[s] then
      local ok, h = pcall(FN[s], ctx)
      if ok and type(h) == "table" then for _, x in ipairs(h) do out[#out + 1] = x end end
    end
  end
  return out
end

return M
