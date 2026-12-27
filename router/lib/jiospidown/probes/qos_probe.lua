-- probes/qos_probe: detects SQM/CAKE/qosify/nft-qos and flags HW offload bypass conflicts.
local sys = require "jiospidown.sys"
local M = {}

function M.probe(ctx)
  local sqm = sys.uci_show and (sys.uci_show("sqm") or "") or ""
  local qosify = sys.exists and sys.exists("/etc/init.d/qosify") or false
  local nft_qos = sys.exists and sys.exists("/etc/init.d/nft-qos") or false
  local sqm_on = sqm:find("enabled='1'", 1, true) ~= nil
  local qdisc = sqm:match("%.qdisc='([^']+)'") or (sqm_on and "cake" or nil)
  local engine = sqm_on and "sqm" or (qosify and "qosify" or (nft_qos and "nft-qos" or "none"))
  if engine == "none" then
    return { status = "missing", confidence = 0, why = "no_qos", subcaps = { engine = "none" }, signals = {} }
  end
  local fw_res = ctx.results and ctx.results.fw and ctx.results.fw.subcaps or {}
  local fw_uci = sys.uci_show and (sys.uci_show("firewall") or "") or ""
  local hw_off = fw_res.wed == true or fw_uci:find("flow_offloading_hw='1'", 1, true) ~= nil
  local conflict = (engine == "sqm" or engine == "qosify") and hw_off
  return {
    status = conflict and "degraded" or "native",
    src = engine,
    provider = "qos_probe",
    why = conflict and "offload_qos_conflict" or nil,
    why_text = conflict and "Hardware flow offload/WED bypasses SQM shaping on offloaded flows." or nil,
    badge = conflict and "Offload conflict" or nil,
    signals = {
      { key = "qos_engine", source = "uci", weight = 0.8, present = true },
      { key = "offload_conflict", source = "firewall", weight = -0.3, present = conflict },
    },
    subcaps = { engine = engine, qdisc = qdisc, offload_conflict = conflict },
  }
end

return M
