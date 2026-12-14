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
M.DEFAULT_CORE_URL = "https://raw.githubusercontent.com/marufagul/jiospidown/dist/jio-voice-core-"

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

function M.core_bin(sys, cfg)
  local cand = {
    "/usr/libexec/jiospidown/jio-voice-core",
    "/usr/bin/jio-voice-core",
    "/opt/jiospidown/jio-voice-core",
    "/mnt/sda5/jiospidown/jio-voice-core",
  }
  if cfg and cfg.base then cand[#cand + 1] = cfg.base .. "/jio-voice-core" end
  if cfg and cfg.data_dir then cand[#cand + 1] = cfg.data_dir .. "/jio-voice-core" end
  for _, p in ipairs(cand) do if sys.exists(p) then return p end end
  return nil
end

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
  if type(d.trunk) ~= "table" then d.trunk = {} end
  if type(d.ai) ~= "table" then d.ai = {} end
  if type(d.record) ~= "table" then d.record = {} end
  if type(d.webhook) ~= "table" then d.webhook = {} end
  d._path = p
  return d
end

local function detect_usb_rec_root(sys)
  local raw = sys.sh("awk '$2 ~ /^\\/mnt\\/sd/ && $4 !~ /(^|,)ro(,|$)/ {print $2; exit}' /proc/mounts 2>/dev/null"):gsub("%s+$", "")
  if raw ~= "" then return raw .. "/jiospidown/voice/rec" end
  return nil
end

local function resolve_rec_dir(sys, cfg, base, rec)
  rec = type(rec) == "table" and rec or {}
  if rec.target == "off" then return "" end
  if rec.target == "custom" and type(rec.custom_dir) == "string" and rec.custom_dir:match("^/[%w%._/%-]+$") and not rec.custom_dir:find("..", 1, true) then
    return rec.custom_dir:gsub("/+$", "")
  end
  local usb = detect_usb_rec_root(sys)
  if rec.target == "usb" and usb then return usb end
  return usb or ((cfg.data_dir or (base .. "/data")) .. "/voice/rec")
end

local function save_store(sys, cfg, base, d)
  local p = voice_path(sys, cfg, base)
  local dir = p:match("^(.*)/[^/]+$") or "/etc/jiospidown"
  sys.exec("mkdir -p " .. q(dir))
  local st = S.load(base, { sys = sys })
  local ws_port = tonumber(S.get(st, "voice", "ws_port")) or tonumber(d.prefs.ws_port) or 9444
  local sip_port = tonumber(d.prefs.sip_port) or tonumber(S.get(st, "voice", "sip_port")) or 5060
  local tls_cert = S.get(st, "server", "tls_cert") or (dir .. "/tls.crt")
  local tls_key = S.get(st, "server", "tls_key") or (dir .. "/tls.key")
  local tok = (type(d.ws_token) == "string" and #d.ws_token >= 16) and d.ws_token or (hex_bytes(sys, 16) or "jiospidown_ws_fallback")
  d.ws_token = tok
  local tr = type(d.trunk) == "table" and d.trunk or {}
  local ai = type(d.ai) == "table" and d.ai or {}
  local rec = type(d.record) == "table" and d.record or {}
  local wh = type(d.webhook) == "table" and d.webhook or {}
  local rec_dir = resolve_rec_dir(sys, cfg, base, rec)
  if rec.enabled == true and rec_dir ~= "" then sys.exec("mkdir -p " .. q(rec_dir)) end
  local out = {
    v = 1,
    origin = M.ORIGIN,
    ws_token = tok,
    prefs = {
      sip_port = sip_port,
      ws_port = ws_port,
      transport = d.prefs.transport or "udp",
      gateway_host = d.prefs.gateway_host or "",
      lan_ip = cfg.lan_ip or "192.168.1.1",
      tls_cert = tls_cert,
      tls_key = tls_key,
    },
    trunk = {
      mode = tr.mode or "none",
      host = tr.host or "",
      port = tonumber(tr.port) or (tr.mode == "hgw" and 5068 or 5060),
      transport = tr.transport or (tr.mode == "hgw" and "tls" or "udp"),
      user = tr.user or "",
      password = tr.password or "",
      domain = tr.domain or "",
      realm = tr.realm or "",
      outbound_proxy = tr.outbound_proxy or "",
      user_agent = tr.user_agent or "JUICEJFV-1.4.11",
    },
    ai = {
      enabled = ai.enabled == true,
      provider = ai.provider or "none",
      api_key = ai.api_key or "",
      model = ai.model or "",
      agent_id = ai.agent_id or "",
      voice = ai.voice or "alloy",
      system_prompt = ai.system_prompt or "",
      ws_url = ai.ws_url or "",
      answer_after_s = tonumber(ai.answer_after_s) or 6,
      mode = ai.mode or "assistant",
    },
    record = {
      enabled = rec.enabled == true,
      target = rec.target or "usb",
      custom_dir = rec.custom_dir or "",
      dir = rec_dir,
      max_mb = tonumber(rec.max_mb) or 200,
      max_files = tonumber(rec.max_files) or 100,
    },
    webhook = {
      enabled = wh.enabled == true,
      url = wh.url or "",
      secret = wh.secret or "",
    },
    extensions = d.extensions or {},
  }
  local json = sys.json.stringify(out, true) .. "\n"
  if not sys.writef_private(p, json) then return nil, "write failed" end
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

local function core_runtime(sys, cfg)
  local p = (cfg.run_dir or "/tmp/jiospidown") .. "/voice-core.json"
  local rt = sys.loadjson(p, nil)
  if type(rt) ~= "table" then return nil end
  local pid = tonumber(rt.pid)
  if not pid or not sys.kill(pid, 0) then return nil end
  return rt
end

local function signal_core_reload(sys, cfg)
  local rt = core_runtime(sys, cfg)
  if rt and rt.pid then sys.kill(tonumber(rt.pid), 1) end -- SIGHUP
end

function M.ensure_store(ctx)
  local sys = ctx.sys
  local cfg = ctx.cfg or CONFIG.load({ base = ctx.base, quick = true })
  local base = ctx.base or cfg.base or "."
  local d = load_store(sys, cfg, base)
  if not sys.exists(d._path) or type(d.ws_token) ~= "string" or #d.ws_token < 16 then
    save_store(sys, cfg, base, d)
  end
  return d._path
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

local function detect_gateway(sys, ports, cfg, rt)
  local juice = sys.exists("/tmp/juice/hgw-voice-app") or (ports[5068] and ports[8443])
  local sip = ports[5060] or ports[5061] or ports[5068]
  local bin = M.core_bin(sys, cfg)
  local core_installed = bin ~= nil
  local core_running = rt ~= nil
  local kind = core_running and "core" or (juice and "juice") or (core_installed and "core") or (sip and "sip") or "none"
  return {
    kind = kind,
    juice = juice == true,
    core = core_installed,
    core_installed = core_installed,
    core_running = core_running,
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

function M.rec_file_path(ctx, fname)
  if type(fname) ~= "string" or not fname:match("^call_[%w_%-]+%.wav$") then return nil, "file" end
  local sys = ctx.sys
  local cfg = ctx.cfg or CONFIG.load({ base = ctx.base, quick = true })
  local base = ctx.base or cfg.base or "."
  local store = load_store(sys, cfg, base)
  local rec_dir = resolve_rec_dir(sys, cfg, base, store.record)
  if rec_dir == "" then return nil, "not_found" end
  local p = rec_dir .. "/" .. fname
  if not sys.exists(p) then return nil, "not_found" end
  return p
end

local function rec_stats(sys, rec_dir)
  if rec_dir == "" or not sys.exists(rec_dir) then return 0, 0 end
  local raw = sys.sh("ls -1 " .. q(rec_dir) .. " 2>/dev/null | grep -cE '^call_[A-Za-z0-9_-]+\\.wav$'"):gsub("%s+$", "")
  local cnt = tonumber(raw) or 0
  local kb = sys.dirkb and sys.dirkb(rec_dir) or (tonumber((sys.sh("du -sk " .. q(rec_dir) .. " 2>/dev/null | cut -f1"):gsub("%s+$", ""))) or 0)
  return cnt, kb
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
  local rt = core_runtime(sys, cfg)
  local calls = sys.loadjson(calls_path(cfg, base), nil)
  if type(calls) ~= "table" then calls = {} end
  local gw = detect_gateway(sys, ports, cfg, rt)
  local sip_port = tonumber(store.prefs.sip_port) or (gw.juice and 5068 or 5060)
  local ws_port = tonumber(S.get(st, "voice", "ws_port")) or tonumber(store.prefs.ws_port) or 9444
  local transport = store.prefs.transport or (gw.juice and "tls" or "udp")
  local tr = store.trunk or {}
  local ai = store.ai or {}
  local rec = store.record or {}
  local wh = store.webhook or {}
  local rec_dir = resolve_rec_dir(sys, cfg, base, rec)
  local rcnt, rkb = rec_stats(sys, rec_dir)
  local core_out = {
    installed = gw.core_installed,
    running = gw.core_running,
    version = rt and rt.version or nil,
    uptime_s = rt and rt.uptime_s or 0,
    sip_port = rt and rt.sip_port or sip_port,
    ws_port = rt and rt.ws_port or ws_port,
    ws_token = store.ws_token,
    registered_exts = (rt and type(rt.registered_exts) == "table") and rt.registered_exts or {},
    trunk = (rt and type(rt.trunk) == "table") and rt.trunk or { mode = tr.mode or "none", registered = false, code = 0 },
    call = (rt and type(rt.call) == "table") and rt.call or { state = "idle" },
  }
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
    core = core_out,
    prefs = {
      sip_port = sip_port,
      ws_port = ws_port,
      transport = transport,
      gateway_host = store.prefs.gateway_host or "",
    },
    trunk = {
      mode = tr.mode or "none",
      host = tr.host or "",
      port = tonumber(tr.port) or (tr.mode == "hgw" and 5068 or 5060),
      transport = tr.transport or (tr.mode == "hgw" and "tls" or "udp"),
      user = tr.user or "",
      has_password = type(tr.password) == "string" and tr.password ~= "",
      domain = tr.domain or "",
      realm = tr.realm or "",
      outbound_proxy = tr.outbound_proxy or "",
      user_agent = tr.user_agent or "JUICEJFV-1.4.11",
    },
    ai = {
      enabled = ai.enabled == true,
      provider = ai.provider or "none",
      has_api_key = type(ai.api_key) == "string" and ai.api_key ~= "",
      model = ai.model or "",
      agent_id = ai.agent_id or "",
      voice = ai.voice or "alloy",
      system_prompt = ai.system_prompt or "",
      answer_after_s = tonumber(ai.answer_after_s) or 6,
      mode = ai.mode or "assistant",
    },
    record = {
      enabled = rec.enabled == true,
      target = rec.target or "usb",
      custom_dir = rec.custom_dir or "",
      dir = rec_dir,
      usb_available = detect_usb_rec_root(sys) ~= nil,
      max_mb = tonumber(rec.max_mb) or 200,
      file_count = rcnt,
      used_kb = rkb,
    },
    webhook = {
      enabled = wh.enabled == true,
      url = wh.url or "",
      has_secret = type(wh.secret) == "string" and wh.secret ~= "",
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
function K.vtmode(v)
  if v == "none" or v == "hgw" or v == "sip" then return v end
  return nil, "mode"
end
function K.vtstr(v)
  if type(v) == "string" and #v <= 128 and not v:find("[%c<>\"']") then return v:match("^%s*(.-)%s*$") end
  return nil, "trunk"
end
function K.vtpass(v)
  if type(v) == "string" and #v <= 128 and not v:find("[%c]") then return v end
  return nil, "password"
end
function K.vaction(v)
  if v == "start" or v == "stop" or v == "restart" or v == "reload" then return v end
  return nil, "action"
end
function K.vbool(v)
  if v == true or v == false then return v end
  return nil, "bool"
end
function K.vai_prov(v)
  if v == "none" or v == "openai" or v == "elevenlabs" or v == "gemini" then return v end
  return nil, "provider"
end
function K.vai_mode(v)
  if v == "assistant" or v == "screen" then return v end
  return nil, "mode"
end
function K.vai_sec(v)
  local n = tonumber(v)
  if n and n >= 0 and n <= 30 and n == math.floor(n) then return n end
  return nil, "answer_after_s"
end
function K.vprompt(v)
  if type(v) == "string" and #v <= 512 and not v:find("[%c]") then return v:match("^%s*(.-)%s*$") end
  return nil, "system_prompt"
end
function K.vrec_target(v)
  if v == "usb" or v == "custom" or v == "off" then return v end
  return nil, "target"
end
function K.vrec_dir(v)
  if type(v) == "string" and (#v == 0 or (#v <= 128 and v:match("^/[%w%._/%-]+$") and not v:find("..", 1, true))) then return v end
  return nil, "custom_dir"
end
function K.vrec_mb(v)
  local n = tonumber(v)
  if n and n >= 10 and n <= 50000 and n == math.floor(n) then return n end
  return nil, "max_mb"
end
function K.vurl(v)
  if type(v) == "string" and (#v == 0 or (#v <= 256 and v:match("^https?://[%w%.%-_%[%]:]+") and not v:find("[%s%c<>\"']"))) then return v end
  return nil, "url"
end
function K.vrec_file(v)
  if type(v) == "string" and v:match("^call_[%w_%-]+%.wav$") then return v end
  return nil, "file"
end

M.COMMANDS = {
  voice_ext_add = { args = { ext = "vext", label = "vlabel?" } },
  voice_ext_del = { args = { ext = "vext" } },
  voice_ext_reveal = { args = { ext = "vext" } },
  voice_prefs = { args = { sip_port = "vport?", transport = "vtrans?", gateway_host = "vhost?" } },
  voice_trunk = { args = {
    mode = "vtmode", host = "vhost?", port = "vport?", transport = "vtrans?",
    user = "vtstr?", password = "vtpass?", domain = "vhost?", realm = "vtstr?",
    outbound_proxy = "vhost?", user_agent = "vtstr?",
  } },
  voice_core_ctl = { args = { action = "vaction" } },
  voice_ai = { args = {
    enabled = "vbool", provider = "vai_prov", api_key = "vtpass?", model = "vtstr?",
    agent_id = "vtstr?", voice = "vtstr?", system_prompt = "vprompt?",
    answer_after_s = "vai_sec?", mode = "vai_mode?",
  } },
  voice_record = { args = { enabled = "vbool", target = "vrec_target?", custom_dir = "vrec_dir?", max_mb = "vrec_mb?" } },
  voice_webhook = { args = { enabled = "vbool", url = "vurl?", secret = "vtpass?" } },
  voice_rec_del = { args = { file = "vrec_file" } },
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
      signal_core_reload(sys, cfg)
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
      signal_core_reload(sys, cfg)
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
      signal_core_reload(sys, cfg)
      return { ok = true, prefs = d.prefs, origin = M.ORIGIN }
    end,

    voice_trunk = function(args)
      local cfg = cfg_now()
      local d = load_store(sys, cfg, ctx.base)
      local tr = d.trunk or {}
      tr.mode = args.mode
      if args.host ~= nil then tr.host = args.host end
      if args.port ~= nil then tr.port = args.port end
      if args.transport ~= nil then tr.transport = args.transport end
      if args.user ~= nil then tr.user = args.user end
      if args.password ~= nil and args.password ~= "" then tr.password = args.password end
      if args.domain ~= nil then tr.domain = args.domain end
      if args.realm ~= nil then tr.realm = args.realm end
      if args.outbound_proxy ~= nil then tr.outbound_proxy = args.outbound_proxy end
      if args.user_agent ~= nil and args.user_agent ~= "" then tr.user_agent = args.user_agent end
      if tr.mode == "none" then tr.host = tr.host or "" end
      d.trunk = tr
      local ok, why = save_store(sys, cfg, ctx.base, d)
      if not ok then return nil, why end
      signal_core_reload(sys, cfg)
      return { ok = true, mode = tr.mode, origin = M.ORIGIN }
    end,

    voice_core_ctl = function(args)
      local cfg = cfg_now()
      local bin = M.core_bin(sys, cfg)
      if not bin then return nil, "not_installed" end
      M.ensure_store({ sys = sys, cfg = cfg, base = ctx.base })
      if args.action == "reload" then
        signal_core_reload(sys, cfg)
        return { ok = true, action = "reload" }
      end
      local rt = core_runtime(sys, cfg)
      if args.action == "stop" or args.action == "restart" then
        if rt and rt.pid then sys.kill(tonumber(rt.pid), 15) end
        if args.action == "stop" then return { ok = true, action = "stop" } end
        sys.sleep(1)
      end
      if args.action == "start" or args.action == "restart" then
        if sys.exists("/etc/init.d/jiospidown") then
          sys.exec("/etc/init.d/jiospidown restart >/dev/null 2>&1")
        else
          local vp = voice_path(sys, cfg, ctx.base)
          local sp = (cfg.run_dir or "/tmp/jiospidown") .. "/voice-core.json"
          local cp = calls_path(cfg, ctx.base)
          local pidf = (cfg.run_dir or "/tmp/jiospidown") .. "/voice-core.pid"
          sys.exec(q(bin) .. " --config " .. q(vp) .. " --status " .. q(sp) .. " --calls " .. q(cp)
            .. " </dev/null >/dev/null 2>&1 & echo $! > " .. q(pidf))
        end
        return { ok = true, action = args.action }
      end
      return nil, "action"
    end,

    voice_ai = function(args)
      local cfg = cfg_now()
      local d = load_store(sys, cfg, ctx.base)
      local ai = d.ai or {}
      ai.enabled = args.enabled == true
      ai.provider = args.provider
      if args.api_key ~= nil and args.api_key ~= "" then ai.api_key = args.api_key end
      if args.model ~= nil then ai.model = args.model end
      if args.agent_id ~= nil then ai.agent_id = args.agent_id end
      if args.voice ~= nil and args.voice ~= "" then ai.voice = args.voice end
      if args.system_prompt ~= nil then ai.system_prompt = args.system_prompt end
      if args.answer_after_s ~= nil then ai.answer_after_s = args.answer_after_s end
      if args.mode ~= nil then ai.mode = args.mode end
      d.ai = ai
      local ok, why = save_store(sys, cfg, ctx.base, d)
      if not ok then return nil, why end
      signal_core_reload(sys, cfg)
      return { ok = true, enabled = ai.enabled, provider = ai.provider, origin = M.ORIGIN }
    end,

    voice_record = function(args)
      local cfg = cfg_now()
      local d = load_store(sys, cfg, ctx.base)
      local rec = d.record or {}
      rec.enabled = args.enabled == true
      if args.target ~= nil then rec.target = args.target end
      if args.custom_dir ~= nil then rec.custom_dir = args.custom_dir end
      if args.max_mb ~= nil then rec.max_mb = args.max_mb end
      d.record = rec
      local ok, why = save_store(sys, cfg, ctx.base, d)
      if not ok then return nil, why end
      signal_core_reload(sys, cfg)
      return { ok = true, enabled = rec.enabled, dir = resolve_rec_dir(sys, cfg, ctx.base, rec), origin = M.ORIGIN }
    end,

    voice_webhook = function(args)
      local cfg = cfg_now()
      local d = load_store(sys, cfg, ctx.base)
      local wh = d.webhook or {}
      wh.enabled = args.enabled == true
      if args.url ~= nil then wh.url = args.url end
      if args.secret ~= nil and args.secret ~= "" then wh.secret = args.secret end
      d.webhook = wh
      local ok, why = save_store(sys, cfg, ctx.base, d)
      if not ok then return nil, why end
      signal_core_reload(sys, cfg)
      return { ok = true, enabled = wh.enabled, origin = M.ORIGIN }
    end,

    voice_rec_del = function(args)
      local cfg = cfg_now()
      local p, why = M.rec_file_path({ sys = sys, cfg = cfg, base = ctx.base }, args.file)
      if not p then return nil, why end
      sys.remove(p)
      local cp = calls_path(cfg, ctx.base)
      local calls = sys.loadjson(cp, nil)
      if type(calls) == "table" then
        for _, c in ipairs(calls) do
          if c.rec_file == args.file then c.rec_file = nil end
        end
        sys.writef(cp, sys.json.stringify(calls, true) .. "\n")
      end
      return { ok = true, removed = args.file }
    end,
  }
end

return M
