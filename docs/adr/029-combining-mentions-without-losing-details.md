# ADR 029: Combining Mentions Without Losing a Date, Time or Edit

## Status

Accepted

## Date

2026-12-24

## Context

The same event or routine is usually mentioned more than once: twice in one newsletter, again the next week, in a rescan, or on two cards that a parent merges. ADR-009 (duplicate detection) and ADR-010 (lossless duplicate handling) say that combining them loses nothing and keeps a parent's edits.

A review of the whole code found cases where that wasn't true. A rescan put back details a parent had corrected. An end date or time from one mention was joined to the start from another. An event that had been postponed was merged into its old date. A routine that moved to a new term still said it was in Google Calendar.

Options considered: stop merging automatically; save every mention and ask the parent each time; or set rules for which details may be combined.

## Decision

Keep merging automatically, with these rules wherever two mentions are combined:

1. **A parent's edits stay.** Changing a field by hand records its name in `edited_fields` on the event or routine. Later scans and merges leave that field alone and still update the others. Everything typed for a routine that a parent adds counts too. Clean up duplicates flags an event instead of merging it when the other one contradicts something a parent typed.
2. **A start and its end stay together.** An end date or time is only taken from a mention with the same start, or when one of the two gives no start time. A later newsletter can then change the last day of an event, but a mention of a single day doesn't shorten it.
3. **No time doesn't mean all day.** A mention without a time never makes a timed event last all day.
4. **No year groups means every child.** Naming one year later doesn't narrow it. A label such as "Years 3-6" counts as each of its years when items are compared, and is saved as written.
5. **An event that has moved is flagged, not merged**, however sure Gemini is. The same goes for other years in another place, for a second session at another time when one newsletter lists both or during a clean-up, and for news that an event is cancelled or postponed. When only Year 3's carnival is cancelled, the carnival for the other years stays a card of its own. An event for every child counts as other years here, because its place may have come from one year group's mention. The parent sees two cards. The second is marked "Possible duplicate" when the first was already saved, or when Clean up duplicates compares them. Without Gemini, a new date isn't noticed, so a moved event is a second card with no mark.
6. **A routine only explains a plain reminder, while it is running.** News about the routine, such as "Band Practice Cancelled", is kept even if Gemini calls it a repeat. Any other event that Gemini is sure repeats the routine is left out. When Gemini can't be asked, an event with its own time, place or due date, for years the routine doesn't cover, or an annual one, is kept too.
7. **A routine repeated in a later term takes the new dates.** If it was on the calendar, it goes back to To review, because Google still has the old ones. Dates that a parent typed stay until they have passed, because the newsletter may still name the term they corrected.
8. **The duplicate check stops 10 seconds before the scan's time runs out**, which leaves time to save.
9. **Similar isn't the same.** Two titles that each have a word the other lacks, such as boys' and girls' gala days, are only merged if Gemini is sure. The same goes for two events that one sentence names. A general mention that fits both, such as "Gala Day", joins only one of them. The other is marked "Possible duplicate" as in rule 5. A later clean-up leaves that pair to the parent if the places differ or the names are nearly, but not exactly, the same.
10. **Events are checked again just before they are saved**, because a scan, a calendar save or a clean-up can take many seconds.
    - Details for an event that has been merged in the meantime go to the event that was kept, and so does its calendar link.
    - An event or routine deleted while it was being added to Google Calendar comes back, so that the calendar entry isn't forgotten.
    - Clean up duplicates leaves events alone if they changed while it was comparing them, and says that some couldn't be checked.
11. **Older details don't replace newer ones.** Each detail of an event keeps the date of the newsletter it came from, in `detail_dates`, and a routine's days keep theirs in `issued_on`. Scanning an older newsletter afterwards still fills in blanks, but doesn't undo a later correction.
12. **A merged event doesn't undo the parent's choice.** Where the two events differed, the kept event's detail stays, and its name is saved in `overruled` on the merged event. A repeat of the merged event may add or correct the other details. After Clean up duplicates, where nobody chose, that is all of them.
13. **An unsure detail still needs a look.** An event that takes a detail from a mention Gemini wasn't sure about is marked "Double-check", until a sure mention repeats that detail or the event is added.
14. **Each group keeps its own days.** Library on Monday for Year 3 and on Tuesday for Year 4 are two routines.
    - A reminder for some of the years, on days already saved, doesn't drop the other days.
    - New days for the same years, or with no years named, still replace the old ones, unless the same newsletter lists other days for some of the years.

This record extends ADR-009 and ADR-010, which remain `Accepted`.

**Added 2026-12-25 (ADR-032, what to bring or wear):** rules 1, 11 and 12 also cover `prep_notes`. A later newsletter's note replaces an earlier one, even when both are true.

## Rationale

- A wrong merge can't be undone in the app. A leftover duplicate can be merged in two clicks.
- `edited_fields` names only what the parent changed, so the newsletter can still correct everything else.
- Without automatic merging, every weekly reminder would be a new card again.

## Consequences

- Parents see a few more "Possible duplicate" badges, mostly for postponed events.
- Rule 9 works within one newsletter or one clean-up. If "Gala Day" is already saved, one issue names the boys' event and a later issue the girls', both can still join it, and only the last place is shown. Preventing that means saving the names that joined an event.
- `edited_fields`, `detail_dates`, `overruled` and a routine's `issued_on` are new, optional fields, so no migration is needed. A repeat of an event merged before `overruled` existed only fills in blanks. Edits made before this change weren't recorded, so a later scan can still replace them.
- A newsletter that prints neither a date nor a term and week can't be put in order. The latest scan wins, as before.
- A heading with only a term and week counts as that week's Monday. A newsletter dated later in the same week wins over it, even if it came out first.
- Gemini is also told when saved events start, so that it can tell two sessions apart.
- Reverting the code is safe. The older version ignores these fields, and the details lose their protection until it returns.
