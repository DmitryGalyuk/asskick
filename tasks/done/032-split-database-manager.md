# 032 — Split DatabaseManager.swift (extract Channels and Search) (zero behavior change)

## Goal
Token cost optimisation
Split `app/Sources/Database/DatabaseManager.swift` (~25.8 KB) by extracting the two most frequently edited areas — channels and search — into `DatabaseManager+Channels.swift` and `DatabaseManager+Search.swift`.

## Hard Constraints
- **Zero behavior change:** move code verbatim with minimal access-level adjustments required for cross-file `extension`s.
- **No drive-by changes.** Explicitly DO NOT:
  - deduplicate `is_primary` reset logic in `promoteChannelToPrimary` / `setPrimaryChannel`;
  - alter SQL queries, schema version checks, FTS5 indexing logic, `--db` dev-mode handling, or migrations;
  - change `DatabaseManager.shared` behavior.
- Do not modify `sql/`, `migrations/`, `Makefile`, `app/project.yml`, `app/Tests/`, `app/Sources/Services/`, or the live database.
- Do not scan `tasks/done/`, `migrations/archive/`, `migrations/done/`, or `app/Resources/cities.json`.

## Step 0 — Reconnaissance
1. Confirm `app/project.yml` covers `Sources/Database` via the `Sources` folder (no explicit file list). If individual files are listed, **stop and report** without editing `project.yml`.
2. Inspect sections and methods:
   ```bash
   wc -l app/Sources/Database/DatabaseManager.swift
   grep -n "// MARK:\|class \|struct \|enum \|func " app/Sources/Database/DatabaseManager.swift
   ```

## Target Layout in `app/Sources/Database/`
- `DatabaseManager.swift` — class declaration, stored properties, `init`, DB lifecycle/bootstrap, `--db` dev-mode setup, migrations, and methods not belonging to channels or search.
- `DatabaseManager+Channels.swift` — contact channel queries and mutations (add/update/delete/`setPrimaryChannel`/`promoteChannelToPrimary`, etc.) and channel-only helpers.
- `DatabaseManager+Search.swift` — FTS5 `search_index` queries, rebuild, and search-only helpers.

If either extracted domain turns out smaller than ~3 KB, report its exact size and explain whether keeping it separate or adjusting boundaries makes more sense (do not create pointless microfiles).

## Swift Access-Control Details
- Keep all stored properties and `init` in `DatabaseManager.swift`.
- Widen `private` properties, helpers, or nested types called from sibling extensions to `internal`. Do not use `fileprivate` across files.
- Keep `private(set)` where sibling files only read.
- Preserve all GRDB transaction boundaries (`read`/`write`), throws signatures, and concurrency annotations verbatim.
- Give each new file only the `import` statements it needs.

## Verification (outside sandbox)
```bash
make test && make build && make verify-sign
```
Confirm:
1. All tests pass with exact parity (`86 → 86`, 0 failures, 0 newly skipped).
2. No new compiler warnings (only the 2 pre-existing `#SendableClosureCaptures` warnings in `InspectorStore.swift`).
3. Only `app/Sources/Database/DatabaseManager*.swift` files were created or modified (`sql/`, `migrations/`, `Makefile`, `app/project.yml`, `app/Tests/`, and `app/Sources/Services/` untouched).
4. Record sizes: `ls -lh app/Sources/Database/DatabaseManager*.swift`.

## Report Format
- Table of created/modified files with sizes (bytes and lines).
- Complete list of symbols whose visibility changed (`private` → `internal`, etc.).
- Verification summary of `make test && make build && make verify-sign` (`86 → 86` tests, warning check).
- Explicit confirmation that `promoteChannelToPrimary` / `setPrimaryChannel` logic, SQL queries, migrations, and `--db` handling were untouched.
- Any follow-up bugs/cleanups spotted along the way listed in the report only — do not fix them here.
