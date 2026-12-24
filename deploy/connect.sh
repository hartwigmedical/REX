#!/usr/bin/env bash
# An IAP tunnel to REX Web on a site's VM: REX Web answers on 5173 there, and on the site's LOCAL_PORT on this
# computer. A tunnel to another app on that VM can carry it as well, as one more -L. The site's names and IDs come from
# its site file, through deploy/site.sh.
set -euo pipefail
if [[ $# -ne 1 ]]; then
    echo "Usage: deploy/connect.sh SITE, with REX_WEB_SITE set to the private folder of site files" >&2
    exit 1
fi
. "$(cd "$(dirname "$0")" && pwd)/site.sh"
load_site "$1"
if [[ ! "$LOCAL_PORT" =~ ^[0-9]+$ || "$LOCAL_PORT" -lt 1 || "$LOCAL_PORT" -gt 65535 ]]; then
    echo "LOCAL_PORT must be between 1 and 65535." >&2
    exit 1
fi
echo "Open REX Web at http://$HOST:$LOCAL_PORT/ after the tunnel connects."
exec gcloud compute ssh "$VM" --project "$PROJECT" --zone "$ZONE" --tunnel-through-iap -- \
    -N -L "127.0.0.1:$LOCAL_PORT:127.0.0.1:5173" -o ExitOnForwardFailure=yes -o ServerAliveInterval=30
