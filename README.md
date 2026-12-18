# SchoolBell

**SchoolBell** turns Australian school newsletter PDFs into reviewed, deduplicated Google Calendar events. Upload a PDF or paste a newsletter URL, review Gemini-extracted dates and action items in a fast HTMX queue, and sync approved events to a shared family Google Calendar.

---

## Architecture

```mermaid
flowchart LR
    U["Parent Browser (HTMX)"] -->|"HTTPS + OAuth2 (PKCE)"| CR["Cloud Run (Ruby 4.0.10 + Roda + Puma)"]
    CR -->|"1. Pinned-IP HTTPS fetch"| PDF["School Newsletter PDF"]
    CR -->|"2. Atomic daily quota check"| FS[("Firestore (Prefix-isolated)")]
    CR -->|"3. Structured JSON (x-goog-api-key)"| GEM["Gemini API"]
    CR -->|"4. AES-256-GCM OAuth tokens"| FS
    CR -->|"5. Idempotent patch/insert"| GCAL["Google Calendar API"]
```

### Why Ruby 4.0.10 + Roda?

- **Routing-tree performance & safety**: [Roda](docs/adr/001-roda-over-sinatra.md) routes requests through a single-pass tree where authentication and allowlist gates wrap inner routes structurally, rather than relying on flat regex lists or global before-filters.
- **Fast cold starts on Cloud Run**: With `min-instances=0` (scale-to-zero) and `512Mi` memory, Roda + Puma + Erubi + vendored HTMX (`public/htmx.min.js`) boots in tens of milliseconds with zero Node/webpack build step.
- **No native PDF/OCR binaries**: [Gemini Structured JSON](docs/adr/002-gemini-structured-json.md) handles arbitrary newsletter layouts, paired with a pure-Ruby bounded PDF scanner so `poppler`/`ghostscript` never enter the container image.

---

## Security Invariants

SchoolBell is designed with defense-in-depth for a 2-parent household deployment:

1. **Pinned-IP SSRF Protection (`SchoolBell::Ingestion::UrlFetcher`)**
   - Enforces `https://` on port `443` only, with a maximum of 3 redirect hops (every hop re-validated).
   - Performs a single `Resolv` DNS lookup, normalizes IPv4-mapped IPv6 addresses, and blocks loopback (`127.0.0.0/8`, `::1`), RFC 1918 private ranges, link-local (`169.254.0.0/16`, `fe80::/10`), ULA (`fc00::/7`), CGNAT (`100.64.0.0/10`), and unspecified (`0.0.0.0/8`, `::`).
   - Pins the validated IP via `Net::HTTP#ipaddr=` while preserving the `Host` header and TLS SNI (preventing DNS rebinding), and aborts streaming reads above `10 MiB` regardless of `Content-Length`.
2. **Unified 2-User `ALLOWED_EMAILS` Gate (`SchoolBell::Auth::AllowlistGate`)**
   - Google OAuth2 uses PKCE (`S256`), cryptographic `state` + `nonce`, and verifies the Google ID token (`iss`, `aud`, `exp`, `iat`, `nonce`, JWKS signature, `email_verified == true`) **before** touching Firestore.
   - Evaluates `ALLOWED_EMAILS` using constant-time `Rack::Utils.secure_compare` across **every** configured address (no short-circuit timing leak).
   - Verifies granular consent for `https://www.googleapis.com/auth/calendar.events`.
3. **AES-256-GCM Token Encryption (`SchoolBell::Auth::TokenCipher`)**
   - OAuth refresh/access tokens are encrypted at rest in Firestore using AES-256-GCM with a fresh 12-byte random IV per write, AAD bound to `"oauth_tokens:#{sub}"`, and `key_version` verification on decrypt.
4. **Bounded PDF & Untrusted AI Output**
   - `PdfValidator` checks `%PDF-` header, `%%EOF` trailer, `<= 10 MiB`, and `<= 50` pages without decompressing `FlateDecode` streams (immune to PDF bombs).
   - `Sanitizer` treats Gemini JSON as untrusted: strips HTML and unallowlisted URLs, validates `YYYY-MM-DD`/`HH:MM`, bounds string lengths, and flags `confidence < 0.7` as `needs_review`.
5. **Cost Caps, CSP & Data Isolation**
   - `QuotaBreaker` enforces `MAX_DAILY_GEMINI_CALLS` (`<= 50` in production) via an atomic Firestore transaction and fails closed on error ([ADR 003](docs/adr/003-cost-caps-and-wif.md)).
   - Strict CSP (`script-src 'self'`, no inline scripts), `Rack::Attack` rate limiting, log redaction, and deny-all `firestore.rules` for client SDKs.

---

## Local Quickstart (`docker-compose.yml`)

1. **Start the app + Firestore Emulator (`8085`)**:
   ```bash
   docker compose up --build
   ```
   The app listens on `http://localhost:8080` using `.env.example` defaults and `FIRESTORE_EMULATOR_HOST=firestore:8085` with `FIRESTORE_PREFIX=local_`.

2. **Demo Mode (Zero External Calls)**:
   Use the built-in sample newsletter (`public/sample_newsletter.pdf` / `public/sample_extracted.json`) to exercise the review queue locally without a live Gemini API key.

3. **Run Tests & Security Checks Locally**:
   ```bash
   bundle exec rubocop
   bundle exec brakeman --force --no-pager
   bundle exec bundler-audit check --update
   bundle exec rspec
   ```

---

## Cloud Run Deployment & Rollback

### Initial GCP Bootstrap

Run the idempotent bootstrap script once to enable APIs, create Artifact Registry, Firestore, least-privilege service accounts, Secret Manager placeholders, and keyless GitHub Actions Workload Identity Federation:

```bash
PROJECT_ID=my-gcp-project GITHUB_REPO=owner/schoolbell ./scripts/bootstrap.sh
```

Populate each Secret Manager secret (e.g. `GEMINI_API_KEY`, `ALLOWED_EMAILS`, `TOKEN_ENCRYPTION_KEY`, `SESSION_SECRET`, `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `DEFAULT_CALENDAR_ID`) and set the repository variables printed by `bootstrap.sh` in GitHub Actions.

### Automated CI/CD

[`.github/workflows/ci-cd.yml`](.github/workflows/ci-cd.yml) runs a 3-stage pipeline with all GitHub Actions pinned by 40-character commit SHA:
1. `ci`: `gitleaks`, `rubocop`, `brakeman --force --no-pager`, `bundler-audit check --update`, and `rspec`.
2. `deploy-staging`: Keyless WIF auth, builds and pushes `:<github.sha>` to Artifact Registry, deploys `schoolbell-staging` (`FIRESTORE_PREFIX=staging_`).
3. `promote-prod`: Requires `production` environment approval, promotes the exact same `:<github.sha>` image to `schoolbell-prod` (`FIRESTORE_PREFIX=prod_`).

### Instant Rollback

List recent Cloud Run revisions and shift 100% of traffic back to a known-good revision:

```bash
gcloud run revisions list --service=schoolbell-prod --region=australia-southeast1
gcloud run services update-traffic schoolbell-prod \
  --region=australia-southeast1 \
  --to-revisions=schoolbell-prod-00001-abc=100
```

---

## Architecture Decision Records

- [ADR 001: Roda over Sinatra and Rails](docs/adr/001-roda-over-sinatra.md)
- [ADR 002: Gemini Structured JSON Extraction over OCR + Regex](docs/adr/002-gemini-structured-json.md)
- [ADR 003: Daily Cost Caps (Quota Breaker) and Keyless WIF CI/CD](docs/adr/003-cost-caps-and-wif.md)
