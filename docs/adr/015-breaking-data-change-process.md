# ADR 015: Breaking Data Change Process for Firestore

## Status

Accepted

## Date

2026-12-22

## Context

SchoolBell stores all state in a single prefix-isolated Firestore database
(`prod_`) and deliberately has no migration framework: ADR-001 (the
Roda-over-Sinatra decision record) rejected Rails/ActiveRecord migrations,
and the stores in `lib/store/` instead `normalize` documents on read and
rewrite them in the current shape on the next write. That model handles
additive changes safely, but it has sharp edges for genuinely breaking
changes: only three fields are queried server-side (`newsletter_sha256` on
notices/routines and `status == "skipped"`), so dual-reading cannot rescue a
renamed queried field; document IDs are content hashes (notice/routine
fingerprints), so changing a hash input orphans documents and duplicates
events; and rolling back the Cloud Run image does not roll back documents
already rewritten in a new shape. These traps are non-obvious at the moment a
schema change is made, while the fix is cheap. Two in-repo precedents show
the intended pattern: `Auth::TokenCipher` versions decryption keys with
`key_version`/keyring (its algorithm and AAD remain fixed constants), and
ADR-010 (the lossless-deduplication decision)
froze `Deduper.fingerprint` and added `canonical_key` as a secondary key
instead of changing document identity.

## Decision

Adopt a documented, per-change expand–contract process for breaking data
changes, recorded in `docs/runbooks/breaking-data-change.md`, instead of a
migration framework:

- Classify every persisted-shape change into tiers (additive/defaulted;
  queried fields, document identity, safety-critical fields, collection or
  prefix renames) before writing code.
- For Tier 2+ changes, require an ADR (trigger added to
  `docs/adr/README.md`), dual-read in `normalize` plus dual-write of old and
  new keys where queries or rollback need it, legacy-shaped fixtures in specs
  seeded raw into the fake store, and expand and contract in separate deploys.
- Backfill only when every document must converge before contracting, via a
  one-off idempotent `FirestoreRepo` script run manually — never from CI.
  Otherwise rely on lazy write-back and TTL expiry.
- Treat rollback to a previous image as safe only during the expand phase;
  afterwards recovery is fix-forward or manual reconciliation. Note that
  Artifact Registry cleanup deletes tagged images older than 7 days except
  the 3 most recent versions (`terraform/artifact_registry.tf`), so long
  expand phases must pin/retain the base image.

> **Amendment note (2026-12-24):** Four details here have changed since; the decision stands. Firestore now filters on one field only, `notices.status`, because lists filter by newsletter in Ruby. The REST client (ADR-022) has no `FieldValue.delete`, so the runbook says how to remove a field without it. Artifact Registry now keeps tagged images for 30 days, and always the 10 most recent. Going back to an earlier version means reverting the commit on `main`, which builds a new image.

## Rationale

- A migration framework (per-document `schema_version` stamps, a migration
  runner in CI, ordered migration files) is disproportionate for a
  single-household app whose TTL-configured documents expire within 7–365
  days (the settings document, OAuth tokens, and calendar-linked routines
  without a valid `end_date` never expire) and
  whose observed schema evolution is additive. It would also contradict the
  ADR-001 decision to keep Firestore access encapsulated in
  `SchoolBell::Store::FirestoreRepo` with no ORM.
- The failure cost of a breaking change is concentrated in a small, enumerable
  set of fields (three queried fields, fingerprint document IDs,
  `cal_event_id`, `expires_at`, encrypted tokens, the `prod_` prefix). A
  checklist naming them prevents the realistic accidents at near-zero ongoing
  cost: the process is one runbook page plus gated specs, and machinery is
  built just-in-time only for a change that needs it.
- Expand–contract with dual-write is the only sequence consistent with the
  deployment model (Terraform-applied Cloud Run revisions that briefly
  overlap) and with rollback-via-previous-SHA, because old and new revisions
  must both read every document throughout the transition.

## Consequences

- Breaking data changes become slower but deliberate: an ADR, legacy-shape
  specs, and at least two deploys (expand, then contract) are required.
- Field deletion needs explicit `FieldValue.delete` writes or a backfill
  script, since upserts write with `merge: true` (updates touch only named
  fields) and previously stored keys otherwise linger harmlessly until TTL
  expiry where a TTL applies — settings and `oauth_tokens` documents never
  expire, so Tier 2 changes there require backfill or explicit deletion
  before contracting.
- Point-in-time recovery remains unconfigured in `terraform/firestore.tf`;
  enabling it is a separate future ADR/Terraform change, so today there is no
  data-level undo after a contracted write.
- `AGENTS.md` cross-links the runbook so contributors discover the process
  before proposing schema changes.
