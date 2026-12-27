# Runbook: Changing production settings

Use this guide to change who can sign in, which schools can be scanned, a key or password, or anything that needs a regular update.

| You want to | Change | Goes live |
|---|---|---|
| Let someone in, or remove them | Secret `ALLOWED_EMAILS` | When the app restarts |
| Allow another school's newsletters | Secret `ALLOWED_NEWSLETTER_HOSTS` | When the app restarts |
| Use a different Google Calendar | Secret `DEFAULT_CALENDAR_ID` | When the app restarts |
| Replace a key or password | The matching secret | When the app restarts |
| Switch AI model, or lower the daily scan limit | [`terraform/prod.tfvars`](#change-a-terraform-setting) | On deploy |
| Add school term dates and public holidays, or refresh Google's addresses | [A file in the repository](#regular-upkeep) | On deploy |

[terraform/README.md](../../terraform/README.md) covers how deploys work and the first-time setup.

## Change a secret

Run this once per terminal, from the repository folder:

```bash
PROJECT_ID="$(sed -nE 's/^project_id *= *"([^"]+)".*/\1/p' terraform/prod.tfvars)"
```

### 1. Read the current value

You replace the **whole** value, so start from the current one when you change a list. This prints private details on your screen; never paste them into an issue, a commit or a chat.

```bash
gcloud secrets versions access latest --secret=ALLOWED_EMAILS --project="$PROJECT_ID"
```

### 2. Check the new value

**A badly formed value stops the app from starting**, so check it first. This tests only the format and sends nothing anywhere:

```bash
set -a && source .env.example && set +a && ALLOWED_EMAILS='parent1@example.com,parent2@example.com' bundle exec ruby -r ./lib/config -e 'SchoolBell::Config.new; puts "OK"'
```

| Secret | Format | When it changes |
|---|---|---|
| `ALLOWED_EMAILS` | Google addresses separated by commas. No quotes: a stray quote passes the check but locks that person out | A removed person is signed out at the next restart. See [below](#remove-someone-completely) |
| `ALLOWED_NEWSLETTER_HOSTS` | Full hostnames separated by commas. No `https://`, paths or wildcards. List `www.` separately if the link uses it | Nothing else |
| `DEFAULT_CALENDAR_ID` | A calendar's ID. If two or more people sign in, it must be one calendar they share. `primary` means the main calendar of whoever presses the button, so it only works for one person | Events already added stay in the old calendar. Everyone who signs in needs permission to change the new one |
| `OPENROUTER_API_KEY` | From OpenRouter, with a monthly spending limit. Keep it separate from any key used for testing | Nothing else |
| `GOOGLE_CLIENT_SECRET` | From the Google sign-in client | Nothing else |
| `GOOGLE_CLIENT_ID` | From the Google sign-in client, which must list the `oauth_redirect_uri` in `terraform/prod.tfvars` | Change the client secret too. After the restart, everyone must open `/auth/login?reconsent=1` on the live site to reconnect their calendar; the **Reconnect** button may not appear |
| `SESSION_SECRET` | At least 64 characters | Everyone is signed out |
| `TOKEN_ENCRYPTION_KEY` | 32 random bytes in base64 | Every stored Google Calendar permission becomes unreadable. Everyone must press **Reconnect Google Calendar**, although Settings still says *Connected* |

### 3. Save it

For a list:

```bash
printf '%s' 'parent1@example.com,parent2@example.com' | gcloud secrets versions add ALLOWED_EMAILS --project="$PROJECT_ID" --data-file=-
```

For a key or password, use this instead. It asks for the value without showing it or keeping it in your shell history:

```bash
read -rs VALUE && printf '%s' "$VALUE" | gcloud secrets versions add OPENROUTER_API_KEY --project="$PROJECT_ID" --data-file=-; unset VALUE
```

To create a new random value and save it in one go:

```bash
openssl rand -hex 64 | gcloud secrets versions add SESSION_SECRET --project="$PROJECT_ID" --data-file=-
```

```bash
openssl rand -base64 32 | gcloud secrets versions add TOKEN_ENCRYPTION_KEY --project="$PROJECT_ID" --data-file=-
```

### 4. Restart the app

The app reads secrets only when it starts, so the old value stays in use until then.

- **No hurry:** leave the site alone. It shuts down within about 15 minutes of the last visit and reads the new value the next time someone opens it.
- **Now**, for example to remove someone: push an empty commit to `main`, which deploys a fresh copy. Re-running an older deploy doesn't work: it is skipped once newer code has been pushed.

  ```bash
  git commit --allow-empty -m "chore: restart the app to load new secrets" && git push origin main
  ```

Verify: open the live site and try the thing you changed. If it won't load, [undo the change](#undo-a-secret-change).

### 5. Cancel the old key

For `OPENROUTER_API_KEY` and `GOOGLE_CLIENT_SECRET`, the old value **keeps working at OpenRouter or Google until you cancel it**. Once the new one works on the live site, go to where you created the old one. Delete the old API key, or disable and then delete the old client secret. After that, you can't undo the change by going back to the old version.

**If the key leaked**, don't wait for the app to shut down by itself: restart it now, check it, then cancel the old key straight away.

### Remove someone completely

1. Ask them to press **Disconnect Google Calendar** in Settings. This deletes their stored Google permission, which removing their address doesn't do.
2. Remove their address from `ALLOWED_EMAILS` and restart the app now.

If they can't do step 1, find the record with their email address in the Firestore `oauth_tokens` collection (its name starts with `firestore_prefix` from `terraform/prod.tfvars`) and delete it.

### Undo a secret change

Find the number of the last good version:

```bash
gcloud secrets versions list ALLOWED_EMAILS --project="$PROJECT_ID"
```

Copy it back as the newest version, then restart the app:

```bash
gcloud secrets versions access <number> --secret=ALLOWED_EMAILS --project="$PROJECT_ID" | gcloud secrets versions add ALLOWED_EMAILS --project="$PROJECT_ID" --data-file=-
```

Don't just disable the bad version. The app always asks for the newest one, even if it is disabled.

## Change a Terraform setting

Edit `terraform/prod.tfvars`, run `bundle exec rspec spec/infra spec/config_spec.rb`, then merge to `main`. Never run `terraform apply` yourself.

| Setting | Notes |
|---|---|
| `max_daily_ai_calls` | The most AI calls in a day. A scan usually uses 2. Production is already at the maximum of 50. Going higher is a cost decision: it needs an ADR, plus changes to `lib/config.rb`, `terraform/variables.tf` and their specs |
| `extraction_model` | Reads the newsletters. Use the name on OpenRouter, such as `company/model`. Change it in `.env.example`, `lib/config.rb` and `spec/support/test_env.rb` too, and move `live: true` in `evals/models.yml` |
| `decision_model` | Finds duplicates. Change it in `.env.example`, `lib/config.rb`, `evals/models.yml` and the specs that name it too |

A new model must [pass the model tests](compare-models.md) first. Then [try it on a real newsletter](ai-extraction.md#try-it-on-a-real-newsletter). Changing model needs an ADR.

## Regular upkeep

Everything else updates itself on each build ([ADR-021](../adr/021-latest-versions-over-pinning.md)). These don't:

| What | When | If you forget |
|---|---|---|
| [School term dates and public holidays](#add-school-term-dates) | Every January, and new years before 2031 | Events say "Week of 3 Feb" instead of "Term 1 · Week 1", and routine reminders go off on days off, or stay silent on school days |
| [Google's proxy addresses](#refresh-googles-proxy-addresses) | Every few months, or when every page says `Forbidden` | The whole site can be blocked |
| AI models | When OpenRouter announces that one is going | Scans fail |
| OpenRouter credit and the key's spending limit | When OpenRouter says it is running low | Scans fail, and duplicates are found with simpler matching |
| htmx (`public/htmx.min.js`) | When a release fixes something you need. Replace the file, then run `bundle exec rspec spec/browser` | You miss fixes |
| Demo events (`data/sample_extracted.json`), newsletters (`DEMO_NEWSLETTERS`), routines (`SAMPLE_YEAR_START`) and the first day of the sample week (`DEMO_TODAY`), the last three in `lib/routes/demo/sample_data.rb` | Before 3 October 2030. Change all four together | Demo events move to the Past tab, the routines show a finished term, and the demo specs start to fail, which stops every deploy |

### Add school term dates

Each January, check the years already listed too. The days when only staff attend are published late, so from 2028 on they are missing until you add them. For the public holidays, do step 4.

1. In `spec/term_calendar_spec.rb`, find the `NSW_TERMS data` examples. Update the range of years in the first and the number of years (`* 6`) in the second, and check that both fail.
2. Add the year to `NSW_TERMS` in `lib/term_calendar.rb`. Use the **Eastern division** dates from the NSW Department of Education's [calendar page](https://education.nsw.gov.au/schooling/calendars/future-and-past-nsw-term-and-vacation-dates).
   - Start each term on the first day the page gives, even if only staff attend: schools count Week 1 from it.
   - If the page lists school development days at the start of a term, add the first day after them as a third date. Weekly routines start then.
3. Run `bundle exec rspec spec/term_calendar_spec.rb`.
4. Compare `lib/public_holidays.rb` with the NSW Government's [public holidays page](https://www.nsw.gov.au/about-nsw/public-holidays), and set `OFFICIAL_UNTIL` to the last year it lists. Leave out the August Bank Holiday and dates at a weekend. Then run `bundle exec rspec spec/public_holidays_spec.rb`.
5. After the deploy, any routine that this changes is listed as out of date. Press **Update all** on that page.

### Refresh Google's proxy addresses

`config/trusted_proxy_cidrs.txt` is a copy of the address ranges Google publishes, without its public DNS servers. This compares the copy with today's list:

```bash
curl -s https://www.gstatic.com/ipranges/goog.json | ruby -rjson -e 'live = JSON.parse($stdin.read)["prefixes"].flat_map(&:values) - %w[8.8.4.0/24 8.8.8.0/24]; ours = File.readlines("config/trusted_proxy_cidrs.txt", chomp: true).grep(/\A\h/); puts "Add: #{(live - ours).inspect}", "No longer listed: #{(ours - live).inspect}"'
```

Add the missing ranges to the file, run `bundle exec rspec spec/infra spec/security`, and merge to `main`. Read the note at the top of the file before removing any.
