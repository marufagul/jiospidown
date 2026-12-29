-- spectrum: lightweight optional probe for MT7986A + MT7976 ICAP raw-IQ spectrum analysers
-- (e.g. AKoo7/MT7976-SDR, adapted from h0m3us3r/w1700k-sdr). Zero binaries or GPL .ko modules
-- are bundled inside jiospidown; this keeps core PKGARCH:=all and low-footprint while exposing
-- status, warnings, and an optional SHA-256-verified on-demand installer when published on dist.
local sys = require "jiospidown.sys"
local UPD = require "jiospidown.update"

local M = {
  PORT = 8074,
  PORT_HEX = ":1F8A ", -- 8074 == 0x1F8A
  UPSTREAM = "https://github.com/AKoo7/MT7976-SDR",
  CREDIT = "AKoo7/MT7976-SDR (based on h0m3us3r/w1700k-sdr)",
  MATCHED_KO_KERNEL = "6.18.64",
  DIST_ASSET = "jiospidown-spectrum-aarch64",
  BIN_PATHS = {
    "/usr/libexec/jiospidown/spectrumd",
    "/root/spectrum/spectrumd",
    "/opt/jiospidown/spectrumd",
  },
}

function M.port_listening(proc_tcp, proc_tcp6)
  for _, txt in ipairs({ proc_tcp or "", proc_tcp6 or "" }) do
    for line in txt:gmatch("[^\n]+") do
      local cols = {}
      for tok in line:gmatch("%S+") do cols[#cols + 1] = tok end
      -- /proc/net/tcp: col 2 = local_address (hex_ip:hex_port), col 4 = state ("0A" = LISTEN)
      if cols[2] and cols[4] == "0A" and cols[2]:upper():sub(-5) == ":1F8A" then
        return true
      end
    end
  end
  return false
end

function M.find_bin(exists_fn)
  exists_fn = exists_fn or sys.exists
  for _, p in ipairs(M.BIN_PATHS) do
    if exists_fn(p) then return p end
  end
  return nil
end

function M.find_icap(ls_fn, exists_fn)
  ls_fn = ls_fn or sys.ls
  exists_fn = exists_fn or sys.exists
  local phys = ls_fn("/sys/kernel/debug/ieee80211") or {}
  local found = {}
  for _, phy in ipairs(phys) do
    local p = "/sys/kernel/debug/ieee80211/" .. phy .. "/mt76/icap_shot"
    if exists_fn(p) then found[#found + 1] = p end
  end
  return found
end

function M.board_compat(model, target, arch)
  local m = tostring(model or ""):lower()
  local t = tostring(target or ""):lower()
  local a = tostring(arch or ""):lower()
  if m:find("jidu6801", 1, true) then
    return false, "secure_boot", "JIDU6801 uses secure boot and is not supported by MT7976-SDR."
  end
  if m:find("jidu6j11", 1, true) or t:find("ipq", 1, true) or t:find("qualcomm", 1, true) then
    return false, "wrong_soc", "Qualcomm IPQ SoCs are not supported (MT7976-SDR is MediaTek MT7986A/MT7976 only)."
  end
  local is_jidu_ax = m:find("jidu6101", 1, true) or m:find("jidu6201", 1, true)
    or m:find("jidu6401", 1, true) or m:find("jidu6601", 1, true)
    or m:find("jidu6701", 1, true) or m:find("jidu6j01", 1, true)
  local is_mt7986 = m:find("mt7986", 1, true) or m:find("filogic", 1, true) or t:find("mediatek/filogic", 1, true)
  if is_jidu_ax or (is_mt7986 and (a:find("aarch64", 1, true) or a == "")) then
    return true, "mt7986", nil
  end
  return false, "unsupported_hw", nil
end

-- Pure detector for tests and live runtime
function M.evaluate(in_)
  in_ = in_ or {}
  local compat, reason, note = M.board_compat(in_.model, in_.target, in_.arch)
  local icap = in_.icap_paths or {}
  local has_icap = #icap > 0
  local running = in_.listening == true
  local bin = in_.bin_path
  local kernel = tostring(in_.kernel or "")
  local state
  if running then
    state = "running"
  elseif has_icap and bin then
    state = "ready"
  elseif has_icap then
    state = "needs_binary"
  elseif compat then
    state = "needs_module"
  else
    state = "unsupported"
  end
  local kernel_match = kernel ~= "" and kernel:sub(1, #M.MATCHED_KO_KERNEL) == M.MATCHED_KO_KERNEL
  return {
    v = 1,
    state = state,
    supported = compat,
    compat_reason = reason,
    compat_note = note,
    running = running,
    port = M.PORT,
    bin = bin,
    icap_paths = icap,
    has_icap = has_icap,
    kernel = kernel ~= "" and kernel or nil,
    matched_ko_kernel = M.MATCHED_KO_KERNEL,
    kernel_match = kernel_match,
    kills_wifi = true,
    bundled = false,
    asset = M.DIST_ASSET,
    upstream = M.UPSTREAM,
    credit = M.CREDIT,
    license_note = "MIT (spectrumd + UI) / GPL-2.0 (mt7915e_shot.ko — never bundled)",
  }
end

function M.status(ctx)
  ctx = ctx or {}
  local board = {}
  if sys.ubus then
    local ok, b = pcall(sys.ubus, "system", "board")
    if ok and type(b) == "table" then board = b end
  end
  local rel = board.release or {}
  local model = board.model or (sys.readf("/tmp/sysinfo/model") or ""):gsub("%s+$", "")
  local target = rel.target or ""
  local arch = rel.architecture or (sys.sh and sys.sh("uname -m"):gsub("%s+$", "")) or ""
  local kernel = (board.kernel or (sys.sh and sys.sh("uname -r")) or ""):gsub("%s+$", "")
  return M.evaluate({
    model = model,
    target = target,
    arch = arch,
    kernel = kernel,
    icap_paths = M.find_icap(),
    bin_path = M.find_bin(),
    listening = M.port_listening(sys.readf("/proc/net/tcp"), sys.readf("/proc/net/tcp6")),
  })
end

M.COMMANDS = {
  spectrum_install = { args = {} },
}

-- Optional on-demand verified binary fetch from dist (zero caller-supplied URLs).
-- Never installs GPL .ko modules automatically; requires matched ICAP kernel driver.
function M.handlers(ctx)
  ctx = ctx or {}
  local H = {}
  function H.spectrum_install()
    local st = M.status(ctx)
    if not st.supported and not st.has_icap then return nil, "unsupported" end
    if st.bin then return { ok = true, already = true, bin = st.bin } end
    if sys.replay then return { ok = true, queued = true, asset = M.DIST_ASSET } end
    local src = UPD.source_base()
    local sums, serr = UPD.get_url(src .. "/SHA256SUMS")
    if not sums then return nil, serr or "sums_missing" end
    if not UPD.find_sha256(sums, M.DIST_ASSET) then
      return nil, "no_dist_binary"
    end
    local run = ctx.run or "/tmp/jiospidown"
    local tmp = run .. "/" .. M.DIST_ASSET .. ".tmp"
    local tool = UPD.fetch_tool()
    if not tool then return nil, "no_tool" end
    local qurl = "'" .. (src .. "/" .. M.DIST_ASSET):gsub("'", "'\\''") .. "'"
    local rc = sys.exec(tool .. " -q -O " .. tmp .. " " .. qurl .. " 2>/dev/null")
    if rc ~= 0 or not sys.exists(tmp) then sys.remove(tmp); return nil, "download_failed" end
    local actual = (sys.sh("sha256sum " .. tmp .. " 2>/dev/null || openssl dgst -sha256 -r " .. tmp .. " 2>/dev/null") or ""):match("^([0-9a-fA-F]+)")
    local vok, vwhy = UPD.verify_sha256(sums, M.DIST_ASSET, actual)
    if not vok then sys.remove(tmp); return nil, vwhy end
    local dst = "/usr/libexec/jiospidown/spectrumd"
    sys.exec("mkdir -p /usr/libexec/jiospidown && mv " .. tmp .. " " .. dst .. " && chmod 755 " .. dst)
    return { ok = true, bin = dst }
  end
  return H
end

return M
