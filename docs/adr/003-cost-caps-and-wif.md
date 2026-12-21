# ADR 003: Daily Cost Caps (Quota Breaker) and Keyless WIF CI/CD

## Status

Superseded by ADR-011

## Date

2026-12-18

## Context

SchoolBell is a personal/household cloud service backed by pay-as-you-go GCP APIs (Gemini, Cloud Run, Firestore). Unbounded uploads or a compromised/looping client could trigger unexpected Gemini spend, while long-lived GCP service account JSON keys stored in GitHub Secrets create credential-rotation and exfiltration risks.

## Decision

1. **Atomic Firestore Quota Breaker (`SchoolBell::Ingestion::QuotaBreaker`)**: Every Gemini call is gated by an atomic Firestore transaction on `{prefix}usage_counters/{YYYY-MM-DD}` enforcing `gemini_calls < MAX_DAILY_GEMINI_CALLS` (capped at `<= 50` in `production` by `SchoolBell::Config`), with a 90-day `expires_at` TTL. On transaction failure, the breaker fails closed.
2. **Cloud Run Scale-to-Zero & Bounded Concurrency**: Cloud Run services deploy with `--min-instances=0`, `--max-instances=2`, `--cpu-throttling`, and `512Mi` memory.
3. **Keyless Workload Identity Federation (WIF)**: GitHub Actions authenticates to GCP via OIDC (`google-github-actions/auth`) bound strictly to `assertion.repository == '<owner>/<repo>'` and a dedicated `schoolbell-deploy` service account with only `roles/run.admin`, `roles/artifactregistry.writer`, and `roles/iam.serviceAccountUser` on the runtime SA.

## Rationale

- **Fail-closed cost ceiling**: Enforcing the daily counter inside a Firestore transaction guarantees that concurrent requests cannot race past `MAX_DAILY_GEMINI_CALLS`, and `Config` rejects production boots configured above `50` calls/day.
- **Zero static GCP keys**: WIF issues short-lived OIDC tokens scoped to the specific GitHub repository and workflow run, eliminating JSON key files from both developer machines and GitHub Secrets.
- **Separation of duties**: The CI/CD deployer SA cannot read Secret Manager values or Firestore data (`schoolbell-run` holds `roles/datastore.user` and `roles/secretmanager.secretAccessor`), while `schoolbell-run` cannot deploy or push images.

## Consequences

- If Firestore is unreachable, Gemini extraction fails closed with `QuotaError` rather than risking unmetered API calls (Demo Mode remains available).
- Initial project setup requires running `scripts/bootstrap.sh` once to provision the WIF pool, OIDC provider, Artifact Registry, and Secret Manager placeholders.
