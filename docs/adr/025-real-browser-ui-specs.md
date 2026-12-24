# ADR 025: Real-Browser UI Specs with Capybara and Cuprite

## Status

Accepted

## Date

2026-12-23

## Context

UI changes kept shipping with mistakes because nothing in the quality gate opened a browser. Specs checked CSS and JS only as text. In a throwaway copy, a syntax error in `public/js/app.js`, hidden card buttons, and filter tabs that did nothing each left the whole suite green.

A trial browser run also found live bugs: the Actions menu opened off-screen on phones, date tiles clipped `WEEKLY`, icons covered tile text, and three accessibility rules failed.

Options considered:

- **Capybara with Cuprite:** runs inside RSpec and drives Chrome directly, with no Node, Selenium or chromedriver.
- **Playwright:** the common choice for new projects, but its test runner needs a separate Node setup, and its Ruby driver needs the Playwright CLI from npm.
- **A UI framework rewrite:** would not make mistakes visible.

## Decision

1. **Browser specs use Capybara with Cuprite.** They live in `spec/browser/`, with the harness in `spec/support/browser.rb`, and run against the in-memory `FakeDepsHelper` app. They cover every main page at 375, 768 and 1206px, plus key interactions at phone width.
2. **They run in the normal `bundle exec rspec` gate,** so a failure blocks the deploy. Without Chrome they skip locally and fail in CI, so the gate cannot pass by silently skipping them.
3. **Accessibility is checked with `axe-core-api`,** at phone width only. The gem ships axe, so nothing is vendored.
4. **Screenshots are looked at, not compared.** `SCREENSHOTS=1` saves them for the agent and the user to review.
5. **All of this is test-only.** The gems, including Nokogiri (a native parser Capybara needs), stay in the `development, test` group, which the `Dockerfile` excludes.

## Rationale

- One suite and one language keep the browser specs next to the fakes and helpers they use.
- Blocking the deploy is the point: these mistakes already passed every other check.
- Automatic image comparison was rejected because fonts differ between WSL and CI, and every deliberate change would need new images.
- ADR-002 (no headless browser or native parser for newsletter ingestion) and ADR-004 (no Node build step) still hold, because neither the runtime image nor the way pages are built changes.

## Consequences

- The full suite takes about 22 seconds locally instead of about 8.
- Each development machine needs a one-off Chrome install (see `README.md`). CI uses the Chrome on the GitHub runner image.
- New UI behaviour gets a browser spec rather than a CSS or JS text check. The existing text checks stay for now.
- Clipped or overlapping content is detected automatically only on date and newsletter tiles. Screenshots are the guard for everything else, including inline styles the CSP blocks.
- Only Chrome is tested. Revisit Playwright if Safari's engine must be covered.
- Gems and Chrome float to the latest versions (ADR-021), so a new release, including new axe rules, can fail CI on an unrelated push.

> **Amended (2026-12-24):** CI now runs the browser specs in their own step, four
> files at a time, after a step with all the other specs. A failure in either
> still blocks the deploy, and the 95% coverage minimum is checked in the first
> step. This replaces the "about 22 seconds" above: with many more browser specs,
> the suite had grown to 3 minutes locally and 4 in CI. The old CSS and JS text
> checks are also no longer kept for good. Each one goes once a browser spec
> covers what it protected, and those checks have now been removed. The files are
> still read as text only for rules a browser cannot show: no script writes
> `innerHTML`, sizes come from the shared scale, and the banner link carries the
> image's current version.
