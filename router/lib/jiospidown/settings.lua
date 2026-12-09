-- settings: jiospidown's own settings (`config` sections in UCI file syntax), the one place that
-- decides where they live and how they are read and written. Every reader and writer (config.lua,
-- the CLI, setup, migrate, cloud sync, remote access) goes through here.
--
-- Where they live, decided once by where(): UCI /etc/config/jiospidown when that file exists (package
-- installs), else <base>/jiospidown.conf (tarball installs). An empty /etc/config/jiospidown next to an
-- existing jiospidown.conf counts as absent, so a stray empty file never splits readers and writers.
--
-- Adapters (same interface, same text editing):
--   uci     reads /etc/config/jiospidown, writes with `uci set / add_list / delete / commit`
--   file    reads and writes <base>/jiospidown.conf in place: one option or one section at a time,
--           so comments and the rest of the file stay as they are
--   memory  a string (tests, the setup wizard's preview)
--
--   where(base, sys) -> "uci" | "file", path
--   load(base[, o]) -> st        o = { sys, backend = "uci" | "file" | "memory", text (memory) }
--   st.src, st.path, st.text     backend, file, the text as it will be committed
--   section(st, name) -> { type, name, key, o } | nil
--                                the section named `name`, else the first unnamed one of that type
--   sections(st[, typ]) -> list  every section (of one type), in file order; key is the name, or
--                                "@<type>[<n>]" as `uci show` writes it for unnamed ones
--   get(st, sec, opt) -> value | nil   ("" reads as nil; a list is a table)
--   list(st, sec, opt) -> { string }   an option as a list (a single value is a list of one)
--   setup_state(st) -> "new" | "in_progress" | "complete"
--                                no `config setup` section: an install from before setup existed,
--                                which counts as complete; any other value reads as "new"
--   set(st, sec, typ, opt, val)  val: string, number, boolean ("1"/"0"), a list of strings, or nil
--                                (delete). Adds the section (named sec, type typ) when missing.
--   put(st, name, typ, o[, key, order])   replace a whole section with these options (section key:
--                                the one being replaced when it has another key, e.g. unnamed)
--   delete(st, key)  drop(st, typ)  add(st, typ, name, o)
--   render(st) -> text           what the file holds after commit (file and memory adapters)
--   commit(st[, backup_dir, tag]) -> true | nil, why
--                                backup_dir: the old file is copied to <dir>/<name>.<tag> first
--                                (tag: the time when not given)
--   parse(text) -> sections      UCI file syntax (config / option / list, # comments)
-- Values are checked by the callers; a value with a quote or a line break is refused here.
local M = {}

M.UCI = "/etc/config/jiospidown"
M.ORDER = { "name", "kind", "role", "primary", "label", "origin", "state", "config_version", "profile", "data_dir", "mode", "preset" }

local function conf_path(base) return (base or "."):gsub("/+$", "") .. "/jiospidown.conf" end

function M.where(base, sys)
  sys = sys or require "jiospidown.sys"
  local u = sys.readf(M.UCI)
  if u and (u:match("%S") or not sys.exists(conf_path(base))) then return "uci", M.UCI end
  return "file", conf_path(base)
end

------------------------------------------------------------------ text
local function lines_of(text)
  local l = {}
  for line in ((text or "") .. ((text and text ~= "" and not text:find("\n$")) and "\n" or "")):gmatch("([^\n]*)\n") do l[#l + 1] = line end
  return l
end

-- tokens of one line after its keyword: quoted or bare words; # outside quotes ends the line
local function tokens(rest)
  local toks, i = {}, 1
  while i <= #rest do
    local c = rest:sub(i, i)
    if c == "#" then break
    elseif c == "'" or c == '"' then local j = rest:find(c, i + 1, true) or (#rest + 1); toks[#toks + 1] = rest:sub(i + 1, j - 1); i = j + 1
    elseif c:match("%s") then i = i + 1
    else local j = rest:find("[%s#]", i) or (#rest + 1); toks[#toks + 1] = rest:sub(i, j - 1); i = j end
  end
  return toks
end

-- sections with their line range: { type, name, key, o, first, last } (last: the last option line)
local function scan(l)
  local out, cur, count = {}, nil, {}
  for i, raw in ipairs(l) do
    local line = raw:gsub("^%s+", "")
    if line ~= "" and line:sub(1, 1) ~= "#" then
      local kw, rest = line:match("^(%a+)%s+(.*)$")
      if kw then
        local t = tokens(rest)
        if kw == "config" and t[1] then
          local n = count[t[1]] or 0; count[t[1]] = n + 1
          cur = { type = t[1], name = (t[2] and t[2] ~= "") and t[2] or nil, o = {}, first = i, last = i }
          cur.key = cur.name or ("@" .. cur.type .. "[" .. n .. "]")
          out[#out + 1] = cur
        elseif cur and kw == "option" and t[1] then cur.o[t[1]] = t[2] or ""; cur.last = i
        elseif cur and kw == "list" and t[1] then
          local v = cur.o[t[1]]; if type(v) ~= "table" then v = {}; cur.o[t[1]] = v end
          v[#v + 1] = t[2] or ""; cur.last = i
        end
      end
    end
  end
  return out
end

function M.parse(text) return scan(lines_of(text)) end

local function bad(v) return tostring(v):find("['\n\r]") ~= nil end
local function word(v) return type(v) == "string" and v:match("^[%w_]+$") ~= nil end
local function str(v)
  if type(v) == "boolean" then return v and "1" or "0" end
  return tostring(v)
end
local function opt_lines(k, v)
  if type(v) == "table" then
    local o = {}
    for _, x in ipairs(v) do o[#o + 1] = "\tlist " .. k .. " '" .. str(x) .. "'" end
    return o
  end
  return { "\toption " .. k .. " '" .. str(v) .. "'" }
end
local function check_val(k, v)
  if not word(k) then error("bad option name", 0) end
  if type(v) == "table" then for _, x in ipairs(v) do if bad(x) then error("bad value for " .. k, 0) end end
  elseif v ~= nil and bad(v) then error("bad value for " .. k, 0) end
end
local function keys_in_order(o, order)
  local seen, keys, rest = {}, {}, {}
  for _, k in ipairs(order or M.ORDER) do if o[k] ~= nil then keys[#keys + 1] = k; seen[k] = true end end
  for k in pairs(o) do if not seen[k] then rest[#rest + 1] = k end end
  table.sort(rest)
  for _, k in ipairs(rest) do keys[#keys + 1] = k end
  return keys
end
local function section_lines(typ, name, o, order)
  local out = { "config " .. typ .. (name and (" '" .. name .. "'") or "") }
  for _, k in ipairs(keys_in_order(o, order)) do
    local v = o[k]
    if v ~= nil and not (type(v) == "table" and #v == 0) then for _, x in ipairs(opt_lines(k, v)) do out[#out + 1] = x end end
  end
  return out
end

------------------------------------------------------------------ the store
local St = {}
St.__index = St

local function reparse(st) st.secs = scan(st.lines) end
local function text_of(st) return #st.lines > 0 and (table.concat(st.lines, "\n") .. "\n") or "" end

function M.load(base, o)
  o = o or {}
  local sys = o.sys or (o.backend ~= "memory" and require "jiospidown.sys") or nil
  local src, path = o.backend, nil
  if src == "memory" then path = "jiospidown.conf"
  elseif src == "uci" then path = M.UCI
  elseif src == "file" then path = conf_path(base)
  else src, path = M.where(base, sys) end
  local text = src == "memory" and (o.text or "") or (sys.readf(path) or "")
  local st = setmetatable({ src = src, path = path, base = base, sys = sys, lines = lines_of(text), cmds = {}, old = text }, St)
  reparse(st)
  return st
end

function M.sections(st, typ)
  if not typ then return st.secs end
  local out = {}
  for _, s in ipairs(st.secs) do if s.type == typ then out[#out + 1] = s end end
  return out
end

function M.section(st, name)
  for _, s in ipairs(st.secs) do if s.name == name then return s end end
  for _, s in ipairs(st.secs) do if s.type == name and not s.name then return s end end
  return nil
end

local function by_key(st, key) for _, s in ipairs(st.secs) do if s.key == key then return s end end end

function M.get(st, sec, opt)
  local s = M.section(st, sec)
  local v = s and s.o[opt]
  if v == "" then return nil end
  return v
end

function M.list(st, sec, opt)
  local v = M.get(st, sec, opt)
  if v == nil then return {} end
  if type(v) ~= "table" then v = { v } end
  local o = {}
  for _, x in ipairs(v) do if x ~= "" then o[#o + 1] = x end end
  return o
end

function M.setup_state(st)
  local s = M.section(st, "setup")
  if not s then return "complete" end
  local v = s.o.state
  if v == "complete" or v == "in_progress" then return v end
  return "new"
end

local function uci(st, c) if st.src == "uci" then st.cmds[#st.cmds + 1] = "uci -q " .. c end end
local function q(v) return "'" .. str(v) .. "'" end

-- the section `sec` (named), else the first unnamed one of type typ
local function resolve(st, sec, typ)
  for _, s in ipairs(st.secs) do if s.name == sec then return s end end
  for _, s in ipairs(st.secs) do if s.type == (typ or sec) and not s.name then return s end end
end

-- remove the option lines of opt in s; returns the line index where they were (or nil)
local function cut_opt(st, s, opt)
  local at
  for i = s.last, s.first + 1, -1 do
    local kw, rest = st.lines[i]:match("^%s*(%a+)%s+(.*)$")
    if (kw == "option" or kw == "list") and tokens(rest)[1] == opt then table.remove(st.lines, i); at = i end
  end
  return at
end

function M.set(st, sec, typ, opt, val)
  typ = typ or sec
  if not (word(sec) and word(typ)) then error("bad section name", 0) end
  check_val(opt, val)
  if type(val) == "table" and #val == 0 then val = nil end
  local s = resolve(st, sec, typ)
  if not s then
    if val == nil then return true end
    if #st.lines > 0 and st.lines[#st.lines] ~= "" then st.lines[#st.lines + 1] = "" end
    st.lines[#st.lines + 1] = "config " .. typ .. " '" .. sec .. "'"
    for _, x in ipairs(opt_lines(opt, val)) do st.lines[#st.lines + 1] = x end
    uci(st, "set jiospidown." .. sec .. "=" .. typ)
  else
    local had = s.o[opt] ~= nil
    -- the option's lines go; the new ones take their place, or follow the section's last option
    local at = cut_opt(st, s, opt) or (s.last + 1)
    if val ~= nil then
      local add = opt_lines(opt, val)
      for i = #add, 1, -1 do table.insert(st.lines, at, add[i]) end
    end
    -- `uci set` replaces a value; a list is rebuilt, a nil value removed
    if had and (val == nil or type(val) == "table") then uci(st, "delete jiospidown." .. s.key .. "." .. opt) end
  end
  local key = s and s.key or sec
  if type(val) == "table" then for _, x in ipairs(val) do uci(st, "add_list jiospidown." .. key .. "." .. opt .. "=" .. q(x)) end
  elseif val ~= nil then uci(st, "set jiospidown." .. key .. "." .. opt .. "=" .. q(val)) end
  reparse(st)
  return true
end

-- remove a section's lines (and one blank line around it)
local function cut_section(st, s)
  local stop = s.last
  -- comments between the last option and the next section belong to the next one
  for _ = s.first, stop do table.remove(st.lines, s.first) end
  local l = st.lines
  if l[s.first] == "" and (s.first == 1 or l[s.first - 1] == "") then table.remove(l, s.first) end
  while #l > 0 and l[#l] == "" do l[#l] = nil end
  return s.first
end

function M.delete(st, key)
  local s = by_key(st, key)
  if not s then return false end
  cut_section(st, s)
  uci(st, "delete jiospidown." .. s.key)
  reparse(st)
  return true
end

function M.drop(st, typ)
  while true do
    local l = M.sections(st, typ)
    if #l == 0 then return end
    M.delete(st, l[1].key)
  end
end

function M.add(st, typ, name, o)
  o = o or {}
  if not word(typ) or (name and not word(name)) then error("bad section name", 0) end
  for k, v in pairs(o) do check_val(k, v) end
  local lines = section_lines(typ, name, o)
  if #st.lines > 0 and st.lines[#st.lines] ~= "" then st.lines[#st.lines + 1] = "" end
  for _, x in ipairs(lines) do st.lines[#st.lines + 1] = x end
  if name then uci(st, "set jiospidown." .. name .. "=" .. typ) else uci(st, "add jiospidown " .. typ .. " >/dev/null") end
  local key = name or ("@" .. typ .. "[-1]")
  for _, k in ipairs(keys_in_order(o)) do
    local v = o[k]
    if type(v) == "table" then for _, x in ipairs(v) do uci(st, "add_list jiospidown." .. key .. "." .. k .. "=" .. q(x)) end
    elseif v ~= nil then uci(st, "set jiospidown." .. key .. "." .. k .. "=" .. q(v)) end
  end
  reparse(st)
  return st.secs[#st.secs]
end

-- replace a whole section in place (or append it); key: the section it replaces when that one is
-- found under another key (an unnamed section that becomes named)
function M.put(st, name, typ, o, key, order)
  if not (word(name) and word(typ)) then error("bad section name", 0) end
  for k, v in pairs(o) do check_val(k, v) end
  local s = (key and by_key(st, key)) or by_key(st, name)
  local lines = section_lines(typ, name, o, order)
  if s then
    local at = s.first
    for _ = s.first, s.last do table.remove(st.lines, at) end
    for i = #lines, 1, -1 do table.insert(st.lines, at, lines[i]) end
  else
    while #st.lines > 0 and st.lines[#st.lines] == "" do st.lines[#st.lines] = nil end
    if #st.lines > 0 then st.lines[#st.lines + 1] = "" end
    for _, x in ipairs(lines) do st.lines[#st.lines + 1] = x end
  end
  uci(st, "set jiospidown." .. name .. "=" .. typ)
  if s and s.key ~= name then uci(st, "delete jiospidown." .. s.key); s = nil end
  for _, k in ipairs(keys_in_order(o, order)) do
    local v = o[k]
    if s and type(v) == "table" then uci(st, "delete jiospidown." .. name .. "." .. k) end
    if type(v) == "table" then for _, x in ipairs(v) do uci(st, "add_list jiospidown." .. name .. "." .. k .. "=" .. q(x)) end
    elseif v ~= nil then uci(st, "set jiospidown." .. name .. "." .. k .. "=" .. q(v)) end
  end
  if s then for k in pairs(s.o) do if o[k] == nil then uci(st, "delete jiospidown." .. name .. "." .. k) end end end
  reparse(st)
  return true
end

function M.render(st) return text_of(st) end

function M.commit(st, backup_dir, tag)
  local sys = st.sys
  if st.src == "memory" then st.old = text_of(st); return true end
  if backup_dir and st.old ~= "" then
    sys.mkdir(backup_dir)
    sys.writef(backup_dir .. "/" .. st.path:match("[^/]+$") .. "." .. tostring(tag or sys.time()), st.old)
  end
  if st.src == "uci" then
    if #st.cmds == 0 then return true end
    -- `uci delete` of an option that is not there fails; nothing else may
    local c = {}
    for _, x in ipairs(st.cmds) do c[#c + 1] = x:match("^uci %-q delete ") and ("{ " .. x .. "; true; }") or x end
    c[#c + 1] = "uci -q commit jiospidown"
    local r = sys.exec(table.concat(c, " && "))
    if not (r == 0 or r == true) then return nil, "uci" end
  elseif not sys.writef(st.path, text_of(st)) then
    return nil, "cannot write " .. st.path
  end
  st.cmds, st.old = {}, text_of(st)
  return true
end

return M
