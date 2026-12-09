#!/bin/sh
# Capture a replay fixture from a router. READ-ONLY: it only reads files and runs listing
# commands (cat, iw ... dump/info, ip ... show, ubus list/call ... status|dump|info|board|
# get_clients|ipv6leases, uci show, nft list, bridge fdb show, brctl showmacs, pidof, df,
# ping x1). It changes no setting, restarts nothing and writes only into the output folder
# (default /tmp/jiospidown-capture, RAM).
#
#   sh capture-fixtures.sh [outdir]
#   then on the laptop:  scp -r router:/tmp/jiospidown-capture tests/fixtures/<name>.raw
#                        lua dev/redact-fixture.lua tests/fixtures/<name>.raw tests/fixtures/<name>
#   (redaction is not optional: the raw capture holds MACs, SSIDs, hostnames and addresses.
#    Delete the .raw folder afterwards; it is ignored by git.)
#
# Layout written (the same one router/lib/jiospidown/replay.lua reads):
#   fs/<path>            copies of system files
#   cmd/<mangled>        stdout of a command; the name is the command with every run of
#                        characters other than A-Z a-z 0-9 . - replaced by "_"
#   frames/2/...         a second sample of the counters 2 s later
#   clock                capture time; unknowns.txt  answers to plan section 1
# For the Airtel router, run it while the owner is home (plan phase 0). Nothing here needs
# a restart; it takes about 10 s.
#
# Busybox-minimal shells (the Airtel firmware): no `command`, `dirname`, `du` or `sort`, so the
# script finds programs by walking PATH itself, cuts paths with ${f%/*} and dedupes with awk.
# Never add `iw ... survey dump` or any scan: the Realtek rtk_wifi6 driver on the Airtel router is
# crash-prone, and a capture must not touch the radios beyond listing them.
# tests/unit/capture_test.lua runs it under a PATH without those tools.
OUT=${1:-/tmp/jiospidown-capture}
mkdir -p "$OUT/fs" "$OUT/cmd" "$OUT/frames/2/fs" "$OUT/frames/2/cmd" || exit 1
date +%s > "$OUT/clock"

mangle() { printf '%s' "$1" | sed -e 's/[^A-Za-z0-9.-][^A-Za-z0-9.-]*/_/g' -e 's/^_*//' -e 's/_*$//' | cut -c1-160; }
# copy a system file (if readable) into <dest>/fs/<path>
cpf() { dest=$1; shift; for f in "$@"; do [ -r "$f" ] || continue; mkdir -p "$dest/fs${f%/*}"; cat "$f" > "$dest/fs$f" 2>/dev/null; done; }
# run a read-only command, store its stdout under <dest>/cmd/<mangled>
cmd() { dest=$1; shift; c="$*"; sh -c "$c" > "$dest/cmd/$(mangle "$c")" 2>/dev/null; }
# where a program is (PATH walk plus the usual sbin dirs, which a non-login shell may lack)
which_() { IFS_=$IFS; IFS=:; for d in $PATH /usr/sbin /sbin /usr/bin /bin; do [ -x "$d/$1" ] && { IFS=$IFS_; echo "$d/$1"; return 0; }; done; IFS=$IFS_; return 1; }
have() { which_ "$1" >/dev/null 2>&1; }

PROCS="/proc/net/dev /proc/stat /proc/meminfo /proc/loadavg /proc/uptime /proc/version /proc/net/arp
/proc/net/nf_conntrack /proc/sys/net/netfilter/nf_conntrack_max /proc/sys/net/netfilter/nf_conntrack_count
/proc/sys/net/netfilter/nf_conntrack_acct /proc/net/tcp /proc/net/tcp6 /proc/mounts /proc/cpuinfo
/proc/device-tree/model /etc/hosts /etc/openwrt_release /etc/os-release /etc/board.json /tmp/sysinfo/board_name
/tmp/sysinfo/model /tmp/dhcp.leases /etc/ethers /tmp/resolv.conf.d/resolv.conf.auto /etc/TZ"
cpf "$OUT" $PROCS
for f in /sys/fs/pstore/*; do cpf "$OUT" "$f"; done
# vendor (Airtel) files, if present
cpf "$OUT" /tmp/app/rebootHistory /var/fyi/sys/dnsmasq.conf /var/dnsmasq/dnsgw

# Wi-Fi: every interface iw knows, its info and its stations
WIFS=$(iw dev 2>/dev/null | awk '$1 == "Interface" { print $2 }')
cmd "$OUT" "iw dev"
cmd "$OUT" "iw reg get"
cmd "$OUT" "iw list"
# (no "survey dump": see the note at the top)
for i in $WIFS; do cmd "$OUT" "iw dev $i info"; cmd "$OUT" "iw dev $i station dump"; done
# network
cmd "$OUT" "ip -4 addr show"
cmd "$OUT" "ip -6 addr show"
cmd "$OUT" "ip route show"
cmd "$OUT" "ip -6 route show"
cmd "$OUT" "ip route show default"
cmd "$OUT" "ip -6 neigh show"
cmd "$OUT" "ip -d link show"
cmd "$OUT" "bridge fdb show"
for b in $(ls /sys/class/net 2>/dev/null); do
  if [ -d "/sys/class/net/$b/bridge" ]; then
    cmd "$OUT" "ip -6 neigh show dev $b"
    # phase 5 hosts_fdb: bridge forwarding table, and port numbers of the members (brctl form)
    cmd "$OUT" "bridge fdb show br $b"
    cmd "$OUT" "brctl showmacs $b"
    for p in /sys/class/net/$b/brif/*; do [ -e "$p" ] && cpf "$OUT" "/sys/class/net/${p##*/}/brport/port_no"; done
  fi
  have ifconfig && cmd "$OUT" "ifconfig $b"
done
cmd "$OUT" "df -k /tmp"
cmd "$OUT" "df -k /overlay"
cmd "$OUT" "df -k /tmp/app"
cmd "$OUT" "ping -c 1 -W 1 1.1.1.1"
# ubus and uci (both optional; secrets are blanked before they reach the file)
if have ubus; then
  cmd "$OUT" "ubus list"
  for o in "system board" "system info" "network.interface dump" "network.device status" "network.wireless status" \
           "dhcp ipv6leases" "dhcp ipv4leases" "luci-rpc getHostHints" "luci-rpc getDHCPLeases" "iwinfo devices"; do
    cmd "$OUT" "ubus call $o"
  done
  for h in $(ubus list 'hostapd.*' 2>/dev/null); do cmd "$OUT" "ubus call $h get_clients"; cmd "$OUT" "ubus call $h get_status"; done
fi
if have uci; then
  for c in network wireless dhcp firewall system fstab jiospidown; do
    uci -q show "$c" 2>/dev/null | sed -E "s/^([^=]*\.(key|password|psk|sae_password|auth_secret|priv_key|wpa_passphrase))=.*/\1='REDACTED'/" \
      > "$OUT/cmd/$(mangle "uci -q show $c")"
  done
  # section types only, with the real ids of anonymous sections (dnsmasq's conf-dir is named after it)
  uci -q -X show dhcp 2>/dev/null | grep -E '^[^.=]+\.[^.=]+=' > "$OUT/cmd/$(mangle "uci -q -X show dhcp")"
fi
# phase 5 probes (all read-only): nftables state, dnsmasq, lease files named in UCI, SoC, sensors,
# MediaTek WED, file system sizes of every mount (storage candidates; replay answers statvfs from df)
if have nft; then for c in "nft list tables" "nft list flowtables" "nft list table inet jiospidown" "nft list set inet jiospidown blocked"; do cmd "$OUT" "$c"; done; fi
cmd "$OUT" "pidof dnsmasq"
cpf "$OUT" /proc/device-tree/compatible /sys/class/thermal/thermal_zone*/temp /sys/module/mt7915e/parameters/wed_enable \
  /sys/module/mt7996e/parameters/wed_enable /sys/fs/pstore/dmesg-ramoops-0 /sys/fs/pstore/console-ramoops-0
if have uci; then
  for f in "$(uci -q get dhcp.@dnsmasq[0].leasefile)" "$(uci -q get dhcp.odhcpd.leasefile)"; do [ -n "$f" ] && cpf "$OUT" "$f"; done
fi
awk 'BEGIN { print "/"; seen["/"]=1 } !seen[$2]++ { print $2 }' /proc/mounts | while read -r m; do
  case "$m" in /proc*|/sys*|/dev*) ;; *) cmd "$OUT" "df -k $m" ;; esac
done

# Airtel settings service: GET only (the same read the SSH guard does every 30 min)
if have ccctest; then
  printf 'RDMNAME config;\nREQUEST;\nSEL InternetGatewayDevice.DeviceInfo;\nGET SoftwareVersion;\nSEL InternetGatewayDevice.X_5067F0_RemoteMGMT.SSH;\nGET Type;\nGET Interface;\nGET Port;\nSEND;\n' > "$OUT/guard.ccc"
  ccctest -f "$OUT/guard.ccc" > "$OUT/cmd/ccctest_-f_RUN_guard.ccc" 2>&1; rm -f "$OUT/guard.ccc"
fi
# rc.local: block markers only (the unlock block may hold credentials)
[ -r /etc/rc.local ] && grep -nE '^# (BEGIN|END)_|^exit 0' /etc/rc.local > "$OUT/rc.local.markers" 2>/dev/null

# answers to the open questions in plan section 1
{
  echo "== which"; for b in uci ubus ucode nft iptables ip6tables conntrack tcpdump iw iwinfo uhttpd tcpsvd lua uclient-fetch curl wget openssl; do printf '%s: %s\n' "$b" "$(which_ $b || echo -)"; done
  # shell tools the jiospidown scripts might use (busybox builds differ a lot)
  echo "== tools"; for b in sort dirname basename du readlink mktemp md5sum sha256sum cmp tar gzip nohup setsid timeout killall pidof flock logger nice tail tr wc cut sed awk; do printf '%s: %s\n' "$b" "$(which_ $b || echo -)"; done
  # applets = the links to busybox (OpenWrt's busybox has no --list and no help text)
  echo "== busybox applets"; for d in /bin /sbin /usr/bin /usr/sbin; do ls -l "$d" 2>/dev/null; done | awk '/-> .*busybox$/ { printf "%s ", $(NF-2) } END { print "" }'
  echo "== shell builtins"; for b in command type; do if ( eval "$b true" ) >/dev/null 2>&1; then echo "$b: yes"; else echo "$b: no"; fi; done
  echo "== /etc/config"; ls -la /etc/config 2>&1
  echo "== iw dev"; iw dev 2>&1
  echo "== ubus list"; ubus list 2>&1 | head -80
  echo "== lua modules"; lua -e 'for _, m in ipairs({"nixio","luci.jsonc","ubus","uci","iwinfo"}) do print(m, (pcall(require, m))) end' 2>&1
  echo "== mounts"; cat /proc/mounts
  echo "== flow offload"; ls /proc/fc 2>/dev/null; cat /sys/module/mtk_wed/parameters/* 2>/dev/null
} > "$OUT/unknowns.txt" 2>&1

# second sample of the counters, 2 s later, so replay has traffic to show
sleep 2
cpf "$OUT/frames/2" /proc/net/dev /proc/stat /proc/net/nf_conntrack
for i in $WIFS; do cmd "$OUT/frames/2" "iw dev $i station dump"; done
echo "captured to $OUT. Redact before committing: lua dev/redact-fixture.lua <raw> <out>"
