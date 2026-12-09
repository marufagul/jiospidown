#!/bin/sh
# Push queued batches (oldest first) to Turso or a self-hosted libSQL server (POST /v2/pipeline).
# Uses openssl s_client because some vendor firmware has a broken curl; plain http:// (a server
# on your own network) goes through nc. One run per sink at a time.
#   turso-send.sh                                    the sink "turso" from <data>/turso.env:
#                                                    queue <run>/q, status <run>/sent.ok|sent.err
#   turso-send.sh <queue dir> <token file> <url> <sink id> <layout file>   any libsql sink
#                                                    (lib/jiospidown/sync/sink_libsql.lua); status
#                                                    <run>/sent-<id>.ok|.err. The token file is a
#                                                    bare token or an env file with TURSO_TOKEN=.
# Paths: JIOSPIDOWN_DATA / JIOSPIDOWN_RUN when set (jiospidownd passes them when not the defaults).
# the bundle dir from $0 (no dirname: minimal vendor busybox builds lack it)
case $0 in */*) H=${0%/*} ;; *) H=. ;; esac
B=${JIOSPIDOWN_BASE:-$(cd "$H" && pwd)}; D=${JIOSPIDOWN_DATA:-$B/data}; RUN=${JIOSPIDOWN_RUN:-/tmp/jiospidown}
if [ $# -ge 5 ]; then
  Q=$1; LAYOUT=$5; TURSO_URL=$3; ST=$RUN/sent-$4; L=$RUN/send-$4.lock
  [ -f "$2" ] || { echo "$(date +%s) no token file" > $ST.err; exit 0; }
  TURSO_TOKEN=$(sed -n "s/^TURSO_TOKEN=[\"']\{0,1\}\([^\"']*\).*/\1/p" "$2" | head -n 1)
  [ -n "$TURSO_TOKEN" ] || TURSO_TOKEN=$(head -n 1 "$2" | tr -d ' \r\n')
  OK=$ST.ok; ERR=$ST.err
else
  Q=$RUN/q; L=$RUN/send.lock; LAYOUT=$D/turso.layout; OK=$RUN/sent.ok; ERR=$RUN/sent.err
  [ -f $D/turso.env ] || exit 0
  . $D/turso.env
fi
if [ -f $L ] && kill -0 "$(cat $L)" 2>/dev/null; then exit 0; fi
echo $$ > $L
case $TURSO_URL in
  http://*) HP=${TURSO_URL#http://}; HP=${HP%%/*}; H=${HP%%:*}; P=${HP#*:}; [ "$P" = "$HP" ] && P=80 ;;
  *) HP=${TURSO_URL#https://}; HP=${HP#libsql://}; HP=${HP%%/*}; H=${HP%%:*}; P=${HP#*:}; [ "$P" = "$HP" ] && P=443 ;;
esac
mkdir -p $Q/bad
for f in $(ls $Q/*.json 2>/dev/null); do
  N=$(wc -c < "$f")
  case $TURSO_URL in
    http://*)
      R=$( { printf 'POST /v2/pipeline HTTP/1.1\r\nHost: %s\r\nAuthorization: Bearer %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n' "$HP" "$TURSO_TOKEN" "$N"; cat "$f"; } |
           nc "$H" "$P" 2>/dev/null | head -c 65536) ;;
    *)
      R=$( { printf 'POST /v2/pipeline HTTP/1.1\r\nHost: %s\r\nAuthorization: Bearer %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n' "$HP" "$TURSO_TOKEN" "$N"; cat "$f"; } |
           openssl s_client -quiet -connect "$H:$P" -servername "$H" -verify_hostname "$H" -CAfile /etc/ssl/certs/ca-certificates.crt -verify_return_error 2>/dev/null | head -c 65536) ;;
  esac
  case "$R" in
    "HTTP/1."?" 200"*)
      if echo "$R" | grep -q '"type":"error"'; then
        # the database moved to table layout 2 (`jiospidown sync upgrade` on another router): write
        # layout 2 from now on (the collector rewrites what is still queued at its next save).
        # A day-summary batch (*d.json) is only INSERT OR REPLACE, so it is kept and sent again.
        if [ "$(cat $LAYOUT 2>/dev/null)" != 2 ] && echo "$R" | grep -q -e 'ON CONFLICT clause' -e 'NOT NULL constraint failed: [a-z]*\.router'; then
          echo 2 > $LAYOUT
          logger -t jiospidown "the cloud database uses table layout 2; switching"
          case "$f" in *d.json) break ;; esac
        fi
        mv "$f" $Q/bad/; ls -t $Q/bad/* 2>/dev/null | tail -n +6 | while read -r x; do rm -f "$x"; done
        logger -t jiospidown "turso rejected a batch: $(echo "$R" | grep -o '"message":"[^"]*"' | head -1)"
      else rm -f "$f" $ERR; date +%s > $OK; fi ;;
    *) echo "$(date +%s) $(echo "$R" | head -1)" > $ERR; break ;;
  esac
done
rm -f $L
