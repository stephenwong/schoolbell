# AGENTS.md

Instructions and conventions for coding agents working in **SchoolBell**.

## Architecture Overview

- **Runtime**: Ruby 4.0.10, Roda (`app.rb`), Puma, Erubi, vendored HTMX (`public/htmx.min.js`). No Node/webpack build step and no headless browser or native HTML parser binaries.
- **Ingestion & Extraction**:
  1. `SchoolBell::Ingestion::UrlFetcher` (`lib/ingestion/url_fetcher.rb`) — pinned-IP SSRF-safe HTTPS fetch for HTML eNewsletters (`fetch`, `<= 5 MiB`) and same-origin candidate flyer images (`fetch_image`, `<= 2 MiB`).
  2. `SchoolBell::Ingestion::HtmlExtractor` (`lib/ingestion/html_extractor.rb`) — pure-Ruby HTML validation, noise stripping, text extraction, heuristic flyer image filtering (up to 6 same-origin images), and SHA-256 hashing over cleaned text.
  3. `SchoolBell::Ingestion::QuotaBreaker` (`lib/ingestion/quota_breaker.rb`) — atomic daily Gemini call cap in Firestore (fails closed).
  4. `SchoolBell::Extraction::GeminiClient` (`lib/extraction/gemini_client.rb`) — single-call multimodal (text + flyer images) structured JSON extraction via Gemini API (`Schema::RESPONSE_SCHEMA`).
  5. `SchoolBell::Extraction::Sanitizer` (`lib/extraction/sanitizer.rb`) — treats AI output as untrusted; strips HTML/unallowlisted URLs, validates dates/times, bounds string lengths, flags `confidence < 0.7` as `needs_review`.
  6. `SchoolBell::Calendar::Deduper` & `SyncService` — idempotent Google Calendar sync.
  7. `SchoolBell::Store::FirestoreRepo` (`lib/store/firestore_repo.rb`) — prefix-isolated Firestore persistence.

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
5. **Keep Documentation Up to Date**: Update `README.md`, `AGENTS.md`, and relevant ADRs in `docs/adr/` whenever architecture, ingestion/extraction behavior, routes, security invariants, or workflows change.

## Security Invariants (Never Weaken)

- **SSRF Protection**: `UrlFetcher` must enforce `https://` on port `443`, max 3 re-validated redirect hops, single `Resolv` DNS lookup, IPv4-mapped IPv6 normalization, blocked private/loopback/link-local/CGNAT CIDRs, pinned IP via `Net::HTTP#ipaddr=`, HTML `Content-Type` validation, and bounded streaming reads (`MAX_BYTES`).
- **Allowlist & OAuth**: Constant-time `Rack::Utils.secure_compare` across all `ALLOWED_EMAILS`; PKCE (`S256`), `state`, `nonce`, and Google ID token verification before Firestore writes.
- **Token Encryption**: AES-256-GCM with fresh 12-byte random IV, AAD bound to `"oauth_tokens:#{sub}"`, and `key_version` checks.
- **CSP & HTMX**: Keep strict CSP (`default-src 'self'; script-src 'self'`, no `'unsafe-inline'`). Keep `<meta name="htmx-config" content='{"includeIndicatorStyles": false}'>` in `views/layout.erb`.
- **Untrusted AI Output**: Never bypass `Extraction::Sanitizer` before persisting or rendering extracted fields.

## Privacy & Test Fixtures Policy

- **Zero PII / School Identifiers in Git**: Any newsletter HTML or JSON fixtures checked into `spec/fixtures/` or `public/` **must** be thoroughly anonymized.
- Never commit real school names, suburbs, dioceses/parishes, staff or student names, emails, phone numbers, street addresses, or real school domains/URLs in fixtures, specs, views, placeholders, or documentation.
- Use fictional placeholders (e.g., *Wattle Grove Primary School*, `school.example.edu.au`).

## Useful Commands

- Run tests: `bundle exec rspec`
- Lint: `bundle exec rubocop`
- Security scan: `bundle exec brakeman --force --no-pager`
- Dependency audit: `bundle exec bundler-audit check --update`
- Local server (demo mode):
  ```bash
  set -a && source .env.example && set +a && bundle exec puma -b tcp://0.0.0.0:8080
  ```
