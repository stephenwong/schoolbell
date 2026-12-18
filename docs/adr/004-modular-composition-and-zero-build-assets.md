# ADR 004: Modular Composition Root and Zero-Build Assets

## Status

Accepted

## Date

2026-12-19

## Context

As SchoolBell grew, `app.rb` accumulated both Roda routing and dependency-injection wiring, `lib/app_helpers.rb` mixed global `require_relative` boot manifests with the newsletter ingestion pipeline, `lib/route_handlers.rb` held three unrelated route domains, and `public/app.css` (1,042 lines) and `public/app.js` (240 lines) became monolithic. Earlier in `ee86597`, `GoogleOAuth` and `FirestoreRepo` had already been split internally, leaving a mix of monolithic and modular patterns across the repo.

We needed to keep every module focused and maintainable without introducing a Node/webpack build step, breaking strict CSP, or churning callers across the codebase.

## Decision

1. **Dedicated Composition Root (`SchoolBell::Container`)**: Move boot `require_relative` statements, dependency wiring (`build_default_deps`, `build_oauth`, `build_sync_factory`), and `DepsInjector` into `lib/container.rb`, keeping `app.rb` focused on Roda plugins, middleware, and top-level routing.
2. **Domain Orchestration & Route Splits**:
   - Extract newsletter ingestion orchestration into `SchoolBell::Ingestion::Pipeline` (`lib/ingestion/pipeline.rb`).
   - Split `lib/route_handlers.rb` into `lib/routes/demo_handlers.rb`, `lib/routes/auth_handlers.rb`, `lib/routes/admin_events_handlers.rb`, and `lib/routes/admin_newsletters_handlers.rb`.
   - Decompose `lib/store/` into `NewsletterStore`, `NoticeStore`, `OAuthTokenCollection`, and `UsageCounterStore` behind a backward-compatible `FirestoreRepo` `Forwardable` facade.
   - Separate `Auth::IdTokenVerifier` and `Auth::OAuthTokenStore` out of `GoogleOAuth`, sharing constant-time comparison via `Security::TokenCompare` (`lib/security/token_compare.rb`).
   - Extract `Calendar::EventBuilder` and `Calendar::FieldLookup` out of `Calendar::SyncService` and `Calendar::Deduper`.
3. **Zero-Build Modular Frontend Assets**: Split `public/app.css` into `public/css/{base,header,components,toolbar,notice-card,forms}.css` and `public/app.js` into `public/js/{filters,app}.js`, loaded directly via `<link>` and deferred `<script>` tags in `views/layout.erb`. Split `views/_notice_card.erb` into `_notice_card_skipped.erb` and `_notice_edit_drawer.erb` with shared `data-*` attributes from `ViewHelpers#notice_card_data_attrs`.

## Rationale

- **Clear boundaries & testability**: `Ingestion::Pipeline`, `Calendar::EventBuilder`, `IdTokenVerifier`, `OAuthTokenStore`, and individual Firestore stores can be unit-tested in isolation without booting the Roda app.
- **Zero build-step complexity**: Direct `<link>` and `<script defer>` tags keep the Docker image Node-free and preserve strict CSP (`default-src 'self'; script-src 'self'`, no `'unsafe-inline'`).
- **Low-churn compatibility**: `App` delegates factory methods to `Container`, and `FirestoreRepo` delegates to its 4 stores, avoiding unnecessary caller churn.

## Consequences

- New route domains go under `lib/routes/`; new cross-cutting dependencies are wired in `lib/container.rb`.
- Adding a stylesheet or script module requires updating `views/layout.erb` in cascade/load order (`filters.js` before `app.js`).
- `spec/store/` and `spec/routes/` mirror the decomposed module layout, and `spec/docs/adr_spec.rb` enforces ADR numbering, metadata, and indexing automatically.
