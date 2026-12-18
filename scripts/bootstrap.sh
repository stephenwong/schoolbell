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

echo "==> Ensuring service accounts"
if ! gcloud iam service-accounts describe "${RUNTIME_SA}" >/dev/null 2>&1; then
  gcloud iam service-accounts create "${RUNTIME_SA_NAME}" \
    --display-name="SchoolBell Cloud Run Runtime"
fi

if ! gcloud iam service-accounts describe "${DEPLOY_SA}" >/dev/null 2>&1; then
  gcloud iam service-accounts create "${DEPLOY_SA_NAME}" \
    --display-name="SchoolBell GitHub Actions Deployer"
fi

echo "==> Binding least-privilege IAM roles"
for role in roles/datastore.user roles/secretmanager.secretAccessor; do
  gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
    --member="serviceAccount:${RUNTIME_SA}" \
    --role="${role}" \
    --condition=None >/dev/null
done

for role in roles/run.admin roles/artifactregistry.writer; do
  gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
    --member="serviceAccount:${DEPLOY_SA}" \
    --role="${role}" \
    --condition=None >/dev/null
done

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
    --attribute-condition="assertion.repository == '${GITHUB_REPO}'"
fi

PROJECT_NUMBER="$(gcloud projects describe "${PROJECT_ID}" --format='value(projectNumber)')"
WIF_MEMBER="principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WIF_POOL}/attribute.repository/${GITHUB_REPO}"

gcloud iam service-accounts add-iam-policy-binding "${DEPLOY_SA}" \
  --role="roles/iam.workloadIdentityUser" \
  --member="${WIF_MEMBER}" >/dev/null

echo "==> Ensuring Secret Manager secrets (populate values manually)"
SECRETS=(
  GEMINI_API_KEY
  ALLOWED_EMAILS
  TOKEN_ENCRYPTION_KEY
  SESSION_SECRET
  GOOGLE_CLIENT_ID
  GOOGLE_CLIENT_SECRET
  DEFAULT_CALENDAR_ID
)

for secret in "${SECRETS[@]}"; do
  if ! gcloud secrets describe "${secret}" >/dev/null 2>&1; then
    gcloud secrets create "${secret}" --replication-policy="automatic"
    echo "    Created empty secret: ${secret} (add a version with: gcloud secrets versions add ${secret} --data-file=-)"
  fi
done

echo ""
echo "Bootstrap complete!"
echo "GitHub Actions Secrets/Variables to configure:"
echo "  GCP_PROJECT_ID=${PROJECT_ID}"
echo "  GCP_REGION=${REGION}"
echo "  GCP_WIF_PROVIDER=projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WIF_POOL}/providers/${WIF_PROVIDER}"
echo "  GCP_DEPLOY_SA=${DEPLOY_SA}"
echo "  GCP_RUNTIME_SA=${RUNTIME_SA}"
