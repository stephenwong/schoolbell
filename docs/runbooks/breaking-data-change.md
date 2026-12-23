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
    sees the document, so dual-read cannot rescue renamed keys):
    `notices.newsletter_sha256` and `routines.newsletter_sha256`
    (`NoticeStore#list`, `RoutineStore#list`), and
    `notices.status == "skipped"` (`NoticeStore#delete_skipped`). These are
    the only three `where` clauses in `lib/store/`.
  - **Identity** (document IDs, not fields): notice fingerprints and
    extracted-routine fingerprints (`Deduper.fingerprint`,
    `Deduper.routine_fingerprint` in `lib/calendar/deduper.rb`; manually
    created routines instead get random `SecureRandom.hex(32)` IDs in
    `RoutineStore#create`), newsletter SHA-256 document IDs, usage-counter
    documents keyed by local `date_key`, the settings `family` document, and
    OAuth/session-revocation documents keyed by `sub`.
    Changing a fingerprint input orphans existing documents and duplicates
    every event on re-ingest; ADR-010 (the lossless-deduplication decision)
    froze `fingerprint` and added `canonical_key` as a secondary key instead.
  - **Safety-critical**: `cal_event_id`/`sync_status` (drive the
    `calendar_linked?` guards that prevent deleting calendar-synced notices
    and routines, and routine TTL computation), `expires_at` on the six TTL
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
- **Normalize-only fields** (read via `normalize`, never queried): a rename
  needs dual-read only.

## Step 1: Expand (one deploy)

- **Dual-read in `normalize`**: prefer the new key, fall back to the old key
  for Tier 2 queried/identity-adjacent fields and for normalize-only fields.
- **Dual-write where rollback or queries matter**: write both old and new keys
  with identical values while the old shape is still being read anywhere.
  Queried fields *must* dual-write — a renamed queried field makes old
  documents invisible to filtered lists until they are rewritten.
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
  or explicit `FieldValue.delete` before contracting.
- **Backfill only when every document must be in the new shape before
  contracting** — e.g. a queried-field rename where filtered views cannot
  wait for lazy convergence. Build a one-off script on `FirestoreRepo`
  (never a CI step) that: enumerates documents with paginated/direct
  collection scans (store `list` methods cap at 500 for notices/routines and
  100 for newsletters, so a list-based script silently misses the rest),
  counts candidates first (dry run) and reconciles the count against a manual
  Firestore console count, is idempotent,
  processes documents in batches of at most 500, preserves `created_at`,
  `status`, `sync_status`, and calendar links, recomputes `expires_at`
  through the store's own helpers, and logs per-collection counts. Run it
  manually against `prod_` using the production container image and its
  existing Secret Manager environment.

Verify: dry-run counts match a manual Firestore console count; after the
run, re-running the script changes zero documents (idempotency check).

## Step 3: Contract (a later, separate deploy)

- Remove the old key from `normalize` reads and from write payloads only
  after Step 2 completes or all old-shape documents have expired. Because
  upserts write with `tx.set(..., merge: true)` and updates touch only named
  fields (`tx.update`/`batch.update`), dropping a key from the payload does
  **not** delete it from stored documents; an explicit `FieldValue.delete`
  update (not currently used anywhere in `lib/`) or the Step 2 script must
  remove it. Stale keys are harmless while `normalize`
  ignores them, so deletion is cleanup, not correctness.

Verify: full quality gate again, plus a grep proving no `lib/` code still
reads the old key.

## Rollback rule

- **During Expand, rollback is the safe window**: redeploy the previous image
  SHA via Terraform (`image_tag`) and old code still reads the dual-written
  documents — provided dual-write covers every field old code reads,
  including raw-snapshot consumers such as the notice delete guard
  (`NoticeStore#delete`) and the merge guards (`NoticeStoreMergeOps`), not
  only `normalize` paths; and provided the previous image still exists
  in the registry under its SHA tag:
  Artifact Registry cleanup deletes tagged images older than 30 days except
  the 10 most recent versions (`terraform/artifact_registry.tf`), and every
  push to `main` reapplies its own SHA, so a long expand phase must
  pin/retain the base image or complete within the retention window.
  The same cleanup has a second facet: during a long apply-failure freeze
  with newer publishes, it can delete the registry copy of the image still
  serving. Serving is unaffected (Cloud Run keeps its imported copy), but
  same-tag redeploy/revision-recreate and direct-SHA rollback then break —
  revert-and-rebuild remains available.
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
