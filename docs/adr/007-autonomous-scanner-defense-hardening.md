# ADR 007: Autonomous Scanner Defense Hardening

## Status

Accepted

## Date

2026-12-19

## Context

SchoolBell is deployed on the free tier using Firebase Hosting (Spark plan) fronting Cloud Run (`min-instances=0`, `max-instances=2`, `512Mi` memory). Because it is publicly reachable over HTTPS without a paid WAF (such as Cloud Armor), it is continuously exposed to automated internet scanners, credential-stuffing probes, path-traversal attempts, slowloris connections, and unexpected HTTP methods.

We needed defense-in-depth protections that:
- Stay strictly within the Firebase Hosting Spark + Cloud Run free tier (no paid WAF or NAT).
- Prevent scanner traffic from exhausting Cloud Run concurrency, Firestore quota, or Gemini API budget.
- Avoid leaking stack traces, internal files, or real school hostnames into the repository or container image.
- Emit structured security telemetry for Cloud Monitoring log-based alerts.

## Decision

We adopt a layered, application-level scanner defense and operational hardening architecture:

1. **Free-tier topology preserved**: Keep Firebase Hosting (Spark) fronting Cloud Run with `TRUSTED_PROXY_HOPS=2` in production so client IP extraction accounts for both the Firebase Hosting proxy and Google Front End.
2. **In-process Fail2Ban (`SCANNER_BAN_ENABLED=true`)**: Enable temporary banning of repeat scanner IPs in production based on suspicious probe patterns, without requiring external Redis or a paid WAF.
3. **Exact `StaticAssets` allowlist + CDN caching**: Serve only explicitly allowlisted static assets from `public/` with appropriate cache headers, preventing arbitrary file probing or directory traversal.
4. **`RequestGuard` middleware**: Enforce allowed HTTP methods, a query-string length cap, Fetch Metadata validation for state-changing requests, and a `Host` header allowlist.
5. **Revoked-session auth gate on `/auth/logout` and `/auth/disconnect`**: Require valid/unrevoked session checks and consistent revocation handling on logout and disconnect routes.
6. **`ALLOWED_NEWSLETTER_HOSTS` in Secret Manager**: Store the real school newsletter hostname(s) in Secret Manager (`config/secrets.txt`) rather than committing them to git or Docker images.
7. **Puma hardening (`config/puma.rb`)**: Align Puma thread limits (`PUMA_MIN_THREADS=2`, `PUMA_MAX_THREADS=10`) with Cloud Run `--concurrency=10`, enforce `first_data_timeout 10` and `persistent_timeout 15` against slowloris attacks, and configure a `lowlevel_error_handler` that returns a generic `500 Internal Server Error` without stack traces.
8. **Structured security telemetry & CI image scanning**: Emit structured JSON log events (`scanner_banned`, `ssrf_blocked`, `quota_exceeded`, `auth_rejected`) for Cloud Monitoring alerts, tighten `.dockerignore` to exclude build/config metadata, and run Trivy in CI/CD before pushing container images (failing on fixable `HIGH,CRITICAL` vulnerabilities).

> **Operational note (ADR-013):** `config/secrets.txt` is retired; the authoritative secret list is `secret_names` in `terraform/locals.tf`. The `<FIRESTORE_PREFIX>newsletters` TTL policy is managed in `terraform/firestore.tf` rather than enabled manually.
>
> **Operational note (ADR-017):** Point 2's in-process store and the per-instance negative consequence below are superseded by ADR-017; throttles and bans now use the shared Firestore `rate_limits` store. All other ADR-007 decisions stand.
>
> **Amendment note (2026-12-24):** Point 7's handler no longer answers every fault with `500`. A request that Puma can't read gets Puma's own status (400, 501 or 505) and is logged as a warning, so scanners don't look like faults in the app. There is still no stack trace.

## Rationale

- **Zero recurring cost**: All mitigations run inside the existing Ruby/Roda/Puma process and free-tier GCP/GitHub tooling, avoiding Cloud Armor or dedicated proxy infrastructure.
- **Correct IP attribution**: Setting `TRUSTED_PROXY_HOPS=2` ensures Fail2Ban and rate limits target the actual client rather than banning Google's proxy hops.
- **Reduced blast radius**: Matching Puma max threads (`10`) to Cloud Run `--concurrency=10` avoids memory thrashing under `512Mi` during bursts, while timeouts prevent idle sockets from starving the thread pool.
- **Privacy & secret hygiene**: Keeping `ALLOWED_NEWSLETTER_HOSTS` in Secret Manager preserves the repo's zero-PII/zero-school-identifier policy.

## Consequences

- **Positive**: Automated scanner probes are rejected cheaply before reaching application handlers or Firestore/Gemini; container images are scanned for fixable CVEs prior to deploy; security events are observable via Cloud Monitoring.
- **Negative**: In-process bans are scoped per Cloud Run instance (not globally shared across instances), which is an acceptable trade-off for `max-instances=2`.
- **Follow-up obligations**:
  - Populate `ALLOWED_NEWSLETTER_HOSTS` in Secret Manager before deploying.
  - Enable the 365-day Firestore TTL policy for `<FIRESTORE_PREFIX>newsletters`.
  - Configure Cloud Monitoring log-based alerts for `scanner_banned`, `ssrf_blocked`, `quota_exceeded`, and `auth_rejected`, plus a GCP Billing Budget alert.
