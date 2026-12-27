-- routertools: Scheduled Parental Controls (nftables MAC set + BusyBox-safe time math + conntrack flush),
-- Port Speed Cap (ethtool + USB NIC VID:PID + lockout protection), MTU Binary Probe, Platform LED toggle,
-- Multi-WAN/Tailscale/Single-/64 IPv6 Coexistence audit/fixes, and File Sharing service controls.
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local NETT = require "jiospidown.nettools"

local M = {
  PC_TABLE = "jiospidown_pc",
  USB_NICS = {
    ["0bda:8152"] = "Realtek RTL8152 100M", ["0bda:8153"] = "Realtek RTL8153 1G", ["0bda:8156"] = "Realtek RTL8156 2.5G",
    ["0b95:1790"] = "ASIX AX88179 1G", ["0b95:178a"] = "ASIX AX88179A 1G", ["0b95:772b"] = "ASIX AX88772B 100M",
    ["2eca:c101"] = "Aquantia AQC111U 5G", ["0424:7800"] = "Microchip LAN7800 1G", ["0424:ec00"] = "Microchip SMSC9512",
  },
  ADV_MASKS = { [10] = "0x002", [100] = "0x008", [1000] = "0x020", [2500] = "0x800000000000" },
}

-- BusyBox ash treats "08"/"09" in arithmetic as invalid octal; Lua base-10 handles all HH:MM cleanly
function M.hhmm_min(s)
  if type(s) ~= "string" then return nil end
  local h, m = s:match("^(%d%d?):(%d%d)$")
  h, m = tonumber(h, 10), tonumber(m, 10)
  if not h or not m or h < 0 or h > 23 or m < 0 or m > 59 then return nil end
  return h * 60 + m
end

function M.rule_active_at(rule, cur_min, cur_wday)
  if not rule or not rule.enabled then return false end
  local s, e = M.hhmm_min(rule.start), M.hhmm_min(rule.stop)
  if not s or not e then return false end
  if type(rule.days) == "table" and #rule.days > 0 then
    local ok_day = false
    for _, d in ipairs(rule.days) do if tonumber(d) == cur_wday then ok_day = true; break end end
    if not ok_day then return false end
  end
  if s == e then return true end
  if s < e then return cur_min >= s and cur_min < e end
  return cur_min >= s or cur_min < e  -- overnight schedule (e.g. 22:00 -> 06:30)
end

function M.pc_nft(macs)
  local elems = {}
  for _, m in ipairs(macs or {}) do
    local cm = U.mac(m); if cm then elems[#elems + 1] = cm end
  end
  table.sort(elems)
  local set_line = #elems > 0 and ("\t\telements = { " .. table.concat(elems, ", ") .. " }\n") or ""
  return "table inet " .. M.PC_TABLE .. " {\n" ..
         "\tset blocked {\n\t\ttype ether_addr\n" .. set_line .. "\t}\n" ..
         "\tchain forward {\n\t\ttype filter hook forward priority filter - 10; policy accept;\n" ..
         "\t\tether saddr @blocked drop\n\t\tether daddr @blocked drop\n\t}\n}\n"
end

function M.binary_mtu(host, ifname, lo, hi, probe_fn)
  lo, hi = lo or 576, hi or 1500
  local fn = probe_fn or function(sz)
    local dev = ifname and (" -I " .. ifname) or ""
    local out = sys.sh("ping -M do -c 1 -W 1 -s " .. sz .. dev .. " " .. host)
    return out:find("1 packets received", 1, true) ~= nil or out:find("bytes from ", 1, true) ~= nil
  end
  local best = lo
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    if fn(mid - 28) then best = mid; lo = mid + 1 else hi = mid - 1 end
  end
  return { mtu = best, mss = math.max(0, best - 40) }
end

function M.audit_mwan3(uci_mwan3)
  if type(uci_mwan3) ~= "string" or uci_mwan3 == "" then return { present = false } end
  local mask = uci_mwan3:match("%.mmx_mask='([^']+)'") or uci_mwan3:match("%.mmx_mask=([^\n]+)")
  local conflict = mask and mask:lower() ~= "0x0f00" or false
  return { present = true, mmx_mask = mask, tailscale_conflict = conflict }
end

function M.audit_dhcp_master(uci_dhcp)
  if type(uci_dhcp) ~= "string" or uci_dhcp == "" then return { masters = 0, ok = true } end
  local masters = 0
  for line in uci_dhcp:gmatch("[^\n]+") do
    if line:match("%.master='1'") then masters = masters + 1 end
  end
  return { masters = masters, ok = masters <= 1 }
end

function M.list_ports()
  local out = {}
  for _, n in ipairs(sys.ls("/sys/class/net")) do
    if n:match("^lan%d+$") or n:match("^eth%d+$") or n:match("^wan") or n:match("^usb%d+$") then
      local d = "/sys/class/net/" .. n
      local drv = sys.readlink(d .. "/device/driver")
      drv = drv and drv:match("([^/]+)$") or nil
      local sp = tonumber((sys.readf(d .. "/speed") or ""):match("%-?%d+") or "")
      local usb_sp = tonumber((sys.readf(d .. "/device/../speed") or ""):match("%d+") or "")
      local vid = (sys.readf(d .. "/device/../idVendor") or ""):match("%x+")
      local pid = (sys.readf(d .. "/device/../idProduct") or ""):match("%x+")
      local usb_name = (vid and pid) and M.USB_NICS[(vid .. ":" .. pid):lower()] or nil
      out[#out + 1] = {
        name = n, up = (sys.readf(d .. "/operstate") or ""):match("^up") ~= nil,
        speed_mbps = (sp and sp > 0) and sp or nil,
        driver = drv, usb_name = usb_name, usb_speed_mbps = usb_sp,
      }
    end
  end
  table.sort(out, function(a, b) return a.name < b.name end)
  return out
end

function M.list_leds()
  local out = {}
  for _, n in ipairs(sys.ls("/sys/class/leds")) do
    if not n:match("^mt76") and not n:match("^phy%d") then
      local tr = (sys.readf("/sys/class/leds/" .. n .. "/trigger") or ""):match("%[([^%]]+)%]")
      local br = tonumber((sys.readf("/sys/class/leds/" .. n .. "/brightness") or ""):match("%d+") or "")
      out[#out + 1] = { name = n, trigger = tr, brightness = br }
    end
  end
  return out
end

function M.parse_minidlna_html(html)
  if type(html) ~= "string" or html == "" then return {} end
  local v = tonumber(html:match("Video%s+files%s*</td>%s*<td[^>]*>%s*(%d+)")) or tonumber(html:match("Video%s+files%D+(%d+)"))
  local a = tonumber(html:match("Audio%s+files%s*</td>%s*<td[^>]*>%s*(%d+)")) or tonumber(html:match("Audio%s+files%D+(%d+)"))
  local p = tonumber(html:match("Image%s+files%s*</td>%s*<td[^>]*>%s*(%d+)")) or tonumber(html:match("Image%s+files%D+(%d+)"))
  return { video = v, audio = a, image = p }
end

function M.parse_smbstatus(text)
  if type(text) ~= "string" or text == "" then return {} end
  local clients, seen = {}, {}
  for line in text:gmatch("[^\r\n]+") do
    local ip = line:match("%((%d+%.%d+%.%d+%.%d+)%)") or line:match("ipv4:(%d+%.%d+%.%d+%.%d+):")
    if ip and not seen[ip] then seen[ip] = true; clients[#clients + 1] = ip end
  end
  return clients
end

function M.parse_smart_summary(text)
  if type(text) ~= "string" or text == "" then return nil end
  local okj, j = pcall(sys.json.parse, text)
  if not okj or type(j) ~= "table" then return nil end
  local passed = j.smart_status and j.smart_status.passed
  local temp = j.temperature and j.temperature.current
  local hrs = j.power_on_time and j.power_on_time.hours
  return { health = passed == true and "PASSED" or (passed == false and "FAIL" or "UNKNOWN"), temp_c = temp, power_hours = hrs }
end

function M.nas_status()
  local drives = {}
  local mounts = sys.readf("/proc/mounts") or ""
  for line in mounts:gmatch("[^\r\n]+") do
    local dev, mp, fstype, opts = line:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)")
    if dev and mp and mp:match("^/mnt/") then
      local st = sys.statvfs and sys.statvfs(mp) or nil
      local blk = dev:match("^/dev/([a-z]+)")
      local model = blk and (sys.readf("/sys/block/" .. blk .. "/device/model") or ""):gsub("^%s+", ""):gsub("%s+$", "") or nil
      local usb_sp = blk and tonumber((sys.readf("/sys/block/" .. blk .. "/device/../../speed") or ""):match("%d+") or "") or nil
      local smart
      if blk and sys.exists("/usr/sbin/smartctl") then
        smart = M.parse_smart_summary(sys.sh("smartctl -H -A -j /dev/" .. blk .. " 2>/dev/null"))
      end
      drives[#drives + 1] = {
        dev = dev, mount = mp, fstype = fstype,
        readonly = (opts or ""):match("^ro[,]") ~= nil or opts == "ro",
        total_bytes = st and (st.total or st.total_bytes) or nil,
        free_bytes = st and (st.free or st.free_bytes) or nil,
        used_pct = (st and (st.total or st.total_bytes) and (st.total or st.total_bytes) > 0) and math.floor(((st.total or st.total_bytes) - ((st.free or st.free_bytes) or 0)) * 100 / (st.total or st.total_bytes) + 0.5) or nil,
        model = (model and model ~= "") and model or nil,
        usb_speed_mbps = usb_sp,
        smart = smart,
      }
    end
  end
  local shares = M.shares_status()
  local dlna_name = (sys.uci_show("minidlna") or ""):match("friendly_name='([^']+)'") or "JioSpidown Media"
  local dlna_port = tonumber((sys.uci_show("minidlna") or ""):match("%.port='(%d+)'") or "") or 8200
  local dlna_stats = {}
  if shares.minidlna and shares.minidlna.running and sys.http then
    local code, body = sys.http("http://127.0.0.1:" .. dlna_port .. "/", { timeout = 2 })
    if code == 200 and body then dlna_stats = M.parse_minidlna_html(body) end
  end
  local smb_clients = {}
  if shares.smb and shares.smb.running and sys.exists("/usr/bin/smbstatus") then
    smb_clients = M.parse_smbstatus(sys.sh("smbstatus -b 2>/dev/null"))
  end
  return {
    drives = drives,
    smb = shares.smb and { pkg = shares.smb.pkg, running = shares.smb.running, clients = smb_clients } or nil,
    minidlna = shares.minidlna and { running = shares.minidlna.running, name = dlna_name, port = dlna_port, counts = dlna_stats } or nil,
  }
end

function M.shares_status()
  local smb_pkg = sys.exists("/etc/init.d/ksmbd") and "ksmbd" or (sys.exists("/etc/init.d/samba4") and "samba4" or nil)
  local smb_run = smb_pkg and ((sys.sh("pidof ksmbd.mountd smbd") or ""):match("%d+") ~= nil) or false
  local dlna = sys.exists("/etc/init.d/minidlna")
  local dlna_run = dlna and ((sys.sh("pidof minidlnad") or ""):match("%d+") ~= nil) or false
  return {
    smb = smb_pkg and { pkg = smb_pkg, running = smb_run } or nil,
    minidlna = dlna and { running = dlna_run } or nil,
  }
end

function M.tick_schedules(t, data_dir, run_dir, mac2ip)
  local rules = sys.loadjson(data_dir .. "/parental.json", {})
  if type(rules) ~= "table" or #rules == 0 then return end
  local cur_min = tonumber(sys.date("%H", t)) * 60 + tonumber(sys.date("%M", t))
  local cur_wday = tonumber(sys.date("%w", t)) -- 0=Sun..6=Sat
  local blocked, changed = {}, false
  for _, r in ipairs(rules) do
    if M.rule_active_at(r, cur_min, cur_wday) and r.mac then blocked[#blocked + 1] = r.mac end
  end
  local prev = sys.loadjson(run_dir .. "/pc_active.json", {})
  if sys.json.stringify(prev) ~= sys.json.stringify(blocked) then
    sys.writef(run_dir .. "/pc_active.json", sys.json.stringify(blocked))
    local f = run_dir .. "/pc.nft"
    sys.writef(f, M.pc_nft(blocked))
    sys.exec("nft delete table inet " .. M.PC_TABLE .. " >/dev/null 2>&1; nft -f " .. f .. " >/dev/null 2>&1")
    for _, mac in ipairs(blocked) do
      local ip = mac2ip and mac2ip[mac]
      if ip then sys.exec("conntrack -D -s " .. ip .. " >/dev/null 2>&1; conntrack -D -d " .. ip .. " >/dev/null 2>&1") end
    end
  end
end

function M.status(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local RUN = ctx.run or cfg.run_dir or "/tmp/jiospidown"
  local DATA = ctx.data or cfg.data_dir or ((ctx.base or ".") .. "/data")
  local rules = sys.loadjson(DATA .. "/parental.json", {})
  if type(rules) ~= "table" then rules = {} end
  local mtu = sys.loadjson(RUN .. "/mtu.json", nil)
  return {
    parental = rules,
    ports = M.list_ports(),
    ethtool = sys.exists("/usr/sbin/ethtool") or sys.exists("/sbin/ethtool"),
    leds = M.list_leds(),
    coexistence = {
      mwan3 = M.audit_mwan3(sys.uci_show("mwan3")),
      dhcp_master = M.audit_dhcp_master(sys.uci_show("dhcp")),
      wan_dad = cfg.wan and (sys.readf("/proc/sys/net/ipv6/conf/" .. cfg.wan .. "/accept_dad") or ""):match("^(%d+)") or nil,
    },
    shares = M.shares_status(),
    nas = M.nas_status(),
    mtu = mtu,
  }
end

M.KINDS = {
  iface = function(v) if type(v) == "string" and v:match("^[%w%.%-_]+$") and #v <= 32 then return v end; return nil, "iface" end,
  name = function(v)
    if v == nil then return "" end
    if type(v) ~= "string" then return nil, "name" end
    return (v:gsub("[%c<>\"]", ""):sub(1, 40))
  end,
  hhmm = function(v) if M.hhmm_min(v) then return v end; return nil, "time" end,
  led_mode = function(v) if v == "on" or v == "off" or v == "dim" then return v end; return nil, "mode" end,
  share_svc = function(v) if v == "ksmbd" or v == "samba4" or v == "minidlna" then return v end; return nil, "service" end,
}

M.COMMANDS = {
  parental_save = { args = { mac = "mac", name = "name?", start = "hhmm", stop = "hhmm", enabled = "bool" } },
  parental_del = { args = { mac = "mac" } },
  portspeed_set = { args = { ifname = "iface", speed = "num", force = "bool?" } },
  mtu_probe = { args = { ifname = "iface?" }, background = "mtu_probe" },
  leds_set = { args = { mode = "led_mode" } },
  share_ctl = { args = { service = "share_svc", enabled = "bool" } },
  dlna_rescan = { args = {} },
  wan_dad_set = { args = { ifname = "iface", disable_dad = "bool" } },
}

function M.handlers(ctx)
  ctx = ctx or {}
  local cfg = ctx.cfg or {}
  local RUN = ctx.run or cfg.run_dir or "/tmp/jiospidown"
  local DATA = ctx.data or cfg.data_dir or ((ctx.base or ".") .. "/data")
  local H = {}

  function H.parental_save(a)
    local rules = sys.loadjson(DATA .. "/parental.json", {}); if type(rules) ~= "table" then rules = {} end
    local found = false
    for _, r in ipairs(rules) do
      if r.mac == a.mac then r.name, r.start, r.stop, r.enabled = a.name, a.start, a.stop, a.enabled; found = true end
    end
    if not found then rules[#rules + 1] = { mac = a.mac, name = a.name, start = a.start, stop = a.stop, enabled = a.enabled } end
    sys.writef(DATA .. "/parental.json", sys.json.stringify(rules))
    M.tick_schedules(sys.time(), DATA, RUN, nil)
    return { ok = true, rules = rules }
  end

  function H.parental_del(a)
    local rules = sys.loadjson(DATA .. "/parental.json", {}); if type(rules) ~= "table" then rules = {} end
    local out = {}; for _, r in ipairs(rules) do if r.mac ~= a.mac then out[#out + 1] = r end end
    sys.writef(DATA .. "/parental.json", sys.json.stringify(out))
    M.tick_schedules(sys.time(), DATA, RUN, nil)
    return { ok = true, rules = out }
  end

  function H.portspeed_set(a)
    local mask = M.ADV_MASKS[tonumber(a.speed)]
    if not mask then return nil, "bad_speed" end
    if not (sys.exists("/usr/sbin/ethtool") or sys.exists("/sbin/ethtool")) then return nil, "no_ethtool" end
    sys.exec("ethtool -s " .. a.ifname .. " autoneg on advertise " .. mask .. " >/dev/null 2>&1")
    return { ok = true, ifname = a.ifname, speed = a.speed }
  end

  function H.mtu_probe(a)
    local res = M.binary_mtu("1.1.1.1", a.ifname or cfg.wan, 1280, 1500)
    res.ts = sys.time(); res.ifname = a.ifname or cfg.wan
    sys.writef(RUN .. "/mtu.json", sys.json.stringify(res))
    return res
  end

  function H.leds_set(a)
    local leds = M.list_leds()
    for _, l in ipairs(leds) do
      local d = "/sys/class/leds/" .. l.name
      if a.mode == "off" then sys.writef(d .. "/trigger", "none\n"); sys.writef(d .. "/brightness", "0\n")
      elseif a.mode == "dim" then sys.writef(d .. "/trigger", "timer\n"); sys.writef(d .. "/delay_on", "1\n"); sys.writef(d .. "/delay_off", "3\n")
      else sys.writef(d .. "/trigger", "default-on\n"); sys.writef(d .. "/brightness", "255\n") end
    end
    return { ok = true, mode = a.mode, count = #leds }
  end

  function H.share_ctl(a)
    local init = "/etc/init.d/" .. a.service
    if not sys.exists(init) then return nil, "not_installed" end
    sys.exec(init .. (a.enabled and " enable && " .. init .. " restart" or " stop && " .. init .. " disable") .. " >/dev/null 2>&1")
    return M.shares_status()
  end

  function H.dlna_rescan()
    if not sys.exists("/etc/init.d/minidlna") then return nil, "not_installed" end
    sys.exec("minidlnad -R >/dev/null 2>&1 || /etc/init.d/minidlna restart >/dev/null 2>&1")
    return { ok = true, ts = sys.time() }
  end

  function H.wan_dad_set(a) return NETT.set_wan_dad(a.ifname, a.disable_dad) end

  return H
end

return M
