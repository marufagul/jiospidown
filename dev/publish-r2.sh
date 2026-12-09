#!/bin/sh
# Put one release's files on https://raw.githubusercontent.com/marufagul/jiospidown/dist (a Cloudflare R2 bucket), where install.sh
# downloads them from first; the GitHub release and the "dist" branch stay as the second source.
#   dev/publish-r2.sh <release dir> <version>            v<version>/<file> for every release file
#   dev/publish-r2.sh <release dir> <version> --latest   the same, then /install.sh and, last,
#                                                        /latest/VERSION: the switch to this release
# A version's files never change once they are there, so an install of a pinned version, or one
# that started before the switch, always finds what its SHA256SUMS lists.
# Needs the cf CLI (npm install --global cf), signed in, or CLOUDFLARE_API_TOKEN (R2 write on the
# bucket) and CLOUDFLARE_ACCOUNT_ID in the environment, as .github/workflows/release.yml has them.
set -eu
DIR=${1:?usage: publish-r2.sh <release dir> <version> [--latest]}
V=${2:?usage: publish-r2.sh <release dir> <version> [--latest]}
LATEST=0; [ "${3:-}" = --latest ] && LATEST=1
BUCKET=${JIOSPIDOWN_R2_BUCKET:-jiospidown-dist}
SITE=${JIOSPIDOWN_R2_SITE:-https://raw.githubusercontent.com/marufagul/jiospidown/dist}
echo "$V" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || { echo "publish-r2: version must be X.Y.Z, not $V" >&2; exit 1; }
[ -s "$DIR/SHA256SUMS" ] || { echo "publish-r2: no SHA256SUMS in $DIR" >&2; exit 1; }

# put FILE KEY: upload, with a type a browser shows for the text files
put() {
  case "$2" in *.sh|*SHA256SUMS|*VERSION|*.sha256) type=text/plain ;; *.html) type=text/html ;; *) type=application/octet-stream ;; esac
  cf r2 buckets objects upload "$2" --bucket-name "$BUCKET" --content-type "$type" --file "$1" >/dev/null
  echo "  $2"
}
# served KEY FILE: what the site answers for KEY is FILE (a new host name or object takes a moment)
served() {
  n=0
  while [ $n -lt 6 ]; do
    n=$((n + 1))
    if curl -fsS --max-time 60 -o "$tmp/got" "$SITE/$1" 2>/dev/null && cmp -s "$tmp/got" "$2"; then return 0; fi
    sleep 5
  done
  echo "publish-r2: $SITE/$1 does not serve what was uploaded" >&2; return 1
}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

echo "== $SITE/v$V/ (bucket $BUCKET)"
for f in "$DIR"/*.apk "$DIR"/*.ipk "$DIR"/*.tgz "$DIR"/install.sh "$DIR"/geo.bin "$DIR"/geo.bin.sha256 "$DIR"/SHA256SUMS; do
  [ -f "$f" ] || continue
  put "$f" "v$V/${f##*/}"
done
served "v$V/SHA256SUMS" "$DIR/SHA256SUMS"
if [ $LATEST = 1 ]; then
  echo "== latest"
  [ -f "$DIR/install.sh" ] && put "$DIR/install.sh" install.sh
  printf '<!doctype html><meta charset="utf-8"><title>jiospidown downloads</title><p>Release files for <a href="https://github.com/marufagul/jiospidown">jiospidown</a>, a network dashboard that runs on an OpenWrt router. Install: <code>wget -qO- %s/install.sh | sh</code> (<a href="https://github.com/marufagul/jiospidown#install">what it does</a>). Latest: <a href="latest/VERSION">%s</a>.</p>\n' "$SITE" "$V" > "$tmp/index.html"
  put "$tmp/index.html" index.html
  echo "$V" > "$tmp/VERSION"
  put "$tmp/VERSION" latest/VERSION
  served latest/VERSION "$tmp/VERSION"
fi
if [ $LATEST = 1 ]; then echo "published $V, now the latest"; else echo "published $V"; fi
