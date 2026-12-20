#!/bin/sh
# Re-shoot the README screenshots (docs/screens/*.png) from a running dev/mock.py: dark theme,
# redact mode on, the default (New) design, 1440 wide, each page at its content height (Live and
# Logs scroll inside the page, so they keep fixed heights). Needs agent-browser.
#   python3 dev/mock.py 8765 &   dev/shoot-readme.sh [http://127.0.0.1:8765]
set -u
cd "$(dirname "$0")/.."
U=${1:-http://127.0.0.1:8765}; AB="agent-browser --session lkreadme$$"; O=docs/screens
# the page's address: Home is /, the others /<page> (router/www/app.js SLUG). about:blank first, so
# each page loads fresh.
slug() { case $1 in dash) ;; ins) echo insights ;; topo) echo topology ;; clients) echo devices ;; flows) echo live ;; *) echo "$1" ;; esac; }
$AB open "$U/" >/dev/null; $AB cookies set jiospidown_key devkey --url "$U/" >/dev/null
for p in dash:dashboard ins:insights map:map metrics:metrics vpn:vpn mesh:mesh wifi:coverage topo:topology radios:radios clients:devices flows:live voice:voice logs:logs settings:settings; do
  v=${p%%:*}; n=${p#*:}
  $AB set viewport 1440 900 >/dev/null
  $AB storage local set jiospidown_ui "{\"range\":\"d1\",\"theme\":\"dark\",\"redact\":true}" >/dev/null
  $AB open about:blank >/dev/null; $AB open "$U/$(slug "$v")" >/dev/null; $AB wait 2600 >/dev/null
  h=$($AB eval "(()=>{let b=0;document.querySelectorAll('.view.on :is(.card,.card2)').forEach(e=>{const r=e.getBoundingClientRect();if(r.height>0)b=Math.max(b,r.bottom)});return Math.ceil(b+16)})()" 2>/dev/null | tail -1 | tr -dc 0-9)
  [ "$v" = flows ] && h=1288
  [ "$v" = logs ] && h=1208
  if [ -z "$h" ] || [ "$h" -lt 900 ]; then h=900; fi
  $AB set viewport 1440 "$h" >/dev/null; $AB wait 1500 >/dev/null
  $AB screenshot "$O/$n.png" >/dev/null && echo "$O/$n.png ($h px)"
done
cp "$O/dashboard.png" "$O/hero.png"
$AB close >/dev/null 2>&1
