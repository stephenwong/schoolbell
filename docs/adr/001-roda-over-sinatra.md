# ADR 001: Roda over Sinatra and Rails

## Status

Accepted

## Date

2026-12-18

## Context

SchoolBell is a lightweight, single-household web application that ingests school HTML eNewsletters, runs Gemini structured extraction, presents a review queue via HTMX, and syncs approved notices to a shared Google Calendar. It runs on Google Cloud Run with `min-instances=0` (scale-to-zero) and a 512 MiB memory budget.

We evaluated three Ruby web frameworks:
1. **Ruby on Rails**: Full-stack MVC framework with ActiveRecord, ActionCable, and asset pipeline.
2. **Sinatra**: Minimalist DSL-based Rack microframework.
3. **Roda**: Routing-tree Rack toolkit with a plugin architecture.

## Decision

Use **Roda** (`4.x` on Ruby `4.0.10` + Puma).

## Rationale

- **Routing-tree efficiency**: Roda routes requests through a deterministic, single-pass routing tree (`r.on`, `r.get`, `r.post`) rather than iterating through a linear list of regexes on every request like Sinatra.
- **Explicit security boundaries**: Authentication and allowlist checks live in an outer `r.on` branch before inner routes are even reachable, making auth bypasses harder to introduce accidentally.
- **Built-in Rack plugins**: Roda ships `route_csrf`, `sessions`, `render` (Erubi/Tilt), and `json` in its core gem with zero external middleware sprawl.
- **Cold-start & footprint**: Roda boots in tens of milliseconds with minimal memory overhead (~35–50 MiB RSS), making scale-to-zero on Cloud Run responsive without paying for idle instances. Rails' boot time and memory footprint are unnecessary when Firestore (NoSQL) and HTMX (server-rendered HTML partials) eliminate ORM and SPA build complexity.

## Consequences

- No Rails generators or ActiveRecord migrations; schema validation and Firestore access are encapsulated in `SchoolBell::Store::FirestoreRepo`.
- All views are plain Erubi templates (`views/`) paired with vendored HTMX (`public/htmx.min.js`) and strict CSP (`script-src 'self'`).
