-- A PATH that looks like the Airtel AOT5222ZY's busybox-minimal firmware, for tests of scripts
-- that run on that router (dev/capture-fixtures.sh, packaging/tarball/*, router/*.sh).
--
-- AIRTEL lists the programs a script may count on there. Sources:
--   * the `which` list of the read-only capture on 2026-12-07 (uci ubus nft iptables ip6tables
--     tcpdump iw iwinfo tcpsvd lua uclient-fetch curl wget openssl)
--   * commands the capture script ran there successfully (sh cat mkdir date sed cut awk grep head ls
--     sleep df ping ip ifconfig brctl bridge pidof rm), and commands the running (pre-rename)
--     install's scripts use (chmod cp kill nice touch tar)
--   * core busybox applets every OpenWrt build has (mv ln tail tr wc; no rmdir: the Airtel busybox lacks it)
-- Deliberately absent, because the Airtel firmware lacks them or nobody has checked: sort dirname
-- basename du readlink mktemp md5sum sha256sum cmp nohup setsid timeout flock find. A script that
-- needs one of those fails under this PATH. (`command` is a shell builtin and cannot be removed
-- here; tests grep for it instead.)
-- Also a command for shell smoke tests:  lua tests/lib/minpath.lua <dir> [name=path ...]
-- fills <dir> the same way (dev/openwrt-test/smoke-tarball.sh).
local M = {}

M.AIRTEL = {
  "sh", "cat", "mkdir", "date", "sed", "cut", "awk", "grep", "head", "tail", "ls", "sleep", "df", "ping",
  "ip", "ifconfig", "brctl", "bridge", "pidof", "rm", "cp", "mv", "ln", "chmod", "touch", "kill",
  "nice", "tr", "wc", "tar", "gzip", "zcat", "echo", "printf", "true", "false", "test", "[",
  "uci", "ubus", "nft", "iptables", "ip6tables", "tcpdump", "iw", "iwinfo", "tcpsvd", "lua",
  "uclient-fetch", "curl", "wget", "openssl", "logger", "killall",
}
M.MISSING = { "sort", "dirname", "basename", "du", "readlink", "mktemp", "md5sum", "sha256sum", "cmp",
              "nohup", "setsid", "timeout", "flock", "find" }

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local function sh(cmd) local f = io.popen(cmd); local s = f:read("*a"); f:close(); return s end

-- fill directory `d` with links to the host's copies of `tools` (default AIRTEL), plus `extra`
-- ({ name = path }, e.g. test stubs). Tools the image does not have are left out.
function M.fill(d, tools, extra)
  os.execute("mkdir -p " .. q(d))
  for _, t in ipairs(tools or M.AIRTEL) do
    local p = sh("command -v " .. q(t) .. " 2>/dev/null"):gsub("%s+$", "")
    if p:sub(1, 1) == "/" then os.execute("ln -sf " .. q(p) .. " " .. q(d .. "/" .. t)) end
  end
  for name, p in pairs(extra or {}) do os.execute("rm -f " .. q(d .. "/" .. name) .. "; ln -s " .. q(p) .. " " .. q(d .. "/" .. name)) end
  return d
end

-- the same in a new temporary directory
function M.dir(tools, extra)
  return M.fill(require("t").tmpdir() .. "/bin", tools, extra)
end

-- lines of a shell script that call a tool from MISSING or the `command` builtin (comments and
-- quoted program-name lists are the caller's business: pass `allow` patterns for those lines)
function M.offenders(text, allow)
  local out = {}
  local n = 0
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    n = n + 1
    local code = line:gsub("^%s*#.*$", ""):gsub("%s#%s.*$", "")
    local skip = false
    for _, a in ipairs(allow or {}) do if code:find(a) then skip = true end end
    if not skip and code ~= "" then
      for _, t in ipairs(M.MISSING) do
        if code:find("%f[%w%-]" .. t:gsub("%-", "%%-") .. "%f[^%w%-]") and not code:find("%$" .. t) then
          out[#out + 1] = n .. ": " .. t .. ": " .. line
        end
      end
      if code:find("%f[%w]command %-v") then out[#out + 1] = n .. ": command -v: " .. line end
    end
  end
  return out
end

if arg and arg[0] and arg[0]:match("minpath%.lua$") and arg[1] then
  local extra = {}
  for k = 2, #arg do local n, p = arg[k]:match("^([^=]+)=(.+)$"); if n then extra[n] = p end end
  M.fill(arg[1], nil, extra)
  return
end
return M
