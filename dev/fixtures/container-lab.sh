#!/bin/sh
# Real fixtures for the phase 5 probes from the OpenWrt test images: boot an image with procd as
# init (NET_ADMIN, so netifd and fw4 can work), build a small router with lab-setup.sh, run the
# read-only dev/capture-fixtures.sh inside it, redact, and write
# tests/fixtures/generic/container-<version>/. Also prints what every phase 5 probe returns on
# the live container (dev/probe-dump.lua, written to $LAB_DUMP or /tmp). Local Docker only; never touches a router.
#   dev/fixtures/container-lab.sh                 both images
#   dev/fixtures/container-lab.sh 25.12.6
set -u
cd "$(dirname "$0")/../.."
for ver in ${*:-25.12.6 24.10.4}; do
  img=jiospidown-test:$ver; name=jiospidown-lab-$ver
  plat=""; case $ver in 24.10*) plat="--platform linux/aarch64_generic" ;; esac
  docker rm -f "$name" >/dev/null 2>&1
  # shellcheck disable=SC2086
  docker run -d $plat --name "$name" --cap-add NET_ADMIN --cap-add NET_RAW -v "$PWD":/src:ro "$img" /sbin/init >/dev/null || exit 1
  sleep 8
  docker exec "$name" sh /src/dev/fixtures/lab-setup.sh
  docker exec "$name" sh -c 'rm -rf /tmp/cap /tmp/red; sh /src/dev/capture-fixtures.sh /tmp/cap >/dev/null && lua /src/dev/redact-fixture.lua /tmp/cap /tmp/red'
  # what the probes see on the live container (for a look; not a fixture)
  docker exec "$name" lua /src/dev/probe-dump.lua > "${LAB_DUMP:-/tmp}/jiospidown-lab-$ver.json" 2>&1
  rm -rf "tests/fixtures/generic/container-$ver"
  docker cp "$name:/tmp/red" "tests/fixtures/generic/container-$ver" >/dev/null
  docker rm -f "$name" >/dev/null
  echo "wrote tests/fixtures/generic/container-$ver"
done
