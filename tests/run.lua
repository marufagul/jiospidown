#!/usr/bin/lua
-- jiospidown test runner. Plain Lua 5.1, no dependencies (luci.jsonc and nixio are used where
-- the code under test needs them; run inside the OpenWrt test images, see dev/test.sh).
--
--   lua tests/run.lua              all tests in tests/unit/*.lua
--   lua tests/run.lua golden mdns  only files whose name contains one of the words
--
-- A test file is a chunk that receives T and calls T.test(name, fn). Assertions: T.eq, T.ok,
-- T.near, T.same (deep), T.match. The last line printed is the summary; the exit code is 1 if
-- anything failed.
local ROOT = (debug.getinfo(1, "S").source:match("^@(.*)/tests/run%.lua$")) or "."
if ROOT:sub(1, 1) ~= "/" then local p = io.popen("pwd"); ROOT = (p:read("*l") .. "/" .. ROOT):gsub("/%.$", ""); p:close() end
package.path = ROOT .. "/router/lib/?.lua;" .. ROOT .. "/tests/lib/?.lua;" .. package.path

local T = require "t"
T.ROOT = ROOT

local files = {}
local p = io.popen("ls " .. ROOT .. "/tests/unit/*.lua 2>/dev/null")
for f in p:read("*a"):gmatch("[^\n]+") do files[#files + 1] = f end
p:close()

local want = {}
for i = 1, #arg do want[#want + 1] = arg[i] end
local function wanted(f)
  if #want == 0 then return true end
  for _, w in ipairs(want) do if f:find(w, 1, true) then return true end end
  return false
end

local t0 = os.time()
for _, f in ipairs(files) do
  if wanted(f) then
    local name = f:match("([^/]+)%.lua$")
    T.file = name
    local chunk, err = loadfile(f)
    if not chunk then T.fail_file(name, err) else
      local ok, e = pcall(chunk, T)
      if not ok then T.fail_file(name, e) end
    end
  end
end

local rel = (io.open("/etc/openwrt_release") and io.open("/etc/openwrt_release"):read("*a") or ""):match("DISTRIB_RELEASE='([^']*)'") or "host"
io.write(string.format("\njiospidown tests: %d passed, %d failed, %d skipped (%s, OpenWrt %s, %d s)\n",
  T.passed, T.failed, T.skipped, _VERSION, rel, os.time() - t0))
os.exit(T.failed == 0 and 0 or 1)
