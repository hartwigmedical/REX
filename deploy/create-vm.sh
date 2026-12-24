#!/usr/bin/env bash
# Creates the VM REX Web runs on. It changes a Google Cloud project, so it is
# for a person to run, once IT and security have agreed to REX Web being
# hosted, with each value below set. Nothing in REX runs it.
#
#   PROJECT=... ZONE=... NETWORK=... SUBNET=... SOURCE_RANGES=10.0.0.0/8 deploy/create-vm.sh
set -euo pipefail
: "${PROJECT:?the Google Cloud project}" "${NETWORK:?the VPC network}" "${SUBNET:?the subnet}"
: "${SOURCE_RANGES:?the address ranges inside Hartwig that may reach REX, comma separated}"
: "${ZONE:?the zone, one that offers T2A for an Arm VM}"
NAME=${NAME:-rex-web}
# 16 cores and 64 GB: 20 people at once measured about 150 MB an engine; the rest is the file cache.
# Arm (T2A) by default, chosen 2026-10-21: it runs the arm64 image as tested. ARCH=amd64 for an n2 VM, with the image built for amd64.
ARCH=${ARCH:-arm64}
if [ "$ARCH" = arm64 ]; then
  MACHINE=${MACHINE:-t2a-standard-16}; IMAGE_FAMILY=ubuntu-2404-lts-arm64; SHIELDED=()
else
  MACHINE=${MACHINE:-n2-standard-16}; IMAGE_FAMILY=ubuntu-2404-lts-amd64
  SHIELDED=(--shielded-secure-boot --shielded-vtpm --shielded-integrity-monitoring)
fi
REPOSITORY=${REPOSITORY:-rex}
REGION=${ZONE%-*}
ACCOUNT="${NAME}-vm@${PROJECT}.iam.gserviceaccount.com"
here=$(cd "$(dirname "$0")" && pwd)

# An account for the VM that reads the image and nothing else. With no storage
# roles there is no bucket a session could read as the VM, whatever went wrong.
gcloud iam service-accounts create "${NAME}-vm" --project "$PROJECT" --display-name "REX Web VM, no data access"
gcloud artifacts repositories add-iam-policy-binding "$REPOSITORY" --project "$PROJECT" --location "$REGION" \
  --member "serviceAccount:$ACCOUNT" --role roles/artifactregistry.reader

# No external address; OS Login for whoever looks after it; REX's settings,
# unit and https front in its metadata, for startup.sh.
gcloud compute instances create "$NAME" --project "$PROJECT" --zone "$ZONE" --machine-type "$MACHINE" \
  --network "$NETWORK" --subnet "$SUBNET" --no-address --tags "$NAME" \
  --service-account "$ACCOUNT" --scopes cloud-platform \
  --image-family "$IMAGE_FAMILY" --image-project ubuntu-os-cloud --boot-disk-size 100GB \
  ${SHIELDED[@]+"${SHIELDED[@]}"} \
  --metadata enable-oslogin=TRUE \
  --metadata-from-file "startup-script=$here/startup.sh,rex-web-env=$here/rex-web.env,rex-web-service=$here/rex-web.service,caddyfile=$here/Caddyfile"

# https from inside Hartwig only.
gcloud compute firewall-rules create "${NAME}-https" --project "$PROJECT" --network "$NETWORK" \
  --direction INGRESS --allow tcp:443 --source-ranges "$SOURCE_RANGES" --target-tags "$NAME"
