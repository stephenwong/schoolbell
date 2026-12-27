# Runbook: Running SchoolBell on your own machine

Pick the smallest setup that does the job:

| You want to | Follow | You need |
|---|---|---|
| See the public demo pages | Steps 1 and 2 | Ruby 4, and a Firestore emulator |
| Use the signed-in pages with made-up data | [Click around with made-up data](ui-testing.md#click-around-with-made-up-data) | Ruby 4 and headless Chrome |
| Sign in with Google and scan a real newsletter | Steps 1 to 3 | Ruby 4, a Firestore emulator, a Google sign-in client and an OpenRouter key |
| Test the Firestore code | Steps 1 and 4 | Ruby 4, and a Firestore emulator |

## Step 1: Start the Firestore emulator

The emulator is a pretend copy of the database. Even the demo needs it, because the rate limiter keeps its counters in Firestore ([ADR-017](../adr/017-shared-firestore-rate-limit-store.md)). Without it, every page answers `Service Unavailable`.

With the `gcloud` tool and Java:

```bash
gcloud emulators firestore start --host-port=127.0.0.1:8085
```

Or with Docker:

```bash
docker compose up firestore
```

Leave it running in its own terminal. Its data disappears when it stops.

## Step 2: Start the app

```bash
bundle install
```

```bash
set -a && source .env.example && set +a && FIRESTORE_EMULATOR_HOST=127.0.0.1:8085 bundle exec puma -b tcp://127.0.0.1:8080
```

Verify: <http://localhost:8080> opens the demo with sample events.

You can't sign in yet, because `.env.example` holds a dummy Google client.

## Step 3: Sign in and scan for real

> **This uses real accounts.** *Add to Calendar* writes to a real Google Calendar, and every scan uses your OpenRouter credit. Make a separate test calendar first.

1. **Create a Google sign-in client.** In the [Google Cloud console](https://console.cloud.google.com/auth/clients), make an OAuth client of type *Web application* in **a separate project from the production one**. When someone disconnects or is refused, Google removes their access for every client in the same project, which would disconnect them from the live site too. Give the client exactly this redirect address: `http://localhost:8080/auth/callback`. Turn on the Google Calendar API in that separate project. If its sign-in screen is in *Testing*, add your own address to its test users.
2. **Copy the settings file.** Git ignores `.env`, so your real values stay on your machine. The `-n` stops this from overwriting a `.env` you already have.

   ```bash
   cp -n .env.example .env
   ```

3. **Change these values in `.env`.** Put single quotes around any value containing spaces or symbols such as `$` or `&`.

   | Setting | Value |
   |---|---|
   | `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` | From the client you just made |
   | `ALLOWED_EMAILS` | The Google address you will sign in with |
   | `DEFAULT_CALENDAR_ID` | Your test calendar's ID, from its settings in Google Calendar. `primary` means your main calendar |
   | `OPENROUTER_API_KEY` | Your own key, with a spending limit |
   | `ALLOWED_NEWSLETTER_HOSTS` | The newsletter's hostname, such as `school.example.edu.au` |

4. **Start the app with your settings:**

   ```bash
   set -a && source .env && set +a && FIRESTORE_EMULATOR_HOST=127.0.0.1:8085 bundle exec puma -b tcp://127.0.0.1:8080
   ```

5. **Open <http://localhost:8080/auth/login>.** Use `localhost`, not `127.0.0.1`: Google sends you back to `localhost`, and the browser treats them as different sites, so sign-in fails.

Verify: after signing in you land on the Events page, or on This week if you have already finished Getting started.

Settings are only read at startup, so restart the app after changing `.env`.

## Step 4: Test the Firestore code

`spec/store/firestore_rest_client_emulator_spec.rb` checks our Firestore client against the emulator. CI runs it on pull requests to `main` and pushes to `main`. On your machine it is skipped unless `FIRESTORE_EMULATOR_HOST` is set, so run it yourself when you change `lib/store/firestore_rest_client.rb` or its folder:

```bash
FIRESTORE_EMULATOR_HOST=127.0.0.1:8085 bundle exec rspec spec/store/firestore_rest_client_emulator_spec.rb
```

Verify: `0 failures`, with no `pending`. Ignore the coverage warning; it always appears when you run only some specs.

## When it doesn't work

| You see | Cause | Fix |
|---|---|---|
| `Service Unavailable` on every page | The app can't reach the emulator | Do step 1, and start the app with `FIRESTORE_EMULATOR_HOST` set |
| `Unable to load application: SchoolBell::ConfigError` | A setting is missing or badly formed; the message names it | Correct it and restart |
| `Address already in use` | Something else is using port 8080 | Stop it. If you change the port instead, change it in `OAUTH_REDIRECT_URI` and in the Google client too |
| Google shows `redirect_uri_mismatch` | The address in the Google client isn't exactly the one in step 3 | Correct it in the Google Cloud console |
| `Authentication failed` | You started on `127.0.0.1`, used two tabs, or took over 5 minutes | Start again at `http://localhost:8080/auth/login`, in one tab |
| `Forbidden: account is not allowlisted` | Your address isn't in `ALLOWED_EMAILS` | Add it to `.env` and restart |
| `Host is not in the allowed hosts list` | The newsletter's hostname isn't in `ALLOWED_NEWSLETTER_HOSTS` | Add it to `.env` and restart |
