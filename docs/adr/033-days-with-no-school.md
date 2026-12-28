# ADR 033: Days with No School

## Status

Accepted

## Date

2026-12-27

## Context

Routine reminders kept going off in the school holidays and on public holidays and pupil-free days. Pupil-free days also looked like any other event, so parents found out late that they needed care for the day.

A wrong day off silences a real reminder and nobody notices, so a guess must never count. Google Calendar is shared, and scanning and editing never call Google (ADR-031, to-do reminders in Google Calendar).

Options considered: stop the reminders automatically after each scan; split a routine into one entry per term; or keep one repeating entry with skipped dates that a parent sends.

## Decision

1. **`NoSchool` is the one rule for days off.** It uses the term table, a built-in list of NSW public holidays, dates typed in Settings, and events that a parent has ticked or added to the calendar. A title such as "Pupil Free Day" only suggests the tick.
2. **A routine sends its days off as skipped dates** (`EXDATE`) on its one repeating entry. It skips a day only when every child it is for has the day off, unless the parent ticked "Also on days with no school".
3. **Each routine keeps a copy of what Google was given** (`calendar_copy`). A routine is out of date when that copy differs from what would be sent now.
4. **Nothing changes in Google by itself.** A prompt gives the number of routines out of date, and one page lists what will change in each. Update all presses each routine's own button, one at a time. A row that changed after the page was opened is shown again, not sent.
5. **A parent can add a reminder to arrange care**, a short evening entry two weeks before the day off. It is stamped `kind: "care_reminder"`, and saved on the family document because a public holiday has no event.
6. **SchoolBell now deletes two kinds of entry:** to-do reminders (ADR-031) and care reminders. Both are found only by saved ID or by their own stamp, and a link is cleared only once Google confirms and only if it is unchanged.

> **Amendment note (2026-12-28, ADR-034):** Decision 6's two kinds are no longer the only ones. Skip now removes an event's or routine's own entry too, after asking. See ADR-034 (taking items out of Google Calendar).

## Rationale

- One entry per routine keeps its colour, notes and hand-made changes. Entries for each term would lose them.
- The copy shows a missed or failed update without asking Google, and after a reload.
- Listing the changes first lets a parent catch a wrong day off before it silences anything.

## Consequences

- All new fields are optional, so no migration is needed. Routines already in the calendar are listed once, if they have days to skip.
- **Google limits the repeat list to about 4,096 characters**, which it doesn't document. SchoolBell sends up to 244 dates, nearest first, and asks for another update when the rest are within 12 months.
- Tests against Google Calendar on 2026-12-27 found that new skipped dates keep days changed by hand, but a new time resets them.
- Reminders keep going off until somebody presses Update.
- The public holiday list needs a check every January, with the term dates. Dates after 2027 are calculated.
- Google keeps alerts for each person, so a care reminder probably alerts only the parent who added it.
- A care reminder keeps the reason and names it was added with. One whose day has passed stays in the calendar.
