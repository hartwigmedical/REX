#!/usr/bin/env bash
# Packs what deploy/install.sh builds REX Web's image from on a site's VM: the engine's sources, the page, the server
# and deploy/, its site files left out. Uncommitted changes go in; files a merge left in conflict would too, so the
# package is refused until they are resolved.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
archive="${1:-/tmp/rex-web.tar.gz}"
if [[ -n "$(git -C "$root" diff --name-only --diff-filter=U)" ]]; then
    echo "Resolve the merge's conflicts first: the package would carry them." >&2
    exit 1
fi
COPYFILE_DISABLE=1 tar --no-xattrs --exclude deploy/sites -czf "$archive" -C "$root" \
    Dockerfile .dockerignore Package.swift Package.resolved Sources Tests \
    WebUI/package.json WebUI/package-lock.json WebUI/tsconfig.json WebUI/server.mjs WebUI/src WebUI/public deploy
echo "Package: $archive"
