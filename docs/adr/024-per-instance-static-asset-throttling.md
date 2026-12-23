# ADR 024: Per-Instance Static-Asset Throttling

## Status

Accepted

## Date

2026-12-23

## Context

ADR-017 moved every Rack::Attack counter and scanner ban into the shared Firestore `rate_limits` store. Static assets were included: each CSS, JS and image request read the scanner-ban document, then incremented one per-IP `static/ip` counter in a transaction.

A first visit to `/demo` requests 25 assets at once, so they all contend on that one document. Some exhaust their retries or time out, and `RateLimitGuard` returns 503, leaving the page unstyled or its scripts missing. In the 14 days to 2026-12-23, all 29 production 503s were static assets, starting the day ADR-017 shipped, and the slowest asset took 19.9 seconds. ADR-022 recorded an early case. No request in that period was refused for exceeding a limit.

Options evaluated:

- **Raise the limit, still counted in Firestore:** The limit was never reached. With it tripled, 8–17 of 25 assets still failed locally.
- **Serve the asset when the store fails:** Visitors would still wait for the failure first.
- **Exempt static assets from rate limiting:** Fixes the failures, but leaves no cap on asset requests.
- **Count static assets in process memory:** Fixes the failures and keeps a cap, but per instance instead of shared.

## Decision

Static asset requests never use the shared store. A static asset request is a GET or HEAD whose path is in the exact `StaticAssets` allowlist.

- The `static/ip` throttle keeps its limit of 300 requests per 60 seconds per IP, but counts in a per-process `MemoryStore` through `RateLimiter::LocalThrottle`.
- The scanner blocklist skips static asset requests, so they do not read the ban document.

Everything else in ADR-017 stands: all other throttles, scanner probe counting and scanner bans use the shared Firestore store and still fail visibly with a 503.

## Rationale

- **Availability:** Public files no longer depend on Firestore, so a slow or unavailable store cannot break the page's styling or scripts.
- **Proportionate protection:** Assets are public, cacheable and cheap to serve. The shared counter cost at least two Firestore reads and one write per asset, more than serving the file.
- **Scanner defence is unchanged where it matters:** No allowlisted path matches a scanner pattern, so no probe goes uncounted, and static assets are served before any dynamic route runs.

## Consequences

- **Positive:** A cold page load makes no Firestore calls for its assets.
- **Negative:** The asset limit is per instance. With `max-instances=2` one IP can reach 600 asset requests a minute, and the count resets when an instance restarts.
- **Negative:** A banned IP can still fetch public static assets. It stays blocked on every other path.
- **Invariant:** Static asset requests must never read or write the shared rate-limit store. `spec/security/rate_limiter_spec.rb` enforces this, which also catches a rack-attack release that renames the `Throttle#cache` method `LocalThrottle` replaces.
