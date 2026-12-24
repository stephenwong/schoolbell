# ADR 028: Yearless Dates from the Newsletter's Own Date

## Status

Accepted

## Date

2026-12-24

## Context

Newsletters rarely print a year beside a date. Until now the missing year came from the day of the scan. Gemini was given today's date, and the sanitizer then moved any earlier year up to the year in the newsletter's title, or to this year (ADR-010, lossless duplicate handling).

That is wrong whenever an issue is scanned later than it came out. A December newsletter scanned or rescanned in January had its events saved a year too late, next to the right ones. "Term 1" in a December newsletter became the term that had already finished.

Options considered: keep using the day of the scan; refuse old newsletters; trust whatever year Gemini gives; or read dates from when the newsletter came out.

## Decision

Dates without a year are read from when the newsletter came out. `TermCalendar.issue_date` works that out from the first of these that is available:

1. the date printed in the newsletter's heading,
2. the publication date Gemini found (ADR-014, newsletter publication date),
3. the term or year in the newsletter's title,
4. today.

- **A heading date up to a month after the scan** is this year's, because an issue can go online before the day it prints, or name a coming event in its heading. Until now it was read as last year's (ADR-016, newsletter heading issue identity).
- **A year in the title that hasn't started** is ignored. It names next year's intake, or is a postcode. A year printed with its term ("Term 1 2027") is the term's.
- **Gemini** is given the printed date as a `Newsletter date` line and told to use it for dates without a year.
- **The sanitizer** uses its year in the check for past years (ADR-010, decision 3).
- **A term named without a year** is the one under way, the one that ended up to four weeks earlier, or else the next one. "Term 1" in December therefore means next year, but "Term 3" in the holidays straight after it means this year.
- **A term in the title that is still to come** gives today's date, because the newsletter is already out. A routine's terms are still read in the year printed with it, so "All year" in "Term 1 2027" means 2027.
- **"Next term"** is the term after the one in the newsletter's title. If the title names no term, the dates are left blank and the routine is marked Double-check.
- **A date more than half a year before the newsletter** moves to next year when the weekday printed beside it only fits next year. "Monday 1 February" in a December newsletter is one. If Gemini gave an even earlier year, a weekday elsewhere in the sentence ("Monday morning, 1 February") moves it too, and it is marked Double-check.
- **An event that long ago with no weekday in its sentence**, such as "Back on 29 January" in a December newsletter, also moves to next year and is marked Double-check. It stays if the sentence doesn't print the date, prints the year, or the event is still under way. Routines stay as they are.

This record extends ADR-010 and ADR-014, which remain `Accepted`.

## Rationale

- The printed date doesn't change, so scanning an issue again gives the same events. The day of the scan does change.
- The heading is read by our own code, so the date can't be made up by the AI.
- Refusing old newsletters would stop a family catching up after the holidays.

## Consequences

- A newsletter can be scanned, retried or rescanned in a later year and keep its dates.
- **Known limit:** an issue with no date in its heading, none found by Gemini and no term or year in its title is still read from the day of the scan.
- **Known limit:** last year's issue is read as this year's when it is first scanned in the month before the date in its heading comes round again.
- **Known limit:** a look back at an event from early in the year, such as "Photos from 29 January", can move to next year too. The mark asks a parent to check.
- Events already saved in the wrong year are not moved. Skip or edit them, then press **Rescan** on the newsletter.
- No stored field changes, so no migration is needed.
