# ADR 034: Taking Items Out of Google Calendar

## Status

Accepted

## Date

2026-12-28

## Context

SchoolBell put events and routines into Google Calendar but couldn't take them out. Skip left the entry behind, and Delete was refused while an item was linked to one, so a parent had to delete it in Google Calendar. A routine nobody needed kept sending two alerts for each school day it covered.

ADR-031 (to-do reminders in Google Calendar) and ADR-033 (days with no school) let SchoolBell delete only its own reminders, because a wrongly deleted entry is the worst outcome. The calendar is shared, both parents use the app at once, and a page can stay open for days.

## Decision

1. **Skip removes the item's own entry,** for events and routines, with any to-do reminder. Past events follow the same rule on their own cards, and a routine's whole entry goes, past weeks included.
2. **It asks first.** On a card, the question names the item, and says that it goes for everyone who shares the calendar and that anything typed there by hand is lost. A card with only a reminder is skipped without a question.
3. **The server removes an entry only if the request says the parent was asked.** The page adds `remove_entry` only after a yes. Skip without it, on an item that is in the calendar, saves nothing and says why. Remove from Calendar without it does nothing, and asks the parent to refresh the page.
4. **The skip is saved before Google is called.** If Google fails, the item stays skipped and linked, and its card offers **Remove from Calendar** to try again. Items skipped before this change get the same button.
5. **The item is read again just before each removal,** which stops if the item is no longer skipped.
6. **An entry is found only by its saved ID.** One that has already gone counts as removed, but only if the calendar itself opens.
7. **The link is cleared only if the saved ID is the one just removed and the item isn't Added.** The time it was saved isn't compared, so an Undo during the removal doesn't leave a link to an entry that has gone. A reminder's link is also cleared without comparing the time once the to-do is closed. If it is open again by then, the link stays and the card says that the reminder was removed.
8. **Whatever brings a skipped item back gives To review** and never calls Google. This covers Undo, merging into a skipped event, and Convert to routine when it matches a skipped routine. Add to Calendar then updates the entry or makes a new one, or says that it was deleted.
9. **Nothing else deletes these entries.** A scan, an edit, a merge, a tick, a clean-up and Skip remaining never do. Skip remaining can skip an event that Undo or a merge put back in To review with its entry still there, so it says how many are still in Google Calendar.

The bar for several ticked events (Events only) follows the same rules, with these differences:

10. **Skip covers added events and those with a reminder too.** The bar used to keep events with a reminder, to avoid many Google calls in one request. Past events are still left out, and Skip remaining still keeps events with a reminder.
11. **It asks once, for all of them.** The question says how many will be removed from Google Calendar for everyone who shares it. An event with only a reminder counts, so the bar asks even when only those are ticked.
12. **It skips first, then removes.** One request skips every ticked event and never calls Google. The page then presses Remove from Calendar, or Remove reminder, on each card in turn. If the parent presses Stop or the Google sign-in has expired, the rest are already skipped, and their cards still have the button.
13. **The skip request names the events that the question counted.** It says which had an entry and which had only a reminder. The server leaves alone an event with an entry or a reminder that the question didn't count, such as an entry added since to an event that had only a reminder. It checks this inside the transaction that saves the skip. There is one exception: if the question counted an event for its entry, a reminder added since goes too, because Skip removes both.
14. **At most 25 of the events can be in Google Calendar,** the same limit as Add. With more ticked, Skip is switched off and the bar says why.
15. **The bar's Undo covers only events that had nothing to remove.** The others have Undo on their own cards.

`lib/routes/calendar_removal.rb` holds the removal steps for both kinds of item. `lib/routes/admin_events/bulk_handlers.rb` skips the ticked events, and `public/js/bulk-remove.js` runs the removals.

## Rationale

These options were rejected:

- **A separate Remove button that sends the item back to To review.** Skip already says that the family doesn't want the item.
- **Ending a routine today, to keep its past weeks.** The entry would still exist and need its own state.
- **No question, only an Undo.** Undo can't bring back what was typed into the entry by hand.
- **Undo adding a new entry, or going back to Added.** SchoolBell can't tell whether the entry still exists without calling Google. Added could be wrong with no warning, and the alerts would stop unnoticed. To review is always safe, and costs one more press.
- **Refusing the skip when Google fails.** Parents couldn't skip anything while Google can't be reached.
- **Keeping the entries of past events as a record.**
- **One action that removes every leftover entry.**
- **Skipping the ticked events one by one.** Those that a stopped run hadn't reached would still be to review or added.
- **No removing from the bar, or a separate button for it.** Skip means the same thing on the bar as on a card.
- **A bar for Routines, or a button in Settings that removes everything.**

## Consequences

- No new Google permission is needed, and no saved data needs converting.
- ADR-010 (duplicate handling) still holds: only skipped events that aren't in the calendar can be deleted from SchoolBell. Skip now takes them out of it.
- A routine with no end date never expires while it is in the calendar. Once its entry is removed, it expires after about 180 days.
- **Tested in Google Calendar on 2026-12-28,** in calendars made for the purpose:
  - Deleting a six-week routine removed every week, including one that had been renamed and moved.
  - Adding a deleted event or routine again gave one working entry with its pop-ups, not a copy. A routine worked a second time too.
- **Changes made by hand to single weeks can come back.** When a routine was removed and added again, the week renamed by hand and the week moved by hand came back as they had been changed. A week deleted by hand came back as normal.
- **Known limit: a routine split by hand is only half removed.** "This and following events" in Google Calendar makes a second entry for the later weeks. Skip removes the entry with the saved ID, so the later weeks stay, with their alerts, and SchoolBell doesn't say so. They have to be deleted in Google Calendar. The second entry keeps SchoolBell's stamp, so adding the routine again takes it over and gives one entry for every week.
- **Risk: an entry made by hand could be deleted.** SchoolBell can take over one with the same title, time and repeat pattern (ADR-020, calendar sync without duplicates), and can't tell it apart afterwards. This is rare, and the question is the safeguard.
- **Risk: a very small gap remains.** If the other parent brings an item back and adds it again between the last check and the removal, its entry goes but the item stays Added. The same can happen if they press Update Calendar at that moment.
- **Risk: a removed item can leave the page.** Hidden words never hide an item that is in the calendar. Once removed, a skipped one that matches leaves the Skipped tab on the next load, and its Undo goes with it.
- **Risk: Clear skipped deletes more.** It keeps events that are in the calendar, so it can now delete those that Skip has taken out.
