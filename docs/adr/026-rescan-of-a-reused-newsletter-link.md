# ADR 026: Rescan of a Reused Newsletter Link

## Status

Accepted

## Date

2026-12-23

## Context

ADR-023 (rescan document identity) saves a rescan over the newsletter that was clicked, even when the page text has changed. That is right when a school corrects an issue. It is wrong when a school reuses one link for every issue: rescanning last week's newsletter then fetches this week's page and saves it over last week's record. The older issue is lost, and its events are left pointing at a newsletter with a different heading.

Options considered: leave it as is; refuse the rescan with an error; always save changed text as a new newsletter (the behaviour ADR-023 replaced); or compare the printed dates first.

## Decision

Before a rescan saves anything, the pipeline compares the date printed in the page's heading with the one saved on the clicked newsletter (`lib/ingestion/pipeline/rescan_identity.rb`).

- **Same week, or no way to tell:** update the clicked newsletter, as in ADR-023.
- **Different week:** leave the clicked newsletter unchanged. Update the saved copy of that other issue if there is one with the same link and week. Otherwise save the page as a new newsletter.

When another issue was saved, the user is taken to it. The event `newsletter_rescan_different_issue` is logged. This record extends ADR-023, which remains `Accepted`.

## Rationale

- Only dates printed in headings are compared. The fallback date is just the day of the scan, so it says nothing about which issue the page is.
- A heading without a year is read against both the saved week and today. A rescan in a later year is therefore not mistaken for a new issue.
- Refusing the rescan would hide a new issue the family probably wants, and would need its own error page.

## Consequences

- An older issue survives a rescan of a reused link, and the new issue gets its own record.
- **Known limit, missing dates:** if either heading has no printed date, the rescan still follows ADR-023, so a reused link can overwrite the older issue. Headings with only a term and week count as having no date.
- **Known limit, corrected dates:** if a school corrects a printed date into a different week, the page looks like a new issue. A second newsletter is saved and may show "Nothing found", because the events stay with the first. Nothing is lost.
- If the new issue already has a saved copy and can't be read this time, that copy is left as it was. It is marked failed only if saving its items stops part-way.
- No stored fields or document IDs change, so no migration is needed, and reverting the code is safe.
- Issues already overwritten are not restored.
