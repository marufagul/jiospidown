-- probes/distro_id: parses single- and double-quoted /etc/openwrt_release + fork markers.
local sys = require "jiospidown.sys"
local M = {}

function M.parse_kv(text)
  local out = {}
  for line in (text or ""):gmatch("[^\r\n]+") do
    local k, v = line:match("^%s*([A-Z0-9_]+)%s*=%s*(.-)%s*$")
    if k and v then
      v = v:match('^"(.*)"$') or v:match("^'(.*)'$") or v
      out[k] = v
    end
  end
  return out
end

function M.identify_fork(ow, osr, has_gl, has_turris, feeds)
  local id = (ow.DISTRIB_ID or osr.ID or "openwrt"):lower()
  local desc = (ow.DISTRIB_DESCRIPTION or osr.PRETTY_NAME or ""):lower()
  local f = tostring(feeds or ""):lower()
  if has_gl or id:find("glinet", 1, true) or desc:find("gl.inet", 1, true) then return "glinet" end
  if has_turris or id:find("turris", 1, true) then return "turrisos" end
  if id:find("immortalwrt", 1, true) or f:find("immortalwrt", 1, true) then return "immortalwrt" end
  if id:find("istoreos", 1, true) or f:find("istoreos", 1, true) then return "istoreos" end
  if id:find("openwrt", 1, true) then return nil end
  return id ~= "" and id or nil
end

function M.probe()
  local ow = M.parse_kv(sys.readf("/etc/openwrt_release") or "")
  local osr = M.parse_kv(sys.readf("/etc/os-release") or "")
  local has_gl = sys.exists and sys.exists("/etc/glversion") or false
  local has_turris = sys.exists and sys.exists("/etc/turris-version") or false
  local feeds = sys.readf("/etc/opkg/distfeeds.conf") or sys.readf("/etc/apk/repositories.d/distfeeds.list") or ""
  local fork = M.identify_fork(ow, osr, has_gl, has_turris, feeds)
  local rel = ow.DISTRIB_RELEASE or osr.VERSION_ID or "unknown"
  local maj, min = rel:match("^(%d+)%.(%d+)")
  local eol = false
  if maj and min then
    local n = tonumber(maj) * 100 + tonumber(min)
    if n < 2305 then eol = true end
  end
  local name = ow.DISTRIB_ID or osr.NAME or "OpenWrt"
  local target = ow.DISTRIB_TARGET or osr.OPENWRT_BOARD or nil
  return {
    status = next(ow) ~= nil and "native" or (next(osr) ~= nil and "degraded" or "missing"),
    src = next(ow) ~= nil and "openwrt_release" or "os-release",
    provider = "distro_id",
    signals = {
      { key = "openwrt_release", source = "/etc/openwrt_release", weight = 0.7, present = next(ow) ~= nil },
      { key = "os_release", source = "/etc/os-release", weight = 0.3, present = next(osr) ~= nil },
    },
    subcaps = {
      id = fork or "openwrt", name = name, version = rel,
      target = target, fork = fork, eol_warn = eol,
    },
  }
end

return M
