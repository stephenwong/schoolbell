# ADR 021: Latest Versions Over Version Pinning

## Status

Accepted

## Date

2026-12-22

## Context

SchoolBell pins versions across every layer: all 22 GitHub Actions
references in `.github/workflows/ci-cd.yml` are 40-hex SHA pins with
version comments, every job runs on a pinned `ubuntu-24.04`, the
`Dockerfile` builds from `ruby:4.0.10-slim` by immutable digest, the
Firestore emulator in `docker-compose.yml` is digest-pinned, `Gemfile`
and `.ruby-version` pin Ruby `4.0.10` and `Gemfile` pins
`tzinfo ~> 2.0` (with `Gemfile.lock` freezing
the whole resolved graph for the frozen `bundle install`), Terraform
constrains the google and google-beta providers to `~> 8.12` with a
committed lock file, and the workflow pins `terraform_version: "1.17.3"`.
ADR-019 deliberately locked the SHA-pinning rule for the OIDC-bearing
jobs in `spec/infra/ci_workflow_spec.rb`, and Dependabot
(`.github/dependabot.yml`, weekly across bundler, github-actions,
docker, and terraform) exists largely to service these pins.

Maintaining that surface costs ongoing manual effort on every bump:
each SHA, digest, patch release, and lockfile has to be re-derived,
reviewed, and re-verified before it can move. That recurring toil is
disproportionate for this project's operating model — a single-operator
deployment with no staging environment and a full test suite gating
every push to `main`.

## Decision

1. **Use the latest version at use time instead of pinning versions.**
   Every pinning surface floats: GitHub Actions references use their
   version tags instead of SHA pins, workflow jobs run on
   `ubuntu-latest`, Docker images (the Ruby base images in the
   `Dockerfile` and the Firestore emulator in `docker-compose.yml`) use
   floating tags with no digest and no patch-segment pin, Ruby and gem
   versions carry no exact constraints in `Gemfile`/`.ruby-version`,
   Terraform provider requirements carry no `~>` ceiling, and no
   `terraform_version` is pinned in the workflow. The committed
   lockfiles (`Gemfile.lock`, `terraform/.terraform.lock.hcl`) are
   deleted from git (and gitignored), so builds resolve the
   then-latest versions at build time rather than a previously
   reviewed set. Minimum-version floors (`>=`) are not pins and may
   remain (e.g. Terraform `required_version`); ceiling/exact
   constraints (`~>`, `=`) go.
2. **This ADR supersedes only the pinning portion of ADR-019.**
   ADR-019's least-privilege deploy identity and WIF workflow-separation
   decisions are unchanged and remain Accepted. Superseded by this ADR
   are ADR-019's rule that every `uses:` reference is a 40-hex SHA pin
   with a version comment, and the related infra-spec locks
   (`spec/infra/ci_workflow_spec.rb` SHA-pin and `ubuntu-24.04` runner
   tests, the emulator digest test, and the `Gemfile.lock` platform
   test). A dated amendment pointer is recorded in ADR-019; following
   the ADR-011/ADR-019 precedent for partial supersession, ADR-019's
   Status stays `Accepted`.
3. **One exception: vendored assets stay committed files.**
   `public/htmx.min.js` (vendored htmx 2.0.4) is not floated to a CDN
   "latest" — strict CSP (`default-src 'self'; script-src 'self'`)
   requires same-origin assets, so it remains a pinned-by-committing
   file that is replaced wholesale when deliberately upgraded. Security
   invariants unrelated to version pinning (SSRF, CSP, SSRF-pinned IP
   fetch, token encryption, Trivy gating, WIF late authentication) are
   untouched by this decision.

> **Amended (2026-12-23, BL-020 follow-up):** `.ruby-version` carries an
> exact dev-selection pin (a current Ruby 4.x patch) so local version
> managers select a current Ruby; this does not re-pin builds — CI passes
> setup-ruby an explicit `ruby-version: "4"` (which overrides the file)
> and the Docker build copies only the Gemfile. The Gemfile keeps its
> `>= 4.0` floor, and the generated lockfile's RUBY VERSION stamp follows
> the running Ruby, keeping Brakeman's CVE-2026-132825 check truthful.

> **Amended (2026-12-24):** CI keeps no Docker layers between builds, and the
> twice-weekly job that refreshed them is gone. That cache never took effect,
> because GitHub gives its cache token only to actions, not to `run` steps. A
> working one would have reused old gems and system packages until the
> `Gemfile` or the base image changed, against decision 1, and a fix the image
> scan was waiting for would not have been fetched until then. The Terraform
> provider cache is gone too: Terraform ignores it when there is no lock file.

## Rationale

- **Manual pin maintenance is the cost being removed**: every pinned
  SHA, digest, and patch version is a recurring chore that falls due on
  upstream's schedule, not the project's. Floating to latest at use time
  deletes that entire chore class instead of servicing it faster.
- **Status quo (pin + Dependabot) was rejected**: Dependabot still
  surfaces each bump as a review-and-merge task, and pinned builds rot
  between bumps. Lockfile-reviewed latest was also rejected: it keeps
  the lockfile churn this decision exists to eliminate.
- **Accepted security trade-off**: a moved upstream Actions tag or
  Docker tag can now execute changed code inside the OIDC-bearing
  publish/terraform jobs — exactly the exposure ADR-019's SHA pins were
  added to prevent. That risk is accepted explicitly here (single
  operator, full suite + Trivy + gitleaks gating every `main` push,
  least-privilege deploy identity limiting publish-job blast radius)
  so future code reviews do not re-raise pinning as a finding. ADR-019's
  remaining hardening (identity separation, late publish authentication,
  credential-file ignores) still bounds the blast radius.
- **Accepted reproducibility trade-off**: two builds of the same commit
  on different days may resolve different dependency versions, so a
  failure may not reproduce exactly. The test suite running at push
  time (not a pinned local environment) is the verification surface.

## Consequences

- **Positive**: no version-bump chores; upstream security fixes and new
  features arrive automatically at the next build; Dependabot
  (`.github/dependabot.yml`) is redundant and is removed with the
  unpinning work.
- **Negative / accepted risk**: movable-tag supply-chain exposure in CI
  (above), non-reproducible builds, and surprise breakage when an
  upstream releases a breaking change under a floating tag — mitigated
  by CI gating `main` pushes, not eliminated.
- **Follow-up (BL-020, the unpinning backlog item)**: invert the
  pin-locking examples in `spec/infra/ci_workflow_spec.rb` (written
  test-first), float the workflow/Docker/Gemfile/Terraform surfaces,
  delete and gitignore the lockfiles (fixing the RuboCop and Terraform
  plugin-cache keys that hash them), remove Dependabot, and update the
  version references in `AGENTS.md`/`README.md`. Until BL-020 lands,
  the pins above remain in place and this ADR records the accepted
  target state.
- **Invariants changed by infra specs on build**: `spec/infra/ci_workflow_spec.rb`
  will assert floating tags/`ubuntu-latest` instead of SHA pins and
  `ubuntu-24.04`, and will no longer assert the emulator digest or a
  committed `Gemfile.lock` platform line.
