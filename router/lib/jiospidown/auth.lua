-- auth: authentication mode, router credential checks (OpenWrt rpcd via uhttpd/ubus),
-- dashboard user/password management, and the auth_set action for Settings.
--
-- Modes in `server.auth`:
--   "router" (alias "luci")  sign in with OpenWrt system/rpcd username + password
--   "key"                    sign in with dashboard username + password (or access key)
local sys = require "jiospidown.sys"
local S = require "jiospidown.settings"
local CODE = require "jiospidown.setupcode"
local C = require "jiospidown.config"

local M = {}

M.MODES = { key = true, router = true, luci = true }

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

function M.norm_mode(v)
  if v == "luci" or v == "router" then return "router" end
  if v == "key" then return "key" end
  return nil
end

function M.valid_user(u)
  return type(u) == "string" and #u >= 1 and #u <= 32 and u:match("^[%w._@%-]+$") ~= nil
end

function M.valid_pass(p)
  return type(p) == "string" and #p >= 10 and #p <= 128 and not p:find("[^%w%p]") and not p:find("[\"';,\\]")
end

function M.read_mode(base)
  local st = S.load(base)
  local raw = S.get(st, "server", "auth")
  local mode = M.norm_mode(raw) or "key"
  local user = S.get(st, "server", "username")
  if user == "" then user = nil end
  return mode, user, st
end

function M.router_available(s)
  s = s or sys
  if s.getenv("JIOSPIDOWN_ROUTER_AUTH_TEST") == "1" then return true end
  return s.stat("/etc/config/rpcd") ~= nil and s.stat("/var/run/ubus/ubus.sock") ~= nil
end

-- Loopback JSON-RPC endpoint exposed by OpenWrt uhttpd-mod-ubus (never passes password on CLI).
function M.ubus_url(s)
  s = s or sys
  local ucfg = s.uci_show("uhttpd") or ""
  local prefix = ucfg:match("uhttpd%.main%.ubus_prefix='([^']+)'") or "/ubus"
  if prefix:sub(1, 1) ~= "/" then prefix = "/" .. prefix end
  local port
  for list in ucfg:gmatch("uhttpd%.main%.listen_http=([^\n]+)") do
    for item in list:gmatch("'([^']+)'") do
      local p = item:match("^127%.0%.0%.1:(%d+)$") or item:match("^0%.0%.0%.0:(%d+)$")
      if p then port = p; break end
    end
    if port then break end
  end
  port = port or "80"
  return "http://127.0.0.1" .. (port ~= "80" and (":" .. port) or "") .. prefix
end

local function rpc(s, url, sid, obj, method, params)
  local body = sys.json.stringify({
    jsonrpc = "2.0",
    id = 1,
    method = "call",
    params = { sid, obj, method, params or {} },
  })
  local st, raw = s.http(url, {
    body = body,
    headers = { ["Content-Type"] = "application/json" },
    timeout = 5,
  })
  if st ~= 200 or type(raw) ~= "string" then return nil, "unavailable" end
  local ok, res = pcall(sys.json.parse, raw)
  if not ok or type(res) ~= "table" or type(res.result) ~= "table" then return nil, "unavailable" end
  return res.result
end

function M.verify_router(s, username, password)
  s = s or sys
  if type(username) ~= "string" or username == "" or #username > 64 or username:find("[%c]") then
    return false, "bad_credentials"
  end
  if type(password) ~= "string" or password == "" or #password > 128 or password:find("[%c]") then
    return false, "bad_credentials"
  end
  local url = M.ubus_url(s)
  local res, err = rpc(s, url, "00000000000000000000000000000000", "session", "login", {
    username = username,
    password = password,
  })
  if not res then return nil, err or "unavailable" end
  local code, data = res[1], res[2]
  if code == 0 and type(data) == "table" and type(data.ubus_rpc_session) == "string" then
    pcall(rpc, s, url, data.ubus_rpc_session, "session", "destroy", {})
    return true
  end
  if code == 6 then return false, "bad_credentials" end
  return nil, "unavailable"
end

-- Ensure a signing secret exists in key_path (chmod 640 root:jiospidown on package installs).
function M.ensure_signing_key(key_path, s)
  s = s or sys
  local cur = (s.readf(key_path) or ""):match("%S+")
  if cur and #cur >= 16 then return cur end
  local k = CODE.hex(16)
  if not k then return nil, "no random source" end
  local dir = key_path:match("^(.*)/[^/]+$")
  if dir then s.mkdir(dir) end
  if not s.writef_private(key_path, k .. "\n") then return nil, "cannot write key file" end
  if S.load(nil, { sys = s }).src == "uci" and ("\n" .. (s.readf("/etc/group") or "")):find("\njiospidown:", 1, true) then
    s.exec("chgrp jiospidown " .. q(key_path) .. " && chmod 0640 " .. q(key_path))
  end
  return k
end

------------------------------------------------------------------ Settings command
M.KINDS = {}
function M.KINDS.auth_mode(v)
  local m = M.norm_mode(v)
  if m then return m end
  return nil, "mode"
end
function M.KINDS.auth_user(v)
  if v == "" then return "" end
  if M.valid_user(v) then return v end
  return nil, "username"
end
function M.KINDS.auth_pass(v)
  if v == "" then return "" end
  if M.valid_pass(v) then return v end
  return nil, "password"
end

M.COMMANDS = {
  auth_set = { args = { mode = "auth_mode", username = "auth_user?", password = "auth_pass?" } },
}

function M.handlers(ctx)
  local cfg = ctx.cfg or {}
  local base = ctx.base or cfg.base
  local s = ctx.sys or sys
  local function key_path() return C.key_path(cfg) end
  return {
    auth_set = function(a)
      local st = S.load(base, { sys = s })
      local kp = key_path()
      if a.mode == "router" then
        if not M.router_available(s) then return nil, "router login is not available on this firmware" end
        local k, why = M.ensure_signing_key(kp, s)
        if not k then return nil, why end
        S.set(st, "server", "server", "auth", "router")
        S.set(st, "server", "server", "username", nil)
      else
        if a.username and a.username ~= "" then
          S.set(st, "server", "server", "username", a.username)
        else
          S.set(st, "server", "server", "username", nil)
        end
        local existing = (s.readf(kp) or ""):match("%S+")
        local cur_mode = M.norm_mode(S.get(st, "server", "auth")) or "key"
        if a.password and a.password ~= "" then
          local dir = kp:match("^(.*)/[^/]+$")
          if dir then s.mkdir(dir) end
          if not s.writef_private(kp, a.password .. "\n") then return nil, "cannot write key file" end
          if st.src == "uci" and ("\n" .. (s.readf("/etc/group") or "")):find("\njiospidown:", 1, true) then
            s.exec("chgrp jiospidown " .. q(kp) .. " && chmod 0640 " .. q(kp))
          end
        elseif cur_mode == "router" or not existing then
          return nil, "password"
        end
        S.set(st, "server", "server", "auth", "key")
      end
      local ok, why = S.commit(st)
      if not ok then return nil, why end
      return { ok = true, mode = a.mode, username = a.username ~= "" and a.username or nil }
    end,
  }
end

return M
