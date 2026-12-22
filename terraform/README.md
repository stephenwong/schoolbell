# SchoolBell on Google Cloud (Terraform)

Everything about SchoolBell's Google Cloud setup is defined in `terraform/`. This is the one place to change things: if a setting in Google Cloud needs to change, change it here.

Terraform manages:

- Turning on the Google Cloud features the app needs (called APIs)
- Artifact Registry, where built copies of the app are stored, and what the deploy account is allowed to do there
- The Firestore database (where the app stores its data), plus the `expires_at` expiry rules that automatically clean up old records
- The special Google accounts used by the app, by the deploy step, and by Terraform, and who is allowed to do what (called IAM). It also sets up Workload Identity Federation: the sign-in that lets GitHub Actions act in Google Cloud without storing a password or key
- The entries in Secret Manager that will hold secrets. Terraform creates the entries and gives the app permission to read them, but the secret values themselves are never stored in Git or in Terraform's state file (its record of what it manages)
- How the app runs on Cloud Run: which built copy it uses, its settings, which secrets it can read, how it scales up and down, its timeout and concurrency limits, and who is allowed to call it
- Firebase Hosting, which sends web traffic to Cloud Run, the Firestore security rules, and the Firebase project and site
- Production settings that are safe to share, in `terraform/prod.tfvars`

After the tests pass and the built copy of the app has been uploaded, GitHub Actions runs Terraform for you on every push to `main`. You normally do not need to run `terraform apply` yourself.

## How a deployment happens

```mermaid
flowchart LR
    Push["Push to main"] --> CI["Automatic checks<br/>code style, security, tests<br/>Terraform format + validity"]
    CI --> Publish["Build the app<br/>scan it and upload<br/>this push's copy"]
    Publish --> Apply["GitHub Actions signs in<br/>to Google Cloud and<br/>runs Terraform"]
    Apply --> Live["App + Google Cloud<br/>settings updated together"]
    Live -.->|"undo: revert the<br/>push on main"| Push
```

1. The automatic checks run first: code style (lint), a security scan, and the tests, followed by checks that the Terraform files are neatly formatted and valid (`terraform fmt -check -recursive`, `terraform init -backend=false`, and `terraform validate`).
2. `publish-image` reads the project, region, and Artifact Registry location from `terraform/prod.tfvars`. It then builds the app, scans it for problems, and uploads it to Artifact Registry as `schoolbell-deploy`, labelled with this push's commit SHA (a label naming the exact code in this push) so the copy can be identified later.
3. `terraform-apply` signs in to Google Cloud as `schoolbell-terraform` using Workload Identity Federation — GitHub Actions proves who it is, with no stored password or key. First, inside the deployment lock, it checks that this push is still the newest code on `main`: it proceeds only if this SHA is the current tip, or is an ancestor of the tip and every later change is docs-only (a docs-only tip push skips its own publish, so abandoning the older code push would strand it). A superseded run ends without applying, so a slow older push cannot silently roll production back. It then works out the changes with `terraform plan -var-file=prod.tfvars -var="image_tag=${GITHUB_SHA}"`, then applies that saved plan. The app's new copy and any settings changes go live together.
4. After applying, the run smoke-tests the public hostname derived from `oauth_redirect_uri` in `terraform/prod.tfvars`: `/demo` must answer 200 and `/auth/login` must answer 302 (not 403), with bounded retries. This is detection only — traffic has already switched, so a failure fails the run but does not roll anything back. `/healthz` is deliberately not used: it is exempt from host checks and would pass even when every proxied request is rejected (ADR-018, the validated forwarded-host chain decision).

To undo a deployment, revert (undo) the offending commit on `main`. GitHub Actions then rebuilds the earlier copy of the app, and Terraform points Cloud Run back to it.

Artifact Registry deletes tagged copies older than 30 days, keeping the 10 most recent versions. Cloud Run keeps serving its imported copy even if a registry copy is later deleted, but a deleted copy cannot be redeployed by its SHA label — revert-and-rebuild still works, direct same-label rollback does not. During a long period when applies keep failing, cleanup can therefore delete the registry copy of the version still serving.

## One-time setup (before the first push)

Terraform cannot create these first pieces itself. At the very start, Terraform has no Google identity to sign in with and nowhere to store its state file. So a person with project owner or admin rights creates them once beforehand, using the `gcloud` tool.

In the commands below, replace `<project-id>`, `<project-number>`, `<region>`, and `<owner>/<repo>` with the real values from `terraform/prod.tfvars` and `terraform/versions.tf`, and from your GitHub repository. If you do not know the project number, find it like this:

```bash
gcloud projects describe <project-id> --format='value(projectNumber)'
```

### 1. Create the storage bucket for Terraform's state file

A bucket is simply storage in Google Cloud. The bucket name comes from `terraform/versions.tf`. Turn on versioning (keep old copies, so a mistake can be undone) and public access prevention (keep the bucket private):

```bash
gcloud storage buckets create gs://<project-id>-schoolbell-tfstate \
  --project=<project-id> \
  --location=<region> \
  --uniform-bucket-level-access
gcloud storage buckets update gs://<project-id>-schoolbell-tfstate --versioning
gcloud storage buckets update gs://<project-id>-schoolbell-tfstate --public-access-prevention
```

**Warning:** the bucket name is hardcoded in `terraform/versions.tf` because Terraform backend blocks cannot use variables. It must always equal `<project_id>-schoolbell-tfstate` (the `project_id` in `terraform/prod.tfvars`); changing `project_id` requires creating the new bucket and running `terraform init -migrate-state`, otherwise Terraform silently evaluates the new project's configuration against the old project's state.

### 2. Create Terraform's special account and give it its starting permissions

Run all of the following in one go. Together they create Terraform's account (`schoolbell-terraform`), give it the starting permissions Terraform needs, let it act as the app's own account (`schoolbell-run`) when Terraform needs to, and allow only this GitHub repository to sign in as it.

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

### 3. Tell GitHub Actions which Google accounts to use

GitHub Actions reads these settings from the repository's variables. Set each one to the value shown:

- `GCP_WIF_PROVIDER` = `projects/<project-number>/locations/global/workloadIdentityPools/github-pool/providers/github-provider`
- `GCP_DEPLOY_SA` = `schoolbell-deploy@<project-id>.iam.gserviceaccount.com`
- `GCP_TERRAFORM_SA` = `schoolbell-terraform@<project-id>.iam.gserviceaccount.com`

The project, region, and Artifact Registry location used when building the app come from `terraform/prod.tfvars`. Terraform reads that same file when it applies changes, so the build and the deploy always use the same settings.

For example, set the Terraform account like this:

```bash
gh variable set GCP_TERRAFORM_SA --repo <owner>/<repo> \
  --body "schoolbell-terraform@<project-id>.iam.gserviceaccount.com"
```

These older variables are no longer used by the workflow, so you can delete them if they are still there: `PROD_OAUTH_REDIRECT_URI`, `GCP_RUNTIME_SA`, `GCP_PROJECT_ID`, `GCP_REGION`, `AR_REPO`, and `TRUSTED_PROXY_CIDRS`. To change the list of trusted proxy addresses, use the Terraform variable `trusted_proxy_cidrs` instead.

## Production resources that already exist

- When Terraform first took over the live setup, one-off import instructions in `terraform/imports.tf` pointed it at everything that already existed: the Artifact Registry storage location, the Firestore database, the special accounts, the GitHub sign-in setup (the Workload Identity Federation pool and provider), the Secret Manager secrets, the Cloud Run service, the Firebase project and site, the Firestore rules, and the existing expiry rules. Those one-off instructions were deleted after the first successful run. The state file now keeps track of all of them.
- If something exists in Google Cloud but is missing from the state file, tell Terraform about it explicitly (this is called importing it) before applying. Otherwise Terraform may create a second copy next to the one that already exists.
- The first apply added any missing expiry rules and adjusted permissions so they match what Terraform says. `schoolbell-deploy` is now only an Artifact Registry writer (see ADR-019, the least-privilege deploy identity decision): it no longer holds Cloud Run admin or act-as-runtime permissions, because deploys run as `schoolbell-terraform` through Terraform itself. Permissions that Terraform does not manage are left alone — applying changes does not delete them automatically, so remove any manually granted deploy permissions by hand if they are still present.
- Terraform never changes the secret values themselves. To look at a current value, or to add or replace one, do it manually like this:

  ```bash
  printf '%s' '<new-value>' | gcloud secrets versions add <SECRET_NAME> \
    --project=<project-id> \
    --data-file=-
  ```

## Secret values and the state file

Terraform creates the Secret Manager entries and gives the app permission to read them. Cloud Run is told to always use the latest version of each secret (`version = "latest"`). The real secret values never pass through Terraform's settings, its files, or its state file. To add or change a secret, use `gcloud secrets versions add` as shown above.

For the `GEMINI_API_KEY` value specifically, Terraform also enables `generativelanguage.googleapis.com` in this project. A key created in AI Studio auto-enables that API in the key's own project, so enabling it here is harmless in that case; a key bound to this project (created in the Google Cloud console or with `gcloud apikeys`) needs it enabled here, otherwise every extraction fails with `SERVICE_DISABLED`. Keep the key's provenance in mind when recreating the project from scratch.

```mermaid
flowchart LR
    TF["Terraform runs<br/>(from GitHub Actions)"] -->|"creates the entries<br/>and permissions only"| SM["Secret Manager<br/>holds the real values"]
    Operator["You, by hand<br/>gcloud secrets versions add"] --> SM
    SM -->|"the app reads<br/>the latest version"| CR["Cloud Run<br/>the running app"]
```

Terraform's state file is stored remotely in `gs://<project-id>-schoolbell-tfstate`, with locking (so two runs cannot change things at the same time) and versioning (old copies are kept).

## Checking your changes locally (optional)

GitHub Actions runs these checks on every pull request. You can also run them on your own machine first, if you have Terraform 1.17.3 or newer:

```bash
terraform fmt -check -recursive terraform
(cd terraform && terraform init -backend=false -input=false && terraform validate)
```

Please do not run `terraform apply` on your own machine. GitHub Actions is in charge of applying changes to production.
