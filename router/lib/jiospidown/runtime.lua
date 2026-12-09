-- runtime: what every entry point (jiospidownd, api.lua, the CLI, `jiospidown setup`, the test
-- harnesses) needs once its configuration is loaded, built one way: the profile's vendor modules
-- and their hook dispatcher, the helper-script environment, the doctor, and the probe objects.
--
--   open(base, o) -> rt          o = { cfg (already loaded), quick (config.load quick mode) }
--   rt.base, rt.cfg
--   rt.vendor                    the profile's vendor modules (cfg.vendor), loaded
--   rt.vcall(fn, ...)            the first vendor hook fn that answers (not nil); nil when none does
--   rt.scriptenv                 "JIOSPIDOWN_RUN=... JIOSPIDOWN_DATA=... " when the paths are not the
--                                defaults, for helper scripts (adblock.sh, turso-send.sh, the CLI)
--   rt:doctor(extra) -> report, probes   doctor.run with this runtime's vendor hooks; extra =
--                                { coverage } (analytics/coverage.lua state). The probes of the
--                                first run are kept: rt.probes
--   rt:probe(dom) -> probe       the probe object for a domain: the doctor's choice when it ran in
--                                this process, else <run>/doctor.json "probes", the profile pin,
--                                caps.FALLBACK; built with the probes it reads (DEPS) first
--   scriptenv(cfg, base) -> string
local sys = require "jiospidown.sys"
local M = {}

-- probes that read another domain's probe from ctx.probes when they are made (caps.select fills
-- ctx.probes in DOMAINS order, so these come first there too)
M.DEPS = { adblock = { "dns" }, dns = { "dns_setup" }, ports = { "net" } }

function M.scriptenv(cfg, base)
  local run, data = cfg.run_dir or "/tmp/jiospidown", cfg.data_dir or (base .. "/data")
  return (run ~= "/tmp/jiospidown" and ("JIOSPIDOWN_RUN=" .. run .. " ") or "") .. (data ~= base .. "/data" and ("JIOSPIDOWN_DATA=" .. data .. " ") or "")
end

local R = {}
R.__index = R

function M.open(base, o)
  o = o or {}
  local cfg = o.cfg or require("jiospidown.config").load({ base = base, quick = o.quick })
  base = (base or cfg.base or "."):gsub("/+$", "")
  local vendor = {}
  for _, m in ipairs(cfg.vendor or {}) do local ok, v = pcall(require, m); if ok and type(v) == "table" then vendor[#vendor + 1] = v end end
  local rt = setmetatable({ base = base, cfg = cfg, vendor = vendor, scriptenv = M.scriptenv(cfg, base), built = {} }, R)
  function rt.vcall(fn, ...)
    for _, v in ipairs(vendor) do if v[fn] then local a, b = v[fn](...); if a ~= nil then return a, b end end end
  end
  return rt
end

function R:doctor(extra)
  local rep, probes = require("jiospidown.doctor").run({ cfg = self.cfg, sys = sys, vcall = self.vcall, vendor = self.vendor, base = self.base,
                                                      scriptenv = self.scriptenv, probes = {}, coverage = extra and extra.coverage })
  if not self.probes then self.probes = probes end
  return rep, probes
end

-- the module name for a domain when the doctor has not run here
local function chosen(self, dom)
  local CAPS = require "jiospidown.caps"
  local cfg = self.cfg
  if self.rep == nil then self.rep = sys.loadjson((cfg.run_dir or "/tmp/jiospidown") .. "/doctor.json", false) end
  local prof = cfg.P or require("jiospidown.config").profile(cfg.profile or "generic") or {}
  local rep = self.rep
  return (type(rep) == "table" and type(rep.probes) == "table" and rep.probes[dom]) or (prof.probes and prof.probes[dom]) or CAPS.FALLBACK[dom]
end

function R:probe(dom)
  if self.probes then return self.probes[dom] end
  if self.built[dom] ~= nil then return self.built[dom] or nil end
  self.built[dom] = false
  for _, d in ipairs(M.DEPS[dom] or {}) do self:probe(d) end
  local CAPS = require "jiospidown.caps"
  local name = chosen(self, dom)
  local mod = name and name ~= "none" and CAPS.load(name) or (CAPS.FALLBACK[dom] and CAPS.load(CAPS.FALLBACK[dom]))
  if not mod then return nil end
  local probes = {}
  for k, v in pairs(self.built) do if v then probes[k] = v end end
  local ctx = { cfg = self.cfg, base = self.base, scriptenv = self.scriptenv, probes = probes }
  local ok, obj = pcall(mod.new, ctx)
  if (not ok or type(obj) ~= "table") and CAPS.FALLBACK[dom] then ok, obj = pcall(CAPS.load(CAPS.FALLBACK[dom]).new, ctx) end
  if not ok or type(obj) ~= "table" then return nil end
  self.built[dom] = obj
  return obj
end

return M
