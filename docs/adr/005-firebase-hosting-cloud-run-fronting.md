# ADR 005: Firebase Hosting Fronting Cloud Run

## Status

Accepted

## Date

2026-12-19

## Context

Cloud Run's auto-generated service URL (`https://schoolbell-prod-<hash>-ts.a.run.app`) is difficult to read and share, and we do not own a custom domain for SchoolBell.

Options evaluated:
- **Cloud Run Domain Mapping**: Free on GCP, but requires purchasing and managing a custom domain.
- **Global External Application Load Balancer**: Supports custom domains and WAF, but incurs a fixed monthly cost (~\$18+/month) that violates our low-cost budget.
- **Firebase Hosting rewrite to Cloud Run**: Free on the Spark tier, provides a clean `https://<project-id>.web.app` URL with automatic HTTPS, and supports adding a custom domain later without changing the app.

## Decision

Front the `schoolbell-prod` Cloud Run service in `australia-southeast1` with Firebase Hosting via `firebase.json` (`rewrites` matching `**`), and rename the Roda session cookie from `schoolbell.session` to `__session`.

## Rationale

- **Zero fixed cost**: Firebase Hosting's free Spark tier eliminates the need for a Cloud Load Balancer or a purchased domain while providing a clean `.web.app` hostname and managed TLS.
- **Single security-header source of truth**: Setting `"ignore": ["**"]` in `firebase.json` ensures all requests (including static assets) are forwarded to Cloud Run so `SchoolBell::Security::Headers` (strict CSP, HSTS, `X-Frame-Options`) and `Rack::Attack` apply uniformly without duplicating header config.
- **Cookie forwarding invariant**: Firebase Hosting strips all cookies except `__session` when proxying requests to Cloud Run. Renaming the Roda session cookie key to `__session` preserves OAuth (`state`, `nonce`, PKCE verifier), login sessions, and CSRF protection.

## Consequences

- Production is reachable at `https://<project-id>.web.app` (e.g., `https://schoolbell-sw01.web.app`).
- The session cookie name `__session` is now a deployment invariant and must not be renamed while Firebase Hosting fronts Cloud Run.
- `OAUTH_REDIRECT_URI` (and the Google Cloud OAuth 2.0 Client's Authorized redirect URIs) must use `https://<project-id>.web.app/auth/callback`.
