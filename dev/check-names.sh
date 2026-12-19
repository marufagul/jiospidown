#!/bin/sh
# Repository guards for jiospidown:
#  1. Legacy names (airtel, aot5222, netdash, nd_, lookout) must not appear in source/config/scripts
#     outside LICENSE (upstream attribution), historical docs (CHANGELOG/plan), or binary pngs.
#  2. Only sys.lua touches the OS: no nixio/jsonc require, io.popen or os.execute elsewhere in
#     jiospidownd.lua, api.lua or lib/jiospidown/.
#  3. No real credentials, personal domains/IPs, or .env secrets committed to git.
set -u
cd "$(dirname "$0")/.."
rc=0
files() { git ls-files -co --exclude-standard "$@" | while read -r f; do [ -f "$f" ] && echo "$f"; done; }
report() { echo "check-names: $1"; printf '%s\n' "$2" | sed 's/^/  /'; rc=1; }

OLDNAME='airtel|aot5222|netdash|NETDASH|(^|[^A-Za-z0-9_])(nd_|ND_)|lookout|LOOKOUT'
hits=$(files 'router/*' 'packaging/*' 'install.sh' 'build.sh' |
  grep -vE '^router/(geo\.bin|oui\.gz|www/icons\.js)$' |
  while read -r f; do grep -nIE "$OLDNAME" "$f" 2>/dev/null | sed "s|^|$f:|"; done)
[ -z "$hits" ] || report "legacy Airtel/lookout/netdash strings in core code" "$hits"

OS='require *\(? *"(nixio|nixio\.fs|luci\.jsonc)"|io\.popen|os\.execute'
hits=$(files router/jiospidownd.lua router/api.lua 'router/lib/*.lua' | grep -vE '^router/lib/jiospidown/(sys|replay)\.lua$' |
  while read -r f; do grep -nE "$OS" "$f" | sed "s|^|$f:|"; done)
[ -z "$hits" ] || report "OS access outside sys.lua" "$hits"

FAKE_ENV='TURSO_URL=https://fixture.invalid
TURSO_TOKEN=fixture-not-a-token'
hits=$(files | grep -E '\.env$' | while read -r f; do
  if ! echo "$f" | grep -qE '^tests/.*/turso\.env$'; then echo "$f: .env file not ignored"
  elif [ "$(cat "$f")" != "$FAKE_ENV" ]; then echo "$f: not the fake fixture values"; fi; done)
[ -z "$hits" ] || report "secrets files git would pick up" "$hits"

SECRETS='rohitm\.dev'
hits=$(files | grep -vE '^(dev/check-names\.sh|docs/.*\.png|router/geo\.bin)$' | grep -v '^dev/mockups/' |
  while read -r f; do grep -nIE "$SECRETS" "$f" 2>/dev/null | sed "s|^|$f:|"; done)
[ -z "$hits" ] || report "private host/domain strings in public file" "$hits"

hits=$(files 'worker/*' | grep -vE '(package-lock\.json|README\.md)$' |
  while read -r f; do grep -nIE '[0-9a-fA-F]{32,}|"?account_id"?[[:space:]]*[:=]|zone_id' 2>/dev/null | sed "s|^|$f:|"; done)
[ -z "$hits" ] || report "owner-specific values in worker/*" "$hits"

[ $rc = 0 ] && echo "check-names: ok"
exit $rc
