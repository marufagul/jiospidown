# API contract

Recorded requests and replies for every call the pages make, by API: `api.json` (`/api/x`,
router/api.lua), `setup.json` (`/api/setup/<name>`, setup_api.lua) and `remote.json`
(`/api/remote/<name>`, remote/api.lua). Errors are recorded as carefully as successes: validation
refusals (`400 { error: "domain" }`), `202 { queued }` and `op=result`, sign-in (`401`), the
setup and remote replies.

Two adapters answer this contract, and two tests hold them to it:

- `tests/unit/contract_test.lua` replays every example against the real `api.lua`, run as uhttpd
  runs it (CGI environment), in the OpenWrt test images (`dev/test.sh contract`).
- `dev/contract_test.py` replays the same examples against `dev/mock.py` (with `mock_setup.py`,
  `mock_remote.py`, `mock_sync.py` and `mock_spool.py`) on the Mac (`dev/test.sh` runs it).

When the router's answer changes, change the example and both tests say which adapter is behind.
A new call gets an example here before the mock answers it. `python3 dev/contract_test.py
--format` keeps the files in their one-line-per-field layout; `JIOSPIDOWN_CONTRACT_DUMP=1` with the
Lua test prints the real replies.

## An example

```json
{ "name": "adblock_allow: refused, not a domain",
  "given": { "queue": true },
  "request": { "method": "POST", "query": "op=adblock_allow", "auth": "key", "body": { "domain": "$(reboot)" } },
  "reply": { "status": 400, "body": { "error": "domain" } } }
```

`given` (all optional; each test sets the router or the mock up to match):

| key | router (contract_test.lua) | mock (contract_test.py) |
| --- | --- | --- |
| `setup: "new"` | setup state new, a setup code | `--setup jio` |
| `queue: true` | unprivileged: writes go through the spool and answer 202 at once | `--queue` |
| `empty: true` | no state, insights, day or doctor files | `--empty` |
| `detected: true` | the collector's doctor report and setup inventory (`router/`) | always (the mock detects at once) |

The mock always runs as `--device generic`.

`request`: `method` (GET), `path` (`/api/x`), `query`, `headers` (a POST gets
`Content-Type: application/json` unless `headers` is given), `body` (JSON; `<key>` and `<code>` become
the adapter's dashboard key and setup code), `auth`: `"key"` (the dashboard cookie) or `"setup"` (a
setup session, claimed with the setup code first; needs `setup: "new"`).

`reply`: `status`, `body` (a pattern, below), `cookies` (every `Set-Cookie`, in order; `<value>`
stands for the cookie's value).

## Reply patterns

| pattern | matches |
| --- | --- |
| `"<string>"` `"<number>"` `"<bool>"` `"<object>"` `"<array>"` | a value of that type |
| `"<any>"` | any value that is there |
| `{ "<each>": p }` | an array, maybe empty, whose every element matches `p` |
| `[ a, b ]` | an array of exactly these |
| `{ "k": p }` | an object with exactly these keys; with `"...": true` other keys may follow |
| anything else | the same value |

`null` is never compared (luci.jsonc leaves it out), and an empty object equals an empty array
(Lua cannot tell them apart). `tests/contract/match.lua` and `match()` in `dev/contract_test.py`
are the two implementations.
