# Runbook: Fixing a problem in production

Use this guide when the live site is down, a scan or calendar sync fails, or a deploy goes red. If the trouble started right after a deploy, go straight to [Undo a deploy](#undo-a-deploy).

## Read the logs

Run this once per terminal, from the repository folder. It reads the project and service names from the Terraform settings:

```bash
PROJECT_ID="$(sed -nE 's/^project_id *= *"([^"]+)".*/\1/p' terraform/prod.tfvars)"
SERVICE="$(sed -nE 's/^service_name *= *"([^"]+)".*/\1/p' terraform/prod.tfvars)"
```

You also need the `gcloud` tool, signed in to an account that can see the project (`gcloud auth login`).

**Warnings and errors from the last day, newest first:**

```bash
gcloud logging read "resource.type=cloud_run_revision AND resource.labels.service_name=\"$SERVICE\" AND severity>=WARNING AND jsonPayload.event:*" --project="$PROJECT_ID" --freshness=1d --limit=50 --format="table(timestamp.date(tz=LOCAL), severity, jsonPayload.event, jsonPayload.message)"
```

**One kind of event, in full** (change the event name to one from the tables below):

```bash
gcloud logging read "resource.type=cloud_run_revision AND resource.labels.service_name=\"$SERVICE\" AND jsonPayload.event=newsletter_ingest_failed" --project="$PROJECT_ID" --freshness=7d --limit=10 --format="yaml(timestamp, jsonPayload)"
```

**The app won't start.** These lines are plain text, so the commands above miss them:

```bash
gcloud logging read "resource.type=cloud_run_revision AND resource.labels.service_name=\"$SERVICE\" AND textPayload:\"Unable to load application\"" --project="$PROJECT_ID" --freshness=1d --limit=5 --format="value(timestamp, textPayload)"
```

Email addresses and tokens are removed from the app's own log lines and user IDs are scrambled, but event titles can appear. Check before pasting a log anywhere public.

## The whole site

| You see | Cause | Log event | Fix |
|---|---|---|---|
| `Forbidden` on every page, for everyone | The list of Google's proxy addresses is out of date | `request_rejected`, reason `invalid_host` | [Refresh the list](production-settings.md#refresh-googles-proxy-addresses) |
| `Forbidden` on every page, only for you | Three requests in a minute looked like an attack scan, so your address is blocked for 15 minutes | `scanner_banned` | Wait, or use another network |
| `Too Many Requests` | Too many requests in a minute from one address | `rate_limit_triggered`; `matched` names the limit | Wait a minute |
| `Service Unavailable` on every page | The app can't reach Firestore | `rate_limit_store_unavailable` | Check the [Google Cloud status page](https://status.cloud.google.com/), then recent Terraform changes |
| An error page that isn't ours, and no app log lines | The app can't start, usually because of a bad setting | `Unable to load application`, as plain text | [Put the old value back](production-settings.md#undo-a-secret-change) |
| `Internal Server Error` | A bug | `unhandled_error` | Undo the deploy, or fix the bug |
| The first visit is slow, then all is well | Normal. The app shuts down when nobody is using it | `app_boot`, `slow_request` | Nothing |

## Signing in

| You see | Cause | Fix |
|---|---|---|
| `Forbidden: account is not allowlisted` | The Google address isn't in `ALLOWED_EMAILS` | [Add it](production-settings.md#change-a-secret) |
| `Authentication failed`, once | Sign-in took over 5 minutes, was cancelled, or was open in two tabs | Try again in one tab |
| `Authentication failed`, every time | Often a wrong or expired `GOOGLE_CLIENT_SECRET`. The `auth_failed` log line gives the reason | Replace the secret |
| Google shows `redirect_uri_mismatch` | The Google client doesn't list the live site's address | Add the `oauth_redirect_uri` from `terraform/prod.tfvars` to the client |
| Asked to sign in again | Normal after 7 days, or 1 day without a visit | Sign in |

## Scanning a newsletter

The page says why a scan failed. The same reason is in the `newsletter_ingest_failed` log event.

| Reason shown | Fix |
|---|---|
| `Host is not in the allowed hosts list` | [Add the hostname](production-settings.md#change-a-secret) to `ALLOWED_NEWSLETTER_HOSTS` |
| `Unexpected HTTP status …` | Open the link in a private window. It must work without signing in |
| `Expected HTML Content-Type` | The link is a PDF or an image. Only web-page newsletters work |
| `Unsupported Content-Encoding` | The school's website packs the page in a way the app can't open. Try again. If it still fails, add its events straight to Google Calendar |
| `Failed to fetch URL: EOFError` | The page was cut off part-way. Try again in a few minutes |
| `HTML newsletter contains no readable text` | The page builds its text with JavaScript or shows it as pictures. It can't be scanned |
| `Daily AI quota exceeded` | Wait until midnight Sydney time. The limit is [already at its maximum](production-settings.md#change-a-terraform-setting) |
| `OpenRouter client error (HTTP 401)` or `403` | Check the OpenRouter key, and [replace it](production-settings.md#change-a-secret) if needed |
| `OpenRouter client error (HTTP 402)` | The OpenRouter credit or the key's spending limit has run out. Top it up or raise the limit on OpenRouter |
| `OpenRouter client error (HTTP 400)` or `404` | OpenRouter has probably dropped the model, or no host of it meets the app's privacy rule. [Switch model](production-settings.md#change-a-terraform-setting) |
| `OpenRouter answer was cut off` or `blocked` | Press **Rescan**. If it keeps happening, [test another model](compare-models.md) |
| Any other `OpenRouter …` error, or anything saying `timed out`, `timeout` or `time budget` | Try again in a few minutes |
| `Something went wrong while scanning …` | A bug or a database problem. Look for `newsletter_ingest_unexpected_error` |

## Google Calendar

| You see | Cause | Fix |
|---|---|---|
| `Google Calendar authorization expired. Please reconnect.` | Google withdrew access, or `TOKEN_ENCRYPTION_KEY` changed. There is often no log line for this | Press **Reconnect Google Calendar** on the card. Signing out and in again isn't enough |
| The same message every 7 days | The Google sign-in client is still in *Testing*, where [access lasts 7 days](https://developers.google.com/identity/protocols/oauth2#expiration) | Publish it in the Google Cloud console, then reconnect |
| `Google Calendar rejected this event …` | Its details don't make sense to Google | Press **Edit**, check the dates and times, then try again |
| `Could not sync to Google Calendar …` | Look at `status_code` in the `calendar_sync_failed` log event. `403`: this person may not be allowed to change the calendar. `404`: the calendar wasn't found, or isn't shared with this person. Anything else: a Google fault | For 403 or 404, check `DEFAULT_CALENDAR_ID` and who the calendar is shared with. Otherwise try again |
| `… still in Google Calendar. Use Remove from Calendar to try again.`, or `Use Remove reminder`. After skipping several, `… still in it. Look for them in the Skipped tab.` | Google couldn't remove the entry or the reminder. After skipping several, someone may also have pressed Stop. The `calendar_sync_failed` log event has the `status_code`, as above. A skip or a tick is still saved | Press the button that the message names. After skipping several, press it on each of those cards in the Skipped tab. If it says that some `may still be in Google Calendar`, a reply was lost, so refresh the page first. If the message also says that authorization expired, reconnect first |
| A routine was skipped, but its later weeks are still in Google Calendar | Someone changed it there with "This and following events", which made a second entry for those weeks. Skip removes only the first (ADR-034, taking items out of Google Calendar) | Delete the later weeks in Google Calendar: open one, then choose "This and following events" |
| `This event was deleted from Google Calendar.` | Someone deleted it there, or `DEFAULT_CALENDAR_ID` changed | Press **Add back to Calendar** |

## Events that are missing, wrong or doubled

| You see | Do this |
|---|---|
| An event is missing | Search for it, look in every tab, and press **Show all year groups**. If it isn't there, look for its title in the `ingestion_item_dropped` log event: `low_relevance` means the AI judged it not worth listing, and `routine_overlap` means it matched a weekly routine. You can press **Rescan** on the newsletter, but there is no way to add an event by hand |
| The same event twice | **Actions ▾ → Clean up duplicates**. If they are still separate, use **Actions ▾ → Select events**, tick both and press **Compare & merge** |
| Two different events became one | There is no undo. Edit the card that is left, and add the other event straight to Google Calendar |
| A wrong date, time or place | Press **Edit**. If it keeps happening, see [Changing what the AI reads](ai-extraction.md) |
| The same newsletter listed twice | Press **Rescan** on the one to keep. It absorbs the other if both have the same link and print a date in the same week. Copies whose heading prints no date stay listed, because they may be different issues |
| "Some events could not be checked" after cleaning up duplicates | Run it again. If it keeps happening, look for `dedup_sweep_item_failed` (an event couldn't be saved, or had just changed) or `dedup_sweep_deadline_exceeded` (out of time) |
| More duplicates than usual | Look for `decisions_fallback`. The AI duplicate check failed, so simpler matching was used. Run **Clean up duplicates** later |

## A deploy failed

Find the run, then read only the steps that failed:

```bash
gh run list --branch main --limit 5
```

```bash
gh run view <run-id> --log-failed
```

| Failed job | Is the live site affected? | Usual cause and fix |
|---|---|---|
| Ruby CI | No | Code style, a security check or a spec. If your change isn't to blame, a gem has a new release ([ADR-021](../adr/021-latest-versions-over-pinning.md)). Run `bundle update`, then `bundle exec rspec`, to see it on your machine |
| Secret scan (gitleaks) | No | A key or password was committed. Treat it as stolen: [replace it](production-settings.md#change-a-secret) and [cancel the old one](production-settings.md#5-cancel-the-old-key) first, then remove it from the code. Removing it from the code doesn't remove it from Git history |
| Terraform Check | No | Often only formatting. Run `terraform fmt -recursive terraform` |
| Build and Push Container Image | No | Often a serious security hole found in a package that already has a fix. Rebuild once the package or base image is updated |
| Terraform Apply | **Possibly** | Read the error. Some changes may already be live. After fixing a cause outside the code, such as a missing secret, re-run the failed job |
| Terraform Apply, with "cannot destroy service without setting deletion_protection" | No, there is no live site yet | The very first deploy failed part-way. [Repair the first deploy](#repair-a-failed-first-deploy) |
| Terraform Apply, with "Error acquiring the state lock" | No | An earlier deploy was cut off. Check that no deploy is running, then [release the lock](#release-a-stuck-lock) |
| Terraform Apply, at *Smoke test public hostname* | **Yes, the new version is live** | Open `/demo` and `/auth/login` on the live site. If either is broken, undo the deploy |

The last two jobs are skipped on purpose when only docs, workflows or lint settings have changed since the last successful push. After a failed push, the next one that passes also deploys what the failed one left behind.

### Repair a failed first deploy

If a new project's first deploy couldn't start the app, for example because a secret was empty, Terraform wants to replace the half-made service and isn't allowed to. Fix the cause, then tell Terraform to keep the service:

```bash
gcloud auth application-default login && cd terraform && terraform init && terraform untaint google_cloud_run_v2_service.app
```

Verify: re-run the failed job, and it passes.

### Release a stuck lock

Terraform locks its state file while it works. The error message shows the lock's ID:

```bash
gcloud auth application-default login && cd terraform && terraform init && terraform force-unlock <lock-id>
```

Verify: re-run the failed job, and it passes.

## Undo a deploy

1. **Check whether the change altered how data is saved.** If so, read the [rollback rule](breaking-data-change.md#rollback-rule) first: old code may not understand new data.
2. **Revert the bad commit on `main`:**

   ```bash
   git revert <bad-commit> && git push origin main
   ```

3. GitHub Actions rebuilds and deploys the earlier version.

Verify: the run is green, `/demo` opens, and you can sign in.

Reverting a commit doesn't undo a changed secret. [Do that separately](production-settings.md#undo-a-secret-change). Avoid changing the app by hand in the Cloud Run console: Terraform manages it, and the two can clash.
