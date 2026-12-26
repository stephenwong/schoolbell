# Runbook: Changing what the AI reads from newsletters

Use this guide to change the instructions given to the AI model, collect a new piece of information, or adjust how duplicates are found.

## How a scan works

| Step | What happens | Where |
|---|---|---|
| 1. Fetch | Downloads the page, from an allowed host only | `lib/ingestion/url_fetcher.rb` |
| 2. Clean the page | Keeps the readable text and up to 6 images: no icons or banners, and flyers before photos | `lib/ingestion/html_extractor.rb`, `image_picker.rb` |
| 3. Ask the model | Sends the text, images, instructions, today's date, the newsletter's own date and the answer format | `lib/extraction/open_router_client.rb`, `prompt.rb`, `schema.rb` |
| 4. Clean the answer | Treats it as untrusted: removes HTML, checks dates, shortens text, marks unsure items "Double-check" | `lib/extraction/sanitizer/` |
| 5. Find duplicates | Compares with saved events; merges, flags or drops each one | `lib/dedup/duplicate_matcher.rb` |
| 6. Save | Writes to Firestore, keeping details people have already confirmed | `lib/store/notice_store.rb`, `notice/` |

`lib/ingestion/pipeline.rb` runs steps 2 to 6. A scan has 50 seconds in total and normally uses two AI calls: one for step 3 and one for step 5. Both stop waiting 10 seconds before the end, to leave time to save.

## Before you start

- **Write an ADR** if you change the model, the answer format or how duplicates are decided. [AGENTS.md](../../AGENTS.md) lists what needs one.
- **Never skip step 4.** A newsletter can contain text that tries to trick the AI.
- **Never change what goes into an event's fingerprint** (`lib/dedup/deduper.rb`). It is the event's ID, so every saved event would be added again. See [Breaking data changes](breaking-data-change.md).

## Change the instructions

Edit `lib/extraction/prompt.rb`. Change one thing at a time, then [run the model tests](compare-models.md) and [try it on a real newsletter](#try-it-on-a-real-newsletter). The specs use made-up answers, so **they can't tell you whether a prompt works better**.

## Add a new field

A field passes through every file below. **Nothing warns you if you miss one: the value just disappears.** Of the existing specs, only `spec/extraction/schema_spec.rb` fails when you add a field.

**What to bring or wear** is two fields, `prep_notes` (stated) and `prep_idea` (the model's guess), kept apart on purpose ([ADR-032](../adr/032-what-to-bring-or-wear.md)).

Work down the table, writing a failing spec for each row first. `location` is a good field to copy, because it goes through every step.

| # | File | Change | If you miss it |
|---|---|---|---|
| 1 | `lib/extraction/schema.rb` | Add it to `EVENT_PROPERTIES` | The model never returns it |
| 2 | `lib/extraction/prompt.rb` | Mention it | The model has to guess what you want |
| 3 | `lib/extraction/sanitizer/items.rb` | Clean it and limit its length in `build_sanitized_event` | Removed from the answer |
| 4 | `lib/store/notice_store.rb` | Add it to `MUTABLE_NOTICE_FIELDS` if people can edit it, or `UPSERTABLE_NOTICE_FIELDS` if not | Never saved |
| 5 | `lib/store/notice/normalizer.rb` | Return it from `normalize` | Saved, but never read back |
| 6 | `lib/store/notice/merge_policy.rb` **and** `lib/store/notice/detail_dates.rb` | Add it to `ENRICHABLE_FIELDS` and `FIELDS` | Lost when a later newsletter leaves it out, or when two events are merged. Without `FIELDS`, an older newsletter can undo a correction |
| 7 | `lib/dedup/duplicate_matcher/consolidation.rb` | Add it to `EVENT_DETAILS` | Lost if only the second mention in a newsletter has it |
| 8 | `views/_notice_card.erb` | Show it | Not visible |
| 9 | `lib/view_helpers/card_search_text.rb` | Add it to `event` | Search can't find it |
| 10 | `views/_notice_edit_drawer.erb` **and** `lib/routes/route_params.rb` | Add the form box, and read it in `sanitize_notice_params` | Can't be edited. Always change both: reading a field that the form doesn't have **wipes the saved value** |
| 11 | `views/_notice_card.erb`, `views/_notice_card_skipped.erb`, `public/js/merge-dialog.js` **and** `lib/routes/admin_events/merge_handlers.rb` | Add it to the merge dialog, copying how `location` is done | People can't choose which value to keep when they merge two cards |
| 12 | `lib/calendar/event_builder.rb` | Add it to the description | Missing from Google Calendar |
| 13 | `lib/routes/demo/sample_data.rb`, `data/sample_extracted.json` **and** `lib/routes/demo/page_state.rb` | Add it to the demo and to `CARRIED_FIELDS` | Missing from the demo. Without `CARRIED_FIELDS`, it disappears from a demo card when a visitor presses a button |

Skip rows 8 to 13 if you don't want the field in that place. Weekly routines have their own version of most of these: `ROUTINE_PROPERTIES`, `sanitize_routine`, `lib/store/routine_store.rb` with `lib/store/routine_store/merge_policy.rb` (what a rescan may change), `views/_routine_card.erb` and `lib/calendar/routine_builder.rb`.

Events saved before the change won't have the field, so the page must cope with it being empty. Press **Rescan** on a newsletter to fill it in. If you rename or remove a field instead, follow [Breaking data changes](breaking-data-change.md).

## Change how duplicates are found

Each new event goes through these checks, stopping at the first match:

1. Exactly the same title, date, time, place and years.
2. The same title, ignoring small words, accents and punctuation, on the same date. The titles of events that a parent merged away count too.
3. Nearly the same title, or the same quote, on the same date. A quote that names both events doesn't count.
4. The scoring model compares the rest with events from around the same dates, and with routines running on that date. If that fails, simpler title matching is used and `decisions_fallback` is logged.

The limits for step 4 are in `lib/dedup/dedup_policy.rb`. Each is a score from 0 to 1:

| Setting | Now | Effect |
|---|---|---|
| `AUTO_MERGE_THRESHOLD` | 0.75 | At or above: merged automatically, unless that would lose a date, a session or another year group's room, or the news is that the event is cancelled or postponed |
| `POSSIBLE_DUP_THRESHOLD` | 0.45 | At or above: shown as a "Possible duplicate" |
| `DROP_RELEVANCE_THRESHOLD` | 0.35 | Below: dropped, and logged as `ingestion_item_dropped` |
| `REVIEW_RELEVANCE_THRESHOLD` | 0.70 | Below: marked "Double-check" |

**Prefer a duplicate to a wrong merge.** People can merge two cards in the app, but they can't split one. That is why a postponed event is shown as a "Possible duplicate" of the old one, however sure the model is.

**Never drop news about a routine.** An event that the model takes for a weekly routine is left out, and nobody can bring it back. "Band Practice Cancelled" is kept even if the model calls it a repeat, because of the words listed in `lib/dedup/duplicate_matcher/routine_overlap.rb`.

A label such as "Years 3-6" or "Stage 2" counts as each of its years when events are compared or filtered (`YearGroups.years_in`). The label itself is saved as it was written.

## Try it on a real newsletter

1. Follow [Running SchoolBell on your own machine](run-locally.md), steps 1 to 3.
2. Scan a newsletter and note what's wrong or missing.
3. Make your change and restart the app.
4. Press **Rescan** on the same newsletter and compare. Rescan always asks the model again; pasting the same link may reuse the saved answer. Details already saved can stay as they were, so for a clean comparison restart the emulator and scan again.
5. Repeat with two or three newsletters from different schools or terms.

Never commit a real newsletter. Test files must be made up, or have every name, address and link replaced.

## Before you merge

- `bundle exec rspec`, `bundle exec rubocop` and `bundle exec brakeman --force --no-pager` all pass.
- You have tried it on real newsletters.
- The ADR is written, if one is needed, and `README.md` and `AGENTS.md` still match what the app does.
- If a page changed, you have followed [Testing the UI](ui-testing.md#every-time-you-change-the-ui).

After it goes live, scan one newsletter and check the [logs](production-problems.md#read-the-logs) for `newsletter_ingest_failed`, `decisions_fallback` and `ingestion_item_dropped`.
