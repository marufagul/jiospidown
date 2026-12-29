-- ident: this router's id, the label of its rows in cloud sync (plan 6.2 `router_id`, 17.5).
-- From the config (UCI `jiospidown.main.router_id`, jiospidown.conf, or the profile: a vendor
-- profile may pin one, the id its existing Turso rows get in the layout 2 upgrade). When none
-- is set, a random 8-hex-digit id is made once and kept in /etc/jiospidown/router-id (package
-- installs; kept across sysupgrade) or <data_dir>/router-id (tarball installs).
-- Public: router_id(cfg) -> id;  valid(id) -> bool;  file(cfg) -> where a made id is kept
local sys = require "jiospidown.sys"

local M = {}

function M.valid(id) return type(id) == "string" and #id >= 1 and #id <= 64 and id:match("^[%w%._%-]+$") ~= nil end

function M.file(cfg)
  if sys.exists("/etc/config/jiospidown") or sys.stat("/etc/jiospidown") then return "/etc/jiospidown/router-id" end
  return cfg.data_dir .. "/router-id"
end

function M.router_id(cfg)
  if M.valid(cfg.router_id) then return cfg.router_id end
  local f = M.file(cfg)
  local id = (sys.readf(f) or ""):match("^%s*([%w%._%-]+)")
  if not M.valid(id) then
    local r = sys.readf("/proc/sys/kernel/random/uuid") or ""
    id = r:gsub("[^%x]", ""):sub(1, 8)
    if #id < 8 then
      local v = math.floor(sys.now() * 1000) % 4294967296
      local hi = math.floor(v / 65536)
      id = string.format("%04x%04x", hi, v - hi * 65536)
    end
    sys.writef(f, id .. "\n")
  end
  cfg.router_id = id
  return id
end

return M
