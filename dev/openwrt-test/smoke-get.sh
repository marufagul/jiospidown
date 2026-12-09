#!/bin/sh
# smoke-get.sh <release dir>: the one-command installer (install.sh at the repository root)
# in an OpenWrt test container, with JIOSPIDOWN_FROM pointing at the release files instead of GitHub.
# Package path: install, run again, a damaged download changes nothing, uninstall. Standalone path
# (JIOSPIDOWN_KIND=generic): refuses system and foreign folders, installs, upgrades over itself,
# uninstalls. Airtel path (the board's marker file, /tmp/app/jiospidown): on a router fresh from the
# unlock and on one with a DNS watcher from before jiospidown, with only that firmware's programs and
# a shell without the `command` builtin. Downloads (two local web servers stand in for
# raw.githubusercontent.com/marufagul/jiospidown/dist and GitHub's dist branch): the first, a pinned release, the second when the
# first is down or lacks a file, and neither. dev/release.sh runs it in each image.
R=$1
fails=0; passes=0
ok() { echo "  ok    $*"; passes=$((passes + 1)); }
bad() { echo "  FAIL  $*"; fails=$((fails + 1)); }
check() { d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
mask() { sed -e 's/[0-9a-z]\{5\}-[0-9a-z]\{5\}-[0-9a-z]\{5\}-[0-9a-z]\{5\}-[0-9a-z]\{6\}/<setup-code>/g' -e 's/[0-9A-Z]\{26\}/<setup-code>/g' -e 's/[0-9a-f]\{24\}/<key>/g'; }
get() { JIOSPIDOWN_FROM=$R sh "$R/install.sh" "$@" > /tmp/get.raw 2>&1; r=$?; mask < /tmp/get.raw; return $r; }
if command -v apk >/dev/null 2>&1; then has() { apk info -e jiospidown; }; else has() { opkg status jiospidown | grep -q 'installed'; }; fi
printf '#!/bin/sh\nexit 0\n' > /etc/rc.local

echo "== package: install"
get > /tmp/get1.out; rc1=$?; cat /tmp/get1.out
check "install.sh exits 0" [ $rc1 = 0 ]
check "the jiospidown package is installed" has
check "the jiospidown command works" eval "jiospidown version | grep -q '^jiospidown [0-9]'"
check "it said which files and that they matched SHA256SUMS" grep -q 'checked against SHA256SUMS' /tmp/get1.out
check "no luci-app-jiospidown without LuCI's web files" eval "[ -d /www/luci-static ] || ! grep -q luci-app-jiospidown /tmp/get1.out"

echo "== package: run again"
get > /tmp/get2.out; rc2=$?; tail -n 3 /tmp/get2.out
check "a second run exits 0" [ $rc2 = 0 ]
check "still installed" has

echo "== package: a damaged download changes nothing"
mkdir -p /tmp/bad && cp "$R"/* /tmp/bad/
for f in /tmp/bad/jiospidown*.apk /tmp/bad/jiospidown_*.ipk; do [ -f "$f" ] && printf 'x' >> "$f"; done
JIOSPIDOWN_FROM=/tmp/bad sh "$R/install.sh" > /tmp/get3.out 2>&1; rc3=$?; cat /tmp/get3.out
check "refused (exit 1)" [ $rc3 = 1 ]
check "said it does not match SHA256SUMS" grep -q 'does not match SHA256SUMS' /tmp/get3.out
check "jiospidown is still installed" has

echo "== package: unknown option"
JIOSPIDOWN_FROM=$R sh "$R/install.sh" --bogus > /tmp/get4.out 2>&1; rc4=$?
check "an unknown option stops before anything (exit 1)" eval "[ $rc4 = 1 ] && grep -q 'unknown option' /tmp/get4.out"

echo "== package: uninstall"
get --uninstall > /tmp/get5.out; rc5=$?; cat /tmp/get5.out
check "uninstall exits 0" [ $rc5 = 0 ]
check "the package is gone" eval "! has"

echo "== standalone: guards"
JIOSPIDOWN_KIND=generic JIOSPIDOWN_DIR=/etc JIOSPIDOWN_FROM=$R sh "$R/install.sh" > /tmp/g1.out 2>&1
check "refuses a system folder" eval "grep -q 'system folder' /tmp/g1.out && [ ! -e /etc/cli.lua ]"
mkdir -p /srv/other && echo mine > /srv/other/notes.txt
JIOSPIDOWN_KIND=generic JIOSPIDOWN_DIR=/srv/other JIOSPIDOWN_FROM=$R sh "$R/install.sh" > /tmp/g2.out 2>&1
check "refuses a folder that holds something else, and leaves it alone" eval "grep -q 'not a jiospidown install' /tmp/g2.out && [ \"\$(ls /srv/other)\" = notes.txt ]"
JIOSPIDOWN_KIND=generic JIOSPIDOWN_DIR=/tmp/lk JIOSPIDOWN_FROM=$R sh "$R/install.sh" > /tmp/g3.out 2>&1
check "refuses a folder in RAM" eval "grep -q 'empties at reboot' /tmp/g3.out && [ ! -e /tmp/lk/cli.lua ]"

echo "== standalone: install, upgrade over itself, uninstall"
export JIOSPIDOWN_KIND=generic JIOSPIDOWN_DIR=/srv/jiospidown
get > /tmp/g4.out; rc=$?; cat /tmp/g4.out
check "install.sh exits 0" [ $rc = 0 ]
check "unpacked and installed in /srv/jiospidown" eval "[ -f /srv/jiospidown/cli.lua ] && grep -q BEGIN_JIOSPIDOWN /etc/rc.local"
echo keep > /srv/jiospidown/data/keep-me
sed -i -e "s/option state 'new'/option state 'complete'/" -e "s/option port '9080'/option port '9090'/" /srv/jiospidown/jiospidown.conf
get > /tmp/g5.out; rc=$?; tail -n 3 /tmp/g5.out
check "a second run (upgrade) exits 0" [ $rc = 0 ]
check "the upgrade keeps data/" [ -f /srv/jiospidown/data/keep-me ]
check "the upgrade keeps jiospidown.conf (setup state, port)" eval "grep -q \"option state 'complete'\" /srv/jiospidown/jiospidown.conf && grep -q \"option port '9090'\" /srv/jiospidown/jiospidown.conf"
check "the bundle's files belong to root" [ "$(stat -c %u /srv/jiospidown/cli.lua 2>/dev/null || ls -ln /srv/jiospidown/cli.lua | awk '{print $3}')" = 0 ]
check "one boot hook, not two" [ "$(grep -c BEGIN_JIOSPIDOWN /etc/rc.local)" = 1 ]
get --uninstall > /tmp/g6.out; rc=$?; cat /tmp/g6.out
sleep 2   # a collector that was saving its history as it stopped can lag a moment
check "uninstall exits 0, folder and boot hook gone" eval "[ $rc = 0 ] && [ ! -e /srv/jiospidown ] && ! grep -q BEGIN_JIOSPIDOWN /etc/rc.local"

echo "== standalone with only the Airtel firmware's programs (no id, mktemp or sha256sum; openssl)"
HERE=$(cd "${0%/*}" && pwd)
MP=/tmp/airtel-bin
printf '#!/bin/sh\nexec lua %s/tcpsvd-shim.lua "$@"\n' "$HERE" > /tmp/tcpsvd-shim
printf '#!/bin/sh\n# openssl dgst -sha256 -r FILE, as the Airtel firmware has it\n[ "$1 $2 $3" = "dgst -sha256 -r" ] || exit 1\nh=$(/usr/bin/sha256sum "$4" | cut -d" " -f1); echo "$h *$4"\n' > /tmp/openssl-shim
chmod 755 /tmp/tcpsvd-shim /tmp/openssl-shim
lua "$HERE/../../tests/lib/minpath.lua" $MP tcpsvd=/tmp/tcpsvd-shim openssl=/tmp/openssl-shim >/dev/null
check "the Airtel-like PATH has no id, mktemp or sha256sum" eval "[ ! -e $MP/id ] && [ ! -e $MP/mktemp ] && [ ! -e $MP/sha256sum ]"
PATH=$MP JIOSPIDOWN_KIND=generic JIOSPIDOWN_DIR=/srv/lka JIOSPIDOWN_FROM=$R sh "$R/install.sh" > /tmp/a1.raw 2>&1; rc=$?; mask < /tmp/a1.raw
check "installs with the Airtel firmware's programs" eval "[ $rc = 0 ] && [ -f /srv/lka/cli.lua ] && grep -q 'checked against SHA256SUMS' /tmp/a1.raw"
PATH=$MP JIOSPIDOWN_KIND=generic JIOSPIDOWN_DIR=/srv/lka JIOSPIDOWN_FROM=$R sh "$R/install.sh" --uninstall > /tmp/a2.raw 2>&1; rc=$?
check "and uninstalls" eval "[ $rc = 0 ] && [ ! -e /srv/lka ]"

echo "== downloads: the project's site first, GitHub's branch second (local web servers stand in)"
VER=$(ls "$R" | sed -n 's/^jiospidown-\(.*\)-generic\.tgz$/\1/p')
mkdir -p /tmp/site/latest "/tmp/site/v$VER" /tmp/raw
cp "$R"/* "/tmp/site/v$VER/"; echo "$VER" > /tmp/site/latest/VERSION
cp "$R"/* /tmp/raw/; echo "$VER" > /tmp/raw/VERSION
web() { uhttpd -f -p "127.0.0.1:$1" -h "$2" </dev/null >/dev/null 2>&1 & echo $!; }
# the installer with those two addresses and no JIOSPIDOWN_FROM: it downloads
net() { JIOSPIDOWN_KIND=generic JIOSPIDOWN_DIR=/srv/lkn JIOSPIDOWN_SITE=http://127.0.0.1:8201 JIOSPIDOWN_RAW=http://127.0.0.1:8202 sh "$R/install.sh" "$@" > /tmp/net.raw 2>&1; r=$?; mask < /tmp/net.raw; return $r; }
gone() { JIOSPIDOWN_KIND=generic JIOSPIDOWN_DIR=/srv/lkn JIOSPIDOWN_FROM=$R sh "$R/install.sh" --uninstall >/dev/null 2>&1; sleep 1; }
site=$(web 8201 /tmp/site); sleep 1
net > /tmp/n1.out; rc=$?; tail -n 4 /tmp/n1.out
check "the latest release from the site (nothing else is up)" eval "[ $rc = 0 ] && [ -f /srv/lkn/cli.lua ] && grep -q \"^jiospidown $VER for\" /tmp/n1.out"
gone
net --version "$VER" > /tmp/n2.out; rc=$?
check "a release asked for by number, from the site" eval "[ $rc = 0 ] && [ -f /srv/lkn/cli.lua ]"
gone
net --version 9.9.9 > /tmp/n3.out; rc=$?; tail -n 4 /tmp/n3.out
check "a release that does not exist: refused, nothing installed" eval "[ $rc = 1 ] && grep -q 'could not download SHA256SUMS of release 9.9.9' /tmp/n3.out && [ ! -e /srv/lkn ]"
raw=$(web 8202 /tmp/raw); sleep 1
mv "/tmp/site/v$VER/jiospidown-$VER-generic.tgz" /tmp/held.tgz
net > /tmp/n4.out; rc=$?
check "a file the site lacks comes from GitHub's branch, and is checked the same" eval "[ $rc = 0 ] && [ -f /srv/lkn/cli.lua ] && grep -q 'checked against SHA256SUMS' /tmp/n4.out"
gone
mv /tmp/held.tgz "/tmp/site/v$VER/jiospidown-$VER-generic.tgz"
kill "$site"; sleep 1
net > /tmp/n5.out; rc=$?
check "the site down: the latest release from GitHub's branch" eval "[ $rc = 0 ] && [ -f /srv/lkn/cli.lua ]"
gone
net --version 0.0.1 > /tmp/n6.out; rc=$?; tail -n 1 /tmp/n6.out
check "the site down and another release asked for: says where that one is" eval "[ $rc = 1 ] && grep -q 'release 0.0.1 is on http://127.0.0.1:8201 only' /tmp/n6.out && [ ! -e /srv/lkn ]"
kill "$raw"; sleep 1
net > /tmp/n7.out; rc=$?; tail -n 3 /tmp/n7.out
check "both down: says so, nothing installed" eval "[ $rc = 1 ] && grep -q 'could not reach http://127.0.0.1:8201 or GitHub' /tmp/n7.out && [ ! -e /srv/lkn ]"

echo "== Airtel AOT5222ZY, fresh from the unlock: kind airtel, that firmware's programs, no command builtin"
# the LAN bridge is 127.0.0.1 here, so the installer's check of the web server can pass
printf '#!/bin/sh\n[ "$1" = br0 ] || exit 1\necho "br0       Link encap:Ethernet  HWaddr 02:00:5E:10:00:11"\necho "          inet addr:127.0.0.1  Bcast:127.255.255.255  Mask:255.0.0.0"\n' > /tmp/ifconfig-shim
chmod 755 /tmp/ifconfig-shim
lua "$HERE/../../tests/lib/minpath.lua" $MP tcpsvd=/tmp/tcpsvd-shim openssl=/tmp/openssl-shim ifconfig=/tmp/ifconfig-shim >/dev/null
# a builtin cannot be taken off PATH: a function of that name fails the way a missing one does
{ echo 'command() { echo "sh: command: not found" >&2; return 127; }'; cat "$R/install.sh"; } > /tmp/install-airtel.sh
airtel() { PATH=$MP JIOSPIDOWN_FROM=$R sh /tmp/install-airtel.sh "$@" > /tmp/at.raw 2>&1; r=$?; mask < /tmp/at.raw; return $r; }
watcher() { [ -f /var/run/cf-dns.pid ] && kill -0 "$(cat /var/run/cf-dns.pid)"; }
AB=/tmp/app/jiospidown
VER=$(ls "$R" | sed -n 's/^jiospidown-\(.*\)-generic\.tgz$/\1/p')
unset JIOSPIDOWN_KIND JIOSPIDOWN_DIR
mkdir -p /tmp/app && : > /tmp/app/rebootHistory
printf '#!/bin/sh\n# vendor lines\nexit 0\n' > /etc/rc.local
rm -f /etc/cf-dns.sh /etc/cf-dns.sh.pre-jiospidown
check "--list-files (what --to asks the router) names the Airtel bundle" eval "[ \"\$(PATH=$MP sh /tmp/install-airtel.sh --list-files --version $VER 2>/dev/null)\" = jiospidown-$VER-airtel-aot5222zy.tgz ]"
airtel > /tmp/at1.out; rc=$?; cat /tmp/at1.out
check "install.sh exits 0, the bundle is in $AB" eval "[ $rc = 0 ] && [ -f $AB/cli.lua ]"
check "checked the download with openssl" grep -q 'checked against SHA256SUMS' /tmp/at1.out
check "the web server answers on the bridge's address, and the installer says so" grep -q 'jiospidown running: http://127.0.0.1:9080/' /tmp/at1.out
check "it says what it does to DNS" grep -q '^DNS: ' /tmp/at1.out
check "boot blocks for the DNS watcher and jiospidown, above exit 0" eval "[ \"\$(grep -c '^# BEGIN_CF_DNS' /etc/rc.local)\" = 1 ] && [ \"\$(grep -c '^# BEGIN_JIOSPIDOWN' /etc/rc.local)\" = 1 ] && [ \"\$(tail -n 1 /etc/rc.local)\" = 'exit 0' ] && sh -n /etc/rc.local"
check "jiospidown's DNS watcher is installed and running, with nothing to put back" eval "grep -q JIOSPIDOWN_RUN /etc/cf-dns.sh && watcher && [ ! -e /etc/cf-dns.sh.pre-jiospidown ]"
key=$(cat $AB/data/key); echo keep > $AB/data/keep-me
airtel > /tmp/at2.out; rc=$?; tail -n 3 /tmp/at2.out
check "a second run (upgrade) exits 0 and keeps the key and data/" eval "[ $rc = 0 ] && [ \"\$(cat $AB/data/key)\" = '$key' ] && [ -f $AB/data/keep-me ]"
check "still one of each boot block, and its own watcher is not kept as the one from before" eval "[ \"\$(grep -c '^# BEGIN_CF_DNS' /etc/rc.local)\" = 1 ] && [ \"\$(grep -c '^# BEGIN_JIOSPIDOWN' /etc/rc.local)\" = 1 ] && [ ! -e /etc/cf-dns.sh.pre-jiospidown ]"
airtel --uninstall > /tmp/at3.out; rc=$?; tail -n 2 /tmp/at3.out
sleep 2
check "uninstall exits 0: folder, watcher and both boot blocks gone, the vendor's lines kept" eval "[ $rc = 0 ] && [ ! -e $AB ] && [ ! -e /etc/cf-dns.sh ] && ! watcher && ! grep -q 'BEGIN_CF_DNS\|BEGIN_JIOSPIDOWN' /etc/rc.local && grep -q '^# vendor lines' /etc/rc.local && [ \"\$(tail -n 1 /etc/rc.local)\" = 'exit 0' ]"

echo "== Airtel AOT5222ZY with a DNS watcher from before jiospidown (set up by hand)"
printf '#!/bin/sh\n# a watcher from before\necho $$ > /var/run/cf-dns.pid\nwhile :; do sleep 1; done\n' > /etc/cf-dns.sh; chmod 755 /etc/cf-dns.sh
printf '#!/bin/sh\n# BEGIN_CF_DNS\n/etc/cf-dns.sh </dev/null >/dev/null 2>&1 &\n# END_CF_DNS\nexit 0\n' > /etc/rc.local
airtel > /tmp/at4.out; rc=$?; tail -n 3 /tmp/at4.out
check "install.sh exits 0" [ $rc = 0 ]
check "the watcher from before is kept, jiospidown's runs, and its boot block is left as it was" eval "grep -q 'a watcher from before' /etc/cf-dns.sh.pre-jiospidown && grep -q JIOSPIDOWN_RUN /etc/cf-dns.sh && watcher && [ \"\$(grep -c '^# BEGIN_CF_DNS' /etc/rc.local)\" = 1 ]"
airtel --uninstall > /tmp/at5.out; rc=$?
sleep 2
check "uninstall puts that watcher back and starts it; its boot block stays, jiospidown's goes" eval "[ $rc = 0 ] && [ ! -e $AB ] && grep -q 'a watcher from before' /etc/cf-dns.sh && [ ! -e /etc/cf-dns.sh.pre-jiospidown ] && watcher && grep -q '^# BEGIN_CF_DNS' /etc/rc.local && ! grep -q BEGIN_JIOSPIDOWN /etc/rc.local"
kill "$(cat /var/run/cf-dns.pid)" 2>/dev/null; rm -rf /tmp/app /etc/cf-dns.sh /var/run/cf-dns.pid

echo "smoke install.sh: $passes passed, $fails failed"
[ $fails = 0 ]
