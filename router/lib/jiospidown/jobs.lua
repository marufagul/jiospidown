-- jobs: the one job store for long actions (setup wizard applies, remote access) and the prune
-- the command spool's results share. A job is a JSON file the web server reads; root writes it.
--
--   <dir>/                     root, group web user, 0750: what the API reads
--     job-<id>.json            { id, kind, done, ok, steps: [ { id, text, status, detail, ... } ],
--                                error?, result?, t0, t1?, pid? } plus what the feature adds
--     <kind>.lock              the job id running for that kind (one at a time)
--     last-<kind>              the last finished job of that kind (when the caller asks for it)
--   <dir>/private/             root only, 0700: secrets handed to a job (deleted on read)
--
-- Where a job runs is the caller's business: setup runs its steps in the collector (setup mode) or command-job.lua, remote
-- access in a background process (remote/jobs.lua). Either way the job records the pid of the
-- process running it, so a job whose process is gone is found out (lost) instead of spinning.
--
--   S = store{ sys, dir, group? }           one store per feature directory
--   S:prepare()                              make the directories (once), with their modes
--   S:read(id) -> job | nil                  any side (the web server reads too)
--   S:create(id, kind, fields) -> job | nil, "id" | "busy"   takes the kind's lock
--   S:save(job)                              write it (root side)
--   S:running(kind) -> id | nil              root side: a lost or stale job is finished as "stopped"
--   S:busy(kind) -> id | nil                 any side: a lock whose job is open and not stale
--   S:claim(job)                             this process runs it now (records the pid)
--   S:step(job, id, status, detail, text, tech)   add or update a step, then save
--   S:finish(job, ok, err, result, last)    done; leftover pending/running steps become skipped
--   S:last(kind, max_age) -> job | nil       the last finished job of a kind
--   S:put_secret(id, t) / S:take_secret(id) -> t | nil   (the file is deleted on read)
--   S:prune(rules)                          rules = { { pattern, keep_s }, ... }
--   prune(sys, dir, keep_s, pattern)         the same, for any directory (spool results)
local M = {}

M.STALE_S = 1800   -- a job older than this with no live process is ignored
M.START_S = 30     -- a job this young may not have recorded its process yet

local function validid(id) return type(id) == "string" and #id >= 1 and #id <= 64 and id:match("^[%w%-]+$") ~= nil end
M.validid = validid

-- files in dir older than keep_s whose name matches pattern
function M.prune(sys, dir, keep_s, pattern)
  local now = sys.time()
  for _, n in ipairs(sys.ls(dir) or {}) do
    if not pattern or n:match(pattern) then
      local p = dir .. "/" .. n
      local st = sys.lstat(p)
      if st and st.type ~= "dir" and now - (st.mtime or 0) > keep_s then sys.remove(p) end
    end
  end
end

local S = {}
S.__index = S

function M.store(o)
  local dir = (o.dir or ""):gsub("/+$", "")
  return setmetatable({ sys = o.sys or require "jiospidown.sys", dir = dir, pdir = dir .. "/private", group = o.group }, S)
end

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

function S:prepare()
  local sys = self.sys
  if sys.lstat(self.pdir) then return end
  sys.mkdir(self.dir)
  sys.mkdir(self.pdir)
  sys.exec("chmod 0700 " .. q(self.pdir))
  if self.group and self.group ~= "root" and self.group:match("^[%w_%-]+$") then
    sys.exec("chown root:" .. self.group .. " " .. q(self.dir) .. " 2>/dev/null; chmod 0750 " .. q(self.dir))
  end
end

local function path(self, id) return self.dir .. "/job-" .. id .. ".json" end

function S:read(id)
  if not validid(id) then return nil end
  local j = self.sys.loadjson(path(self, id), nil)
  return type(j) == "table" and j or nil
end

function S:save(job) self.sys.writef(path(self, job.id), self.sys.json.stringify(job)) end

local function lockf(self, kind) return self.dir .. "/" .. kind .. ".lock" end
local function lockid(self, kind) return (self.sys.readf(lockf(self, kind)) or ""):match("^([%w%-]+)") end

function S:busy(kind)
  local id = lockid(self, kind)
  local j = id and self:read(id)
  if j and not j.done and self.sys.time() - (tonumber(j.t0) or 0) < M.STALE_S then return id end
end

-- a job whose process is gone (or that never recorded one in time) cannot finish: say so
local function lost(self, j)
  local pid = tonumber(j.pid)
  if pid and self.sys.kill(pid, 0) then return false end
  local age = self.sys.time() - (tonumber(j.t0) or 0)
  if not pid and age < M.START_S then return false end
  return pid ~= nil or age > M.STALE_S
end

function S:running(kind)
  local id = lockid(self, kind)
  if not id then return nil end
  local j = self:read(id)
  if not j or j.done then return nil end
  if lost(self, j) then self:finish(j, false, "stopped"); return nil end
  return id
end

function S:create(id, kind, fields)
  if not validid(id) or type(kind) ~= "string" or not kind:match("^[%w_]+$") then return nil, "id" end
  self:prepare()
  if self:running(kind) then return nil, "busy" end
  local j = { id = id, kind = kind, done = false, steps = {}, t0 = self.sys.time() }
  for k, v in pairs(fields or {}) do j[k] = v end
  self:save(j)
  self.sys.writef(lockf(self, kind), id)
  return j
end

function S:claim(job) job.pid = self.sys.getpid(); self:save(job) end

-- detail: one plain sentence for the page; tech: command output or names (already masked)
function S:step(job, id, status, detail, text, tech)
  local s
  for _, x in ipairs(job.steps) do if x.id == id then s = x end end
  if not s then s = { id = id, text = text or id }; job.steps[#job.steps + 1] = s end
  s.status = status
  if text then s.text = text end
  s.detail = detail
  s.tech = tech
  self:save(job)
end

function S:finish(job, ok, err, result, last)
  job.done, job.ok, job.error, job.t1 = true, ok and true or false, err, self.sys.time()
  if result ~= nil then job.result = result end
  for _, s in ipairs(job.steps or {}) do if s.status == "pending" or s.status == "running" then s.status = "skipped" end end
  self:save(job)
  if lockid(self, job.kind) == job.id then self.sys.remove(lockf(self, job.kind)) end
  if last then self.sys.writef(self.dir .. "/last-" .. job.kind, job.id) end
end

function S:last(kind, max_age)
  local id = (self.sys.readf(self.dir .. "/last-" .. kind) or ""):match("^([%w%-]+)")
  local j = id and self:read(id)
  if not j or not j.done or self.sys.time() - (tonumber(j.t1) or 0) > (max_age or 86400) then return nil end
  return j
end

-- a secret for a job (a token, a password): root only, read once
function S:put_secret(id, t)
  if not validid(id) then return false end
  self:prepare()
  local write = self.sys.writef_private or self.sys.writef   -- the directory is root's alone either way
  return write(self.pdir .. "/" .. id .. ".json", self.sys.json.stringify(t))
end
function S:take_secret(id)
  if not validid(id) then return nil end
  local f = self.pdir .. "/" .. id .. ".json"
  local t = self.sys.loadjson(f, nil)
  self.sys.remove(f)
  return t
end

function S:prune(rules)
  for _, r in ipairs(rules) do M.prune(self.sys, self.dir, r[2], r[1]) end
end

return M
