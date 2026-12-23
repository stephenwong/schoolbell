# 🔔 SchoolBell

[![CI/CD](../../actions/workflows/ci-cd.yml/badge.svg)](../../actions/workflows/ci-cd.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
![Ruby](https://img.shields.io/badge/Ruby-4-CC342D?logo=ruby&logoColor=white)
![Google Cloud Run](https://img.shields.io/badge/Google%20Cloud%20Run-Deploy-4285F4?logo=googlecloud&logoColor=white)
![Gemini API](https://img.shields.io/badge/Gemini%20API-Structured%20JSON-8E75B2?logo=googlegemini&logoColor=white)

Turn Australian school web eNewsletters (like Schoolzine) into reviewed Google Calendar events—without the weekly copy-paste chore! 🏫✨📅

<p align="center">
  <img src="docs/screenshots/demo.jpg" alt="SchoolBell demo: the three-step guide above the search box and event review queue" width="720">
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

1. **Paste a link** 🔗 — Drop your school's eNewsletter URL into `/newsletters`, or into the Getting started card the first time you sign in.
2. **Let AI extract** 🤖 — SchoolBell reads the page and flyer images to pull out dates, times, year groups, deadlines, and weekly routines.
3. **Review in seconds** ✅ — Filter by your kids' year groups, tweak any details, or skip events that don't apply.
4. **Sync to Calendar** 📅 — Click **Add to Calendar** to push approved events and routines to your shared family Google Calendar.

---

## ✨ Features

- 🧭 **Getting Started Card**: New users see the three steps (add a newsletter, check what was found, add it to the calendar) with the current one ready to act on. Each person sees it until their first calendar save or until they close it.
- 🔗 **One-Link Newsletter Ingestion**: Paste a link and SchoolBell fetches the page plus up to 6 flyer images, skipping ads and galleries. Issues are labelled by their printed heading, and **Rescan** refreshes older newsletters, headings included.
- 🔗 **Every event links back to its newsletter**: Event and routine cards show short source chips (e.g. "Term 4 Wk 1 · 12 Oct") that jump to the issue on the Newsletters page; each issue expands to list its events and routines in date order with statuses — click any item to jump straight to its card on the exact tab.
- 🤖 **Smart AI Extraction & Deduplication**: One Gemini call extracts events and weekly routines into validated JSON, then merges duplicates and flags possible duplicates for one-click merging.
- 📋 **Fast 5-Tab Review Queue**: Upcoming, To review, Added, Skipped, and Past tabs with inline edits, Undo on skip, and one-click **Convert to Routine**.
- 🔎 **Search**: One box on Events and Routines finds anything on a card, including the newsletter quote: "swimming", "gold coin", "term 4 week 3", "12 Oct" or a child's name. Each tab shows its number of matches, matched words are highlighted, and the search survives a refresh.
- 🎒 **Per-Child Year Groups & Routines**: Filter everything by your kids' years and sync recurring routines (sports, library, band) as morning reminders grouped by school term.
- 📅 **Idempotent Google Calendar Sync**: Approved items sync without duplicates — even after re-ingesting a newsletter — with locations, deadlines, and source quotes carried into each entry.
- 🛡️ **Defense-in-Depth Security**: Strict CSP, SSRF-pinned fetching, encrypted tokens, and daily Gemini cost caps. See [SECURITY.md](SECURITY.md).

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

- 🖥️ **Server-rendered web app**: Firebase Hosting sits in front of a single Ruby (Roda) service on Cloud Run. Pages are rendered on the server and updated in place with HTMX, so there's no JavaScript build pipeline to maintain.
- 🔒 **Safe ingestion & AI extraction**: Paste a school eNewsletter link on `/newsletters`, and SchoolBell safely fetches the page and flyer images within one bounded wall-clock budget (below the 60s Firebase Hosting request limit), sends them to Gemini in one call to extract dates, times, year groups, deadlines, and weekly routines, and cleans/validates everything before saving.
- 🔄 **Review queue & calendar sync**: Firestore stores your review queue, routines, and household settings. Filter by your kids' year groups, tweak or skip anything that doesn't apply, and hit **Add to Calendar** to sync approved items to your shared Google Calendar without creating duplicates.
- ☁️ **Single-source infrastructure**: Terraform in `terraform/` is the single source of truth for Google Cloud resources and production deploy settings, applied by GitHub Actions on `main` alongside the container image.
---

## 🧰 Tech Stack

| Layer | Choice | Why |
|---|---|---|
| 🌐 **Web App** | Ruby 4 (latest), Roda, Puma, Erubi | Fast cold starts on Cloud Run, minimal memory |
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

- 🧭 **Source of truth:** [`terraform/`](terraform/README.md) manages all Google Cloud resources and production settings.
- 🧩 **Covers:** APIs, Artifact Registry, Firestore + TTLs, service accounts/IAM/WIF, Secret Manager shells, Cloud Run, and Firebase Hosting/rules.
- 🚀 **On push to `main`:** GitHub Actions runs tests, builds/scans/pushes the SHA image, then `terraform apply` deploys code and infrastructure together. Builds use cached Docker layers/providers, and docs-only pushes skip the image publish and deploy.
- 📖 **Setup details:** See [`terraform/README.md`](terraform/README.md) for the one-time bootstrap, adoption notes, and manual secret population.

---

## 🧪 Testing & Quality Checks

| Check | Command |
|---|---|
| 🧫 **All Specs** | `bundle exec rspec` |
| 🖥️ **Browser Specs** | `bundle exec rspec spec/browser` |
| 📸 **Page Screenshots** | `SCREENSHOTS=1 bundle exec rspec spec/browser/pages_spec.rb` (saved to `tmp/screenshots/`) |
| 🧹 **Linter** | `bundle exec rubocop` |
| 🔒 **Security Scan** | `bundle exec brakeman --force --no-pager` |
| 📦 **Gem Audit** | `bundle exec bundler-audit check --update` |

The browser specs need a headless Chrome. Install it once per machine (needs Node's `npx`, about 280 MB):

```bash
npx --yes @puppeteer/browsers install chrome-headless-shell@stable --path ~/.cache/schoolbell-chrome
```

- **Different Chrome:** set `CHROME_PATH` to its executable.
- **No Chrome:** the browser specs are skipped locally and fail in CI. A skipped spec has not checked anything.
- **Running only some specs:** the command exits with an error because coverage falls below the 95% minimum, so go by the `examples` line.

---

## 🛡️ Security

Security controls, threat mitigations, and vulnerability reporting instructions are documented in [SECURITY.md](SECURITY.md).

## 📄 License

Released under the [MIT License](LICENSE).
