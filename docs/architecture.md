# Architecture

What each part of SchoolBell does and where it lives. For the reasons behind it, see the [decision records](adr/README.md). For step-by-step guides, see the [runbooks](runbooks/README.md).

## How a newsletter becomes calendar events

1. **Fetch:** `Ingestion::UrlFetcher` downloads the page safely.
2. **Read:** `Ingestion::HtmlExtractor` pulls out the text, the heading and any flyer images.
3. **Extract:** `Extraction::OpenRouterClient` asks an AI model for events and weekly routines.
4. **Clean:** `Extraction::Sanitizer` treats the answer as untrusted and checks every field.
5. **Compare:** `Dedup::DuplicateMatcher` merges, flags or drops anything already saved.
6. **Save:** `Store::FirestoreRepo` writes to Firestore.
7. **Approve:** a parent approves an item, and `Calendar::SyncService` adds it to Google Calendar.

Steps 1 to 6 share one 50-second limit (`Ingestion::Deadline`), below the 60-second Firebase Hosting timeout.

## Start-up: `app.rb` and `lib/container.rb`

- **`app.rb`** sets up the middleware and sends each request to its handler. Bootsnap is loaded first, and its cache is built into the image.
- **`Container`** requires only light files at boot and builds each dependency on first use, through `LazyDeps`. `DEP_KEYS` lists them all.

## Pages: `lib/routes/` and `views/`

- **`admin_week_handlers.rb`** runs This week. Mark done and Undo post to the event's own addresses, which send the parent back here. `admin_week/care_handlers.rb` adds and removes the reminders to arrange care.
- **`admin_events_handlers.rb`** runs Events, with six tabs: Upcoming, To-do, To review, Added, Skipped and Past. Merging is in `admin_events/merge_handlers.rb`, ticking and reminders in `admin_events/reminder_handlers.rb`, skipping the selected events, with Undo, in `admin_events/bulk_handlers.rb`, and turning an event into a routine in `admin_events/convert_handlers.rb`.
- **`admin_routines_handlers.rb`** runs Routines, grouped by school term. `admin_routines/out_of_date_handlers.rb` runs the page that updates the ones out of date in Google Calendar.
- **`admin_newsletters_handlers.rb`** runs Newsletters, including Rescan.
- **`admin_settings_handlers.rb`** runs Settings. `admin_settings/no_school_handlers.rb` checks the typed days with no school.
- **`demo_handlers.rb`** runs the public demo. Its made-up records come from `demo/sample_data.rb` and `data/sample_extracted.json`. Nothing is saved: each card carries what the visitor has done to it, and `demo/page_state.rb` reads that back. Its This week always starts on `DEMO_TODAY`, and a tick there is only an ID in the address.
- **`auth_handlers.rb`** runs Google sign-in. Its `first_page` opens This week for a person who has finished Getting started, and Events before that or if the settings can't be read.
- **Shared modules:**
  - `RouteParams` cleans submitted forms. `RoutineForm` checks the routine form, and fills a routine's missing dates from the term in its label. A start date that a parent types also sets which week a fortnightly routine is on, but a filled-in one never does.
  - `RouteResponses` renders cards and errors.
  - `RequestRecords` reads family settings and newsletters once per request, and builds the rule for days with no school.
  - `CalendarPrompts` counts the routines that are out of date in Google Calendar, for the prompt and the mark on a card. It also works out the week question on a fortnightly routine's card.
  - `CalendarSyncAction` saves the result of a calendar sync.
  - `CalendarRemoval` takes an event, a routine or a to-do reminder out of Google Calendar, for Skip, Remove from Calendar, Mark done and Remove reminder.
  - `GuideResponses` runs the Getting started card. A failure while refreshing the card is logged, and never hides a save that worked.

Some behaviour is easy to miss:

- **Hidden words:** `HiddenWords` decides what the family's words take off a page. Nothing is deleted, and scans and Clean up duplicates still see every item. A page that lists or counts events or routines must go through `visible_notices` or `visible_routines` (or `split_by_words`) in `RequestRecords`.
- **Year filter:** pages show the children's year groups by default, and `?all=1` shows every year. The saved children decide this, not the browser.
- **Links between pages:** a newsletter lists its events, and each event links back to its newsletters. These links carry the tab, plus `&all=1` for other years. The page then scrolls to the card and highlights it.
- **Newsletter labels:** an issue is named by its printed heading, then its saved title, then its ID.
- **"Found" counts** include only items whose main source is that newsletter.
- **Shared views:** Events and Routines use the same toolbar (`_list_toolbar.erb`) and card parts (`_card_*.erb`). Real and demo newsletters share `_newsletters_page.erb`.
- **This week and the full cards:** each row is a short summary that opens the full card on Events or Routines. If a tick is saved but its calendar reminder can't be removed, the parent goes to that event's card, which offers Remove reminder.
- **Print and Copy as text** use the same words, made by `WeekHandout`. `_week_handout.erb` replaces the whole page on paper. Items still to review, or removed from Google Calendar, are left out and counted at the end.
- **Days with no school:** only a parent's tick or adding the event makes it count. Routines in the calendar change only when a parent presses Update, so the prompt says how many are out of date (ADR-033, days with no school). Adding, editing, skipping or bringing back such an event refreshes the prompt, for one event or several. Other changes show on the next page load.
- **Skip takes the item out of Google Calendar** (ADR-034, taking items out of Google Calendar). It asks first if the item has its own entry there, and any reminder goes too. The Events bar also asks when there is only a reminder. The skip is saved before Google is called. If Google fails, the skipped card offers Remove from Calendar. The entry goes only if the request says that the parent was asked, so an old page can't remove one by surprise.
- **Convert to routine** joins a routine that is already saved, and keeps that routine's own days and dates. If those leave out the event's day, it refuses and saves nothing.
- **Dates the app fills in** on a routine aren't treated as a parent's own, so a later newsletter can still change them.
- **Both parents in Settings:** each save sends what the page showed, and `SettingsStore` applies the changes to the list inside its transaction. Two saves at the same moment are both kept.
- **Scanning banner:** a form shows it by carrying `data-busy-scan`.
- **While something is saving,** `hx-disabled-elt` holds back that card's other buttons and the ones that change the whole list. Otherwise a second press could finish first and leave the page showing the wrong state.
- **Bulk actions:** the bar (`_select_bar.erb`) adds events one at a time through each card's own address, because each needs its own Google call. Skip works in two steps, for events to review and added ones that haven't passed:
  - **One request skips them all,** and never calls Google. It names the events that the question said would be removed from Google Calendar. `removing` has all of them, and `removing_entries` those that had an entry, not just a reminder. An event with an entry or a reminder that the question didn't count is left alone. But if it was counted for its entry, a reminder added since goes too.
  - **The page then removes them one at a time,** with the button on each skipped card. If the run stops early, the rest are already skipped, and their cards still have the button.
  - **At most 25 at a time** can be in Google Calendar, the same limit as Add. An event with only a reminder counts.
- **Undo after a bulk skip** covers only the events that request changed and that had nothing in Google Calendar. The others have Undo on their own cards. It sends the time of the skip, so an event changed since then is left alone, even if the other parent skipped it again.
- **Skip remaining** covers only events to review, and still keeps those with a reminder. It never removes an entry, so it says how many of the events it skipped are still in Google Calendar.

## Display helpers: `lib/view_helpers/`

Presenters hold the logic and the helper modules pass calls to them. `CardSearchText` builds the text that search looks through.

## Browser code: `public/js/` and `public/css/`

- **`search.js`** owns the search box, matching, highlights and the `?q=` and `?tab=` address.
- **`filters.js`** owns tabs, year filtering, sorting, past dates and week dividers for Events.
- **`routines.js`** does the same for Routines, using the `filters.js` functions. It also keeps the evening reminder's time and its "No evening reminder" box in step on the routine form. After a week button on a card is pressed, it moves the focus to the new date.
- **`bulk-select.js`** owns ticking events, the week and year shortcuts, and which ticked events the bar's Add and Skip buttons change. It also writes the one question that Skip asks, and sends the events it counted. The shortcuts tick only events to review, and pass over events marked "Double-check" or "Possible duplicate".
- **`one-at-a-time.js`** presses the button on each chosen card in turn, with progress and a Stop button. The list is locked until it ends. A card that fails keeps its reason and the rest carry on, but a problem that would stop them all, such as an expired sign-in or a lost connection, ends the run.
- **`bulk-add.js`** uses it to add the ticked events, **`bulk-remove.js`** to take the events that the bar has just skipped out of Google Calendar, and **`update-all.js`** to update the routines that are out of date.
- **`merge-dialog.js`** owns comparing and merging the ticked events.
- **`week.js`** runs the Print and Copy as text buttons on This week. If the browser won't copy, it shows the text selected.
- **`busy-forms.js`** shows progress on slow forms.
- **`own-changes.js`** tells the server which fields a parent changed, or which events the page shows. An old page then can't undo what the other parent has saved since. It also asks before a button throws away changes that haven't been saved, or takes an item out of Google Calendar. A button asks the second question by carrying `data-remove-question`, and the request says so only after a yes.
- **`app.js`** connects clicks and HTMX events to the others, so it loads last.
- **Stylesheets** each cover one part of the page. Sizes come from `base.css`, and the order in `layout.erb` matters.

## Ingestion: `lib/ingestion/`

- **`pipeline.rb`** runs steps 1 to 6 and records failures.
  - `pipeline/rescan_identity.rb` decides which newsletter a rescan updates (ADR-023, rescan identity, and ADR-026, reused links).
  - `pipeline/scan_lock.rb` lets one scan of a page finish before the next one starts in the same copy of the app. Two copies on Cloud Run can still scan it at once.
  - `pipeline/failure_marking.rb` records a newsletter that couldn't be read or saved.
  - `pipeline/sibling_reconciliation.rb` tidies up duplicate copies of the same issue after a rescan.
- **`url_fetcher.rb`** accepts pages up to 5 MiB and same-site JPEG, PNG and WebP images up to 2 MiB. Its rules are in [AGENTS.md](../AGENTS.md#security-invariants-never-weaken). `url_fetcher/charset.rb` turns a page into UTF-8, using the character set that its byte-order mark, header or `<meta>` tag names. `AddressEscaping` fixes spaces and accents in addresses, for redirects and images alike.
- **`html_extractor.rb`** cleans the page and hashes its text. `CandidateImageExtractor` lists up to 20 images, and `ImagePicker` downloads them and sends at most six: no icons or banners, and flyers before photos. `HeadingDateParser` reads the printed date (ADR-016, newsletter heading identity).
- **`quota_breaker.rb`** limits AI calls per day, counted in the family's timezone. If it can't count, it blocks the call.

## AI extraction: `lib/extraction/`

- **`open_router_client.rb`** sends the text and images to a model through OpenRouter, and gets JSON back in the shape set by `Schema`. It tries once more if a host fails quickly. `prompt.rb` holds the instructions.
- **`sanitizer.rb`** and its folder strip HTML and unknown links, check dates, limit lengths and mark low-confidence items for review.
- **`open_router_decisions_client.rb`** asks a scoring model whether two items are the same.
- **`open_router_transport.rb`** sends the requests for both, and refuses hosts that train on them (ADR-030, AI models through OpenRouter).

## Testing AI models: `evals/`

`evals/run.rb` scores a model against newsletters whose right answers are known. It is only run by hand, never in CI, and isn't part of the live app. It uses the app's own page reader, clients, sanitizer and duplicate matcher, but not its database. [Comparing AI models](runbooks/compare-models.md) explains how to use it.

## Duplicates: `lib/dedup/`

- **`deduper.rb`** makes the fingerprint that is each item's ID.
- **`duplicate_matcher.rb`** compares newly scanned items with saved ones. In its folder, `consolidation.rb` first joins repeats within one newsletter, `different_events.rb` decides when two events that look alike must stay apart, `routine_overlap.rb` tells a reminder of a routine from news about it, and `routine_mentions.rb` keeps each group's own days when routines share a name.
- **`notice_deduplicator.rb`** runs **Clean up duplicates** over events already saved.
- **`dedup_policy.rb`** holds the limits both of them use.
- **`decision_enricher.rb`** applies extra details from the Decisions API, such as the event category.

Both use plain Ruby rules when the Decisions API is unavailable or time is short.

## Google Calendar: `lib/calendar/`

- **`sync_service.rb`** adds or updates an item without creating a second copy. It looks for an existing calendar event first (ADR-020, adopt before insert). It also removes an entry by its saved ID, and only when a parent skips the item or presses Remove from Calendar (ADR-034).
- **`event_builder.rb`** and **`routine_builder.rb`** build what is sent. Routines become repeating events, weekly, fortnightly or monthly, that skip days with no school. Each has an alert at its own time, and one the evening before (7:30pm unless a parent changes it or turns it off).
- **`reminder_builder.rb`** and **`sync_service/reminders.rb`** handle the reminder for a to-do. With `care_reminder_builder.rb` they also handle the one to arrange care. Both are deleted only by saved ID or by their own stamp (ADR-031, to-do reminders, and ADR-033).
- **`calendar_client.rb`** is a small hand-written REST client (ADR-022, REST clients over Google SDKs).

## Storage: `lib/store/`

`FirestoreRepo` is the only way in. It passes calls to one store per collection:

| Store | Collection | Removed after |
|---|---|---|
| `NoticeStore` | `notices` | 180 days, and at least 30 from saving |
| `RoutineStore` | `routines` | 180 days after the end date. Kept if on the calendar with no end date |
| `NewsletterStore` | `newsletters` | 365 days after it was last saved |
| `SettingsStore` | `settings` | Kept |
| `UsageCounterStore` | `usage_counters` | 90 days |
| `RateLimitStore` | `rate_limits` | Up to 7 days |
| `SessionRevocationStore` | `session_revocations` | 7 days |

- **Collection names** start with `FIRESTORE_PREFIX`. The automatic removal rules are in `terraform/firestore.tf`.
- **`firestore_rest_client.rb`** is a hand-written REST client. Its folder holds queries, document references, sending requests and value conversion. Transactions that clash are retried with a random delay.
- **Saving an item again** keeps its title, dates, status and calendar link, and adds new year groups and details. The rules are in `notice/merge_policy.rb`, `notice/normalizer.rb` and `routine_store/merge_policy.rb`.
  - **A parent's edits always stay.** The changed fields are listed in `edited_fields` (`edited_fields.rb`).
  - **A later newsletter's details stay** when an older one is scanned afterwards. `detail_dates` holds the date each detail came from (`notice/detail_dates.rb`), and `issued_on` the date a routine's days came from.
  - **An end date or time** only comes from a mention with the same start, or when one of the two gives no start time. A later newsletter can change an event's last day. A mention without a time never makes a timed event all day.
  - **A repeat of a merged-away event** can't undo the details that were chosen in the merge (`notice/overruled_details.rb`).
  - **No year groups means every child**, so naming one year later doesn't narrow it.
  - **A routine repeated in a later term** moves to the new dates. If it is on the calendar, it goes back to To review, because Google still has the old dates.
- **Items on the calendar** are never merged away or deleted automatically.
- **A skipped item that is brought back** goes to To review, even if it is still on the calendar, because its entry may have been deleted there. `calendar_links.rb` holds this rule, and clears the link once an entry is removed.
- **An event with a reminder** can't be deleted, merged away or made a routine.
- **To-dos:** scans never write the tick or the reminder link (`notice_store/to_do_ops.rb`).
- **What to bring:** a scan only fills a blank AI suggestion, and "Use this" is saved by `notice_store/prep_ops.rb`.
- **Newsletter sources:** each item keeps up to 20 newsletter IDs, main one first (`NewsletterProvenance`). `NewsletterReassignment` moves items from one newsletter to another.

## Security: `lib/security/` and `lib/auth/`

The rules are in [AGENTS.md](../AGENTS.md#security-invariants-never-weaken). `RequestGuard` checks each request, `RateLimiter` limits and bans, `StaticAssets` lists the files that may be served, and `TokenCompare` compares secrets safely. `lib/auth/` handles Google sign-in and encrypted tokens.

## Shared modules: `lib/*.rb`

- **`ItemCounts`:** year filtering, past dates, and tab and newsletter counts.
- **`PrepDetails`:** whether an event shows stated notes on what to bring or wear, or an AI suggestion, and what the calendar gets (ADR-032, what to bring or wear).
- **`ToDos`:** which events are to-dos, when they are due or overdue, and which reminder button a card offers.
- **`WeekPlan`:** what falls on each of the next seven days for the family: events, routines and due dates, overdue to-dos, and Coming up in a quiet week. This week and its demo both use it.
- **`WeekHandout`:** what may leave This week, on paper or as copied text.
- **`TermCalendar`:** NSW Eastern term dates for 2025 to 2030, and week labels. `TermCalendar::SchoolDays` says which days are school days and when children go back. It doesn't know about public holidays or pupil-free days inside a term, which `NoSchool` adds. `TermCalendar::Labels` reads the terms a label names, such as "Terms 2 and 3" or "Semester 2", and its weeks, such as "Weeks 5 to 10".
- **`RoutineDays`:** the one rule for the days a routine falls on: every week, every second week, or one weekday of the month. `RoutineWords` puts that into words.
  - **Fortnights** count every 14 days, straight through the holidays. `fortnight_from` holds the Monday of one week that the routine is on.
  - **A routine that isn't settled** has no dates, so no page can send it to Google Calendar. That is a fortnightly one whose week nobody has said, or a monthly one without its week or with two weekdays. The card asks, and `FortnightChoice` works out the two dates to offer.
  - **Newsletters never set or change the pattern.** Only a parent does.
- **`NoSchool`:** the one rule for days with no school, from the term table, `PublicHolidays`, the dates typed in Settings and ticked events. `NoSchool::RoutineSkips` lists the days one routine skips.
- **`CalendarCopy`:** whether Google Calendar still has what a routine says now, and what an update would change.
- **`DaysOff`:** the days off that This week shows, and their reminders to arrange care.
- **`YearGroups`:** the list of year groups, and matching children to items.
- **`GettingStarted`:** which step the guide is on.
- **`HiddenWords`:** matching the hidden and keep words, and tidying them for saving.
- **`FieldLookup`:** reads a field whether its key is a string or a symbol.
- **`TextScrub`** and **`ValidationConstants`:** text cleaning and shared limits.
- **`RestHttpSession`:** reused HTTP connections for the REST clients and sign-in. Only safe requests are retried.

## Infrastructure: `terraform/` and `.github/workflows/`

- **Terraform** owns every Google Cloud resource. Non-secret production settings are in `terraform/prod.tfvars`. See the [Terraform guide](../terraform/README.md).
- **GitHub Actions** runs the tests, including the Firestore client against an emulator. On `main` it then publishes the image and applies Terraform, unless only docs, workflows or lint settings have changed since the last successful push. Each build fetches the latest gems and system packages, so no Docker layers are kept (ADR-021, latest versions over pinning).
- **Trust between them** is split so that each job has only the access it needs (ADR-019, least-privilege deploys).
