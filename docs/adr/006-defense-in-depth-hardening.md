# ADR 006: Defense-in-Depth Hardening

## Status

Superseded by ADR-011

## Date

2026-12-19

## Context

SchoolBell stores family session cookies, persists shared household preferences, and runs behind Firebase Hosting / Cloud Run reverse proxies. Several defense-in-depth gaps warranted tightening:

- Cookie-based sessions lacked server-side revocation, so signing out on one device or revoking access could not invalidate existing signed cookies.
- Household default year-group filters needed a validated, canonical server-side store rather than ad-hoc client state.
- Reverse-proxy client IP extraction (`X-Forwarded-For`) needed an explicit configurable hop count (`TRUSTED_PROXY_HOPS`) to avoid spoofing behind different proxy topologies.
- `docs/adr/005-firebase-hosting-cloud-run-fronting.md` included a concrete project URL example that should be anonymized to `<project-id>`.

## Decision

1. Add `SchoolBell::Store::SessionRevocationStore` (`{prefix}session_revocations`, keyed by `sub`) with atomic transactional `bump!` increments, a 7-day `expires_at` TTL, and a mutex-protected 5-second in-process read cache invalidated immediately on bump.
2. Add `SchoolBell::Store::SettingsStore` (`{prefix}settings`, document `family`) persisting `default_year_groups` strictly filtered against `ViewHelpers::PRIMARY_YEAR_GROUPS` in canonical order.
3. Introduce `TRUSTED_PROXY_HOPS` (default `1` in `.env.example`) for deterministic proxy-hop handling when resolving client IPs.
4. Keep documentation and ADR examples anonymized with placeholders such as `https://<project-id>.web.app`.

## Rationale

- **Low-latency revocation**: A 5-second in-process cache avoids a Firestore read on every authenticated request while still propagating revocations quickly across Cloud Run instances.
- **Strict input allowlisting**: Filtering `default_year_groups` against `PRIMARY_YEAR_GROUPS` ensures untrusted input cannot persist arbitrary strings into shared household settings.
- **Fail-safe proxy handling**: Explicit hop configuration prevents spoofed `X-Forwarded-For` headers from bypassing rate limiting.
- **Zero-identifier docs**: Replacing concrete project IDs keeps the repository free of environment-specific identifiers.

## Consequences

- `FirestoreRepo` exposes `settings` (`get_default_year_groups`, `save_default_year_groups`) and `session_revocations` (`session_min_version`, `revoke_sessions!`).
- Enable the Firestore TTL policy once per environment for `{prefix}session_revocations` on `expires_at` alongside `{prefix}notices`.
- Deployments behind additional reverse proxies should tune `TRUSTED_PROXY_HOPS` accordingly.
