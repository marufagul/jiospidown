#!/bin/sh
# Build demo/site/ for the static GitHub Pages live demo (router/www + mock sample data).
# Does not touch router/www; only enhances demo/site/output so GitHub Pages runs without a backend.
set -eu
cd "$(dirname "$0")"
rm -rf site
cp -R ../router/www site
cp pages-shim.js site/pages-shim.js
python3 gen-demo-data.py site/demo-data.json
python3 -c '
p = "site/index.html"
html = open(p, encoding="utf-8").read()
assert "<script src=\"call.js\"></script>" in html
html = html.replace("<script src=\"call.js\"></script>", "<script src=\"pages-shim.js\"></script>\n<script src=\"call.js\"></script>", 1)
open(p, "w", encoding="utf-8").write(html)
'
cp site/index.html site/404.html
touch site/.nojekyll
echo "built demo/site/ ($(ls -1 site | wc -l) entries)"
