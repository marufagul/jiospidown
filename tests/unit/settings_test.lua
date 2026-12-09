-- lib/jiospidown/settings.lua: one contract, three adapters (memory, file, uci). The UCI adapter
-- runs the real `uci` on a temporary /etc/config (tests/lib/sandbox.lua). Plus where(): the one
-- decision between /etc/config/jiospidown and jiospidown.conf (an empty UCI file next to a
-- jiospidown.conf must not split readers and writers).
local T = ...
local S = require "jiospidown.settings"
local SB = require "sandbox"

local START = table.concat({
  "# jiospidown settings",
  "config jiospidown 'main'",
  "\toption data_dir '/srv/jiospidown'",
  "\toption empty ''",
  "",
  "# the destinations",
  "config sink",
  "\toption id 'b'",
  "\toption type 'webhook'",
  "",
  "config server 'server'",
  "\toption port '9080'",
  "\tlist listen 'lan'",
  "",
}, "\n")

-- each adapter: open(text) -> st, reopen() -> st (a fresh read after commit), comments kept?
local ADAPTERS = {
  { name = "memory", comments = true, make = function()
      local cur
      return function(text) cur = S.load(nil, { backend = "memory", text = text }); return cur end,
             function() cur = S.load(nil, { backend = "memory", text = S.render(cur) }); return cur end, function() return S.render(cur) end
    end },
  { name = "file", comments = true, make = function()
      local d = T.tmpdir()
      return function(text) T.writef(d .. "/jiospidown.conf", text); return S.load(d, { backend = "file" }) end,
             function() return S.load(d, { backend = "file" }) end, function() return T.readf(d .. "/jiospidown.conf") end
    end },
  { name = "uci", comments = false, make = function()
      local sb = SB.new(T, { pm = false })
      return function(text) T.writef(sb.root .. "/etc/config/jiospidown", text); return S.load(nil, { sys = sb.sys, backend = "uci" }) end,
             function() return S.load(nil, { sys = sb.sys, backend = "uci" }) end, function() return T.readf(sb.root .. "/etc/config/jiospidown") end,
             function() sb:close() end
    end },
}

for _, A in ipairs(ADAPTERS) do
  T.test("settings (" .. A.name .. "): read, set, put, delete, drop/add, commit", function()
    local open, reopen, raw, close = A.make()
    local st = open(START)
    T.eq(st.src, A.name)
    -- reading
    T.eq(S.get(st, "main", "data_dir"), "/srv/jiospidown")
    T.eq(S.get(st, "main", "empty"), nil, "an empty value reads as unset")
    T.same(S.list(st, "server", "listen"), { "lan" })
    local sinks = S.sections(st, "sink")
    T.eq(#sinks, 1); T.eq(sinks[1].key, "@sink[0]"); T.eq(sinks[1].o.id, "b")
    T.eq(S.section(st, "server").o.port, "9080")
    T.eq(S.setup_state(st), "complete", "no setup section: an install from before setup")
    -- writing
    S.set(st, "main", "jiospidown", "data_dir", "/mnt/usb/jiospidown")
    S.set(st, "server", "server", "port", 9081)
    S.set(st, "server", "server", "listen", { "lan", "guest" })
    S.set(st, "features", "features", "per_device_domains", true)
    S.set(st, "setup", "setup", "state", "bogus")
    S.put(st, "b", "sink", { id = "b", type = "webhook", level = "devices" }, sinks[1].key, { "id", "type", "level" })
    S.add(st, "interface", nil, { name = "wan", role = "wan" })
    S.add(st, "interface", nil, { name = "br-lan", role = "lan" })
    T.ok(S.commit(st))
    local r = reopen()
    T.eq(S.get(r, "main", "data_dir"), "/mnt/usb/jiospidown")
    T.eq(S.get(r, "server", "port"), "9081")
    T.same(S.list(r, "server", "listen"), { "lan", "guest" })
    T.eq(S.get(r, "features", "per_device_domains"), "1")
    T.eq(S.setup_state(r), "new", "an unknown setup state reads as new")
    T.eq(#S.sections(r, "sink"), 1); T.eq(S.section(r, "b").o.level, "devices")
    T.eq(#S.sections(r, "interface"), 2); T.eq(S.sections(r, "interface")[2].o.name, "br-lan")
    if A.comments then
      local text = raw()
      T.match(text, "^# jiospidown settings\n"); T.match(text, "# the destinations\n")
      T.match(text, "config sink 'b'\n\toption id 'b'\n\toption type 'webhook'\n\toption level 'devices'\n")
    end
    -- delete an option, a section, then every section of a type
    S.set(r, "server", "server", "listen", nil)
    S.delete(r, "b")
    S.drop(r, "interface")
    S.add(r, "interface", nil, { name = "eth1", role = "wan", primary = "1" })
    T.ok(S.commit(r))
    local r2 = reopen()
    T.same(S.list(r2, "server", "listen"), {})
    T.eq(S.section(r2, "b"), nil)
    T.eq(#S.sections(r2, "interface"), 1); T.eq(S.sections(r2, "interface")[1].o.primary, "1")
    T.eq(S.get(r2, "server", "port"), "9081", "the rest stays")
    -- refused: a quote or a line break in a value, a bad option name
    T.ok(not pcall(S.set, r2, "main", "jiospidown", "x", "it's"))
    T.ok(not pcall(S.set, r2, "main", "jiospidown", "x", "a\nb"))
    T.ok(not pcall(S.set, r2, "main", "jiospidown", "x-y", "1"))
    if close then close() end
  end)
end

T.test("settings: commit keeps a backup of the old file", function()
  local d = T.tmpdir()
  T.writef(d .. "/jiospidown.conf", START)
  local st = S.load(d, { backend = "file" })
  S.set(st, "main", "jiospidown", "config_version", "1")
  T.ok(S.commit(st, d .. "/backup", "v0"))
  T.eq(T.readf(d .. "/backup/jiospidown.conf.v0"), START)
  T.match(T.readf(d .. "/jiospidown.conf"), "\toption config_version '1'\n")
end)

T.test("settings: where() picks UCI or jiospidown.conf once (an empty UCI file does not split them)", function()
  local files = {}
  local fake = { readf = function(p) return files[p] end, exists = function(p) return files[p] ~= nil end }
  T.eq((S.where("/b", fake)), "file", "no /etc/config/jiospidown")
  files["/etc/config/jiospidown"] = "config jiospidown 'main'\n"
  T.eq((S.where("/b", fake)), "uci")
  files["/b/jiospidown.conf"] = "config jiospidown 'main'\n"
  T.eq((S.where("/b", fake)), "uci", "UCI with content wins")
  files["/etc/config/jiospidown"] = "\n"
  T.eq((S.where("/b", fake)), "file", "empty UCI file and a jiospidown.conf: the file")
  files["/b/jiospidown.conf"] = nil
  local src, path = S.where("/b", fake)
  T.eq(src, "uci"); T.eq(path, "/etc/config/jiospidown")
end)

T.test("settings: an empty /etc/config/jiospidown is one store for every reader and writer (bug 4)", function()
  local sb = SB.new(T, { pm = false })
  T.writef(sb.root .. "/etc/config/jiospidown", "")
  local C = require "jiospidown.remote.common"
  local E = C.env({ sys = sb.sys, cfg = sb.cfg, base = sb.root .. "/base", run = sb.run })
  C.set(E, "tailscale", { owner = "jiospidown" })
  T.eq(C.section(E, "tailscale").owner, "jiospidown", "remote reads what it wrote")
  local st = S.load(sb.root .. "/base", { sys = sb.sys })
  T.eq(st.src, "uci"); T.eq(S.get(st, "tailscale", "owner"), "jiospidown", "settings reads it from the same place")
  sb:close()
end)
