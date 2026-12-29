-- Unit tests for expanded secret redaction (redact.lua) and anonymous hw_fingerprint.v1 (report.lua / doctor.lua).
local T = ...
local sys = require "jiospidown.sys"
local RED = require "jiospidown.redact"
local REP = require "jiospidown.report"
local DOC = require "jiospidown.doctor"

local SECRETS = {
  wg_priv = "yAnz5TF+lXXJte14tji3zL5q2r8mN0pQ4sT6uV8wX0Y=",
  wg_psk = "kL9mN2pQ5rS8tU1vW4xY7zA0bC3dE6fG9hI2jK5lM8o=",
  ovpn_key = "MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC",
  ovpn_tc = "0123456789abcdef0123456789abcdef0123456789abcdef",
  ovpn_ta = "fedcba9876543210fedcba9876543210fedcba9876543210",
  pppoe_pw = "pppoe-super-secret-99",
  pin = "8421",
  imei = "356789012345678",
  imsi = "404450123456789",
  iccid = "89914501234567890123",
  api_tok = "tok_live_98765",
  ddns_pw = "ddns-pass-4321",
  bearer_tok = "short-bearer-99",
  pub_ip = "49.36.21.7",
  priv_ip = "192.168.1.99",
  mac = "a4:83:e7:5c:10:99",
  ssid = "SecretHomeWiFi",
  host = "Alice-Laptop",
  domain = "secret.home.net",
  serial = "SN998877665544",
}

T.test("redact: scrubs WG/AWG, OpenVPN blocks, PPPoE, modem IDs, and API/DDNS tokens", function()
  local sample = table.concat({
    "[Interface]",
    "PrivateKey = " .. SECRETS.wg_priv,
    "PublicKey = public-key-kept-ok",
    "PresharedKey = " .. SECRETS.wg_psk,
    "<key>",
    "-----BEGIN PRIVATE KEY-----",
    SECRETS.ovpn_key,
    "-----END PRIVATE KEY-----",
    "</key>",
    "<tls-crypt>",
    SECRETS.ovpn_tc,
    "</tls-crypt>",
    "<tls-auth>",
    SECRETS.ovpn_ta,
    "</tls-auth>",
    "network.wan.password='" .. SECRETS.pppoe_pw .. "'",
    "config interface 'wan'",
    "\toption password '" .. SECRETS.pppoe_pw .. "'",
    "\toption private_key '" .. SECRETS.wg_priv .. "'",
    "\toption preshared_key '" .. SECRETS.wg_psk .. "'",
    "\toption pincode '" .. SECRETS.pin .. "'",
    "  |   equipment id: " .. SECRETS.imei,
    "  |           imsi: " .. SECRETS.imsi,
    "  |          iccid: " .. SECRETS.iccid,
    '{"imei": ' .. SECRETS.imei .. ', "pincode": "' .. SECRETS.pin .. '", "PrivateKey": "' .. SECRETS.wg_priv .. '", "PresharedKey": "' .. SECRETS.wg_psk .. '"}',
    "https://dyn.example.org/update?token=" .. SECRETS.api_tok .. "&ddns_password=" .. SECRETS.ddns_pw,
    "Authorization: Bearer " .. SECRETS.bearer_tok,
    "dhcp.@dnsmasq[0].authoritative='1'",
    "ddns.cf.ddns_service_name='cloudflare.com-v4'",
    "wireless.wl0.ssid='" .. SECRETS.ssid .. "'",
    "sta " .. SECRETS.mac .. " ip " .. SECRETS.pub_ip .. " host " .. SECRETS.host .. " dom " .. SECRETS.domain,
  }, "\n")

  local R = RED.new()
  R:learn(sample)
  R:learn('1796528850 ' .. SECRETS.mac .. ' ' .. SECRETS.priv_ip .. ' ' .. SECRETS.host .. ' *\n', "leases")
  local out = R:text(sample)

  for _, key in ipairs({
    "wg_priv", "wg_psk", "ovpn_key", "ovpn_tc", "ovpn_ta",
    "pppoe_pw", "pin", "imei", "imsi", "iccid", "api_tok",
    "ddns_pw", "bearer_tok", "pub_ip", "mac", "ssid", "host", "domain",
  }) do
    T.ok(not out:lower():find(SECRETS[key]:lower(), 1, true), "leaked " .. key)
  end
  T.match(out, "Authorization: Bearer <redacted>", "bearer header keeps scheme")
  T.match(out, "PublicKey = public%-key%-kept%-ok", "public key kept")
  T.match(out, "authoritative='1'", "authoritative kept")
  T.match(out, "ddns_service_name='cloudflare%.com%-v4'", "service name kept")
  T.ok(R:stats().secrets >= 12, "secrets counted")
end)

T.test("report.fingerprint: emits anonymous hw_fingerprint.v1 with zero leaks", function()
  local dirty_manifest = {
    v = 1,
    generated_ts = 1796488800,
    boot_id = "secret-boot-" .. SECRETS.serial,
    hash = "fnv:deadbeef",
    device = {
      model = "GL.iNet GL-X3000 " .. SECRETS.pub_ip .. " " .. SECRETS.priv_ip .. " " .. SECRETS.mac .. " " .. SECRETS.ssid .. " " .. SECRETS.imei,
      board_name = "glinet,gl-x3000",
      arch = "aarch64",
      kernel = "6.12.23-openwrt-custom",
      distro = { id = "glinet", fork = "glinet", version = "24.10.4" },
      pkg_mgr = { manager = "opkg", db_path = "/usr/lib/opkg/status" },
      ram_bytes = 507904 * 1024,
      cpus = 4,
      switch_arch = "dsa",
      wear_class = "medium",
    },
    caps = {
      runtime = {
        status = "native", confidence = 1.0, provider = "runtime_env", cost_ms = 3,
        subcaps = { hostname = SECRETS.host, serial = SECRETS.serial, private_key = SECRETS.wg_priv },
        signals = { { key = "k", present = true } },
        why_text = "should never appear " .. SECRETS.pppoe_pw,
      },
      fw = {
        status = "native", confidence = 0.9, provider = "fw_nft", cost_ms = 4,
        subcaps = { backend = "fw4", wed = true, note = SECRETS.wg_psk },
      },
      wifi = {
        status = "native", confidence = 0.95, provider = "wifi_hostapd", cost_ms = 6,
        subcaps = { drivers = { "mt7996e", "bad driver!" }, ssid = SECRETS.ssid },
      },
      wifi_caps = {
        status = "native", confidence = 1.0, provider = "wifi_caps", cost_ms = 8,
        subcaps = { bands = { "2.4", "5", "6", "invalid" }, max_std = "be" },
      },
      qos = {
        status = "degraded", confidence = 0.5, provider = "qos_probe",
        why = "offload_qos_conflict", cost_ms = 2,
        why_text = "leak " .. SECRETS.domain .. " " .. SECRETS.priv_ip,
      },
      modem = {
        status = "native", confidence = 1.0, provider = "modem_probe",
        why = SECRETS.imei, cost_ms = 5,
        subcaps = { proto = "modemmanager", imei = SECRETS.imei, imsi = SECRETS.imsi, iccid = SECRETS.iccid },
      },
      dns = {
        status = "native", confidence = 1.0, provider = "dns_extras",
        why = SECRETS.priv_ip, cost_ms = 1,
        subcaps = { password = SECRETS.pppoe_pw },
      },
    },
  }

  local fp = REP.fingerprint(dirty_manifest, "2.0.0-test")
  T.eq(fp.schema, "hw_fingerprint.v1")
  T.eq(fp.jiospidown_ver, "2.0.0-test")
  T.eq(fp.board_name, "glinet,gl-x3000")
  T.eq(fp.model, "redacted", "dirty model scrubbed")
  T.eq(fp.arch, "aarch64")
  T.eq(fp.kernel_mm, "6.12", "major.minor only")
  T.eq(fp.distro_id, "glinet")
  T.eq(fp.distro_ver, "24.10.4")
  T.eq(fp.ram_mb_bucket, "257-512")
  T.eq(fp.cpus, 4)
  T.eq(fp.wear_class, "medium")
  T.eq(fp.switch_arch, "dsa")
  T.eq(fp.fw_backend, "fw4")
  T.eq(fp.pkg_mgr, "opkg")
  T.same(fp.wifi_drivers, { "mt7996e" })
  T.same(fp.bands, { "2.4", "5", "6" })
  T.eq(fp.max_std, "be")
  T.eq(fp.caps_summary.qos.why, "offload_qos_conflict")
  T.eq(fp.caps_summary.modem.why, nil, "IMEI in why dropped")
  T.eq(fp.caps_summary.dns.why, nil, "private IP in why dropped")

  -- caps_summary contains strictly the allowed 5 fields
  local allowed = { status = true, confidence = true, provider = true, why = true, cost_ms = true }
  for cid, entry in pairs(fp.caps_summary) do
    for k in pairs(entry) do
      T.ok(allowed[k], "unexpected field " .. k .. " in caps_summary." .. cid)
    end
  end

  local encoded = sys.json.stringify(fp)
  T.ok(#encoded < 2500, "compact JSON size: " .. #encoded)
  for k, v in pairs(SECRETS) do
    T.ok(not encoded:lower():find(v:lower(), 1, true), "fingerprint leaked " .. k)
  end

  -- clean hardware name survives intact
  local clean_manifest = {
    device = { model = "GL.iNet GL-X3000", board_name = "glinet,gl-x3000", arch = "aarch64", kernel = "5.15.158",
               distro = { id = "glinet", version = "23.05.3" }, pkg_mgr = { manager = "opkg" },
               ram_bytes = 59392 * 1024, cpus = 2, switch_arch = "single_nic_vlan", wear_class = "high" },
    caps = { fw = { status = "native", confidence = 1, provider = "fw_nft", cost_ms = 2, subcaps = { backend = "fw4" } } },
  }
  local fp2 = DOC.fingerprint({}, { manifest = clean_manifest, version = "2.0.0-test" })
  T.eq(fp2.schema, "hw_fingerprint.v1")
  T.eq(fp2.model, "GL.iNet GL-X3000")
  T.eq(fp2.kernel_mm, "5.15")
  T.eq(fp2.ram_mb_bucket, "<=64")
end)
