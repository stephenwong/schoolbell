# SchoolBell

[![CI/CD](https://github.com/stephenwong/schoolbell/actions/workflows/ci-cd.yml/badge.svg)](https://github.com/stephenwong/schoolbell/actions/workflows/ci-cd.yml)
![Ruby](https://img.shields.io/badge/Ruby-4.0.10-CC342D?logo=ruby&logoColor=white)
![Google Cloud Run](https://img.shields.io/badge/Google%20Cloud%20Run-Deploy-4285F4?logo=googlecloud&logoColor=white)
![Gemini API](https://img.shields.io/badge/Gemini%20API-Structured%20JSON-8E75B2?logo=googlegemini&logoColor=white)

Turn Australian school web eNewsletters (like Schoolzine) into reviewed Google Calendar events—without manual copy-pasting.

<p align="center">
  <img src="docs/screenshots/demo.jpg" alt="SchoolBell event review queue screenshot" width="600">
</p>

---

## How It Works

```mermaid
flowchart LR
    U["Parent (Browser)"] -->|"Paste URL"| APP["SchoolBell (Roda + HTMX)"]
    APP -->|"Fetch HTML + Flyers"| NEWS["School eNewsletter"]
    APP -->|"Extract Events (JSON)"| AI["Gemini API"]
    APP -->|"Save Queue"| DB[("Firestore")]
    U -->|"Review & Approve"| APP
    APP -->|"Sync Events"| CAL["Shared Google Calendar"]
```

- **Paste a newsletter link**: SchoolBell safely fetches the web page and up to 6 flyer images (ignoring ads, galleries, and banners).
- **AI extraction**: Gemini pulls out dates, times, year groups, locations, and parent action deadlines into structured JSON.
- **Fast review queue**: 5-tab Events lifecycle views (**Upcoming** default, **To review**, **Added**, **Skipped**, **Past**) in a lightweight HTMX UI. Edit, approve, or skip extracted events (with inline **Undo** on skip). Low-confidence items are flagged for review.
- **One-click sync**: Approved events sync idempotently to your shared family Google Calendar.
- **Retention & re-ingest safety**: Notices carry a 180-day `expires_at` TTL timestamp (with a 30-day minimum floor), and re-ingesting a newsletter preserves existing event statuses (e.g., approved/skipped).

---

## Tech Stack

| Layer | Choice | Why |
|---|---|---|
| **Web App** | Ruby 4.0.10, Roda, Puma, Erubi | Fast cold starts on Cloud Run, minimal memory |
| **Frontend** | Vendored HTMX + plain CSS | Zero Node/webpack build step |
| **Extraction** | Pure-Ruby HTML extractor + Gemini API | No headless browser or OCR binaries |
| **Database** | Google Cloud Firestore | Prefix-isolated (`local_`, `prod_`) |
| **Hosting** | Google Cloud Run | Scales to zero (`min-instances=0`) |

---

## Local Quickstart

### Option 1: Docker Compose (App + Firestore Emulator)
```bash
docker compose up --build
```
Open `http://localhost:8080`. Uses `.env.example` defaults and a local Firestore emulator on port `8085`.

### Option 2: Ruby Only (Demo Mode)
Run without Docker, Firestore, or a Gemini API key using the built-in sample data (`public/sample_extracted.json`):
```bash
set -a && source .env.example && set +a
bundle exec puma -b tcp://0.0.0.0:8080
```
Open `http://localhost:8080/demo`.

---

## Testing & Quality Checks

| Check | Command |
|---|---|
| **Unit & Request Specs** | `bundle exec rspec` |
| **Linter** | `bundle exec rubocop` |
| **Security Scan** | `bundle exec brakeman --force --no-pager` |
| **Gem Audit** | `bundle exec bundler-audit check --update` |

---

## Cloud Run Deployment

### First-Time GCP Setup
Run the bootstrap script once to enable APIs, create Artifact Registry, Firestore, service accounts, Secret Manager placeholders, and keyless GitHub Actions auth (WIF):
```bash
PROJECT_ID=my-gcp-project GITHUB_REPO=owner/schoolbell ./scripts/bootstrap.sh
```
Then populate the created secrets in Secret Manager (`GEMINI_API_KEY`, `ALLOWED_EMAILS`, `TOKEN_ENCRYPTION_KEY`, `SESSION_SECRET`, `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `DEFAULT_CALENDAR_ID`).

Enable the Firestore TTL policy once so expired `{prefix}notices` documents (180-day `expires_at` TTL, 30-day minimum floor) are automatically deleted:
```bash
gcloud firestore fields ttls update expires_at --collection-group=<FIRESTORE_PREFIX>notices --enable-ttl
```

### CI/CD Pipeline ([`.github/workflows/ci-cd.yml`](.github/workflows/ci-cd.yml))

| Stage | What It Does |
|---|---|
| **1. `ci`** | Runs `gitleaks`, `rubocop`, `brakeman`, `bundler-audit`, and `rspec` |
| **2. `deploy-prod`** | Automatically builds & pushes container image and deploys `schoolbell-prod` when `ci` passes on `main` |

### Instant Rollback
```bash
gcloud run revisions list --service=schoolbell-prod --region=australia-southeast1
gcloud run services update-traffic schoolbell-prod \
  --region=australia-southeast1 \
  --to-revisions=schoolbell-prod-00001-abc=100
```
