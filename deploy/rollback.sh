#!/bin/bash
# Automated rollback, triggered by the GitHub Actions "deploy" job
# when the post-deploy health check fails.
set -euo pipefail

IMAGE_REPO="ghcr.io/YOUR_GITHUB_USERNAME/zero-trust-cicd"
CONTAINER_NAME="ztapp"
PREVIOUS_TAG_FILE="/opt/deploy/previous_tag.txt"

if [ ! -f "$PREVIOUS_TAG_FILE" ]; then
  echo "No previous known-good tag recorded — cannot roll back automatically."
  exit 1
fi

PREVIOUS_TAG=$(cat "$PREVIOUS_TAG_FILE")
echo "== Rolling back to previous known-good image: ${PREVIOUS_TAG} =="

docker stop "$CONTAINER_NAME" 2>/dev/null || true
docker rm "$CONTAINER_NAME" 2>/dev/null || true

docker run -d \
  --name "$CONTAINER_NAME" \
  --restart unless-stopped \
  --read-only \
  --tmpfs /tmp \
  --cap-drop ALL \
  --security-opt no-new-privileges \
  -p 8080:8080 \
  "${IMAGE_REPO}:${PREVIOUS_TAG}"

echo "$PREVIOUS_TAG" > /opt/deploy/current_tag.txt
echo "== Rollback complete. Running: ${PREVIOUS_TAG} =="
