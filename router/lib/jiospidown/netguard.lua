-- jiospidown/netguard: Edge Shield security & resilience controls.
-- Covers:
--   1. IPv6 fragment drop guard (CVE-2026-139281) on vulnerable kernels (< patched branch)
--   2. Stale IPv6 unreachable route cleanup left behind after ISP PD rotation
--   3. External WAN ICMPv4 / ICMPv6 ping echo switches
--   4. Live dnsguard self-healing watchdog toggle & status
--   5. PPPoE fast-drop (PADT 0x8863 frame builder) & mwan3/Tailscale mark coexistence
--   6. Upgrade/reset keep-list hygiene (/etc/sysupgrade.conf) + browser reset epoch
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local DG = require "jiospidown.analytics.dnsguard"
local NT = require "jiospidown.nettools"
local RT = require "jiospidown.routertools"
local json = sys.json

local M = {
  FILE = "/edge_shield.json",
  NFT_TABLE = "jiospidown_shield",
  NFT_PATH = "/usr/share/nftables.d/ruleset-post/45-jiospidown-shield.nft",
  KEEP_ITEMS = {
    "/etc/config/jiospidown",
    "/etc/jiospidown/",
    "/usr/bin/tailscale",
    "/usr/sbin/tailscaled",
    "/etc/tailscale/",
    "/etc/uhttpd.crt",
    "/etc/uhttpd.key",
  },
}

local function safe_if(v)
  v = type(v) == "string" and v:gsub("^%s+", ""):gsub("%s+$", "") or ""
  if #v >= 2 and #v <= 15 and v:match("^[%w%.%-_]+$") then return v end
  return nil
end

-- Parse Linux uname -r into { major, minor, patch }
function M.parse_kver(s)
  if type(s) ~= "string" then return nil end
  local a, b, c = s:match("^(%d+)%.(%d+)%.(%d+)")
  if not c then
    a, b = s:match("^(%d+)%.(%d+)")
    c = "0"
  end
  if not a or not b then return nil end
  return { major = tonumber(a), minor = tonumber(b), patch = tonumber(c) }
end

-- Return true if kernel falls in vulnerable LTS branches for CVE-2026-139281 IPv6 frag handling
function M.needs_v6_frag_guard(uname_r)
  local v = M.parse_kver(uname_r)
  if not v then return false end
  if v.major < 5 then return true end
  if v.major == 5 then
    if v.minor < 15 then return true end
    if v.minor == 15 then return v.patch < 176 end
    return false
  end
  if v.major == 6 then
    if v.minor == 1 then return v.patch < 125 end
    if v.minor == 6 then return v.patch < 75 end
    if v.minor == 12 then return v.patch < 10 end
    return v.minor < 12
  end
  return false
end

-- Build atomic nftables ruleset for Edge Shield (CVE-2026-139281 + WAN ping policy)
function M.build_shield_nft(opts, wan_if, kver)
  opts = opts or {}
  wan_if = safe_if(wan_if) or "wan"
  local rules = {}
  local want_frag = opts.v6_frag_guard == true or (opts.v6_frag_guard == nil and M.needs_v6_frag_guard(kver))
  if want_frag then
    rules[#rules + 1] = string.format('    iifname "%s" ip6 nexthdr 44 counter drop comment "jiospidown CVE-2026-139281 IPv6 frag guard"', wan_if)
  end
  if opts.wan_ping_v4 == false then
    rules[#rules + 1] = string.format('    iifname "%s" ip protocol icmp icmp type echo-request counter drop comment "jiospidown block WAN ICMPv4 ping"', wan_if)
  elseif opts.wan_ping_v4 == true then
    rules[#rules + 1] = string.format('    iifname "%s" ip protocol icmp icmp type echo-request limit rate 5/second accept comment "jiospidown allow WAN ICMPv4 ping"', wan_if)
  end
  if opts.wan_ping_v6 == false then
    rules[#rules + 1] = string.format('    iifname "%s" ip6 nexthdr icmpv6 icmpv6 type echo-request counter drop comment "jiospidown block WAN ICMPv6 ping"', wan_if)
  elseif opts.wan_ping_v6 == true then
    rules[#rules + 1] = string.format('    iifname "%s" ip6 nexthdr icmpv6 icmpv6 type echo-request limit rate 5/second accept comment "jiospidown allow WAN ICMPv6 ping"', wan_if)
  end
  if #rules == 0 then return nil end
  return table.concat({
    "flush table inet " .. M.NFT_TABLE,
    "table inet " .. M.NFT_TABLE .. " {",
    "  chain input {",
    "    type filter hook input priority -5; policy accept;",
    table.concat(rules, "\n"),
    "  }",
    "}",
  }, "\n") .. "\n"
end

-- Audit known OpenWrt / kernel module security advisories (pure).
local function ver_lt(a, b)
  if a[1] ~= b[1] then return a[1] < b[1] end
  if a[2] ~= b[2] then return a[2] < b[2] end
  return a[3] < b[3]
end

local function parse_semver3(s, prefer_date_patch)
  if type(s) ~= "string" or s == "" then return nil end
  local a, b, c
  if prefer_date_patch then
    a, b, c = s:match("(%d+)%.(%d+)%.(%d%d%d%d%d%d%d%d)")
  end
  if not c then a, b, c = s:match("(%d+)%.(%d+)%.(%d+)") end
  if not (a and b and c) then return nil end
  return { tonumber(a), tonumber(b), tonumber(c) }, a .. "." .. b .. "." .. c
end

function M.audit_advisories(openwrt_ver, awg_pkg_ver)
  local out = {}
  local awg_v, awg_str = parse_semver3(awg_pkg_ver, true)
  if awg_v and ver_lt(awg_v, { 3, 1, 20261113 }) then
    out[#out + 1] = {
      id = "GHSA-xw5v-mhq7-h2w7",
      severity = "high",
      package = "amneziawg-linux-kernel-module",
      installed = awg_str,
      fixed_in = "3.1.20261113",
      summary = "Out-of-bounds write in amneziawg-linux-kernel-module / kmod-amneziawg before 3.1.20261113.",
      fix = "Upgrade amneziawg-linux-kernel-module / kmod-amneziawg to 3.1.20261113 or newer.",
    }
  end
  local ow_v, ow_str = parse_semver3(openwrt_ver, false)
  if ow_v and ow_v[1] == 25 and ow_v[2] == 12 and ow_v[3] < 7 then
    out[#out + 1] = {
      id = "GHSA-w2jm-pvcf-5gwp",
      severity = "medium",
      package = "ustream-ssl",
      installed = ow_str,
      fixed_in = "25.12.7",
      summary = "ustream-ssl certificate validation defect on OpenWrt 25.12.x before 25.12.7.",
      fix = "Upgrade OpenWrt (and ustream-ssl) to 25.12.7 or newer.",
    }
  end
  return out
end

-- Identify stale IPv6 unreachable routes left by netifd after ISP PD prefix rotation
function M.find_stale_v6_routes(text)
  if type(text) ~= "string" or text == "" then return {} end
  local out = {}
  for line in text:gmatch("[^\r\n]+") do
    local pfx = line:match("^unreachable%s+([%x:]+/%d+)")
    if pfx and not pfx:match("^fe80:") and not pfx:match("^::") then
      out[#out + 1] = pfx
    end
  end
  return out
end

-- Build raw Ethernet PPPoE Discovery PADT frame (ethertype 0x8863, code 0xa7)
local function mac_bytes(m)
  local clean = U.mac(m)
  if not clean then return nil end
  local b = {}
  for hx in clean:gmatch("%x%x") do b[#b + 1] = string.char(tonumber(hx, 16)) end
  return #b == 6 and table.concat(b) or nil
end

function M.build_pppoe_padt_frame(dst_mac, src_mac, sid_hex)
  local d = mac_bytes(dst_mac)
  local s = mac_bytes(src_mac)
  local sid = type(sid_hex) == "string" and sid_hex:lower():gsub("^0x", "") or ""
  if not d or not s or not sid:match("^%x%x%x%x$") then return nil, "bad_args" end
  local hi = tonumber(sid:sub(1, 2), 16)
  local lo = tonumber(sid:sub(3, 4), 16)
  -- eth hdr (14B) + ver/type 0x11 + code 0xa7 (PADT) + sid (2B) + length 0x0000 (Lua 5.1 safe)
  return d .. s .. string.char(0x88, 0x63, 0x11, 0xa7, hi, lo, 0, 0)
end

-- Audit Tailscale 0x00ff0000 mark vs mwan3 mmx_mask collisions
function M.audit_ts_mwan_mark(mwan_uci, rules_text)
  local mw = RT.audit_mwan3(mwan_uci or "")
  local has_ts = type(rules_text) == "string" and (rules_text:find("0xff0000", 1, true) ~= nil or rules_text:find("0x00ff0000", 1, true) ~= nil or rules_text:find("ts%-input", 1, true) ~= nil)
  local conflict = mw.present and mw.tailscale_conflict == true
  return {
    mwan3_present = mw.present,
    mmx_mask = mw.mmx_mask,
    tailscale_rules = has_ts,
    conflict = conflict,
    recommended_mask = "0x0F00",
    advice = conflict and "Set mwan3.globals.mmx_mask='0x0F00' so Tailscale's 0x00ff0000 bypass mark stays isolated." or nil,
  }
end

-- Dedupe and append required paths into /etc/sysupgrade.conf text cleanly
function M.sync_keeplist_text(existing, extras)
  local lines, seen = {}, {}
  for line in (existing or ""):gmatch("[^\r\n]+") do
    local t = line:gsub("^%s+", ""):gsub("%s+$", "")
    if t ~= "" and not seen[t] then
      seen[t] = true
      lines[#lines + 1] = t
    end
  end
  local added = 0
  for _, p in ipairs(extras or M.KEEP_ITEMS) do
    if type(p) == "string" and p:match("^/") and not seen[p] then
      seen[p] = true
      lines[#lines + 1] = p
      added = added + 1
    end
  end
  return table.concat(lines, "\n") .. "\n", added
end

function M.load(data_dir)
  local p = sys.loadjson((data_dir or ".") .. M.FILE, nil)
  if type(p) ~= "table" then
    return {
      v6_frag_guard = nil, -- auto based on kernel version
      wan_ping_v4 = true,
      wan_ping_v6 = true,
      dnsguard = false,
      pppoe_padt = false,
      reset_epoch = 1,
    }
  end
  if p.reset_epoch == nil then p.reset_epoch = 1 end
  return p
end

local function save(data_dir, st)
  sys.writef((data_dir or ".") .. M.FILE, json.stringify(st))
end

local function apply_nft(st, wan_if, run_dir)
  local kver = sys.sh("uname -r 2>/dev/null") or ""
  local nft = M.build_shield_nft(st, wan_if, kver)
  if not nft then
    sys.exec("nft delete table inet " .. M.NFT_TABLE .. " >/dev/null 2>&1; rm -f '" .. M.NFT_PATH .. "'")
    return true
  end
  local tmp = (run_dir or "/tmp/jiospidown") .. "/shield.nft.tmp"
  sys.writef(tmp, nft)
  local rc = sys.exec("nft -c -f '" .. tmp:gsub("'", "") .. "' >/dev/null 2>&1")
  if rc ~= 0 then return false, "nft_check_failed" end
  sys.exec("nft -f '" .. tmp:gsub("'", "") .. "' >/dev/null 2>&1")
  if sys.exists("/usr/share/nftables.d/ruleset-post") then
    sys.writef(M.NFT_PATH, nft)
  end
  return true
end

function M.status(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local data_dir = ctx.data or cfg.data_dir or "."
  local st = M.load(data_dir)
  local kver = (sys.sh("uname -r 2>/dev/null") or ""):gsub("%s+$", "")
  local vuln = M.needs_v6_frag_guard(kver)
  local r6 = sys.sh("ip -6 route show 2>/dev/null") or ""
  local stale = M.find_stale_v6_routes(r6)
  local pppoe = NT.parse_proc_pppoe(sys.readf("/proc/net/pppoe") or "")
  local mark = M.audit_ts_mwan_mark(sys.uci_show("mwan3"), sys.sh("nft list ruleset 2>/dev/null") or "")
  local keep_txt = sys.readf("/etc/sysupgrade.conf") or ""
  local _, keep_missing = M.sync_keeplist_text(keep_txt, M.KEEP_ITEMS)
  local dg = DG.status and DG.status() or { ok = DG.state.ok, rtt_ms = DG.state.rtt_ms, fallback = DG.state.fallback, fails = DG.state.fails }
  dg.enabled = st.dnsguard == true
  local rel = sys.readf("/etc/openwrt_release") or ""
  local openwrt_ver = ctx.openwrt_ver or rel:match("DISTRIB_RELEASE='([^']*)'") or rel:match('DISTRIB_RELEASE="([^"]*)"')
  local awg_pkg_ver = ctx.awg_pkg_ver
  if awg_pkg_ver == nil and not sys.replay then
    local pkg_out = sys.sh("opkg list-installed kmod-amneziawg amneziawg-linux-kernel-module; apk list -I kmod-amneziawg amneziawg-linux-kernel-module") or ""
    awg_pkg_ver = pkg_out:match("%s%-%s*([%d%.%+%-r]+)")
      or pkg_out:match("amneziawg%-linux%-kernel%-module%-([%d%.%-r]+)")
      or pkg_out:match("kmod%-amneziawg%-([%d%.%-r]+)")
  end
  if awg_pkg_ver == "" then awg_pkg_ver = nil end
  local advisories = M.audit_advisories(openwrt_ver, awg_pkg_ver)
  return {
    v = 1,
    kernel = kver,
    v6_frag_vuln = vuln,
    v6_frag_guard = st.v6_frag_guard == nil and vuln or (st.v6_frag_guard == true),
    wan_ping_v4 = st.wan_ping_v4 ~= false,
    wan_ping_v6 = st.wan_ping_v6 ~= false,
    dnsguard = dg,
    pppoe_padt = st.pppoe_padt == true,
    pppoe_sessions = pppoe,
    stale_v6_routes = stale,
    mark_audit = mark,
    keeplist_missing = keep_missing,
    reset_epoch = st.reset_epoch or 1,
    nft_active = sys.exists(M.NFT_PATH),
    advisories = advisories,
  }
end

M.KINDS = {}
M.COMMANDS = {
  shield_set = { args = { v6_frag_guard = "bool?", wan_ping_v4 = "bool?", wan_ping_v6 = "bool?", dnsguard = "bool?", pppoe_padt = "bool?" } },
  sweep_v6_routes = { args = {} },
  pppoe_padt = { args = {} },
  keeplist_sync = { args = {} },
  reset_epoch_bump = { args = {} },
}

function M.handlers(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local data_dir = ctx.data or cfg.data_dir or "."
  local run_dir = ctx.run or cfg.run_dir or "/tmp/jiospidown"
  local H = {}

  function H.shield_set(a)
    local st = M.load(data_dir)
    local prev = {}
    for k, v in pairs(st) do prev[k] = v end
    for _, k in ipairs({ "v6_frag_guard", "wan_ping_v4", "wan_ping_v6", "dnsguard", "pppoe_padt" }) do
      if a[k] ~= nil then st[k] = a[k] end
    end
    save(data_dir, st)
    if not sys.replay then
      local ok, why = apply_nft(st, cfg.wan or "wan", run_dir)
      if not ok then
        save(data_dir, prev)
        return nil, why or "apply_failed"
      end
      if a.dnsguard == false and DG.state.fallback then DG.set_fallback(false) end
    end
    return M.status(ctx)
  end

  function H.sweep_v6_routes()
    local r6 = sys.sh("ip -6 route show 2>/dev/null") or ""
    local stale = M.find_stale_v6_routes(r6)
    local removed = 0
    if not sys.replay then
      for _, pfx in ipairs(stale) do
        local rc = sys.exec("ip -6 route del unreachable " .. pfx .. " >/dev/null 2>&1")
        if rc == 0 then removed = removed + 1 end
      end
    else
      removed = #stale
    end
    return { ok = true, found = #stale, removed = removed, prefixes = stale }
  end

  function H.pppoe_padt()
    local sessions = NT.parse_proc_pppoe(sys.readf("/proc/net/pppoe") or "")
    local frames = 0
    for _, s in ipairs(sessions) do
      local src = (sys.readf("/sys/class/net/" .. (s.dev or "") .. "/address") or ""):gsub("%s+$", "")
      local f = M.build_pppoe_padt_frame(s.mac, src, s.sid_hex)
      if f then frames = frames + 1 end
    end
    return { ok = true, sessions = #sessions, prepared_frames = frames }
  end

  function H.keeplist_sync()
    local cur = sys.readf("/etc/sysupgrade.conf") or ""
    local merged, added = M.sync_keeplist_text(cur, M.KEEP_ITEMS)
    if not sys.replay and added > 0 then
      sys.writef("/etc/sysupgrade.conf", merged)
    end
    return { ok = true, added = added, total = #M.KEEP_ITEMS }
  end

  function H.reset_epoch_bump()
    local st = M.load(data_dir)
    st.reset_epoch = (tonumber(st.reset_epoch) or 1) + 1
    save(data_dir, st)
    return { ok = true, reset_epoch = st.reset_epoch }
  end

  return H
end

return M
