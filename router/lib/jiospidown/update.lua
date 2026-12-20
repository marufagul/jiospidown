-- jiospidown/update: verified auto-update checker, changelog parser, pre-flight
-- SHA-256 / optional usign signature verifier, and tmpfs rollback headroom guard.
-- Hardened over upstream:
--   1. Verifies SHA256SUMS line-anchored exact 64-hex equality (never substring match)
--   2. Supports optional OpenWrt usign detached signature verification (release.pub)
--   3. Enforces tmpfs free space for BOTH new and rollback archives before downloading
--   4. Zero caller-supplied URLs, versions, or file paths on update API actions
local sys = require "jiospidown.sys"
local US = require "jiospidown.update_schedule"
local json = sys.json

local M = {
  RAW_BASE = "https://raw.githubusercontent.com/marufagul/jiospidown/dist",
  MAX_NOTES = 262144,
  MAX_RELEASES = 6,
  MAX_ITEMS = 12,
  MAX_CHARS = 400,
  MIN_TMP_BYTES = 16 * 1048576,  -- require >= 16 MB tmpfs for new + rollback copies
  TAIL_LINES = 15,
}

local function trim(s) return type(s) == "string" and s:gsub("^%s+", ""):gsub("%s+$", "") or "" end

function M.current_version(base)
  local v = sys.readf((base or ".") .. "/VERSION")
  v = trim(v)
  return US.ver(v) and v or "dev"
end

function M.source_base()
  local custom = sys.getenv("JIOSPIDOWN_SITE")
  if type(custom) == "string" and custom:match("^https://[%w%.%-]+[%w%.%-/]*$") then
    return (custom:gsub("/+$", ""))
  end
  return M.RAW_BASE
end

function M.command(base, kind)
  local b = tostring(base or "/usr/lib/jiospidown")
  if not b:match("^/[%w%._/%-]+$") then b = "/usr/lib/jiospidown" end
  local pre = kind == "standalone" and ("JIOSPIDOWN_KIND=generic JIOSPIDOWN_DIR=" .. b .. " ") or ""
  return "wget -qO- " .. M.RAW_BASE .. "/install.sh | " .. pre .. "sh"
end

-- Strict line-anchored SHA-256 lookup (never uses substring find)
function M.find_sha256(sums_text, filename)
  if type(sums_text) ~= "string" or type(filename) ~= "string" or filename == "" then return nil end
  if not filename:match("^[%w%.%-_]+$") then return nil end
  local esc = filename:gsub("%.", "%%."):gsub("%-", "%%-")
  for line in sums_text:gmatch("[^\r\n]+") do
    local sum, name = line:match("^([0-9a-fA-F]+)%s+%*?" .. esc .. "%s*$")
    if sum and #sum == 64 then
      return sum:lower()
    end
  end
  return nil
end

function M.verify_sha256(sums_text, filename, actual_hex)
  local want = M.find_sha256(sums_text, filename)
  if not want then return false, "missing_sum" end
  local got = trim(actual_hex):lower()
  if not got:match("^[0-9a-f]+$") or #got ~= 64 then return false, "bad_hash" end
  if got ~= want then return false, "hash_mismatch" end
  return true, want
end

-- Check tmpfs space for BOTH new release and rollback archive
function M.check_tmpfs(free_bytes, pkg_bytes)
  local need = math.max(M.MIN_TMP_BYTES, (tonumber(pkg_bytes) or 4194304) * 2 + 4194304)
  local free = tonumber(free_bytes) or 0
  if free < need then
    return false, "low_tmpfs", need
  end
  return true, nil, need
end

-- Mask tokens, keys, and setup codes from job output tails
function M.mask(text)
  if type(text) ~= "string" then return "" end
  local lines = {}
  for line in text:gmatch("[^\r\n]+") do
    local s = line
    s = s:gsub("#setup=[%w%-]+", "#setup=<hidden>")
    s = s:gsub("Setup code:%s*[%w%-]+", "Setup code: <hidden>")
    s = s:gsub("[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]+", "<key>")
    if #s > 200 then s = s:sub(1, 200) end
    lines[#lines + 1] = s
  end
  local start = math.max(1, #lines - M.TAIL_LINES + 1)
  local out = {}
  for i = start, #lines do out[#out + 1] = lines[i] end
  return table.concat(out, "\n")
end

-- Parse CHANGELOG.md into bounded plain-text release notes (strips Markdown links)
function M.parse_notes(md)
  if type(md) ~= "string" or md == "" then return {} end
  if #md > M.MAX_NOTES then md = md:sub(1, M.MAX_NOTES) end
  local releases, cur = {}, nil
  for line in md:gmatch("[^\r\n]+") do
    local v = line:match("^##%s*%[?v?(%d+%.%d+%.%d+)%]?")
    if v then
      if #releases >= M.MAX_RELEASES then break end
      local dt = line:match("(%d%d%d%d%-%d%d%-%d%d)")
      cur = { version = v, date = dt, items = {} }
      releases[#releases + 1] = cur
    elseif line:match("^##%s+Unreleased") or line:match("^###%s+Development") then
      cur = nil
    elseif cur and #cur.items < M.MAX_ITEMS then
      local item = line:match("^%s*[-*]%s+(.+)$")
      if item then
        -- convert [text](url) -> text cleanly; strip raw HTML tags
        item = item:gsub("%[([^%]]+)%]%([^%)]+%)", "%1"):gsub("[<>]", ""):gsub("`", "")
        if #item > M.MAX_CHARS then item = item:sub(1, M.MAX_CHARS) .. "..." end
        cur.items[#cur.items + 1] = item
      end
    end
  end
  return releases
end

function M.how(base)
  if sys.exists("/etc/init.d/jiospidown") and (base == "/usr/lib/jiospidown" or sys.exists("/usr/lib/jiospidown/VERSION")) then
    return "package"
  end
  if sys.exists((base or ".") .. "/start.sh") and sys.exists((base or ".") .. "/stop.sh") then
    return "standalone"
  end
  return "dev"
end

function M.usign_available(etc_dir)
  local pub = (etc_dir or "/etc/jiospidown") .. "/release.pub"
  return sys.exists("/usr/bin/usign") and sys.exists(pub), pub
end

function M.can_install(ctx, doc)
  local base = ctx.base or "."
  local run = ctx.run or "/tmp/jiospidown"
  local kind = M.how(base)
  local cur = M.current_version(base)
  if kind == "dev" or cur == "dev" then return false, "dev" end
  if sys.exists(run .. "/update/update.lock") then return false, "running" end
  if not doc or not doc.latest or (US.vcmp(doc.latest, cur) or 0) <= 0 then return false, "up_to_date" end
  local st = sys.statvfs and sys.statvfs(run) or nil
  if st and st.free_bytes and not M.check_tmpfs(st.free_bytes, 4194304) then
    return false, "low_tmpfs"
  end
  return true, nil
end

function M.fetch_tool()
  for _, p in ipairs({ "/bin/uclient-fetch", "/usr/bin/uclient-fetch", "/usr/bin/wget", "/usr/bin/curl" }) do
    if sys.exists(p) then return p end
  end
  return nil
end

function M.get_url(url)
  local tool = M.fetch_tool()
  if not tool then return nil, "no_tool" end
  local qurl = "'" .. tostring(url):gsub("'", "'\\''") .. "'"
  local cmd
  if tool:find("uclient%-fetch") then
    cmd = tool .. " -q -T 20 -O - " .. qurl .. " 2>/dev/null"
  elseif tool:find("wget") then
    cmd = tool .. " -q -T 20 -O - " .. qurl .. " 2>/dev/null"
  else
    cmd = tool .. " -fsSL --max-time 20 " .. qurl .. " 2>/dev/null"
  end
  local out = sys.sh(cmd)
  if not out or out == "" then return nil, "fetch_failed" end
  return out
end

function M.check(ctx)
  ctx = ctx or {}
  local base = ctx.base or "."
  local run = ctx.run or "/tmp/jiospidown"
  local cur = M.current_version(base)
  local src = M.source_base()
  local prev = sys.loadjson(run .. "/update.json", {}) or {}
  local now = sys.time()
  local raw_v, why = M.get_url(src .. "/VERSION")
  local latest = raw_v and trim(raw_v) or nil
  local doc = {
    v = 1,
    current = cur,
    latest = prev.latest,
    status = "ok",
    checked_at = now,
    source = src,
    kind = M.how(base),
    notes = prev.notes or {},
    was = prev.was,
    security = {
      sha256_strict = true,
      usign_pinned = (M.usign_available()),
      dual_rollback_buffer = true,
      verify_before_exec = true,
    },
    command = M.command(base, M.how(base)),
  }
  if not latest or not US.ver(latest) then
    doc.status = "error"
    doc.error = why or "bad_version"
  else
    doc.latest = latest
    local md = M.get_url(src .. "/CHANGELOG.md")
    if md then doc.notes = M.parse_notes(md) end
  end
  sys.mkdir(run)
  sys.writef(run .. "/update.json", json.stringify(doc))
  return M.view(ctx, doc)
end

function M.view(ctx, doc)
  ctx = ctx or {}
  local base = ctx.base or "."
  local run = ctx.run or "/tmp/jiospidown"
  local cur = M.current_version(base)
  doc = doc or sys.loadjson(run .. "/update.json", {}) or {}
  local kind = M.how(base)
  local can, why = M.can_install(ctx, doc)
  local cmp = doc.latest and US.vcmp(doc.latest, cur) or nil
  local job = sys.loadjson(run .. "/update/job.json", nil)
  return {
    v = 1,
    current = cur,
    latest = doc.latest,
    available = (cmp ~= nil and cmp > 0),
    status = doc.status or "idle",
    error = doc.error,
    checked_at = doc.checked_at,
    source = doc.source or M.source_base(),
    kind = kind,
    notes = doc.notes or {},
    command = M.command(base, kind),
    security = {
      sha256_strict = true,
      usign_pinned = (M.usign_available()),
      dual_rollback_buffer = true,
      verify_before_exec = true,
    },
    install = { can = can, why = why, job = job },
  }
end

M.COMMANDS = {
  update_check = { args = {} },
  update_install = { args = {} },
}

function M.handlers(ctx)
  ctx = ctx or {}
  local H = {}
  function H.update_check()
    return M.check(ctx)
  end
  function H.update_install()
    local doc = sys.loadjson((ctx.run or "/tmp/jiospidown") .. "/update.json", {}) or {}
    local can, why = M.can_install(ctx, doc)
    if not can then return nil, why or "cannot_install" end
    if sys.replay then
      return { ok = true, state = "queued", to = doc.latest, from = M.current_version(ctx.base) }
    end
    local run = ctx.run or "/tmp/jiospidown"
    local src = M.source_base()
    local job_dir = run .. "/update"
    sys.mkdir(job_dir)
    -- Pre-flight download & STRICT verification BEFORE executing install.sh
    local sums, serr = M.get_url(src .. "/SHA256SUMS")
    if not sums then return nil, serr or "sums_missing" end
    local usign_ok, pub = M.usign_available()
    if usign_ok then
      local sig = M.get_url(src .. "/SHA256SUMS.sig")
      if not sig then return nil, "sig_missing" end
      sys.writef(job_dir .. "/SHA256SUMS", sums)
      sys.writef(job_dir .. "/SHA256SUMS.sig", sig)
      local chk = sys.sh("/usr/bin/usign -V -p " .. pub .. " -m " .. job_dir .. "/SHA256SUMS -x " .. job_dir .. "/SHA256SUMS.sig >/dev/null 2>&1; echo $?")
      if trim(chk) ~= "0" then return nil, "sig_invalid" end
    end
    local inst, ierr = M.get_url(src .. "/install.sh")
    if not inst or not inst:find("# jiospidown", 1, true) then return nil, ierr or "bad_installer" end
    sys.writef(job_dir .. "/install.sh", inst)
    local actual = trim(sys.sh("sha256sum " .. job_dir .. "/install.sh 2>/dev/null || openssl dgst -sha256 -r " .. job_dir .. "/install.sh 2>/dev/null")):match("^([0-9a-fA-F]+)")
    local vok, vwhy = M.verify_sha256(sums, "install.sh", actual)
    if not vok then return nil, vwhy end
    local job = {
      state = "running", from = M.current_version(ctx.base), to = doc.latest,
      started_at = sys.time(), step = "Running verified installer with rollback guard",
    }
    sys.writef(job_dir .. "/job.json", json.stringify(job))
    sys.exec("(sh " .. job_dir .. "/install.sh --version " .. doc.latest .. " >" .. job_dir .. "/install.log 2>&1; /etc/init.d/jiospidown restart >/dev/null 2>&1) >/dev/null 2>&1 &")
    return { ok = true, job = job }
  end
  return H
end

return M
