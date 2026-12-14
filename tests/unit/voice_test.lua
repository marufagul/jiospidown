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
  T.ok(CMD.validate("voice_trunk", { mode = "hgw", host = "127.0.0.1", port = 5068, transport = "tls", user = "+911140001234", password = "sec", domain = "ims.jio.com", user_agent = "JUICEJFV-1.4.11" }))
  T.ok(not CMD.validate("voice_trunk", { mode = "invalid" }), "unknown trunk mode rejected")
  T.ok(CMD.validate("voice_core_ctl", { action = "restart" }))
  T.ok(not CMD.validate("voice_core_ctl", { action = "destroy" }), "invalid core action rejected")
  T.ok(CMD.validate("voice_ai", { enabled = true, provider = "openai", api_key = "sk-x", model = "gpt-4o-realtime-preview", answer_after_s = 6, system_prompt = "Greet caller" }))
  T.ok(not CMD.validate("voice_ai", { enabled = true, provider = "unknown" }), "unknown AI provider rejected")
  T.ok(not CMD.validate("voice_ai", { enabled = true, provider = "openai", answer_after_s = 99 }), "excessive ring delay rejected")
  T.ok(CMD.validate("voice_record", { enabled = true, target = "usb", max_mb = 200 }))
  T.ok(not CMD.validate("voice_record", { enabled = true, target = "custom", custom_dir = "/tmp/../etc" }), "path traversal in custom_dir rejected")
  T.ok(CMD.validate("voice_webhook", { enabled = true, url = "https://example.com/hook", secret = "shh" }))
  T.ok(not CMD.validate("voice_webhook", { enabled = true, url = "ftp://bad.host/x" }), "non-http webhook url rejected")
  T.ok(CMD.validate("voice_rec_del", { file = "call_abc123.wav" }))
  T.ok(not CMD.validate("voice_rec_del", { file = "../secret.wav" }), "path traversal recording filename rejected")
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

T.test("voice: trunk config, ws_token, and core binary lifecycle", function()
  local sb = SB.new(T)
  local ctx = { sys = sb.sys, cfg = sb.cfg, base = sb.cfg.base }
  local h = VOICE.handlers(ctx)

  local store_path = VOICE.ensure_store(ctx)
  T.ok(sb.sys.exists(store_path), "ensure_store creates voice.json")
  local st0 = VOICE.status(ctx)
  T.ok(type(st0.core.ws_token) == "string" and #st0.core.ws_token >= 16, "ws_token initialized")

  -- control fails cleanly before jio-voice-core binary is installed
  local c0, c0_err = h.voice_core_ctl({ action = "start" })
  T.eq(c0, nil); T.eq(c0_err, "not_installed")

  -- configure upstream Jio HGW trunk and confirm password is never leaked in status()
  local tr, tr_err = h.voice_trunk({
    mode = "hgw", host = "127.0.0.1", port = 5068, transport = "tls",
    user = "+911140001234", password = "TopSecretPassword", domain = "ims.jio.com",
    user_agent = "JUICEJFV-1.4.11",
  })
  T.ok(tr and tr.ok, tr_err)
  T.eq(tr.mode, "hgw")
  local st1 = VOICE.status(ctx)
  T.eq(st1.trunk.mode, "hgw")
  T.eq(st1.trunk.port, 5068)
  T.eq(st1.trunk.transport, "tls")
  T.eq(st1.trunk.user, "+911140001234")
  T.eq(st1.trunk.has_password, true)
  T.eq(st1.trunk.password, nil)

  -- simulate installed jio-voice-core ELF in base dir
  sb.sys.writef(sb.cfg.base .. "/jio-voice-core", "\127ELFdummy")
  T.eq(VOICE.core_bin(sb.sys, sb.cfg), sb.cfg.base .. "/jio-voice-core")
  local st2 = VOICE.status(ctx)
  T.eq(st2.core.installed, true)
  T.eq(st2.gateway.core_installed, true)
  local rl = h.voice_core_ctl({ action = "reload" })
  T.ok(rl and rl.ok)
  T.eq(rl.action, "reload")

  -- Milestone 4: AI assistant, WAV recording & webhook redaction + rec_file_path + deletion
  local ai_r, ai_e = h.voice_ai({
    enabled = true, provider = "openai", api_key = "sk-secret-key-val",
    model = "gpt-4o-realtime-preview", answer_after_s = 4, system_prompt = "Screen calls",
  })
  T.ok(ai_r and ai_r.ok, ai_e)
  local rec_r, rec_e = h.voice_record({ enabled = true, target = "usb", max_mb = 150 })
  T.ok(rec_r and rec_r.ok, rec_e)
  local wh_r, wh_e = h.voice_webhook({ enabled = true, url = "https://hooks.example.com/voice", secret = "whsec_val" })
  T.ok(wh_r and wh_r.ok, wh_e)

  local st3 = VOICE.status(ctx)
  T.eq(st3.ai.enabled, true); T.eq(st3.ai.provider, "openai"); T.eq(st3.ai.has_api_key, true); T.eq(st3.ai.api_key, nil)
  T.eq(st3.webhook.enabled, true); T.eq(st3.webhook.has_secret, true); T.eq(st3.webhook.secret, nil)
  T.eq(st3.record.enabled, true); T.eq(st3.record.target, "usb")

  -- Create sample WAV & calls.json entry, verify safe lookup and deletion
  local rec_dir = st3.record.dir
  local wav_path = rec_dir .. "/call_sample1.wav"
  sb.sys.writef(wav_path, "RIFFdemo")
  sb.sys.writef((sb.cfg.data_dir or (sb.cfg.base .. "/data")) .. "/voice/calls.json", '[{"id":"c1","rec_file":"call_sample1.wav"}]')
  local got_p = VOICE.rec_file_path(ctx, "call_sample1.wav")
  T.ok(got_p and got_p:find("call_sample1%.wav$"))
  local bad_p, bad_err = VOICE.rec_file_path(ctx, "../key")
  T.eq(bad_p, nil); T.eq(bad_err, "file")
  local dr = h.voice_rec_del({ file = "call_sample1.wav" })
  T.ok(dr and dr.ok)
  T.eq(sb.sys.exists(wav_path), false)
  sb:close()
end)
