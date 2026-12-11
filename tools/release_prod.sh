#!/bin/zsh
# Builds REX PROD from a commit, installs it in /Applications and tags the
# commit, so what PROD runs is always a named, reproducible version.
#
#   tools/release_prod.sh               release HEAD as the next patch, v0.2.0 to v0.2.1
#   tools/release_prod.sh --minor       release HEAD as the next minor, v0.2.1 to v0.3.0
#   tools/release_prod.sh --major       release HEAD as the next major, v0.3.0 to v1.0.0
#   tools/release_prod.sh <tag|commit>  install that instead, such as an
#                                       earlier release to roll back to
#   tools/release_prod.sh --list        every release, newest first
#
# PROD is built in a checkout of its own, never from this working tree, so
# edits in progress here cannot end up in it, and a release is exactly the
# commit its tag names. The checkout is kept between releases, so builds after
# the first are incremental. A running PROD is never replaced, since that is
# someone's working session.
set -euo pipefail
root=${0:A:h:h}
cd $root

if [[ ${1:-} == --list ]]; then
  git tag -l 'v[0-9]*' 'prod-*' --sort=-creatordate \
    --format='%(refname:short)  %(creatordate:format:%Y-%m-%d %H:%M)  %(*objectname:short)'
  exit 0
fi

bump=patch
if [[ ${1:-} == --minor || ${1:-} == --major ]]; then
  bump=${1#--}
  shift
fi

ref=${1:-HEAD}
commit=$(git rev-parse --verify --quiet "$ref^{commit}") || { print "No commit called $ref."; exit 1 }
short=$(git rev-parse --short $commit)

if pgrep -f "REX PROD.app/Contents/MacOS/REX" >/dev/null; then
  print "REX PROD is running. Quit it first, then run this again."
  exit 1
fi

# A commit released before keeps its tag, so rolling back names the release
# it returns to. Otherwise the version after the newest: its patch raised, or
# its minor or major with --minor or --major. Until v0.2.0 releases were named
# by date, prod-2026-10-09, and every build said 0.1.0, which numbering
# starts from.
tag=$(git tag -l 'v[0-9]*' 'prod-*' --points-at $commit | head -1)
fresh=0
if [[ -z $tag ]]; then
  latest=$(git tag -l 'v[0-9]*' --sort=-v:refname | head -1)
  latest=${latest#v}
  parts=(${(s:.:)${latest:-0.1.0}})
  case $bump in
    major) tag="v$((parts[1] + 1)).0.0" ;;
    minor) tag="v${parts[1]}.$((parts[2] + 1)).0" ;;
    *) tag="v${parts[1]}.${parts[2]}.$((parts[3] + 1))" ;;
  esac
  fresh=1
fi

tree=${REX_PROD_TREE:-$HOME/Library/Caches/REX/prod-tree}
git worktree prune
if [[ -d $tree/.git || -f $tree/.git ]]; then
  git -C $tree checkout --quiet --detach --force $commit
else
  mkdir -p ${tree:h}
  git worktree add --quiet --detach $tree $commit
fi

print "==> building REX PROD $tag from $short"
(cd $tree && VARIANT=prod PROD_TAG=$tag ./build.sh)
[[ -d "$tree/REX PROD.app" ]] || { print "$short cannot build a PROD app (it predates PROD builds)."; exit 1 }

# Replaced whole: copying over the old bundle would leave behind any file
# the new one no longer has.
rm -rf "/Applications/REX PROD.app"
ditto "$tree/REX PROD.app" "/Applications/REX PROD.app"

if (( fresh )); then
  # The tag message lists what changed since the previous release.
  previous=$(git describe --tags --abbrev=0 --match 'v[0-9]*' --match 'prod-*' "$commit^" 2>/dev/null || true)
  changes=$(git log -n 40 --format='- %s' ${previous:+$previous..}$commit)
  git tag -a $tag $commit -m "REX PROD $tag ($short)" -m "Since ${previous:-the start}:" -m "$changes"
fi
print "==> /Applications/REX PROD.app is $tag ($short)"
