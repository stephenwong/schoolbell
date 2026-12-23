# ADR 027: Separate Duplicate Detection Module

## Status

Accepted

## Date

2026-12-23

## Context

Duplicate detection had grown to 15 files inside `lib/calendar/`, more than the calendar code itself. Ingestion, calendar sync and the routes all use it, and almost none of it concerns Google Calendar. A reader looking for either subject had to sort through both. The Firestore client and the demo pages had a similar problem: one file each, doing several jobs.

Options considered: leave the files in place; a subfolder of `lib/calendar/`; or a top-level folder.

## Decision

Duplicate detection lives in `lib/dedup/` under `SchoolBell::Dedup`. `lib/calendar/` keeps only Google Calendar code. `FieldLookup`, which both sides use, becomes the shared module `lib/field_lookup.rb`.

Large files are split the way the sanitizer already was: a short main file, plus a folder of the same name holding its parts. This now applies to `store/firestore_rest_client/`, `ingestion/pipeline/` and `routes/demo/`. Specs follow the same folders as `lib/`.

The detailed description of the code moves from `AGENTS.md` to `docs/architecture.md`. This record extends ADR-012 (module boundaries and shared helpers), which remains `Accepted`.

## Rationale

- Calendar sync needs only fingerprints from duplicate detection, so the dependency runs one way.
- A main file with a folder of parts keeps every existing class name and caller working.
- Files over 200 lines that do one job were left whole. `UrlFetcher` is one security boundary and is easier to audit in one place.

## Consequences

- `SchoolBell::Calendar::Deduper` and the related classes are now under `SchoolBell::Dedup`. Older ADRs still show the old paths, because accepted records are not rewritten.
- Fingerprints, thresholds and stored data are unchanged.
- New code about finding or merging duplicates belongs in `lib/dedup/`.
