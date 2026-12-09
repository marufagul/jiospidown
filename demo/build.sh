#!/bin/sh
# Copies the mock (dev/mock*.py, dev/fixture.json) and the dashboard (router/www) into this Worker,
# then deploys it with pywrangler. ./build.sh dev runs it locally instead.
set -eu
cd "$(dirname "$0")"
rm -rf public src/mock*.py src/fixture_data.py
cp -R ../router/www public
cp ../dev/mock.py ../dev/mock_*.py src/
# a Python Worker has no files beside its modules: the fixture becomes a module
python3 -c 'import json,sys; print("TEXT = " + repr(json.dumps(json.load(open(sys.argv[1])))))' ../dev/fixture.json > src/fixture_data.py
sed -i.bak "s|json.load(open(os.path.join(HERE, 'fixture.json')))|json.loads(__import__('fixture_data').TEXT)|" src/mock.py && rm src/mock.py.bak
grep -q fixture_data src/mock.py || { echo 'build.sh: dev/mock.py no longer loads fixture.json the expected way' >&2; exit 1; }
if [ "${1:-}" = dev ]; then exec uv run pywrangler dev; fi
uv run pywrangler deploy
