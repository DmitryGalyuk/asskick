# 033 — Navigation history stack and decoupled list anchor (prep for global search)

## Goal
Build the navigation foundation required for an upcoming **global contact search** feature (task `034` — **do not** implement global search or remove the inline list search box in this task):
1. Decouple the **list anchor** (`listAnchorContactId`, highlighted/scrolled in the filtered list) from the **active inspector contact** (`inspectorContactId`, displayed in `ContactInspectorView`).
2. When `inspectorContactId != listAnchorContactId`, keep the filtered list, scroll position, and list anchor intact, and render the anchored row with a **muted / lower-contrast highlight** (clicking that dimmed row again returns the inspector to it).
3. Add a bounded Back/Forward navigation history stack (`NavigationHistory` / `NavigationSnapshot`) exposed via toolbar buttons and `Navigate` menu items — with **no hardcoded keyboard shortcuts**.
4. Expose a clean store API and navigation metadata (`openedFromSearch: Bool`) so task `034` can plug global search and `Esc`-to-return straight into this layer without re-architecting selection again.

## Context: Upcoming Task 034 (Design for This Seam)
Task `034` will:
- Remove the inline search input from the contact list column and add an in-window global search overlay searching **all** contacts across the DB regardless of active filters.
- Call into this task's anchor-preserving navigation API to open a chosen contact (inside **or** outside the current filter) in `ContactInspectorView` **without** changing the active filter, scroll position, or `listAnchorContactId`, marking the transition with `openedFromSearch = true`.
- Intercept `Esc` (outside `installCopyKeyMonitor()`) to call `goBack()` only when the active navigation entry has `openedFromSearch == true`.

Design the types and store methods in this task cleanly around that seam:
- Isolate the active list filter snapshot (e.g., `ContactListFilterState`) so removing inline search text in `034` requires changing one small struct instead of rewriting history logic.
- Provide a single entry point for preserved-anchor jumps (e.g., `openContactPreservingListAnchor(_ contactId: Int64, openedFromSearch: Bool)`).
- Expose a clear read-only property indicating whether the current contact was opened from search (e.g., `isViewingSearchResult: Bool` / `currentSnapshot?.openedFromSearch == true`).

## Hard Constraints
- **Do NOT** implement the global search UI/overlay and **do NOT** remove the inline search field in this task (task `034` handles both).
- **No hardcoded keyboard shortcuts** (no `.keyboardShortcut(...)`) on the new menu items or toolbar buttons — the user may bind shortcuts later via macOS System Settings.
- **Do not touch a single line inside `installCopyKeyMonitor()`** in `ContactInspectorView.swift`.
- **Language conventions:**
  - Code, identifiers, comments, logs: **English**.
  - New menu items in `AssKickApp.swift`: **English** (exact titles reported for macOS App Shortcuts).
  - UI tooltips/accessibility labels in `Views/`: **Russian** (matching surrounding views).
- Follow `AppLog` / no-PII logging rules (never log contact names, phones, emails, or query strings — numeric IDs only).
- Do not modify `sql/`, `migrations/`, `Makefile`, `app/project.yml`, or the live database.
- Do not add external SPM packages.
- Do not scan `tasks/done/`, `migrations/archive/`, `migrations/done/`, or `app/Resources/cities.json`.
- Do not append execution reports into `tasks/*.md`.

## Step 0 — Reconnaissance
Read selectively before editing:
1. `app/Sources/AssKickApp.swift` — existing `Commands` / menu layout and store wiring.
2. `app/Sources/Views/MainSplitView.swift` — toolbar layout and how list selection connects to the inspector.
3. `app/Sources/Views/ContactsTableView.swift`, `ContactsTableView+Filters.swift`, `ContactsTableView+SecondaryModes.swift` — whether `List` or `Table` is used, how row selection/highlighting works, and any secondary modes showing contacts.
4. `app/Sources/Services/CRMStore.swift` & `InspectorStore.swift` — selection properties, `PendingContactSelection` / unsaved-changes guard, filter state properties, and contact loading.
5. **Audit every reader/writer of `selectedContactId`** across `app/Sources/` using grep so no action (edit, delete, context menu, channel mutation, inspector binding) accidentally targets the anchored list contact when `inspectorContactId` holds a different contact.

## Design Requirements

### 1. Decouple List Anchor vs. Active Inspector Contact
- **`listAnchorContactId: Int64?`** — the row anchored and highlighted in the filtered contact list (and used for scroll restoration).
- **`inspectorContactId: Int64?`** — the contact actively loaded in `InspectorStore` / `ContactInspectorView`.
- **Normal list click:** sets both `listAnchorContactId` and `inspectorContactId` to the clicked contact, pushes a navigation snapshot with `openedFromSearch = false`.
- **Preserved-anchor jump API** (`openContactPreservingListAnchor(_ contactId: Int64, openedFromSearch: Bool)`):
  - Does **not** alter active filters, sort, scroll position, or `listAnchorContactId`.
  - Sets `inspectorContactId = contactId` and loads that contact into `InspectorStore`.
  - Pushes a navigation snapshot keeping the existing `listAnchorContactId` and filter state, with `openedFromSearch` set to the passed flag.
  - Passes through the existing `PendingContactSelection` / unsaved-changes guard before switching.
- **Row highlight & click-to-return:**
  - When `inspectorContactId == listAnchorContactId`: render the normal active selection highlight.
  - When `inspectorContactId != listAnchorContactId`: keep `listAnchorContactId` selected/highlighted, do **not** clear it or reset scroll, and render that anchored row with a **visibly muted / lower-contrast highlight** (subtle tint/opacity that reads cleanly in both light and dark macOS appearance).
  - **SwiftUI trap:** clicking the already-anchored dimmed row again **must** navigate back to it (`inspectorContactId = listAnchorContactId`, `openedFromSearch = false`, push snapshot, restore normal contrast), even though the underlying selection ID did not change.
- Keep `ContactInspectorView`'s header clean — do **not** add a "Back to <Name>" banner inside the inspector.

### 2. Navigation History Stack (`NavigationHistory`)
- Implement a small, cohesive, unit-testable `NavigationHistory` value type (e.g., `app/Sources/Services/NavigationHistory.swift` if > ~80 lines, or inside `CRMStore.swift` if smaller).
- `NavigationSnapshot` stores:
  - `inspectorContactId: Int64?`
  - `listAnchorContactId: Int64?`
  - `filterState: ContactListFilterState` (active smart list, stage/city/quick filters, current inline search text for now, and sort state if mutated during navigation)
  - `openedFromSearch: Bool`
- Behavior:
  - Bounded capacity (e.g., max **30** entries; drop oldest when full).
  - Deduplicate consecutive identical snapshots (compare target IDs and `filterState`; decide explicitly how `openedFromSearch` affects dedup and document it in the report).
  - `goBack()` / `goForward()` move the cursor without duplicating entries; pushing a new snapshot while behind the tip truncates the forward tail.
  - `goBack()` / `goForward()` restore the snapshot's `inspectorContactId`, `listAnchorContactId`, `filterState`, and `openedFromSearch` verbatim.
  - **Avoid unnecessary list jumps:** when restoring a snapshot whose `filterState` already matches the current filter, do **not** reload/reset scroll position; only apply filter state when it actually changed.
  - **Deleted / merged contacts:** if the target `inspectorContactId` no longer exists in the database (e.g., deleted or merged), skip that entry cleanly and continue stepping in the same direction (falling back gracefully without crashing if no valid entry remains). Note: if `listAnchorContactId` is stale while `inspectorContactId` is valid, clear just the stale anchor gracefully.
  - Route `goBack()` / `goForward()` through the existing `PendingContactSelection` / unsaved-changes guard so pending edits are never silently discarded. (If the user cancels the guard prompt, leave the history cursor unchanged.)
  - Record filter changes cleanly so Back can return across filter/smart-list switches as well (avoid spamming the stack on every keystroke in the existing inline search field — only snapshot search text on contact selection/navigation).

### 3. Toolbar Controls & App Menu
- **`MainSplitView.swift` toolbar:** compact `←` and `→` navigation buttons (`chevron.left` / `chevron.right`), disabled when `!canGoBack` / `!canGoForward`, with Russian help tooltips/accessibility labels (`Назад`, `Вперёд`).
- **`AssKickApp.swift` menu:** add a `Navigate` menu with:
  - `Back` (disabled when `!canGoBack`, **no** `.keyboardShortcut`)
  - `Forward` (disabled when `!canGoForward`, **no** `.keyboardShortcut`)
  *(Task `034` will add `Find Contact…` to this same `Navigate` menu.)*

## Tests
Add focused unit tests in `app/Tests/` (keep baseline **86** tests passing plus new tests; do not remove or weaken existing tests):
1. `NavigationHistory`: push, consecutive-duplicate suppression, Back/Forward cursor traversal, forward-tail truncation on new push, max-capacity bounding.
2. Stale/deleted `inspectorContactId` skipping when stepping Back/Forward (and graceful fallback when none remain).
3. `openContactPreservingListAnchor(_:openedFromSearch:)`: keeps `filterState` and `listAnchorContactId` untouched, updates `inspectorContactId` and `isViewingSearchResult`; subsequent normal row click syncs both IDs and clears `isViewingSearchResult`; `goBack()` restores the previous snapshot and its `openedFromSearch` flag.
4. `filterState` restoration works across filter/smart-list changes.

## Verification (outside sandbox)
```bash
make test && make build && make verify-sign
```
Confirm:
1. All existing tests (86) plus new tests pass, `0` failures, `0` newly skipped.
2. No new compiler warnings (only the 2 pre-existing `#SendableClosureCaptures` warnings in `InspectorStore.swift`).
3. `sql/`, `migrations/`, `Makefile`, `app/project.yml`, and `installCopyKeyMonitor()` are untouched.
4. Inline search in the list column still works unchanged.

## Report Format
- Summary of architecture: how `listAnchorContactId` vs. `inspectorContactId` were decoupled, result of the `selectedContactId` audit, and how click-to-return on the dimmed row works.
- Exact API seam prepared for task `034` (method signature(s), `ContactListFilterState`, `isViewingSearchResult`).
- Exact menu item titles added in `AssKickApp.swift` (confirming zero `.keyboardShortcut` modifiers).
- Table of created/modified files with sizes (bytes and lines).
- Test count (`86 → <new total>`), warning check, and `make build && make verify-sign` result.
- Manual checks recommended before starting task `034` (e.g., light/dark muted row contrast, clicking the dimmed row again, unsaved-changes prompt on Back/Forward).
