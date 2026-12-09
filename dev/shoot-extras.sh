#!/bin/sh
# Screenshot the pages dev/shoot.sh doesn't reach: sign-in, the empty first-run dashboard,
# Settings → Cloud sync, Settings → Remote access, and the setup wizard's steps.
# Needs agent-browser (npm i -g agent-browser). Starts and stops its own mock servers.
#   dev/shoot-extras.sh [outdir]
#   THEMES="dark light" WIDTHS="1440 390" choose the variants (default: both themes, both widths)
set -u
cd "$(dirname "$0")/.."
OUT=${1:-dev/shots-extras}
THEMES=${THEMES:-"light dark"}; WIDTHS=${WIDTHS:-"1440 390"}
CODE=7kq2m-9xd4w-fpr3t-zh8cn-v6jep2
PORT=8772
DX=
S="lkextra$$"
mkdir -p "$OUT"
ab() { agent-browser --session "$S" "$@"; }
MOCK=
mock() {
  [ -n "$MOCK" ] && kill "$MOCK" 2>/dev/null && wait "$MOCK" 2>/dev/null
  python3 dev/mock.py "$PORT" "$@" >/dev/null 2>&1 & MOCK=$!
  i=0; until curl -s -o /dev/null "http://127.0.0.1:$PORT/" || [ $i -gt 40 ]; do i=$((i + 1)); sleep 0.1; done
}
cleanup() { [ -n "$MOCK" ] && kill "$MOCK" 2>/dev/null; ab close >/dev/null 2>&1; }
trap cleanup EXIT INT TERM
U="http://127.0.0.1:$PORT/"
# the page's address: Home is /, the others /<page> (router/www/app.js SLUG). about:blank first, so
# each page loads fresh.
slug() { case $1 in dash) ;; ins) echo insights ;; topo) echo topology ;; clients) echo devices ;; flows) echo live ;; *) echo "$1" ;; esac; }
page() { ab open about:blank >/dev/null; ab open "$U$(slug "$1")" >/dev/null; }
size() { case $1 in 1440) ab set viewport 1440 1000 >/dev/null ;; 390) ab set viewport 390 844 >/dev/null ;; esac; }
ui() { ab storage local set jiospidown_ui "{\"range\":\"d1\",\"theme\":\"$1\"$DX}" >/dev/null; }   # $1: the theme; page() opens the page
shot() { ab wait 300 >/dev/null; f="$OUT/$1.png"; ab screenshot "$f" >/dev/null && echo "$f"; }
signin() { ab open "$U" >/dev/null; ab cookies set jiospidown_key devkey --url "$U" >/dev/null; }

# sign-in box (no cookie)
mock
ab open "$U" >/dev/null
for t in $THEMES; do for w in $WIDTHS; do
  size "$w"; ui "$t"; ab cookies clear >/dev/null; ab open "$U" >/dev/null; ab wait 1500 >/dev/null; shot "signin-$t-$w"
done; done

# empty install, generic router
mock --empty --device generic; signin
for t in $THEMES; do for w in $WIDTHS; do size "$w"; ui "$t"; ab open "$U" >/dev/null; ab wait 2200 >/dev/null; shot "empty-dash-$t-$w"; done; done

# health banner
mock --health --device generic; signin
for t in $THEMES; do size 1440; ui "$t"; ab open "$U" >/dev/null; ab wait 2200 >/dev/null; shot "banner-$t-1440"; done

# cloud sync
mock --sync; signin
for t in $THEMES; do for w in $WIDTHS; do size "$w"; ui "$t"; page sync; ab wait 2200 >/dev/null; shot "sync-$t-$w"; done; done

# remote access
for st in fresh running; do
  mock --device generic "--remote=$st"; signin
  for t in $THEMES; do for w in $WIDTHS; do size "$w"; ui "$t"; page remote; ab wait 2500 >/dev/null; shot "remote-$st-$t-$w"; done; done
done

# setup wizard
mock --setup jio
for t in $THEMES; do for w in $WIDTHS; do
  ab close >/dev/null 2>&1; S="lkextra$$$t$w"
  ab open "${U}setup.html" >/dev/null; ab storage local set jiospidown_ui "{\"theme\":\"$t\"$DX}" >/dev/null; size "$w"
  ab open "${U}setup.html" >/dev/null; ab wait 800 >/dev/null; shot "setup-0-claim-$t-$w"
  ab open "${U}#setup=$CODE" >/dev/null; ab wait 3800 >/dev/null
  n=1; for st in router interfaces storage features privacy review; do
    ab eval "location.hash='step=$st'" >/dev/null; ab wait 1300 >/dev/null
    [ "$st" = privacy ] && ab eval "(()=>{const i=document.getElementById('pw'); if(!i) return; i.value='jiospidown-at-home-24'; i.dispatchEvent(new Event('input',{bubbles:true}))})()" >/dev/null
    shot "setup-$n-$st-$t-$w"; n=$((n + 1))
  done
done; done
