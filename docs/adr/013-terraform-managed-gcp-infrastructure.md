# ADR 013: Terraform-Managed GCP Infrastructure and GitHub Actions Apply

## Status

Superseded by ADR-019

## Date

2026-12-21

## Context

SchoolBell's Google Cloud configuration was spread across `scripts/bootstrap.sh` (APIs, Artifact Registry, Firestore, service accounts, IAM, WIF, Secret Manager shells), `.github/workflows/ci-cd.yml` (Cloud Run env vars, secret mappings, scaling, image deploy), `firebase.json` (Hosting rewrite to the Cloud Run service and Firestore rules pointer), `config/secrets.txt` (duplicated between bootstrap and deploy), and manual `gcloud firestore fields ttls update ...` steps. This made drift and one-source-of-truth failures likely—for example, the Hosting rewrite hardcoded the service and region while CI read variables, and secret names lived in two files.

We wanted a single declarative configuration location analogous to an AWS SAM template, applied automatically from the CI/CD pipeline, while preserving existing production data, populated Secret Manager versions, and the running Cloud Run service through adoption rather than recreation.

## Decision

1. **Terraform root module is the single source of truth**: `terraform/` manages project APIs, Artifact Registry, Firestore database + `expires_at` TTL policies, runtime/deploy/Terraform service accounts, IAM, WIF pool/provider, Secret Manager secret shells/access, Cloud Run service configuration (image, env, secrets, scaling, timeout, concurrency, invoker binding), Firebase Hosting rewrite, and the Firestore rules release. Non-secret production values live in `terraform/prod.tfvars`; `config/trusted_proxy_cidrs.txt` remains the committed default input for proxy CIDRs.
2. **GitHub Actions applies Terraform on `push` to `main`**: after CI (including `terraform fmt -check -recursive`, `terraform init -backend=false`, and `terraform validate`) and `publish-image`, a `terraform-apply` job authenticates via WIF as `schoolbell-terraform`, runs `terraform plan` and applies a saved plan with `image_tag=${GITHUB_SHA}`. Terraform owns the Cloud Run image and configuration together; the workflow no longer runs `gcloud run deploy` or passes env/secret flags inline.
3. **Separate identities by role**: `schoolbell-deploy` remains the image-push identity (existing ADR 011 roles retained, including `roles/run.admin` parity); `schoolbell-terraform` is the pipeline's infrastructure identity and receives scoped admin roles for the resources Terraform manages plus `serviceAccountUser` on the runtime SA. Both WIF bindings are restricted to `assertion.repository == '<owner>/<repo>'` and `assertion.ref == 'refs/heads/main'`.
4. **Remote state and one-time bootstrap**: GCS backend state lives in `gs://<project-id>-schoolbell-tfstate` with versioning, public access prevention, and GCS locking. Because state and the Terraform identity cannot create themselves, one-time `gcloud` bootstrap commands in `terraform/README.md` create the bucket, `schoolbell-terraform`, its baseline roles/WIF binding, and the `GCP_TERRAFORM_SA` GitHub variable. Terraform then adopts existing resources using `terraform/imports.tf`.
5. **Secret values stay outside Terraform**: Terraform creates Secret Manager secret shells and runtime accessor bindings, and Cloud Run references `latest`; secret payloads continue to be populated or rotated manually via `gcloud secrets versions add` and never enter Git or Terraform state.
6. **Legacy cloud config removed**: `scripts/bootstrap.sh`, `spec/scripts/bootstrap_spec.rb`, `config/secrets.txt`, and `firebase.json` are deleted; Hosting rewrite and Firestore rules release are managed in Terraform while `firestore.rules` remains the rules source file. `config/trusted_proxy_cidrs.txt` remains a Terraform input file.

## Rationale

- **One config location**: Resource definitions, env values, secret name list, scaling, TTLs, and Hosting rewrite all derive from `terraform/` and `prod.tfvars`, eliminating cross-file drift and manual gcloud commands.
- **SAM-like delivery**: A push to `main` runs tests, builds/scans/pushes the SHA image, and applies Terraform with the new image tag, deploying infrastructure and application together with state locking and reviewable plan logs.
- **Safe adoption**: Declarative import blocks let the pipeline adopt existing resources in place without disturbing Firestore data, secret versions, or the live Cloud Run service; only missing TTL policies or intended IAM changes appear as diffs.
- **Keyless CI**: Both pipeline identities authenticate through WIF bound to the repository and `main`; GitHub Actions never receives static GCP keys.

## Consequences

- The `schoolbell-terraform` identity has broader admin permissions than the image deployer because it manages project IAM, service accounts, WIF, Secret Manager metadata, Firestore, and Firebase; this is an explicit tradeoff of pipeline-applied infrastructure. The deploy identity's role set is preserved from ADR 011.
- The workflow now requires the `GCP_TERRAFORM_SA` repository variable and the one-time state bucket/`schoolbell-terraform` bootstrapping commands before its first apply.
- The first apply after adoption may add missing TTL policies and reconcile IAM; existing unmanaged IAM bindings (for example, legacy deploy roles) are not removed automatically. Secret versions are never deleted by Terraform.
- `firebase.json` and `scripts/bootstrap.sh` are no longer deployment entry points; users should update environment configuration in `terraform/prod.tfvars` or resource definitions and let the main-branch workflow apply it.
- ADR 011 security decisions remain in effect; ADR 013 supersedes the `firebase.json` Hosting configuration mechanism recorded in ADR 005 and replaces the manual TTL provisioning and inline deploy-config operational steps. ADR 007's `config/secrets.txt` reference and manual newsletter TTL step, and ADR 011's GitHub Actions `TRUSTED_PROXY_CIDRS` variable and manual TTL statements, are likewise superseded. Firebase Hosting fronting Cloud Run and the `__session` cookie invariant from ADR 005 remain in effect.
- One-time import blocks in `terraform/imports.tf` adopted the existing resources in place on the first apply and were removed after adoption; image-publish settings are read from `terraform/prod.tfvars` so builds and Terraform apply share one source of truth.
