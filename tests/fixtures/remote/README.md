# Remote-access fakes (phase 10)

Stand-ins for `tailscale`, `tailscaled`, `cloudflared`, the package managers and the verification
fetch, so the guided set-up (`router/lib/jiospidown/remote/`) can be tested without a network,
an account or a real token. Two users:

- `tests/lib/sandbox.lua` (unit and API tests): a sys whose paths live under a temp root
  (`$FAKE_ROOT`); `sandbox-bin/` (uci, ip, uname, logread) comes first on its PATH.
- `dev/openwrt-test/smoke-remote.sh` (end to end, through the installed package): the fakes are
  copied to their real paths in a throwaway container (`FAKE_ROOT` empty); `apk`/`opkg`/`curl`
  hand everything that is not theirs to the real program (`<name>.real`).

Behaviour switches are files in `$FAKE_ROOT/var/fake/`:

| file | values | effect |
|---|---|---|
| `pm` | `feed` (default), `nocf` (no cloudflared in the feed), `offline` | `apk` / `opkg` |
| `ts.login` | `wait` (default), `approval` | what `tailscale up` does after the sign-in link |
| `ts.serve` | `ok` (default), `enable` (waits for HTTPS to be turned on), `fail` | `tailscale serve` |
| `cf.conns` | number (default 4) | `cloudflared_tunnel_ha_connections` |
| `verify` | `access` (default), `public`, `unreachable`, `530` | the anonymous request to the hostname |
| `uname` | e.g. `aarch64`, `mips` | `uname -m` (sandbox only) |

`pm/` holds real `apk query` and `opkg info` output (OpenWrt 25.12.6 and 24.10.4, aarch64,
captured 2026-12-07). Test tokens are built from `{"a":"fixture","t":"fixture","s":"fixture"}`;
nothing here is a real credential.
