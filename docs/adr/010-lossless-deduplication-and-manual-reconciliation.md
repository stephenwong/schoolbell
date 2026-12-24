# ADR 010: Lossless Deduplication, Year-Drift Guard, and Manual Reconciliation

## Status

Accepted

## Date

2026-12-19

## Context

School newsletters frequently repeat the same event across multiple sections (summary tables, body paragraphs, and flyers) and occasionally omit the year on dates (e.g., `"10 Dec"`). Previously:

1. `DuplicateMatcher` only compared extracted events against existing Firestore documents, not against each other within the same newsletter.
2. `Deduper.fingerprint` hashed raw punctuation and volatile fields (`location`, `start_time`, `year_groups`), causing slightly different mentions to create separate documents.
3. The Decisions API `choice` question split probability mass across multiple existing copies of the same event, preventing any single candidate from reaching the auto-merge threshold.
4. Merges only filled blank fields and discarded alternative quotes and section names.
5. `Sanitizer` validated ISO date syntax without guarding against past-year LLM drift (e.g., emitting `2025` for a `2026` newsletter).
6. Parents had no manual UI to merge unflagged duplicate clusters or permanently delete bogus skipped records.

## Decision

1. **Intra-batch & canonical-key deduplication**: Keep `Deduper.fingerprint` unchanged for Firestore document ID compatibility. Add `Deduper.normalize_title` and `Deduper.canonical_key` (`[normalized_title, start_date]`) for same-day exact pre-passes in both `DuplicateMatcher` and `NoticeDeduplicator`, and consolidate repeated events within a single newsletter before querying Firestore.
2. **Probability-splitting aggregation**: Add `DecisionEnricher#extract_duplicate_choice` to compute `dup_prob = 1.0 - probs["new_item"]` and select the highest-probability candidate when a probability distribution is returned.
3. **Extraction prompt & sanitizer year-drift guard**: Instruct Gemini to consolidate intra-newsletter mentions and resolve yearless dates against the newsletter year / current date. In `Sanitizer`, shift past-year dates to the newsletter's `anchor_year` (verifying quoted weekdays and preserving explicit past-year quotes and Feb 29 safety), shifting `end_date` and `deadline` when they share the same drifted year.
4. **Lossless merges & `mentions` persistence**: Store up to 5 deduplicated `{ quote, section_name, newsletter_sha256 }` entries in `mentions`, prefer the longer `source_quote`, clear `all_day: false` when a concrete `start_time` arrives, enrich blank fields, and union `year_groups`.
5. **Manual reconciliation & skipped-notice cleanup**: Add `POST /notices/merge_batch` (backed by a toolbar **Select to merge** mode and strict-CSP native `<dialog>` field picker), `POST /notices/:fp/delete` (skipped-only guard), and `POST /notices/clear_skipped`.

> **Amendment note (2026-12-24):** Decision 2's combined score, `1.0 - probs["new_item"]`, no longer merges events. A new event is merged only when one saved event reaches the limit by itself. The combined score can only flag it as a possible duplicate, because it says that a copy exists without saying which one. For Decision 3, ADR-028 (yearless dates) now says how a date without a year gets its year. For Decision 4, ADR-029 (combining mentions) now says which details may be combined.

## Rationale

- Keeping `Deduper.fingerprint` stable avoids migrating existing Firestore document IDs while `canonical_key` catches formatting and venue differences deterministically without spending API quota.
- Aggregating `1.0 - probs["new_item"]` eliminates the feedback loop where 2–3 existing duplicates prevent future mentions from matching.
- Storing `mentions` directly on the merged notice document keeps reads single-document and avoids extra Firestore queries or indexes.
- Guarding `delete` to `status == "skipped"` ensures Google Calendar events linked to approved notices are never orphaned.

## Consequences

- Fewer duplicate events and fewer past-year extraction errors enter the Events queue.
- Merged notices retain full multi-section context via a collapsible mentions drawer on `_notice_card.erb`.
- Parents can manually reconcile unflagged duplicates in one batch and permanently purge bad skipped extractions.
