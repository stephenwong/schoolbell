# ADR 018: Validated Forwarded-Host Chain

## Status

Accepted

## Date

2026-12-22

## Context

Firebase Hosting rewrites every path to the Cloud Run service (ADR-005/ADR-013), so proxied requests arrive with a `*.run.app` `Host` and the original hostname in `X-Forwarded-Host`. `RequestGuard` honoured that last forwarded host for `internal`/`localhost`/`*.run.app` Hosts based on the hostname suffix alone. The Cloud Run service is deployed with public ingress and an `allUsers` invoker grant because the Hosting rewrite invokes it without a user identity; that platform behaviour has not been staging-verified for restricted ingress, so this ADR does not change Terraform ingress. The consequence is that direct callers to the service hostname could forge `X-Forwarded-Host` and pass the Host allowlist (ARTEX preparation finding F-001). The public demo must remain unauthenticated, but it is served through the Firebase hostname and needs no direct-origin access.

## Decision

Honour the forwarded-host fallback only when the request chain validates: the rightmost parseable `X-Forwarded-For` entry (or `REMOTE_ADDR` when no usable entry exists) must fall inside the configured `TRUSTED_PROXY_CIDRS` networks, parsed once when the guard is constructed. Direct `Host` matching, the empty-allowlist bypass, and the `/healthz` exemption are unchanged. Production configuration now requires non-empty `TRUSTED_PROXY_CIDRS` at boot, because production always sets an allowed host and always arrives via the proxied hostname; failing at boot is safer than failing every request with 403.

## Rationale

- **Same trust anchor as rate limiting:** ADR-011 already trusts leftward forwarded hops only when the rightmost entry is a configured Google fronting range. The Host fallback now uses that same anchor instead of a hostname suffix any caller can present.
- **Forged left entries are ignored:** Only the last valid entry (or the peer) is consulted, so appending a trusted-looking address earlier in the chain does not help a direct caller.
- **Demo unaffected:** Requests arriving via Firebase Hosting end their chain in a Google fronting range and keep reaching the unauthenticated demo exactly as before.
- **Ingress left unchanged deliberately:** Restricting Cloud Run ingress or removing the public invoker could break the Hosting rewrite and take the site down; that change needs staging evidence first and is recorded as a follow-up, not assumed here.

## Consequences

- **Positive:** Forged forwarded-host requests to the direct Cloud Run hostname are rejected with 403 `invalid_host`; the Host allowlist is again an edge control rather than a caller-supplied assertion.
- **Negative:** If the live Firebase-to-Cloud-Run chain ever stops ending in a configured range, proxied traffic fails closed with 403s. A post-deploy smoke test of the public hostname (demo page and login redirect) is required, and rollback is reverting this change.
- **Residual risk:** A caller whose appended address itself falls inside the broad configured Google ranges can still pass the chain check. That is the same accepted trust model as `TRUSTED_PROXY_HOPS=2` rate limiting, narrowed from "anyone" to "Google-range origins".
- **Follow-ups:** Verify the public hostname after deploy; evaluate restricted Cloud Run ingress in staging and adopt it only with evidence the Hosting rewrite still works.

> **Amendment note (2026-12-22, #138):** The Decision sentence "Direct `Host` matching, the empty-allowlist bypass, and the `/healthz` exemption are unchanged" is superseded prospectively: when trusted proxy networks are configured, a direct allowlisted `Host` also requires `trusted_chain?` (the rightmost parseable `X-Forwarded-For` entry, or the peer, inside `TRUSTED_PROXY_CIDRS`); the `/healthz` exemption and the empty-networks development path remain exempt. A caller-asserted `Host` alone no longer proves Firebase fronting. Mandatory post-deploy smoke gate before relying on this in production: probe in staging first, then verify the Firebase hostname returns 200 for `/demo` and `/healthz`, and a direct `*.run.app` request with a forged allowlisted `Host` returns 403. All other ADR-018 decisions stand.
