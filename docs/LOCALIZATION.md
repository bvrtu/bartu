# Localization

The app ships in English. This is the foundation for translating it; no other
language is included yet.

## How strings flow

1. **Source.** User-facing text is written as:
   - SwiftUI literals: `Text("…")`, `Button("…")`, `Toggle("…")`, `.help("…")`.
     These are `LocalizedStringKey`s and are looked up automatically.
   - `String(localized: "…")` for AppKit (menu titles, tooltips) and anything
     built outside a view.
2. **Extraction.** `SWIFT_EMIT_LOC_STRINGS = YES` (in `project.yml`) makes
   the compiler record every localizable string in `.stringsdata` files.
3. **Catalog.** `scripts/sync-strings.sh` builds Debug and merges those files
   into `Bartu/Localizable.xcstrings` with `xcstringstool sync`:
   - new keys are added
   - removed keys are marked stale
   - translations are never touched

   Interpolations become format keys (`"Open \(tab.title)"` → `Open %@`).
4. **Lookup.** The catalog lives in the **app** target, because SwiftUI and
   `String(localized:)` look strings up in `Bundle.main`, even for code in
   `BartuKit`.

## Checks

- `scripts/lint-strings.sh` (fast, no build) fails on:
  - an invalid catalog, or one whose source language isn't English
  - stale keys
  - `Text("literal" + value)` concatenations (not translatable)
  - raw `NSMenuItem(title: "…")` literals
- `LocalizationTests` checks that:
  - the catalog is valid, English-source and not stale
  - known Settings, island and menu strings are present

## Rules for new text

- Use interpolation, not concatenation: `Text("\(count) items")`.
- Text that isn't language (separators, numbers, names, URLs):
  `Text(verbatim:)`.
- Plural forms: add variations in the catalog (Xcode's editor), keyed by the
  interpolated format (`%lld items`).
- Run `scripts/sync-strings.sh` and commit the catalog with the change.

## Known gaps (before adding a second language)

- Model-level text passed around as `String` isn't extracted yet. Examples:
  - `StatusContent` titles such as "Join" and "Screenshot on the Shelf"
  - timer titles
  - `ClipboardExpiry.label`
  - `ExportFrame` names

  These need to become `LocalizedStringResource` or `String(localized:)` at
  their definition.
- Format-only keys (`%@ %@`, `%lld`) are in the catalog. Mark them "Don't
  translate" when translating.
- Dates and durations use `DateFormatter` / manual formats in a few places
  (`TimerFormat`, `StatusFormat.duration`). Before localizing, move them to
  `Duration.formatted` / `Date.FormatStyle`.
- The pseudo-localization check (Xcode › Scheme › Options › Double-Length
  Pseudolanguage) hasn't been run against the island's fixed-width layouts.
