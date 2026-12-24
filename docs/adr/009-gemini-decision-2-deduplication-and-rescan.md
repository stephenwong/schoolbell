# ADR 009: Gemini Decision 2 Deduplication, Relevance Gating, and Rescan

## Status

Accepted

## Date

2026-12-19

## Context

School newsletters frequently repeat upcoming events across consecutive issues (often with slightly different wording, updated times, or extra permission details), echo weekly routines as one-off reminders, and include low-value notices or promotional items that clutter the review queue. Previously, deduplication relied solely on exact fingerprint matching (`Calendar::Deduper`), and previously scanned newsletters could not be re-processed without bypassing caching manually.

Key options evaluated:

- **Pure-Ruby fuzzy string matching only**: Zero API cost and fast, but brittle against paraphrased titles, date shifts, and event-to-routine overlap (e.g., a weekly Sports Day reminder matching a recurring routine).
- **Expanding the extraction Gemini prompt with existing DB items**: Inflates prompt size, couples untrusted raw HTML directly to existing Firestore records, and mixes extraction with deduplication responsibilities.
- **Separate post-extraction `gemini-decision-2` Decisions API stage with pure-Ruby fallback**: Keeps raw newsletter HTML isolated from existing records, uses bounded calibrated decisions only when exact matching cannot resolve ambiguity, and degrades gracefully when disabled or unavailable.

## Decision

Introduce a post-extraction `gemini-decision-2` Decisions API stage (`POST /v1beta/decisions`) implemented via `Extraction::DecisionsClient` and `Calendar::DuplicateMatcher` with a pure-Ruby fallback, configured via `GEMINI_DECISION_MODEL`:

- **Sanitized boundary**: Runs **after `Extraction::Sanitizer`** and only sends clean, bounded item summaries paired with opaque short IDs (`e0`, `r0`, etc.)—never raw newsletter HTML or Firestore document fingerprints.
- **Shared quota enforcement**: Shares the existing atomic `Ingestion::QuotaBreaker` (`MAX_DAILY_GEMINI_CALLS`), failing closed to the pure-Ruby fallback when the daily cap is reached or the Decisions API is disabled/unavailable.
- **Exact-match fast path & semantic matching**: Resolves exact matches locally with **0 API calls**. For remaining candidates, evaluates:
  - Event-to-event deduplication (auto-merge at `>= 0.85`, possible duplicate flagged at `0.45..0.85` with manual merge via `POST /notices/:fp/merge`).
  - Routine-to-routine deduplication.
  - Event-to-routine overlap suppression (e.g., weekly Sports Day reminders already covered by a recurring routine).
  - Calibrated relevance gating (`noul < 0.35` auto-dropped and logged without PII; `0.35..0.70` flagged `needs_review`).
- **Smart merge semantics**: Preserves existing `status`, `sync_status`, and `cal_event_id`; enriches blank fields without wiping user edits; and sets `details_updated: true` when an already-approved event gains new or changed details.
- **Newsletter rescan route**: Adds `POST /newsletters/:sha256/rescan` (`force_retry: true`) to allow re-running extraction and decisioning on previously scanned newsletters while preserving existing event statuses.

> **Amendment note (2026-12-24):** Events merge automatically from 0.75, not 0.85, so 0.45 to 0.75 is what gets flagged. The limit was lowered on 2026-12-22 to catch more variations of a title. The current limits are in `Dedup::DedupPolicy` and [the AI runbook](../runbooks/ai-extraction.md#change-how-duplicates-are-found).

## Rationale

- **Defense-in-depth data isolation**: Running after `Extraction::Sanitizer` with opaque short IDs prevents prompt injection from raw HTML and avoids leaking internal Firestore fingerprints to the Decisions API.
- **Controlled cost and latency**: The exact-match fast path skips API calls whenever deterministic matching suffices, and sharing `QuotaBreaker` keeps all Gemini usage under a single daily cost cap.
- **Graceful degradation**: Falling back to pure-Ruby matching ensures ingestion continues reliably if quota is exhausted or the Decisions endpoint errors.
- **Safer review UX**: Auto-merging high-confidence duplicates, flagging borderline pairs (`0.45..0.85`), and marking `details_updated: true` reduces parent review fatigue without silently discarding user edits or approved calendar syncs.

## Consequences

- **Positive**: Fewer duplicate event cards across weekly issues, suppression of redundant event reminders for recurring routines, cleaner review queues via calibrated relevance gating, and one-click rescanning of previously ingested newsletters.
- **Trade-offs**: Adds a second Gemini API call class (`POST /v1beta/decisions`) that shares `MAX_DAILY_GEMINI_CALLS`, so high-volume ingestion may reach the daily cap sooner if many ambiguous pairs appear.
- **New configuration & routes**: Adds `GEMINI_DECISION_MODEL`, `POST /notices/:fp/merge` for manually merging flagged duplicate pairs, and `POST /newsletters/:sha256/rescan` for forced re-ingestion.

> **Amendment note (2026-12-24, ADR-030):** The same model is now reached through OpenRouter (`POST /api/v1/decisions`), not from Google directly. `GEMINI_DECISION_MODEL` is now `DECISION_MODEL`. ADR-030 (AI models through OpenRouter) has the reasons. The other decisions stand.
