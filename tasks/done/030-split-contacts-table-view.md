# 030 — Split ContactsTableView.swift by responsibility (zero behavior change)

## Goal
Token cost optimisation
Split `app/Sources/Views/ContactsTableView.swift` (~59.9 KB) into 3–4 cohesive files (~12–20 KB each) so future edits to sorting, filters, toolbar, or cell rendering don't pull the full view into context.

## Hard Constraints
- **Zero behavior change:** move code only, with minimal access-level widening required for cross-file `extension`s or extracted view structs.
- **No drive-by changes:** do not alter filtering, sorting, selection, context menu actions, keyboard handling, layout, styling, or performance logic.
- Do not modify `sql/`, `migrations/`, `Makefile`, `app/project.yml`, `app/Tests/`, `app/Sources/Services/`, or the live database.
- Do not scan `tasks/done/`, `migrations/archive/`, `migrations/done/`, or `app/Resources/cities.json`.

## Step 0 — Reconnaissance
1. Confirm `app/project.yml` covers `Sources/Views` via the `Sources` folder (no explicit file list). If individual view files are listed, **stop and report** without editing `project.yml`.
2. Inspect structure and symbol boundaries:
   ```bash
   wc -l app/Sources/Views/ContactsTableView.swift
   grep -n "// MARK:\|struct \|enum \|class \|func \|var .*some View\|@State\|@ObservedObject\|@Environment" app/Sources/Views/ContactsTableView.swift
   ```

## Target Layout in `app/Sources/Views/`
Choose 3–4 cohesive files based on the actual structure discovered in Step 0 (typical split):
- `ContactsTableView.swift` — main struct declaration, stored properties (`@State`, `@ObservedObject`, `@Environment`, etc.), `body`, main table/grid container, and selection/sorting wiring.
- `ContactsTableView+ToolbarAndFilters.swift` — toolbar, search/filter controls, smart list or stage filter UI, and filter helpers.
- `ContactsTableView+RowsAndMenus.swift` — cell/row builders, column helpers, context menus, and drag/drop or action handlers.
- *(Optional)* Dedicated file for any large standalone helper `struct`s (e.g., sheets/popovers/custom rows) if keeping them in the files above leaves any file over ~22 KB.

Keep files balanced (~10–20 KB each); avoid microfiles under ~4 KB. Document the chosen boundaries in the report.

## Swift / SwiftUI Access-Control Details
- All stored properties stay on their owning `struct` declaration in `ContactsTableView.swift`.
- Widen `private` properties, methods, and nested helper types referenced across files to `internal`. Do not use `fileprivate` on shared symbols.
- Preserve all `@ViewBuilder`, property wrappers, and actor isolation annotations verbatim.
- Give each new file only the `import` statements it needs.

## Verification (outside sandbox)
```bash
make test && make build && make verify-sign
```
Confirm:
1. All tests pass with exact parity (`86 → 86`, 0 failures, 0 newly skipped).
2. No new compiler warnings (only the 2 pre-existing `#SendableClosureCaptures` warnings in `InspectorStore.swift`).
3. Only `app/Sources/Views/ContactsTableView*.swift` files (plus any explicitly reported extracted view file inside `app/Sources/Views/`) were created or modified.
4. Record sizes: `ls -lh app/Sources/Views/ContactsTableView*.swift` (and any other created file in `app/Sources/Views/`).

## Report Format
- Brief summary of the original `// MARK:` / symbol map and why you chose the final file boundaries.
- Table of created/modified files with sizes (bytes and lines).
- Complete list of symbols widened from `private` to `internal`.
- Verification summary of `make test && make build && make verify-sign` (`86 → 86` tests, warning check).
- Any follow-up bugs/cleanups spotted along the way listed in the report only — do not fix them here.
