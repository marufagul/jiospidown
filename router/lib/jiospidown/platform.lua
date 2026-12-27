-- platform: what this firmware can do about packages, answered once for setup, the doctor and
-- remote access (plan 16.3, 17.2).
--
-- The profile says which firmware it is (profiles/*.lua): `firmware.openwrt` for OpenWrt, only
-- `firmware.vendor` for vendor firmware; `install` lists how jiospidown gets onto it ("apk", "ipk",
-- "tarball"). Vendor firmware, or a profile whose install list has no package format, gets the
-- "none" adapter. Otherwise the package manager on the router picks the adapter (apk first), and
-- a router with neither is vendor firmware too, whatever the profile says.
--
--   open{ sys, cfg | P } -> p
--   p.manager                     "apk" | "opkg" | "none"
--   p.firmware                    "openwrt" | "vendor"   (vendor: nothing can be installed)
--   p:install_cmd(pkgs)           "apk add a b" | "opkg install a b" | nil   (for fix texts and plans)
--   p:remove_cmd(pkgs)            "apk del a" | "opkg remove a" | nil
--   install_cmd(manager, pkgs), remove_cmd(manager, pkgs)   the same for a named manager
--   p:installed(pkg) -> bool
--   p:dry_run(pkg) -> { pkg, manager, source = "feed", packages = { { name, version, download, installed } },
--                       download_bytes, installed_bytes, estimated, already } | nil, why
--                     why: no_pkg_manager | offline | no_pkg. opkg lists only the download size: the
--                     installed size is estimated (OPKG_SIZE_FACTOR times it)
--   p:install(pkgs, { update, timeout }) -> output   update: refresh the package lists first;
--                                 timeout: stop it after that many seconds
--   p:remove(pkgs) -> output
--   declared(P) -> "openwrt" | "vendor"     what the profile alone says (doctor: which tested entries count)
--   parse_apk_simulate(text), parse_apk_query(text), parse_opkg_info(text)   pure; tests feed recorded output
local M = {}

M.OPKG_SIZE_FACTOR = 3   -- installed size of an .ipk, estimated (apk's real figures run 2.6 to 2.9x)
M.BIN = { apk = { "/usr/bin/apk", "/sbin/apk", "/bin/apk" }, opkg = { "/bin/opkg", "/usr/bin/opkg" } }

function M.declared(P)
  if type(P) ~= "table" then return "openwrt" end   -- no profile: generic
  return (type(P.firmware) == "table" and P.firmware.openwrt) and "openwrt" or "vendor"
end

-- the profile allows a package format (no install list: any)
local function allows(P, fmt)
  if type(P) ~= "table" or type(P.install) ~= "table" then return true end
  for _, x in ipairs(P.install) do if x == fmt then return true end end
  return false
end

------------------------------------------------------------------ parsers
-- apk 3 (OpenWrt 25.12): `apk add --simulate <pkg>` lists what would be installed
function M.parse_apk_simulate(text)
  local out = {}
  for name, ver in (text or ""):gmatch("Installing ([%w%._%+%-]+) %(([^)]+)%)") do out[#out + 1] = { name = name, version = ver } end
  local err = (text or ""):match("ERROR: ([^\n]+)")
  return out, err
end
-- `apk query --fields name,version,file-size,installed-size <names>`
function M.parse_apk_query(text)
  local out = {}
  for block in ((text or "") .. "\n\n"):gmatch("(.-)\n%s*\n") do
    local name = block:match("Name:%s*(%S+)")
    if name then
      out[name] = { version = block:match("Version:%s*(%S+)"), download = tonumber(block:match("File%-Size:%s*(%d+)")),
                    installed = tonumber(block:match("Installed%-Size:%s*(%d+)")) }
    end
  end
  return out
end
-- `opkg info <pkg>` (OpenWrt 24.10). Index files have Size (the .ipk) but no installed size.
function M.parse_opkg_info(text)
  local out = {}
  for block in ((text or "") .. "\n\n"):gmatch("(.-)\n%s*\n") do
    local name = block:match("Package:%s*(%S+)")
    if name then
      local deps = {}
      for d in (block:match("Depends:%s*([^\n]*)") or ""):gmatch("[^,]+") do
        local n = d:match("^%s*([%w%._%+%-]+)")
        if n then deps[#deps + 1] = n end
      end
      local status = block:match("Status:%s*([^\n]*)") or ""
      out[name] = { version = block:match("Version:%s*(%S+)"), download = tonumber(block:match("Size:%s*(%d+)")),
                    depends = deps, installed = status:find(" installed", 1, true) ~= nil and not status:find("not%-installed") }
    end
  end
  return out
end

------------------------------------------------------------------ adapters
local function names(pkgs)
  if type(pkgs) == "string" then pkgs = { pkgs } end
  for _, p in ipairs(pkgs) do assert(type(p) == "string" and p:match("^[%w][%w%-%.%+_]*$"), "package name") end
  return table.concat(pkgs, " ")
end

local A = {}

A.apk = {
  add = "apk add", del = "apk del", update = "apk update",
  installed = function(sys, pkg)
    return (sys.sh("apk query --installed --fields name " .. pkg) or ""):find("Name: " .. pkg, 1, true) ~= nil
  end,
  dry_run = function(self, sys, pkg, r)
    local out = sys.run("apk add --simulate " .. pkg .. " 2>&1")
    local list, err = M.parse_apk_simulate(out)
    if #list == 0 then
      if self.installed(sys, pkg) then r.already = true; return r end
      -- apk fetches its index itself; a failed fetch is a warning before "unable to select"
      if out:find("WARNING: fetching", 1, true) or out:find("[Nn]etwork") or out:find("DNS", 1, true) then return nil, "offline" end
      return nil, (err and err:find("unable to select", 1, true)) and "no_pkg" or "offline"
    end
    local n = {}
    for _, p in ipairs(list) do n[#n + 1] = p.name end
    local q = M.parse_apk_query(sys.sh("apk query --fields name,version,file-size,installed-size " .. table.concat(n, " ")))
    for _, p in ipairs(list) do
      local s = q[p.name] or {}
      r.packages[#r.packages + 1] = { name = p.name, version = p.version, download = s.download, installed = s.installed }
      r.download_bytes = r.download_bytes + (s.download or 0); r.installed_bytes = r.installed_bytes + (s.installed or 0)
    end
    return r
  end,
}

A.opkg = {
  add = "opkg install", del = "opkg remove", update = "opkg update",
  installed = function(sys, pkg)
    local i = M.parse_opkg_info(sys.sh("opkg info " .. pkg))[pkg]
    return i ~= nil and i.installed
  end,
  -- `opkg install --noaction` downloads the package, so walk the dependencies by hand
  dry_run = function(_, sys, pkg, r)
    if #sys.ls("/var/opkg-lists") == 0 then sys.sh("opkg update >/dev/null 2>&1") end
    local seen, todo = {}, { pkg }
    while #todo > 0 do
      local n = table.remove(todo, 1)
      if not seen[n] and n ~= "libc" and n ~= "kernel" then
        seen[n] = true
        local info = M.parse_opkg_info(sys.sh("opkg info " .. n))[n]
        if not info then
          if n == pkg then return nil, #sys.ls("/var/opkg-lists") == 0 and "offline" or "no_pkg" end
        elseif info.installed then
          if n == pkg then r.already = true; return r end
        else
          local inst = (info.download or 0) * M.OPKG_SIZE_FACTOR
          r.packages[#r.packages + 1] = { name = n, version = info.version, download = info.download, installed = inst }
          r.download_bytes = r.download_bytes + (info.download or 0); r.installed_bytes = r.installed_bytes + inst
          for _, d in ipairs(info.depends) do todo[#todo + 1] = d end
        end
      end
    end
    r.estimated = true
    return r
  end,
}

A.none = {
  installed = function() return false end,
  dry_run = function() return nil, "no_pkg_manager" end,
}

------------------------------------------------------------------ platform
local P_ = {}
P_.__index = P_

function M.open(o)
  o = o or {}
  local sys = o.sys or require "jiospidown.sys"
  local P = o.P or (o.cfg and o.cfg.P)
  local mgr = "none"
  if M.declared(P) == "openwrt" then
    for _, m in ipairs({ { "apk", "apk" }, { "opkg", "ipk" } }) do
      if mgr == "none" and allows(P, m[2]) then
        for _, p in ipairs(M.BIN[m[1]]) do if sys.exists(p) then mgr = m[1]; break end end
      end
    end
  end
  local db_path = mgr == "apk" and "/lib/apk/db/installed" or (mgr == "opkg" and "/usr/lib/opkg/status" or nil)
  local db_st = db_path and sys.stat and sys.stat(db_path) or nil
  local safety = mgr == "apk" and "Never run 'apk upgrade' on OpenWrt 25.12; install single packages or use sysupgrade/owut." or nil
  local writable = mgr ~= "none"
  return setmetatable({ sys = sys, manager = mgr, firmware = mgr == "none" and "vendor" or "openwrt", a = A[mgr],
                        db_path = db_path, db_mtime = db_st and db_st.mtime or 0, writable = writable, safety_note = safety }, P_)
end

-- the command lines, also for a manager named in a dry run's result (remote access plans)
function M.install_cmd(manager, pkgs) local a = A[manager or "none"] or A.none; return a.add and (a.add .. " " .. names(pkgs)) or nil end
function M.remove_cmd(manager, pkgs) local a = A[manager or "none"] or A.none; return a.del and (a.del .. " " .. names(pkgs)) or nil end
function P_:install_cmd(pkgs) return M.install_cmd(self.manager, pkgs) end
function P_:remove_cmd(pkgs) return M.remove_cmd(self.manager, pkgs) end
function P_:installed(pkg) names(pkg); return self.a.installed(self.sys, pkg) end

function P_:dry_run(pkg)
  names(pkg)
  local r = { pkg = pkg, source = "feed", packages = {}, download_bytes = 0, installed_bytes = 0, manager = self.manager ~= "none" and self.manager or nil }
  return self.a:dry_run(self.sys, pkg, r)
end

function P_:install(pkgs, o)
  if not self.a.add then return "" end
  local c = self:install_cmd(pkgs)
  if o and o.update then c = self.a.update .. " >/dev/null 2>&1; " .. c end
  if o and o.timeout and self.sys.run_for then return (self.sys.run_for(c .. " 2>&1", o.timeout)) end
  return self.sys.run(c .. " 2>&1")
end

function P_:remove(pkgs)
  if not self.a.del then return "" end
  return self.sys.run(self:remove_cmd(pkgs) .. " 2>&1")
end

return M
