# ADR 014: Newsletter Publication Date Extraction

## Status

Accepted

## Date

2026-12-22

## Context

The Recent Newsletters table identified issues only by the free-text
`newsletter_title` Gemini returns, whose format varies between issues, so rows
could not be scanned by date, term, or term week, duplicate weeks were
invisible, and the stored `parsed_at` scan timestamp was never an issue
identity (an issue scanned late would be mislabelled). The newsletter record
carried no structured publication date at all. ADR-002 established Gemini
structured-JSON extraction as the extraction mechanism; this record extends
that schema contract with one optional field. Options considered: derive the
issue date from the scan timestamp only; parse term/week/year out of the raw
title; ask Gemini for a date + term + week triplet; extract one publication
date and derive term/week deterministically in Ruby.

## Decision

Add one optional, nullable `newsletter_date` (ISO `YYYY-MM-DD`) field to the
Gemini response schema. The extraction prompt instructs the model to emit it
only for a full publication date explicitly printed on the newsletter, and to
use `null` rather than derive it from a title's term/week wording, a weekday,
event dates, a yearless printed date, or the Current date. On the extraction path the Sanitizer is
the only entrance to the store (direct store saves are addressed below):
strict ISO validation plus a plausibility
window of `(Date.today << 12)..(Date.today >> 12)` anchored to the scan date
(not the title-derived anchor year); anything else becomes `null`.
Term and week are never extracted or persisted — they are derived from the
effective date via `TermCalendar.week_group_for`. `NewsletterStore#normalize`
returns the effective date as an ISO8601 `String` or `nil`: the stored value
re-validated for strict ISO format on read (direct store saves bypass the
Sanitizer, so this catches malformed values but does not re-apply the
±12-month window), else the local (`getlocal`, process timezone from
`CALENDAR_TIMEZONE`) date of `parsed_at` for legacy and failed rows, with no
migration.

> **Amendment note (2026-12-24):** The list caps named under Consequences (100 newsletters, 500 notices and 500 routines) are gone. Newsletters, events and routines are now read page by page, so nothing is left out of the list, the duplicate check or the totals.

## Rationale

- One extracted date is the minimum trustworthy identity: a late-scanned issue
  keeps its true week, while the scan-date fallback keeps legacy rows labelled.
- Deriving term/week in Ruby from the existing NSW term table (ADR-007 lineage
  in `lib/term_calendar.rb`) avoids Gemini calendar arithmetic and a stored
  triplet that can disagree with itself or drift when term dates refresh.
- The prompt ban plus Sanitizer window close the two fabrication channels the
  pre-existing prompt opens for other fields (yearless-date resolution against
  the Current date, and term/week titles with no printed date), either of
  which would otherwise pass a bare format check.
- Persisting the extracted date (rather than deriving at render only) gives
  later source/term filtering (BL-004) data that does not change when a row is
  rescanned, and explicit-clear semantics on re-ingest prevent a stale date
  surviving an invalid re-extraction.

## Consequences

- New invariants: on the extraction path `newsletter_date` reaches Firestore
  only via the Sanitizer gate (strict ISO plus the ±12-month window);
  `NewsletterStore#save` itself persists whatever value it is given, and
  `#normalize` re-validates ISO format only on read for such direct saves.
  Invalid, malformed, or out-of-window extracted values degrade to the
  scanned-date fallback, never to a rendered guess.
- The Recent Newsletters table gains canonical issue labels, failed-only
  status, per-issue yield, a duplicate-week chip, source link, and
  newest-first order — all bounded by the pre-existing list caps (100
  newsletters / 500 notices / 500 routines), which now explicitly bound sort,
  duplicate detection, and yield totals. Raising the caps is separate work.
- Legacy newsletter documents need no backfill; their effective date is the
  scanned local date until rescanned.
- Follow-ups: gap detection for unscanned weeks remains deferred; BL-004
  (search and source/term filtering) can now build on `newsletter_date`.
