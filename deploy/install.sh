#!/usr/bin/env bash
# Builds REX Web's image on the VM and runs it there, beside whatever else the VM runs: bound to 127.0.0.1 and reached
# through each person's IAP tunnel, which carries the tokens people paste. HOST is the name browsers reach it by through
# the tunnel, a *.localhost one: the site file's HOST, which deploy/ship.sh prints. Run from the extracted package with
# sudo; run again from a newer package to update. /etc/rex-web/rex-web.env is written once and kept, its HOST with it.
set -euo pipefail

if [[ "$(uname -s)" != Linux || "$EUID" != 0 || $# -gt 1 ]]; then
    echo "Run on the Linux VM with sudo: deploy/install.sh [HOST=127.0.0.1]" >&2
    exit 1
fi
host="${1:-127.0.0.1}"
if [[ ! "$host" =~ ^[a-z0-9.-]+$ ]]; then
    echo "HOST is a name or address, such as rex.localhost." >&2
    exit 1
fi
for command in docker systemctl curl; do
    command -v "$command" >/dev/null || { echo "Missing prerequisite: $command" >&2; exit 1; }
done
source_dir="$(cd "$(dirname "$0")/.." && pwd)"

docker build -t rex-web:local "$source_dir"
install -d -m 0750 /etc/rex-web
if [[ ! -f /etc/rex-web/rex-web.env ]]; then
    install -m 0640 /dev/null /etc/rex-web/rex-web.env
    cat > /etc/rex-web/rex-web.env <<SETTINGS
# REX Web's settings, read by rex-web.service. No credentials: each person gives their own Google token.
REX_IMAGE=rex-web:local
# The name browsers reach it by through the tunnel, on whichever local port the tunnel gives it.
REX_HOST=$host
# Shared resources, never patient data: the genes desktop REX carries, REX.app's Genes. One build's folder is named, and a
# BAM of the other build gets its genes from the one beside it. The GRCh38 reference streams from oncoanalyser's public
# copy, REX Web's own default when REX_WEB_REFERENCE is empty.
REX_RESOURCES=/opt/rex-resources
REX_ENSEMBL_DIR=/data/resources/genes/38
REX_DRIVER_PANEL=/data/resources/genes/38/DriverGenePanel.38.tsv
# Sessions at once on a VM it shares, and the minutes without a request after which one ends.
REX_MAX_SESSIONS=10
REX_IDLE_MINUTES=30
# Memory for the sessions' folders, exports included.
REX_TMP_SIZE=8g
SETTINGS
fi
install -d -m 0755 /opt/rex-resources /opt/rex-resources/genes
install -m 0644 "$source_dir/deploy/rex-web.service" /etc/systemd/system/rex-web.service
systemctl daemon-reload
systemctl enable rex-web.service
systemctl restart rex-web.service
# Asked by the name it answers to: any other is refused.
host="$(sed -n 's/^REX_HOST=//p' /etc/rex-web/rex-web.env)"
curl --fail --silent --retry 30 --retry-connrefused --retry-delay 1 --output /dev/null -H "Host: $host:5173" http://127.0.0.1:5173/
echo "REX Web is running on 127.0.0.1:5173, answering to $host."
