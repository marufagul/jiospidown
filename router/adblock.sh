#!/bin/sh
# jiospidown ad blocker: blocks ad and malware domains for every device by having
# dnsmasq answer them with 0.0.0.0 (IPv4) and :: (IPv6).
# List: StevenBlack Unified hosts (ads + malware), ~80k domains, refreshed daily.
# dnsmasq reads $ACT through addn-hosts and re-reads it on SIGHUP, so turning
# it on/off or updating never restarts DNS (a reload is ~1 s of dnsmasq CPU).
# usage: adblock.sh on | off | apply | update
# the bundle dir from $0 (no dirname: minimal vendor busybox builds lack it)
case $0 in */*) H=${0%/*} ;; *) H=. ;; esac
B=${JIOSPIDOWN_BASE:-$(cd "$H" && pwd)}; D=${JIOSPIDOWN_DATA:-$B/data}; R=${JIOSPIDOWN_RUN:-/tmp/jiospidown}
URL=https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts
LIST=$D/adblock.list     # last good download, one domain per line (flash)
ALLOW=$D/adblock.allow   # domains you unblocked, one per line
ACT=$R/adblock.hosts     # what dnsmasq reads; empty when off
ST=$R/adblock.status
LOCK=$R/adblock.lock
mkdir -p $R $D

st() {  # st <busy 0|1> <message>
  printf 'count=%s\nupdated=%s\nbusy=%s\nmsg=%s\n' "$(cat $R/adblock.count 2>/dev/null || echo 0)" \
    "$(cat $D/adblock.updated 2>/dev/null)" "$1" "$2" > $ST.tmp && mv -f $ST.tmp $ST
}
hup() { [ -n "$JIOSPIDOWN_NOHUP" ] && return; for p in $(pidof dnsmasq); do kill -HUP $p; done; }

apply() {
  if [ -f $D/adblock.on ] && [ -s $LIST ]; then
    { echo '#'; cat $ALLOW 2>/dev/null; } > $R/adblock.allow.tmp
    awk -v cnt=$R/adblock.count 'NR==FNR { a[$1] = 1; next }
         !($1 in a) { print "0.0.0.0 " $1; print ":: " $1; n++ }
         END { print n + 0 > cnt }' $R/adblock.allow.tmp $LIST > $ACT.tmp
    rm -f $R/adblock.allow.tmp
    # Preserve the existing inode when overwriting so OpenWrt ujail bind-mounts stay live across SIGHUP
    if [ -e "$ACT" ]; then
      cat "$ACT.tmp" > "$ACT" && rm -f "$ACT.tmp"
    else
      mv -f "$ACT.tmp" "$ACT"
    fi
    hup
  elif [ -s $ACT ] || [ ! -f $ACT ]; then
    : > $ACT; echo 0 > $R/adblock.count; hup
  fi
  st 0 "${1:-}"
}

update() {
  if [ -f $LOCK ] && kill -0 "$(cat $LOCK)" 2>/dev/null; then return; fi
  echo $$ > $LOCK
  st 1 ""
  dl_ok=0
  if uclient-fetch -q -T 60 -O $R/adblock.dl "$URL" 2>/dev/null; then
    dl_ok=1
  else
    # Retry once after a brief pause in case dnsmasq is reloading or restarting
    sleep 3
    if uclient-fetch -q -T 60 -O $R/adblock.dl "$URL" 2>/dev/null; then
      dl_ok=1
    fi
  fi
  if [ "$dl_ok" = 1 ]; then
    sed -nE 's/^0\.0\.0\.0[[:space:]]+([A-Za-z0-9][A-Za-z0-9._-]*)[[:space:]]*(#.*)?\r?$/\1/p' $R/adblock.dl |
      grep -v '^0\.0\.0\.0$' | tr 'A-Z' 'a-z' > $R/adblock.new
    if [ "$(wc -l < $R/adblock.new)" -gt 10000 ]; then
      mv -f $R/adblock.new $LIST; date +%s > $D/adblock.updated
      rm -f $R/adblock.dl $LOCK; apply ""; return
    fi
  fi
  rm -f $R/adblock.dl $R/adblock.new $LOCK
  logger -t jiospidown "adblock: list download failed"
  apply "Could not download the block list.$([ -s $LIST ] && echo ' Still using the last good copy.')"
}

case "$1" in
  on)  touch $D/adblock.on; if [ -s $LIST ]; then apply ""; else update; fi ;;
  off) rm -f $D/adblock.on; apply "" ;;
  apply) apply "" ;;
  update) update ;;
  *) echo "usage: $0 on|off|apply|update"; exit 1 ;;
esac
