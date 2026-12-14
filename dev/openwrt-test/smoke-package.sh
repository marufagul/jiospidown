#!/bin/sh
# smoke-package.sh <package file>: install jiospidown's .apk/.ipk in an OpenWrt test container and
# exercise it end to end. dev/smoke-packages.sh runs it in jiospidown-test:25.12.6 and :24.10.4.
# ubusd, procd and logd are started first: procd acts as a plain service manager when it is not
# PID 1, so the real init script, uci-defaults and package scripts run as on a router. There is
# no netifd, so the "lan" listen address cannot be resolved; the test uses 127.0.0.1.
# Setup codes and keys are masked in the output. luci-app-jiospidown is taken from the same
# directory when it is there (dev/build-packages.sh builds both).
PKG=$1
DIR=$(dirname "$PKG")
HERE=$(cd "${0%/*}" && pwd)
LUCI=$(ls "$DIR"/luci-app-jiospidown[-_][0-9]* 2>/dev/null | head -n 1)
fails=0; passes=0
ok() { echo "  ok    $*"; passes=$((passes + 1)); }
bad() { echo "  FAIL  $*"; fails=$((fails + 1)); }
check() { d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
mask() { sed -e 's/[0-9a-f]\{32\}/<setup-code>/g' -e 's/[0-9a-f]\{24\}/<key>/g' -e 's/[0-9A-Z]\{26\}/<setup-code>/g' \
             -e 's/[0-9a-z]\{5\}-[0-9a-z]\{5\}-[0-9a-z]\{5\}-[0-9a-z]\{5\}-[0-9a-z]\{6\}/<setup-code>/g'; }
step() { echo; echo "== $*"; }
inst() { case "$PKG" in *.apk) apk add --allow-untrusted "$PKG" ;; *) opkg install "$PKG" ;; esac; }
rem() { case "$PKG" in *.apk) apk del jiospidown ;; *) opkg remove jiospidown ;; esac; }
add() { case "$1" in *.apk) apk add --allow-untrusted "$1" ;; *) opkg install "$1" ;; esac; }
del() { case "$PKG" in *.apk) apk del "$@" ;; *) opkg remove "$@" ;; esac; }
J='Content-Type: application/json'
login() { curl -s -o /dev/null -w '%{http_code}' -X POST -H "$J" -H 'X-Jiospidown: 1' -d "$1" 'http://127.0.0.1:9080/api/x?op=login'; }
hcode() { sed -n 's/.*"code": *"\([0-9A-Za-z]*\)".*/\1/p'; }
proc() { ps ww | grep -v grep | grep "$1"; }   # ww: busybox ps w cuts lines at 132 columns
owner() { ls -ldn "$1" | awk '{gsub(/^0$/,"root",$3); gsub(/^0$/,"root",$4); gsub(/^383$/,"jiospidown",$3); gsub(/^383$/,"jiospidown",$4); print $1 " " $3 ":" $4}'; }
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }

mkdir -p /var/run /var/lock /tmp/run
ubusd & sleep 1
procd & sleep 1
logd -S 64 >/dev/null 2>&1 & sleep 1

step "install ($(basename "$PKG"))"
inst 2>&1 | mask
check "init script installed" test -x /etc/init.d/jiospidown
check "jiospidown CLI on PATH" test -x /usr/bin/jiospidown
check "web user jiospidown (uid 383)" grep -q '^jiospidown:x:383:383:' /etc/passwd
check "/etc/jiospidown is root:jiospidown 0750" [ "$(owner /etc/jiospidown)" = "drwxr-x--- root:jiospidown" ]
check "setup code: 26 Crockford base32 characters, mode 600, owned by jiospidown" eval '[ "$(owner /etc/jiospidown/setup-token)" = "-rw------- jiospidown:jiospidown" ] && grep -qx "[0-9A-HJKMNP-TV-Z]\{26\}" /etc/jiospidown/setup-token'
check "setup.state is new" [ "$(uci -q get jiospidown.setup.state)" = new ]
check "port stays 9080 (free)" [ "$(uci -q get jiospidown.server.port)" = 9080 ]
check "/etc/config/jiospidown readable by the web user (0644) and keeps its comments" eval '[ "$(owner /etc/config/jiospidown | cut -c1-10)" = "-rw-r--r--" ] && grep -q "^# jiospidown settings" /etc/config/jiospidown'
check "uci-defaults script consumed" test ! -e /etc/uci-defaults/90-jiospidown
echo "  keep.d/jiospidown:"; sed 's/^/    /' /lib/upgrade/keep.d/jiospidown
check "keep.d lists /etc/config/jiospidown, /etc/jiospidown/ and /etc/tailscale/" eval 'printf "/etc/config/jiospidown\n/etc/jiospidown/\n/etc/tailscale/\n" | cmp -s - /lib/upgrade/keep.d/jiospidown'
if command -v sysupgrade >/dev/null 2>&1; then
  check "sysupgrade -l would keep config and setup code" eval 'sysupgrade -l 2>/dev/null | grep -q "^/etc/config/jiospidown$" && sysupgrade -l 2>/dev/null | grep -q "^/etc/jiospidown/setup-token$"'
fi
check "service registered with procd" eval 'ubus call service list "{\"name\":\"jiospidown\"}" | grep -q "\"jiospidown\""'
sleep 4
check "collector runs in setup mode: the doctor and the inventory for the wizard, nothing recorded" eval 'proc jiospidownd.lua && test -s /tmp/jiospidown/doctor.json && test -s /tmp/jiospidown/setup/inventory.json && test ! -e /tmp/jiospidown/state.json && test ! -e /srv/jiospidown/hist.json'
check "run dir: websetup/ jiospidown 0700, setup/ root:jiospidown 0750" eval '[ "$(owner /tmp/jiospidown/websetup)" = "drwx------ jiospidown:jiospidown" ] && [ "$(owner /tmp/jiospidown/setup)" = "drwxr-x--- root:jiospidown" ]'
check "no web server: 'lan' has no address here, and it says so" eval 'logread | grep -q "no address found for server.listen"'

step "listen on 127.0.0.1, reload"
uci -q delete jiospidown.server.listen; uci add_list jiospidown.server.listen=127.0.0.1; uci commit jiospidown
/etc/init.d/jiospidown reload; sleep 2
proc uhttpd | sed 's/^/    /'
check "uhttpd runs as jiospidown, bound to 127.0.0.1:9080" eval 'proc "uhttpd -f" | grep -Eq "^ *[0-9]* (jiospidown|jiospido) .*-p 127\\.0\\.0\\.1:9080"'
check "GET / serves the UI (200)" [ "$(code http://127.0.0.1:9080/)" = 200 ]
check "index.html asks for versioned scripts (app.js?v=...)" eval 'curl -s http://127.0.0.1:9080/ | grep -q "src=\"app.js?v=[0-9a-f]\{8\}\""'
check "no directory listing (-D)" [ "$(code http://127.0.0.1:9080/api/)" = 403 ]
check "api.lua answers: 403 setup before setup is complete (key or not)" [ "$(code 'http://127.0.0.1:9080/api/x?op=state')" = 403 ]
jiospidown key --new >/dev/null
K=$(jiospidown key)
check "key file /etc/jiospidown/key (server.key_file) root:jiospidown 0640" [ "$(owner /etc/jiospidown/key)" = "-rw-r----- root:jiospidown" ]
check "api.lua with the key, before setup: 403 setup (the page goes to the wizard)" eval "curl -s -b jiospidown_key=$K 'http://127.0.0.1:9080/api/x?op=state' | grep -q '\"setup\"'"
check "api/setup/status answers through www/api/setup (uhttpd PATH_INFO)" eval "curl -s http://127.0.0.1:9080/api/setup/status | grep -q '\"state\":\"new\"'"

step "sign-in: HttpOnly cookie, X-Jiospidown header"
check "a POST a cross-site form could send (text/plain, no X-Jiospidown) is refused (403)" [ "$(code -X POST -H 'Content-Type: text/plain' -d "{\"key\":\"$K\"}" 'http://127.0.0.1:9080/api/x?op=login')" = 403 ]
check "a wrong key: 401" [ "$(login '{"key":"nope"}')" = 401 ]
HDR=$(curl -s -D - -o /dev/null -X POST -H "$J" -H 'X-Jiospidown: 1' -d "{\"key\":\"$K\"}" 'http://127.0.0.1:9080/api/x?op=login' | tr -d '\r')
echo "$HDR" | grep -i '^set-cookie' | mask | sed 's/^/    /'
check "op=login sets jiospidown_key as HttpOnly, SameSite=Strict" eval 'echo "$HDR" | grep -qi "^set-cookie: jiospidown_key=.*; HttpOnly; SameSite=Strict"'
check "jiospidown _handoff during setup gives the setup code" eval 'jiospidown _handoff | grep -q "\"setup\":true" && [ "$(jiospidown _handoff | hcode)" = "$(cat /etc/jiospidown/setup-token)" ]'
check "brand logos ship with jiospidown: icons.js served (200), defines JIOSPIDOWN_APPS" eval '[ "$(code http://127.0.0.1:9080/icons.js)" = 200 ] && curl -s http://127.0.0.1:9080/icons.js | grep -q "window.JIOSPIDOWN_APPS"'
check "index.html asks for icons.js with a content version" eval 'curl -s http://127.0.0.1:9080/ | grep -q "src=\"icons.js?v=[0-9a-f]\{8\}\""'
check "run dir: cmd/ jiospidown 0750, cmd-done/ root:jiospidown 0750" eval '[ "$(owner /tmp/jiospidown/cmd)" = "drwxr-x--- jiospidown:jiospidown" ] && [ "$(owner /tmp/jiospidown/cmd-done)" = "drwxr-x--- root:jiospidown" ]'

step "jiospidown CLI"
jiospidown version
jiospidown status | mask
echo "  -- jiospidown doctor"; jiospidown doctor 2>&1 | mask; echo "  (exit $?)"
check "doctor runs and names the router" eval 'jiospidown doctor 2>&1 | grep -q "router\\|Router"'
check "doctor --report is redacted JSON" eval 'jiospidown doctor --report 2>/dev/null | grep -q "\"redacted\": *true"'
echo "  -- jiospidown setup"; jiospidown setup | mask
check "setup --show-token prints the code in groups of five" eval '[ "$(jiospidown setup --show-token | tr -d - | tr a-z A-Z)" = "$(cat /etc/jiospidown/setup-token)" ] && jiospidown setup --show-token | grep -qx "[0-9a-z]\{5\}-[0-9a-z]\{5\}-[0-9a-z]\{5\}-[0-9a-z]\{5\}-[0-9a-z]\{6\}"'
echo "  -- jiospidown logs -n 3"; jiospidown logs -n 3 | mask
check "jiospidown url" eval 'U=$(jiospidown url); echo "$U" | grep -qx "http://127.0.0.1:9080/" && ! echo "$U" | grep -v "^http://127\.0\.0\.1:9080/$" | grep -qv "^https://127\.0\.0\.1:9443/$"'
check "unknown command exits 2" eval 'jiospidown frobnicate >/dev/null 2>&1; [ $? = 2 ]'

step "geo update from a local server"
mkdir -p /tmp/geosrv && printf 'LKGEO1\nfake location table for the smoke test\n' > /tmp/geosrv/geo.bin
( cd /tmp/geosrv && sha256sum geo.bin | cut -d' ' -f1 > geo.bin.sha256 )
uhttpd -f -h /tmp/geosrv -p 127.0.0.1:9099 >/dev/null 2>&1 & GEO=$!; sleep 1
jiospidown geo update --url http://127.0.0.1:9099/geo.bin
check "geo.bin saved in the data dir, checksum verified" cmp -s /tmp/geosrv/geo.bin /srv/jiospidown/geo.bin
check "no link next to the program (the collector reads the data dir since phase 8)" eval '! test -L /usr/lib/jiospidown/geo.bin'
check "a wrong checksum is refused" eval '! jiospidown geo update --url http://127.0.0.1:9099/geo.bin --sha256 0000000000000000000000000000000000000000000000000000000000000000'
printf 'not a geo file\n' > /tmp/geosrv/bad.bin
check "a file that is not a geo database is refused" eval '! jiospidown geo update --url http://127.0.0.1:9099/bad.bin --no-verify'
kill $GEO

step "setup wizard API, claim to apply (dev/openwrt-test/wizard.lua)"
PW=smoke-pass-0123
CPID=$(cat /tmp/jiospidown/collector.pid)
lua "$HERE/wizard.lua" http://127.0.0.1:9080 "$(jiospidown setup --show-token)" "$PW" 2>&1 | mask | tee /tmp/wizard.out
check "the wizard's calls answered as setup.js expects, apply ok" grep -q '^  ok    setup wizard API' /tmp/wizard.out
K=$PW
check "setup.state complete, setup code deleted" eval '[ "$(uci -q get jiospidown.setup.state)" = complete ] && test ! -e /etc/jiospidown/setup-token'
check "the password is the dashboard key: /etc/jiospidown/key root:jiospidown 0640" eval '[ "$(cat /etc/jiospidown/key)" = "$PW" ] && [ "$(owner /etc/jiospidown/key)" = "-rw-r----- root:jiospidown" ]'
check "settings saved in UCI with config_version 1" eval '[ "$(uci -q get jiospidown.main.config_version)" = 1 ] && uci -q get jiospidown.setup.completed >/dev/null'
sleep 3
proc jiospidownd.lua | sed 's/^/    /'
check "collector restarted itself in place (same pid), runs as root, niced" eval '[ "$(cat /tmp/jiospidown/collector.pid)" = "$CPID" ] && proc jiospidownd.lua | grep -q "^ *[0-9]* root .* SN "'
check "api.lua serves state.json (200, JSON with you=127.0.0.1)" eval "curl -s -b jiospidown_key=$K 'http://127.0.0.1:9080/api/x?op=state' | grep -Eq '^\\{\"you\":(\\{\"ip\":)?\"127\\.0\\.0\\.1\"'"
check "uhttpd kept running across the reload" eval 'proc "uhttpd -f" | grep -Eq "(jiospidown|jiospido) .*-p 127\\.0\\.0\\.1:9080"'
jiospidown status | mask

step "LuCI hand-off (jiospidown _handoff, then op=login {handoff})"
C=$(jiospidown _handoff | hcode)
check "a 32-hex code in a 0700 directory the web user owns" eval '[ ${#C} = 32 ] && [ "$(owner /tmp/jiospidown/handoff)" = "drwx------ jiospidown:jiospidown" ] && test -f /tmp/jiospidown/handoff/$C'
check "the code signs in once (200)" [ "$(login "{\"handoff\":\"$C\"}")" = 200 ]
check "and not twice (401)" [ "$(login "{\"handoff\":\"$C\"}")" = 401 ]

if [ -n "$LUCI" ]; then
  step "luci-app-jiospidown ($(basename "$LUCI"))"
  add "$LUCI" 2>&1 | tail -n 2
  check "menu entry Status → jiospidown (valid JSON)" eval 'jsonfilter -i /usr/share/luci/menu.d/luci-app-jiospidown.json -e "@[\"admin/status/jiospidown\"].action.path" | grep -qx jiospidown/dashboard'
  check "ACL grants ubus jiospidown.handoff only" eval '[ "$(jsonfilter -i /usr/share/rpcd/acl.d/luci-app-jiospidown.json -e "@[\"luci-app-jiospidown\"].write.ubus.jiospidown[*]")" = handoff ]'
  check "LuCI view installed" test -s /www/luci-static/resources/view/jiospidown/dashboard.js
  check "rpcd plugin lists handoff" eval '/usr/libexec/rpcd/jiospidown list | grep -q handoff'
  proc /sbin/rpcd >/dev/null || { rpcd >/dev/null 2>&1 & sleep 2; }
  C=$(ubus call jiospidown handoff 2>/dev/null | hcode)
  check "ubus call jiospidown handoff gives a code (rpcd, as root)" [ ${#C} = 32 ]
  check "that code signs in to the dashboard" [ "$(login "{\"handoff\":\"$C\"}")" = 200 ]
  del luci-app-jiospidown >/dev/null 2>&1
  check "removed cleanly" eval '[ ! -e /usr/libexec/rpcd/jiospidown ] && [ ! -e /usr/share/luci/menu.d/luci-app-jiospidown.json ]'
else
  echo "  (no luci-app-jiospidown package next to $PKG)"
fi

step "dashboard write actions as the web user (api.lua queues, the root collector runs; dev/openwrt-test/actions.lua)"
# the ad block list download would reach the internet: a stub that fails stands in for it
UF=$(command -v uclient-fetch); [ -n "$UF" ] && mv "$UF" "$UF.real" && printf '#!/bin/sh\nexit 1\n' > "$UF" && chmod 755 "$UF"
lua "$HERE/actions.lua" http://127.0.0.1:9080 "$K" > /tmp/actions.out 2>&1
[ -n "$UF" ] && mv -f "$UF.real" "$UF"
while IFS= read -r l; do case "$l" in "PASS "*) ok "${l#PASS }" ;; "FAIL "*) bad "${l#FAIL }" ;; *) echo "    $l" ;; esac; done < /tmp/actions.out
check "the actions driver ran to the end" grep -q "op=result with a path for an id" /tmp/actions.out

step "command spool: the running collector picks requests up"
cat > /tmp/spool.lua <<'EOF'
package.path = "/usr/lib/jiospidown/lib/?.lua;" .. package.path
local sys = require "jiospidown.sys"
local spool, actions = require "jiospidown.spool", require "jiospidown.actions"
local cfg = require("jiospidown.config").load({ base = "/usr/lib/jiospidown" })
local id = assert(spool.submit(cfg.run_dir, "rename", { mac = "02:00:5E:00:00:01", name = "Smoke <test>" }))
local bad = spool.submit(cfg.run_dir, "shell", { cmd = "reboot" })
local r
for _ = 1, 30 do r = spool.result(cfg.run_dir, id); if r then break end; sys.sleep(1) end
print(r and r.ok, r and r.result and r.result.name, bad, actions ~= nil)
EOF
out=$(lua /tmp/spool.lua); echo "  $out"
check "rename request ran in the collector and was recorded" [ "$out" = "true	Smoke test	nil	true" ]
check "names.json updated" grep -q '"02:00:5e:00:00:01":"Smoke test"' /srv/jiospidown/names.json

step "clean stop"
rm -f /srv/jiospidown/hist.json
/etc/init.d/jiospidown stop; sleep 1
check "collector saved history before exiting" test -s /srv/jiospidown/hist.json
check "collector and web server stopped" eval '! proc jiospidownd.lua && ! proc "uhttpd -f -S"'

step "setup --reset"
/etc/init.d/jiospidown start; sleep 3
old=$(cat /etc/jiospidown/setup-token)
jiospidown setup --reset | mask
sleep 3
check "new setup code" eval "[ \"\$(cat /etc/jiospidown/setup-token)\" != '$old' ]"
proc jiospidownd.lua | sed 's/^/    /'; logread | grep -i jiospidown | tail -n 5 | mask | sed 's/^/    /'
check "back to setup mode" [ "$(uci get jiospidown.setup.state)" = new ]
check "the collector runs, for the wizard only" eval 'proc jiospidownd.lua'
echo "    op=state answers $(code -b jiospidown_key=$K 'http://127.0.0.1:9080/api/x?op=state')"
check "the dashboard API is closed (403), the web server up" eval '[ "$(code -b jiospidown_key=$K "http://127.0.0.1:9080/api/x?op=state")" = 403 ] && proc "uhttpd -f -S"'

step "uninstall"
rem 2>&1 | mask
sleep 1
check "program files removed" eval '[ ! -e /usr/lib/jiospidown ] && [ ! -e /etc/init.d/jiospidown ] && [ ! -e /usr/bin/jiospidown ] && [ ! -e /usr/share/jiospidown ]'
check "RAM directory removed" test ! -e /tmp/jiospidown
check "no jiospidown process left" eval '! proc jiospidownd.lua && ! proc "uhttpd -f -S"'
check "service gone from procd" eval '! ubus call service list "{\"name\":\"jiospidown\"}" 2>/dev/null | grep -q instances'
check "history (/srv/jiospidown) and settings (/etc/jiospidown) kept" eval 'test -s /srv/jiospidown/hist.json && test -d /etc/jiospidown'
echo "  left behind: $(ls -d /etc/config/jiospidown /etc/jiospidown /srv/jiospidown 2>/dev/null | tr '\n' ' ')"

step "fresh install with port 9080 already taken"
rm -rf /etc/jiospidown /srv/jiospidown /etc/config/jiospidown /etc/config/jiospidown-opkg
uhttpd -f -h /tmp -p 127.0.0.1:9080 >/dev/null 2>&1 & OTHER=$!; sleep 1
inst 2>&1 | mask | grep -E "port|Open"
check "server.port moved to 9081" [ "$(uci -q get jiospidown.server.port)" = 9081 ]
kill $OTHER
rem >/dev/null 2>&1

echo
echo "smoke: $passes passed, $fails failed ($(. /etc/openwrt_release; echo "$DISTRIB_DESCRIPTION"))"
[ $fails = 0 ]
