# ADR 031: To-do Reminders in Google Calendar

## Status

Accepted

## Date

2026-12-25

## Context

An event can ask a parent to do something by a date. A reminder for it needs its own all-day Google Calendar entry, with an alert at 9pm the night before. That is a second calendar link on one event, and taking the reminder away means deleting from Google Calendar, which SchoolBell had never done.

## Decision

- An event saves the reminder's entry ID, date and text (`reminder_event_id`, `reminder_date`, `reminder_text`), apart from its own `cal_event_id`. Scans never write them.
- SchoolBell deletes only reminder entries. It finds one only by its saved ID or by a stamp with this event's fingerprint and `kind: "reminder"`. It never matches a reminder by name and date.
- The search for an event's own entry skips entries stamped with a different kind.
- While an event has a reminder, no button or clean-up may delete it, merge it away or convert it to a routine. The store checks this inside its transactions.
- A tick or skip is saved first, then the reminder is removed. If Google fails, the link is kept and the card offers Remove.
- A saved link is cleared only if the event is unchanged since just before Google was called.
- Editing and scanning never call Google. The card offers Update instead.

> **Amendment note (2026-12-28, ADR-034):** SchoolBell no longer deletes only reminder entries. Skip now removes an event's or routine's own entry too, after asking. The rules for reminders here still stand, except that the link of a skipped or ticked event is now cleared even if the event was edited while Google was answering. See ADR-034 (taking items out of Google Calendar).

## Rationale

- A wrongly deleted entry is the worst outcome, so matching is exact.
- Keeping the link until Google confirms means a failure can be tried again.
- Adding the reminder to the event's own entry was rejected, because Google keeps one set of alerts per entry and an item due before its event needs a different day.

## Consequences

- No saved data needs converting: the new fields, with `to_do_done_at` and `own_action`, are optional.
- No new Google permission is needed.
- Every new way of removing an event must check `FieldLookup.reminder?`.
- Google keeps alerts for each person, so the 9pm alert probably reaches only the parent who pressed the button.
- The automatic removal of old events takes no account of reminders. It runs 180 days after the event, long after the alert, and leaves the entry in the calendar.
