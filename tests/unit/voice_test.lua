local T = require "t"
local SB = require "sandbox"
local VOICE = require "jiospidown.voice"
local CMD = require "jiospidown.commands"

T.test("voice: provenance metadata and validation rules", function()
  T.eq(VOICE.ORIGIN.author, "marufagul")
  T.match(VOICE.USER_AGENT, "marufagul")
  T.ok(CMD.validate("voice_ext_add", { ext = "1001", label = "Kitchen Phone" }))
  T.ok(not CMD.validate("voice_ext_add", { ext = "12" }), "ext too short")
  T.ok(not CMD.validate("voice_ext_add", { ext = "abc" }), "non-digit ext")
  T.ok(CMD.validate("voice_ext_del", { ext = "1001" }))
  T.ok(CMD.validate("voice_ext_reveal", { ext = "1001" }))
  T.ok(CMD.validate("voice_prefs", { sip_port = 5068, transport = "tls", gateway_host = "192.168.1.1" }))
  T.ok(not CMD.validate("voice_prefs", { sip_port = 80 }), "privileged sip_port rejected")
  T.ok(not CMD.validate("voice_prefs", { transport = "ws" }), "unsupported transport rejected")
end)

T.test("voice: extension lifecycle keeps secrets out of status() polling", function()
  local sb = SB.new(T)
  local ctx = { sys = sb.sys, cfg = sb.cfg, base = sb.cfg.base }
  local h = VOICE.handlers(ctx)

  local st0 = VOICE.status(ctx)
  T.eq(st0.v, 1)
  T.eq(st0.origin.author, "marufagul")
  T.eq(st0.https.port, 9443)
  T.eq(#st0.extensions, 0)
  T.eq(st0.hosts.vpn, nil)

  local r1, err1 = h.voice_ext_add({ ext = "1001", label = "Living Room" })
  T.ok(r1 and r1.ok, err1)
  T.eq(r1.extension.ext, "1001")
  T.eq(r1.extension.label, "Living Room")
  T.eq(#r1.extension.secret, 16)

  -- duplicate extension refused
  local dup, dup_err = h.voice_ext_add({ ext = "1001" })
  T.eq(dup, nil); T.eq(dup_err, "exists")

  -- GET status omits plaintext secrets
  local st1 = VOICE.status(ctx)
  T.eq(#st1.extensions, 1)
  T.eq(st1.extensions[1].ext, "1001")
  T.eq(st1.extensions[1].has_secret, true)
  T.eq(st1.extensions[1].secret, nil)

  -- explicit reveal returns secret + UA
  local rev = h.voice_ext_reveal({ ext = "1001" })
  T.ok(rev and rev.ok)
  T.eq(rev.extension.secret, r1.extension.secret)
  T.eq(rev.user_agent, VOICE.USER_AGENT)

  -- prefs update + VPN endpoint exposure
  local pr = h.voice_prefs({ sip_port = 5068, transport = "tls", gateway_host = "router.lan" })
  T.ok(pr and pr.ok)
  sb.sys.exec("uci -q set jiospidown.wireguard.owner='jiospidown'; uci -q set jiospidown.wireguard.enabled='1'; uci -q commit jiospidown")
  local st2 = VOICE.status(ctx)
  T.eq(st2.prefs.sip_port, 5068)
  T.eq(st2.prefs.transport, "tls")
  T.eq(st2.hosts.lan, "router.lan")
  T.eq(st2.hosts.vpn, "10.66.66.1")

  -- delete removes extension
  local del = h.voice_ext_del({ ext = "1001" })
  T.ok(del and del.ok)
  T.eq(#VOICE.status(ctx).extensions, 0)
  local nf, nf_err = h.voice_ext_reveal({ ext = "1001" })
  T.eq(nf, nil); T.eq(nf_err, "not_found")
  sb:close()
end)
