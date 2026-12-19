# 🔔 SchoolBell

[![CI/CD](https://github.com/stephenwong/schoolbell/actions/workflows/ci-cd.yml/badge.svg)](https://github.com/stephenwong/schoolbell/actions/workflows/ci-cd.yml)
![Ruby](https://img.shields.io/badge/Ruby-4.0.10-CC342D?logo=ruby&logoColor=white)
![Google Cloud Run](https://img.shields.io/badge/Google%20Cloud%20Run-Deploy-4285F4?logo=googlecloud&logoColor=white)
![Gemini API](https://img.shields.io/badge/Gemini%20API-Structured%20JSON-8E75B2?logo=googlegemini&logoColor=white)

Turn Australian school web eNewsletters (like Schoolzine) into reviewed Google Calendar events—without the weekly copy-paste chore! 🏫✨📅

---

## ✨ Features

- 🔗 **One-Link Newsletter Ingestion**: Paste your school's eNewsletter URL and SchoolBell fetches the HTML plus up to 6 event flyer images (automatically skipping ads, sponsor banners, and photo galleries).
- 🤖 **Smart AI Extraction**: Uses the Gemini API to pull out event titles, dates, times, year groups, locations, parent action items, and permission deadlines into clean, validated JSON.
- 📋 **Fast 5-Tab Review Queue**: Breeze through **Upcoming** (default), **To review**, **Added**, **Skipped**, and **Past** events in a snappy HTMX UI—with quick inline edits, low-confidence flags, and one-click **Undo** on skips.
- 🎒 **Family Year-Group Filters**: Configure your kids' default year groups in **Settings** so everyone in the household immediately sees the events that matter most.
- 🔁 **Recurring Routines (`/routines`)**: Automatically extracts weekly schedules (e.g., sports, library, band) in the same Gemini call—or add them manually—auto-filtered to your saved Family Year Groups and synced as `RRULE` morning reminders (`07:00–07:15`, transparent, night-before + morning-of popups).
- 📅 **Idempotent Google Calendar Sync**: Approve events to sync them straight to your shared family Google Calendar—no duplicates, even if you re-ingest a newsletter.
- 🛡️ **Defense-in-Depth Security**: Built with strict CSP, SSRF-pinned HTTPS fetching, AES-256-GCM encrypted OAuth tokens, server-side session revocation, 64 KiB body caps, and daily Gemini cost caps.
- 🧹 **Tidy Auto-Retention**: Notices automatically expire via a 180-day Firestore TTL (30-day minimum floor), while re-ingesting a newsletter preserves your existing approved/skipped statuses.

<p align="center">
  <img src="docs/screenshots/demo.jpg" alt="SchoolBell event review queue screenshot" width="600">
</p>

---

## 🧭 How It Works

```mermaid
flowchart LR
    U["👨‍👩‍👧‍👦 Parent (Browser)"] -->|"Paste URL"| APP["🔔 SchoolBell (Roda + HTMX)"]
    APP -->|"Fetch HTML + Flyers"| NEWS["📰 School eNewsletter"]
    APP -->|"Extract Events (JSON)"| AI["🤖 Gemini API"]
    APP -->|"Save Queue"| DB[("🔥 Firestore")]
    U -->|"Review & Approve"| APP
    APP -->|"Sync Events"| CAL["📅 Shared Google Calendar"]
```

1. **Paste a link** 🔗 — Drop in the school eNewsletter URL on `/newsletters`.
2. **Let AI do the reading** 🤖 — Gemini extracts structured dates, times, year groups, and deadlines from both text and flyer images.
3. **Review in seconds** ✅ — Tweak anything that looks off, filter by your kids' year groups, and skip what doesn't apply.
4. **Sync to Calendar** 📅 — Hit **Add to Calendar** and your family calendar is up to date!

---

## 🧰 Tech Stack

| Layer | Choice | Why |
|---|---|---|
| 🌐 **Web App** | Ruby 4.0.10, Roda, Puma, Erubi | Fast cold starts on Cloud Run, minimal memory |
| ⚡ **Frontend** | Vendored HTMX + plain CSS & JS | Zero Node/webpack build step |
| 🧠 **Extraction** | Pure-Ruby HTML extractor + Gemini API | No headless browser or OCR binaries |
| 🔥 **Database** | Google Cloud Firestore | Prefix-isolated (`local_`, `prod_`) |
| ☁️ **Hosting** | Firebase Hosting + Google Cloud Run | Scales to zero (`min-instances=0`) |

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

## 🧪 Testing & Quality Checks

| Check | Command |
|---|---|
| 🧫 **Unit & Request Specs** | `bundle exec rspec` |
| 🧹 **Linter** | `bundle exec rubocop` |
| 🔒 **Security Scan** | `bundle exec brakeman --force --no-pager` |
| 📦 **Gem Audit** | `bundle exec bundler-audit check --update` |

---

## ☁️ Cloud Run Deployment

### 🛠️ First-Time GCP Setup
Run the bootstrap script once to enable APIs, create Artifact Registry, Firestore, service accounts, Secret Manager placeholders, and keyless GitHub Actions auth (WIF):
```bash
PROJECT_ID=my-gcp-project GITHUB_REPO=owner/schoolbell ./scripts/bootstrap.sh
```
Then populate the created secrets in Secret Manager (`GEMINI_API_KEY`, `ALLOWED_EMAILS`, `TOKEN_ENCRYPTION_KEY`, `SESSION_SECRET`, `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `DEFAULT_CALENDAR_ID`, `ALLOWED_NEWSLETTER_HOSTS`) 🔑

Enable Firestore TTL policies once so expired notices (180-day TTL), routines (180-day TTL), session revocations (7-day TTL), and newsletters (365-day TTL) clean themselves up automatically:
```bash
gcloud firestore fields ttls update expires_at --collection-group=<FIRESTORE_PREFIX>notices --enable-ttl
gcloud firestore fields ttls update expires_at --collection-group=<FIRESTORE_PREFIX>routines --enable-ttl
gcloud firestore fields ttls update expires_at --collection-group=<FIRESTORE_PREFIX>session_revocations --enable-ttl
gcloud firestore fields ttls update expires_at --collection-group=<FIRESTORE_PREFIX>newsletters --enable-ttl
```

### 📊 Monitoring & Budget Alerts
Configure Cloud Monitoring log-based alerts for the following structured security events:
- `jsonPayload.event="scanner_banned"`
- `jsonPayload.event="ssrf_blocked"`
- `jsonPayload.event="quota_exceeded"`
- `jsonPayload.event="auth_rejected"`

Also configure a **GCP Billing Budget alert** (e.g., at $1 / $5 thresholds) to catch unexpected traffic or API spend early.

### 🔄 CI/CD Pipeline ([`.github/workflows/ci-cd.yml`](.github/workflows/ci-cd.yml))

| Stage | What It Does |
|---|---|
| 🧪 **1. `ci`** | Runs `gitleaks`, `rubocop`, `brakeman`, `bundler-audit`, and `rspec` |
| 🚢 **2. `deploy-prod`** | Automatically builds & pushes the container image and deploys `schoolbell-prod` when `ci` passes on `main` |

### ⏪ Instant Rollback
```bash
gcloud run revisions list --service=schoolbell-prod --region=australia-southeast1
gcloud run services update-traffic schoolbell-prod \
  --region=australia-southeast1 \
  --to-revisions=schoolbell-prod-00001-abc=100
```
