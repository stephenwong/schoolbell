# ADR 008: Recurring Routines Extraction and Calendar Sync

## Status

Superseded by ADR-011

## Date

2026-12-19

## Context

School newsletters regularly publish recurring weekly student schedules—such as sports days, library days, and band practice—referenced by school week numbers or day-of-week rules rather than explicit calendar dates. Parents frequently forget these weekly routines and need reliable morning reminders without cluttering the one-off Events review queue or expanding Google OAuth scopes.

Key options evaluated:

- **One-off events per week**: Pollutes the Events review queue and creates noisy, fragile duplicate entries across terms.
- **Second Gemini API call dedicated to routines**: Doubles per-newsletter Gemini usage and adds latency against the daily quota breaker.
- **Separate Google Calendar or extra OAuth scope**: Forces re-consent and complicates family calendar sharing.
- **Single-call schema extension + dedicated `routines` store + `RRULE` sync**: Captures recurring routines alongside events in the existing Gemini call, stores them separately with independent lifecycle, and syncs each as one recurring morning event on the shared family calendar.

## Decision

Extend the existing single Gemini structured-JSON call (`Schema::RESPONSE_SCHEMA`) with an optional `routines` array that explicitly excludes canteen opening days, advertisements, and volunteer rosters. Persist routines in a dedicated `{prefix}routines` Firestore collection (`RoutineStore`) with a 180-day `expires_at` TTL supporting both extracted and manually entered routines. Sync approved routines via `RoutineBuilder` to the existing shared family Google Calendar as a single `RRULE` recurring morning event (`07:00–07:15`, `transparency: "transparent"`, Sage `color_id`, 7:30 PM night-before and morning-of popup reminders) using the existing `calendar.events` OAuth scope. Expose a `/routines` navigation tab auto-filtered to the household's saved Family Year Groups.

## Rationale

- **Zero extra AI calls**: Piggybacking on the existing single-call extraction preserves the daily Gemini quota cap and keeps ingestion latency unchanged.
- **Clean separation of concerns**: Keeping recurring schedules in `{prefix}routines` prevents the one-off Events queue from filling with weekly reminders while still allowing manual entries.
- **Minimal OAuth surface**: Reusing the existing `calendar.events` scope avoids new permissions or user re-consent.
- **Non-blocking calendar UX**: Marking synced routine events `transparency: "transparent"` in a brief morning slot (`07:00–07:15`) with Sage coloring and night-before/morning-of popup reminders keeps family calendars readable while providing timely prompts.

## Consequences

- **Positive**: Parents receive reliable weekly morning and night-before reminders without manual calendar entry or Events queue clutter; no extra Gemini calls or OAuth scopes are required.
- **Trade-offs**: School-specific exclusions (canteen days, ads, volunteer rosters) rely on prompt and schema guidance plus `Extraction::Sanitizer` validation, and term-boundary adjustments remain the parent's responsibility when a newsletter omits end dates.
- **Follow-up obligation**: Enable Firestore TTL once per environment for `<FIRESTORE_PREFIX>routines` (`expires_at`).
