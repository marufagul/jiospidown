/* jiospidown call module: every request the pages make to the router. A plain script, loaded before the
   page's own scripts; no build step. window.JIOSPIDOWN_CALL:
     call(endpoint, op[, body[, query]]) -> Promise<reply>; rejects with a Failure
     follow({ endpoint, id }[, onStep[, { live }]]) -> Promise<final job>, onStep(job) on every poll
     login(body)                            sign in to the dashboard (op=login sets an HttpOnly cookie)
     onAuth(fn)                             what to show on 401 (the page's sign-in); called once per 401
     say(failure[, sentences]) -> string    the one table of what a failure means, in a sentence
   endpoint: 'x' (api/x?op=<op>, the dashboard), 'remote' (api/remote/<op>), 'setup' (api/setup/<op>),
   'lt' (/lt/<op>, the hosted history Worker). body: POST it as JSON (every POST carries
   X-Jiospidown: 1, which a form on another site cannot send). query: extra URL parameters.
   A Failure is an Error with kind 'auth' (signed out; the sign-in is already showing), 'network' (no
   answer), 'refused' (the router answered with an error: code, status, detail, body) or 'timeout'.

   The server's three ways of saying "still running" stay behind this module:
   - api/x: a package install hands a change to jiospidown's collector; when it has no answer within a
     few seconds it replies 202 { queued }. call() asks op=result&id= until there is one.
   - api/remote: long work replies { job }; follow() asks job?id= until the job is done.
   - api/setup: apply replies { job }; follow() asks apply?job= until it is done.
   follow() keeps going through a dropped connection (jiospidown restarts at the end of setup) and
   stops with a Failure on 401, on a refusal (the job is gone), or after too many failed tries. A job
   the router does not know yet (404 before it was ever seen) is still starting, for GONE_GRACE. */
(() => {
const G = typeof window !== 'undefined' ? window : globalThis;
const qs = q => new URLSearchParams(Object.entries(q || {}).filter(([, v]) => v != null)).toString();
const EP = {
  x: (op, q) => `api/x?${qs({ op, ...q })}`,
  remote: (op, q) => `api/remote/${op}${q ? '?' + qs(q) : ''}`,
  setup: (op, q) => `api/setup/${op}${q ? '?' + qs(q) : ''}`,
  lt: (op, q) => `/lt/${op}${q ? '?' + qs(q) : ''}`
};
// how a job is followed: its URL and how often to ask (ms)
const JOB = {
  remote: { url: id => EP.remote('job', { id }), every: () => C.REMOTE_EVERY },
  setup: { url: id => EP.setup('apply', { job: id }), every: () => C.SETUP_EVERY }
};
// timings (ms) and limits; tests shorten them
// GONE_GRACE: a job not found yet (404) is still starting for this long (ms) after follow() began,
// until it has been seen once (the collector may be busy with other requests before it starts it)
const C = { QUEUED_EVERY: 1500, QUEUED_TRIES: 40, REMOTE_EVERY: 1500, SETUP_EVERY: 500, RETRY_EVERY: 1500, RETRIES: 120, GONE_GRACE: 60000 };

class Failure extends Error {
  constructor(kind, code, status, body) {
    super(code || kind); this.kind = kind; this.code = code || kind; this.status = status || 0; this.body = body || {};
    this.detail = typeof this.body.detail === 'string' ? this.body.detail : '';
  }
}
let authFn = null;
const wait = ms => new Promise(r => setTimeout(r, ms));

// one request: the reply's JSON, or a Failure. signIn: false for the sign-in itself.
async function once(url, body, opt = {}) {
  const init = { cache: 'no-store', credentials: 'same-origin', ...(opt.init || {}) };
  if (body) Object.assign(init, { method: 'POST', headers: { ...(init.headers || {}), 'Content-Type': 'application/json', 'X-Jiospidown': '1' }, body: JSON.stringify(body) });
  let r;
  try { r = await G.fetch(url, init); } catch (e) { throw new Failure('network'); }
  const j = await r.json().catch(() => ({}));
  if (r.status === 401 && opt.signIn !== false) { if (authFn) authFn(); throw new Failure('auth', 'auth', 401, j); }
  if (!r.ok) throw new Failure(r.status === 401 ? 'auth' : 'refused', (j && typeof j.error === 'string' && j.error) || String(r.status), r.status, j);
  return { status: r.status, j: j && typeof j === 'object' ? j : {} };
}

async function call(endpoint, op, body, query) {
  const url = EP[endpoint]; if (!url) throw new Failure('refused', 'endpoint');
  const opt = endpoint === 'lt' ? { signIn: false, init: { headers: { accept: 'application/json' }, redirect: 'error' } } : {};
  let r = await once(url(op, query), body, opt);
  for (let n = 0; endpoint === 'x' && r.status === 202 && typeof r.j.queued === 'string'; n++) {
    if (n >= C.QUEUED_TRIES) throw new Failure('timeout', 'queued');
    await wait(C.QUEUED_EVERY);
    r = await once(EP.x('result', { id: r.j.queued }));
  }
  return r.j;
}

async function follow(job, onStep, o = {}) {
  const how = JOB[job && job.endpoint]; if (!how || !job.id) throw new Failure('refused', 'job');
  const t0 = Date.now(); let seen = false;
  for (let fails = 0; ;) {
    if (o.live && !o.live()) { await wait(how.every()); continue; }   // the page is not showing: ask again once it is
    let j;
    try { j = (await once(how.url(job.id))).j; fails = 0; }
    catch (f) {
      if (f.kind === 'refused' && f.status === 404 && !seen && Date.now() - t0 < C.GONE_GRACE) { await wait(how.every()); continue; }
      if (f.kind !== 'network') throw f;
      if (++fails > C.RETRIES) throw new Failure('timeout', 'job');
      await wait(C.RETRY_EVERY); continue;
    }
    seen = true;
    if (onStep) onStep(j);
    if (j.done) return j;
    await wait(how.every());
  }
}

const login = body => once(EP.x('login'), body, { signIn: false }).then(r => r.j);

/* what a failure means. Codes are the router's error strings; a refusal with prose in `detail`
   (Cloud sync explains its own refusals) says that. Pages may pass sentences of their own for codes
   that mean something special where they are. */
const SAY = {
  network: "The router isn't answering. Check that this device is on its network and try again.",
  timeout: "jiospidown didn't get to it. Check that jiospidown is running on the router (jiospidown status).",
  op: 'This router runs an older jiospidown that cannot do this. Update jiospidown first.',
  'collector not running': 'jiospidown is stopped on the router. Start it with jiospidown start.',
  'collector not reachable': 'jiospidown is stopped on the router. Start it with jiospidown start.',
  'too large': 'That is too long for the router to accept.',
  // Settings → Cloud sync
  secret_again: 'The address changed. Enter the token or shared secret again; the saved one is only sent to the old address.',
  // Settings → Remote access
  outside: 'This was set up on the router outside jiospidown, so jiospidown leaves it as it is.',
  not_set_up: 'Set this up first.',
  busy: 'Something is already running for this. Wait for it to finish.',
  vendor_firmware: "This router's firmware can't add packages.",
  token: 'Paste the tunnel token from the Cloudflare dashboard. It starts with "eyJ".',
  hostname: 'Enter the public hostname you added to this tunnel, such as router.example.com.',
  authkey: 'Paste a Tailscale auth key. It starts with "tskey-".',
  job: 'That has already finished, or jiospidown restarted. Start again.',
  spool: "The router didn't take the request. Try again.",
  // the hosted history (Insights and the map, older than 35 days)
  cloud_signin: 'Sign in again to see older days.',
  cloud_down: 'The cloud copy is not answering.'
};
function say(f, own) {
  if (!f) return '';
  if (!(f instanceof Failure)) return `That didn't work (${f.message || f}). Try again.`;
  if (f.kind === 'auth') return '';
  const k = f.kind === 'refused' ? f.code : f.kind;
  return (own && own[k]) || SAY[k] || f.detail || `That didn't work (${f.code}). Try again.`;
}

G.JIOSPIDOWN_CALL = { call, follow, login, say, Failure, onAuth: fn => { authFn = fn; }, config: C };
})();
