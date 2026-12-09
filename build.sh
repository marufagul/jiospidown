#!/bin/sh
# Build dist/jiospidown.tgz, the standalone tarball bundle for OpenWrt routers without package
# installs. OpenWrt packages (.apk, .ipk) are built by dev/build-packages.sh.
#   ./build.sh                      build dist/jiospidown.tgz (generic-tarball)
#   ./build.sh generic-tarball      same
# The bundle's files, modes and places are packaging/manifest (the OpenWrt package uses the same
# file): packaging/stage.sh lays them out, renders the lifecycle scripts for the profile (values in
# packaging/tarball/profiles/<profile>.conf) and versions the pages' scripts and stylesheets.
set -e
cd "$(dirname "$0")"
PROFILE=${1:-generic-tarball}
[ "$PROFILE" = generic ] && PROFILE=generic-tarball
case "$PROFILE" in generic-tarball) ;; *) echo "unknown profile: $PROFILE (generic-tarball)" >&2; exit 1 ;; esac
mkdir -p dist
[ -s router/geo.bin ] || echo "warning: router/geo.bin is missing; the data map will stay empty (see README, Install)" >&2
STAGE=dist/stage
rm -rf $STAGE
sh packaging/stage.sh "$PROFILE" $STAGE
# files owned by root in the archive (root unpacks it on the router; GNU tar here, bsdtar on macOS)
if tar --version 2>/dev/null | grep -q GNU; then OWN="--owner=0 --group=0 --numeric-owner"; else OWN="--uid 0 --gid 0"; fi
# shellcheck disable=SC2086
COPYFILE_DISABLE=1 tar czf dist/jiospidown.tgz $OWN -C $STAGE .
rm -rf $STAGE
ls -l dist/jiospidown.tgz | awk -v p="$PROFILE" '{print "dist/jiospidown.tgz", $5, "bytes (" p ")"}'
