# ADR 016: Newsletter Heading Issue Identity

## Status

Accepted

## Date

2026-12-22

## Context

ADR-014 made the effective `newsletter_date` — the stored Gemini-extracted
publication date, else the local date of `parsed_at` — the Recent Newsletters
table's issue identity, deriving term/week labels from it via
`TermCalendar`. In use, that identity is wrong often enough to matter: an
issue scanned late is labelled by its scan week, the Gemini date can disagree
with the week the newsletter actually prints, and the page's own heading
(e.g. "Newsletter 24th November, Term 4 Week 7") — the identity a parent
actually scans by — is discarded, leaving only free-text Gemini titles whose
format varies between issues. Options considered: keep the derived-date
identity; parse term/week out of the Gemini title (already rejected under
ADR-014); display the printed heading verbatim with no derived date at all;
or make the printed heading the identity, parse its printed date for
ordering, and demote `newsletter_date` to a hidden fallback. ADR-002
established Gemini structured-JSON extraction as the extraction mechanism;
this record extends ADR-014 and does not change that mechanism.

## Decision

`HtmlExtractor` captures the first `<h1>` from the post-noise document
(never the raw HTML, lower headings, or the `<title>` element), stripped of
inner markup, entity-decoded, control/bidi-scrubbed, whitespace-collapsed,
and capped at `ValidationConstants::MAX_TITLE_LENGTH`. A stateless
`HeadingDateParser` extracts the first day-first date from that heading: a
printed year is used as-is with no plausibility window, and a yearless date
resolves to its most recent occurrence on or before the local (`getlocal`)
scan date, computed once in `Pipeline#save_newsletter_record`. The parser
returns an ISO8601 `String` or `nil`. Both are persisted as additive
`newsletter_heading` / `newsletter_heading_date` fields on ok and failed
saves (present-`nil` when absent, so re-ingests clear stale values), and
`NewsletterStore#normalize` re-validates the heading date to strict ISO or
`nil` with no scanned-date substitution. The table labels an issue by
heading, else the stored `newsletter_title`, else `Newsletter (<sha8>)`;
newest-first sort and duplicate-week detection key off the heading date,
falling back to the effective `newsletter_date`. The Source column is
removed: a valid digits-only https `nid` renders as a linked `nid=<digits>`
sub-line under the Issue label, and anything else renders nothing. The
table also switches to `border-collapse: separate` so its header row can
carry rounded corners inside the surrounding card, inside a
horizontal-scroll wrapper.

> **Amendment note (2026-12-24):** The `nid=<digits>` sub-line is gone. Any valid https address now has a **Source** link beside the scan date. A saved newsletter with a heading but no heading date now gets the date from its heading each time it is read, so records from before a kind of heading was understood need no migration. A heading date without a year can now be up to a month after the scan, so only one further ahead resolves to the year before (ADR-028, yearless dates from the newsletter's own date).

## Rationale

- The printed heading is the issue's own identity: it cannot drift with
  scan timing or model paraphrase, and a late-scanned issue keeps its true
  week because its parsed heading date — not `parsed_at` — drives ordering.
- Parsing a date out of the heading in Ruby (never asking a model for
  calendar arithmetic) keeps one deterministic rule, and the `<= scan date`
  year inference makes yearless headings resolve correctly across the
  December/January boundary without inventing years the page did not print
  for display purposes — the heading renders verbatim.
- Keeping ADR-014's `newsletter_date` as a hidden fallback preserves
  trustworthy ordering for headings with no parseable date and for failed
  or legacy rows, without letting a model-extracted date outrank the
  printed heading when the two disagree.
- The `nid` is the only stable, scan-worthy identifier in the source URL;
  the repeated host added width and mobile overflow without information.

## Consequences

- ADR-014 remains `Accepted` and is extended, not superseded: its
  `newsletter_date` extraction, prompt ban, and Sanitizer gate are
  unchanged; only its labelling/ordering authority moves to the heading.
  This follows the ADR-002 → ADR-014 extension precedent.
- Legacy newsletter documents need no migration: heading fields normalize
  to `nil` and rows fall back to the stored title until rescanned. A
  rescan/retry (the `force_retry` refetch path) backfills heading + parsed
  date onto the same SHA-256 document; a plain paste-refetch cache hit
  explicitly does not, and rows without a stored `source_url` never gain a
  heading.
- Accepted risks: a page whose `<h1>` is not the issue heading displays
  that `<h1>` verbatim (the title fallback applies only when no heading
  was captured), and a genuinely future-dated yearless heading resolves to
  the prior year under the most-recent-occurrence rule.
- Tier 1 (additive) under the breaking-data-change process (ADR-015): the
  new fields are defaulted by `NewsletterStore#normalize` for legacy
  documents and are only ever sorted in Ruby, never queried in Firestore,
  so no dual-read/dual-write expansion is required.
- Follow-ups: BL-004 (search and source/term filtering) can build on the
  heading fields; gap detection for unscanned weeks remains deferred.
