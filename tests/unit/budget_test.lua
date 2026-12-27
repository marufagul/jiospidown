-- Unit tests for budget.lua: 5-tier RAM/CPU sizing, flash wear-safe auto storage, and pressure hysteresis.
local T = ...
local B = require "jiospidown.budget"

local MB = 1024 * 1024

T.test("budget: 5-tier selection across 64MB MIPS to 4GB x86", function()
  T.eq(B.select_tier(64 * MB, 1, "mips").name, "T0_survival")
  T.eq(B.select_tier(64 * MB, 1, "mips").adblock_mode, "budget_disabled")
  T.eq(B.select_tier(128 * MB, 1, "arm").name, "T1_light")
  T.eq(B.select_tier(256 * MB, 2, "arm").name, "T2_standard")
  T.eq(B.select_tier(512 * MB, 4, "aarch64").name, "T3_full")
  T.eq(B.select_tier(4096 * MB, 4, "x86_64").name, "T4_workstation")
end)

T.test("budget: flash wear class & safe automatic storage defaults", function()
  T.eq(B.wear_class("jffs2", false, false), "high")
  T.eq(B.wear_class("ubifs", false, false), "medium")
  T.eq(B.wear_class("ext4", false, true), "low")
  T.eq(B.select_storage({ tier = "T0_survival", wear_class = "high", flash_free_bytes = 2 * MB }), "ram_only")
  T.eq(B.select_storage({ tier = "T3_full", wear_class = "medium", flash_free_bytes = 80 * MB }), "ram")
  T.eq(B.select_storage({ tier = "T4_workstation", wear_class = "low", flash_free_bytes = 2000 * MB }), "flash")
  T.eq(B.select_storage({ tier = "T3_full", wear_class = "medium", ext_rw_mount = true, ext_free_bytes = 500 * MB }), "usb")
end)

T.test("budget: MemAvailable pressure governor uses hysteresis without flapping", function()
  local st = B.step_pressure(nil, { mem_total_bytes = 128 * MB, mem_avail_bytes = 10 * MB }, 100)
  T.eq(st.state, "critical")
  -- Slightly above enter threshold (18 MB) must NOT recover yet
  st = B.step_pressure(st, { mem_total_bytes = 128 * MB, mem_avail_bytes = 18 * MB }, 120)
  T.eq(st.state, "critical")
  -- Above exit threshold (24 MB, 18.75% >= 15%) starts 30s dwell timer
  st = B.step_pressure(st, { mem_total_bytes = 128 * MB, mem_avail_bytes = 24 * MB }, 130)
  T.eq(st.state, "critical")
  st = B.step_pressure(st, { mem_total_bytes = 128 * MB, mem_avail_bytes = 24 * MB }, 165)
  T.eq(st.state, "elevated")
end)
