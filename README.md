# 🔔 SchoolBell

[![CI/CD](../../actions/workflows/ci-cd.yml/badge.svg)](../../actions/workflows/ci-cd.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
![Ruby](https://img.shields.io/badge/Ruby-4-CC342D?logo=ruby&logoColor=white)
![Google Cloud Run](https://img.shields.io/badge/Google%20Cloud%20Run-Deploy-4285F4?logo=googlecloud&logoColor=white)
![OpenRouter](https://img.shields.io/badge/OpenRouter-Structured%20JSON-8E75B2)

Turn Australian school web eNewsletters (like Schoolzine) into reviewed Google Calendar events—without the weekly copy-paste chore! 🏫✨📅

**[👀 Try the live demo](https://schoolbell-sw01.web.app/demo)** with sample data. No sign-in needed, and nothing you do is saved.

<p align="center">
  <img src="docs/screenshots/demo.jpg" alt="SchoolBell demo: the three-step guide above the search box and event review queue" width="720">
</p>

## 💡 Why SchoolBell?

School newsletters bury dates, permission deadlines and weekly routines in long web pages and flyer images. SchoolBell pulls them out, shows only what matters for your kids' year groups, and adds what you approve to your family Google Calendar.

**It's built for one household** that runs its own copy:

- **School terms:** NSW public school terms (Eastern division), 2025 to 2030. Schools with other term dates may see the wrong term and week labels, weekly routines may start or stop on the wrong dates, and This week may show or hide them on the wrong days. Check them before adding.
- **Year groups:** Kindergarten to Year 6.
- **Newsletters:** public web pages, such as Schoolzine, from the school sites you list. PDFs and pages behind a login don't work.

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

- 🧭 **Getting started card** that walks new users through the three steps.
- 🖼️ **Reads flyers too:** up to 6 images per newsletter, skipping ads, logos and galleries, and putting flyers ahead of photos.
- 🔁 **Duplicate handling:** repeats are merged, and possible duplicates are flagged for you to decide.
- 🗓️ **This week:** one page with what is on today and over the next six days, with your children's names on each item, due dates and overdue to-dos. It can be printed for the fridge or copied as text, with only the items you have added. It becomes your first page once you have finished Getting started.
- 🏖️ **Days with no school:** This week lists pupil-free days and public holidays up to eight weeks ahead, with one tap for a reminder to arrange care. Mark an event as a day off, or type the dates in Settings.
- 📋 **Review tabs** (Upcoming, To-do, To review, Added, Skipped, Past) with editing and Undo.
- ☑️ **Select events:** tick a week, a year group or single events, then add up to 25, skip them all or merge duplicates. Skip asks first if another of your children's year groups has an event too, or if any will be taken out of Google Calendar (up to 25 at a time). One Undo brings back the events that weren't in the calendar, and the others have Undo on their own cards.
- 🎒 **What to bring or wear:** what the newsletter says, or an AI suggestion that is always marked as one and reaches the calendar only when you tap "Use this".
- ✅ **To-do list:** what is due soonest, one tick for the whole family, your own wording, and an optional calendar reminder with an alert at 9pm the night before.
- 🔎 **Search** titles, places, notes, dates, year groups and children's names, such as "gold coin" or "term 4 week 3".
- 🙈 **Hidden words:** hide events your family never goes to, such as Mass or band, with keep words for exceptions. Nothing is deleted.
- 🎒 **Routines** such as sport and library day, every week, every second week or once a month (such as the first Tuesday). They are added as reminders in the morning and the evening before, at times you choose. They skip holidays and days with no school. When those days change, one page lists the routines to update.
- 🔗 **Links back to the source:** every event shows which newsletter it came from.
- 🗑️ **Skip clears the calendar too:** skipping something you have added asks first, then takes it out of Google Calendar.
- 📅 **Safe to repeat:** scanning or adding something again updates it instead of creating a copy.

---

## 🔏 Privacy & Cost

- **Sent to AI models through OpenRouter:** the newsletter's text and flyer images, plus the titles, dates, start times, weekdays and year groups of saved events and routines, to spot duplicates. The children's names you save in Settings are not sent, but a name that appears in a newsletter, or that you type into a title, can be. OpenRouter passes the text to a company that runs the model. Only companies that don't train on it are used, but they can keep some of it for abuse checks.
- **Sent to Google Calendar:** only the events, routines and reminders you add. Each entry includes the names and school years of the children it applies to. Entries for the whole school, or with no year group, include every child.
- **Kept in your own Firestore database:** events and routines for about 180 days after they end, and newsletter records for about a year after they were last processed. Some things have no expiry date:
  - **Children's names and school years** stay until you remove them in Settings.
  - **Hidden words and keep words** stay until you remove them in Settings. They are not sent to the AI models.
  - **Days with no school that you type in Settings** stay until you remove them, and are not sent to the AI models.
  - **A routine in your calendar with no end date** stays until you give it one, or take it out of the calendar with **Skip**. It is then kept for about 180 days.
  - **Your Google access (stored encrypted) and email address** stay until you press **Disconnect Google Calendar**.
  - **A Google account ID** stays for each person who has finished or closed the Getting started card. It isn't their email address, and the app has no button to remove it.
- **Who can sign in:** only the Google accounts you list.
- **Cost control:** a daily cap on AI calls (50 in production), and Cloud Run shuts down when nobody is using it.

See [SECURITY.md](SECURITY.md) for the security controls.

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
    Ingest -->|"Text + Flyer Images"| AI["🤖 OpenRouter<br/>(Muse Ember, Gemini Decision)"]
    App -->|"Notices, Routines & Settings"| Firestore[("🔥 Firestore")]
    Sync -->|"Idempotent Sync"| GCal["📅 Google Calendar"]
```

- 🖥️ **One Ruby app, no build step:** pages are rendered on the server and updated in place with HTMX.
- 🔒 **AI output is never trusted:** everything a model returns is cleaned and checked before it is saved.
- 📐 **Design decisions** are recorded in [`docs/adr/`](docs/adr/README.md).

---

## 🧰 Tech Stack

| Layer | Choice | Why |
|---|---|---|
| 🌐 **Web App** | Ruby 4 (latest), Roda, Puma, Erubi | Fast cold starts on Cloud Run, minimal memory |
| ⚡ **Frontend** | Vendored HTMX + plain CSS & JS | Zero Node/webpack build step |
| 🧠 **Extraction** | Pure-Ruby HTML extractor + AI models through OpenRouter | No headless browser or OCR binaries |
| 🔥 **Database** | Google Cloud Firestore | Prefix-isolated (`local_`, `prod_`) |
| ☁️ **Hosting** | Firebase Hosting + Google Cloud Run | Scales to zero (`min-instances=0`) |
| 🏗️ **Infrastructure** | Terraform (applied by GitHub Actions) | One source of truth for all GCP and deploy config |

---

## 🚀 Local Quickstart

Both options open the **demo pages** with sample data. To sign in with Google and scan a real newsletter, see [Running SchoolBell on your own machine](docs/runbooks/run-locally.md).

### 🐳 Option 1: Docker Compose
```bash
docker compose up --build
```
Open `http://localhost:8080` 🎉 This starts the app and a local Firestore emulator.

### 💎 Option 2: Ruby and the Firestore Emulator
You need Ruby 4, Java and the [`gcloud` CLI](https://cloud.google.com/sdk/docs/install). Every page needs Firestore, even the demo, so start the emulator first and leave it running:
```bash
gcloud emulators firestore start --host-port=127.0.0.1:8085
```
Then, in a second terminal:
```bash
bundle install
set -a && source .env.example && set +a
FIRESTORE_EMULATOR_HOST=127.0.0.1:8085 bundle exec puma -b tcp://127.0.0.1:8080
```
Open `http://localhost:8080` 👀

---

## ☁️ Infrastructure & Deployment

- 🧭 **Source of truth:** [`terraform/`](terraform/README.md) manages all Google Cloud resources and production settings.
- 🧩 **Covers:** APIs, Artifact Registry, Firestore + TTLs, service accounts/IAM/WIF, Secret Manager shells, Cloud Run, and Firebase Hosting/rules.
- 🚀 **On push to `main`:** GitHub Actions runs tests, builds/scans/pushes the SHA image, then `terraform apply` deploys code and infrastructure together. The publish and deploy are skipped when only docs, workflows or lint settings have changed since the last successful push.
- 📖 **Setup details:** See [`terraform/README.md`](terraform/README.md) for the one-time bootstrap, adoption notes, and manual secret population.

---

## 🧪 Testing & Quality Checks

| Check | Command |
|---|---|
| 🧫 **All Specs** | `bundle exec rspec` |
| ⚡ **All but Browser Specs** | `bundle exec rspec --exclude-pattern 'spec/browser/**/*_spec.rb'` (about 15 seconds) |
| 🖥️ **Browser Specs** | `bundle exec rspec spec/browser` |
| 📸 **Page Screenshots** | `SCREENSHOTS=1 bundle exec rspec spec/browser` (saved to `tmp/screenshots/`) |
| 🧹 **Linter** | `bundle exec rubocop` |
| 🔒 **Security Scan** | `bundle exec brakeman --force --no-pager` |
| 🎯 **AI Model Test** | `bundle exec ruby evals/run.rb muse-ember-high` (costs money, see [Comparing AI models](docs/runbooks/compare-models.md)) |
| 📦 **Gem Audit** | `bundle exec bundler-audit check --update` |

The browser specs need a headless Chrome. Install it once per machine (needs Node's `npx`, about 280 MB):

```bash
npx --yes @puppeteer/browsers install chrome-headless-shell@stable --path ~/.cache/schoolbell-chrome
```

Without Chrome, the browser specs are skipped and check nothing. Running only a few specs ends with a coverage error, so go by the `examples` line. [Testing the UI](docs/runbooks/ui-testing.md) covers writing specs, running them four files at a time, screenshots and fixing failures.

---

## 📚 Documentation

| For | Read |
|---|---|
| Step-by-step guides: UI testing, running locally, production problems, settings, AI extraction | [Runbooks](docs/runbooks/README.md) |
| What each part of the code does | [Architecture](docs/architecture.md) |
| Why things are built this way | [Decision records](docs/adr/README.md) |
| Cloud setup and deploys | [Terraform guide](terraform/README.md) |
| Rules for coding agents and contributors | [AGENTS.md](AGENTS.md) |

---

## 🛡️ Security

Security controls, threat mitigations, and vulnerability reporting instructions are documented in [SECURITY.md](SECURITY.md).

## 📄 License

Released under the [MIT License](LICENSE).
