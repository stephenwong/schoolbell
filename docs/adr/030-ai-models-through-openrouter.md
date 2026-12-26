# ADR 030: AI Models Through OpenRouter, Chosen by Tests

## Status

Accepted

## Date

2026-12-24

## Context

The app called Google directly for both of its AI jobs: reading newsletters with `gemini-3.5-flash-lite` (ADR-002) and spotting duplicates with `gemini-decision-2` (ADR-009). Trying a model from another company meant writing a new client. There was also no way to tell whether another model was better, apart from reading its answers by eye.

Options considered:

- **Stay with Google** and only change between its models.
- **Call each company directly**, with a client and a key for each one.
- **Use a router**, which gives many companies' models behind one address and one key.

## Decision

1. **Both AI jobs go through OpenRouter.** Muse Ember 1.1 on high (`meta/muse-ember-1.1`) reads newsletters. `google/gemini-decision-2` still spots duplicates.
2. **Only hosts that don't train on the data are used.** Every request sends `data_collection: "deny"`. Hosts may still keep some text for abuse checks, which is accepted because the newsletters are public.
3. **A model must pass the tests in `evals/` before it goes live.** It finishes in time, gets no dates wrong and misses no more than the live model. That includes newsletters held back from tuning. The tests cost money, so they only run by hand.
4. **Settings have neutral names:** `EXTRACTION_MODEL`, `DECISION_MODEL`, `MAX_DAILY_AI_CALLS` and `OPENROUTER_API_KEY`.
5. **Each try at reading gets up to 30 seconds, and reading stops at second 40 of the 50-second scan.** The client tries again only when at least 15 seconds are left, and avoids the host that failed. There is no second model.

These parts of ADR-002 still hold:

- **Page reading in plain Ruby,** with no browser or OCR, and at most six flyer images chosen by their real size.
- **One call per newsletter,** which must answer in a fixed JSON shape (`Extraction::Schema`).
- **Every answer is untrusted.** It goes through `Extraction::Sanitizer` before anything is saved or shown.
- **The key only goes in a header,** never in an address, and a refused key or request is never tried again.

**Added 2026-12-25 (ADR-032, what to bring or wear):** a model must also add no note on what to bring or wear where the newsletter states none. Missed notes are reported on their own and do not count as missed events.

## Rationale

Each model read eight rewritten newsletters three times, through OpenRouter:

| For each newsletter | Muse Ember high | Gemini 3.5 Flash-Lite |
|---|---|---|
| Must-have events missed | 0.3 | 2.8 |
| Wrong dates | 0 | 0.1 |
| Average time | 15.3 s | 10.3 s |
| Cost | 0.34c | 1.38c |

- **Accuracy decided it.** A missed event matters more to a parent than a scan that takes 5 seconds longer.
- **The next change of model is small.** It needs a new line in `evals/models.yml`, a passing test and new settings.

## Consequences

- **One more company handles the newsletters.** OpenRouter passes the text to whichever host runs the model.
- **Scans take longer, and a slow read isn't tried again.** The parent sees an error and can press **Rescan**. If reading uses up its time, duplicates are found with the plain Ruby rules.
- **Scans stop if the OpenRouter credit or the key's spending limit runs out.** The spending limit and the daily call limit both cap the cost.
- **Each call's host, time and cost are logged** as `ai_call`, with no newsletter text.
- **The count of calls is still saved as `gemini_calls`,** so the day's count carries on.
- **The Gemini clients, key and Google AI service stay until January 2027,** unused, so that going back is one revert. They are then deleted.
- **The test newsletters aren't in git,** because their dates could be matched to a school.

> **Amendment note (2026-12-24):** The Gemini clients, the `GEMINI_API_KEY` secret and the Google AI service setting were removed the same day, not in January 2027, at the user's request. Going back to Google now means restoring that code and saving a new key, not one revert. The deploy that restores it fails until `GEMINI_API_KEY` has a value, and older copies of the app that read it can no longer start.
