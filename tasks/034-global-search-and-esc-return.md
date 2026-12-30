# 034 — In-window global contact search, remove inline list search, and Esc return

## Goal
Complete the workflow split started in task `033`:
1. Remove the inline search box from the contact list column (keeping structural filters like city, stage, smart lists, quick filters, and sorting intact).
2. Add a calm, centered **in-window global contact search overlay** that searches **all** contacts across the database regardless of active table filters, opened from a toolbar button or the `Navigate` app menu (no hardcoded keyboard shortcuts).
3. Wire search selection to task `033`'s anchor-preserving API (`openedFromSearch: true`), keeping the filtered list, scroll position, and dimmed anchor row untouched.
4. Allow pressing `Esc` to return via `goBack()` **only** when viewing a contact opened from global search, without swallowing `Esc` inside overlays, sheets, popovers, alerts, or editable text fields.

## Prerequisites
- Requires task `033` (decoupled `listAnchorContactId` vs. `inspectorContactId`, `NavigationHistory`, `openContactPreservingListAnchor(_:openedFromSearch:)`, `isViewingSearchResult`, and the `Navigate` menu in `AssKickApp.swift`).

## Hard Constraints
- **No hardcoded keyboard shortcuts** (no `.keyboardShortcut(...)`) on the `Find Contact…` menu item or toolbar search button — the user may bind shortcuts later via macOS System Settings.
- **No floating `NSWindow` / `NSPanel`:** render global search as a calm in-window overlay inside `MainSplitView` (no bouncing/jumping macOS windows).
- **Do not touch a single line inside `installCopyKeyMonitor()`** in `ContactInspectorView.swift`.
- **Language conventions:**
  - Code, identifiers, comments, logs: **English**.
  - New menu item in `AssKickApp.swift`: **English** (`Find Contact…`; report the exact literal title used so the user can bind macOS App Shortcuts).
  - UI labels/placeholders/empty states in `Views/`: **Russian** (matching surrounding views).
- **No PII in logs:** never log search query strings, contact names, phones, emails, or addresses (numeric IDs and result counts only if logging is needed).
- Do not modify `sql/`, `migrations/`, `Makefile`, `app/project.yml`, or the live database.
- Do not add external SPM packages.
- Do not scan `tasks/done/`, `migrations/archive/`, `migrations/done/`, or `app/Resources/cities.json`.
- Do not append execution reports into `tasks/*.md`.

## Step 0 — Reconnaissance
Read selectively before editing:
1. `app/Sources/AssKickApp.swift` — `Navigate` menu added in `033`.
2. `app/Sources/Views/MainSplitView.swift` — toolbar and split-view root where the overlay and key monitor attach.
3. `app/Sources/Views/ContactsTableView.swift`, `ContactsTableView+Filters.swift`, `ContactsTableViewQuickFilters.swift` — inline search bindings and UI to remove.
4. `app/Sources/Services/CRMStore.swift` & `NavigationHistory.swift` (if separate) — `ContactListFilterState`, `openContactPreservingListAnchor(_:openedFromSearch:)`, `goBack()`, and `isViewingSearchResult` from `033`.
5. `app/Sources/Database/DatabaseManager+Search.swift` & `app/Sources/Services/SearchNormalizer.swift` — existing FTS5 / normalization search logic to reuse.
6. Grep `app/Tests/` for references to the inline search field / `searchText` so no search coverage is accidentally dropped when removing inline search.

## Design Requirements

### 1. Remove Inline Search from the List Column
- Remove the search input from `ContactsTableView` / `ContactsTableView+Filters.swift` / `ContactsTableViewQuickFilters.swift` and clean up dead UI bindings.
- Remove the inline search text field from `ContactListFilterState` if no longer used anywhere in list filtering.
- Keep all structural filters (city, stage, smart lists, quick filters, sorting) working unchanged.
- Keep `SearchNormalizer` and FTS5 indexing (`DatabaseManager+Search.swift`) intact — reuse them for global search.
- Preserve search test coverage: if any existing unit tests exercised list filtering by `searchText`, redirect those assertions to the global search query helper rather than deleting them (and explain what changed in the report).

### 2. In-Window Global Search Overlay
- **Entry points:**
  - Compact magnifying-glass button in `MainSplitView`'s toolbar (Russian tooltip/accessibility label, e.g., `Найти контакт`).
  - `Navigate` → `Find Contact…` in `AssKickApp.swift` (**no** `.keyboardShortcut`).
- **Component:** place the overlay in its own compact file `app/Sources/Views/GlobalSearchOverlay.swift` (so `MainSplitView.swift` stays lean).
- **Presentation & calm visual feel:**
  - Centered near the top of `MainSplitView` over a light dimming scrim (click outside to dismiss).
  - Clean bordered macOS surface (`material` / standard window background), zero window resizing, zero jump in the underlying table.
  - Auto-focus the search input immediately on open.
- **Query behavior:**
  - Searches **all** contacts in SQLite using `DatabaseManager+Search.swift` / `SearchNormalizer` — completely ignoring active table filters.
  - Cap results sensibly (e.g., 25–30) and debounce lightly if needed so typing feels instant without hammering SQLite.
  - Empty query: display a quiet Russian prompt (e.g., `Введите имя, телефон или ник…`).
  - Non-empty query with zero matches: display a quiet Russian empty state (e.g., `Никого не найдено`).
  - Each result row shows: contact name + concise secondary identifier (primary phone/handle/city or matched hint) so homonyms are easy to tell apart. Optionally show a subtle muted tag (e.g., `вне фильтра`) if the contact is not in the currently filtered list — keep it understated.
- **Keyboard controls inside the open overlay only:**
  - `↑` / `↓` moves the highlighted row (clamped or wrapped cleanly; first result highlighted automatically when results arrive).
  - `Return` opens the highlighted contact via `033`'s `openContactPreservingListAnchor(contactId, openedFromSearch: true)` (routed through the unsaved-changes guard), closes the overlay, and leaves the filtered list, scroll position, and dimmed anchor row untouched.
  - `Esc` closes the overlay without modifying navigation history or inspector state.
  - Mouse click on a result row performs the same transition as `Return`.

### 3. `Esc` Return Behavior
- Pressing `Esc` calls `goBack()` **only** when `isViewingSearchResult == true` (the active contact was opened from global search).
- **Must NOT intercept or swallow `Esc`** when any of the following hold:
  - the global search overlay is open (the overlay handles `Esc` to close itself);
  - any sheet, popover, or alert is presented (e.g., channel edit popover, new contact sheet, smart list editor, confirmation dialog — check `window.attachedSheet` and SwiftUI presentation / responder chain);
  - keyboard focus / `firstResponder` is inside an editable text input (`NSTextField`, `NSTextView`, or field editor);
  - the event targets a different window (`event.window !== hostWindow`);
  - `isViewingSearchResult == false` (normal browsing).
- Implement outside `installCopyKeyMonitor()` (e.g., a dedicated small local key event monitor scoped to the main window with clean removal on disappear). Verify it does not break `Esc` cancellation in popovers/sheets or editing fields.

## Tests
Add focused unit tests in `app/Tests/` (keep all tests from task `033` passing plus new tests; do not weaken existing tests):
1. Global search finds contacts that would be excluded by active table filters (city, stage, or smart list), reusing normalized/FTS5 matching.
2. Selecting a global search result preserves active filter state and `listAnchorContactId`, updates `inspectorContactId`, and sets `isViewingSearchResult = true`.
3. `goBack()` and normal table clicks clear `isViewingSearchResult` appropriately (matching `033`'s snapshot contract).
4. Existing inline-search test cases preserved via the global search helper where applicable.

## Verification (outside sandbox)
```bash
make test && make build && make verify-sign
```
Confirm:
1. All post-`033` tests plus new tests pass, `0` failures, `0` newly skipped.
2. No new compiler warnings (only the 2 pre-existing `#SendableClosureCaptures` warnings in `InspectorStore.swift`).
3. `sql/`, `migrations/`, `Makefile`, `app/project.yml`, and `installCopyKeyMonitor()` are untouched.

## Report Format
- Summary of changes (how global search queries SQLite, how the overlay stays keyboard-friendly, and exact guards around the `Esc` monitor).
- What happened to any pre-existing inline-search properties or tests.
- Exact menu item title added in `AssKickApp.swift` (confirming zero `.keyboardShortcut` modifiers).
- Table of created/modified files with sizes (bytes and lines).
- Test count (`<post-033 count> → <new total>`), warning check, and `make build && make verify-sign` result.
- Recommended manual QA checklist (overlay focus/`↑`/`↓`/`Return`/`Esc`, jumping to a contact outside the filter and seeing the dimmed anchor, `Esc` while editing a note vs. after leaving the field, `Esc` inside a channel popover).
