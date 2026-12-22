# ADR 019: Least-Privilege Deploy Identity and Separated WIF Workflows

## Status

Accepted

## Date

2026-12-22

## Context

ADR-013 made Terraform the single source of truth for Google Cloud infrastructure and kept the ADR-011 role parity for `schoolbell-deploy`, including project-wide `roles/run.admin` and `roles/iam.serviceAccountUser` on the runtime account. Since ADR-013, deploys no longer use `gcloud run deploy`: the image is pushed as `schoolbell-deploy` and deployed by Terraform apply as `schoolbell-terraform`, so the deploy identity's only remaining workflow use is `docker push`. Its retained roles let a compromised publish step escalate from pushing an image to administering Cloud Run and acting as the runtime account (and therefore reading every secret and the Firestore data).

Two related Workload Identity Federation (WIF) weaknesses were also found. Both service accounts bind the same repository principalSet in a single pool/provider whose condition checks only `assertion.repository` and `assertion.ref`; job separation between publish and apply is YAML convention only, so code execution in the least-privileged publish job could exchange its token for the Terraform service account. Separately, publish authenticated to Google Cloud before the Docker build, so the short-lived WIF credential file sat in the build context. All GitHub Actions references also floated on movable tags inside the OIDC-bearing jobs; they are now SHA-pinned with version comments, but pinning does not fix the shared principalSet, which survives any future code execution.

## Decision

1. **ADR-013 is re-adopted unchanged except where this ADR amends it**: Terraform remains the single source of truth for production Google Cloud configuration in `prod.tfvars`; GitHub Actions applies Terraform on pushes to `main` after publishing the SHA-tagged image; remote GCS state and one-time bootstrap are unchanged; secret values stay outside Terraform and Git; the legacy bootstrap/deploy mechanisms stay deleted. This ADR supersedes ADR-013 (whose Decision 3 role parity is revised below) and supersedes the deploy-SA role list in ADR-011 Decision 2 to the same extent. All other ADR-011 decisions remain in effect.
2. **Least-privilege deploy identity**: `schoolbell-deploy` keeps only `roles/artifactregistry.writer` on the application repository (plus its WIF binding). The project-wide `roles/run.admin` grant and the `roles/iam.serviceAccountUser` grant on the runtime account are removed. `schoolbell-terraform` is unchanged: it remains the pipeline's infrastructure identity, including Cloud Run administration via Terraform apply and act-as on the runtime account.
3. **WIF workflow separation — interim now, recorded design for the split**: The full split is not implemented in this change (see Rationale). As the interim hardening, the publish job authenticates to Google Cloud only immediately before configuring Docker and pushing, after the image is built and scanned, so its credential file is absent from the build context and the bearer token's lifetime is minimised; `gha-creds-*.json` is also excluded in `.dockerignore` and `.gitignore` as defence in depth. The recorded target design, to be implemented as a follow-up with staging verification, is:
   - Extract publish and apply into separate reusable workflows (for example `.github/workflows/publish-image.yml` and `.github/workflows/deploy-terraform.yml`, both `workflow_call`), called from `ci-cd.yml` so the existing `needs` gating (CI jobs, then publish, then apply) is preserved. Top-level `workflow_run` splitting is rejected because it cannot express the publish-succeeded dependency or the docs-only skip.
   - Give each identity its own WIF pool and provider. Each provider maps `attribute.job_workflow_ref` and conditions on repository, `refs/heads/main`, and that workflow's `job_workflow_ref` (the called reusable workflow's ref). Each service account binds only its own pool's principalSet on that attribute. Pools alone are insufficient: the same claims can be presented to either pool, so the provider condition and the per-pool binding are both required.
   - Migrate in two steps: first land the new pools/providers/bindings while the workflow still authenticates through the existing provider, then set the publish/apply provider repository variables, switch the workflow, and only then remove the old provider and bindings. Verification before removal: an STS exchange from a publish-shaped token against the Terraform provider must fail by condition, and the reverse must fail too.

## Rationale

- **Remove unused privilege**: the deploy identity performs no deployment in the workflow (Terraform apply owns Cloud Run), so `run.admin` and act-as-runtime were pure escalation surface retained only for parity with an older deploy flow.
- **Why the split is recorded rather than implemented here**: (a) the `job_workflow_ref` principalSet value contains `/` and `@`, and its URL encoding in a principalSet member cannot be verified from this repository — a wrong guess locks publishing or applying out entirely; (b) creating the new pools in the same push that switches the workflow to them cannot work, because the new provider variables would not exist yet and the apply job would have no working identity to create them (the two-step sequence above is required); (c) splitting into two top-level workflows triggered by `workflow_run` would break the job dependency gating that guarantees apply runs only after a successful publish for the same SHA. The interim measures (late publish authentication, credential-file ignores, SHA-pinned actions, least-privilege deploy identity) reduce both the window and the blast radius without risking a deploy lockout, and are verifiable in this repository.
- **Reusable workflows keep gating**: calling reusable workflows from `ci-cd.yml` preserves `needs`, outputs, concurrency groups, and the docs-only skip, while giving each called workflow a distinct `job_workflow_ref` claim that WIF can condition on.

## Consequences

- **Positive**: compromising a publish step now yields only Artifact Registry write access to the image repository; the WIF bearer credential no longer exists during the Docker build and is excluded from the image and from Git; every action is pinned by SHA with a version comment for Dependabot.
- **Negative / residual risk**: until the recorded split lands, the shared principalSet remains — code execution in any `id-token: write` job on `main` can still exchange its token for `schoolbell-terraform`. This is accepted interim risk, explicitly recorded here, not a silent gap.
- **Follow-ups**: implement the two-step reusable-workflow/pool split in Decision 3 with a staging STS denial check for both directions; then delete the old shared provider and bindings. Manually granted copies of the removed deploy permissions (outside Terraform management) are not deleted by applying and should be checked by hand.
- **Invariants locked by infra specs**: the deploy identity holds no `run.admin` or act-as-runtime grant in `terraform/iam.tf`; publish authentication occurs after the Trivy scans and immediately before the push; every `uses:` reference is a 40-hex SHA pin with a version comment.

> **Amended by ADR-021 (2026-12-22):** the SHA-pin rule above (and its infra-spec lock) is superseded — pinning is replaced by floating to the latest version at use time across all surfaces. The least-privilege deploy identity and WIF-separation decisions in this ADR are unchanged. See `docs/adr/021-latest-versions-over-pinning.md`.
