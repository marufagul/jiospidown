#!/usr/bin/lua
-- Old entry point, kept for one release so anything that still starts collector.lua
-- (an old boot hook, a habit) gets jiospidownd.lua.
local here = (arg and arg[0] or ""):match("^(.*)/[^/]*$") or "."
arg[0] = here .. "/jiospidownd.lua"; dofile(arg[0])
