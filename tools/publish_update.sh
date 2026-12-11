#!/bin/zsh
# Publishes the REX PROD that tools/release_prod.sh built as a Sparkle update.
# Run by a person, with the update key in their Keychain (made once with
# .build/artifacts/sparkle/Sparkle/bin/generate_keys), into the folder that is
# served at the feed's address, which is then uploaded there:
#
#   REX_UPDATE_FEED=https://<host>/rex/appcast.xml REX_UPDATE_KEY=<public key> \
#       tools/release_prod.sh
#   tools/publish_update.sh <folder served at https://<host>/rex/>
#
# Nothing here reaches the network: uploading the folder is a separate step.
set -euo pipefail
root=${0:A:h:h}
app="/Applications/REX PROD.app"
out=${1:?name the folder served at the feed's address}
bin="$root/.build/artifacts/sparkle/Sparkle/bin"
plist="$app/Contents/Info.plist"

[[ -d $app ]] || { print "No $app: run tools/release_prod.sh first."; exit 1 }
/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$plist" >/dev/null 2>&1 || {
  print "This REX PROD names no update feed: build it with REX_UPDATE_FEED and REX_UPDATE_KEY set."
  exit 1
}
[[ -x $bin/generate_appcast ]] || { print "Sparkle's tools are missing: run swift package resolve."; exit 1 }

version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
mkdir -p "$out"
ditto -c -k --sequesterRsrc --keepParent "$app" "$out/REX-PROD-$version.zip"
# Signs each archive with the key in the Keychain and writes appcast.xml beside them.
"$bin/generate_appcast" "$out"
print "==> $out holds REX PROD $version and its appcast.xml: upload it to where the feed is served."
