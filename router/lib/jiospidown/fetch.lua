-- fetch: the download program to use here (geo update, the doctor's downloads check, setup).
--
-- Order: uclient-fetch, then wget, then curl. curl counts only when it runs: some vendor firmware
-- ships a /bin/curl that cannot start (one seen in the field is a libtool wrapper pointing at the
-- vendor's build tree: "aarch64-openwrt-linux-gnu-gcc: not found"), so `curl --version` must exit
-- with output that starts with "curl ". The program is used by its full path, so the copy that was
-- checked is the one that runs.
--
--   find(cmd[, path]) -> full path | nil     PATH, then the usual system directories
--                                             (minimal vendor sh builds have no `command -v`);
--                                             $JIOSPIDOWN_FETCH_PATH replaces both (tests)
--   tool([path]) -> name, full path | nil     cmd(name, prog, url, out) -> command line
local sys = require "jiospidown.sys"
local M = {}

M.SYSTEM = "/usr/sbin:/sbin:/usr/bin:/bin"

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

-- path: a PATH-style list; nil means $PATH plus M.SYSTEM
function M.find(cmd, path)
  path = path or sys.getenv("JIOSPIDOWN_FETCH_PATH") or ((sys.getenv("PATH") or "") .. ":" .. M.SYSTEM)
  for d in path:gmatch("[^:]+") do
    local p = d .. "/" .. cmd
    if sys.exists(p) then return p end
  end
  return nil
end

function M.curl_works(prog)
  return (sys.sh(q(prog) .. " --version </dev/null"):match("^curl ")) ~= nil
end

function M.tool(path)
  local p = M.find("uclient-fetch", path); if p then return "uclient-fetch", p end
  p = M.find("wget", path); if p then return "wget", p end
  p = M.find("curl", path); if p and M.curl_works(p) then return "curl", p end
  return nil
end

-- header: one extra request header ("Accept: application/octet-stream" for GitHub's API)
function M.cmd(name, prog, url, out, header)
  if name == "uclient-fetch" or name == "wget" then
    return q(prog) .. " -q -T 30" .. (header and (" --header=" .. q(header)) or "") .. " -O " .. q(out) .. " " .. q(url) .. " 2>/dev/null"
  end
  if name == "curl" then
    return q(prog) .. " -fsSL --max-time 300" .. (header and (" -H " .. q(header)) or "") .. " -o " .. q(out) .. " " .. q(url) .. " 2>/dev/null"
  end
  return nil
end

-- GitHub release downloads (github.com/<o>/<r>/releases/latest/download/<name>, or
-- .../releases/download/<tag>/<name>) answer with a redirect whose Content-Security-Policy header
-- line is over 4 KB, and uclient-fetch (OpenWrt's wget) hangs on header lines that long. Such
-- URLs go through the API instead: the release's JSON, then the asset's API URL with
-- "Accept: application/octet-stream".
--   github(url) -> release API URL, asset name | nil
--   asset_url(json text, name) -> the asset's API URL | nil
function M.github(url)
  local o, r, n = url:match("^https://github%.com/([%w%-%._]+)/([%w%-%._]+)/releases/latest/download/([^/?#]+)$")
  if o then return "https://api.github.com/repos/" .. o .. "/" .. r .. "/releases/latest", n end
  local t
  o, r, t, n = url:match("^https://github%.com/([%w%-%._]+)/([%w%-%._]+)/releases/download/([^/?#]+)/([^/?#]+)$")
  if o then return "https://api.github.com/repos/" .. o .. "/" .. r .. "/releases/tags/" .. t, n end
  return nil
end

function M.asset_url(text, name)
  local ok, jc = pcall(require, "luci.jsonc")
  local t = ok and jc.parse(text or "")
  if type(t) ~= "table" or type(t.assets) ~= "table" then return nil end
  for _, a in ipairs(t.assets) do
    if type(a) == "table" and a.name == name and type(a.url) == "string" then return a.url end
  end
  return nil
end

return M
