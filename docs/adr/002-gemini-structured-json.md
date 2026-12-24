# ADR 002: Gemini Structured JSON Extraction over OCR + Regex

## Status

Superseded by ADR-030

## Date

2026-12-18

## Context

Australian school newsletters are commonly published as web-based HTML eNewsletters (such as Schoolzine) with inconsistent layouts: multi-column tables, callout boxes, inline notices ("Year 3 excursion next Tuesday", "P&C Mufti Day — gold coin donation"), and embedded event flyer images mixed alongside ads and photo galleries. Traditional scraping + regex pipelines break whenever a school changes its template, and headless browsers or native OCR binaries (`chromium`, `tesseract`) bloat the container image.

## Decision

Extract cleaned text and heuristically filtered same-origin flyer images (up to 6 images, skipping galleries, headers/footers, sponsor containers, and small icons) via pure-Ruby `SchoolBell::Ingestion::HtmlExtractor`, then send them in a single multimodal call to Gemini (`gemini-3.5-flash-lite` by default) via the `generateContent` REST API with `responseMimeType: "application/json"` and a strict `responseSchema` (`SchoolBell::Extraction::Schema`). Pass the output through a pure-Ruby untrusted-input sanitizer (`SchoolBell::Extraction::Sanitizer`).

## Rationale

- **Layout & flyer resilience**: Multimodal text + image understanding extracts dates, times, `year_groups`, `location`, `action_required`, `deadline`, `confidence`, `source_quote`, and `section_name` across tables, prose, and event flyers while ignoring ads and decorative photos.
- **Zero headless browser or native parser binaries**: `SchoolBell::Ingestion::HtmlExtractor` validates HTML structure, enforces `<= 5 MiB` raw HTML and `<= 120,000` extracted characters, strips `<script>`/`<style>`/`<noscript>`/`<svg>`/`<iframe>`/`<head>`/comments, and hashes cleaned text for stable deduplication—keeping the runtime image minimal.
- **Strict schema + untrusted sanitization**: `responseSchema` constrains the JSON shape at generation time, and `Sanitizer` still treats the response as untrusted—stripping HTML tags and unallowlisted URLs, enforcing `YYYY-MM-DD` / `HH:MM` formats, bounding string lengths, and flagging `confidence < 0.7` as `needs_review`.
- **Single retry policy**: `GeminiClient` authenticates via `x-goog-api-key` header (never query params) and performs at most 1 retry on transient `429`/`5xx`/timeout errors, never retrying client `4xx` errors.

## Consequences

- Every extraction consumes a bounded daily quota tracked atomically in Firestore (`SchoolBell::Ingestion::QuotaBreaker`).
- A deterministic offline Demo Mode (`data/sample_extracted.json`) allows end-to-end review and testing with zero Gemini API calls.

> **Amendment note (2026-12-24):** The six images are now chosen by their real size, because the page rarely gives one and logos were taking most of the places. The app downloads up to 20 candidates in page order, leaves out icons and banners, and stops once it has six flyers. Photos in the 4:3 shape that cameras and phones take only fill the places left over, so fewer photos of children are sent (`lib/ingestion/image_picker.rb`).
