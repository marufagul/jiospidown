-- zapret: ISP DPI unblocking manager (`nfqws` queue 201 + nftables mangle/RST/QUIC + fw4
-- forward index-0 12-packet flow-offload bypass + 8-strategy auto-finder).
-- Feature interface: COMMANDS, KINDS, handlers(ctx), status(ctx), nft_rules(wan_devs, qnum).
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"

local M = {
  TABLE = "jiospidown_zapret",
  QNUM = 201,
  FASTPATH_TAG = "jiospidown Zapret fastpath",
  TEST_DEFAULT = "thepiratebay.org 1337x.to rutracker.org",
  STRATEGIES = {
    { name = "Decoy and split at site name", opts = "--dpi-desync=fake,multisplit --dpi-desync-fooling=md5sig --dpi-desync-split-pos=midsld" },
    { name = "Decoy with wrong sequence, then split", opts = "--dpi-desync=fake,multisplit --dpi-desync-fooling=badseq --dpi-desync-split-pos=midsld" },
    { name = "Decoy and split, sent out of order", opts = "--dpi-desync=fake,multidisorder --dpi-desync-fooling=md5sig --dpi-desync-split-pos=1,midsld" },
    { name = "Decoys between split parts", opts = "--dpi-desync=fakedsplit --dpi-desync-fooling=md5sig --dpi-desync-split-pos=midsld" },
    { name = "Short-lived decoy and split", opts = "--dpi-desync=fake,multisplit --dpi-desync-ttl=4 --dpi-desync-split-pos=midsld" },
    { name = "Site name split with decoys", opts = "--dpi-desync=hostfakesplit --dpi-desync-fooling=md5sig" },
    { name = "Split only", opts = "--dpi-desync=multisplit --dpi-desync-split-pos=1,midsld" },
    { name = "Split only, out of order", opts = "--dpi-desync=multidisorder --dpi-desync-split-pos=1,midsld" },
  },
}

function M.nft_rules(wan_devs, qnum)
  if type(wan_devs) ~= "table" or #wan_devs == 0 then return nil, "no_wan_dev" end
  local q = qnum or M.QNUM
  local elems = {}
  for _, d in ipairs(wan_devs) do
    if tostring(d):match("^[%w%.%-_@]+$") then elems[#elems + 1] = '"' .. d .. '"' end
  end
  if #elems == 0 then return nil, "no_wan_dev" end
  return table.concat({
    "table inet " .. M.TABLE .. " {",
    "\tset wan { type ifname; elements = { " .. table.concat(elems, ", ") .. " }; }",
    "\tchain zpost {",
    "\t\ttype filter hook postrouting priority mangle; policy accept;",
    "\t\tmeta mark & 0x40000000 != 0 return",
    "\t\toifname @wan tcp dport { 80, 443 } ct original packets 1-6 queue num " .. q .. " bypass",
    "\t}",
    "\tchain zpre {",
    "\t\ttype filter hook prerouting priority -140; policy accept;",
    "\t\tiifname @wan ip6 flowlabel 0 tcp sport { 80, 443 } tcp flags & rst == rst drop",
    "\t\tiifname @wan meta nfproto ipv4 tcp sport { 80, 443 } tcp flags & rst == rst ct reply packets 2-4 drop",
    "\t}",
    "\tchain zfwd {",
    "\t\ttype filter hook forward priority filter - 1; policy accept;",
    "\t\toifname @wan udp dport 443 reject",
    "\t}",
    "\tchain zout {",
    "\t\ttype filter hook output priority filter - 1; policy accept;",
    "\t\toifname @wan udp dport 443 reject",
    "\t}",
    "}",
  }, "\n") .. "\n"
end

function M.fastpath_handles(nft_text)
  local handles = {}
  for line in tostring(nft_text or ""):gmatch("[^\n]+") do
    if line:find(M.FASTPATH_TAG, 1, true) then
      local h = line:match("# handle (%d+)")
      if h then handles[#handles + 1] = tonumber(h) end
    end
  end
  return handles
end

function M.apply_fastpath(enable)
  local list = sys.sh("nft -a list chain inet fw4 forward")
  for _, h in ipairs(M.fastpath_handles(list)) do
    sys.exec("nft delete rule inet fw4 forward handle " .. h .. " >/dev/null 2>&1")
  end
  if enable then
    sys.exec('nft insert rule inet fw4 forward ct state established ct original proto-dst "{ 80, 443 }" ct original packets 1-12 accept comment "\\"' .. M.FASTPATH_TAG .. '\\"" >/dev/null 2>&1')
  end
  return true
end

local function wan_devs()
  local seen, devs = {}, {}
  local z = sys.sh("fw4 -q zone wan")
  for d in z:gmatch("%S+") do if not seen[d] then seen[d] = true; devs[#devs + 1] = d end end
  if #devs == 0 then
    local w = sys.ubus("network.interface", "dump")
    for _, x in ipairs(type(w) == "table" and type(w.interface) == "table" and w.interface or {}) do
      if x.interface == "wan" or x.interface == "wan6" then
        local dv = x.l3_device or x.device
        if dv and not seen[dv] then seen[dv] = true; devs[#devs + 1] = dv end
      end
    end
  end
  table.sort(devs)
  return devs
end

local function bin_nfqws()
  if sys.exists("/usr/bin/nfqws") then return "/usr/bin/nfqws" end
  local p = (sys.sh("which nfqws") or ""):match("^(%S+)")
  return (p and p ~= "" and sys.exists(p)) and p or nil
end

function M.status(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local RUN = ctx.run or cfg.run_dir or "/tmp/jiospidown"
  local DATA = ctx.data or cfg.data_dir or ((ctx.base or ".") .. "/data")
  local st = sys.loadjson(DATA .. "/zapret.json", {})
  local idx = tonumber(st.strategy_idx) or 1
  local strat = M.STRATEGIES[idx] or M.STRATEGIES[1]
  local bin = bin_nfqws()
  local tbl = sys.sh("nft list tables"):find("table inet " .. M.TABLE, 1, true) ~= nil
  local pid = (sys.sh("pidof nfqws") or ""):match("%d+") ~= nil
  local find = sys.loadjson(RUN .. "/zapret-find.json", { state = "none" })
  local strats = {}
  for i, x in ipairs(M.STRATEGIES) do strats[i] = { idx = i, name = x.name } end
  return {
    installed = bin ~= nil, running = tbl and pid, enabled = st.enabled == true,
    strategy_idx = idx, strategy_name = strat.name, strategies = strats,
    hosts = st.hosts or M.TEST_DEFAULT, find = find,
  }
end

local function start_nfqws(opts, RUN)
  local bin = bin_nfqws(); if not bin then return nil, "nfqws_not_installed" end
  local script, err = M.nft_rules(wan_devs(), M.QNUM)
  if not script then return nil, err end
  local pf = RUN .. "/zapret.nft"
  sys.writef(pf, script)
  sys.exec("nft delete table inet " .. M.TABLE .. " >/dev/null 2>&1; nft -f " .. pf .. " >/dev/null 2>&1")
  M.apply_fastpath(true)
  sys.exec("killall nfqws >/dev/null 2>&1; (" .. bin .. " --qnum=" .. M.QNUM .. " " .. opts .. " </dev/null >/dev/null 2>&1 &)")
  sys.sleep(0.3)
  return (sys.sh("pidof nfqws") or ""):match("%d+") ~= nil
end

local function stop_nfqws()
  sys.exec("killall nfqws >/dev/null 2>&1")
  M.apply_fastpath(false)
  sys.exec("nft delete table inet " .. M.TABLE .. " >/dev/null 2>&1")
  return true
end

M.KINDS = {
  zapret_idx = function(v)
    v = tonumber(v); if v and v >= 1 and v <= #M.STRATEGIES and v == math.floor(v) then return v end
    return nil, "strategy"
  end,
  zapret_hosts = function(v)
    if type(v) ~= "string" then return nil, "hosts" end
    local out = {}
    for h in v:lower():gmatch("%S+") do
      if h:match("^[a-z0-9%.%-]+$") and #h <= 128 then out[#out + 1] = h end
    end
    if #out == 0 or #out > 8 then return nil, "hosts" end
    return table.concat(out, " ")
  end,
}

M.COMMANDS = {
  zapret_set = { args = { enabled = "bool", strategy = "zapret_idx?" } },
  zapret_find = { args = { hosts = "zapret_hosts?" }, background = "zapret_find" },
}

function M.handlers(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local RUN = ctx.run or cfg.run_dir or "/tmp/jiospidown"
  local DATA = ctx.data or cfg.data_dir or ((ctx.base or ".") .. "/data")
  local H = {}

  function H.zapret_set(a)
    local st = sys.loadjson(DATA .. "/zapret.json", {})
    local idx = a.strategy or st.strategy_idx or 1
    st.enabled = a.enabled
    st.strategy_idx = idx
    sys.writef(DATA .. "/zapret.json", sys.json.stringify(st))
    if a.enabled then
      local strat = M.STRATEGIES[idx] or M.STRATEGIES[1]
      local ok, err = start_nfqws(strat.opts, RUN)
      if not ok then return nil, err or "start_failed" end
    else
      stop_nfqws()
    end
    return M.status(ctx)
  end

  function H.zapret_find(a)
    local bin = bin_nfqws(); if not bin then return nil, "nfqws_not_installed" end
    local st = sys.loadjson(DATA .. "/zapret.json", {})
    local hosts_str = a.hosts or st.hosts or M.TEST_DEFAULT
    local hosts = {}; for h in hosts_str:gmatch("%S+") do hosts[#hosts + 1] = h end
    local max_sc = #hosts * 2
    local was_on = st.enabled == true
    local function wfind(doc) sys.writef(RUN .. "/zapret-find.json", sys.json.stringify(doc)) end
    local function score_hosts()
      local sc = 0
      for _, h in ipairs(hosts) do
        for _ = 1, 2 do
          local code = sys.run_for("curl -s -o /dev/null --max-time 4 -w '%{http_code}' 'https://" .. h .. "/' 2>/dev/null || true", 5)
          if (code or ""):match("^%d%d%d$") and code ~= "000" then sc = sc + 1 end
        end
      end
      return sc
    end
    stop_nfqws()
    local base_sc = score_hosts()
    local best_idx, best_sc, results = 1, -1, {}
    for i, x in ipairs(M.STRATEGIES) do
      wfind({ state = "running", step = i, total = #M.STRATEGIES, name = x.name, baseline = base_sc, max = max_sc, results = results })
      local sc = 0
      if start_nfqws(x.opts, RUN) then sc = score_hosts() end
      stop_nfqws()
      results[#results + 1] = { idx = i, name = x.name, score = sc }
      if sc > best_sc then best_sc = sc; best_idx = i end
      if sc >= max_sc then break end
    end
    if best_sc > base_sc then st.strategy_idx = best_idx; st.hosts = hosts_str end
    sys.writef(DATA .. "/zapret.json", sys.json.stringify(st))
    if was_on then start_nfqws((M.STRATEGIES[st.strategy_idx or 1] or M.STRATEGIES[1]).opts, RUN) end
    local fin = { state = "done", step = #results, total = #M.STRATEGIES, baseline = base_sc, max = max_sc,
                  best_idx = best_idx, best = M.STRATEGIES[best_idx].name, score = best_sc, results = results }
    wfind(fin)
    return fin
  end

  return H
end

return M
