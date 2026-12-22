# ADR 012: Modular Refactor Boundaries and Shared Helpers

## Status

Accepted

## Date

2026-12-21

## Context

The whole-repo refactor review identified duplicated validation, routing support, calendar text/date helpers, store retention and merge policy, and boundary leaks between extraction, ingestion, calendar, and store layers. The application needed shared, dependency-light modules without changing runtime behavior, security invariants, or public APIs.

## Decision

1. **Neutral shared modules**: `ValidationConstants` owns canonical limits, regexes, weekdays, reminder defaults, and date/time clamping rules; `TextScrub` owns `CONTROL_AND_BIDI_REGEX`/`HTML_TAG_REGEX`, `scrub_string`, and `strip_html_tags`; `YearGroups` owns year-group allowlists, aliases, normalization, and filtering; `Calendar::TextCleaner` and `Calendar::WallClock` own calendar text/date helpers; `SessionKeys` owns session key names; `Security::HostPattern` owns the shared hostname regex; `QuotaErrors` aliases the canonical `Ingestion::QuotaError`/`QuotaExceededError` classes so log class names stay unchanged.
2. **Explicit route support modules**: `RouteParams`, `RouteResponses`, and `CalendarSyncAction` are included deliberately by route modules instead of relying on sibling handler mixin order.
3. **Store schema and policy boundaries**: `CollectionHelpers` owns shared upsert hooks, retention math, and calendar-linked checks; `Notice::Normalizer` and `Notice::MergePolicy` own pure notice normalization/merge rules while `NoticeStore` and `NoticeStoreMergeOps` remain public facades; `UsageCounterStore` owns the quota counter schema and atomic bounded increment, injected into `QuotaBreaker` from `Container`.
4. **Composition contract**: `Container::DEP_KEYS` and `validate_deps!` enforce the dependency key contract across production, test fakes, and overrides.

## Rationale

- **Behavior preservation**: Pure helper modules keep existing public APIs and Firestore schemas intact while making duplicated policy testable in isolation.
- **Clear dependency direction**: Stores do not depend on ingestion/view code, calendar helpers do not require stores, and route handlers depend on lower-level support modules rather than sibling route handlers.
- **Security and policy integrity**: Quota checks remain atomic and fail closed, AI output still passes through the sanitizer, and calendar/merge invariants are unchanged.

## Consequences

- New shared validation, year-group, calendar, route, or store policy helpers should go into the corresponding neutral module rather than duplicating constants or private methods.
- `UsageCounterStore#increment_bounded!` is the sole quota-counter mutation path; `QuotaBreaker` receives a usage-counter store from `Container`.
- Tests for pure helpers live beside their owning module or mirror the owning file (`spec/store/notice/`, `spec/validation_constants_spec.rb`, `spec/year_groups_spec.rb`, `spec/calendar/field_lookup_spec.rb`), while existing facade specs remain green and `spec/render_contract_spec.rb` covers server-rendered HTML/JS contracts.
