-- actions: the dashboard's write actions, one implementation for both ways they run (plan section 10).
--
--   * Tarball installs (and a package with server.user root): api.lua is root and calls these
--     handlers itself, in the request.
--   * Package installs: api.lua runs as the unprivileged user `jiospidown`. It only queues a request
--     in the command spool (spool.lua, which checks the action against its fixed list and every
--     argument against its kind); the root collector (jiospidownd.lua) runs the same handler on its
--     next cycle and api.lua reads the outcome back.
--
-- Which of the two runs it is commands.lua's business: this module declares the actions
-- (COMMANDS, with their argument kinds) and their handlers. Arguments arrive already validated
-- (commands.validate) on either path. No argument reaches a shell except values of fixed shapes
-- (a MAC, an IPv4 address inside the LAN, fixed words); the interface names in command lines
-- come from the router's own config. A handler returns the API's answer body.
--
--   COMMANDS, KINDS           the dashboard's actions and argument kinds (commands.lua)
--   handlers(ctx) / new(ctx) -> handlers      ctx = { cfg, base, data, run, scriptenv, probe }
--     cfg        the effective config (lan, lan4, run_dir, data_dir, base)
--     base/data/run  directories (default from cfg)
--     scriptenv  prefix for helper scripts (jiospidownd's SCRIPTENV)
--     probe(domain) -> the probe object the collector chose for "fw", "wifi", "adblock"
--                (default: runtime.lua rt:probe, which reads <run>/doctor.json as api.lua does)
--     fw, wifi, adblock   probe objects, used instead of probe(domain) when given
--   handlers[action](args) -> answer body | nil, error
--
-- Handlers that change names, blocks or the ad blocker write <run>/reload, so jiospidownd re-reads
-- them at the end of the cycle (its existing reload()).
local sys = require "jiospidown.sys"
local M = {}

-- argument kinds of the dashboard's actions (commands.lua has the shared ones: mac, ip4, bool, num)
M.KINDS = {}
local K = M.KINDS
function K.name(v)   -- a device name; empty clears it (no control chars, <, > or ")
  if v == nil then v = "" end
  if type(v) ~= "string" and type(v) ~= "number" then return nil, "name" end
  return (tostring(v):gsub("[%c<>\"]", ""):sub(1, 40))
end
function K.room(v)   -- a Wi-Fi coverage room name
  local n = tostring(v or ""):gsub("[%c<>\"]", ""):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 32)
  if n == "" then return nil, "room" end
  return n
end
function K.domain(v)
  local d = type(v) == "string" and v:lower():gsub("^%s+", ""):gsub("%s+$", "") or ""
  if #d > 253 or not d:match("^[a-z0-9][a-z0-9%.%-_]*$") then return nil, "domain" end
  return d
end
function K.band(v)
  v = tostring(v or "")
  if v == "2.4" or v == "5" or v == "6" then return v end
  return nil, "band"
end
local DEVTYPES = { [""] = true, phone = true, laptop = true, pc = true, tablet = true, tv = true,
  stb = true, iot = true, camera = true, printer = true, console = true, gw = true }
function K.devtype(v)  -- a custom device category/icon override; "" clears it
  if v == nil then return "" end
  if type(v) ~= "string" then return nil, "kind" end
  local k = v:lower():gsub("^%s+", ""):gsub("%s+$", "")
  if DEVTYPES[k] then return k end
  return nil, "kind"
end
-- Settings switches: { per_device_domains = true } (config.FEATURES: name -> Lua type)
function K.features(v)
  if type(v) ~= "table" then return nil, "features" end
  local F, o, n = require("jiospidown.config").FEATURES, {}, 0
  for k, x in pairs(v) do
    if type(k) ~= "string" or not F[k] then return nil, "unknown feature " .. tostring(k):gsub("[^%w_]", ""):sub(1, 40) end
    if type(x) ~= F[k] then return nil, k .. " must be a " .. F[k] end
    o[k] = x; n = n + 1
  end
  if n == 0 then return nil, "no feature given" end
  return o
end

-- plan section 10: block, unblock, kick, capture, ad block on/off/update/allow, rename, settings.
-- A trailing "?" makes an argument optional; arguments not listed are dropped.
M.COMMANDS = {
  block = { args = { mac = "mac" } },
  unblock = { args = { mac = "mac" } },
  kick = { args = { mac = "mac" } },
  wake = { args = { mac = "mac" } },
  rename = { args = { mac = "mac", name = "name?", kind = "devtype?" } },
  capture = { args = { mac = "mac", ip = "ip4" } },
  adblock = { args = { on = "bool" } },
  adblock_update = { args = {} },
  adblock_allow = { args = { domain = "domain", allow = "bool?" } },
  wifi_save = { args = { room = "room", band = "band?", sig = "num?", link = "num?", rt = "num?", dev = "mac?", only = "bool?" } },
  wifi_rename = { args = { room = "room", name = "room" } },
  wifi_del = { args = { room = "room" } },
  reload = { args = {} },
  features = { args = { set = "features" } },
}

local ADGUARD = "the ad blocker is managed by AdGuard Home"

function M.new(ctx)
  local cfg = ctx.cfg or {}
  local BASE = ctx.base or cfg.base or "."
  local DATA = ctx.data or cfg.data_dir or (BASE .. "/data")
  local RUN = ctx.run or cfg.run_dir or "/tmp/jiospidown"
  local json = sys.json
  local lazy
  local function probe(dom)
    if ctx[dom] then return ctx[dom] end
    if ctx.probe then local p = ctx.probe(dom); if p then return p end end
    lazy = lazy or require("jiospidown.runtime").open(BASE, { cfg = cfg })
    return lazy:probe(dom)
  end
  local function loadjson(p) return sys.loadjson(p, {}) end
  local function touch() sys.writef(RUN .. "/reload", "1") end

  local H = {}

  function H.block(a)
    local b = loadjson(DATA .. "/blocked.json")
    b[a.mac] = true
    probe("fw"):block(a.mac)
    -- kick it off Wi-Fi so flows already in the hardware fast path are dropped too
    probe("wifi"):kick(a.mac)
    sys.writef(DATA .. "/blocked.json", json.stringify(b)); touch()
    return { ok = true, blocked = true }
  end

  function H.unblock(a)
    local b = loadjson(DATA .. "/blocked.json")
    b[a.mac] = nil
    probe("fw"):unblock(a.mac)
    sys.writef(DATA .. "/blocked.json", json.stringify(b)); touch()
    return { ok = true, blocked = false }
  end

  function H.kick(a) probe("wifi"):kick(a.mac); return { ok = true, kicked = true } end
  function H.wake(a)
    local WOL = require "jiospidown.analytics.wol"
    return WOL.send(a.mac, { lan = cfg.lan or "br-lan" })
  end

  function H.rename(a)
    local names = loadjson(DATA .. "/names.json")
    local name = a.name or ""
    if name == "" then names[a.mac] = nil else names[a.mac] = name end
    sys.writef(DATA .. "/names.json", json.stringify(names))
    local res = { ok = true, name = name }
    if a.kind ~= nil then
      local dts = loadjson(DATA .. "/devtypes.json")
      if a.kind == "" then dts[a.mac] = nil else dts[a.mac] = a.kind end
      sys.writef(DATA .. "/devtypes.json", json.stringify(dts))
      res.kind = a.kind
    end
    touch()
    return res
  end

  -- 30 s of the device's traffic into <run>/cap-<mac>.pcap (op=pcap serves it)
  function H.capture(a)
    if not require("jiospidown.config").in_lan(cfg, a.ip) then return nil, "ip" end
    if not cfg.lan or not tostring(cfg.lan):match("^[%w%.%-_@]+$") then return nil, "no_lan" end
    local id = a.mac:gsub(":", "")
    local f = RUN .. "/cap-" .. id .. ".pcap"
    sys.exec("rm -f " .. RUN .. "/cap-*.pcap; (tcpdump -i " .. cfg.lan .. " -s 256 -c 30000 -U -w " .. f .. " host " .. a.ip ..
               " >/dev/null 2>&1 & P=$!; sleep 30; kill $P 2>/dev/null) </dev/null >/dev/null 2>&1 &")
    return { ok = true, ready_in = 31, file = "cap-" .. id .. ".pcap" }
  end

  function H.adblock(a)
    local ab = probe("adblock")
    if ab.read_only then return nil, ADGUARD end
    ab:set(a.on); touch()
    return { ok = true, on = a.on }
  end

  function H.adblock_update()
    local ab = probe("adblock")
    if ab.read_only then return nil, ADGUARD end
    ab:update()
    return { ok = true }
  end

  function H.adblock_allow(a)
    local ab = probe("adblock")
    if ab.read_only then return nil, ADGUARD end
    if not ab:allow(a.domain, a.allow ~= false) then return nil, "domain" end
    return { ok = true, allowed = a.allow ~= false }
  end

  -- Wi-Fi coverage rooms (www/wifi.js)
  local function rooms()
    local W = loadjson(DATA .. "/wifi.json"); if type(W.rooms) ~= "table" then W.rooms = {} end
    return W
  end
  local function find(W, n) for i, r in ipairs(W.rooms) do if r.n == n then return i end end end
  function H.wifi_save(a)
    local W = rooms()
    if not a.only and (not a.band or not a.sig or a.sig < -100 or a.sig > -10) then return nil, "reading" end
    local i = find(W, a.room)
    if not i then
      if #W.rooms >= 16 then return nil, "16 rooms at most" end
      W.rooms[#W.rooms + 1] = { n = a.room, r = {} }; i = #W.rooms
    end
    local r = W.rooms[i]; if type(r.r) ~= "table" then r.r = {} end
    if not a.only then
      local prev = type(r.r[a.band]) == "table" and r.r[a.band] or nil
      r.r[a.band] = { sig = math.floor(a.sig + .5), link = a.link and math.floor(a.link) or nil,
                      rt = a.rt and math.floor(a.rt * 10 + .5) / 10 or nil, dev = a.dev, t = sys.time(),
                      prev_sig = prev and prev.sig or nil, prev_t = prev and prev.t or nil }
    end
    sys.writef(DATA .. "/wifi.json", json.stringify(W))
    return W
  end
  function H.wifi_rename(a)
    local W = rooms()
    local i = find(W, a.room); if not i then return nil, "room not found" end
    if a.room == a.name then return W end
    if find(W, a.name) then return nil, "room already exists" end
    W.rooms[i].n = a.name
    sys.writef(DATA .. "/wifi.json", json.stringify(W))
    return W
  end
  function H.wifi_del(a)
    local W = rooms()
    local i = find(W, a.room); if i then table.remove(W.rooms, i); sys.writef(DATA .. "/wifi.json", json.stringify(W)) end
    return W
  end

  -- Settings switches (config.FEATURES), written to UCI or jiospidown.conf
  function H.features(a)
    local CONFIG = require "jiospidown.config"
    local done = {}
    for k, v in pairs(a.set) do
      local ok, err = CONFIG.set_feature(BASE, k, v)
      if not ok then return nil, err end
      done[k] = v
    end
    touch()
    return { ok = true, features = done }
  end

  function H.reload() touch(); return { ok = true } end

  return H
end

M.handlers = M.new

return M
