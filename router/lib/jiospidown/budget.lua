-- jiospidown/budget: 5-tier RAM/CPU/flash-wear budget engine & MemAvailable hysteresis governor.
-- Keeps 64 MB MIPS routers alive in zero-flash Survival Mode while unlocking full depth on 512 MB / x86.
local M = {}

local MB = 1024 * 1024

M.TIERS = {
  T0_survival = {
    name = "T0_survival", max_ram_mb = 64,
    tick_active_s = 5, tick_idle_s = 30, rt_metrics_s = 0,
    hist_len = 30, hist_1h = 0, hist_24h = 0,
    top_procs = false, top_procs_every_s = 0,
    conntrack_cap = 512, dns_sampling = false, dns_log_kb = 0,
    oui_unpack = false, mdns = false, adblock_mode = "budget_disabled",
    history_days = 2, default_storage = "ram_only", write_budget_mb = 0,
  },
  T1_light = {
    name = "T1_light", max_ram_mb = 128,
    tick_active_s = 3, tick_idle_s = 15, rt_metrics_s = 5,
    hist_len = 60, hist_1h = 30, hist_24h = 0,
    top_procs = false, top_procs_every_s = 0,
    conntrack_cap = 2048, dns_sampling = true, dns_log_kb = 128,
    oui_unpack = true, mdns = true, adblock_mode = "warn_heavy",
    history_days = 7, default_storage = "ram", write_budget_mb = 5,
  },
  T2_standard = {
    name = "T2_standard", max_ram_mb = 256,
    tick_active_s = 2, tick_idle_s = 10, rt_metrics_s = 2,
    hist_len = 120, hist_1h = 60, hist_24h = 0,
    top_procs = true, top_procs_every_s = 15,
    conntrack_cap = 8192, dns_sampling = true, dns_log_kb = 256,
    oui_unpack = true, mdns = true, adblock_mode = "on",
    history_days = 14, default_storage = "auto", write_budget_mb = 15,
  },
  T3_full = {
    name = "T3_full", max_ram_mb = 768,
    tick_active_s = 2, tick_idle_s = 10, rt_metrics_s = 1,
    hist_len = 180, hist_1h = 60, hist_24h = 96,
    top_procs = true, top_procs_every_s = 10,
    conntrack_cap = 32768, dns_sampling = true, dns_log_kb = 512,
    oui_unpack = true, mdns = true, adblock_mode = "on",
    history_days = 31, default_storage = "auto", write_budget_mb = 25,
  },
  T4_workstation = {
    name = "T4_workstation", max_ram_mb = nil,
    tick_active_s = 1, tick_idle_s = 5, rt_metrics_s = 1,
    hist_len = 300, hist_1h = 120, hist_24h = 96,
    top_procs = true, top_procs_every_s = 5,
    conntrack_cap = 65536, dns_sampling = true, dns_log_kb = 1024,
    oui_unpack = true, mdns = true, adblock_mode = "on",
    history_days = 90, default_storage = "flash", write_budget_mb = 100,
  },
}

local function copy(t)
  local o = {}
  for k, v in pairs(t) do o[k] = v end
  return o
end

-- Classify flash wear class from root filesystem type / backing storage
function M.wear_class(root_fstype, is_tmpfs_only, has_nvme_or_emmc)
  if is_tmpfs_only then return "volatile" end
  if has_nvme_or_emmc then return "low" end
  local fs = tostring(root_fstype or ""):lower()
  if fs == "tmpfs" or fs == "ramfs" then return "volatile" end
  if fs == "ext4" or fs == "f2fs" or fs == "btrfs" or fs == "xfs" then return "low" end
  if fs == "ubifs" then return "medium" end
  if fs == "jffs2" or fs == "squashfs" then return "high" end
  return "medium"
end

-- Choose safe automatic storage mode from tier, wear class, free bytes, and external mount info
function M.select_storage(info)
  info = info or {}
  local tier = info.tier or "T2_standard"
  local wear = info.wear_class or "medium"
  local free_mb = (tonumber(info.flash_free_bytes) or 0) / MB
  if info.ext_rw_mount and (tonumber(info.ext_free_bytes) or 0) >= 32 * MB then
    return info.ext_is_ssd and "disk" or "usb"
  end
  if wear == "volatile" or tier == "T0_survival" or free_mb < 4 then
    return "ram_only"
  end
  if wear == "low" and free_mb >= 128 then
    return "flash"
  end
  if wear == "high" or (wear == "medium" and free_mb < 30) then
    return "ram"
  end
  if wear == "medium" then
    return "ram"
  end
  return "ram"
end

-- Pick hardware budget tier from total RAM bytes, CPU count, and optional architecture
function M.select_tier(ram_bytes, cpus, arch)
  local ram_mb = (tonumber(ram_bytes) or 0) / MB
  cpus = math.max(1, math.floor(tonumber(cpus) or 1))
  local base
  if ram_mb <= 0 or ram_mb <= 64 then
    base = copy(M.TIERS.T0_survival)
  elseif ram_mb <= 128 then
    base = copy(M.TIERS.T1_light)
  elseif ram_mb <= 256 then
    base = copy(M.TIERS.T2_standard)
  elseif ram_mb <= 768 then
    base = (cpus >= 2 or ram_mb >= 384) and copy(M.TIERS.T3_full) or copy(M.TIERS.T2_standard)
  else
    base = copy(M.TIERS.T4_workstation)
  end
  -- Single-core CPU throttle for heavy sampling without shrinking RAM history
  if cpus == 1 and (base.name == "T3_full" or base.name == "T4_workstation") then
    base.conntrack_cap = math.floor(base.conntrack_cap / 2)
    base.top_procs_every_s = math.max(base.top_procs_every_s, 15)
  end
  base.ram_mb = math.floor(ram_mb + 0.5)
  base.cpus = cpus
  base.arch = arch
  return base
end

-- Hysteresis state machine for MemAvailable pressure (prevents flapping)
local RANK = { normal = 0, elevated = 1, critical = 2, emergency = 3 }

local function target_enter(avail_mb, pct, load1, cpus, psi_some10)
  if avail_mb < 8 or pct < 6 then return "emergency" end
  if avail_mb < 14 or pct < 10 then return "critical" end
  if avail_mb < 24 or pct < 18 then return "elevated" end
  if load1 and cpus and cpus > 0 and load1 > cpus * 2.5 then return "elevated" end
  if psi_some10 and psi_some10 > 20 then return "elevated" end
  return "normal"
end

local function can_exit(cur, avail_mb, pct, load1, cpus, psi_some10)
  if cur == "emergency" then return avail_mb >= 12 and pct >= 9 end
  if cur == "critical" then return avail_mb >= 20 and pct >= 15 end
  if cur == "elevated" then
    local l_ok = not (load1 and cpus and cpus > 0 and load1 > cpus * 2.0)
    local p_ok = not (psi_some10 and psi_some10 > 15)
    return avail_mb >= 32 and pct >= 24 and l_ok and p_ok
  end
  return true
end

function M.step_pressure(prev_state, sample, now)
  local st = prev_state and copy(prev_state) or { state = "normal", since = now or 0, recover_since = nil }
  now = tonumber(now) or 0
  sample = sample or {}
  local tot = tonumber(sample.mem_total_bytes) or 0
  local avail = tonumber(sample.mem_avail_bytes) or tot
  if tot <= 0 then return st end
  local avail_mb = avail / MB
  local pct = (avail * 100) / tot
  local tgt = target_enter(avail_mb, pct, sample.load1, sample.cpus, sample.psi_some10)
  local cur_r, tgt_r = RANK[st.state] or 0, RANK[tgt] or 0
  if tgt_r > cur_r then
    -- Enter higher pressure immediately to protect router stability
    st.state = tgt
    st.since = now
    st.recover_since = nil
  elseif tgt_r < cur_r and can_exit(st.state, avail_mb, pct, sample.load1, sample.cpus, sample.psi_some10) then
    if not st.recover_since then
      st.recover_since = now
    elseif (now - st.recover_since) >= 30 then
      -- Step down one level at a time after 30s dwell
      local down = { emergency = "critical", critical = "elevated", elevated = "normal" }
      st.state = down[st.state] or "normal"
      st.since = now
      st.recover_since = nil
    end
  else
    st.recover_since = nil
  end
  st.avail_mb = math.floor(avail_mb * 10 + 0.5) / 10
  st.avail_pct = math.floor(pct * 10 + 0.5) / 10
  return st
end

-- Build effective runtime budget merging tier defaults, user overrides, storage selection, and pressure shedding
function M.compute(sysinfo, pressure_state, overrides)
  sysinfo = sysinfo or {}
  overrides = overrides or {}
  local tier = M.select_tier(sysinfo.ram_bytes, sysinfo.cpus, sysinfo.arch)
  local wear = M.wear_class(sysinfo.root_fstype, sysinfo.is_tmpfs_only, sysinfo.has_nvme_or_emmc)
  local storage_mode = (overrides.storage_mode and overrides.storage_mode ~= "auto")
    and overrides.storage_mode
    or M.select_storage({
      tier = tier.name,
      wear_class = wear,
      flash_free_bytes = sysinfo.flash_free_bytes,
      ext_rw_mount = sysinfo.ext_rw_mount,
      ext_free_bytes = sysinfo.ext_free_bytes,
      ext_is_ssd = sysinfo.ext_is_ssd,
    })
  local pstate = pressure_state and pressure_state.state or "normal"
  tier.tier = tier.name
  tier.wear_class = wear
  tier.storage_mode = storage_mode
  tier.pressure = pstate
  if storage_mode == "ram_only" then tier.write_budget_mb = 0 end
  if pstate == "elevated" then
    tier.top_procs = false
    tier.conntrack_cap = math.max(256, math.floor(tier.conntrack_cap / 2))
    tier.tick_idle_s = tier.tick_idle_s * 2
  elseif pstate == "critical" then
    tier.top_procs = false
    tier.rt_metrics_s = 0
    tier.dns_sampling = false
    tier.mdns = false
    tier.hist_len = math.max(15, math.floor(tier.hist_len / 2))
    tier.conntrack_cap = math.max(256, math.floor(tier.conntrack_cap / 4))
  elseif pstate == "emergency" then
    tier.tick_active_s = 10
    tier.tick_idle_s = 30
    tier.top_procs = false
    tier.rt_metrics_s = 0
    tier.dns_sampling = false
    tier.mdns = false
    tier.oui_unpack = false
    tier.hist_len = 15
    tier.conntrack_cap = 256
    if overrides.auto_shed_adblock then tier.adblock_mode = "budget_disabled" end
  end
  return tier
end

return M
