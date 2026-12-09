-- remote/pins: the official static cloudflared binaries jiospidown may install where the package
-- feed has none (plan 17.4 step 4). Checksums are the SHA-256 digests GitHub publishes for the
-- release assets (the same values as the "SHA256 Checksums" list in the release notes), copied
-- when this file was last updated. A download that does not match is deleted and not installed.
-- Update with each jiospidown release:
--   gh api repos/cloudflare/cloudflared/releases/tags/<ver> --jq '.assets[] | .name + " " + (.size|tostring) + " " + .digest'
local M = {}

M.VERSION = "2026.11.2"
M.URL = "https://github.com/cloudflare/cloudflared/releases/download/" .. M.VERSION .. "/"
M.FILES = {
  arm64 = { file = "cloudflared-linux-arm64", size = 37820665, sha256 = "04a7b7f08bce85d56b26ffe1fdbfbb21a074495a363d16f0783c40e25b5c5281" },
  arm   = { file = "cloudflared-linux-arm",   size = 37148657, sha256 = "d219494581180764c6d2454409691bb06879d01b43cdeae12476070a7e4e4762" },
  amd64 = { file = "cloudflared-linux-amd64", size = 40334417, sha256 = "56f13335143ec0e22772963290683a84a04114a35ec64cbc794a4d39ff9bb8cf" },
  ["386"] = { file = "cloudflared-linux-386", size = 37738689, sha256 = "6bfb8ee3731194223d9a07f4a70f52c203525db5cccccbd55647a0d3c01641b1" },
}
-- where jiospidown puts a static binary (not kept across sysupgrade, like a package)
M.PATH = "/usr/libexec/jiospidown/cloudflared"

-- `uname -m` -> a key of FILES (nil: no official build, e.g. MIPS)
function M.arch(machine)
  machine = tostring(machine or ""):gsub("%s+", "")
  if machine == "aarch64" or machine == "arm64" then return "arm64" end
  if machine:match("^armv[67]") then return "arm" end
  if machine == "x86_64" then return "amd64" end
  if machine:match("^i[3-6]86$") then return "386" end
  return nil
end

function M.pick(machine)
  local a = M.arch(machine)
  local f = a and M.FILES[a]
  if not f then return nil end
  return { arch = a, url = M.URL .. f.file, size = f.size, sha256 = f.sha256, version = M.VERSION }
end

return M
