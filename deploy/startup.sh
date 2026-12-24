#!/usr/bin/env bash
# Runs on the VM at every boot: Docker and Caddy, REX Web's settings, unit and
# https front from the VM's own metadata (create-vm.sh puts them there), then
# the image pulled and REX Web started. Holds no credentials: the VM's account
# can read the image and nothing else, and people give their own tokens.
set -euo pipefail
metadata() { curl -fsS -H 'Metadata-Flavor: Google' "http://metadata.google.internal/computeMetadata/v1/instance/attributes/$1"; }

if ! command -v docker >/dev/null || ! command -v caddy >/dev/null; then
  apt-get update
  apt-get install -y --no-install-recommends docker.io caddy
fi
install -d -m 0750 /etc/rex-web
metadata rex-web-env > /etc/rex-web/rex-web.env
metadata rex-web-service > /etc/systemd/system/rex-web.service
metadata caddyfile > /etc/caddy/Caddyfile
set -a; . /etc/rex-web/rex-web.env; set +a
install -d -m 0755 "$REX_RESOURCES"

# The image's registry, read with the VM's account.
gcloud auth configure-docker "${REX_IMAGE%%/*}" --quiet
docker pull "$REX_IMAGE"

systemctl daemon-reload
systemctl enable --now rex-web.service
systemctl restart rex-web.service caddy
