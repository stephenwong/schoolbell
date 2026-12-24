# Security Policy

## Reporting a Vulnerability

If you discover a security vulnerability in SchoolBell, please report it privately rather than opening a public GitHub issue.

- **Preferred method**: Use GitHub's [Private Vulnerability Reporting](../../security/advisories/new) on this repository.
- **What to include**: A description of the issue, reproduction steps, and the affected component or endpoint.

We aim to acknowledge reports within 48 hours and provide a fix or mitigation plan as quickly as possible.

## Security Architecture

SchoolBell is designed with defense-in-depth controls across ingestion, authentication, storage, and HTTP handling:

- **SSRF Protection (`SchoolBell::Ingestion::UrlFetcher`)**: Enforces `https://` on port `443`, host allowlisting (`ALLOWED_NEWSLETTER_HOSTS`), single DNS resolution with IPv4-mapped IPv6 normalization, blocking of private/loopback/link-local/CGNAT CIDRs, pinned IP connections (`Net::HTTP#ipaddr=`), max 3 re-validated redirect hops, a 15s/8s wall-clock deadline (capped by any caller deadline) enforced by a scoped `Timeout` bounding DNS resolution and the connect/header/body phase against the remaining budget, with retries disabled, bounded streaming reads (including redirect response draining capped at 64 KiB), `Content-Type` validation, and structured `ssrf_blocked` logging.
- **Untrusted AI Output Sanitization (`SchoolBell::Extraction::Sanitizer`)**: All Gemini API output is treated as untrusted—HTML and non-allowlisted URLs are stripped, dates/times are validated, string lengths are bounded, and low-confidence items (`< 0.7`) are flagged for review.
- **Authentication & Session Security**: Google OAuth 2.0 with PKCE (`S256`), `state`, `nonce`, and ID token verification (JWKS refresh only for signature/key errors); calendar scope re-verified on token refresh when the response includes `scope`; constant-time email allowlist comparison (`Rack::Utils.secure_compare`); and server-side session revocation backed by Firestore with a bounded 5s per-process read cache, fresh reads for new login sessions, and fresh reads for every state-changing request (including logout/disconnect) — GET/HEAD may lag a cross-instance revocation by up to 5s, mutations never do by design. Only one OAuth login flow is kept per cookie jar, so overlapping logins from multiple tabs fail closed and should be retried from a single tab.
- **Token Encryption**: Stored OAuth tokens are encrypted at rest with AES-256-GCM using a fresh 12-byte random IV, AAD bound to `"oauth_tokens:#{sub}"`, and `key_version` validation.
- **HTTP & Browser Hardening**: Strict Content Security Policy (`default-src 'self'; script-src 'self'`, no `'unsafe-inline'`), vendored HTMX, `RequestGuard` (HTTP method allowlist, query-string cap, Fetch Metadata checks, `Host` allowlist requiring a validated proxy chain (`trusted_chain?` against `TRUSTED_PROXY_CIDRS`) for a direct allowlisted `Host` when trusted networks are configured (`/healthz` and empty-networks development exempt), and validating last `X-Forwarded-Host` only for `internal`/`localhost` or Cloud Run `*.run.app` hosts with a chain ending in `TRUSTED_PROXY_CIDRS` (ADR-018, as amended 2026-12-22)), exact-allowlist static asset serving, and temporary IP bans for repeat scanners backed by a shared Firestore store (ADR-017); public static assets are exempt from bans and throttled in memory per instance (ADR-024). Rate limiting validates IP entries and only trusts leftward `X-Forwarded-For` hops when `TRUSTED_PROXY_HOPS > 1` and the rightmost entry matches configured `TRUSTED_PROXY_CIDRS` (production supplies validated Google fronting ranges).
- **Cost & Quota Protection**: Atomic daily Gemini API call cap in Firestore (`QuotaBreaker`) keyed by the configured `CALENDAR_TIMEZONE` local date that fails closed; all of the app's own logging passes through UTF-8/redaction/non-finite-safe structured JSON output. Puma also writes a plain line of its own about a malformed request, which `config/puma.rb` keeps to its first line so that it doesn't repeat the request's headers. The one exception is a request whose headers run on from its first line without a proper line ending, which no browser sends.
- **Automated Security Checks**: CI runs `brakeman`, `bundler-audit`, and secret scanning on every push to `main` and every pull request to it.
