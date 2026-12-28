# Architecture Decision Records (ADRs)

This directory records the significant architectural, security, and operational decisions for **SchoolBell**.

## Index

| ADR | Title | Status | Date |
| :--- | :--- | :--- | :--- |
| [001-roda-over-sinatra.md](001-roda-over-sinatra.md) | Roda over Sinatra and Rails | Accepted | 2026-12-18 |
| [002-gemini-structured-json.md](002-gemini-structured-json.md) | Gemini Structured JSON Extraction over OCR + Regex | Superseded by ADR-030 | 2026-12-18 |
| [003-cost-caps-and-wif.md](003-cost-caps-and-wif.md) | Daily Cost Caps (Quota Breaker) and Keyless WIF CI/CD | Superseded by ADR-011 | 2026-12-18 |
| [004-modular-composition-and-zero-build-assets.md](004-modular-composition-and-zero-build-assets.md) | Modular Composition Root and Zero-Build Assets | Accepted | 2026-12-19 |
| [005-firebase-hosting-cloud-run-fronting.md](005-firebase-hosting-cloud-run-fronting.md) | Firebase Hosting Fronting Cloud Run | Superseded by ADR-013 | 2026-12-19 |
| [006-defense-in-depth-hardening.md](006-defense-in-depth-hardening.md) | Defense-in-Depth Hardening | Superseded by ADR-011 | 2026-12-19 |
| [007-autonomous-scanner-defense-hardening.md](007-autonomous-scanner-defense-hardening.md) | Autonomous Scanner Defense Hardening | Accepted | 2026-12-19 |
| [008-recurring-routines-extraction-and-sync.md](008-recurring-routines-extraction-and-sync.md) | Recurring Routines Extraction and Calendar Sync | Superseded by ADR-011 | 2026-12-19 |
| [009-gemini-decision-2-deduplication-and-rescan.md](009-gemini-decision-2-deduplication-and-rescan.md) | Gemini Decision 2 Deduplication, Relevance Gating, and Rescan | Accepted | 2026-12-19 |
| [010-lossless-deduplication-and-manual-reconciliation.md](010-lossless-deduplication-and-manual-reconciliation.md) | Lossless Deduplication, Year-Drift Guard, and Manual Reconciliation | Accepted | 2026-12-19 |
| [011-security-and-reliability-hardening.md](011-security-and-reliability-hardening.md) | Full-Repo Review Security and Reliability Hardening | Accepted | 2026-12-21 |
| [012-modular-refactor-boundaries-and-shared-helpers.md](012-modular-refactor-boundaries-and-shared-helpers.md) | Modular Refactor Boundaries and Shared Helpers | Accepted | 2026-12-21 |
| [013-terraform-managed-gcp-infrastructure.md](013-terraform-managed-gcp-infrastructure.md) | Terraform-Managed GCP Infrastructure and GitHub Actions Apply | Superseded by ADR-019 | 2026-12-21 |
| [014-newsletter-publication-date.md](014-newsletter-publication-date.md) | Newsletter Publication Date Extraction | Accepted | 2026-12-22 |
| [015-breaking-data-change-process.md](015-breaking-data-change-process.md) | Breaking Data Change Process for Firestore | Accepted | 2026-12-22 |
| [016-newsletter-heading-issue-identity.md](016-newsletter-heading-issue-identity.md) | Newsletter Heading Issue Identity | Accepted | 2026-12-22 |
| [017-shared-firestore-rate-limit-store.md](017-shared-firestore-rate-limit-store.md) | Shared Firestore Rate-Limit Store | Accepted | 2026-12-22 |
| [018-validated-forwarded-host-chain.md](018-validated-forwarded-host-chain.md) | Validated Forwarded-Host Chain | Accepted | 2026-12-22 |
| [019-least-privilege-deploy-identity-and-separated-wif-workflows.md](019-least-privilege-deploy-identity-and-separated-wif-workflows.md) | Least-Privilege Deploy Identity and Separated WIF Workflows | Accepted | 2026-12-22 |
| [020-adopt-before-insert-calendar-sync.md](020-adopt-before-insert-calendar-sync.md) | Adopt-Before-Insert Calendar Sync with Deterministic Event IDs | Accepted | 2026-12-22 |
| [021-latest-versions-over-pinning.md](021-latest-versions-over-pinning.md) | Latest Versions Over Version Pinning | Accepted | 2026-12-22 |
| [022-rest-clients-over-google-sdks.md](022-rest-clients-over-google-sdks.md) | Hand-Written REST Clients over the Google SDKs | Accepted | 2026-12-22 |
| [023-rescan-document-identity-and-duplicate-week-reconciliation.md](023-rescan-document-identity-and-duplicate-week-reconciliation.md) | Rescan Document Identity and Duplicate-Week Reconciliation | Accepted | 2026-12-23 |
| [024-per-instance-static-asset-throttling.md](024-per-instance-static-asset-throttling.md) | Per-Instance Static-Asset Throttling | Accepted | 2026-12-23 |
| [025-real-browser-ui-specs.md](025-real-browser-ui-specs.md) | Real-Browser UI Specs with Capybara and Cuprite | Accepted | 2026-12-23 |
| [026-rescan-of-a-reused-newsletter-link.md](026-rescan-of-a-reused-newsletter-link.md) | Rescan of a Reused Newsletter Link | Accepted | 2026-12-23 |
| [027-separate-duplicate-detection-module.md](027-separate-duplicate-detection-module.md) | Separate Duplicate Detection Module | Accepted | 2026-12-23 |
| [028-yearless-dates-from-the-newsletter-date.md](028-yearless-dates-from-the-newsletter-date.md) | Yearless Dates from the Newsletter's Own Date | Accepted | 2026-12-24 |
| [029-combining-mentions-without-losing-details.md](029-combining-mentions-without-losing-details.md) | Combining Mentions Without Losing a Date, Time or Edit | Accepted | 2026-12-24 |
| [030-ai-models-through-openrouter.md](030-ai-models-through-openrouter.md) | AI Models Through OpenRouter, Chosen by Tests | Accepted | 2026-12-24 |
| [031-to-do-reminders-in-google-calendar.md](031-to-do-reminders-in-google-calendar.md) | To-do Reminders in Google Calendar | Accepted | 2026-12-25 |
| [032-what-to-bring-or-wear.md](032-what-to-bring-or-wear.md) | What to bring or wear, and AI suggestions kept apart | Accepted | 2026-12-25 |
| [033-days-with-no-school.md](033-days-with-no-school.md) | Days with No School | Accepted | 2026-12-27 |
| [034-taking-items-out-of-google-calendar.md](034-taking-items-out-of-google-calendar.md) | Taking Items Out of Google Calendar | Accepted | 2026-12-28 |

Start new records from [000-template.md](000-template.md).

## When an ADR is Required

Create a new ADR (or supersede an existing one) whenever a change:

- Adds, replaces, or removes a framework, runtime, build step, datastore, or external API/service.
- Changes an authentication, authorization, encryption, CSP, SSRF, or secret-management invariant.
- Alters the ingestion/extraction pipeline, AI model/schema contract, or quota/cost-cap policy.
- Changes the persisted shape, document identity, or queried fields of Firestore documents (see [`../runbooks/breaking-data-change.md`](../runbooks/breaking-data-change.md)); purely additive/defaulted fields handled by store `normalize` do not require one.
- Introduces a major structural reorganization (new composition layer, module split, or repository layout convention).
- Changes deployment topology, CI/CD authentication (e.g., WIF), or scaling/budget constraints.

## Lifecycle Rules

- Valid statuses: `Proposed`, `Accepted`, `Deprecated`, `Superseded by ADR-NNN`.
- **Never silently rewrite an accepted decision.** If a decision changes, create a new sequentially numbered ADR and update the old ADR's `## Status` line to `Superseded by ADR-NNN`.
- Every ADR must be numbered sequentially (`001`, `002`, ...) with no gaps and indexed in the table above.
- Integrity (numbering, required sections, valid status/date, and index sync) is enforced automatically by `spec/docs/adr_spec.rb` during `bundle exec rspec`.
