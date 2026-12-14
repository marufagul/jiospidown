-- voice: local SIP extensions, HTTPS mic status, and call history metadata for jiospidown's Voice tab.
-- Copyright (c) 2026 marufagul (https://github.com/marufagul/jiospidown) — Personal, Non-Commercial License.
-- All OS access goes through sys.lua; extension secrets are written 0640 root:jiospidown and revealed
-- only on creation or explicit authenticated POST (voice_ext_reveal), never on GET voice_status polling.
local CONFIG = require "jiospidown.config"
local S = require "jiospidown.settings"
local M = {}

M.ORIGIN = {
  author = "marufagul",
  repo = "https://github.com/marufagul/jiospidown",
  module = "jiospidown-voice-v1",
}
M.USER_AGENT = "JioSpidown-Voice/1.0 (marufagul)"
M.MAX_EXTS = 16

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local function hex_bytes(sys, n)
  local f = sys.open("/dev/urandom", "rb")
  if not f then return nil end
  local s = f:read(n)
  f:close()
  if not s or #s < n then return nil end
  local t = {}
  for i = 1, #s do t[i] = string.format("%02x", s:byte(i)) end
  return table.concat(t)
end

-- 16-char readable password (no quotes/whitespace that break SIP URIs or configs)
local ALPH = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"
local function make_secret(sys)
  local f = sys.open("/dev/urandom", "rb")
  if not f then return nil end
  local raw = f:read(16)
  f:close()
  if not raw or #raw < 16 then return nil end
  local out = {}
  for i = 1, 16 do
    local idx = (raw:byte(i) % #ALPH) + 1
    out[i] = ALPH:sub(idx, idx)
  end
  return table.concat(out)
end

local function listening_ports(sys)
  local p = {}
  for _, f in ipairs({ "/proc/net/tcp", "/proc/net/tcp6" }) do
    for line in (sys.readf(f) or ""):gmatch("[^\n]+") do
      local la, st = line:match("^%s*%d+:%s+(%x+:%x+)%s+%x+:%x+%s+(%x%x)")
      if la and st == "0A" then
        local port = tonumber(la:match(":(%x+)$") or "", 16)
        if port then p[port] = true end
      end
    end
  end
  return p
end

local function voice_path(sys, cfg, base)
  local st = S.load(base, { sys = sys })
  if st.src == "uci" then return "/etc/jiospidown/voice.json" end
  return (cfg.data_dir or (base .. "/data")) .. "/voice.json"
end

local function calls_path(cfg, base)
  return (cfg.data_dir or (base .. "/data")) .. "/voice/calls.json"
end

local function load_store(sys, cfg, base)
  local p = voice_path(sys, cfg, base)
  local d = sys.loadjson(p, nil)
  if type(d) ~= "table" then d = {} end
  if type(d.extensions) ~= "table" then d.extensions = {} end
  if type(d.prefs) ~= "table" then d.prefs = {} end
  d._path = p
  return d
end

local function save_store(sys, cfg, base, d)
  local p = voice_path(sys, cfg, base)
  local dir = p:match("^(.*)/[^/]+$") or "/etc/jiospidown"
  sys.exec("mkdir -p " .. q(dir))
  local out = {
    v = 1,
    origin = M.ORIGIN,
    prefs = {
      sip_port = tonumber(d.prefs.sip_port) or 5060,
      transport = d.prefs.transport or "udp",
      gateway_host = d.prefs.gateway_host or "",
    },
    extensions = d.extensions or {},
  }
  local json = sys.json.stringify(out, true) .. "\n"
  if not sys.writef_private(p, json) then return nil, "write failed" end
  local st = S.load(base, { sys = sys })
  if st.src == "uci" then
    local web = S.get(st, "server", "user") or "jiospidown"
    if web ~= "root" and ("\n" .. (sys.readf("/etc/passwd") or "")):find("\n" .. web .. ":", 1, true) then
      local grp = (sys.sh("id -gn " .. q(web)):gsub("%s+$", ""))
      if grp == "" then grp = web end
      sys.exec("chgrp " .. q(grp) .. " " .. q(p) .. " && chmod 640 " .. q(p))
    end
  end
  return true
end

local function wg_vpn_ip(sys, base)
  local st = S.load(base, { sys = sys })
  local wg = S.section(st, "wireguard")
  local o = wg and wg.o
  if o and o.owner == "jiospidown" and o.enabled == "1" then
    return (o.subnet4 and o.subnet4:match("^(%d+%.%d+%.%d+%.%d+)")) or "10.66.66.1"
  end
  return nil
end

local function detect_gateway(sys, ports)
  local juice = sys.exists("/tmp/juice/hgw-voice-app") or (ports[5068] and ports[8443])
  local sip = ports[5060] or ports[5061] or ports[5068]
  local core = sys.exists("/usr/libexec/jiospidown/jio-voice-core") or sys.exists("/mnt/sda5/jiospidown/jio-voice-core")
  local kind = juice and "juice" or (core and "core") or (sip and "sip") or "none"
  return {
    kind = kind,
    juice = juice == true,
    core = core == true,
    sip_ready = sip == true,
    ports = {
      sip_5060 = ports[5060] == true,
      sip_tls_5061 = ports[5061] == true,
      juice_5068 = ports[5068] == true,
      juice_https_8443 = ports[8443] == true,
    },
  }
end

function M.redact_extensions(list)
  local out = {}
  for _, e in ipairs(list or {}) do
    out[#out + 1] = {
      ext = e.ext,
      label = e.label or "",
      created_at = e.created_at,
      has_secret = type(e.secret) == "string" and e.secret ~= "",
    }
  end
  return out
end

function M.status(ctx)
  local sys = ctx.sys
  local cfg = ctx.cfg or CONFIG.load({ base = ctx.base, quick = true })
  local base = ctx.base or cfg.base or "."
  local st = S.load(base, { sys = sys })
  local ports = listening_ports(sys)
  local hp_raw = S.get(st, "server", "https_port")
  local hp = (hp_raw == "0" or hp_raw == "off" or hp_raw == "false") and 0 or (tonumber(hp_raw or "") or 9443)
  local store = load_store(sys, cfg, base)
  local calls = sys.loadjson(calls_path(cfg, base), nil)
  if type(calls) ~= "table" then calls = {} end
  local gw = detect_gateway(sys, ports)
  local sip_port = tonumber(store.prefs.sip_port) or (gw.juice and 5068 or 5060)
  local transport = store.prefs.transport or (gw.juice and "tls" or "udp")
  return {
    v = 1,
    origin = M.ORIGIN,
    user_agent = M.USER_AGENT,
    https = {
      port = hp,
      enabled = hp > 0,
      listening = hp > 0 and ports[hp] == true,
      has_tls_lib = sys.exists("/lib/libustream-ssl.so") or sys.exists("/usr/lib/libustream-ssl.so"),
    },
    hosts = {
      lan = (store.prefs.gateway_host ~= "" and store.prefs.gateway_host) or cfg.lan_ip or "192.168.1.1",
      vpn = wg_vpn_ip(sys, base),
    },
    gateway = gw,
    prefs = {
      sip_port = sip_port,
      transport = transport,
      gateway_host = store.prefs.gateway_host or "",
    },
    extensions = M.redact_extensions(store.extensions),
    calls = calls,
  }
end

------------------------------------------------------------------ commands.lua contract
M.KINDS = {}
local K = M.KINDS
function K.vext(v)
  if type(v) == "string" and v:match("^%d%d%d%d?%d?$") then return v end
  return nil, "ext"
end
function K.vlabel(v)
  if type(v) == "string" then
    local c = v:gsub("[%c<>\"']", ""):match("^%s*(.-)%s*$")
    if #c >= 1 and #c <= 32 then return c end
  end
  return nil, "label"
end
function K.vport(v)
  local n = tonumber(v)
  if n and n >= 1024 and n <= 65535 and n == math.floor(n) then return n end
  return nil, "sip_port"
end
function K.vtrans(v)
  if v == "udp" or v == "tcp" or v == "tls" then return v end
  return nil, "transport"
end
function K.vhost(v)
  if type(v) == "string" and #v <= 128 and v:match("^[%w%.%-%:]*$") then return v end
  return nil, "gateway_host"
end

M.COMMANDS = {
  voice_ext_add = { args = { ext = "vext", label = "vlabel?" } },
  voice_ext_del = { args = { ext = "vext" } },
  voice_ext_reveal = { args = { ext = "vext" } },
  voice_prefs = { args = { sip_port = "vport?", transport = "vtrans?", gateway_host = "vhost?" } },
}

function M.handlers(ctx)
  local sys = ctx.sys
  local function cfg_now() return ctx.cfg or CONFIG.load({ base = ctx.base }) end
  return {
    voice_ext_add = function(args)
      local cfg = cfg_now()
      local d = load_store(sys, cfg, ctx.base)
      if #d.extensions >= M.MAX_EXTS then return nil, "limit" end
      for _, e in ipairs(d.extensions) do
        if e.ext == args.ext then return nil, "exists" end
      end
      local sec = make_secret(sys) or hex_bytes(sys, 8)
      if not sec then return nil, "random" end
      local entry = {
        ext = args.ext,
        label = args.label or ("Device " .. args.ext),
        secret = sec,
        created_at = sys.time(),
      }
      d.extensions[#d.extensions + 1] = entry
      local ok, why = save_store(sys, cfg, ctx.base, d)
      if not ok then return nil, why end
      return {
        ok = true,
        origin = M.ORIGIN,
        extension = { ext = entry.ext, label = entry.label, secret = entry.secret, created_at = entry.created_at },
      }
    end,

    voice_ext_del = function(args)
      local cfg = cfg_now()
      local d = load_store(sys, cfg, ctx.base)
      local nxt, found = {}, false
      for _, e in ipairs(d.extensions) do
        if e.ext == args.ext then found = true else nxt[#nxt + 1] = e end
      end
      if not found then return nil, "not_found" end
      d.extensions = nxt
      local ok, why = save_store(sys, cfg, ctx.base, d)
      if not ok then return nil, why end
      return { ok = true, removed = args.ext }
    end,

    voice_ext_reveal = function(args)
      local cfg = cfg_now()
      local d = load_store(sys, cfg, ctx.base)
      for _, e in ipairs(d.extensions) do
        if e.ext == args.ext then
          return {
            ok = true,
            origin = M.ORIGIN,
            user_agent = M.USER_AGENT,
            extension = { ext = e.ext, label = e.label or "", secret = e.secret or "", created_at = e.created_at },
          }
        end
      end
      return nil, "not_found"
    end,

    voice_prefs = function(args)
      local cfg = cfg_now()
      local d = load_store(sys, cfg, ctx.base)
      if args.sip_port ~= nil then d.prefs.sip_port = args.sip_port end
      if args.transport ~= nil then d.prefs.transport = args.transport end
      if args.gateway_host ~= nil then d.prefs.gateway_host = args.gateway_host end
      local ok, why = save_store(sys, cfg, ctx.base, d)
      if not ok then return nil, why end
      return { ok = true, prefs = d.prefs, origin = M.ORIGIN }
    end,
  }
end

return M
