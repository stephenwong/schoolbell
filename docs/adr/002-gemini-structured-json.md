# ADR 002: Gemini Structured JSON Extraction over OCR + Regex

## Status

Accepted

## Context

Australian school newsletters are distributed as multi-page PDFs with wildly inconsistent layouts: multi-column tables, callout boxes, term calendars, and inline notices ("Year 3 excursion next Tuesday", "P&C Mufti Day — gold coin donation"). Traditional `pdftotext` + regex pipelines break whenever a school changes its newsletter template, and require native PDF/OCR binaries (`poppler`, `tesseract`) in the container image.

## Decision

Send validated PDFs directly to Gemini (`gemini-3.5-flash-lite` by default) via the `generateContent` REST API with `responseMimeType: "application/json"` and a strict `responseSchema` (`SchoolBell::Extraction::Schema`), then pass the output through a pure-Ruby untrusted-input sanitizer (`SchoolBell::Extraction::Sanitizer`).

## Rationale

- **Layout resilience**: Multimodal PDF understanding extracts dates, times, `year_groups`, `location`, `action_required`, `deadline`, `confidence`, and `source_quote` across tables and prose without template-specific rules.
- **Zero native PDF/OCR binaries**: A pure-Ruby bounded page scanner (`SchoolBell::Ingestion::PdfValidator`) validates `%PDF-` magic bytes, `%%EOF`, `<= 10 MiB` size, and `<= 50` pages without decompressing `FlateDecode` streams—eliminating `libpoppler` / Ghostscript CVEs from the runtime image.
- **Strict schema + untrusted sanitization**: `responseSchema` constrains the JSON shape at generation time, and `Sanitizer` still treats the response as untrusted—stripping HTML tags and unallowlisted URLs, enforcing `YYYY-MM-DD` / `HH:MM` formats, bounding string lengths, and flagging `confidence < 0.7` as `needs_review`.
- **Single retry policy**: `GeminiClient` authenticates via `x-goog-api-key` header (never query params) and performs at most 1 retry on transient `429`/`5xx`/timeout errors, never retrying client `4xx` errors.

## Consequences

- Every extraction consumes a bounded daily quota tracked atomically in Firestore (`SchoolBell::Ingestion::QuotaBreaker`).
- A deterministic offline Demo Mode (`public/sample_newsletter.pdf` + `public/sample_extracted.json`) allows end-to-end review and testing with zero Gemini API calls.
