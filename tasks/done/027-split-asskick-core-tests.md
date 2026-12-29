# 027 — Split AssKickCoreTests.swift by domain (zero behavior change)

## Goal
Token cost optimisation.
Split `app/Tests/AssKickCoreTests.swift` (~96.5 KB) into 4–5 cohesive files (target ~8–22 KB each; avoid 1–2 KB microfiles) so future tasks don't have to read the entire test monolith at once.

## Hard Constraints
- **Zero behavior change:** move code only, with minimal access-level widening for shared helpers. No drive-by cleanups or refactors.
- Do not delete, rename, weaken, or rewrite any test or assertion (`XCTAssert*` / `#expect`).
- Do not modify `app/Sources/`, `sql/`, `migrations/`, `Makefile`, `app/project.yml`, or the live database.
- Do not scan `tasks/done/`, `migrations/archive/`, `migrations/done/`, or `app/Resources/cities.json`.
- Strictly 1 commit for this task.

## Step 0 — Reconnaissance (do not read all 96 KB into context)
1. Check `app/project.yml`: verify that `app/Tests` is included as a folder rather than an explicit file list. If individual `.swift` files are listed, **stop and report** without editing `project.yml`.
2. Inspect file size and test layout:
   ```bash
   wc -l app/Tests/AssKickCoreTests.swift
   grep -n "func test\|@Test\|class \|struct \|extension " app/Tests/AssKickCoreTests.swift
   ```
3. Record baseline: run `make test` and save the exact count of executed/passing tests (`N`).

## Target Layout in `app/Tests/`
- `CRMTestSupport.swift` *(create only if shared fixtures/helpers exceed ~4–5 KB; otherwise keep them in `AssKickCoreTests.swift`)* — shared helpers, test DB setup, contact fixtures.
- `AssKickCoreTests.swift` — core contact tests, DB init/lifecycle tests, and tests that don't fit the domains below.
- `ContactChannelsTests.swift` — channel strategies, normalization, deep links, `setPrimary`, `promotePrimary`, `+` formatting.
- `SearchAndDeduplicationTests.swift` — FTS5, `SearchNormalizer`, `rebuildFullSearchIndex`, deduplication, and merging.
- `SmartListsAndEventsTests.swift` — smart lists, events, reminders, `.ics` export.

Move rules:
- Move test methods verbatim without altering their bodies.
- If a test spans two domains, place it in the closest match.
- If any resulting file stays over ~30 KB (or ends up under ~4 KB), rebalance along domain boundaries and note why in the report.

## Swift / Test-Runner Details
- Give each new file only the `import` statements it needs.
- Promote `private` helpers needed by sibling files to `internal` (or move them into `CRMTestSupport.swift`). Do not leave `fileprivate` on shared helpers.
- Whether using separate `final class ...Tests: XCTestCase` types (preferred for isolation and navigation) or `extension`s, confirm that the test runner discovers and executes **exactly `N` tests** after the split — zero lost tests.

## Verification (outside sandbox)
```bash
make test && make build && make verify-sign
```
Confirm:
1. Test count matches baseline exactly: `N → N`, 0 failures, no newly skipped tests.
2. `git status` and `git diff --stat`: only files inside `app/Tests/` are added or modified (`app/Sources/`, `sql/`, `migrations/`, `Makefile`, and `app/project.yml` are untouched).
3. Check new file sizes: `ls -lh app/Tests/*.swift`.
4. Create 1 commit: `refactor(tests): split AssKickCoreTests by domain`.

## Report Format
- Baseline vs. post-split test count (`N → N`).
- Table of created/modified files with sizes (bytes and lines).
- List of helpers/types widened from `private` to `internal` (or moved to `CRMTestSupport.swift`).
- Output summary of `make test && make build && make verify-sign`.
- Confirmation that `app/Sources/`, `sql/`, `migrations/`, `Makefile`, and `app/project.yml` were not modified.
