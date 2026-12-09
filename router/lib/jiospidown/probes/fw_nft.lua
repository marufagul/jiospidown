-- probes/fw_nft: device blocking with nftables on fw4 routers, and flow offload detection.
-- Blocking lives in jiospidown's own `table inet jiospidown` (set `blocked` of ether_addr, a forward
-- chain at priority filter - 10, i.e. before fw4's forward chain). fw4 reloads only replace
-- `table inet fw4`, so the block survives them; the table is rebuilt atomically with `nft -f`.
-- Running before fw4 matters with flow offload: a dropped packet never reaches fw4's
-- `flow add @ft`, so a blocked device's new flows are not offloaded. Flows offloaded before the
-- block bypass the forward hook until they end; block(mac, ips) deletes them with `conntrack -D`
-- when the conntrack tool is installed (status().flush says so). Plan section 4 "firewall", 8.1, 10.
--
--   detect(ctx) -> score, reason   80 nft + fw4, 60 nft without fw4, 0 no nft
--   new(ctx) -> fw_p
--     fw_p:sync(macs) -> true | nil, reason       macs: list, or set mac -> true; rebuilds the table
--     fw_p:block(mac, ips) fw_p:unblock(mac) -> true | nil, reason   ips optional (conntrack flush)
--     fw_p:list() -> { mac, ... }                  elements of the set (sorted), {} when no table
--     fw_p:offload() -> { software, hardware, wed, flowtable, devices = {}, uci_software, uci_hardware }
--        booleans, nil = unknown. software: an fw4 flowtable exists; hardware: it has `flags offload`;
--        wed: MediaTek WED module parameter (mt7915e / mt7996e wed_enable)
--     fw_p:status() -> { fw4, table, count, flush = "conntrack" | nil }
--   pure (tests): script(macs) parse_set(text) parse_flowtables(text) offload_from(fw_secs, flowtables, wed_texts)
local sys = require "jiospidown.sys"
local U = require "jiospidown.probes.putil"

local M = { DOMAIN = "fw", SRC = "nft", TABLE = "jiospidown", SET = "blocked", NFT = "/usr/sbin/nft",
            CONNTRACK = "/usr/sbin/conntrack",
            WED = { "/sys/module/mt7915e/parameters/wed_enable", "/sys/module/mt7996e/parameters/wed_enable" } }

local function maclist(macs)
  local l, seen = {}, {}
  if type(macs) ~= "table" then return l end
  local function add(m) m = U.mac(m); if m and not seen[m] then seen[m] = true; l[#l + 1] = m end end
  for k, v in pairs(macs) do
    if type(k) == "number" then add(v) elseif v then add(k) end
  end
  table.sort(l)
  return l
end
M.maclist = maclist

-- the whole table as one nft -f transaction ("table" + "delete table" makes the delete safe when absent)
function M.script(macs)
  local l = maclist(macs)
  local s = { "table inet " .. M.TABLE, "delete table inet " .. M.TABLE, "table inet " .. M.TABLE .. " {",
              "\tset " .. M.SET .. " {", "\t\ttype ether_addr" }
  if #l > 0 then s[#s + 1] = "\t\telements = { " .. table.concat(l, ", ") .. " }" end
  s[#s + 1] = "\t}"
  s[#s + 1] = "\tchain forward {"
  s[#s + 1] = "\t\ttype filter hook forward priority filter - 10; policy accept;"
  s[#s + 1] = "\t\tether saddr @" .. M.SET .. " counter drop comment \"jiospidown device block\""
  s[#s + 1] = "\t}"
  s[#s + 1] = "}"
  return table.concat(s, "\n") .. "\n"
end

-- `nft list set inet jiospidown blocked` -> sorted MACs
function M.parse_set(text)
  local body = (text or ""):match("elements%s*=%s*{(.-)}")
  local l = {}
  for m in (body or ""):gmatch("%x%x:%x%x:%x%x:%x%x:%x%x:%x%x") do l[#l + 1] = m:lower() end
  table.sort(l)
  return l
end

-- `nft list flowtables` (or `nft list ruleset`, or `fw4 print`) -> { { name, family, table, devices, hw, counter } }
function M.parse_flowtables(text)
  local out = {}
  local fam, tbl
  local cur
  for line in (text or ""):gmatch("[^\n]+") do
    local f, t = line:match("^%s*table%s+(%S+)%s+(%S+)%s*{")
    if f then fam, tbl = f, t end
    local name = line:match("^%s*flowtable%s+(%S+)%s*{")
    if name then cur = { name = name, family = fam, table = tbl, devices = {}, hw = false, counter = false }; out[#out + 1] = cur
    elseif cur then
      if line:match("^%s*}") then cur = nil
      else
        local devs = line:match("devices%s*=%s*{(.-)}")
        if devs then for d in devs:gmatch("[^%s,\"]+") do cur.devices[#cur.devices + 1] = d end end
        local fl = line:match("^%s*flags%s+([^;]+)")
        if fl and fl:find("offload", 1, true) then cur.hw = true end
        if line:match("^%s*counter%s*;?%s*$") then cur.counter = true end
      end
    end
  end
  return out
end

-- fw: parsed `uci show firewall`; fts: parse_flowtables(); wed: texts of the WED parameters (nil = absent)
function M.offload_from(fw, fts, wed)
  local d = U.find(fw, "defaults")
  local o = d and d.o or {}
  local r = { uci_software = o.flow_offloading == "1", uci_hardware = o.flow_offloading_hw == "1", devices = {} }
  local ft
  for _, f in ipairs(fts or {}) do if f.table == "fw4" or not ft then ft = f end end
  if fts then
    r.software = ft ~= nil
    r.hardware = ft ~= nil and ft.hw or false
    if ft then r.flowtable = ft.name; r.devices = ft.devices end
  else
    r.software, r.hardware = r.uci_software, r.uci_hardware and r.uci_software
  end
  for _, t in ipairs(wed or {}) do
    if t then
      local v = t:match("^%s*(%S)")
      if v == "Y" or v == "1" then r.wed = true elseif r.wed == nil and (v == "N" or v == "0") then r.wed = false end
    end
  end
  return r
end

function M.detect()
  if not sys.exists(M.NFT) then return 0, "nft is not installed" end
  local t = sys.sh("nft list tables")
  if t:find("table inet fw4", 1, true) then return 80, "nftables with fw4" end
  return 60, "nftables without fw4"
end

function M.new(ctx)
  local run = (ctx and ctx.cfg and ctx.cfg.run_dir) or "/tmp/jiospidown"
  local o = {}
  local function nft(args)
    local out = sys.run("nft " .. args .. " 2>&1")
    if out ~= "" then return nil, (out:gsub("%s+$", "")) end
    return true
  end
  function o:sync(macs)
    local p = run .. "/fw-block.nft"
    if not sys.writef(p, M.script(macs)) then return nil, "cannot write " .. p end
    return nft("-f " .. p)
  end
  function o:block(mac, ips)
    mac = U.mac(mac); if not mac then return nil, "bad mac" end
    local ok, err = nft("add element inet " .. M.TABLE .. " " .. M.SET .. " { " .. mac .. " }")
    if not ok then
      -- no table yet (fw reload by hand, first start): rebuild with this MAC
      local cur = self:list(); cur[#cur + 1] = mac
      ok, err = self:sync(cur)
    end
    if ok and type(ips) == "table" and sys.exists(M.CONNTRACK) then
      for _, ip in ipairs(ips) do
        if type(ip) == "string" and ip:match("^[%x:%.]+$") then
          sys.exec("conntrack -D -s " .. ip .. " >/dev/null 2>&1; conntrack -D -d " .. ip .. " >/dev/null 2>&1")
        end
      end
    end
    return ok, err
  end
  function o:unblock(mac)
    mac = U.mac(mac); if not mac then return nil, "bad mac" end
    local ok, err = nft("delete element inet " .. M.TABLE .. " " .. M.SET .. " { " .. mac .. " }")
    if not ok and not err:find("No such file", 1, true) then return nil, err end
    return true
  end
  function o:list() return M.parse_set(sys.sh("nft list set inet " .. M.TABLE .. " " .. M.SET)) end
  function o:offload()
    local fw = U.uci(sys.uci_show("firewall"))
    local txt = sys.sh("nft list flowtables")
    local wed = {}
    for i, p in ipairs(M.WED) do wed[i] = sys.readf(p) or false end
    return M.offload_from(fw, txt ~= "" and M.parse_flowtables(txt) or nil, wed)
  end
  function o:status()
    local t = sys.sh("nft list tables")
    return { fw4 = t:find("table inet fw4", 1, true) ~= nil, table = t:find("table inet " .. M.TABLE, 1, true) ~= nil,
             count = #self:list(), flush = sys.exists(M.CONNTRACK) and "conntrack" or nil }
  end
  return o
end

return M
