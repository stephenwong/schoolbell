# 🔔 SchoolBell

[![CI/CD](../../actions/workflows/ci-cd.yml/badge.svg)](../../actions/workflows/ci-cd.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
![Ruby](https://img.shields.io/badge/Ruby-4.0.10-CC342D?logo=ruby&logoColor=white)
![Google Cloud Run](https://img.shields.io/badge/Google%20Cloud%20Run-Deploy-4285F4?logo=googlecloud&logoColor=white)
![Gemini API](https://img.shields.io/badge/Gemini%20API-Structured%20JSON-8E75B2?logo=googlegemini&logoColor=white)

Turn Australian school web eNewsletters (like Schoolzine) into reviewed Google Calendar events—without the weekly copy-paste chore! 🏫✨📅

<p align="center">
  <img src="docs/screenshots/demo.jpg" alt="SchoolBell event review queue screenshot" width="720">
</p>

## 💡 Why SchoolBell?

School newsletters pack important dates, permission deadlines, year-group exceptions, and weekly routines across long HTML pages and embedded flyer images. SchoolBell extracts everything in one pass, filters it to your kids' year groups, and lets you review and sync approved events straight to your shared family Google Calendar.

---

## 🪜 Workflow

```mermaid
flowchart LR
    S1["1. Paste Link<br/>(/newsletters)"] --> S2["2. AI Extracts<br/>(Events & Routines)"]
    S2 --> S3["3. Review Queue<br/>(Filter, Edit, or Skip)"]
    S3 --> S4["4. Sync to Calendar<br/>(Google Calendar)"]
```

1. **Paste a link** 🔗 — Drop your school's eNewsletter URL into `/newsletters`.
2. **Let AI extract** 🤖 — SchoolBell reads the page and flyer images to pull out dates, times, year groups, deadlines, and weekly routines.
3. **Review in seconds** ✅ — Filter by your kids' year groups, tweak any details, or skip events that don't apply.
4. **Sync to Calendar** 📅 — Click **Add to Calendar** to push approved events and routines to your shared family Google Calendar.

---

## ✨ Features

- 🔗 **One-Link Newsletter Ingestion**: Paste your school's eNewsletter URL and SchoolBell fetches the HTML plus up to 6 event flyer images (automatically skipping ads, sponsor banners, and photo galleries). You can also **Rescan** previously scanned newsletters at any time.
- 🤖 **Smart AI Extraction & Deduplication**: Uses the Gemini API to pull out event titles, dates, times, year groups, locations, parent action items, and permission deadlines into clean, validated JSON—then automatically merges duplicates, suppresses weekly routine reminders from cluttering one-off events, filters out low-relevance noise, and flags possible duplicates for one-click merging.
- 📋 **Fast 5-Tab Review Queue**: Breeze through **Upcoming** (default), **To review**, **Added**, **Skipped**, and **Past** events in a snappy HTMX UI—with quick inline edits, low-confidence flags, and one-click **Undo** on skips.
- 🎒 **Per-Child Year Groups**: Add each child with their school year in **Settings**. Their years become the pre-selected filters on the Events page, matching cards show "For \<name\>" badges (whole-school events are named for every child), and synced calendar events carry the matching children's names in the title and a "For:" line in the description. Name/year changes apply to new and updated events — use **Update Calendar** on already-added events to refresh them.
- 🔁 **Recurring Routines**: Automatically extracts weekly schedules (e.g., sports, library, band) in the same Gemini call—or add them manually—auto-filtered to your saved Family Year Groups and synced as `RRULE` morning reminders (`07:00–07:15`, transparent, night-before + morning-of popups).
- 📅 **Idempotent Google Calendar Sync**: Approve events to sync them straight to your shared family Google Calendar—no duplicates, even if you re-ingest a newsletter.
- 🛡️ **Defense-in-Depth Security**: Built with strict CSP, SSRF-pinned HTTPS fetching, AES-256-GCM encrypted OAuth tokens, server-side session revocation, and daily Gemini cost caps. See [SECURITY.md](SECURITY.md) for details.
- 🧹 **Tidy Auto-Retention**: Old notices and routines automatically expire via Firestore TTLs (routine TTLs anchor to term end dates, and calendar-linked unbounded routines are retained), while re-ingesting a newsletter preserves your existing approved/skipped statuses and calendar links.

---

## 🏗️ Architecture

```mermaid
flowchart TB
    Browser["👨‍👩‍👧‍👦 Parent Browser"] --> Hosting["🔥 Firebase Hosting"]
    Hosting --> App

    subgraph App["🔔 SchoolBell (Cloud Run — Ruby / Roda)"]
        direction LR
        UI["Web UI & Auth<br/>(HTMX + Google OAuth)"]
        Ingest["Ingestion & Extraction<br/>(Fetcher, HTML Parser, Sanitizer)"]
        Sync["Calendar Sync<br/>(Deduper & Event Builders)"]
    end

    Ingest -->|"HTTPS (SSRF-safe)"| School["📰 School eNewsletter"]
    Ingest -->|"Text + Flyer Images"| Gemini["🤖 Gemini API"]
    App -->|"Notices, Routines & Settings"| Firestore[("🔥 Firestore")]
    Sync -->|"Idempotent Sync"| GCal["📅 Google Calendar"]
```

- **Server-rendered web app**: Firebase Hosting sits in front of a single Ruby (Roda) service on Cloud Run. Pages are rendered on the server and updated in place with HTMX, so there's no JavaScript build pipeline to maintain.
- **Safe ingestion & AI extraction**: Paste a school eNewsletter link on `/newsletters`, and SchoolBell safely fetches the page and flyer images within one bounded wall-clock budget (below the 60s Firebase Hosting request limit), sends them to Gemini in one call to extract dates, times, year groups, deadlines, and weekly routines, and cleans/validates everything before saving.
- **Review queue & calendar sync**: Firestore stores your review queue, routines, and household settings. Filter by your kids' year groups, tweak or skip anything that doesn't apply, and hit **Add to Calendar** to sync approved items to your shared Google Calendar without creating duplicates.
- **Single-source infrastructure**: Terraform in `terraform/` is the single source of truth for Google Cloud resources and production deploy settings, applied by GitHub Actions on `main` alongside the container image.
- **Architecture decisions**: For the reasoning behind key technical and security choices, see the [Architecture Decision Records](docs/adr/README.md).

---

## 🧰 Tech Stack

| Layer | Choice | Why |
|---|---|---|
| 🌐 **Web App** | Ruby 4.0.10, Roda, Puma, Erubi | Fast cold starts on Cloud Run, minimal memory |
| ⚡ **Frontend** | Vendored HTMX + plain CSS & JS | Zero Node/webpack build step |
| 🧠 **Extraction** | Pure-Ruby HTML extractor + Gemini API | No headless browser or OCR binaries |
| 🔥 **Database** | Google Cloud Firestore | Prefix-isolated (`local_`, `prod_`) |
| ☁️ **Hosting** | Firebase Hosting + Google Cloud Run | Scales to zero (`min-instances=0`) |
| 🏗️ **Infrastructure** | Terraform (applied by GitHub Actions) | One source of truth for all GCP and deploy config |

---

## 🚀 Local Quickstart

### 🐳 Option 1: Docker Compose (App + Firestore Emulator)
```bash
docker compose up --build
```
Open `http://localhost:8080` 🎉 Uses `.env.example` defaults and a local Firestore emulator on port `8085`.

### 💎 Option 2: Ruby Only (Demo Mode)
Try SchoolBell without Docker, Firestore, or a Gemini API key using the built-in sample data (`data/sample_extracted.json`):
```bash
set -a && source .env.example && set +a
bundle exec puma -b tcp://0.0.0.0:8080
```
Open `http://localhost:8080/demo` 👀

---

## ☁️ Infrastructure & Deployment

Terraform in [`terraform/`](terraform/README.md) is the single source of truth for Google Cloud resources and production deploy settings: required APIs, Artifact Registry, Firestore + TTL policies, service accounts/IAM/WIF, Secret Manager secret shells, Cloud Run env/secrets/scaling, and Firebase Hosting/rules (referencing committed inputs such as `firestore.rules` and `config/trusted_proxy_cidrs.txt`). On every push to `main`, GitHub Actions runs the quality gate, builds/scans/pushes the SHA image, and runs `terraform apply` to deploy the image and infrastructure together. See [`terraform/README.md`](terraform/README.md) for the one-time state bucket/service-account bootstrap, existing-resource adoption notes, and manual secret value population.

---

## 🧪 Testing & Quality Checks

| Check | Command |
|---|---|
| 🧫 **Unit & Request Specs** | `bundle exec rspec` |
| 🧹 **Linter** | `bundle exec rubocop` |
| 🔒 **Security Scan** | `bundle exec brakeman --force --no-pager` |
| 📦 **Gem Audit** | `bundle exec bundler-audit check --update` |

### Manual UI smoke checklist

After changing frontend scripts or notice/routine views, verify in a browser: `/demo` and authenticated `/events` filters, sort toggle label/arrow, today marker, week dividers, edit drawer, skip/undo, merge dialog (0/1/2 added events), routine filters/counts, and HTMX/CSRF error banners. Run `for f in public/js/filters.js public/js/merge-dialog.js public/js/app.js; do node --check "$f" || exit 1; done` before committing.

---

## 🛡️ Security

Security controls, threat mitigations, and vulnerability reporting instructions are documented in [SECURITY.md](SECURITY.md).

## 📄 License

Released under the [MIT License](LICENSE).
