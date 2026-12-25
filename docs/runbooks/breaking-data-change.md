# Runbook: Breaking Data Changes in Firestore

SchoolBell has **no migration framework** (see ADR-001, the Roda-over-Sinatra
decision record: no ActiveRecord migrations, schema encapsulated in
`SchoolBell::Store::FirestoreRepo`). Additive changes ship safely because every
store `normalize`s documents on read and rewrites them in the current shape on
the next write. Genuinely breaking changes are not safe by default: Firestore
is schemaless, deploys never touch data, and rolling back code does not roll
back documents. This runbook is the process for those changes. It records a
decision (ADR-015, breaking-data-change process) rather than adding runtime
machinery; any backfill script is built just-in-time for the change that
needs it.

## Step 0: Classify the change

- **Tier 1 — additive or defaulted fields: ship as today.** A new optional
  field, or a field `normalize` already defaults when missing
  (e.g. `status || "pending"` in `Notice::Normalizer`), needs no process.
- **Tier 2 — queried fields, identity, or safety fields: follow this runbook
  and record an ADR** (the trigger is listed in `docs/adr/README.md`). The
  sensitive field inventory, current as of writing:
  - **Queried server-side** (Firestore matches the stored value before Ruby
    sees the document, so dual-read cannot rescue a renamed key): only
    `notices.status == "skipped"` (`NoticeStore#delete_skipped`). Lists read
    every page and filter by newsletter in Ruby.
  - **Identity** (document IDs, not fields): notice fingerprints and
    extracted-routine fingerprints (`Deduper.fingerprint`,
    `Deduper.routine_fingerprint` in `lib/dedup/deduper.rb`, and `own_id` in
    `lib/dedup/duplicate_matcher/routine_mentions.rb` for a second group; manually
    created routines instead get random `SecureRandom.hex(32)` IDs in
    `RoutineStore#create`), newsletter SHA-256 document IDs, usage-counter
    documents keyed by local `date_key`, the settings `family` document, and
    OAuth/session-revocation documents keyed by `sub`.
    Changing a fingerprint input orphans existing documents and duplicates
    every event on re-ingest; ADR-010 (the lossless-deduplication decision)
    froze `fingerprint` and added `canonical_key` as a secondary key instead.
  - **Safety-critical**: `cal_event_id`/`sync_status` (drive the
    `calendar_linked?` guards that prevent deleting calendar-synced notices
    and routines, and routine TTL computation), `reminder_event_id` (the only
    link to a to-do reminder in Google Calendar, ADR-031), `expires_at` on the six TTL
    collections in `terraform/locals.tf` (must remain a Firestore timestamp
    or TTL silently stops expiring those documents), and
    `encrypted_refresh_token` (`Auth::TokenCipher`'s `key_version`/keyring
    can hold several decryption keys, but `lib/container.rb` only loads one,
    so changing the key makes every stored token unreadable and everyone must
    [reconnect](production-settings.md#change-a-secret); the
    algorithm, AAD, and IV/tag lengths are fixed constants, so format changes
    beyond key rotation need more than a new key version).
  - **Collection names and the `prod_` prefix**: renaming strands settings,
    tokens, and session revocations in the old collections; treat as a new
    empty database.
- **Normalize-only fields** (read via `normalize`, never queried, including
  `to_do_done_at`, `own_action`, `reminder_date` and `reminder_text`): a rename
  needs dual-read only, unless saved documents can name the field.
  `edited_fields` (events and routines), `detail_dates` and `overruled` (events)
  hold the names of other fields, and a scan reads them straight from the stored
  document, not through `normalize`. Renaming a field they can name, such as
  `deadline`, also needs the backfill in Step 2, for the field and for its name
  inside them. Until then, a newsletter can overwrite what a parent typed.

## Step 1: Expand (one deploy)

- **Dual-read in `normalize`**: prefer the new key, fall back to the old key
  for Tier 2 queried/identity-adjacent fields and for normalize-only fields.
- **Dual-write where rollback or queries matter**: write both old and new keys
  with identical values while the old shape is still being read anywhere.
  Queried fields *must* dual-write — a renamed queried field hides old
  documents from that query until they are rewritten.
- **Never change fingerprint inputs.** Add a new secondary field or key
  (the `canonical_key` pattern) instead of recomputing document IDs.
- **Seed legacy-shaped fixtures in specs first** (strict TDD): write raw
  old-shape documents directly into the fake store and assert reads, filtered
  lists, and re-upserts behave identically for old and new shapes. The
  existing patterns in `spec/store/notice_store_spec.rb` cover the raw-seeded
  missing-field tolerant read and the legacy re-upsert ("handles re-upsert of
  a legacy notice missing status, sync_status, and cal_event_id keys"), but
  its filtered-list example is seeded new-shape via upsert — so new legacy
  specs must add legacy-seeded `list` assertions explicitly (and `get`
  assertions for renamed fields).

Verify: `bundle exec rspec`, `bundle exec rubocop`,
`bundle exec brakeman --force --no-pager`, plus the pre-commit rubber-duck
review required by `AGENTS.md`.

## Step 2: Converge (backfill only if necessary)

- **Default: do nothing.** Lazy write-back converges documents as they are
  touched, and TTLs retire most of the rest — notices anchor to
  `end_date || start_date` plus 180 days (floored at now + 30 days), routines
  anchor to `end_date` only (missing/invalid falls back to now + 180 days,
  except calendar-linked routines, which get `expires_at: nil` and never
  expire until unlinked or dated), newsletters expire after 365 days, usage
  counters after 90 days, and session revocations after 7 days. Three
  exceptions never TTL-expire: the settings `family` document (no
  `expires_at` is ever written), `oauth_tokens` (not one of the six TTL
  collections in `terraform/locals.tf`; its `expires_at` is access-token
  expiry), and calendar-linked routines as above. Tier 2 changes to those
  collections will not converge by waiting — they require the backfill below
  before contracting.
- **Backfill only when every document must be in the new shape before
  contracting** — e.g. a queried-field rename where filtered views cannot
  wait for lazy convergence. Build a one-off script on `FirestoreRepo`
  (never a CI step) that: enumerates documents page by page
  (`list` on the notice, routine and newsletter stores reads every page, but
  notices need `include_merged: true`, or merged ones are left out), reads each
  stored document itself, because `list` doesn't show old keys,
  counts candidates first (dry run) and reconciles the count against a manual
  Firestore console count, is idempotent,
  changes one document per transaction, preserves `created_at`,
  `status`, `sync_status`, and calendar links, recomputes `expires_at`
  through the store's own helpers, and logs per-collection counts. Run it
  manually against `prod_` using the production container image and its
  existing Secret Manager environment.

Verify: dry-run counts match a manual Firestore console count; after the
run, re-running the script changes zero documents (idempotency check).

## Step 3: Contract (a later, separate deploy)

- Remove the old key from `normalize` reads and from write payloads only
  after Step 2 completes or all old-shape documents have expired. Upserts
  write with `tx.set(..., merge: true)` and `tx.update` touches only the
  fields it names, so dropping a key from the payload does **not** delete it
  from stored documents. Stale keys are harmless while `normalize` ignores
  them, so deletion is cleanup, not correctness.
- **To delete a key**, read the document and write it back without that key,
  in one transaction. `tx.set` without `merge: true` replaces the whole
  document. Setting the key to `nil` only stores an empty value.

Verify: full quality gate again, plus a grep proving no `lib/` code still
reads the old key.

## Rollback rule

- **During Expand, rollback is the safe window**:
  [revert the commit on `main`](production-problems.md#undo-a-deploy), and
  GitHub Actions rebuilds and deploys the earlier code. It still reads the
  dual-written documents, provided dual-write covers every field old code
  reads. That includes raw-snapshot consumers such as the notice delete guard
  (`NoticeStore#delete`) and the merge guards (`NoticeStoreMergeOps`), not
  only `normalize` paths.
- **Choosing an older image doesn't work.** Every push deploys its own commit,
  so an `image_tag` in `terraform/prod.tfvars` is ignored, and re-running an
  older deploy is skipped once newer code has been pushed.
- **After contracted writes land, rollback is fix-forward only.** Previous
  code cannot read new-shape-only documents, and documents already rewritten
  (or duplicated by an identity change) are not undone by redeploying.
  Recovery is a fix-forward deploy, manual reconciliation (merge /
  clear-skipped UI), or — if ever enabled separately — Firestore
  point-in-time restore. Point-in-time recovery is **not** currently
  configured in `terraform/firestore.tf`; enabling it is its own
  ADR/Terraform change, not part of a routine breaking change.

## Completion checklist

- The ADR is indexed in `docs/adr/README.md` and `spec/docs/adr_spec.rb` passes.
- Legacy-shape specs cover reads, every affected filtered list, and re-upsert.
- The expand deploy preceded any contract deploy; no release both introduced
  and removed a field shape.
- `README.md`/`AGENTS.md` describe the new document shape if user-visible
  behaviour changed (per the documentation-sync invariant in `AGENTS.md`).
