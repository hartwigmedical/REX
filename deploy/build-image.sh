#!/usr/bin/env bash
# Builds REX Web's image and pushes it to the project's Artifact Registry, for
# the VM create-vm.sh makes to pull. Pushing changes a Google Cloud project, so
# this is for a person to run.
#
#   PROJECT=... REGION=... deploy/build-image.sh                         for the Arm (T2A) VM, native on an Apple silicon Mac
#   PROJECT=... REGION=... PLATFORM=linux/amd64 deploy/build-image.sh    for an x86 (n2) VM
set -euo pipefail
: "${PROJECT:?the Google Cloud project}"
: "${REGION:?the region of the project's Artifact Registry, the VM's zone without its letter}"
REPOSITORY=${REPOSITORY:-rex}
PLATFORM=${PLATFORM:-linux/arm64}
root=$(cd "$(dirname "$0")/.." && pwd)
TAG=${TAG:-$(git -C "$root" rev-parse --short HEAD)}
IMAGE="$REGION-docker.pkg.dev/$PROJECT/$REPOSITORY/rex-web:$TAG"

gcloud artifacts repositories describe "$REPOSITORY" --project "$PROJECT" --location "$REGION" >/dev/null 2>&1 \
  || gcloud artifacts repositories create "$REPOSITORY" --project "$PROJECT" --location "$REGION" \
       --repository-format docker --description "REX Web"
gcloud auth configure-docker "$REGION-docker.pkg.dev" --quiet
docker buildx build --platform "$PLATFORM" -t "$IMAGE" --push "$root"
echo "$IMAGE"
