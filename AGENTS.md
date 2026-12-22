# AGENTS.md

Instructions and conventions for coding agents working in **SchoolBell**.

## Architecture Overview

- **Runtime**: Ruby 4.0.10, Roda (`app.rb`), Puma, Erubi, vendored HTMX (`public/htmx.min.js`), modular CSS (`public/css/*`), and plain JS (`public/js/*`). No Node/webpack build step and no headless browser or native HTML parser binaries.
- **Composition & Routing**:
  - `SchoolBell::Container` (`lib/container.rb`) — boot requires, dependency wiring, `DEP_KEYS`/`validate_deps!` contract, and `DepsInjector` middleware.
  - `lib/routes/` — `demo_handlers.rb`, `auth_handlers.rb`, `admin_events_handlers.rb` (5-tab Events lifecycle views: Upcoming default, To review, Added, Skipped, Past; kids' years bar auto-hides other year groups by default (`?all=1` shows all; server-saved-children years are authoritative with no browser-storage selection); inline Undo on skip; `POST /notices/:fp/merge` for flagged duplicates; `POST /notices/deduplicate` one-click sweep to merge/flag existing duplicates), `admin_newsletters_handlers.rb` (including `POST /newsletters/:sha256/rescan`; the Recent Newsletters table — shared `_newsletters_page.erb` partial with `/demo/newsletters` — sorts newest-first by heading-parsed date with the effective `newsletter_date` as fallback, labels issues by their captured `<h1>` heading (stored title, then SHA placeholder, as fallbacks) with a short `Source` link (full HTTPS URL in `title`, no Source column), separate Events/Routines `Found` lines with shorthand (`all skipped`, singular bare label) and clickable status segments (`?tab=` on Events), compact single-date `Scanned` with full-timestamp tooltip, failed-only status, and duplicate-week chips), and `/routines` (recurring routines auto-filtered to saved Family Year Groups, grouped under chronological term dividers via `TermCalendar.term_group_for` in the shared `_routine_list.erb` partial). Shared support lives in explicit `RouteParams`, `RouteResponses`, and `CalendarSyncAction` modules.
  - Shared neutral modules: `ValidationConstants` (`lib/validation_constants.rb`), `YearGroups` (`lib/year_groups.rb`), `SessionKeys` (`lib/session_keys.rb`), `QuotaErrors` (`lib/errors/quota_errors.rb`, aliases preserving the canonical `Ingestion::QuotaError`/`QuotaExceededError` class names), `Security::HostPattern` (`lib/security/host_pattern.rb`), and `TermCalendar` (`lib/term_calendar.rb`, built-in NSW Eastern term dates 2025–2030 driving Event week labels, routine term-date resolution in the Sanitizer, and Routines term dividers).
  - `SchoolBell::Security::TokenCompare` (`lib/security/token_compare.rb`) — shared constant-time token comparison.
- **Infrastructure**: Google Cloud resources and production deploy configuration live in `terraform/` (single source of truth; non-secret production settings in `terraform/prod.tfvars`, also used by the image-publish job). GitHub Actions runs tests, pushes the SHA container image, and applies Terraform on `main` (parallel CI jobs, buildx GHA layer caching kept warm twice-weekly, Trivy DB cached in hourly buckets with skip-on-exact-hit, Terraform provider plugin cache, and docs-only pushes skipping publish/deploy — BL-017); one-time state bucket/service-account bootstrap, completed adoption, and manual secret population are documented in `terraform/README.md`. Secret values stay in Secret Manager and are never passed through Terraform state. `scripts/bootstrap.sh`, `config/secrets.txt`, and `firebase.json` are retired.
- **Breaking data changes**: follow `docs/runbooks/breaking-data-change.md` (ADR-015, the breaking-data-change process) — Tier 2+ changes (queried fields, document identity/fingerprints, safety-critical fields, collection/prefix renames) require an ADR, dual-read expansion (plus dual-write where queries or rollback require it), legacy-shaped specs, and separate expand/contract deploys; rollback is safe only during expansion.
- **Ingestion & Extraction**:
  1. `SchoolBell::Ingestion::Pipeline` (`lib/ingestion/pipeline.rb`) — orchestrates HTML extraction, caching, flyer image fetching, Gemini extraction, sanitization, and persistence under a single 50s wall-clock ingestion budget (below the 60s Firebase Hosting timeout; image fetches share the deadline, Gemini retries are skipped when budget is insufficient, and Decisions falls back to pure Ruby).
  2. `SchoolBell::Ingestion::UrlFetcher` (`lib/ingestion/url_fetcher.rb`) — pinned-IP SSRF-safe HTTPS fetch for HTML eNewsletters (`fetch`, `<= 5 MiB`) and same-origin candidate flyer images (`fetch_image`, `<= 2 MiB`) with bounded redirect-body draining, `max_retries=0`, post-DNS deadline recomputation, and wired `ssrf_blocked` logging.
  3. `SchoolBell::Ingestion::HtmlExtractor` (`lib/ingestion/html_extractor.rb`) — pure-Ruby HTML validation, noise stripping, text extraction, first-`<h1>` heading capture (tags stripped, entities decoded, control/bidi scrubbed, capped at `MAX_TITLE_LENGTH`), heuristic flyer image filtering (up to 6 same-origin images), and SHA-256 hashing over cleaned text; `SchoolBell::Ingestion::HeadingDateParser` (`lib/ingestion/heading_date_parser.rb`) parses the heading's day-first printed date (printed year as-is; yearless resolved to the most recent occurrence on/before the local scan date) into an ISO8601 String or `nil` at ingest (ADR-016).
  4. `SchoolBell::Ingestion::QuotaBreaker` (`lib/ingestion/quota_breaker.rb`) — atomic daily Gemini call cap keyed to the configured `CALENDAR_TIMEZONE` local date (fails closed; receives `UsageCounterStore` from `Container`, which owns the `{prefix}usage_counters` schema and atomic `increment_bounded!`).
  5. `SchoolBell::Extraction::GeminiClient` (`lib/extraction/gemini_client.rb`) — single-call multimodal (text + flyer images) structured JSON extraction via Gemini API (`Schema::RESPONSE_SCHEMA`), including an optional `routines` array for recurring weekly schedules and an optional nullable `newsletter_date` (full printed publication date only, never derived from titles/event dates — ADR-014).
  6. `SchoolBell::Extraction::Sanitizer` (`lib/extraction/sanitizer.rb`) — treats AI output as untrusted; strips HTML/unallowlisted URLs, validates dates/times, bounds string lengths, flags `confidence < 0.7` as `needs_review`, and gates the optional `newsletter_date` to strict ISO within ±12 months of the scan date (else `nil`, falling back to the scanned local date in `NewsletterStore#normalize`).
  7. `SchoolBell::Extraction::DecisionsClient` (`lib/extraction/decisions_client.rb`) & `SchoolBell::Calendar::DuplicateMatcher` (`lib/calendar/duplicate_matcher.rb`) — post-sanitizer `gemini-decision-2` Decisions API stage (`POST /v1beta/decisions`, model via `GEMINI_DECISION_MODEL`, sharing `QuotaBreaker`) with pure-Ruby fallback for event/routine deduplication, event-to-routine overlap suppression, smart merges, and calibrated relevance gating.
  8. `SchoolBell::Calendar::Deduper`, `EventBuilder`, `RoutineBuilder`, & `SyncService` (`lib/calendar/`) — idempotent Google Calendar sync (including `RRULE` recurring morning events for routines with calendar-timezone-aware `UNTIL`, defaulted missing `start_date`, same-day time validation, and wrapped Google API errors).
  9. `SchoolBell::Store::FirestoreRepo` (`lib/store/firestore_repo.rb`) — prefix-isolated Firestore persistence. `{prefix}notices` documents carry a 180-day `expires_at` TTL field (30-day minimum floor), and newsletter re-ingest preserves canonical title/start_date/end_date, unions year_groups, preserves calendar links/statuses, and never merges/deletes calendar-linked notices without explicit removal. Shared store helpers live in `CollectionHelpers` (`transactional_upsert` hook, retention math, `calendar_linked?`), while `Notice::Normalizer` and `Notice::MergePolicy` own pure notice normalization/merge helpers behind the existing `NoticeStore` facade. Also exposes `RoutineStore` (`{prefix}routines`, 180-day `expires_at` TTL anchored to `end_date` with 30-day floor and disabled for calendar-linked routines without an end date), `UsageCounterStore` (`{prefix}usage_counters`, 90-day `expires_at` TTL, atomic `increment_bounded!`), `RateLimitStore` (`{prefix}rate_limits`, shared Rack::Attack cache store across instances with per-entry `expires_at` and a 7-day fallback TTL; see ADR-017), `SettingsStore` (`{prefix}settings`, doc `family`, canonical `YearGroups::PRIMARY_YEAR_GROUPS` allowlist; per-child `children` records of `{name, year_group}` — capped/sanitized on save and read, `get_children` returns `nil` until first saved, derived default year groups from children once configured with legacy `default_year_groups` fallback, and `YearGroups.matching_children` drives "For \<name\>" card badges plus ephemeral `matching_children` calendar title/description labelling at sync time only), and `SessionRevocationStore` (`{prefix}session_revocations`, doc `sub`, atomic `bump!`, 7-day `expires_at` TTL, 5s per-process cache with fresh reads for new sessions). Batch/transactional paths cover bulk skip/clear and single-transaction batch merge (`merge_batch`, all-or-nothing). TTL policies for `<FIRESTORE_PREFIX>notices`, `<FIRESTORE_PREFIX>routines`, `<FIRESTORE_PREFIX>newsletters`, `<FIRESTORE_PREFIX>usage_counters`, `<FIRESTORE_PREFIX>session_revocations`, and `<FIRESTORE_PREFIX>rate_limits` on `expires_at` are managed in `terraform/firestore.tf`.

## Backlog (Local-Only)

`working-docs/backlog/` is a local-only ranked backlog folder (gitignored — may be absent in fresh clones; treat absence as no backlog). Its `README.md` index holds entries with sequential `BL-NNN` IDs (backlog ID paired with its title) and a Status of `idea`/`triaged`/`planned`/`in-progress`/`done`/`dropped`; item detail/PRD/concept files live beside the index as `BL-NNN-<kebab-slug>.md`, linked via a Detail line. Status gates are mandatory: `planned` requires a grilled detail file (§§1–7 + `Grilled: ☑`) with a recorded single-subagent fresh-context rubber-duck plan APPROVE **and** explicit user approval of the review findings — each review round is presented to the user and loops (address → re-review) until both the reviewer and the user approve (`Plan rubber-ducked: ☑` + `Plan user-approved: ☑` in the detail header, plus the `Code …` pair for `done`; see the backlog README template); `in-progress` requires the same gates, `done` additionally requires a code rubber-duck APPROVE with user approval in §7. Check it before proposing new features, append candidates during grilling, and flip an entry's Status in the same change that implements or drops it (the file itself is never committed). Integrity is validated locally by `spec/docs/backlog_spec.rb`, which skips when the file is absent.

## Development Workflow (Strict TDD)

Follow Red → Green → Refactor for all feature and bug-fix work:
1. Write or update failing RSpec examples first in `spec/`.
2. Run `bundle exec rspec <spec_file>` to confirm the new/updated examples fail for the expected reason.
3. Implement the minimal production code to make the specs pass.
4. Refactor while keeping tests green, then run the full quality gate:
   ```bash
   bundle exec rspec
   bundle exec rubocop
   bundle exec brakeman --force --no-pager
   ```
5. **Pre-commit rubber-duck review**: Before committing, run a single fresh-context `rubber-duck-reviewer` subagent over the diff. Present the findings to the user and loop (address → re-review) until the reviewer APPROVEs and the user approves (or record a user waiver); commit only after both. For backlog items, record each round and the dual approval in the detail file §7 (Code review).
6. **Keep Documentation Up to Date**: Update `README.md`, `AGENTS.md`, and relevant ADRs in `docs/adr/` whenever architecture, ingestion/extraction behavior, routes, security invariants, or workflows change.

## ADR Policy (Mandatory)

- **Index & template**: `docs/adr/README.md` (canonical index and rules) and `docs/adr/000-template.md`.
- **When required**: Add a new sequentially numbered ADR (or supersede an existing one) whenever a change:
  - Adds, replaces, or removes a framework, runtime, build step, datastore, or external API/service.
  - Changes an authentication, authorization, encryption, CSP, SSRF, or secret-management invariant.
  - Alters the ingestion/extraction pipeline, AI model/schema contract, or quota/cost-cap policy.
  - Changes the persisted shape, document identity, or queried fields of Firestore documents (per `docs/runbooks/breaking-data-change.md`); purely additive/defaulted fields handled by store `normalize` do not require one.
  - Introduces a major structural reorganization (new composition layer, module split, or repo layout convention).
  - Changes deployment topology, CI/CD authentication (e.g., WIF), or scaling/budget constraints.
- **Immutability**: Never silently rewrite an accepted ADR. Supersede it with a new ADR and update the old ADR's `## Status` to `Superseded by ADR-NNN`.
- **Enforcement**: `spec/docs/adr_spec.rb` fails `bundle exec rspec` if numbering, required headings, status/date formats, or `docs/adr/README.md` indexing drift.
- **Summary requirement**: Whenever architectural files change, state the ADR impact in your final summary (which ADR was added/superseded, or why none was required).

## Security Invariants (Never Weaken)

- **SSRF Protection**: `UrlFetcher` must enforce `https://` on port `443`, max 3 re-validated redirect hops, single `Resolv` DNS lookup, IPv4-mapped IPv6 normalization, blocked private/loopback/link-local/CGNAT CIDRs, pinned IP via `Net::HTTP#ipaddr=`, HTML `Content-Type` validation, and bounded streaming reads (`MAX_BYTES`).
- **Allowlist & OAuth**: Constant-time `Rack::Utils.secure_compare` across all `ALLOWED_EMAILS`; PKCE (`S256`), `state`, `nonce`, and Google ID token verification before Firestore writes.
- **Token Encryption**: AES-256-GCM with fresh 12-byte random IV, AAD bound to `"oauth_tokens:#{sub}"`, and `key_version` checks.
- **CSP & HTMX**: Keep strict CSP (`default-src 'self'; script-src 'self'`, no `'unsafe-inline'`). Keep `<meta name="htmx-config" content='{"includeIndicatorStyles": false}'>` in `views/layout.erb`; htmx `beforeSwap` only swaps server-rendered HTML error partials (never raw halt text).
- **Untrusted AI Output**: Never bypass `Extraction::Sanitizer` before persisting or rendering extracted fields.
- **Scanner Defense & Request Guard**: Serve static files only via the exact `StaticAssets` allowlist with CDN cache headers. Keep `RequestGuard` active (HTTP method allowlist, query-string cap, Fetch Metadata checks, and `Host` allowlist).
- **Proxy Trust & Fail2Ban**: Keep `TRUSTED_PROXY_HOPS=2`, production `TRUSTED_PROXY_CIDRS` (default Google fronting ranges in `config/trusted_proxy_cidrs.txt`, read by Terraform and overrideable via the Terraform variable `trusted_proxy_cidrs`), and `SCANNER_BAN_ENABLED=true` so client IP extraction matches Firebase Hosting + Cloud Run and repeat scanners are temporarily banned. Rate limiting only steps left past validated IP entries when the rightmost entry matches `TRUSTED_PROXY_CIDRS`; production config rejects missing CIDRs. `RequestGuard` requires `trusted_chain?` against `TRUSTED_PROXY_CIDRS` for a direct allowlisted `Host` when trusted networks are configured (`/healthz` and empty-networks development exempt), and allows last-hop `X-Forwarded-Host` fallback only for `internal`/`localhost`/Cloud Run `*.run.app` Hosts whose forwarded chain ends in `TRUSTED_PROXY_CIDRS` (ADR-018, as amended 2026-12-22). Boot sets `ENV["TZ"]` from validated `CALENDAR_TIMEZONE`; keep `tzdata` installed (already in Dockerfile).
- **Newsletter Host Allowlist**: Store real school newsletter hostnames only in Secret Manager via `ALLOWED_NEWSLETTER_HOSTS` (never committed to git; use `school.example.edu.au` in `.env.example`, specs, and docs).

## Privacy & Test Fixtures Policy

- **Zero PII / School Identifiers in Git**: Any newsletter HTML or JSON fixtures checked into `spec/fixtures/` or `public/` **must** be thoroughly anonymized.
- Never commit real school names, suburbs, dioceses/parishes, staff or student names, emails, phone numbers, street addresses, or real school domains/URLs in fixtures, specs, views, placeholders, or documentation.
- Use fictional placeholders (e.g., *Wattle Grove Primary School*, `school.example.edu.au`).

## Useful Commands

- Run tests: `bundle exec rspec`
- Lint: `bundle exec rubocop`
- Security scan: `bundle exec brakeman --force --no-pager`
- Dependency audit: `bundle exec bundler-audit check --update`
- Terraform format: `terraform fmt -check -recursive terraform`
- Terraform validate (no backend): `(cd terraform && terraform init -backend=false -input=false && terraform validate)`
- Local server (demo mode):
  ```bash
  set -a && source .env.example && set +a && bundle exec puma -b tcp://0.0.0.0:8080
  ```
