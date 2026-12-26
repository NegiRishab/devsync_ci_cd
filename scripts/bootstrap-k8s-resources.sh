#!/usr/bin/env bash
set -euo pipefail

NAMESPACE="${K8S_NAMESPACE:-devsync}"
ENV_FILE="${ENV_FILE:-.env}"
RDS_CA_BUNDLE="${1:-}"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "ERROR: .env file not found at: $ENV_FILE" >&2
  echo "Run this script from the repository root or set ENV_FILE=/path/to/.env." >&2
  exit 1
fi

if [[ -z "$RDS_CA_BUNDLE" || ! -f "$RDS_CA_BUNDLE" ]]; then
  echo "Usage: $0 /path/to/global-bundle.pem" >&2
  echo "The RDS CA bundle is a separate PEM file; it is not stored in .env." >&2
  exit 1
fi

required_keys=(
  DB_URL
  REDIS_URL
  JWT_SECRET
  FRONTEND_URL
  PUBLIC_FRONTEND_URL
  MONGO_URI
  CLOUDINARY_CLOUD_NAME
  CLOUDINARY_API_KEY
  CLOUDINARY_API_SECRET
  ELASTIC_EMAIL_API_KEY
  ELASTIC_EMAIL_FROM
)

for key in "${required_keys[@]}"; do
  if ! grep -Eq "^[[:space:]]*${key}=" "$ENV_FILE"; then
    echo "ERROR: Required key '$key' is missing from $ENV_FILE" >&2
    exit 1
  fi
done

if ! kubectl get namespace "$NAMESPACE" >/dev/null 2>&1; then
  echo "ERROR: Namespace '$NAMESPACE' does not exist." >&2
  echo "Sync the devsync-platform Argo CD Application first." >&2
  exit 1
fi

echo "Applying Secret '$NAMESPACE/devsync-secrets' from $ENV_FILE..."
kubectl create secret generic devsync-secrets \
  --namespace "$NAMESPACE" \
  --from-env-file="$ENV_FILE" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "Applying ConfigMap '$NAMESPACE/rds-ca-bundle' from the RDS CA bundle..."
kubectl create configmap rds-ca-bundle \
  --namespace "$NAMESPACE" \
  --from-file=global-bundle.pem="$RDS_CA_BUNDLE" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "Bootstrap resources applied. No Secret values were printed."
