# SchoolBell Google Cloud Infrastructure (Terraform)

`terraform/` is the single source of truth for SchoolBell's Google Cloud resources and production deploy configuration:

- Google Cloud APIs required by the app
- Artifact Registry repository and deploy service account access
- Firestore database and `expires_at` TTL policies
- Runtime, deploy, and Terraform service accounts, project IAM, and Workload Identity Federation
- Secret Manager secret shells and runtime access (secret values are not stored in Git or Terraform state)
- Cloud Run service image, env vars, secret mappings, scaling, timeout, concurrency, and public invoker binding
- Firebase Hosting rewrite to Cloud Run, Firestore rules release, and Firebase project/site
- Non-secret production settings in `terraform/prod.tfvars`

GitHub Actions applies Terraform on every push to `main` after tests and the container image push. Normal operations do not require locally running `terraform apply`.

## Normal deployment flow

1. CI runs lint, security, specs, `terraform fmt -check -recursive`, `terraform init -backend=false`, and `terraform validate`.
2. `publish-image` loads the project, region, and Artifact Registry repository from `terraform/prod.tfvars`, then builds, scans, and pushes the commit-SHA image to Artifact Registry as `schoolbell-deploy`.
3. `terraform-apply` authenticates as `schoolbell-terraform` through Workload Identity Federation, runs `terraform plan -var-file=prod.tfvars -var="image_tag=${GITHUB_SHA}"`, and applies the saved plan. Cloud Run is updated with the new image and any Terraform configuration changes together.

To roll back application code, revert the offending commit on `main`; the workflow rebuilds the prior SHA image and Terraform points Cloud Run back to it.

## One-time bootstrap (before the first push)

These resources cannot be created by Terraform while Terraform has no state or identity yet, so create them once with `gcloud` as a project owner/admin.

Replace the placeholders `<project-id>`, `<project-number>`, `<region>`, and `<owner>/<repo>` with the production values from `terraform/prod.tfvars`/`terraform/versions.tf` and your GitHub repository. Get the project number with:

```bash
gcloud projects describe <project-id> --format='value(projectNumber)'
```

### 1. Create the GCS state bucket

The bucket name is configured in `terraform/versions.tf`. Keep versioning and public access prevention enabled:

```bash
gcloud storage buckets create gs://<project-id>-schoolbell-tfstate \
  --project=<project-id> \
  --location=<region> \
  --uniform-bucket-level-access
gcloud storage buckets update gs://<project-id>-schoolbell-tfstate --versioning
gcloud storage buckets update gs://<project-id>-schoolbell-tfstate --public-access-prevention
```

### 2. Create the Terraform service account and its baseline permissions

```bash
gcloud iam service-accounts create schoolbell-terraform \
  --project=<project-id> \
  --display-name="SchoolBell GitHub Actions Terraform"

for role in \
  roles/artifactregistry.admin \
  roles/browser \
  roles/datastore.owner \
  roles/firebase.admin \
  roles/firebaserules.admin \
  roles/iam.serviceAccountAdmin \
  roles/iam.workloadIdentityPoolAdmin \
  roles/resourcemanager.projectIamAdmin \
  roles/run.admin \
  roles/secretmanager.admin \
  roles/serviceusage.serviceUsageAdmin
do
  gcloud projects add-iam-policy-binding <project-id> \
    --member="serviceAccount:schoolbell-terraform@<project-id>.iam.gserviceaccount.com" \
    --role="${role}" \
    --condition=None >/dev/null
done

gcloud storage buckets add-iam-policy-binding gs://<project-id>-schoolbell-tfstate \
  --member="serviceAccount:schoolbell-terraform@<project-id>.iam.gserviceaccount.com" \
  --role="roles/storage.admin"

gcloud iam service-accounts add-iam-policy-binding schoolbell-run@<project-id>.iam.gserviceaccount.com \
  --project=<project-id> \
  --member="serviceAccount:schoolbell-terraform@<project-id>.iam.gserviceaccount.com" \
  --role="roles/iam.serviceAccountUser"

gcloud iam service-accounts add-iam-policy-binding schoolbell-terraform@<project-id>.iam.gserviceaccount.com \
  --project=<project-id> \
  --member="principalSet://iam.googleapis.com/projects/<project-number>/locations/global/workloadIdentityPools/github-pool/attribute.repository/<owner>/<repo>" \
  --role="roles/iam.workloadIdentityUser"
```

### 3. Configure GitHub repository variables

The workflow uses these repository variables:

- `GCP_WIF_PROVIDER` = `projects/<project-number>/locations/global/workloadIdentityPools/github-pool/providers/github-provider`
- `GCP_DEPLOY_SA` = `schoolbell-deploy@<project-id>.iam.gserviceaccount.com`
- `GCP_TERRAFORM_SA` = `schoolbell-terraform@<project-id>.iam.gserviceaccount.com`

Project, region, and Artifact Registry repository values for image builds come from `terraform/prod.tfvars`; Terraform uses the same file for apply.

Set the Terraform service account variable with:

```bash
gh variable set GCP_TERRAFORM_SA --repo <owner>/<repo> \
  --body "schoolbell-terraform@<project-id>.iam.gserviceaccount.com"
```

`PROD_OAUTH_REDIRECT_URI`, `GCP_RUNTIME_SA`, `GCP_PROJECT_ID`, `GCP_REGION`, `AR_REPO`, and `TRUSTED_PROXY_CIDRS` are no longer read by the workflow and can be removed if present. Proxy CIDR overrides now use the Terraform variable `trusted_proxy_cidrs`.

## Existing production resources

- Initial adoption used one-time `terraform/imports.tf` blocks for the existing Artifact Registry repository, Firestore database, service accounts, WIF pool/provider, Secret Manager secrets, Cloud Run service, Firebase project/site, Firestore rules release, and existing production TTL fields. The blocks were removed after the first successful apply; remote state now tracks those resources.
- If a resource is missing from state, import it explicitly before applying; do not let Terraform create a duplicate.
- The first apply created missing TTL field policies and reconciled IAM to match Terraform (including ensuring `schoolbell-deploy` has `roles/run.admin` per ADR 011). Existing unmanaged IAM bindings are not deleted automatically.
- Secret Manager secret versions are untouched by Terraform. Fetch current values or add/rotate versions manually:

  ```bash
  printf '%s' '<new-value>' | gcloud secrets versions add <SECRET_NAME> \
    --project=<project-id> \
    --data-file=-
  ```

## Secret values and Terraform state

Terraform creates Secret Manager secret shells and runtime access bindings, and Cloud Run references each secret with `version = "latest"`. Secret payloads are never passed through Terraform variables, configuration, or state. Populate or rotate values with `gcloud secrets versions add` as above.

Remote state lives in `gs://<project-id>-schoolbell-tfstate` with GCS locking and versioning.

## Optional local validation

CI runs these on every pull request, but they can be run locally with Terraform 1.17.3+:

```bash
terraform fmt -check -recursive terraform
(cd terraform && terraform init -backend=false -input=false && terraform validate)
```

Do not run `terraform apply` locally; production applies are owned by the GitHub Actions workflow.
