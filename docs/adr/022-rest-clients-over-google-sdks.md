# ADR 022: Hand-Written REST Clients over the Google SDKs

## Status

Accepted

## Date

2026-12-22

## Context

Cloud Run scales to zero (1 CPU / 512Mi), so the first `/demo` hit after
idle pays the full boot. Production `app_boot` logs (BL-021 Step 0) split
that boot as `require_ms` 3345–4429ms against `deps_ms` 35–54ms: almost
all of the cold-start cost was requiring gems — `google-cloud-firestore`
(with its `grpc` native extension, ~57MB of bundle), `google-apis-calendar_v3`,
Faraday and JWT — even though `/healthz` and the anonymous demo page use
none of them. Locally, requiring `google/cloud/firestore` alone took
~0.85s and building the default deps another ~0.32s.

BL-021 already removed the eager loading (lazy deps in
`lib/container.rb`, a lazy rate-limit store, Bootsnap precompiled into
the image), but the first non-`/healthz` request still paid the Firestore
SDK load inside the request, and the image still carried `grpc` and the
generated Calendar client. Production logs from the same cold start also
showed the cost landing on the first page load: parallel static assets
taking 1–13s through the Firestore-backed rate limiter, one
`rate_limit_store_unavailable` 503 after 13.6s of transaction contention.

The two Google services SchoolBell talks to are narrow:
Calendar needs insert/patch/list only, and Firestore access goes through
the stores in `lib/store/`, which already sit behind a duck-typed seam
(the `spec/support/fake_firestore.rb` client shape: doc
get/set-merge/update/delete, `where(==)`/`order_by(:__name__)`/`limit`/
`start_after`, plain collection `get`, block transactions).

## Decision

1. **Replace `google-apis-calendar_v3` with a small `Net::HTTP` Calendar
   REST client** (`lib/calendar/calendar_client.rb`, ADR-016/020 sync
   logic unchanged). Builders return plain camelCase hashes with nil
   fields omitted; insert/patch/list and the 409-conflict /
   404-and-410-detached mapping are preserved. HTTP failures raise a
   `status_code`-carrying error (nil for transport failures) that
   `SyncService` wraps into `SyncError` as before, so route mapping on
   401/400 is unchanged. Inserts are never retried automatically.
2. **Replace `google-cloud-firestore` (and its `grpc` dependency) with a
   `Net::HTTP` Firestore REST client**
   (`lib/store/firestore_rest_client.rb`) that is duck-compatible with
   the FakeFirestore seam, so the stores do not change. The full value
   codec is implemented (explicit null distinct from omission, booleans,
   integers as strings, doubles, `timestampValue` for `expires_at`,
   empty arrays, arrays of maps). Transactions buffer writes client-side
   (so reads inside the block see buffered writes), `tx.update` carries
   an exists precondition, and an ABORTED commit retries the whole block.
   HTTP/transport failures raise a `status_code`-carrying error family
   (`Error`, `UnavailableError`); transport failures carry nil status.
   `OAuthTokenStore`'s rescues now catch this family, preserving the
   wrap-to-`OAuthError` (decrypt) and swallow-to-nil (refresh persist)
   semantics exactly.
3. **Credentials for non-emulator requests come from lazily-required
   `googleauth` with explicit scopes**:
   `Google::Auth.get_application_default(["https://www.googleapis.com/auth/cloud-platform", "https://www.googleapis.com/auth/datastore"])`,
   the same pair the dropped gem passed, resolved once, with gem-managed
   refresh applied per request. The explicit scopes are load-bearing:
   a scope-less call silences service-account JSON in googleauth 1.18.0
   (self-signed-JWT path applies no `Authorization` header). Emulator
   mode (`FIRESTORE_EMULATOR_HOST`, scheme-less host → plain `http://`)
   sends no `Authorization` header and resolves no credentials.
   `googleauth` is promoted to a direct dependency because both of its
   former transitive parents (`google-cloud-firestore`,
   `google-apis-calendar_v3`) are dropped.
4. **No persisted-shape change**: the same Firestore documents/fields and
   semantically the same Calendar payloads are written (wire format
   only), so per `docs/runbooks/breaking-data-change.md` no dual-read is
   required. A write-with-REST/read-with-gem compatibility check against
   the emulator (both directions) gated dropping the gem. Rollback is
   reverting the image; documents already written via REST read
   identically under the gem (proven by that gate), which is the caveat
   recorded here.

> **Amendment note (2026-12-23, BL-038):** Decision 1's "nil fields omitted" no longer applies to an event's `location`, which is now always sent, as `null` when blank. Google leaves a field unchanged when a PATCH omits it, so a location cleared in SchoolBell stayed in Google Calendar. The dropped gem also sent `null`, so this restores the "semantically the same Calendar payloads" of Decision 4. All other ADR-022 decisions stand.

> **Amendment note (2026-12-23):** The same now applies to the `start` and `end` of an event or routine. Each one names the kind of time it does not use (`date`, or `dateTime` and `timeZone`) as `null`. Google merges a PATCH into what it already has, so an event switched between all day and a set time kept both kinds, and Google refused the update.

## Rationale

- **Boot and first-request latency**: after BL-021 Phases 1+2 the
  Firestore gem load still landed inside the first real request
  (rate-limit store resolution). With the REST clients there is no SDK
  left to load on any path: boot requires only lightweight files, and
  the first `/demo` hit goes straight to a `Net::HTTP` call.
- **Image size**: dropping `grpc`, `google-cloud-firestore(-v1)`,
  `gapic-common` and `google-apis-calendar_v3` removes the native
  extension and the generated client surface from the runtime image
  (59 gems in the lockfile afterwards, down from 82), while retaining
  promoted `googleauth`/`signet` for credentials.
- **The seam was already there**: the stores only ever used the small
  FakeFirestore-shaped surface, and `SyncService` only ever used
  insert/patch/list. Replacing the transports behind those seams avoids
  touching store/sync logic (adoption, deterministic IDs, TTL math).
- **Alternatives rejected**: keeping `min_instance_count = 1` (warm
  instance) was explicitly rejected during BL-021 grilling —
  scale-to-zero stays. A hand-rolled metadata-server-only credential
  subset was rejected because it would drop currently-working paths
  (service-account JSON via `GOOGLE_APPLICATION_CREDENTIALS`, gcloud
  `authorized_user` for local non-emulator dev) that the scoped
  `get_application_default` call covers in one path. Keeping
  `google-cloud-errors` for its error class alone was rejected: the REST
  error family replaces it with identical rescue semantics.
- **Risk accepted**: Firestore transaction retry semantics are now
  ours to maintain (the gem retried internally); the client implements
  bounded whole-block retry on ABORTED commits, buffered writes, and
  update preconditions, covered by WebMock contract specs, a full codec
  table with raw-wire assertions, emulator specs over counters/merges/
  bulk/conditional/delete-skipped/settings/clearable paths, and the
  pre-drop gem-compatibility gate. Calendar error-class/message drift
  is covered by exact-payload builder specs and enumerated WebMock
  status-mapping specs (401/400 route-critical, 409/404/410, 429/5xx
  numeric, transport nil).

## Consequences

- **Positive**: post-Phase-2 production boot no longer waits on SDK
  requires (local protocol: median time-to-listen 0.854s → 0.504s,
  `require_ms` ~510ms → ~125ms on the dev box; production `require_ms`
  was 3.3–4.4s), the first-request lazy SDK load is gone, and the
  runtime image sheds `grpc` and both generated Google clients.
- **Negative / accepted risk**: two more hand-maintained HTTP clients
  (timeouts, JSON codec, transaction retry) replace tested libraries;
  Firestore REST is the larger surface and any codec edge case
  (e.g. `timestampValue` for `expires_at`) would silently break TTL
  expiry or counters — mitigated by the spec gates above and the
  emulator suite, and by image-revert rollback (documents written via
  REST are gem-readable, per the compatibility gate).
- **Follow-up**: one post-deploy production check records the first
  `/demo` latency from Cloud Run logs after an idle period (BL-021 §6);
  the `app_boot`/`slow_request` lines from Step 0 are the measurement
  surface. Bootsnap precompile build-time/cache size is recorded there
  too (54MB of cache with the pre-drop gem set locally) and revisited
  if it grows.
- **Invariants**: ADR-017's shared fail-visible rate-limit store is
  unchanged in behavior (the lazy store defers resolution, and
  resolution/request failures still surface as the decorated 503);
  `terraform/` scaling (`min_instance_count = 0`) is untouched.
