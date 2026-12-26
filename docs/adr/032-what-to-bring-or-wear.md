# ADR 032: What to bring or wear, and AI suggestions kept apart

## Status

Accepted

## Date

2026-12-25

## Context

Parents find out too late that an event needs a costume or towels. Newsletters rarely say what to bring, and the events that need it most often say nothing. The model that reads newsletters can suggest items, but a guess that looks like a school instruction is worse than no help.

Options considered: show only what the newsletter states; offer fixed lists by kind of event; ask a second AI call from a button; or have the one reading call return both the stated details and a suggestion.

## Decision

1. **Two answer fields come from the one reading call.** `prep_notes` is what the newsletter says to bring or wear. `prep_idea` is the model's own suggestion, only when nothing is stated.
2. **They are saved apart, and the suggestion is never copied into the notes.** Notes follow the same rules as the location (ADR-029, combining mentions): a later newsletter replaces an earlier one, and a parent's words beat both. A rescan only fills a blank suggestion.
3. **A suggestion always says "AI-generated, not from the newsletter"**, on the card, in the edit form and in the calendar. The note goes only when a parent rewrites the words.
4. **A suggestion reaches Google Calendar only after a parent taps "Use this"**, saved as `prep_idea_used`. Stated notes beat it even then.
5. `lib/prep_details.rb` owns which of the two is shown.

## Rationale

- One call costs no extra requests or waiting.
- A copied suggestion would count as a parent's own edit, so a later newsletter could never replace the guess.
- The calendar is shared, so nothing unseen should reach it.

## Consequences

- `prep_notes`, `prep_idea` and `prep_idea_used` are new, optional fields, so no migration is needed. Saved events get them after a rescan.
- When two notes are both true, only the latest is kept.
- A second, different note for one event in the same newsletter is dropped.
- The prompt and schema changed, so the reading test must be run in full, with two new held-back newsletters, before this goes live.
- On 2026-12-25 the six open newsletters, read three times each, gave no wrong dates, timeouts, missed events or unstated notes.
- The full test on 2026-12-26 read ten newsletters three times each. There were no wrong dates, timeouts or unstated notes, and 0.7 events missed on average, against 0.8 with the old prompt. The slowest read rose from 23.2 to 26.1 seconds, of the 30 allowed.
- A test with real newsletters can't see a guess added to a stated note, so someone has to read the notes before the model or prompt changes.
