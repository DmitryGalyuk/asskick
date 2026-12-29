# 028 — Split CRMStore.swift and extract InspectorStore (zero behavior change)

## Goal
Token cost optimisation
Split `app/Sources/Services/CRMStore.swift` (~46.4 KB) along its existing `// MARK:` sections into `InspectorStore.swift` and domain extensions `CRMStore+*.swift` (~8–15 KB each).

## Hard Constraints
- **Zero behavior change:** move code only, with minimal access-level adjustments required for cross-file `extension`s.
- **No drive-by changes.** Explicitly DO NOT:
  - extract a shared `countryCode` auto-detection helper from `addChannel` / `updateChannel`;
  - modify `mergeSuggestion` (including `coral_orders` handling or field propagation);
  - change SQL queries, error handling, observation logic, public APIs, or UI bindings.
  *(Those belong in separate follow-up tasks after the clean move.)*
- Do not modify `sql/`, `migrations/`, `Makefile`, `app/project.yml`, `installCopyKeyMonitor()`, `app/Tests/`, or the live database.
- Do not scan `tasks/done/`, `migrations/archive/`, `migrations/done/`, or `app/Resources/cities.json`.
- **No Git mutations:** do not run `git add`, `git commit`, `git push`, or `git reset`. Leave all edits unstaged in the working tree for manual review (scope changes cleanly for a single manual commit).

## Step 0 — Reconnaissance
1. Check `app/project.yml`: verify that `app/Sources/Services` is included as a folder rather than an explicit file list. If individual `.swift` files are listed, **stop and report** without editing `project.yml`.
2. Inspect sections and symbols:
   ```bash
   wc -l app/Sources/Services/CRMStore.swift
   grep -n "// MARK:\|class \|struct \|enum \|func " app/Sources/Services/CRMStore.swift
   ```

## Target Layout in `app/Sources/Services/`
- `InspectorStore.swift` — `InspectorStore`, `InspectorSnapshot`, `PendingContactSelection` (and their related types/extensions).
- `CRMStore.swift` — class declaration, stored properties, `init`, `startMainObservation`, `sortedContacts`, contact selection, refresh/flush helpers, `rebuildFullSearchIndex`.
- `CRMStore+Contacts.swift` — `updateContact` and all channel methods (add/update/delete/setPrimary/promote and related helpers).
- `CRMStore+EventsAndReminders.swift` — interactions, reminders, `.ics` export, events, and event participants.
- `CRMStore+MergeAndSmartLists.swift` — `mergeSuggestion`, `dismissSuggestion`, smart lists, demo data.

If actual `// MARK:` sections show a noticeably different grouping or any file grows well past ~18–20 KB, keep boundaries as close to domain lines as possible and explain any deviation in the report.

## Swift Access-Control Details for `CRMStore+*.swift`
- Keep all stored properties (`@Published`, `var`, `let`) and `init` in `CRMStore.swift` (Swift disallows stored properties in extensions).
- Widen `private` properties and methods accessed by sibling extensions to `internal` (likely candidates: `handleContactListMutation`, `refreshInspectorChannels`, `allContacts`, `pendingListRefreshContactIDs`, `channelRegistry`, `lastErrorMessage`, plus anything else flagged by the compiler).
- Watch `private(set)`: it permits reads from sibling files in the same module, but not writes. If an extension in another file mutates a property, change it to `internal` (or `internal(set)` if the property is `public`).
- Do not use `fileprivate` on anything referenced across files.
- Widen any private nested types used by sibling extensions to `internal`.
- Preserve all attributes/annotations (`@MainActor`, `ObservableObject`, `Sendable`, etc.) unchanged.
- Give each new file only the `import` statements it needs.

## Verification (outside sandbox)
```bash
make test && make build && make verify-sign
```
Confirm:
1. All tests pass and the total test count matches task `027` (`86 → 86`, 0 failures, 0 newly skipped).
2. No new compiler warnings (especially actor isolation / concurrency warnings).
3. `git status` and `git diff --stat`: only `app/Sources/Services/InspectorStore.swift` and `app/Sources/Services/CRMStore*.swift` are added or modified, and everything remains unstaged.
4. Check new file sizes: `ls -lh app/Sources/Services/CRMStore*.swift app/Sources/Services/InspectorStore.swift`.
5. Do not commit; include a suggested commit message in the report (e.g., `refactor(services): split CRMStore and extract InspectorStore`).

## Report Format
- Table of created/modified files with sizes (bytes and lines).
- Complete list of symbols whose visibility changed (`private` → `internal`, `private(set)` → `internal` / `internal(set)`, etc.).
- Output summary of `make test && make build && make verify-sign` and confirmation of exact test count parity (`86 → 86`).
- Confirmation that behavior did not change (`countryCode` duplication, `mergeSuggestion`, `sql/`, `migrations/`, `Makefile`, `app/project.yml`, and `app/Tests/` untouched) and that no Git commits were made.
- Suggested commit message.
- Any follow-up bugs/cleanups spotted along the way listed in the report only — do not fix them here.
