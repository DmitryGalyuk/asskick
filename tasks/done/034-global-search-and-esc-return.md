# 034 — Global contact search overlay, remove inline list search, and Esc return

## Goal
Complete the workflow started in `033`:
1. Remove the inline search input from the contact list column (keep sidebar/smart lists, city, stage, relationship, interest, DND, and sorting intact).
2. Add a calm, centered **in-window global contact search overlay** inside `MainSplitView` that searches **all** contacts in SQLite regardless of active table filters.
3. Open chosen search results via `033`'s `openContactPreservingListAnchor(_:openedFromSearch: true)` without altering filters, sort, list scroll position, or `listAnchorContactId`.
4. Pressing `Esc` calls `goBack()` **only** when `store.isViewingSearchResult == true` and no overlay, sheet, popover, alert, or editable text input owns focus.

## Hard Constraints
- **Minimal diff (budget-sensitive):** keep existing architecture. Do **NOT** refactor the 6 stored filter properties in `CRMStore.swift` into `var filters: ContactListFilterState`.
- **Keep `033` scroll behavior intact:** do **NOT** modify `ListScrollRequest` (`CRMStoreState.swift`), its emission (`CRMStore+Navigation.swift`), or the `ScrollViewReader` handler (`ContactsTableView.swift`). Jumping from search preserves scroll automatically; `Esc` → `goBack()` scrolls back to the anchor automatically.
- **No hardcoded keyboard shortcuts** (no `.keyboardShortcut(...)`) on `Find Contact…` or the toolbar button.
- **No floating `NSWindow` / `NSPanel`** — use an in-window overlay inside `MainSplitView`.
- **Do NOT touch `installCopyKeyMonitor()`** in `app/Sources/Views/ContactInspectorView.swift` (or any other line in that file).
- **Do NOT** run `git commit`.
- **Do NOT** modify `sql/`, `migrations/`, `Makefile`, `app/project.yml`, or the live database. No new SPM packages.
- **Do NOT** scan `tasks/done/`, `migrations/archive/`, `migrations/done/`, or `app/Resources/cities.json`. Do not append reports to `tasks/*.md`.
- **Language:** code/identifiers/comments/logs in **English**; new menu item in `AssKickApp.swift` in **English** (`Find Contact…`); UI placeholders/labels/tooltips/empty states in `Views/` in **Russian**.
- **No PII in logs:** never log query text, contact names, phones, emails, or addresses (IDs and counts only).

## Step 0 — Targeted Reconnaissance
Read only what you need (exact post-`033` locations):
1. `app/Sources/AssKickApp.swift` — existing `CommandMenu("Navigate")` (`Back`, `Forward`).
2. `app/Sources/Views/MainSplitView.swift` — toolbar and split-view root.
3. `app/Sources/Views/ContactsTableView.swift`, `ContactsTableView+Filters.swift`, `ContactsTableViewQuickFilters.swift` — inline `listSearchText` bindings and UI.
4. `app/Sources/Services/CRMStore.swift` — `listSearchText` property (keep other stored filter props as-is).
5. `app/Sources/Services/CRMStore+Navigation.swift` — `listFilterState`, `applyFilterStateIfNeeded`, `openContactPreservingListAnchor(_:openedFromSearch:)`, `goBack()`, `isViewingSearchResult`.
6. `app/Sources/Services/NavigationHistory.swift` — `ContactListFilterState` (`searchText`, `requiresListReload(comparedTo:)`).
7. `app/Sources/Database/DatabaseManager+Search.swift` & `app/Sources/Services/SearchNormalizer.swift` — reuse existing FTS5 / normalized search.
8. Grep `listSearchText` and `searchText` across `app/Sources/` and `app/Tests/` (including `NavigationHistoryTests.swift`).

## Implementation

### 1. Remove Inline List Search
- Remove the inline search box UI and dead bindings from `ContactsTableView.swift` / `ContactsTableView+Filters.swift` / `ContactsTableViewQuickFilters.swift`.
- Remove `listSearchText` from `CRMStore.swift`, `CRMStore+Navigation.swift` (`listFilterState`, `applyFilterStateIfNeeded`), and `searchText` from `ContactListFilterState` (including `requiresListReload(comparedTo:)`) in `NavigationHistory.swift`.
- Keep all other filters, sorting, `SearchNormalizer`, and FTS5 indexing intact.
- Update any tests referencing `listSearchText` / `searchText`; if existing tests covered search matching, redirect them to the global search query helper rather than deleting coverage.

### 2. Global Search Overlay (`app/Sources/Views/GlobalSearchOverlay.swift`)
- Keep `MainSplitView.swift` lean by putting the overlay view in its own file `GlobalSearchOverlay.swift`.
- **Entry points:**
  - Magnifying-glass button in `MainSplitView` toolbar (Russian tooltip/accessibility label: `Найти контакт`, no `.keyboardShortcut`).
  - `Find Contact…` item in `CommandMenu("Navigate")` in `AssKickApp.swift` (no `.keyboardShortcut`).
  - Share open/close state cleanly (e.g., `@Observable` / binding or lightweight state flag on `CRMStore` / app root — choose the smallest clean change).
- **UI & feel:**
  - Centered near the top of `MainSplitView` over a light dimming scrim (click outside dismisses).
  - Clean bordered macOS surface (material / standard background), no window resize, no table jump.
  - Auto-focus the search input immediately on open.
- **Query:**
  - Searches **all** contacts in SQLite via `DatabaseManager+Search.swift` / `SearchNormalizer`, ignoring active table filters.
  - Cap results (e.g., 25–30) and debounce lightly if needed for snappy typing.
  - Empty query hint (Russian): `Введите имя, телефон или ник…`
  - Zero matches state (Russian): `Никого не найдено`
  - Row content: contact name + concise secondary identifier (primary phone/handle/city) to distinguish homonyms. Optionally show a subtle muted `вне фильтра` tag when the contact is not in the currently filtered list.
- **Keyboard inside overlay:**
  - `↑` / `↓`: move highlight (first result highlighted automatically when results appear).
  - `Return` or click: call `store.openContactPreservingListAnchor(contactId, openedFromSearch: true)` (goes through `033`'s unsaved-changes guard) and close overlay.
  - `Esc`: close overlay without modifying navigation history or inspector state.

### 3. Scoped `Esc` Return Monitor
- Implement outside `installCopyKeyMonitor()` (dedicated local key-down event monitor attached in `MainSplitView`, cleanly removed on disappear).
- Call `store.goBack()` and swallow `Esc` (`return nil`) **only** when ALL hold:
  1. `event.keyCode == 53` and no modifier flags (`[.command, .option, .control, .shift]`) are pressed;
  2. `event.window === hostWindow`;
  3. `store.isViewingSearchResult == true`;
  4. Global search overlay is **not** open;
  5. No sheet, popover, or alert is active (`hostWindow.attachedSheet == nil`, check child/popover windows such as `NSPopover` window subclasses or SwiftUI sheet/popover state);
  6. `hostWindow.firstResponder` is **not** an editable text input (`NSTextView`, `NSTextField`, or field editor — check `isEditable` for `NSTextView`).
- Otherwise return `event` untouched so sheets, popovers, alerts, and text inputs keep native `Esc` behavior.

## Tests
Keep all post-`033` tests passing and add focused unit tests in `app/Tests/`:
1. Global search helper finds contacts excluded by active filters (city, stage, or smart list), reusing FTS5 / `SearchNormalizer`.
2. Opening a search result via `openContactPreservingListAnchor(_:openedFromSearch: true)` preserves active filters and `listAnchorContactId`, updates `inspectorContactId`, sets `isViewingSearchResult = true`, and does not emit `listScrollRequest`.
3. `goBack()` clears `isViewingSearchResult` when returning to a non-search snapshot (and emits `listScrollRequest` for the anchor).
4. Any pre-existing inline-search matching tests preserved via the global search helper.

## Verification (outside sandbox)
```bash
make test && make build && make verify-sign
```
Confirm:
- All tests pass (`0` failures, `0` newly skipped); report `<before> → <after>`.
- Zero new compiler warnings (only pre-existing `CountryCatalog.swift:517` deprecation warning).
- `ContactInspectorView.swift`, `sql/`, `migrations/`, `Makefile`, `app/project.yml` are untouched; zero `.keyboardShortcut` added.

## Report Format
- Summary of global search query reuse, overlay keyboard handling, and exact `Esc` monitor guards.
- What happened to `listSearchText` and any existing search tests.
- Exact menu item title added in `AssKickApp.swift`.
- Table of created/modified files with lines and bytes.
- Test count (`<before> → <after>`), warning check, `make build && make verify-sign` result.
- Brief manual QA checklist (`↑`/`↓`/`Return`/`Esc` in overlay, jump outside filter + dimmed anchor + no scroll jump, `Esc` return + scroll-to-anchor, `Esc` inside text field and channel popover).
