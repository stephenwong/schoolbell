# ADR 017: Shared Firestore Rate-Limit Store

## Status

Accepted

## Date

2026-12-22

## Context

ADR-007 adopted Rack::Attack throttles and in-process Fail2Ban bans, recording the trade-off that bans are "scoped per Cloud Run instance (not globally shared across instances), which is an acceptable trade-off for `max-instances=2`". A later static ARTEX preparation (finding F-002) showed the concrete cost of that trade-off: counters are split across the two instances and reset entirely when an instance is replaced or the service scales to zero, so effective per-IP limits are multiples of the configured ones and bans evaporate on instance churn.

Options evaluated:

- **Keep per-instance memory:** Zero new cost, but the configured limits remain advisory rather than enforced.
- **Managed Redis/Memorystore:** The conventional shared store, but a new billable service and operational surface on a deliberately free-tier deployment.
- **Firestore-backed store:** Reuse the existing transactional document store and runtime service account, following the `UsageCounterStore` pattern already in production.

## Decision

Back Rack::Attack with `SchoolBell::Store::RateLimitStore` in the `{prefix}rate_limits` collection, exposed as `FirestoreRepo#rate_limits` and wired into `RateLimiter.configure!` from `App.rack_app`. Entries are keyed by SHA-256-hashed cache keys and always carry `value` plus `expires_at` (caller TTL, or a seven-day fallback for permanent entries); increments run in Firestore transactions and preserve a live entry's expiry, as `MemoryStore` does. The one deliberate divergence is the fallback: permanent entries expire after seven days instead of living forever, so the TTL policy can reclaim them. Terraform manages an `expires_at` TTL policy for the collection alongside the existing app collections. ADR-007's scanner-detection rules, thresholds, and responders are unchanged; only the storage substrate moves.

> **Operational note (ADR-024):** Static asset requests no longer use this store. Their throttle counts in a per-instance `MemoryStore` and they skip the scanner-ban check, because parallel assets on one page load contended on a single counter and returned 503. All other throttles and scanner bans still use this store. This also supersedes the statement below that `MemoryStore` remains only as a unit-test/default double.

> **Amendment note (2026-12-24):** "Per IP" now means per IPv4 address or per IPv6 `/64`. One home connection has a whole `/64` and can use a new address in it for every request, so counting single IPv6 addresses gave no real limit.

## Rationale

- **Limits become global and durable:** One counter and ban set serves every instance and survives scale-to-zero, which is the invariant ADR-007 intended.
- **No new infrastructure:** The runtime account already holds `roles/datastore.user`, and the transactional increment pattern is proven by the Gemini quota counter.
- **Bounded cost:** Each throttle check is one small transaction on a low-traffic family app; documents self-delete via the TTL policy.
- **Trade-offs accepted:** Firestore is now a hard dependency of the limiter path (as it already is for authenticated data paths), and `MemoryStore` remains only as the unit-test/default double when no store is injected.

## Consequences

- **Positive:** Configured throttles and scanner bans hold across instances and restarts; the F-002 finding retires.
- **Negative:** Every counted request adds a Firestore transaction, and a Firestore outage now degrades rate limiting together with the data paths that share the dependency. Store errors are not masked by a silent per-instance fallback, so misconfiguration fails visibly in logs and specs.
- **Follow-ups:** The `{prefix}rate_limits` TTL policy is applied by the next Terraform apply; no manual per-environment step is required.
