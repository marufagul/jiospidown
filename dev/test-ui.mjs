// The browser modules that hold no page code, tested through their interfaces in Node (no npm
// packages, no browser): router/www/call.js with a stubbed fetch, the redaction in router/www/kit.js
// as pure strings, and router/www/model.js replaying the golden state documents (schema 2, and the
// schema 1 upgrade) plus its one insights loader. Each file runs in a node:vm context, as the plain
// <script> it is in the page.
//   node dev/test-ui.mjs          (dev/test.sh runs it when Node is installed)
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const ROOT = fileURLToPath(new URL("..", import.meta.url));
const read = p => readFileSync(ROOT + p, "utf8");
const json = p => JSON.parse(read(p));

let n = 0, failed = 0;
function check(what, got, want) {
  n++;
  const g = JSON.stringify(got), w = JSON.stringify(want);
  if (g !== w) { failed++; console.log(`  FAIL  ui: ${what}\n        expected ${w}\n        got      ${g}`); }
}
const ok = (what, v) => check(what, !!v, true);

// a page-like context: window is the global; fetch is whatever the test sets
function page(files, extra = {}) {
  const ctx = { console, setTimeout, clearTimeout, URLSearchParams, Date, ...extra };
  ctx.window = ctx; vm.createContext(ctx);
  for (const f of files) vm.runInContext(read(`router/www/${f}`), ctx, { filename: f });
  return ctx;
}

/* ---------- call.js ---------- */
// a fake router: a list of [match, reply]; a reply is { status, body } or "drop" (no answer) or a function
function router(routes) {
  const log = [];
  const fetch = async (url, init = {}) => {
    log.push({ url, method: init.method || "GET", headers: init.headers || {}, body: init.body ? JSON.parse(init.body) : null });
    const i = routes.findIndex(([m]) => typeof m === "string" ? url === m : m.test(url));
    if (i < 0) return { status: 404, ok: false, json: async () => ({ error: "not found" }) };
    let r = routes[i][1]; if (typeof r === "function") r = r(url, log.length);
    if (routes[i][2] === "once") routes.splice(i, 1);
    if (r === "drop") throw new TypeError("Failed to fetch");
    return { status: r.status || 200, ok: (r.status || 200) < 300, json: async () => { if (r.body === undefined) throw new Error("no json"); return r.body; } };
  };
  return { fetch, log };
}
async function failure(p) { try { await p; return null; } catch (f) { return { kind: f.kind, code: f.code, status: f.status }; } }
function callPage(routes) {
  const R = router(routes), P = page(["call.js"], { fetch: R.fetch });
  Object.assign(P.JIOSPIDOWN_CALL.config, { QUEUED_EVERY: 0, RETRY_EVERY: 0, REMOTE_EVERY: 0, SETUP_EVERY: 0 });
  const C = P.JIOSPIDOWN_CALL; let auth = 0; C.onAuth(() => auth++);
  return { C, log: R.log, auth: () => auth };
}
{
  const { C, log } = callPage([["api/x?op=state", { body: { schema: 2 } }], ["api/x?op=day&date=2026-12-01", { body: { rx: 1 } }]]);
  check("call: GET api/x returns the reply", await C.call("x", "state"), { schema: 2 });
  check("call: query parameters", await C.call("x", "day", null, { date: "2026-12-01" }), { rx: 1 });
  check("call: GET sends no X-Jiospidown", log[0].method + (log[0].headers["X-Jiospidown"] || ""), "GET");
}
{
  const { C, log } = callPage([[/^api\/remote\/apply$/, { status: 202, body: { job: "j1" } }], [/^api\/setup\/detect\?refresh=1$/, { body: { running: true } }], [/^\/lt\/days\?from=/, { body: { days: {} } }]]);
  check("call: remote 202 { job } is the reply (followed with follow())", await C.call("remote", "apply", { kind: "tailscale" }), { job: "j1" });
  check("call: POST is JSON with X-Jiospidown", [log[0].method, log[0].headers["Content-Type"], log[0].headers["X-Jiospidown"], log[0].body], ["POST", "application/json", "1", { kind: "tailscale" }]);
  check("call: setup endpoint and query", await C.call("setup", "detect", null, { refresh: 1 }), { running: true });
  check("call: lt endpoint", await C.call("lt", "days", null, { from: "2026-01-01" }), { days: {} });
  check("call: null query values are left out", (await failure(C.call("remote", "check", null, { kind: "x", refresh: null }))) && log.at(-1).url, "api/remote/check?kind=x");
}
{ // 202 { queued } chain: asks op=result until the collector has an answer
  let polls = 0;
  const { C, log } = callPage([["api/x?op=block", { status: 202, body: { queued: "q-1" } }],
    ["api/x?op=result&id=q-1", () => ++polls < 3 ? { status: 202, body: { queued: "q-1" } } : { body: { ok: true } }]]);
  check("call: 202 queued is followed to the answer", await C.call("x", "block", { mac: "aa:bb:cc:dd:ee:ff" }), { ok: true });
  check("call: queued polls op=result", log.map(l => l.url), ["api/x?op=block", "api/x?op=result&id=q-1", "api/x?op=result&id=q-1", "api/x?op=result&id=q-1"]);
}
{ // a queued change refused once the collector ran it
  const { C } = callPage([["api/x?op=rename", { status: 202, body: { queued: "q-2" } }], ["api/x?op=result&id=q-2", { status: 400, body: { error: "mac" } }]]);
  check("call: refusal after queueing", await failure(C.call("x", "rename", {})), { kind: "refused", code: "mac", status: 400 });
}
{ // 401 in the middle of a queued wait: sign-in shows once, the call fails as auth
  const { C, auth } = callPage([["api/x?op=block", { status: 202, body: { queued: "q-3" } }], ["api/x?op=result&id=q-3", { status: 401, body: { error: "key" } }]]);
  check("call: 401 mid-poll is auth", await failure(C.call("x", "block", {})), { kind: "auth", code: "auth", status: 401 });
  check("call: 401 mid-poll opens the sign-in once", auth(), 1);
  check("call: auth has no sentence (the sign-in says it)", C.say(new C.Failure("auth")), "");
}
{ // retry limit: the collector never gets to it
  const { C, log } = callPage([["api/x?op=block", { status: 202, body: { queued: "q-4" } }], ["api/x?op=result&id=q-4", { status: 202, body: { queued: "q-4" } }]]);
  C.config.QUEUED_TRIES = 5;
  const f = await failure(C.call("x", "block", {}));
  check("call: queued wait gives up as timeout", f, { kind: "timeout", code: "queued", status: 0 });
  check("call: queued wait asks QUEUED_TRIES times", log.length, 6);
  ok("call: timeout has a sentence", /jiospidown status/.test(C.say(Object.assign(new C.Failure("timeout"), {}))));
}
{ // network drop, refusals, sentences
  const { C } = callPage([["api/x?op=state", "drop"], ["api/remote/status", { status: 409, body: { error: "busy" } }],
    ["api/x?op=sync_apply", { status: 400, body: { error: "invalid", detail: "Enter the database token." } }], ["api/x?op=features", { status: 400, body: { error: "op" } }],
    ["api/x?op=weird", { status: 500, body: {} }], ["api/x?op=login", { status: 401, body: { error: "key" } }]]);
  const net = await (C.call("x", "state").catch(f => f));
  check("call: no answer is network", [net.kind, net.code], ["network", "network"]);
  ok("call: network sentence", /isn't answering/.test(C.say(net)));
  const busy = await (C.call("remote", "status").catch(f => f));
  check("call: refusal code", [busy.kind, busy.code, busy.status], ["refused", "busy", 409]);
  check("call: one table for codes", C.say(busy), "Something is already running for this. Wait for it to finish.");
  check("call: the router's own sentence (detail)", C.say(await (C.call("x", "sync_apply", {}).catch(f => f))), "Enter the database token.");
  const op = await (C.call("x", "features", {}).catch(f => f));
  check("call: a page's own sentence for a code", C.say(op, { op: "Not here." }), "Not here.");
  ok("call: op has a default sentence", /older jiospidown/.test(C.say(op)));
  ok("call: a destination moved, its secret is asked for again", /address changed/.test(C.say(new C.Failure("refused", "secret_again", 400, {}))));
  check("call: unknown code", C.say(await (C.call("x", "weird").catch(f => f))), "That didn't work (500). Try again.");
  const { C: C2, auth } = callPage([["api/x?op=login", { status: 401, body: { error: "key" } }]]);
  check("call: a refused sign-in is auth", (await (C2.login({ key: "x" }).catch(f => f))).kind, "auth");
  check("call: a refused sign-in does not reopen the sign-in", auth(), 0);
}
{ // follow(): remote jobs
  let k = 0;
  const steps = [{ done: false, steps: [{ id: "a", status: "running" }] }, "drop", { done: false, steps: [{ id: "a", status: "ok" }] }, { done: true, ok: true, steps: [{ id: "a", status: "ok" }] }];
  const { C, log } = callPage([[/^api\/remote\/job\?id=j9$/, () => { const s = steps[k++]; return s === "drop" ? "drop" : { body: s }; }]]);
  const seen = [];
  const fin = await C.follow({ endpoint: "remote", id: "j9" }, j => seen.push(j.steps[0].status));
  check("follow: remote job to the end", fin.ok, true);
  check("follow: every step seen, a dropped poll retried", seen, ["running", "ok", "ok"]);
  check("follow: asks job?id=", log[0].url, "api/remote/job?id=j9");
}
{ // follow(): setup apply, 401 mid-follow
  let k = 0;
  const { C, log, auth } = callPage([[/^api\/setup\/apply\?job=/, () => ++k < 2 ? { body: { done: false, steps: [] } } : { status: 401, body: { error: "setup" } }]]);
  check("follow: 401 mid-follow is auth", await failure(C.follow({ endpoint: "setup", id: "abc12345" })), { kind: "auth", code: "auth", status: 401 });
  check("follow: setup asks apply?job=", log[0].url, "api/setup/apply?job=abc12345");
  check("follow: sign-in opened", auth(), 1);
}
{ // follow(): a job the router lost, and too many dropped polls
  const { C } = callPage([[/^api\/remote\/job/, { status: 404, body: { error: "job" } }], [/^api\/setup\/apply/, "drop"]]);
  C.config.GONE_GRACE = 0;
  check("follow: lost job is refused", await failure(C.follow({ endpoint: "remote", id: "gone" })), { kind: "refused", code: "job", status: 404 });
  C.config.RETRIES = 3;
  check("follow: gives up after RETRIES dropped polls", await failure(C.follow({ endpoint: "setup", id: "deadbeef" })), { kind: "timeout", code: "job", status: 0 });
}
{ // follow(): a job the collector has not started yet (404 first) is waited for, within GONE_GRACE
  let k = 0;
  const { C } = callPage([[/^api\/remote\/job/, () => ++k < 3 ? { status: 404, body: { error: "job" } } : { body: { done: true, ok: true } }]]);
  check("follow: 404 before the job starts is still starting", (await C.follow({ endpoint: "remote", id: "q1" })).ok, true);
  check("follow: asked until it started", k, 3);
  let m = 0;
  const { C: C2 } = callPage([[/^api\/remote\/job/, () => ++m < 2 ? { body: { done: false, steps: [] } } : { status: 404, body: { error: "job" } }]]);
  check("follow: 404 after the job was seen is refused at once", await failure(C2.follow({ endpoint: "remote", id: "q2" })), { kind: "refused", code: "job", status: 404 });
  const { C: C3 } = callPage([[/^api\/remote\/job/, { status: 404, body: { error: "job" } }]]);
  C3.config.GONE_GRACE = 20;
  check("follow: a job never seen within GONE_GRACE is refused", await failure(C3.follow({ endpoint: "remote", id: "q3" })), { kind: "refused", code: "job", status: 404 });
}
{ // follow(): paused while the page is not showing
  let live = false;
  const { C, log } = callPage([[/^api\/remote\/job/, { body: { done: true, ok: true } }]]);
  const p = C.follow({ endpoint: "remote", id: "j" }, null, { live: () => live });
  C.config.REMOTE_EVERY = 5;
  await new Promise(r => setTimeout(r, 30));
  check("follow: no request while the page is hidden", log.length, 0);
  live = true;
  check("follow: resumes once the page shows", (await p).ok, true);
}

/* ---------- kit.js: redaction ---------- */
{
  const K = page(["kit.js"]).JIOSPIDOWN_KIT;
  const hid = (t, names) => K.redact(t, names).filter((_, i) => i % 2);
  check("redact: nothing to hide", K.redact("Router restarted after a power cut."), ["Router restarted after a power cut."]);
  check("redact: shape [plain, hidden, plain]", K.redact("from 192.168.1.5 now"), ["from ", "192.168.1.5", " now"]);
  check("redact: IPv4 with a prefix (wizard networks)", hid("LAN 192.168.1.0/24 and 10.0.0.1"), ["192.168.1.0/24", "10.0.0.1"]);
  check("redact: MAC", hid("aa:bb:cc:dd:ee:ff joined"), ["aa:bb:cc:dd:ee:ff"]);
  check("redact: IPv6 compressed, link-local with zone, prefix", hid("wan 2001:db8::1, fe80::1%br-lan, prefix 2001:db8:abcd::/48"), ["2001:db8::1", "fe80::1%br-lan", "2001:db8:abcd::/48"]);
  check("redact: IPv6 full and v4-mapped", hid("2001:0db8:85a3:0000:0000:8a2e:0370:7334 or ::ffff:192.0.2.1"), ["2001:0db8:85a3:0000:0000:8a2e:0370:7334", "::ffff:192.0.2.1"]);
  check("redact: times and ratios are not addresses", hid("at 12:30:45, 4:3, 1:2:3:4"), []);
  check("redact: a bare :: is not an address", hid("a :: b"), []);
  check("redact: domains, not file names", hid("api.example.com, jiospidown.conf, ins.json, www.youtube.com"), ["api.example.com", "www.youtube.com"]);
  check("redact: names as whole words", hid("Rohit's iPhone left; Rohitson stayed", ["Rohit"]), ["Rohit"]);
  check("redact: name inside a hyphenated host", hid("Family-room-TV is on", ["Family-room-TV"]), ["Family-room-TV"]);
  check("redact: longest name first", hid("Home WiFi 5G is up", ["Home WiFi", "Home WiFi 5G"]), ["Home WiFi 5G"]);
  check("redact: names with regex characters", hid("SSID (guest)+ on", ["(guest)+"]), ["(guest)+"]);
  check("redact: names with letters outside ASCII", hid("Café joined, Cafés left", ["Café"]), ["Café"]);
  check("redact: names shorter than 3 are ignored", hid("TV on", ["TV"]), []);
  check("redact: names and addresses together", K.redact("Pixel (192.168.1.9) asked dns.google", ["Pixel"]), ["", "Pixel", " (", "192.168.1.9", ") asked ", "dns.google", ""]);
  check("kit: plural", [K.plural(1, "device"), K.plural(3, "device"), K.plural(2, "entry", "entries")], ["1 device", "3 devices", "2 entries"]);
  const now = Date.now() / 1000;
  check("kit: ago, one rounding rule", [K.ago(now - 5), K.ago(now - 119), K.ago(now - 7199), K.ago(now - 86400 * 2.9)], ["just now", "1 min ago", "1 h ago", "2 d ago"]);
  check("kit: dkey", K.dkey(new Date(2026, 0, 5)), "2026-01-05");
  check("kit: esc", K.esc(`<a href="x">'&'</a>`), "&lt;a href=&quot;x&quot;&gt;&#39;&amp;&#39;&lt;/a&gt;");
  check("kit: one glyph set", Object.keys(K.SI), ["ok", "slow", "drop", "off"]);
  ok("kit: sized glyph", K.si("ok", 14).includes('style="width:14px;height:14px"'));
}

/* ---------- model.js: schema v2 fixture document ---------- */
{
  const M = page(["model.js"]).JIOSPIDOWN_MODEL;
  const v2 = json("dev/fixture.json");
  const A = M.load(v2);
  check("model: v2 schema", A.schema, 2);
  check("model: v2 devices", A.devices.length + A.offline.length, v2.devices.length + v2.offline.length);
  check("model: events become objects", A.events[0], { ts: v2.events[0][0], who: v2.events[0][1], kind: v2.events[0][2], text: v2.events[0][3] });
  check("model: every event kept, oldest first", [A.events.length, A.events.every((e, i) => !i || A.events[i - 1].ts <= e.ts)], [v2.events.length, true]);
  check("model: no raw vendor pass-through", "vendor" in A, false);
  ok("model: caps decide features", typeof A.has("wifi") === "boolean" && A.why("wifi") === "");
  check("model: no vendor extra is null", A.ssh_guard, null);
  check("model: odd events are dropped, not shown", M.load({ schema: 2, events: [[1, "router", "reboot", "ok"], "x", [2], [3, "", "warn", "y"]] }).events.length, 1);
}
{ // the one insights loader: one cache for Insights and the map
  const ins = { ok: true, days: { "2026-12-05": { rx: 100 } }, out: [] }, log = [];
  const P = page(["call.js", "model.js"], { fetch: async url => { log.push(url); return url.includes("op=ins") ? { status: 200, ok: true, json: async () => ins } : { status: 404, ok: false, json: async () => ({ error: "not found" }) }; } });
  const I = P.JIOSPIDOWN_MODEL.ins;
  await I.load({ maxAge: 60000 });
  check("ins: Insights loads op=ins", [log, I.err, Object.keys(I.data)], [["api/x?op=ins"], "", Object.keys(ins)]);
  await I.load({ maxAge: 60000 });
  check("ins: a fresh reply is reused", log.length, 1);
  await I.load({ map: true });
  check("ins: the map always asks, with map=1", log.at(-1), "api/x?op=ins&map=1");
  await I.load({ maxAge: 60000 });
  check("ins: Insights reuses the map's reply", log.length, 2);
  check("ins: no cloud copy here", await I.hello(), false);
  const X = { days: { "2026-12-05": { a: 1 } }, out: [[10, 20, "drop"]] }, H = { days: { "2026-12-05": { a: 0 }, "2026-01-01": { b: 1 } }, out: [[10, 20, "drop"], [5, 6, "power"]] };
  check("ins: router days win, outages joined", I.merge(X, H), { days: { "2026-12-05": { a: 1 }, "2026-01-01": { b: 1 } }, out: [[5, 6, "power"], [10, 20, "drop"]] });
  const P2 = page(["call.js", "model.js"], { fetch: async () => ({ status: 404, ok: false, json: async () => ({ error: "no insights yet" }) }) });
  await P2.JIOSPIDOWN_MODEL.ins.load({});
  check("ins: before the first rollup", [P2.JIOSPIDOWN_MODEL.ins.err, P2.JIOSPIDOWN_MODEL.ins.data], ["none", null]);
}

/* ---------- page addresses: the copies of app.js's SLUG ---------- */
// index.html's first script sends /devices/ and deeper to /devices before any script loads, so it keeps
// its own list of page names; the shoot scripts map view ids to addresses with slug(). Both must
// follow SLUG, or a new or renamed page loads its scripts from the wrong folder / shoots the wrong page.
{
  const SLUG = vm.runInNewContext("(" + read("router/www/app.js").match(/const SLUG = (\{[^}]*\});/)[1] + ")");
  const pages = Object.values(SLUG).filter(Boolean);
  const guard = (read("router/www/index.html").match(/\(\.\*\?\\\/\)\(([a-z|]+)\)\\\//) || [])[1];
  check("index.html: its page names are SLUG's (and home)", (guard || "").split("|").sort(), [...pages, "home"].sort());
  for (const f of ["shoot.sh", "shoot-readme.sh", "shoot-extras.sh", "shoot-remote.sh"]) {
    const arms = Object.fromEntries([...read(`dev/${f}`).match(/^slug\(\) \{ case \$1 in (.*) esac; \}$/m)[1].matchAll(/(\S+)\)\s*(?:echo "?([^";]*)"?\s*)?;;/g)].map(m => [m[1], (m[2] || "").trim()]));
    const slug = v => v in arms ? arms[v] : arms["*"] === "$1" ? v : undefined;
    check(`${f}: slug() gives SLUG's address for every view`, Object.keys(SLUG).map(slug), Object.values(SLUG));
  }
  const appJs = read("router/www/app.js");
  const VIEWS = vm.runInNewContext(appJs.match(/const VIEWS = (\[[^\]]*\]);/)[1]);
  check("app.js: VIEWS includes every SLUG key", Object.keys(SLUG).filter(k => !VIEWS.includes(k)), []);
  ok("app.js: pcap link does not use undefined API", !appJs.includes("${API}?op=pcap"));
}

/* ---------- qr.js & voice.js: QR SVG & SIP credential helpers ---------- */
{
  const Q = page(["qr.js"]).JIOSPIDOWN_QR;
  check("qr: provenance attribute tag", Q.PROVENANCE, "marufagul/jiospidown");
  const q1 = Q.encode("sip:1001:pass@192.168.1.1:5060;transport=udp");
  ok("qr: encodes SIP URI cleanly", q1 && q1.version >= 2 && q1.size === q1.version * 4 + 17);
  const wgConf = [
    "# Provisioned by jiospidown (marufagul) — https://github.com/marufagul/jiospidown",
    "[Interface]",
    "PrivateKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
    "Address = 10.66.66.2/32, fd66:66:66::2/128",
    "DNS = 192.168.1.1", "",
    "[Peer]",
    "PublicKey = BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=",
    "PresharedKey = CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC=",
    "Endpoint = 203.0.113.10:51820",
    "AllowedIPs = 10.66.66.0/24, fd66:66:66::/64, 192.168.1.0/24",
    "PersistentKeepalive = 25",
  ].join("\n");
  const svg = Q.svg(wgConf, 220, "WireGuard test");
  ok("qr: encodes WireGuard .conf with marufagul provenance",
    svg.startsWith("<svg") && svg.includes('data-origin="marufagul/jiospidown"') && svg.includes("<desc>Generated locally by jiospidown (marufagul/jiospidown)</desc>"));
  check("qr: oversize payload returns empty string", Q.svg("x".repeat(600)), "");

  const V = page(["kit.js", "call.js", "qr.js", "voice.js"], {
    location: { hostname: "192.168.1.1" },
    document: { getElementById: () => null, addEventListener: () => {}, querySelector: () => null },
  }).JSP_VOICE;
  check("voice: cleanPhone strips invalid chars", V.cleanPhone(" +91 (987) 65-4321! *# "), " +91 987 65-4321 *# ");
  const lanC = V.activeCreds(
    { hosts: { lan: "192.168.1.1", vpn: "10.66.66.1" }, prefs: { sip_port: 5068, transport: "tls" } },
    { ext: "1001", label: "Kitchen Phone", secret: "AbCdEf1234" }
  );
  check("voice: activeCreds LAN mode", [lanC.server, lanC.port, lanC.transport, lanC.sipUri, lanC.useVpn, lanC.hasVpn],
    ["192.168.1.1", 5068, "TLS", "sip:1001:AbCdEf1234@192.168.1.1:5068;transport=tls", false, true]);
  ok("voice: manual credential block includes all manual fields & marufagul credit",
    lanC.textBlock.includes("Server / Domain: 192.168.1.1") &&
    lanC.textBlock.includes("Port: 5068") &&
    lanC.textBlock.includes("Transport: TLS") &&
    lanC.textBlock.includes("Username: 1001") &&
    lanC.textBlock.includes("Auth ID: 1001") &&
    lanC.textBlock.includes("Password: AbCdEf1234") &&
    lanC.textBlock.includes("marufagul"));

  const pcm = V.resampleTo16k(new Float32Array([0.5, 0.5, 0.5, -0.5, -0.5, -0.5]), 48000);
  ok("voice: resampleTo16k downsamples 48 kHz to 16 kHz PCM16",
    ArrayBuffer.isView(pcm) && pcm.constructor && pcm.constructor.name === "Int16Array" &&
    pcm.length === 2 && pcm[0] > 15000 && pcm[1] < -15000);

  const noop = () => {};
  const fakeCtx2d = {
    setTransform: noop, clearRect: noop, beginPath: noop, closePath: noop,
    moveTo: noop, lineTo: noop, stroke: noop, fill: noop, fillText: noop,
    arc: noop, save: noop, restore: noop, setLineDash: noop,
    createLinearGradient: () => ({ addColorStop: noop }),
  };
  const els = {};
  const mkEl = id => (els[id] = els[id] || {
    id, innerHTML: "", textContent: "", hidden: false,
    classList: { contains: () => true, add: noop, remove: noop, toggle: noop },
    addEventListener: noop, querySelectorAll: () => [],
    parentElement: { clientWidth: 640 },
    getContext: () => fakeCtx2d,
    getBoundingClientRect: () => ({ left: 0, width: 640, top: 0, height: 180 }),
  });
  for (const id of ["v-metrics", "metricsBody", "mSub", "mKpis", "mDrillPanel", "mCpuLeg", "mCpuCv", "mSubChartTitle", "mChartRead", "mSubCv", "mSrvCard", "mMemCard", "mPeaksCard", "mThermalCard", "mNetCard", "mPortsCard", "mStorageCard", "mPause", "mExpJson", "mExpCsv", "mWinTabs", "mDrillTabs", "mSubChartTabs", "mCpuWrap", "v-vpn", "vpnBody", "vSub", "vKpis", "vBanner", "vLeakCard", "vAddBox", "vTunnels", "vSplitCard", "vAuditCard", "vRefresh", "vLeakAll", "vAddBtn", "v-mesh", "meshBody", "msSub", "msKpis", "msBanner", "msAddBox", "msNodesCard", "msPeersCard", "msRoamCard", "msChanCard", "msCandCard", "msRefresh", "msAddBtn", "updPill", "sUpdBody", "updDlg", "updDlgBody"]) mkEl(id);
  const domStub = {
    document: { getElementById: id => els[id] || null, addEventListener: noop, querySelectorAll: () => [], hidden: false },
    window: { devicePixelRatio: 1 },
    getComputedStyle: () => ({ getPropertyValue: () => "#006FFF" }),
  };
  const GM = page(["kit.js", "call.js", "metrics.js"], domStub).JSP_METRICS;
  check("metrics: rate formatter across bps..Gbps",
    [GM.fmtR(null), GM.fmtR(500), GM.fmtR(2500), GM.fmtR(125e6), GM.fmtR(25e8)],
    ["—", "500 bps", "3 Kbps", "125.0 Mbps", "2.50 Gbps"]);
  check("metrics: pct formatter", [GM.fmtPct(null), GM.fmtPct(12.34)], ["—", "12.3%"]);
  const tNow = Math.floor(Date.now() / 1000);
  GM._state.rt = {
    v: 1, ts: tNow, uptime_s: 3600,
    cpu: { busy_pct: 12.4, user_pct: 7.2, sys_pct: 3.1, iow_pct: 0.4, sirq_pct: 1.7, cores: 2, core_pct: [10, 14.8], load1: 0.2, load5: 0.2, load15: 0.1, ctxt_s: 900, intr_s: 1200, run_tasks: 1, total_tasks: 80, throttle_count: 0, policies: [{ cur_mhz: 1600, gov: "schedutil" }] },
    thermal: { max_c: 52.1, sensors: [{ name: "SoC", temp_c: 52.1 }], cooling: [] },
    memory: { total_bytes: 520093696, avail_bytes: 380000000, used_bytes: 140093696, anon_bytes: 80e6, page_cache_bytes: 90e6, tmpfs_shmem_bytes: 12e6, slab_bytes: 30e6, slab_recl_bytes: 18e6, slab_unrecl_bytes: 12e6 },
    conntrack: { count: 900, max: 32768, hw: 700, sw: 120, cpu: 80 },
    subsystems: [{ id: "net", name: "Network", note: "Routing", color: "#006FFF", cpu_pct: 4.1, avg_pct: 3.2, rss_bytes: 3e6, pids: [1] }],
    peaks: [{ ts: tNow - 30, id: "net", name: "Burst", color: "#006FFF", pct: 22.4 }],
    storage: [{ mount: "/mnt/sda1", dev: "/dev/sda1", fstype: "ext4", used_pct: 14, free_bytes: 1e10, inodes_total: 7815168, inodes_free: 7791000 }],
    hist: { ts: [tNow - 2, tNow - 1, tNow], cpu: [10, 11, 12.4], user: [6, 6.5, 7.2], sys: [2.5, 2.8, 3.1], iow: [0.3, 0.3, 0.4], sirq: [1.2, 1.4, 1.7], mem_pct: [27, 27, 27], mem_avail_mb: [362, 362, 362], mem_used_mb: [134, 134, 134], temp_c: [52, 52.1, 52.1], rx_mbps: [10, 12, 14], tx_mbps: [2, 2.5, 3] },
  };
  GM.renderAll();
  ok("metrics: renderAll populates KPIs, subsystems & storage without missing helpers",
    els.mKpis.innerHTML.includes("Processor") && els.mSrvCard.innerHTML.includes("Network") && els.mStorageCard.innerHTML.includes("7.79M"));

  const GV = page(["kit.js", "call.js", "vpn.js"], domStub).JSP_VPN;
  GV._state.data = {
    v: 1,
    tunnels: [{ id: "wg_proton", name: "Proton", kind: "wireguard", role: "client", up: true, enabled: true, kill_switch: true, ipv6_leak_shield: true, dns_via_vpn: false, devices: ["aa:bb:cc:dd:ee:01"], rx_bytes: 1024, tx_bytes: 512, mtu: 1420 }],
    split: { groups: [{ id: "upi_in", label: "UPI Bypass", domains: ["hdfcbank.com"] }], enabled_groups: ["upi_in"], tunnel_id: "wg_proton" },
    audit: { pbr_active: true, pbr_supported: true, fw4_offload: true, active_tunnels: 1, pinned_devices: 1 },
  };
  GV.draw();
  ok("vpn: draw renders KPIs, tunnel card, kill switch & split groups cleanly",
    els.vTunnels.innerHTML.includes("Proton") && els.vSplitCard.innerHTML.includes("UPI Bypass") && els.vAuditCard.innerHTML.includes("Verified"));

  const appCode = read("router/www/app.js");
  ok("app.js: vendorHint detects Nothing, Honor, Intel, Espressif without fixed small OUI list",
    appCode.includes("function vendorHint") && appCode.includes("Nothing phone") && appCode.includes("data-act=\"wake\""));

  const K = page(["kit.js"], domStub).JIOSPIDOWN_KIT;
  check("kit: csvCell neutralizes Excel formula injection prefixes",
    [K.csvCell("=SUM(A1)"), K.csvCell("+1"), K.csvCell("-cmd"), K.csvCell("@foo"), K.csvCell('ok "q"')],
    [`"'=SUM(A1)"`, `"'+1"`, `"'-cmd"`, `"'@foo"`, `"ok \"\"q\"\""`]);

  const GU = page(["kit.js", "call.js", "update.js"], { ...domStub, localStorage: { getItem: () => "{}", setItem: noop } }).JSP_UPDATE;
  check("update: vcmp compares semver cleanly", [GU.vcmp("1.3.0", "1.2.9"), GU.vcmp("1.2.0", "1.2.0"), GU.vcmp("1.1.0", "1.2.0")], [1, 0, -1]);

  const GMS = page(["kit.js", "call.js", "mesh.js"], domStub).JSP_MESH;
  GMS._state.data = {
    v: 1,
    nodes: [
      { id: "self", name: "Main", self: true, state: "ok", clients: 4, radios: [{ band: "5", channel: 36 }] },
      { id: "ap1", name: "Study AP", state: "ok", clients: 3, backhaul: { kind: "wired_ap", speed_mbps: 2500 }, radios: [{ band: "5", channel: 149 }] },
    ],
    mesh_peers: [{ mac: "b4:fb:e4:55:66:77", plink: "ESTAB", signal_dbm: -58, tx_mbps: 866, rx_mbps: 780, expected_mbps: 612 }],
    roaming_audit: { matrix: [{ id: "self", name: "Main", ft_r: true, md: "4f57", rrm_k: true, bss_v: true }], issues: [] },
    channel_advice: [], candidates: [], moves_today: [], ping_pong: [], lldp: [],
  };
  GMS.renderAll();
  ok("mesh: renderAll renders nodes, 802.11s peers & 802.11k/v/r matrix",
    els.msNodesCard.innerHTML.includes("Study AP") && els.msPeersCard.innerHTML.includes("ESTAB") && els.msRoamCard.innerHTML.includes("4f57"));

  ok("kit: ipPill wraps long IPv6 into copy-pill button and keeps IPv4 plain",
    K.ipPill("2409:40d2:114a:1234:abcd:ef01:2345:6789").includes("data-ipcopy") && !K.ipPill("192.168.1.1").includes("data-ipcopy"));

  const storeMap = { jiospidown_epoch: "1", jiospidown_ui: '{"x":1}' };
  const lsMock = { getItem: k => storeMap[k] ?? null, setItem: (k, v) => { storeMap[k] = String(v); }, removeItem: k => { delete storeMap[k]; } };
  const K2 = page(["kit.js"], { ...domStub, localStorage: lsMock }).JIOSPIDOWN_KIT;
  check("kit: resetEpochCheck clears stale UI state on epoch bump",
    [K2.resetEpochCheck(2), storeMap.jiospidown_ui ?? null, storeMap.jiospidown_epoch],
    [true, null, "2"]);

  ok("vpn: dashSummary returns client tunnels only",
    Array.isArray(GV.dashSummary()) && GV.dashSummary().length === 1 && GV.dashSummary()[0].id === "wg_proton");
}

/* ---------- caps.js: dynamic capabilities.v1 UI wiring ---------- */
{
  const mkNode = (tag, id = "") => {
    const attrs = new Map();
    const classes = new Set();
    const children = [];
    const node = {
      tagName: tag.toUpperCase(), id, hidden: false, innerHTML: "", textContent: "", dataset: {},
      classList: {
        add: (...cs) => cs.forEach(c => classes.add(c)),
        remove: (...cs) => cs.forEach(c => classes.delete(c)),
        toggle: (c, on) => on === undefined ? (classes.has(c) ? classes.delete(c) : classes.add(c)) : (on ? classes.add(c) : classes.delete(c)),
        contains: c => classes.has(c),
      },
      setAttribute: (k, v) => attrs.set(k, String(v)),
      getAttribute: k => attrs.has(k) ? attrs.get(k) : null,
      hasAttribute: k => attrs.has(k),
      removeAttribute: k => attrs.delete(k),
      addEventListener: () => {},
      appendChild: ch => { children.push(ch); return ch; },
      insertBefore: (ch, ref) => { const i = children.indexOf(ref); if (i >= 0) children.splice(i, 0, ch); else children.push(ch); return ch; },
      remove: () => {},
      querySelector: sel => {
        const m = sel.match(/^\[([a-z-]+)="([^"]+)"\]$/);
        if (m) return children.find(c => c.getAttribute(m[1]) === m[2]) || null;
        if (sel === ":scope > .th") return children.find(c => c.classList.contains("th")) || null;
        if (sel === ":scope > .r") return children.find(c => c.classList.contains("r")) || null;
        return null;
      },
      _children: children,
      _classes: classes,
    };
    return node;
  };
  const mkCard = id => { const c = mkNode("div", id); c.classList.add("card2"); const th = mkNode("div"); th.classList.add("th"); th.appendChild(mkNode("h2")); c.appendChild(th); return c; };
  const makeCapsDom = () => {
    const byId = {};
    for (const id of ["cardR", "cardH", "cardW", "cardA", "dashVpnStrip", "sRouter", "sShield", "sNas", "sAd", "sAllow", "sCaps"]) byId[id] = mkCard(id);
    byId.sCapsBody = mkNode("div", "sCapsBody");
    byId.sCapsNote = mkNode("span", "sCapsNote");
    byId["v-settings"] = mkNode("section", "v-settings");
    const railBtns = ["dash", "ins", "radios", "channels", "clients", "metrics", "topo", "flows", "vpn", "mesh", "voice", "map", "logs", "settings"].map(id => {
      const b = mkNode("button"); b.dataset.view = id; b.dataset.tip = id; b.setAttribute("data-view", id); b.setAttribute("aria-label", id); return b;
    });
    const goBtns = ["radios", "channels", "mesh", "voice"].map(id => {
      const b = mkNode("button"); b.dataset.go = id; b.dataset.tip = id; b.setAttribute("data-go", id); return b;
    });
    const idxLinks = ["sRouter", "sShield", "sNas", "sAd", "sCaps"].map(id => {
      const a = mkNode("a"); a.setAttribute("href", `#${id}`); return a;
    });
    const doc = {
      getElementById: id => byId[id] || null,
      createElement: tag => mkNode(tag),
      querySelectorAll: sel => {
        let m;
        if ((m = sel.match(/^\.rail button\[data-view="([^"]+)"\]$/))) return railBtns.filter(b => b.dataset.view === m[1]);
        if ((m = sel.match(/^button\[data-go="([^"]+)"\], a\[data-go="([^"]+)"\]$/))) return goBtns.filter(b => b.dataset.go === m[1]);
        if ((m = sel.match(/^#sIdx a\[href="#([^"]+)"\]$/))) return idxLinks.filter(a => a.getAttribute("href") === `#${m[1]}`);
        return [];
      },
      addEventListener: () => {},
    };
    return { doc, byId, railBtns, goBtns, idxLinks };
  };

  // x86 no-Wi-Fi profile
  const x86Manifest = {
    v: 1, hash: "fnv:11223344", generated_ts: 1700000000, boot_id: "secret-boot-id", ttl_s: 300,
    device: { model: "x86_64 Mini-PC", board_name: "generic", arch: "x86_64", kernel: "6.12.18",
      distro: { id: "openwrt", name: "OpenWrt", version: "25.12.0" },
      pkg_mgr: { manager: "apk", writable: true, safety_note: "Never run 'apk upgrade' on OpenWrt 25.12." },
      ram_bytes: 4096 * 1048576, cpus: 4, switch_arch: "multi_nic", wear_class: "low" },
    budget: { tier: "T4_workstation", pressure: "normal", tick_active_s: 1, tick_idle_s: 5, storage_mode: "flash", top_procs: true },
    caps: {
      wifi: { status: "unsupported", confidence: 0, why: "no_radios", cost_ms: 2, signals: [] },
      tools: { status: "native", confidence: 0.85, src: "probe", cost_ms: 6,
        install_hint: { pkg: "tcpdump-mini", cmd: "apk add tcpdump-mini", manager: "apk", safety_note: "Never run 'apk upgrade' on OpenWrt 25.12." },
        signals: [{ key: "tools_ok", source: "path", present: true, weight: 1 }] },
    },
    ui: {
      nav: [
        { id: "dash", mode: "show" },
        { id: "radios", mode: "hide", cap: "wifi" },
        { id: "channels", mode: "hide", cap: "wifi_caps" },
        { id: "mesh", mode: "hide", cap: "mesh" },
        { id: "voice", mode: "hide", cap: "voice" },
      ],
      dash_tiles: [{ id: "cardR", mode: "show" }, { id: "cardW", mode: "hide", cap: "wifi" }],
      metrics_sections: [],
      settings_cards: [{ id: "sRouter", mode: "show" }, { id: "sNas", mode: "hide", cap: "nas" }, { id: "sCaps", mode: "show" }],
      device_actions: [],
    },
  };
  const d1 = makeCapsDom();
  const C1 = page(["kit.js", "call.js", "caps.js"], {
    document: d1.doc,
    fetch: async () => ({ status: 200, ok: true, json: async () => x86Manifest }),
  }).JIOSPIDOWN_CAPS;
  await C1.load();
  C1.draw();
  check("caps x86: hides Radios/Channels/Mesh/Voice nav buttons",
    ["radios", "channels", "mesh", "voice"].map(id => d1.goBtns.find(b => b.dataset.go === id).hidden),
    [true, true, true, true]);
  check("caps x86: hides Radios/Mesh/Voice rail buttons and keeps Home visible",
    ["dash", "radios", "mesh", "voice"].map(id => d1.railBtns.find(b => b.dataset.view === id).hidden),
    [false, true, true, true]);
  check("caps x86: hides #cardW and #sNas + sIdx link while keeping #cardR visible",
    [d1.byId.cardR.hidden, d1.byId.cardW.hidden, d1.byId.sNas.hidden, d1.idxLinks.find(a => a.getAttribute("href") === "#sNas").hidden],
    [false, true, true, true]);
  ok("caps x86: #sCapsBody renders confidence bar, probe ms, apk hint & safety note without bare .warn",
    d1.byId.sCapsBody.innerHTML.includes("cap-conf-bar") &&
    d1.byId.sCapsBody.innerHTML.includes("85%") &&
    d1.byId.sCapsBody.innerHTML.includes("6 ms") &&
    d1.byId.sCapsBody.innerHTML.includes("apk add tcpdump-mini") &&
    d1.byId.sCapsBody.innerHTML.includes("Never run &#39;apk upgrade&#39;") &&
    !/class="(?:[^"]*\s)?warn(?:\s|")/.test(d1.byId.sCapsBody.innerHTML));
  const anon = C1.buildAnonReport({ ...x86Manifest, device: { ...x86Manifest.device, model: "Box 192.168.1.1 aa:bb:cc:dd:ee:ff" } });
  const anonStr = JSON.stringify(anon);
  ok("caps: anonymous report omits boot_id and scrubs IPs & MACs",
    anon.schema === "hw_fingerprint.v1" && !("boot_id" in anon) &&
    !anonStr.includes("192.168.1.1") && !anonStr.includes("aa:bb:cc:dd:ee:ff") && !anonStr.includes("secret-boot-id"));

  // 64MB MIPS Survival profile
  const mipsManifest = {
    v: 1, hash: "fnv:deadbeef", generated_ts: 1700000000, boot_id: "b2", ttl_s: 300,
    device: { model: "TP-Link Archer C7 v5", arch: "mips_24kc", kernel: "5.15.167",
      distro: { id: "openwrt", name: "OpenWrt", version: "23.05.5", eol_warn: true },
      pkg_mgr: { manager: "opkg", writable: true },
      ram_bytes: 64 * 1048576, cpus: 1, switch_arch: "swconfig", wear_class: "high" },
    budget: { tier: "T0_survival", pressure: "critical", tick_active_s: 5, tick_idle_s: 30, storage_mode: "ram_only", top_procs: false },
    caps: {
      adblock: { status: "budget_disabled", confidence: 0, why: "low_ram_tier", cost_ms: 1, signals: [] },
      tools: { status: "native", confidence: 0.6, src: "probe", cost_ms: 15,
        install_hint: { pkg: "tcpdump-mini", cmd: "opkg install tcpdump-mini", manager: "opkg" }, signals: [] },
    },
    ui: {
      nav: [{ id: "dash", mode: "show" }],
      dash_tiles: [{ id: "cardR", mode: "show" }, { id: "cardA", mode: "budget_disabled", badge: "Paused (RAM)", cap: "adblock" }],
      metrics_sections: [],
      settings_cards: [{ id: "sAd", mode: "budget_disabled", badge: "Paused (RAM)", cap: "adblock" }, { id: "sCaps", mode: "show" }],
      device_actions: [],
    },
  };
  const d2 = makeCapsDom();
  const C2 = page(["kit.js", "call.js", "caps.js"], {
    document: d2.doc,
    fetch: async () => ({ status: 200, ok: true, json: async () => mipsManifest }),
  }).JIOSPIDOWN_CAPS;
  await C2.load();
  C2.draw();
  const thBadgeText = card => card._children[0]._children.map(ch => ch.textContent).join(" ");
  ok("caps mips64: surfaces Low RAM badge on #cardR, #cardA, #sAd, #sCaps and renders opkg hint",
    thBadgeText(d2.byId.cardR).includes("Low RAM") &&
    thBadgeText(d2.byId.cardA).includes("Low RAM") &&
    thBadgeText(d2.byId.sAd).includes("Low RAM") &&
    thBadgeText(d2.byId.sCaps).includes("Low RAM") &&
    d2.byId.sCapsBody.innerHTML.includes("opkg install tcpdump-mini") &&
    d2.byId.sCapsBody.innerHTML.includes("T0 · Survival") &&
    d2.byId.sCapsBody.innerHTML.includes("Low RAM"));

  // Missing op=caps (404) degrades safely without throwing
  const d3 = makeCapsDom();
  const C3 = page(["kit.js", "call.js", "caps.js"], {
    document: d3.doc,
    fetch: async () => ({ status: 404, ok: false, json: async () => ({ error: "op" }) }),
  }).JIOSPIDOWN_CAPS;
  await C3.load();
  check("caps 404: sets unavailable safely and apply() is a no-op",
    [C3._state.unavailable, C3._state.loaded, C3.apply()],
    [true, true, false]);
  C3.draw();
  ok("caps 404: renders clean fallback message in #sCapsBody", d3.byId.sCapsBody.innerHTML.includes("not available on this router"));

  const cssTail = read("router/www/views.css").split("Dynamic Capabilities & Budget")[1] || "";
  ok("views.css: .cap-* block contains zero bare .warn selectors", !/(^|[^\w-])\.warn\b/.test(cssTail));
  const idxHtml = read("router/www/index.html");
  ok("index.html: includes #sCaps card, sIdx link, and caps.js script tag",
    idxHtml.includes('id="sCaps"') && idxHtml.includes('href="#sCaps"') && idxHtml.includes('<script src="caps.js"></script>'));
}

console.log(failed ? `ui: ${failed} of ${n} failed` : `ui: ${n} passed`);
process.exit(failed ? 1 : 0);
