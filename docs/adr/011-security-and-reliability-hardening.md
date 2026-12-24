# ADR 011: Full-Repo Review Security and Reliability Hardening

## Status

Accepted

## Date

2026-12-21

## Context

A whole-repository code review found gaps across SSRF/network bounds, ingestion wall-clock budgets, proxy trust, log and form-input encoding, session/OAuth state handling, Firestore write batching and lifecycle guards, calendar ownership, and client-side HTMX state. This ADR records the resulting architecture and security decisions and supersedes ADR 003 (quota/cost caps and WIF), ADR 006 (defense-in-depth hardening), and ADR 008 (recurring routines extraction and sync). All unchanged decisions from those ADRs remain in effect, including `SettingsStore`/canonical `PRIMARY_YEAR_GROUPS`, anonymized documentation, the single-call `routines` schema exclusions, routine timing/reminders/color/transparent behavior, `/routines` saved-year filtering, and the `calendar.events` OAuth scope.

## Decision

1. **Bounded ingestion and SSRF hardening**: `UrlFetcher` drains redirect responses through the bounded deadline-aware reader (64 KiB cap), sets `Net::HTTP#max_retries = 0`, recomputes remaining budget after DNS, and logs blocked requests as structured `ssrf_blocked` events. `Pipeline` enforces one 50s wall-clock budget below the 60s Firebase Hosting timeout across image fetching, Gemini (including skipping retries when budget is insufficient), and Decisions (falling back to pure Ruby when exhausted). `HtmlExtractor` parses extracted `<img>` attributes quote-aware and only accepts exact `src`/`width`/`height` names, so `data-*` attributes and quoted attribute text are ignored.
2. **Cost caps retained with calendar-day buckets**: Keep the atomic Firestore `QuotaBreaker` `MAX_DAILY_GEMINI_CALLS` cap (production cap `<= 50`, 90-day TTL, fail-closed) and key the counter by the configured `CALENDAR_TIMEZONE` local date rather than UTC. Keep Cloud Run scale-to-zero/concurrency settings and WIF deploy SA roles (`roles/run.admin`, `roles/artifactregistry.writer`, `roles/iam.serviceAccountUser`).
3. **Proxy, host, and log hardening**: `TRUSTED_PROXY_HOPS` works with validated `TRUSTED_PROXY_CIDRS`; without matching trusted proxy CIDRs, client IP extraction uses the rightmost valid `X-Forwarded-For` entry. Production deploy configures `TRUSTED_PROXY_CIDRS` (default snapshot in `config/trusted_proxy_cidrs.txt`, overrideable via the `TRUSTED_PROXY_CIDRS` GitHub Actions variable), and `Config` rejects production `TRUSTED_PROXY_HOPS > 1` without CIDRs. `RequestGuard` validates `Host` first and only falls back to the last `X-Forwarded-Host` for `internal`/`localhost` or Cloud Run `*.run.app` hosts, validating allowlist host syntax. `LogRedactor` scrubs invalid UTF-8 and serializes non-finite numbers as strings; Puma low-level errors log through `LogRedactor`. `ENV["TZ"]` is set from `CALENDAR_TIMEZONE` at boot, and `CALENDAR_TIMEZONE` is validated at config load.
4. **OAuth/session hardening**: Refresh responses re-verify the calendar scope when `scope` is present before persisting; ID token verifier only forces JWKS refresh for `JWT::SignatureError`; the global auth gate and failed/stale OAuth callbacks clear only auth/OAuth-flow session keys rather than unrelated in-progress state (logout/disconnect/revoked mutations still clear full sessions); new login sessions read revocation version freshly (`min_version(..., fresh: true)`) while retaining the documented 5s per-process cache whose local invalidation is immediate and whose cross-instance propagation may lag up to `CACHE_TTL_SECONDS`.
5. **Storage and calendar ownership**: Notice re-ingest/merge preserves canonical `title`/`start_date`/`end_date`, unions `year_groups`, keeps string `action_required` values and longer quotes, follows `merged_into` chains, excludes skipped routines from dedup candidates, and refuses to delete/merge/convert calendar-linked records without explicit removal. Bulk skip uses Firestore batched writes (block form); clear-skipped deletes each 500-doc slice in a transaction with in-transaction status rechecks; merge batch performs a read-only preflight before per-source merge transactions (removing the common missing-source partial-commit case but not fully atomic). Routine TTLs anchor to `end_date` (30-day floor) and are disabled (`expires_at: nil`) for calendar-linked routines without an end date; missing routine `start_date` defaults to today in the calendar timezone, and `RRULE` `UNTIL` is converted from local end-of-day to UTC via `tzinfo`.
6. **Client and API robustness**: HTMX swaps server HTML error partials via `beforeSwap`, uses post-swap `detail.elt`, reapplies routine status filters and merge UI state, validates merge picker defaults against the chosen target, preserves localStorage on pages without default-year rows, fixes today-marker/skip sort tiebreaks, and supports HEAD requests via Roda's `:head` plugin. Calendar sync wraps all `Google::Apis::Error` subclasses in `SyncError`.

> **Operational note (ADR-013):** Production `TRUSTED_PROXY_CIDRS` is now supplied by Terraform from `config/trusted_proxy_cidrs.txt` (or the Terraform variable `trusted_proxy_cidrs`), not a GitHub Actions variable. Firestore TTL policies for all five `<FIRESTORE_PREFIX>` collections are managed in `terraform/firestore.tf` instead of manual per-environment provisioning.

## Rationale

- **Defense in depth at the boundary**: Bounded redirect draining, single ingestion deadlines, and structured redaction prevent memory/thread exhaustion and accidental PII leakage while keeping the existing Firebase Hosting fronting model.
- **Explicit trust**: Requires validated CIDRs before trusting leftward X-Forwarded-For hops, preferring the rightmost appended IP by default, avoiding spoofed throttle/ban keys without hardcoding provider IP ranges.
- **Calendar safety**: Treating linked Google Calendar events as owned resources prevents silent orphaning across re-ingest, merge, TTL expiry, deletion, and conversion paths.
- **Correctness at scale**: Batched Firestore writes, transactional rechecks, and merge batch preflight reduce sequential I/O and avoid partial commits.

## Consequences

- Production deployments configure `TRUSTED_PROXY_CIDRS` alongside `TRUSTED_PROXY_HOPS=2` (default Google published ranges in `config/trusted_proxy_cidrs.txt`; override via the GitHub Actions variable of the same name). The rightmost valid `X-Forwarded-For` entry is used when no CIDRs match, and production config rejects multi-hop trust without CIDRs.
- Firestore TTL provisioning remains a manual per-environment step for `notices`, `routines`, and `session_revocations`; routine documents with `expires_at: nil` do not expire.
- `tzinfo` is now a runtime dependency (using system `tzdata`, already installed in the Docker image).
- New security invariants are covered by the full RSpec/RuboCop/Brakeman quality gate.

> **Operational note (ADR-018):** `RequestGuard` now also requires a validated proxy chain before honouring last-hop `X-Forwarded-Host` for `internal`/`localhost`/`*.run.app` Hosts, and production boot requires non-empty `TRUSTED_PROXY_CIDRS`.

> **Amendment note (2026-12-22, #72):** Decision 5's merge-batch description — a read-only preflight before per-source merge transactions, "not fully atomic" — is superseded: `merge_batch` now runs all-or-nothing in a single transaction (sources and the target root are read inside the transaction and field overrides fold into the same write). All other ADR-011 decisions stand.
>
> **Amendment note (2026-12-22, #46):** Decision 4's documented 5s per-process cache lag is now scoped to GET/HEAD reads: state-changing requests — the auth gate for mutations and logout/disconnect via `require_authenticated_mutation!` — read the revocation version freshly, so a cross-instance revocation takes effect immediately for mutations while GET/HEAD may still lag up to `CACHE_TTL_SECONDS`. All other ADR-011 decisions stand.
>
> **Amendment note (2026-12-22, ADR-019):** Decision 2's WIF deploy SA roles (`roles/run.admin`, `roles/artifactregistry.writer`, `roles/iam.serviceAccountUser`) are superseded by ADR-019 (Least-Privilege Deploy Identity and Separated WIF Workflows): `schoolbell-deploy` keeps only `roles/artifactregistry.writer`, and the project-wide `roles/run.admin` and `roles/iam.serviceAccountUser` grants are removed. All other ADR-011 decisions stand.
>
> **Amendment note (2026-12-24):** In decision 5, "missing routine `start_date` defaults to today" now covers only a routine that is not in Google Calendar yet. Updating one that is there starts it on the day it was created. Starting it today removed its earlier weeks from the calendar, and Google was never asked in its last week, because the next occurrence was after the end date.
>
> **Amendment note (2026-12-24, ADR-029):** Decision 5's "preserves canonical `end_date`" no longer covers a longer event's last day. A later newsletter that lists the same first day can change it, unless a parent typed it. ADR-029 (combining mentions) has the rules.
>
> **Amendment note (2026-12-24, ADR-030):** The daily limit on AI calls is now set by `MAX_DAILY_AI_CALLS`, not `MAX_DAILY_GEMINI_CALLS`, because the calls go through OpenRouter (ADR-030). It is still 50 at most in production, and the count is still saved as `gemini_calls`, so nothing restarts.
