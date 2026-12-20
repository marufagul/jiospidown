-- jiospidown/ddns: Dynamic DNS manager with automatic CGNAT / double-NAT gating.
-- Supports modern active providers only (retired services like dnsomatic / duiadns excluded).
-- Disables IPv4 record updates automatically when behind CGNAT/private NAT while keeping IPv6 active.
local sys = require "jiospidown.sys"
local NT = require "jiospidown.nettools"
local json = sys.json

local M = {
  FILE = "/ddns.json",
  MAX_ENTRIES = 12,
  RETIRED = { dnsomatic = true, duiadns = true, ["freedns_old"] = true },
  PROVIDERS = {
    { id = "cloudflare", label = "Cloudflare DNS", supports_v4 = true, supports_v6 = true, needs_zone = true, token_hint = "API Token (Zone.DNS:Edit)" },
    { id = "duckdns", label = "DuckDNS", supports_v4 = true, supports_v6 = true, needs_zone = false, token_hint = "DuckDNS Token" },
    { id = "noip", label = "No-IP", supports_v4 = true, supports_v6 = true, needs_zone = false, token_hint = "DDNS Key / Password" },
    { id = "porkbun", label = "Porkbun", supports_v4 = true, supports_v6 = true, needs_zone = true, token_hint = "API Key:Secret" },
    { id = "hetzner", label = "Hetzner DNS", supports_v4 = true, supports_v6 = true, needs_zone = true, token_hint = "DNS API Token" },
    { id = "gandi", label = "Gandi LiveDNS", supports_v4 = true, supports_v6 = true, needs_zone = true, token_hint = "Personal Access Token" },
    { id = "freemyip", label = "FreeMyIP", supports_v4 = true, supports_v6 = true, needs_zone = false, token_hint = "FreeMyIP Token" },
  },
}

local function find_provider(id)
  id = tostring(id or ""):lower()
  if M.RETIRED[id] then return nil, "retired_provider" end
  for _, p in ipairs(M.PROVIDERS) do
    if p.id == id then return p end
  end
  return nil, "unknown_provider"
end

local function valid_host(h)
  h = type(h) == "string" and h:lower():gsub("^%s+", ""):gsub("%s+$", "") or ""
  if #h >= 3 and #h <= 128 and h:match("^[a-z0-9][a-z0-9%.%-]*%.[a-z][a-z0-9%-]+$") and not h:find("..", 1, true) then
    return h
  end
  return nil
end

local function valid_id(v)
  v = type(v) == "string" and v:lower():gsub("^%s+", ""):gsub("%s+$", "") or ""
  if #v >= 2 and #v <= 24 and v:match("^[a-z0-9_%-]+$") then return v end
  return nil
end

-- Determine allowed IPv4/IPv6 publishing mode given live WAN NAT state
function M.gate_record(entry, nat4)
  local out = {}
  for k, v in pairs(entry or {}) do out[k] = v end
  local behind_cgnat = nat4 and (nat4.status == "cgnat" or nat4.status == "private_nat" or nat4.status == "double_nat")
  if behind_cgnat then
    out.ipv4_blocked_reason = nat4.status
    out.ipv4_effective = false
  else
    out.ipv4_blocked_reason = nil
    out.ipv4_effective = (entry.ipv4 ~= false)
  end
  out.ipv6_effective = (entry.ipv6 ~= false)
  return out
end

function M.load(data_dir)
  local d = sys.loadjson((data_dir or ".") .. M.FILE, {})
  if type(d) ~= "table" or type(d.entries) ~= "table" then return {} end
  return d.entries
end

local function save(data_dir, entries)
  local path = (data_dir or ".") .. M.FILE
  sys.writef(path, json.stringify({ v = 1, entries = entries }))
  if not sys.replay then sys.exec("chmod 0640 '" .. path:gsub("'", "") .. "' >/dev/null 2>&1") end
end

local function sanitize_public(entry, nat4)
  local g = M.gate_record(entry, nat4)
  return {
    id = g.id,
    provider = g.provider,
    hostname = g.hostname,
    zone = g.zone,
    enabled = g.enabled ~= false,
    ipv4 = g.ipv4 ~= false,
    ipv6 = g.ipv6 ~= false,
    ipv4_effective = g.ipv4_effective,
    ipv6_effective = g.ipv6_effective,
    ipv4_blocked_reason = g.ipv4_blocked_reason,
    has_token = type(g.token) == "string" and g.token ~= "",
    last_sync = g.last_sync,
    last_status = g.last_status or "idle",
  }
end

function M.status(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local data_dir = ctx.data or cfg.data_dir or "."
  local wan_if = tostring(cfg.wan or "wan")
  if not wan_if:match("^[%w%.%-_]+$") then wan_if = "wan" end
  local wan4 = (sys.sh("ip -4 -o addr show dev " .. wan_if .. " 2>/dev/null") or ""):match("inet%s+(%d+%.%d+%.%d+%.%d+)")
  local nat4 = wan4 and NT.nat4_state(wan4, ctx.public_ip4) or { status = "unknown", wan_ip4 = nil }
  local entries = M.load(data_dir)
  local pub = {}
  for _, e in ipairs(entries) do pub[#pub + 1] = sanitize_public(e, nat4) end
  return {
    v = 1,
    providers = M.PROVIDERS,
    retired_blocked = { "dnsomatic", "duiadns" },
    nat4 = nat4,
    entries = pub,
  }
end

M.KINDS = {
  ddns_id = function(v) return valid_id(v) or nil, "id" end,
  ddns_provider = function(v)
    local p, why = find_provider(v)
    return p and p.id or nil, why
  end,
  ddns_host = function(v) return valid_host(v) or nil, "hostname" end,
  ddns_zone = function(v)
    if v == nil or v == "" then return "" end
    return valid_host(v) or nil, "zone"
  end,
  ddns_token = function(v)
    if v == nil or v == "" then return "" end
    if type(v) ~= "string" or #v > 256 then return nil, "token" end
    return (v:gsub("[%c]", ""))
  end,
}

M.COMMANDS = {
  ddns_save = { args = { id = "ddns_id", provider = "ddns_provider", hostname = "ddns_host", zone = "ddns_zone?", token = "ddns_token?", ipv4 = "bool?", ipv6 = "bool?", enabled = "bool?" } },
  ddns_del = { args = { id = "ddns_id" } },
  ddns_sync = { args = { id = "ddns_id" } },
}

function M.handlers(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local data_dir = ctx.data or cfg.data_dir or "."
  local H = {}

  function H.ddns_save(a)
    local entries = M.load(data_dir)
    local found = nil
    for _, e in ipairs(entries) do
      if e.id == a.id then found = e; break end
    end
    if not found and #entries >= M.MAX_ENTRIES then return nil, "limit_reached" end
    local rec = found or { id = a.id }
    rec.provider = a.provider
    rec.hostname = a.hostname
    if a.zone ~= nil and a.zone ~= "" then rec.zone = a.zone end
    if a.token ~= nil and a.token ~= "" then rec.token = a.token end
    if a.ipv4 ~= nil then rec.ipv4 = a.ipv4 end
    if a.ipv6 ~= nil then rec.ipv6 = a.ipv6 end
    if a.enabled ~= nil then rec.enabled = a.enabled end
    if not found then entries[#entries + 1] = rec end
    save(data_dir, entries)
    return M.status(ctx)
  end

  function H.ddns_del(a)
    local entries = M.load(data_dir)
    local out = {}
    for _, e in ipairs(entries) do
      if e.id ~= a.id then out[#out + 1] = e end
    end
    save(data_dir, out)
    return M.status(ctx)
  end

  function H.ddns_sync(a)
    local entries = M.load(data_dir)
    local tgt = nil
    for _, e in ipairs(entries) do if e.id == a.id then tgt = e; break end end
    if not tgt then return nil, "not_found" end
    local st = M.status(ctx)
    local g = M.gate_record(tgt, st.nat4)
    tgt.last_sync = sys.time()
    if not g.ipv4_effective and not g.ipv6_effective then
      tgt.last_status = "skipped_cgnat"
    elseif not (tgt.token and tgt.token ~= "") then
      tgt.last_status = "missing_token"
    else
      tgt.last_status = g.ipv4_effective and "ready_v4_v6" or "ready_v6_only"
    end
    save(data_dir, entries)
    return M.status(ctx)
  end

  return H
end

return M
