#!/usr/bin/env bash
# Idempotent GCP bootstrap for SchoolBell:
#   - Enables required APIs
#   - Creates Artifact Registry repository & Firestore database
#   - Creates runtime + CI/CD deploy service accounts with least-privilege IAM
#   - Configures GitHub Actions Workload Identity Federation (keyless OIDC)
#   - Creates placeholder Secret Manager secrets
#
# Usage:
#   PROJECT_ID=my-gcp-project GITHUB_REPO=owner/schoolbell ./scripts/bootstrap.sh

set -euo pipefail

: "${PROJECT_ID:?Set PROJECT_ID (e.g. export PROJECT_ID=my-gcp-project)}"
: "${GITHUB_REPO:?Set GITHUB_REPO (e.g. export GITHUB_REPO=owner/schoolbell)}"
REGION="${REGION:-australia-southeast1}"
AR_REPO="${AR_REPO:-schoolbell}"
WIF_POOL="${WIF_POOL:-github-pool}"
WIF_PROVIDER="${WIF_PROVIDER:-github-provider}"
RUNTIME_SA_NAME="schoolbell-run"
DEPLOY_SA_NAME="schoolbell-deploy"

RUNTIME_SA="${RUNTIME_SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"
DEPLOY_SA="${DEPLOY_SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"

echo "==> Setting active project to ${PROJECT_ID}"
gcloud config set project "${PROJECT_ID}"

echo "==> Enabling required GCP APIs"
gcloud services enable \
  run.googleapis.com \
  artifactregistry.googleapis.com \
  firestore.googleapis.com \
  secretmanager.googleapis.com \
  calendar-json.googleapis.com \
  iam.googleapis.com \
  iamcredentials.googleapis.com \
  cloudresourcemanager.googleapis.com

echo "==> Ensuring Artifact Registry repository (${AR_REPO}) in ${REGION}"
if ! gcloud artifacts repositories describe "${AR_REPO}" --location="${REGION}" >/dev/null 2>&1; then
  gcloud artifacts repositories create "${AR_REPO}" \
    --repository-format=docker \
    --location="${REGION}" \
    --description="SchoolBell container images"
fi

echo "==> Ensuring Firestore database in ${REGION}"
if ! gcloud firestore databases describe --database="(default)" >/dev/null 2>&1; then
  gcloud firestore databases create \
    --database="(default)" \
    --location="${REGION}" \
    --type=firestore-native
fi

ensure_service_account() {
  local name="$1"
  local email="$2"
  local display_name="$3"

  if ! gcloud iam service-accounts describe "${email}" >/dev/null 2>&1; then
    gcloud iam service-accounts create "${name}" \
      --display-name="${display_name}"
  fi
}

bind_project_roles() {
  local sa_email="$1"
  shift
  local role

  for role in "$@"; do
    gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
      --member="serviceAccount:${sa_email}" \
      --role="${role}" \
      --condition=None >/dev/null
  done
}

echo "==> Ensuring service accounts"
ensure_service_account "${RUNTIME_SA_NAME}" "${RUNTIME_SA}" "SchoolBell Cloud Run Runtime"
ensure_service_account "${DEPLOY_SA_NAME}" "${DEPLOY_SA}" "SchoolBell GitHub Actions Deployer"

echo "==> Binding least-privilege IAM roles"
bind_project_roles "${RUNTIME_SA}" roles/datastore.user
bind_project_roles "${DEPLOY_SA}" roles/run.admin

gcloud artifacts repositories add-iam-policy-binding "${AR_REPO}" \
  --location="${REGION}" \
  --member="serviceAccount:${DEPLOY_SA}" \
  --role="roles/artifactregistry.writer" >/dev/null

gcloud iam service-accounts add-iam-policy-binding "${RUNTIME_SA}" \
  --member="serviceAccount:${DEPLOY_SA}" \
  --role="roles/iam.serviceAccountUser" >/dev/null

echo "==> Ensuring Workload Identity Federation pool and OIDC provider"
if ! gcloud iam workload-identity-pools describe "${WIF_POOL}" --location="global" >/dev/null 2>&1; then
  gcloud iam workload-identity-pools create "${WIF_POOL}" \
    --location="global" \
    --display-name="GitHub Actions Pool"
fi

if ! gcloud iam workload-identity-pools providers describe "${WIF_PROVIDER}" \
  --location="global" --workload-identity-pool="${WIF_POOL}" >/dev/null 2>&1; then
  gcloud iam workload-identity-pools providers create-oidc "${WIF_PROVIDER}" \
    --location="global" \
    --workload-identity-pool="${WIF_POOL}" \
    --display-name="GitHub OIDC" \
    --issuer-uri="https://token.actions.githubusercontent.com" \
    --attribute-mapping="google.subject=assertion.sub,attribute.actor=assertion.actor,attribute.repository=assertion.repository" \
    --attribute-condition="assertion.repository == '${GITHUB_REPO}' && assertion.ref == 'refs/heads/main'"
fi

PROJECT_NUMBER="$(gcloud projects describe "${PROJECT_ID}" --format='value(projectNumber)')"
WIF_MEMBER="principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WIF_POOL}/attribute.repository/${GITHUB_REPO}"

gcloud iam service-accounts add-iam-policy-binding "${DEPLOY_SA}" \
  --role="roles/iam.workloadIdentityUser" \
  --member="${WIF_MEMBER}" >/dev/null

echo "==> Ensuring Secret Manager secrets (populate values manually)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SECRETS_FILE="${SCRIPT_DIR}/../config/secrets.txt"
mapfile -t SECRETS < <(grep -Ev '^[[:space:]]*(#|$)' "${SECRETS_FILE}")
if [[ ${#SECRETS[@]} -eq 0 ]]; then
  echo "ERROR: No secret names found in ${SECRETS_FILE}" >&2
  exit 1
fi

for secret in "${SECRETS[@]}"; do
  if ! gcloud secrets describe "${secret}" >/dev/null 2>&1; then
    gcloud secrets create "${secret}" --replication-policy="automatic"
    echo "    Created empty secret: ${secret} (add a version with: gcloud secrets versions add ${secret} --data-file=-)"
  fi
  gcloud secrets add-iam-policy-binding "${secret}" \
    --member="serviceAccount:${RUNTIME_SA}" \
    --role="roles/secretmanager.secretAccessor" >/dev/null
done

echo ""
echo "Bootstrap complete!"
echo "GitHub Actions Secrets/Variables to configure:"
echo "  GCP_PROJECT_ID=${PROJECT_ID}"
echo "  GCP_REGION=${REGION}"
echo "  GCP_WIF_PROVIDER=projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WIF_POOL}/providers/${WIF_PROVIDER}"
echo "  GCP_DEPLOY_SA=${DEPLOY_SA}"
echo "  GCP_RUNTIME_SA=${RUNTIME_SA}"
echo "  PROD_OAUTH_REDIRECT_URI=https://<your-cloud-run-host>/auth/callback (required)"
echo "  TRUSTED_PROXY_CIDRS=<optional comma-separated CIDRs; defaults to config/trusted_proxy_cidrs.txt>"
echo "  AR_REPO=${AR_REPO} (optional; defaults to schoolbell)"
