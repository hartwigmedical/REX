#!/usr/bin/env bash
# Packs REX Web, as deploy/package.sh does, copies it to a site's VM through the IAP tunnel, and says what to run there.
# It copies a file to the VM, so it is for a person to run. The site's names and IDs come from its site file, through
# deploy/site.sh.
set -euo pipefail
if [[ $# -ne 1 ]]; then
    echo "Usage: deploy/ship.sh SITE, with REX_WEB_SITE set to the private folder of site files" >&2
    exit 1
fi
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/site.sh"
load_site "$1"
archive="$(mktemp -d)/rex-web.tar.gz"
"$here/package.sh" "$archive"
gcloud compute scp "$archive" "$VM:/tmp/rex-web.tar.gz" --project "$PROJECT" --zone "$ZONE" --tunnel-through-iap
cat <<STEPS
Copied. On the VM:
  gcloud compute ssh $VM --project $PROJECT --zone $ZONE --tunnel-through-iap
  rm -rf /tmp/rex-web-package && mkdir -p /tmp/rex-web-package && tar -xzf /tmp/rex-web.tar.gz -C /tmp/rex-web-package
  cd /tmp/rex-web-package && sudo ./deploy/install.sh $HOST
STEPS
