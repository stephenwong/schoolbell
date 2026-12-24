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
3. `terraform-apply` signs in to Google Cloud as `schoolbell-terraform` using Workload Identity Federation — GitHub Actions proves who it is, with no stored password or key. First, inside the deployment lock, it checks that this push is still the newest code on `main`: it proceeds only if this SHA is the current tip, or is an ancestor of the tip and every later change is docs-only, meaning docs, workflows or lint settings (a docs-only tip push skips its own publish, so abandoning the older code push would strand it). A superseded run ends without applying, so a slow older push cannot silently roll production back. It then works out the changes with `terraform plan -var-file=prod.tfvars -var="image_tag=${GITHUB_SHA}" -var="deploy_run=${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}"`, then applies that saved plan. `deploy_run` differs on every try, so running a deployment again always starts a fresh copy of the app. The app's new copy and any settings changes go live together.
4. After applying, the run smoke-tests the public hostname derived from `oauth_redirect_uri` in `terraform/prod.tfvars`: `/demo` must answer 200 and `/auth/login` must answer 302 (not 403), with bounded retries. This is detection only — traffic has already switched, so a failure fails the run but does not roll anything back. `/healthz` is deliberately not used: it is exempt from host checks and would pass even when every proxied request is rejected (ADR-018, the validated forwarded-host chain decision).

To undo a deployment, revert (undo) the offending commit on `main`. GitHub Actions then rebuilds the earlier copy of the app, and Terraform points Cloud Run back to it.

Artifact Registry deletes tagged copies older than 30 days, keeping the 10 most recent versions. Cloud Run keeps serving its imported copy even if a registry copy is later deleted, but a deleted copy cannot be redeployed by its SHA label — revert-and-rebuild still works, direct same-label rollback does not. During a long period when applies keep failing, cleanup can therefore delete the registry copy of the version still serving.

## One-time setup (before the first push)

Only needed for a new Google Cloud project. GitHub Actions can't do this part: at the very start it has no Google account to sign in with, and Terraform has nowhere to keep its state file. So the project's owner does it once, from their own machine.

> **Not yet tried on a real new project.** On 24 December 2026 these steps were checked against the Terraform files with stand-in Google services only.

You need a Google Cloud project that you own, with billing turned on, plus the `gcloud` tool and Terraform 1.9.0 or newer.

In the commands below, replace `<project-id>`, `<project-number>`, `<region>`, and `<owner>/<repo>` with your own values. If you do not know the project number, find it like this:

```bash
gcloud projects describe <project-id> --format='value(projectNumber)'
```

### 1. Put your project in the settings

- In `terraform/prod.tfvars`, change `project_id`, `github_repo` and `oauth_redirect_uri`, plus `region` if you want another one. The redirect address must be `https://<project-id>.web.app/auth/callback`.
- In `terraform/versions.tf`, change the bucket name to `<project-id>-schoolbell-tfstate`.

Verify: `bundle exec rspec spec/infra` shows `0 failures`. It checks that these agree with each other. It needs Ruby and the gems from the main [README](../README.md). Ignore the coverage error at the end, which appears whenever only some of the specs run.

### 2. Create the storage bucket for Terraform's state file

A bucket is simply storage in Google Cloud. Turn on versioning (keep old copies, so a mistake can be undone) and public access prevention (keep the bucket private):

```bash
gcloud storage buckets create gs://<project-id>-schoolbell-tfstate \
  --project=<project-id> \
  --location=<region> \
  --uniform-bucket-level-access
gcloud storage buckets update gs://<project-id>-schoolbell-tfstate --versioning
gcloud storage buckets update gs://<project-id>-schoolbell-tfstate --public-access-prevention
```

**Warning:** the bucket name is hardcoded in `terraform/versions.tf` because Terraform backend blocks cannot use variables. It must always equal `<project_id>-schoolbell-tfstate` (the `project_id` in `terraform/prod.tfvars`).

**Moving to another project later:** make a new bucket, leave it empty, and run `terraform init -reconfigure` in place of `terraform init` in step 3. Never use `-migrate-state`. It copies the old state across, and then Terraform tries to delete the old project's website and database settings.

### 3. Create the accounts, permissions and sign-in for GitHub

**This is the only time you run `terraform apply` yourself.** It creates just what GitHub Actions needs: the three accounts, their permissions, the sign-in that only this repository can use, the storage for built copies of the app, and the empty secrets. Terraform records them in its state file, so the first push carries on from there.

```bash
gcloud services enable serviceusage.googleapis.com cloudresourcemanager.googleapis.com --project=<project-id>
gcloud auth application-default login
cd terraform
terraform init
terraform apply -var-file=prod.tfvars -var=image_tag=setup \
  -target=google_project_service.this \
  -target=google_project_iam_member.terraform \
  -target=google_service_account_iam_member.terraform_act_as_runtime \
  -target=google_service_account_iam_member.terraform_workload_identity_user \
  -target=google_service_account_iam_member.deploy_workload_identity_user \
  -target=google_iam_workload_identity_pool_provider.github \
  -target=google_artifact_registry_repository_iam_member.deploy_writer \
  -target=google_secret_manager_secret_iam_member.runtime_accessor
```

Terraform warns that it was only asked for part of the setup, which is expected. If it stops because Google has only just turned something on, wait a minute and run the last command again.

Then let Terraform's account use the bucket:

```bash
gcloud storage buckets add-iam-policy-binding gs://<project-id>-schoolbell-tfstate \
  --member="serviceAccount:schoolbell-terraform@<project-id>.iam.gserviceaccount.com" \
  --role="roles/storage.admin"
```

### 4. Give every secret a value

The app can't start while any of the eight is empty. [Change a secret](../docs/runbooks/production-settings.md#change-a-secret) has the format of each one and the commands to save it.

| Secret | Where the value comes from |
|---|---|
| `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` | A sign-in client you make in the [Google Cloud console](https://console.cloud.google.com/auth/clients), of type *Web application*, with the redirect address from step 1 |
| `GEMINI_API_KEY` | Google AI Studio or the Google Cloud console |
| `SESSION_SECRET`, `TOKEN_ENCRYPTION_KEY` | New random values |
| `ALLOWED_EMAILS`, `ALLOWED_NEWSLETTER_HOSTS`, `DEFAULT_CALENDAR_ID` | Your family's addresses, your school's website and the calendar to add events to |

Publish the project's sign-in screen in the same console. While it is still in *Testing*, everyone has to reconnect their calendar every 7 days.

### 5. Tell GitHub Actions which Google accounts to use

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

### 6. Accept Firebase's terms, then push

Open the [Firebase console](https://console.firebase.google.com) once as the project's owner and accept its terms. Google asks this of people and doesn't say whether Terraform's account is exempt.

Then push to `main`. The first push builds the app and creates everything else: the database, the running app and the website address.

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

GitHub Actions runs these checks on every pull request. You can also run them on your own machine first, if you have Terraform 1.9.0 or newer:

```bash
terraform fmt -check -recursive terraform
(cd terraform && terraform init -backend=false -input=false && terraform validate)
```

Apart from the one-time setup, please do not run `terraform apply` on your own machine. GitHub Actions is in charge of applying changes to production.
