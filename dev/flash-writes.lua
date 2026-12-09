#!/usr/bin/lua
-- Measure how much jiospidown writes to flash (plan section 9.3, phase 0). READ-ONLY: it only
-- stats files and reads /sys counters; it never writes outside /tmp.
--
--   lua flash-writes.lua <data dir> [minutes=60] [interval s=5]
--   e.g. on Airtel: lua /tmp/flash-writes.lua /tmp/app/<install dir>/data 1440
--
-- Every interval it stats each file under <data dir>. jiospidown always rewrites whole files
-- (write to .tmp, rename), so a file whose mtime or size changed counts as one write of its
-- new size. Two writes of one file inside one interval count once, so keep the interval below
-- the fastest writer (the black box: 10 s after a disconnect). At the end it prints bytes per
-- file and the total extrapolated to 24 h, plus the UBI erase counters before and after.
-- The collector also keeps its own count (sys.lua write accounting, run_dir/writes.json).
local fs = require "nixio.fs"
local nixio = require "nixio"
local DIR, MIN, IV = arg[1], tonumber(arg[2] or "60"), tonumber(arg[3] or "5")
assert(DIR, "usage: lua flash-writes.lua <data dir> [minutes] [interval]")

local function walk(d, out)
  local it = fs.dir(d); if not it then return out end
  for n in it do
    local p = d .. "/" .. n
    local st = fs.lstat(p)
    if st and st.type == "dir" then walk(p, out) elseif st and st.type == "reg" then out[p] = { st.mtime, st.size } end
  end
  return out
end
local function ubi()
  local o = {}
  for dev in (fs.dir("/sys/class/ubi") or function() end) do
    if dev:match("^ubi%d+$") then
      local function r(f) local h = io.open("/sys/class/ubi/" .. dev .. "/" .. f); if not h then return "?" end; local v = h:read("*l"); h:close(); return v end
      o[#o + 1] = string.format("%s max_ec=%s mean_ec=%s avail_eraseblocks=%s", dev, r("max_ec"), r("mean_ec"), r("avail_eraseblocks"))
    end
  end
  return table.concat(o, "; ")
end

local t0 = os.time()
local ubi0 = ubi()
local prev, per, n = walk(DIR, {}), {}, 0
while os.time() - t0 < MIN * 60 do
  nixio.nanosleep(IV, 0)
  local cur = walk(DIR, {})
  for p, v in pairs(cur) do
    local o = prev[p]
    if not o or o[1] ~= v[1] or o[2] ~= v[2] then
      local e = per[p] or { n = 0, b = 0 }; per[p] = e; e.n = e.n + 1; e.b = e.b + v[2]; n = n + 1
    end
  end
  prev = cur
end
local secs = os.time() - t0
local list, tot = {}, 0
for p, e in pairs(per) do list[#list + 1] = { p, e }; tot = tot + e.b end
table.sort(list, function(a, b) return a[2].b > b[2].b end)
print(string.format("%d s observed, %d writes, %d bytes -> %.1f MB per day", secs, n, tot, tot / secs * 86400 / 1e6))
for _, x in ipairs(list) do
  print(string.format("  %8d bytes  %4d writes  %s (now %d bytes)", x[2].b, x[2].n, x[1]:sub(#DIR + 2), prev[x[1]] and prev[x[1]][2] or 0))
end
print("UBI before: " .. ubi0)
print("UBI after:  " .. ubi())
