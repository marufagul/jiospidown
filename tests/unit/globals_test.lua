-- Static guard: no Lua file under router/ reads an undefined global or writes any global.
-- A typo in a code path the golden fixtures never reach would otherwise only show up on a
-- router, as an error in err.log. Uses `luac -l` (installed in the test images).
local T = ...
local ALLOWED = {}
for w in ([[_G _VERSION arg assert collectgarbage coroutine debug dofile error getfenv getmetatable io ipairs
  load loadfile loadstring math module next os package pairs pcall print rawequal rawget rawset require select
  setfenv setmetatable string table tonumber tostring type unpack xpcall]]):gmatch("%S+") do ALLOWED[w] = true end

local have = T.sh("command -v luac 2>/dev/null") ~= ""
local files = {}
for f in T.sh("cd " .. T.ROOT .. " && find router -name '*.lua' | sort"):gmatch("[^\n]+") do files[#files + 1] = f end

for _, f in ipairs(files) do
  T.test("globals: " .. f, function()
    if not have then T.skip("luac not installed") end
    local out = T.sh("luac -p -l " .. T.ROOT .. "/" .. f .. " 2>&1")
    T.ok(out:find("main <", 1, true), "luac listing: " .. out:sub(1, 300))
    local bad = {}
    for line in out:gmatch("[^\n]+") do
      local op, name = line:match("%s(%u+GLOBAL)%s.-;%s*(.-)%s*$")
      if op == "SETGLOBAL" or (op == "GETGLOBAL" and not ALLOWED[name]) then
        bad[#bad + 1] = op .. " " .. name .. "  (" .. (line:match("%[(%d+)%]") or "?") .. ")"
      end
    end
    T.eq(table.concat(bad, ", "), "", "globals in " .. f)
  end)
end
