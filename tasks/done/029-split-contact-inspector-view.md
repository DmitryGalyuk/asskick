# 029 — Split ContactInspectorView.swift by section (zero behavior change)

## Goal
Token cost optimisation
Split `app/Sources/Views/ContactInspectorView.swift` (~59.8 KB) into 3–4 cohesive files (~12–18 KB each) so future UI tasks don't have to read the entire inspector view at once.

## Hard Constraints
- **Zero behavior change:** move code only, with minimal access-level widening required for cross-file `extension`s.
- **Do not touch a single line inside `installCopyKeyMonitor()`.**
- **No drive-by changes.** Explicitly DO NOT:
  - change `perform("edit", ...)` popover anchor behavior (e.g., `.header` vs. `detailsDisclosure`);
  - alter layout, spacing, modifiers, bindings, keyboard shortcuts, or channel interaction logic;
  - extract shared UI helper components that didn't already exist.
- Do not modify `sql/`, `migrations/`, `Makefile`, `app/project.yml`, `app/Tests/`, `app/Sources/Services/`, or the live database.
- Do not scan `tasks/done/`, `migrations/archive/`, `migrations/done/`, or `app/Resources/cities.json`.

## Step 0 — Reconnaissance
1. Confirm `app/project.yml` covers `Sources/Views` via the `Sources` folder (no explicit file list). If individual view files are listed, **stop and report** without editing `project.yml`.
2. Map sections and symbols before moving code:
   ```bash
   wc -l app/Sources/Views/ContactInspectorView.swift
   grep -n "// MARK:\|struct \|enum \|func \|var .*some View\|@State\|@ObservedObject\|@StateObject\|@Environment\|@FocusState" app/Sources/Views/ContactInspectorView.swift
   ```

## Target Layout in `app/Sources/Views/`
- `ContactInspectorView.swift` — struct declaration, all stored properties (`@State`, `@StateObject`, `@ObservedObject`, `@Environment`, `@FocusState`, `let`/`var`), `body`, lifecycle modifiers, and `installCopyKeyMonitor()` (verbatim).
- `ContactInspectorView+Channels.swift` — `headerSection`, `channelChip`, `derivedChannelChip`, `channelPopover`, `channelDetailRow`, `openChannelURL`, `perform`, and closely related channel helpers.
- `ContactInspectorView+Activity.swift` — `timelineSection`, interactions, reminders, events, and closely related activity helpers.
- *(Optional)* `ContactInspectorView+Details.swift` — create only if keeping `detailsDisclosure` / remaining sections inside the files above pushes any file well past ~20–22 KB.

Keep every resulting file cohesive (~10–20 KB); avoid microfiles under ~4 KB. If actual `// MARK:` boundaries suggest a slightly cleaner split, follow the file's real structure and explain any deviation in the report.

## Swift / SwiftUI Access-Control Details
- All stored properties (including `@State`, `@FocusState`, etc.) must stay in `ContactInspectorView.swift` (Swift disallows stored properties in extensions).
- Widen `private` properties, methods, and nested helper types accessed from sibling extensions to `internal`. Do not use `fileprivate` on anything referenced across files.
- Preserve all SwiftUI property wrappers, `@MainActor` / isolation annotations, and `@ViewBuilder` attributes verbatim.
- Give each new file only the `import` statements it needs.

## Verification (outside sandbox)
```bash
make test && make build && make verify-sign
```
Confirm:
1. All tests pass with exact parity against task `028` (`86 → 86`, 0 failures, 0 newly skipped).
2. No new compiler warnings (only the 2 pre-existing `#SendableClosureCaptures` warnings in `InspectorStore.swift`).
3. Only `app/Sources/Views/ContactInspectorView*.swift` files were created or modified (`sql/`, `migrations/`, `Makefile`, `app/project.yml`, `app/Tests/`, and `app/Sources/Services/` untouched).
4. Record sizes: `ls -lh app/Sources/Views/ContactInspectorView*.swift`.

## Report Format
- Table of created/modified files with sizes (bytes and lines).
- Complete list of symbols widened from `private` to `internal` (including any nested types).
- Verification summary of `make test && make build && make verify-sign` (`86 → 86` tests, warning check).
- Explicit confirmation that `installCopyKeyMonitor()` was untouched line-for-line and no behavior changed.
- Any follow-up bugs/cleanups spotted along the way listed in the report only — do not fix them here.
