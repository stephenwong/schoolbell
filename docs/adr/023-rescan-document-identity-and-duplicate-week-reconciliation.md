# ADR 023: Rescan Document Identity and Duplicate-Week Reconciliation

## Status

Accepted

## Date

2026-12-23

## Context

ADR-016 made the printed newsletter heading the issue's display identity and recorded that "a rescan/retry (the `force_retry` refetch path) backfills heading + parsed date onto the same SHA-256 document". In production that assumption failed on 2026-12-23: rescanning "Newsletter 8th December, Term 4 Week 9" created a second `ok` document showing "Nothing found" beside the original row holding all 5 events and 2 routines, flagged as a duplicate week. The rescan handler used the clicked row's SHA only to look up `source_url`, and the pipeline re-keyed the document by hashing the refetched page text, so any page change since the first scan minted a new document and orphaned the old one; the duplicate matcher then merged re-found items into the original notices, whose stores preserve the original `newsletter_sha256`, leaving the new row with zero yield. No code path deleted the orphan. Options considered: presenter-only cosmetic merging of duplicate-week rows; stabilising the content hash against page chrome; manual Firestore-console cleanup; pinning rescan/retry persistence to the clicked document; and pinning plus automatic sibling reconciliation on a successful rescan.

## Decision

Rescan/retry passes the clicked row's SHA to the pipeline as `previous_sha256:` (blank treated as absent), and when present it becomes the persistence identity for the newsletter save (ok and failed marking, including the persist-stage rescues), for stamping newly found notices/routines, and for the per-SHA ingestion lock; the content SHA still keys the plain-fetch cache lookup. After a successful pinned persist, the pipeline reconciles sibling `ok` newsletters with the same non-empty stored `source_url` and the same week key (heading date else effective `newsletter_date`, via the shared `TermCalendar.newsletter_week_key`): every notice (including `merged` ones) and routine stamped with a sibling SHA is re-pointed to the keeper through dedicated store reassign methods, and only then is the sibling newsletter document deleted (`NewsletterStore#delete`). Reconciliation is best-effort and deadline-aware (skipped when the ingestion deadline is expired, re-checked per sibling, failures logged without flipping the ok keeper to failed) and idempotent across re-clicks. This record extends ADR-016; ADR-016 remains `Accepted`.

> **Amendment note (2026-12-24):** Three changes to how duplicates are absorbed.
>
> - **Only dates printed in headings are compared.** A saved newsletter always has a scan date, so the fallback to `newsletter_date` could match two different issues that were scanned in one week from one link, and delete one. Copies whose heading prints no date now stay listed.
> - **Absorbing stops earlier.** It starts on a duplicate only when more than 10 seconds of the scan's time are left, so the page answers before Firebase Hosting gives up. Press Rescan again to finish.
> - **No list cap.** The 100-document cap named under Rationale is gone, so an old duplicate is found too.

## Rationale

- The clicked row is the user's explicit statement of which document is the issue: pinning persistence to it makes "rescan this row" update that row even when the source page changed since first scan, which is the behaviour ADR-016 already assumed.
- Reconciliation on the successful rescan cleans up duplicates minted by the old behaviour — including the existing production duplicate — through the app's own click, with no manual Firestore-console work; re-point-before-delete means items are never lost, only their attribution moves, and the keeper retains its `created_at`/first-scanned history.
- Restricting siblings to same-source-URL plus same-week `ok` documents keeps the blast radius tight: genuinely distinct same-week issues from other sources, `failed` siblings, and undated records are untouched, and a conservative miss (e.g. a pasted URL variant, or a sibling beyond the 100-document list cap) merely leaves the duplicate visible.
- Keeping the content SHA for the plain-fetch cache preserves existing cache behaviour and quota economics; the fetch-path duplicate case (a fresh paste of a changed page minting a content-SHA row while items merge onto the originals) is a separate follow-up, not silently fixed here.

## Consequences

- After a changed-page rescan, a newsletter document ID is no longer necessarily the hash of the latest cleaned text; it is the clicked row's identity. Readers look up documents by stored ID, `source_url` and week are only compared in Ruby over the already-listed newsletters (never queried in Firestore), and no document shape or key changes, so this is a Tier 2 identity-adjacent change under the breaking-data-change runbook with no dual-read/dual-write expansion and schema-safe rollback (reverting the code leaves pinned documents fully readable).
- Sibling newsletter deletions performed by reconciliation are irreversible once a rescan runs, and historical `mentions[].newsletter_sha256` values on notices may still point at a deleted sibling; nothing reads those entries for counts or display, accepted as historical record.
- Accepted risk: simultaneous rescans of both duplicate rows take different lock keys and could cross-reconcile (the keeper document of one rescan could be deleted as the other's sibling; notices and routines themselves are never deleted) — negligible for a single-operator app.
- A later plain paste-fetch of the same changed URL can still mint a content-SHA display duplicate (items merge onto the keeper's notices); tracked as a separate fetch-path follow-up.
- The user-facing repair for the 2026-12-23 production duplicate is to click Rescan on the yield-holding row after deploy; no migration or console edit is required.
