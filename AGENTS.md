# AGENTS.md

Instructions and conventions for coding agents working in **SchoolBell**.

## Architecture

Read [docs/architecture.md](docs/architecture.md) before changing how the parts fit together. It has one short section per folder. These rules apply everywhere:

- **No build step:** Ruby 4, Roda, Erubi, vendored HTMX, plain CSS and plain JS. No Node, and no headless browser or native HTML parser in the runtime image.
- **Boot stays light:** `lib/container.rb` builds each dependency on first use. A new dependency goes in `DEP_KEYS`, and `spec/container_spec.rb` builds every one for real.
- **CSRF order:** `app.rb` sends the newsletters and settings routes to their handlers after `check_csrf!`. Those handlers have no check of their own, so never move them above it.
- **One read per request:** get family settings and newsletters through `RequestRecords`, not straight from the repo.
- **One owner per rule:** counts and past dates belong to `ItemCounts`, to-dos and reminders to `ToDos`, term weeks and school days to `TermCalendar`, days with no school to `NoSchool`, which days a routine falls on to `RoutineDays` and the words for them to `RoutineWords`, whether Google Calendar still matches a routine to `CalendarCopy`, taking an item or its to-do reminder out of Google Calendar to `CalendarRemoval`, the days off that This week lists to `DaysOff`, what falls on each day of This week to `WeekPlan`, what may be printed or copied from it to `WeekHandout`, newsletter sources to `NewsletterProvenance`, and duplicate limits to `Dedup::DedupPolicy`. In the browser, `filters.js` owns past dates and year filtering, `bulk-select.js` which ticked events the bar's Add and Skip buttons change, and `one-at-a-time.js` the run that adds events, takes them out of Google Calendar or updates routines.
- **Hidden words:** a page or button that lists, counts or changes events or routines must use `visible_notices`, `visible_routines` or `split_by_words` in `RequestRecords`. Only scanning, Clean up duplicates, the Getting started step and the rule for days with no school (`no_school_rule`) use the full lists, and the demo has no saved words. Add new pages and buttons to `spec/routes/hidden_words_drift_spec.rb`.
- **Search:** every filter pass must end with `SchoolBellSearch.refresh`, because moving cards clears the highlights.
- **Event IDs:** never change what goes into a fingerprint in `lib/dedup/deduper.rb`. Every saved event would become a new one.
- **Large files:** when a file takes on a second job, move that job into a folder with the same name as the file (ADR-027, the duplicate detection module and file layout). Length alone is not a reason to split.
- **Infrastructure:** Google Cloud resources and production settings live in `terraform/` (single source of truth). Secret values stay in Secret Manager and never go through Terraform state.
- **Breaking data changes:** follow `docs/runbooks/breaking-data-change.md` (ADR-015, the breaking-data-change process) before changing queried fields, document IDs, safety-critical fields or collection names.

## Backlog (Local-Only)

`working-docs/backlog/` is a local-only ranked backlog folder (gitignored — may be absent in fresh clones; treat absence as no backlog). Its `README.md` index holds entries with sequential `BL-NNN` IDs (backlog ID paired with its title) and a Status of `idea`/`triaged`/`planned`/`in-progress`/`done`/`dropped`; item detail/PRD/concept files live beside the index as `BL-NNN-<kebab-slug>.md`, linked via a Detail line. Status gates are mandatory: `planned` requires a grilled detail file (§§1–7 + `Grilled: ☑`) with a recorded rubber-duck plan APPROVE (`rubber-duck-review` skill, single-reviewer mode) **and** explicit user approval of the review findings — each review round is presented to the user and loops (address → re-review) until both the reviewer and the user approve (`Plan rubber-ducked: ☑` + `Plan user-approved: ☑` in the detail header, plus the `Code …` pair for `done`; see the backlog README template); `in-progress` requires the same gates, `done` additionally requires a code rubber-duck APPROVE with user approval in §7. Check it before proposing new features, append candidates during grilling, and flip an entry's Status in the same change that implements or drops it (the file itself is never committed). Integrity is validated locally by `spec/docs/backlog_spec.rb`, which skips when the file is absent.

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
5. **UI changes** (any change to `views/`, `public/css/` or `public/js/`): do this before the review in step 6.
   - Write the failing browser spec first, in `spec/browser/`. New UI behaviour gets a browser spec, not a CSS or JS text check.
   - Take font sizes, spacing and corner radii from the variables in `public/css/base.css`. `spec/assets/css_scale_spec.rb` rejects anything else. A new step or exception needs a reason, written in that spec.
   - Take screenshots with `SCREENSHOTS=1 bundle exec rspec spec/browser/pages_spec.rb`, then open the images of every affected page at all three widths, both as first seen and `-open`. Look for cut-off content, which the specs cannot catch inside cards.
   - Capture any changed state those images do not show, such as the Skipped tab or the merge dialog.
   - Pending browser specs do not count as checked, even though the run shows 0 failures. Install Chrome (`README.md`, Testing) and run them again.
   - Show the user the images that changed.
6. **Pre-commit rubber-duck review**: Before committing, load the `rubber-duck-review` skill and run it in single-reviewer mode over the change; do not launch `rubber-duck-reviewer` directly, because that skips validation. Each round is one fresh reviewer, then `finding-validator` on every blocking finding. Without skill support, follow those same steps by hand. Present the validated findings to the user before fixing anything and loop (address → re-review) until the reviewer APPROVEs and the user approves (or record a user waiver); commit only after both. For backlog items, record each round and the dual approval in the detail file §7 (Code review).
7. **Keep Documentation Up to Date**: Update `README.md`, `AGENTS.md`, `docs/architecture.md`, and relevant ADRs in `docs/adr/` whenever architecture, ingestion/extraction behavior, routes, security invariants, or workflows change.

## Keeping the Test Suite Small and Fast

- **Extend before adding**: Look for an example or table that already covers the behaviour, and add a row or an assertion to it. Test each rule once, at the lowest level that can prove it.
- **Tables**: When several examples differ only in their input, compare one hash of `{ name => result }` with another, so a failure shows which row broke and both values. Don't fold examples together only to lower the count.
- **Browser specs only for what needs a browser**: layout, JavaScript, focus and accessibility. Test everything else through a route or a plain object.
- **No fixed waits**: Never `sleep` to let a page catch up, and never expect `has_css?` to be false, which waits the full 5 seconds. Use `has_no_css?` or `count:`.
- **Prove it can fail**: Break the code and see the example fail before relying on it.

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
- **Scanner Defense & Request Guard**: Serve static files only via the exact `StaticAssets` allowlist with CDN cache headers (`public, max-age=3600, s-maxage=86400`; requests whose `?v=` matches the instance's current `StaticAssets` digest get `max-age=31536000, immutable` — digest-versioned URLs only, never bare paths; any other `?v=` gets `no-store`, so an old instance can't fill the CDN with the wrong version during a deploy). Static asset requests are throttled in memory per instance (300/60s per IP) and deliberately skip the scanner-ban check, so they must never read or write the shared Firestore rate-limit store (ADR-024). Keep `RequestGuard` active (HTTP method allowlist, query-string cap, Fetch Metadata checks, and `Host` allowlist).
- **Proxy Trust & Fail2Ban**: Keep `TRUSTED_PROXY_HOPS=2`, production `TRUSTED_PROXY_CIDRS` (default Google fronting ranges in `config/trusted_proxy_cidrs.txt`, read by Terraform and overrideable via the Terraform variable `trusted_proxy_cidrs`), and `SCANNER_BAN_ENABLED=true` so client IP extraction matches Firebase Hosting + Cloud Run and repeat scanners are temporarily banned. Rate limiting only steps left past validated IP entries when the rightmost entry matches `TRUSTED_PROXY_CIDRS`, and counts every address of one IPv6 `/64` as the same client; production config rejects missing CIDRs. `RequestGuard` requires `trusted_chain?` against `TRUSTED_PROXY_CIDRS` for a direct allowlisted `Host` when trusted networks are configured (`/healthz` and empty-networks development exempt), and allows last-hop `X-Forwarded-Host` fallback only for `internal`/`localhost`/Cloud Run `*.run.app` Hosts whose forwarded chain ends in `TRUSTED_PROXY_CIDRS` (ADR-018, as amended 2026-12-22). Boot sets `ENV["TZ"]` from validated `CALENDAR_TIMEZONE`; keep `tzdata` installed (already in Dockerfile).
- **Newsletter Host Allowlist**: Store real school newsletter hostnames only in Secret Manager via `ALLOWED_NEWSLETTER_HOSTS` (never committed to git; use `school.example.edu.au` in `.env.example`, specs, and docs).

## Privacy & Test Fixtures Policy

- **Zero PII / School Identifiers in Git**: Any newsletter HTML or JSON fixtures checked into `spec/fixtures/` or `public/` **must** be thoroughly anonymized.
- Never commit real school names, suburbs, dioceses/parishes, staff or student names, emails, phone numbers, street addresses, or real school domains/URLs in fixtures, specs, views, placeholders, or documentation.
- Use fictional placeholders (e.g., *Wattle Grove Primary School*, `school.example.edu.au`).

## Useful Commands

- Run tests: `bundle exec rspec` (browser specs only: `bundle exec rspec spec/browser`)
- The same tests faster, as CI runs them. Both must pass:
  ```bash
  bundle exec rspec --exclude-pattern 'spec/browser/**/*_spec.rb'
  ```
  ```bash
  ls -S spec/browser/*_spec.rb | SKIP_COVERAGE_MINIMUM=1 xargs -P 4 -n 1 bundle exec rspec
  ```
- Lint: `bundle exec rubocop`
- Security scan: `bundle exec brakeman --force --no-pager`
- Dependency audit: `bundle exec bundler-audit check --update`
- Terraform format: `terraform fmt -check -recursive terraform`
- Terraform validate (no backend): `(cd terraform && terraform init -backend=false -input=false && terraform validate)`
- Local server (demo mode). Every page needs Firestore, so start the emulator first, in its own terminal (`docs/runbooks/run-locally.md` covers Docker and real sign-in):
  ```bash
  gcloud emulators firestore start --host-port=127.0.0.1:8085
  ```
  ```bash
  set -a && source .env.example && set +a && FIRESTORE_EMULATOR_HOST=127.0.0.1:8085 bundle exec puma -b tcp://127.0.0.1:8080
  ```
