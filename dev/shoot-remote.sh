#!/bin/sh
# Screenshot Settings → Remote access (www/remote.js) in every state dev/mock_remote.py can show.
# Needs agent-browser (npm i -g agent-browser). Starts and stops its own mock servers.
#   dev/shoot-remote.sh [outdir] [shots...]
#   THEMES="dark light" WIDTHS="1440 390" choose the variants (default: dark, both widths)
set -u
cd "$(dirname "$0")/.."
OUT=${1:-dev/shots-phase10}; shift 2>/dev/null
SHOTS=${*:-"fresh ts-setup cf-setup ts-login ts-serve ts-serve-failed running ts-routes cf-public cf-unreachable cf-connect missing outside vendor lowmem static remove settings"}
THEMES=${THEMES:-dark}; WIDTHS=${WIDTHS:-"1440 390"}
PORT=8771
S="lkremote$$"
mkdir -p "$OUT"
ab() { agent-browser --session "$S" "$@"; }
MOCK=
mock() {   # mock <args...>: (re)start the mock server on $PORT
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
click() { ab eval "document.querySelector('$1')?.click()" >/dev/null; ab wait "${2:-600}" >/dev/null; }
typein() { ab eval "(()=>{const i=document.getElementById('$1'); i.value='$2'; i.dispatchEvent(new Event('input',{bubbles:true}))})()" >/dev/null; }
size() { case $1 in 1440) ab set viewport 1440 1500 >/dev/null ;; 390) ab set viewport 390 2400 >/dev/null ;; esac; }   # tall: the page scrolls in its own pane
mock --device generic
ab open "$U" >/dev/null
ab cookies set jiospidown_key devkey --url "$U" >/dev/null
for shot in $SHOTS; do
  case $shot in
    ts-setup|cf-setup|remove) st=fresh; [ "$shot" = remove ] && st=running ;;
    settings) st=running ;;
    *) st=$shot ;;
  esac
  dev=generic; [ "$shot" = vendor ] && dev=airtel
  for theme in $THEMES; do
    for w in $WIDTHS; do
      mock --device "$dev" "--remote=$st"
      view=remote; case $shot in settings*) view=settings ;; esac
      ab storage local set jiospidown_ui "{\"range\":\"d1\",\"theme\":\"$theme\"}" >/dev/null
      size "$w"; page "$view"; ab wait 2500 >/dev/null
      case $shot in
        ts-setup) click '[data-ract="setup"][data-rk="tailscale"]' 2800; click '[data-ropt="ssh"]' 900; click '[data-rcon="install"]' 300 ;;
        cf-setup) click '[data-ract="setup"][data-rk="cloudflare"]' 2800; typein rHost router.example.com; ab wait 900 >/dev/null ;;
        static|lowmem) click '[data-ract="setup"][data-rk="cloudflare"]' 2800; typein rHost router.example.com; ab wait 900 >/dev/null ;;
        remove) click '[data-ract="askremove"][data-rk="tailscale"]' 400 ;;
      esac
      f="$OUT/$shot-$theme-$w.png"; ab screenshot "$f" >/dev/null && echo "$f"
    done
  done
done
