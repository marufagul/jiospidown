#!/bin/sh
# Pick the next release version, for .github/workflows/release.yml.
#   dev/next-version.sh            print it; write packaging/VERSION, the version in the install
#                                  docs and a CHANGELOG section when they need it
#   dev/next-version.sh --commit   the same, then commit "Release X.Y.Z [skip ci]" if anything changed
# packaging/VERSION when its tag is free (bump it by hand for a minor or major release), otherwise
# the next patch. The CHANGELOG section lists what reached main since the last tag (PR titles for
# merges, subjects for direct commits) unless the file already has one for that version.
set -eu
cd "$(dirname "$0")/.."
prev=$(git tag --list 'v[0-9]*.[0-9]*.[0-9]*' --sort=-v:refname | head -n 1)
V=$(tr -d ' \n' < packaging/VERSION)
if git rev-parse -q --verify "refs/tags/v$V" >/dev/null; then
  old=$V
  V=$(echo "$old" | awk -F. '{printf "%d.%d.%d", $1, $2, $3 + 1}')
  echo "$V" > packaging/VERSION
  sed -i "s/jiospidown\([-_]\)$old\([-_]\)/jiospidown\1$V\2/g" README.md docs/airtel.md
  sed -i "s/placeholder: $old-r1/placeholder: $V-r1/" .github/ISSUE_TEMPLATE/router-report.yml
fi
if ! grep -q "^## $V" CHANGELOG.md; then
  t=$(mktemp -d)
  git log --first-parent --format='%H %P' "${prev:+$prev..}HEAD" | while read -r c _ p2; do
    if [ -n "$p2" ]; then git log -1 --format=%b "$c" | sed -n '/./{p;q}'; else git log -1 --format=%s "$c"; fi
  done | grep -v -e '^Release ' -e '^$' | sed 's/^/- /' > "$t/notes" || true
  [ -s "$t/notes" ] || echo "- Small fixes." > "$t/notes"
  awk -v v="$V" 'NR == FNR {n = n $0 "\n"; next} !done && /^## /{printf "## %s\n\n%s\n", v, n; done = 1} {print}' \
    "$t/notes" CHANGELOG.md > "$t/CHANGELOG.md"
  mv "$t/CHANGELOG.md" CHANGELOG.md
  rm -rf "$t"
fi
if [ "${1:-}" = --commit ] && [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  git commit -qam "Release $V [skip ci]"
fi
echo "$V"
