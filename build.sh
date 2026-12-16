#!/bin/sh
# Cloudflare Pages build: copy only the public website into dist/ (contracts, supabase and docs stay out)
set -e
rm -rf dist && mkdir dist
cp index.html play.html terms.html privacy.html 404.html deploy.html sw.js anims.js trailer.mp4 _headers favicon.ico favicon.svg apple-touch-icon.png site.webmanifest dist/
cp -r img chars icons vendor ads dist/
sed -i "s/__BUILD__/$(date -u +%Y%m%d%H%M%S)/" dist/sw.js
echo "dist ready: $(du -sh dist | cut -f1)"
