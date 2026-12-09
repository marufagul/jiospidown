#!/bin/sh
# Prepare a release, as a dry run: check, build and collect everything a GitHub release needs into
# dist/release/<version>/, then PRINT the tag and upload commands for a maintainer to run. This
# script never creates a tag, pushes, or talks to GitHub; there is no option that makes it.
#
#   dev/release.sh                 checks + tests + package builds + smoke tests + artifacts
#   dev/release.sh --quick         reuse dist/packages/ as built, skip tests and smoke tests
#   dev/release.sh --prebuilt      reuse dist/packages/ as built and skip dev/test.sh; smoke
#                                  tests still run
#   dev/release.sh --artifacts     checks and artifacts only, from dist/packages/ as built: the
#                                  release workflow runs the tests, the package builds and every
#                                  smoke test in their own jobs, side by side
#
# Output: dist/release/<version>/{jiospidown-*.apk, jiospidown_*.ipk, luci-app-jiospidown*,
# jiospidown-<version>-generic.tgz, install.sh (a copy of the one-command installer), geo.bin +
# geo.bin.sha256, SHA256SUMS, NOTES.md}.
set -eu
cd "$(dirname "$0")/.."
QUICK=0; PREBUILT=0; SMOKE=1
case "${1:-}" in --quick) QUICK=1; SMOKE=0 ;; --prebuilt) PREBUILT=1 ;; --artifacts) PREBUILT=1; SMOKE=0 ;; esac
V=$(cat packaging/VERSION)
TAG="v$V"
OUT="dist/release/$V"
fails=0
mkdir -p dist
say() { printf '%s\n' "$*"; }
bad() { say "  FAIL  $*"; fails=$((fails + 1)); }
ok() { say "  ok    $*"; }

say "== jiospidown $V (tag $TAG), dry run"

say "== checks"
echo "$V" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' && ok "version $V is x.y.z" || bad "packaging/VERSION is not x.y.z: $V"
grep -q "^## $V" CHANGELOG.md && ok "CHANGELOG.md has a $V section" || bad "CHANGELOG.md has no '## $V' section"
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then bad "tag $TAG already exists"; else ok "tag $TAG is free"; fi
if [ -z "$(git status --porcelain --untracked-files=no)" ]; then ok "working tree clean ($(git rev-parse --short HEAD) on $(git rev-parse --abbrev-ref HEAD))"
else bad "uncommitted changes (a release is built from a commit)"; fi
sh dev/check-names.sh >/dev/null 2>&1 && ok "dev/check-names.sh" || bad "dev/check-names.sh (run it to see why)"
docker image inspect jiospidown-test:25.12.6 >/dev/null 2>&1 || JIOSPIDOWN_IMAGES=jiospidown-test:25.12.6 sh dev/test.sh nothing-matches >/dev/null 2>&1 || true
docker run --rm -v "$PWD":/src:ro -w /src jiospidown-test:25.12.6 lua dev/gen-hardware.lua --check >/dev/null 2>&1 \
  && ok "docs/hardware.md matches the profiles" || bad "docs/hardware.md is stale: lua dev/gen-hardware.lua"
for f in worker/wrangler.jsonc worker/cloudflare.config.ts; do
  grep -qE '[0-9a-fA-F]{32,}|account_id' "$f" && bad "$f holds an id or token" || ok "$f has example values only"
done

if [ $QUICK = 0 ] && [ $PREBUILT = 0 ]; then
  say "== tests (dev/test.sh)"
  if sh dev/test.sh >"dist/release-tests.log" 2>&1; then ok "dev/test.sh ($(grep -c 'passed' dist/release-tests.log) suites)"
  else bad "dev/test.sh: see dist/release-tests.log"; grep -A2 'FAIL' dist/release-tests.log | head -n 60 | sed 's/^/        /'; fi
  say "== packages (dev/build-packages.sh)"
  sh dev/build-packages.sh || bad "package build"
fi
if [ $SMOKE = 1 ]; then
  say "== smoke tests (dev/smoke-packages.sh --tarball)"
  sh dev/smoke-packages.sh --tarball || bad "smoke tests"
fi

say "== artifacts in $OUT"
rm -rf "$OUT"; mkdir -p "$OUT"
for f in dist/packages/25.12/*.apk dist/packages/24.10/*.ipk; do
  [ -f "$f" ] || continue
  case "$(basename "$f")" in *"$V"*) cp "$f" "$OUT/" ;; *) bad "$f is not version $V (rebuild)";; esac
done
for p in jiospidown luci-app-jiospidown; do
  ls "$OUT"/"$p"[-_]"$V"-r*.apk >/dev/null 2>&1 || bad "no $p .apk for $V"
  ls "$OUT"/"$p"_"$V"-r*_all.ipk >/dev/null 2>&1 || bad "no $p .ipk for $V"
done
./build.sh generic-tarball >/dev/null 2>&1 && cp dist/jiospidown.tgz "$OUT/jiospidown-$V-generic.tgz" || bad "generic tarball"
for t in "$OUT"/*.tgz; do
  tar tzf "$t" | grep -qE '(^|/)(data/key|.*\.env|setup-token)$' && bad "$(basename "$t") contains a secret file" || true
done
cp install.sh "$OUT/install.sh" && chmod 755 "$OUT/install.sh" && sh -n "$OUT/install.sh" || bad "install.sh"
if [ -s router/geo.bin ]; then
  cp router/geo.bin "$OUT/geo.bin" && ( cd "$OUT" && sha256sum geo.bin > geo.bin.sha256 ) || bad "geo.bin"
elif [ $QUICK = 0 ]; then
  bad "router/geo.bin is missing: the bundles would ship without the data map, and releases/latest would lose geo.bin"
else
  say "  note  router/geo.bin is missing: no geo.bin in this release, and the bundles go without it"
fi
awk -v v="$V" '$0 ~ "^## " v {on=1; next} on && /^## /{exit} on' CHANGELOG.md > "$OUT/NOTES.md"
( cd "$OUT" && sha256sum -- *.apk *.ipk *.tgz install.sh > SHA256SUMS 2>/dev/null || shasum -a 256 -- *.apk *.ipk *.tgz install.sh > SHA256SUMS )
if [ $SMOKE = 1 ]; then
  say "== the one-command installer (dev/openwrt-test/smoke-get.sh)"
  for img in jiospidown-test:25.12.6 jiospidown-test:24.10.4; do
    plat=; case $img in *24.10*) plat="--platform linux/aarch64_generic" ;; esac
    log=dist/release-get-${img#*:}.log
    # shellcheck disable=SC2086
    if docker run --rm --init $plat -v "$PWD":/src:ro "$img" sh /src/dev/openwrt-test/smoke-get.sh "/src/$OUT" > "$log" 2>&1
    then ok "install.sh in $img ($(tail -n 1 "$log"))"; else bad "install.sh in $img: see $log"; grep FAIL "$log" | sed 's/^/        /'; fi
  done
fi
ls -l "$OUT" | awk 'NR > 1 {printf "  %-48s %8d bytes\n", $NF, $5}'

say ""
if [ $fails -gt 0 ]; then say "release $V: $fails check(s) failed; fix them before tagging."; exit 1; fi
say "release $V is ready. Nothing was tagged or uploaded. A maintainer runs (or the Release workflow does):"
say ""
say "  git tag -a $TAG -m 'jiospidown $V (preview)' $(git rev-parse --short HEAD)"
say "  git push origin $TAG"
say "  gh release create $TAG --latest --title 'jiospidown $V' --notes-file $OUT/NOTES.md \\"
say "    $OUT/*.apk $OUT/*.ipk $OUT/*.tgz $OUT/install.sh $OUT/geo.bin* $OUT/SHA256SUMS"
say "  (not --prerelease: install.sh and geo.bin are fetched through releases/latest)"
