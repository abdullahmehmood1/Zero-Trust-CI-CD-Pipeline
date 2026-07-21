#!/bin/bash
# Runs ON the EC2 instance, invoked remotely by GitHub Actions via
# AWS SSM Send-Command (never SSH, never a shared key).
#
# Usage: sudo bash deploy.sh <git-sha-image-tag>
set -euo pipefail

IMAGE_TAG="$1"
IMAGE_REPO="ghcr.io/YOUR_GITHUB_USERNAME/zero-trust-cicd"
CONTAINER_NAME="ztapp"
STATE_FILE="/opt/deploy/current_tag.txt"

echo "== Fetching short-lived GHCR read token from AWS Secrets Manager =="
# The GHCR credential is a fine-grained PAT with ONLY read:packages scope,
# stored in Secrets Manager. Only this instance's IAM role can read it —
# it is never placed in a Dockerfile, env var checked into git, or GH secret
# that a workflow author could exfiltrate.
GHCR_TOKEN=$(aws secretsmanager get-secret-value \
  --secret-id ghcr-read-only-token \
  --query SecretString --output text --region us-east-1)

echo "$GHCR_TOKEN" | docker login ghcr.io -u YOUR_GITHUB_USERNAME --password-stdin

echo "== Recording current tag for rollback =="
if [ -f "$STATE_FILE" ]; then
  cp "$STATE_FILE" /opt/deploy/previous_tag.txt
fi

echo "== Pulling new image: ${IMAGE_REPO}:${IMAGE_TAG} =="
docker pull "${IMAGE_REPO}:${IMAGE_TAG}"

echo "== Stopping old container (if running) =="
docker stop "$CONTAINER_NAME" 2>/dev/null || true
docker rm "$CONTAINER_NAME" 2>/dev/null || true

echo "== Starting new container =="
docker run -d \
  --name "$CONTAINER_NAME" \
  --restart unless-stopped \
  --read-only \
  --tmpfs /tmp \
  --cap-drop ALL \
  --security-opt no-new-privileges \
  -p 8080:8080 \
  "${IMAGE_REPO}:${IMAGE_TAG}"

echo "$IMAGE_TAG" > "$STATE_FILE"
docker logout ghcr.io

echo "== Deploy complete: ${IMAGE_TAG} =="
