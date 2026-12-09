-- lib/jiospidown/health.lua: every banner item (state.health) comes from one list of sources, in
-- one order, with ids from one list.
local T = ...
local HEALTH = require "jiospidown.health"

T.test("health: sources in order (storage, setup, remote, sync); a failing source is left out", function()
  HEALTH.register("remote", function() return { { id = "remote_missing", level = "warn", text = "r" } } end)
  HEALTH.register("setup", function() return { { id = "setup_unfinished", level = "warn", text = "s" } } end)
  local ids = {}
  for _, h in ipairs(HEALTH.items({ data_free = 1048576 })) do ids[#ids + 1] = h.id end
  T.same(ids, { "storage_full", "setup_unfinished", "remote_missing" })
  HEALTH.register("setup", function() error("boom") end)
  T.eq(HEALTH.items({})[1].id, "remote_missing")
  T.ok(not pcall(HEALTH.register, "nope", function() end), "only the listed sources")
  HEALTH.register("setup", function() return {} end); HEALTH.register("remote", function() return {} end)
  T.same(HEALTH.items({ data_free = 200 * 1048576 }), {})
end)

T.test("health: storage_full under 5 MB free where history is kept", function()
  local ST = require "jiospidown.store"
  T.same(ST.health({ data_free = ST.FULL_BYTES }), {})
  local h = ST.health({ data_free = 3 * 1048576 })
  T.eq(h[1].id, "storage_full"); T.match(h[1].text, "3%.0 MB"); T.match(h[1].fix, "Settings → Storage")
  T.same(ST.health(), {}, "no figure: no item")
end)

-- every id a source can raise is in health.IDS, and every listed id is raised somewhere
T.test("health: one list of ids", function()
  local files = { "router/lib/jiospidown/store.lua", "router/lib/jiospidown/setupd.lua", "router/lib/jiospidown/remote/handlers.lua", "router/lib/jiospidown/sync/queue.lua" }
  local found = {}
  for _, f in ipairs(files) do
    local src = T.readf(T.ROOT .. "/" .. f)
    local body = src:match("function M%.health.-\nend\n") or src:match("function M%.health_items.-\nend\n")
    T.ok(body, f)
    for id in body:gmatch('id = "([%w_]+)"') do found[id] = true end
    for id in body:gmatch('add%("([%w_]+)",') do found[id] = true end
    if body:find('add("lost_" ..', 1, true) then found["lost_*"] = true end
  end
  for id in pairs(found) do T.ok(HEALTH.IDS[id], "listed: " .. id) end
  for id in pairs(HEALTH.IDS) do T.ok(found[id], "raised: " .. id) end
  T.ok(HEALTH.known("lost_dns_log")); T.ok(not HEALTH.known("bogus"))
end)
