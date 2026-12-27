# 021 — Fresh Schema Bootstrap, Archived Migrations, Enum Lookup Tables, Versioned Backups, and Automated Dev/Prod Workflow

## Context
Currently `DatabaseManager.runMigrations()` keeps historical Swift migrations inline (`211` lines across `v1_initial_schema`..`v8_social_handles`), initializes empty databases by executing `sql/schema.sql` inside `v1_initial_schema` and replaying later migrations on top, and relies on `GRDB` `DatabaseMigrator`. Meanwhile:
- `sql/schema.sql` has drifted from migrations (missing `smart_lists`, `coral_orders`, and `coral_order_items`);
- enum domains are duplicated across SQL `CHECK` constraints, comments, `app/Sources/Models/Enums.swift`, and `connectors/crm_db.py`;
- backup filenames carry no schema version tag;
- there is no way to run `AssKick.app` against a local copy of the database (`dev`) without touching production data or triggering background backups/sync;
- `Makefile` `release` signs the wrong `APP_BUNDLE` (`Debug` instead of `Release`), and `make open` only searches `Debug/`.

This task removes `DatabaseMigrator` and all migration history from app code, archives old Swift migrations verbatim as plain text files, introduces a single `schema_migrations` version check, moves all 9 enum domains into lookup tables seeded from `sql/seed.sql`, creates one self-contained SQL migration script for existing DBs, adds the short schema version tag (`-v<N>`) to backup filenames (with updated GFS rotation regex), adds `--db` dev mode with automated `make open` / `make release` workflow, and updates `AGENTS.md`.

## First Step (Inspect Live Working Tree)
Before editing, inspect the actual live files:
1. `app/Sources/Database/DatabaseManager.swift` — record every registered migration ID in order (`v1_initial_schema` ... latest, e.g. `v8_social_handles` or `v9_...`) and any tables/columns added after `v8_social_handles`.
2. `app/Sources/Models/Enums.swift` — record exact active cases, `sortOrder`, and Russian `localizedTitle` values (especially `ContactStage`).
3. `sql/schema.sql`, `connectors/crm_db.py`, `app/Sources/AppLog.swift`, `app/Sources/Services/DatabaseBackupService.swift`, `app/Sources/AssKickApp.swift`, `app/Sources/Views/MainSplitView.swift`, `Makefile`, `app/Tests/DatabaseBackupTests.swift`, `app/Tests/AssKickCoreTests.swift`, `app/Tests/CoralOrderRepositoryTests.swift`, and `AGENTS.md`.

Determine the next migration number `<N>` strictly from the live working tree (e.g. if `v9_...` exists, `<N>=10` -> `v10_enum_lookup_tables`; if `v8_social_handles` is the latest, `<N>=9` -> `v9_enum_lookup_tables`). Use that exact `v<N>_enum_lookup_tables` identifier and short tag `v<N>` consistently across all files created/updated in this task.

## Scope & Implementation Details

### 1. Archive Historical Swift Migrations as Plain Text (`migrations/`)
Create at repo root (outside `app/`, so `XcodeGen` never compiles or bundles it):
- `migrations/archive/<migration_id>.swift.txt` — extract **each** existing migration block from `DatabaseManager.runMigrations()` verbatim as plain text for historical reference only (do not edit logic, do not compile, do not invoke).
- `migrations/pending/` — unapplied one-off SQL migration scripts.
- `migrations/done/` — archive directory for SQL migration scripts after they have been applied to the production DB.
- `migrations/README.md` — concise English explanation of `archive/`, `pending/`, `done/`, and the two-command workflow:
  - `make open`: when `migrations/pending/*.sql` is non-empty (or `DEV=1`), automatically copies prod DB -> `asskick-dev.db`, applies pending scripts via `sqlite3 -bail`, and launches `AssKick [DEV]` without touching prod or killing a running prod window. When `migrations/pending/` is empty, opens the latest build against prod.
  - `make release`: builds and signs `Release/AssKick.app` first, closes running `AssKick`, backs up prod DB (with `PRAGMA quick_check`), applies pending scripts via `sqlite3 -bail`, moves applied scripts to `migrations/done/`, and launches the fresh `Release` app.

### 2. Table-Kind Comments & Complete Schema (`sql/schema.sql`)
Place a metadata comment directly above every `CREATE TABLE` / `CREATE VIRTUAL TABLE` statement:
- `-- @table-kind: meta` — `schema_migrations`.
- `-- @table-kind: enum` — all 9 lookup tables.
- `-- @table-kind: transactional` — `contacts`, `contact_phones`, `merge_suggestions`, `interactions`, `events`, `event_participants`, `reminders`, `smart_lists`, `coral_orders`, `coral_order_items` (plus any newer data tables in the live tree).
- `-- @table-kind: index` — `search_index` (`FTS5`).

Do **not** rebuild live tables solely to embed comments inside `sqlite_master`.

Add the schema version table:
```sql
-- @table-kind: meta
CREATE TABLE IF NOT EXISTS schema_migrations (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    identifier TEXT NOT NULL UNIQUE,
    applied_at INTEGER NOT NULL
);
```

Create all 9 enum lookup tables with a uniform structure:
```sql
-- @table-kind: enum
CREATE TABLE IF NOT EXISTS <table> (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);
```
Tables and FK bindings (`REFERENCES <table>(code) ON UPDATE CASCADE`, preserving `NOT NULL` and `DEFAULT` values from the live tree; keeping numeric `CHECK` constraints on `birth_day` / `birth_month` unchanged):
1. `relationship_levels` -> `contacts.relationship_level`
2. `contact_stages` -> `contacts.stage`
3. `interest_statuses` -> `contacts.interest_product`, `contacts.interest_business`
4. `merge_suggestion_statuses` -> `merge_suggestions.status`
5. `event_types` -> `events.event_type`
6. `event_formats` -> `events.format`
7. `participant_statuses` -> `event_participants.status`
8. `interaction_sources` -> `interactions.source`
9. `interaction_types` -> `interactions.type`

Close existing schema drift by adding exact live definitions (and indexes) for:
- `smart_lists` (`id`, `title`, `icon`, `sql_query`, `sort_order`, `created_at`)
- `coral_orders` and `coral_order_items` (`idx_coral_orders_contact_period`, `idx_coral_orders_member_period`, `idx_coral_orders_period`, `idx_coral_order_items_order_id`)
- Any newer tables/columns present in the live working tree

Keep `PRAGMA journal_mode = WAL;` and `PRAGMA foreign_keys = ON;` at the top of `sql/schema.sql`. Update stale inline comments on `interactions.source` / `interactions.type` to point to their lookup tables instead of outdated enum lists.

### 3. Seed File (`sql/seed.sql`)
Create `sql/seed.sql` (bundled automatically via the existing `app/Resources/sql -> ../../sql` symlink; do not edit `app/project.yml`):
- Lookup/enum rows only — no user data and no starter `smart_lists`.
- Use idempotent inserts: `INSERT INTO <table> (code, title, sort_order, is_active) VALUES (...) ON CONFLICT(code) DO NOTHING;` so local edits to titles/order/active flags stay intact.
- Source exact `code`, `sort_order`, and Russian `title` values from live `app/Sources/Models/Enums.swift`. (Note: live `InteractionSource` includes `linkedin`, and live `InteractionType` has the 4 active cases `message_in`, `message_out`, `meeting`, `note` — verify against the live tree before writing.)
- For `merge_suggestion_statuses` (which has no `localizedTitle` in Swift):
  - `('pending', 'На проверке', 0, 1)`
  - `('merged', 'Объединено', 1, 1)`
  - `('dismissed', 'Отклонено', 2, 1)`

### 4. Standalone SQL Migration (`migrations/pending/v<N>_enum_lookup_tables.sql`)
Write a **self-contained** SQL migration script (embed the `v<N>` seed inserts directly rather than using `.read sql/seed.sql`, so the archived script remains historically accurate even after `sql/seed.sql` evolves). It must be runnable via:
```bash
sqlite3 -bail <db_path> < migrations/pending/v<N>_enum_lookup_tables.sql
```
Requirements:
1. Keep `PRAGMA foreign_keys = OFF;` **outside** `BEGIN TRANSACTION; ... COMMIT;` (otherwise SQLite ignores it inside a transaction).
2. Create the 9 enum lookup tables (`CREATE TABLE IF NOT EXISTS ...`) and seed them idempotently (`ON CONFLICT(code) DO NOTHING`).
3. Create `schema_migrations` (`CREATE TABLE IF NOT EXISTS ...`).
4. Before rebuilding any table, run fail-closed assertions using a temp table (`CREATE TEMP TABLE _mig_check (name TEXT PRIMARY KEY, ok INTEGER NOT NULL CHECK (ok = 1));`) so `sqlite3 -bail` aborts immediately (rolling back the open transaction) if any of the 10 FK columns (`contacts.relationship_level`, `contacts.stage`, `contacts.interest_product`, `contacts.interest_business`, `merge_suggestions.status`, `events.event_type`, `events.format`, `event_participants.status`, `interactions.source`, `interactions.type`) contains a value missing from its lookup table. Emit a diagnostic `SELECT` listing offending `table.column` and values before the failing check — never silently coerce or drop rows.
5. Snapshot pre-migration row counts into a temp table for `contacts`, `contact_phones`, `merge_suggestions`, `interactions`, `events`, `event_participants`, `reminders`, `smart_lists`, `coral_orders`, and `coral_order_items` (skipping any optional table only if absent in the target fixture).
6. Rebuild `contacts`, `merge_suggestions`, `events`, `event_participants`, and `interactions` with explicit column lists preserving `id` and all live columns:
   - `contacts`: preserve `referred_by_contact_id` and all live columns; recreate all 7 indexes (`idx_contacts_tg_username`, `idx_contacts_tg_id`, `idx_contacts_wa_jid`, `idx_contacts_ig_handle`, `idx_contacts_cc_club_id`, `idx_contacts_birthday`, `idx_contacts_stage`) and both triggers (`trg_contacts_normalize_insert`, `trg_contacts_normalize_update`).
   - `merge_suggestions`: preserve `UNIQUE(contact_id_a, contact_id_b)`.
   - `event_participants`: preserve `PRIMARY KEY (event_id, contact_id)` and recreate `idx_event_participants_contact_id`.
   - `interactions`: preserve `external_hash TEXT UNIQUE` and recreate `idx_interactions_contact_id` and `idx_interactions_happened_at`.
   - Update `sqlite_sequence` (`MAX` of previous `seq` and copied `MAX(id)`) for rebuilt `AUTOINCREMENT` tables.
7. Assert all captured row counts match identically via `_mig_check`, and assert `NOT EXISTS (SELECT 1 FROM pragma_foreign_key_check)` via `_mig_check` **before** `COMMIT;`.
8. Populate `schema_migrations`:
   - If `grdb_migrations` exists, copy its identifiers into `schema_migrations` (`INSERT OR IGNORE`) sorted by **numeric version number** parsed from the `v<num>_` prefix (not lexical `identifier` and not implicit `rowid`). Leave `grdb_migrations` untouched as read-only history.
   - Insert `('v<N>_enum_lookup_tables', strftime('%s', 'now'))` last (idempotently with `INSERT OR IGNORE`, and assert `SELECT identifier FROM schema_migrations ORDER BY id DESC LIMIT 1` equals `'v<N>_enum_lookup_tables'`).
9. Drop `_mig_check`, run `COMMIT;`, then `PRAGMA foreign_keys = ON;` and `PRAGMA integrity_check;`.

### 5. Version-Checked, Non-Migrating `DatabaseManager.swift`
- **Remove `DatabaseMigrator` and all historical migrations** from `app/Sources/Database/DatabaseManager.swift`.
- Do **not** add new methods to `AppLog.swift`; use existing `AppLog.error` (for failures/mismatches, with structured context and call site) and `AppLog.info` (which already logs at OSLog `.notice` level).
- Add:
  - `static let expectedSchemaVersion = "v<N>_enum_lookup_tables"`
  - `let databaseURL: URL?` (`nil` for `inMemory()`) and `var isCustomDatabase: Bool` (`true` when `databaseURL` is non-nil and `databaseURL!.standardizedFileURL != Self.defaultDatabaseURL.standardizedFileURL`).
  - `init(dbWriter: any DatabaseWriter, databaseURL: URL? = nil)` so `convenience init(url:)` passes `databaseURL: url` and `inMemory()` passes `nil`.
  - `static func shortVersionTag(for identifier: String) -> String?` — extracts leading `v\d+` token using regex `^(v\d+)(?:_|$)` (e.g. `"v10_enum_lookup_tables"` -> `"v10"`).
  - `static func resolveDatabaseURL(arguments: [String] = CommandLine.arguments, currentDirectoryURL: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)) throws -> URL` — parses `--db <path>` or `--db=<path>`, expands `~` via `NSString.expandingTildeInPath`, resolves relative paths against `currentDirectoryURL`, and throws `DatabaseError.invalidDatabaseArgument` if `--db` is present without a non-empty path (never silently fall back to prod). Returns `defaultDatabaseURL` when `--db` is absent.
  - `static func readSchemaVersion(from fileURL: URL) throws -> String` — opens `fileURL` read-only via `DatabaseQueue`, reads `SELECT identifier FROM schema_migrations ORDER BY id DESC LIMIT 1`, throws `DatabaseError.schemaVersionMismatch` if missing/empty.
  - `DatabaseError.schemaVersionMismatch(actual: String?, expected: String)` and `DatabaseError.invalidDatabaseArgument(String)` with Russian `errorDescription` (for mismatch, state actual vs expected version and instruct the user to close AssKick and run `make release` to back up and apply `migrations/pending/\(expected).sql`).
- Keep `convenience init(url: URL = DatabaseManager.defaultDatabaseURL)` untouched as the default for callers/tests, and use `resolveDatabaseURL()` inside `AssKickApp.init()`.
- Replace `runMigrations()` with `initializeOrVerifySchema()`:
  - Read `sqlite_master` (`hasSchemaMigrations`, `hasGrdbMigrations`, `hasContacts`).
  - **Fresh DB (`!hasSchemaMigrations && !hasGrdbMigrations && !hasContacts`):** inside a single `dbWriter.write` transaction, execute `loadExecutableSQL(named: "schema")` (stripping `PRAGMA JOURNAL_MODE` lines), execute `SQLResourceLoader.loadSQL(named: "seed")`, and insert `(Self.expectedSchemaVersion, Int64(Date().timeIntervalSince1970))` into `schema_migrations`.
  - **Existing DB:** if `!hasSchemaMigrations`, log `AppLog.error` (`category: .db`, with call site) and throw `.schemaVersionMismatch(actual: hasGrdbMigrations ? "grdb_migrations (legacy)" : nil, expected: Self.expectedSchemaVersion)`. Otherwise query `SELECT identifier FROM schema_migrations ORDER BY id DESC LIMIT 1`; if missing or `!= Self.expectedSchemaVersion`, log `AppLog.error` (`category: .db`, with call site) and throw `.schemaVersionMismatch(actual: actual, expected: Self.expectedSchemaVersion)`. Never auto-migrate and never wipe data.

### 6. `--db` Dev Mode & `XCTest` Isolation (`AssKickApp.swift`, `MainSplitView.swift`)
- In `app/Sources/AssKickApp.swift`:
  - Detect unit-test host runs via `let isUnitTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil`.
  - When `isUnitTest`, initialize `try DatabaseManager.inMemory()` and pass it into `CRMStore(databaseManager:)` so `make test` never opens, modifies, or alerts on the live DB.
  - On normal launches, resolve `let dbURL = try DatabaseManager.resolveDatabaseURL()` and initialize `try DatabaseManager(url: dbURL)` inside `do { ... } catch`, passing it into `CRMStore(databaseManager:)` (never touching `DatabaseManager.shared`).
  - If `databaseManager.isCustomDatabase`, log `AppLog.info("Launching in custom/dev database mode: file=\(dbURL.lastPathComponent)", category: .db)` (filename only — no full user path/PII).
  - On `DatabaseError` / init failure in normal launch, show a Russian `NSAlert` (`title: "База данных требует обновления"` for `.schemaVersionMismatch`, `"Не удалось открыть базу данных"` otherwise, informative text from `error.localizedDescription`, button `"Выйти"`), call `alert.runModal()`, then `exit(1)`.
  - Pass `isDevMode: databaseManager.isCustomDatabase` and `disableBackgroundTasks: databaseManager.isCustomDatabase || isUnitTest` into `MainSplitView`.
  - In `CommandMenu("Database")`, when `isDevMode` is true, show a disabled status item `"Mode: DEV (background tasks disabled)"` and disable `"Back Up Now"` and `"Choose Backup Folder…"` so a dev session never writes to the prod backup folder or updates shared `UserDefaults`.
- In `app/Sources/Views/MainSplitView.swift`:
  - Add `let isDevMode: Bool` and `let disableBackgroundTasks: Bool` parameters (defaulting to `false`).
  - Inside the scheduler `.task`, skip `taskManager.startScheduler { ... }` when `disableBackgroundTasks` is true (prevents auto-backup, auto Coral sync, and `backups.lastAutoBackupAt` writes in both dev mode and `XCTest`).
  - Add `.navigationTitle(isDevMode ? "AssKick [DEV]" : "AssKick")` on the root `NavigationSplitView` so dev and prod windows are unmistakable side by side.

### 7. Automated Makefile Workflow (`make open` and `make release`)
Keep the user's daily workflow down to two commands — **`make open`** and **`make release`** (no manual `sqlite3` commands or separate dev targets required):
- Add variables:
  ```makefile
  PROD_DB_PATH       ?= $(HOME)/Library/Application Support/AssKick/asskick.db
  DEV_DB_PATH        ?= $(HOME)/Library/Application Support/AssKick/asskick-dev.db
  BACKUP_DIR         ?= $(HOME)/Library/Application Support/AssKick/Backups
  RELEASE_APP_BUNDLE := $(APP_DIR)/$(DERIVED_DATA)/Build/Products/Release/AssKick.app
  ```
- Fix existing `release` signing bug: pass `APP_BUNDLE="$(RELEASE_APP_BUNDLE)"` to `$(MAKE) sign` and `$(MAKE) verify-sign` (do NOT sign `Debug/AssKick.app` during `make release`).
- Helper for pending migrations: list `migrations/pending/*.sql` sorted by numeric `v<N>` prefix using `python3` (do **not** rely on GNU `sort -V`, which is unavailable in macOS BSD `sort`). Return empty list cleanly if `migrations/pending/` does not exist or has no `.sql` files.
- Helper for quoting paths safely in shell and SQLite `.backup '...'` (paths under `Application Support` contain spaces; escape single quotes inside SQLite dot-command strings).
- **`make open`:**
  - Pick the newest existing `.app` between `Debug/AssKick.app` and `Release/AssKick.app` by comparing the executable mtime (`Contents/MacOS/AssKick`, e.g. via `stat -f %m`), failing clearly if neither exists.
  - Check if `migrations/pending/*.sql` is non-empty OR `DEV=1` is passed:
    - **DEV branch:**
      - Do NOT kill the running production `AssKick` process and do NOT modify `PROD_DB_PATH`.
      - Verify `PROD_DB_PATH` exists (if it does not exist yet, print a clear message and fail rather than launching silently against a blank dev DB — or wait: if no prod DB exists, fall through to normal launch so first-ever bootstrap works).
      - Verify canonicalized `PROD_DB_PATH` != `DEV_DB_PATH` (abort if equal).
      - `mkdir -p` parent directory of `DEV_DB_PATH`; remove stale `DEV_DB_PATH`, `-wal`, and `-shm`.
      - Create a fresh consistent snapshot: `sqlite3 "$(PROD_DB_PATH)" ".backup '...'"`.
      - If `migrations/pending/*.sql` is non-empty, apply every pending script in numeric order via `sqlite3 -bail "$(DEV_DB_PATH)" < "$$script"` (abort on error without modifying `PROD_DB_PATH` or moving files).
      - Print a clear message announcing DEV mode (listing applied scripts, if any) and launch with `open -n "$$APP" --args --db "$(DEV_DB_PATH)"`.
    - **PROD branch** (`migrations/pending/` empty and `DEV` unset):
      - Keep existing behavior: `pkill -x "$$EXEC" 2>/dev/null || true`, print launch path, and `open "$$APP"`.
- **`make release`:**
  1. Run `gen`, build `Release`, sign `$(RELEASE_APP_BUNDLE)` with `APP_BUNDLE="$(RELEASE_APP_BUNDLE)"`, and verify via `$(MAKE) verify-sign APP_BUNDLE="$(RELEASE_APP_BUNDLE)"` **before** touching `PROD_DB_PATH`.
  2. Close running `AssKick` (`pkill -x "$$EXEC" 2>/dev/null || true`, sleep briefly if needed so SQLite releases WAL handles).
  3. If `migrations/pending/*.sql` is non-empty:
     - If `PROD_DB_PATH` exists:
       - `mkdir -p "$(BACKUP_DIR)"` and take a backup named `asskick-YYYY-MM-DD_HHMMSS-pre-release.sqlite` via `sqlite3 ... ".backup ..."`. (The `-pre-release` suffix keeps it untouched by GFS rotation.)
       - Run `PRAGMA quick_check;` on the backup file and abort unless the output is `ok`.
       - Apply every pending script in numeric order via `sqlite3 -bail "$(PROD_DB_PATH)" < "$$script"` (abort on error without moving any file to `migrations/done/`).
       - On success, `mkdir -p migrations/done` and move all applied scripts from `migrations/pending/` to `migrations/done/`.
     - If `PROD_DB_PATH` does not exist yet: print a notice and leave `migrations/pending/` untouched (the app will bootstrap fresh from `sql/schema.sql` + `sql/seed.sql`).
  4. Launch `$(RELEASE_APP_BUNDLE)` via `open`.
- Update `help` output in `Makefile` to briefly document `DEV=1` on `make open` and the safe backup+migrate step in `make release`.

### 8. Short Schema Version in Backup Filenames & Rotation Regex (`DatabaseBackupService.swift`)
- Filename format:
  - Automatic: `asskick-YYYY-MM-DD_HHMMSS-v<N>.sqlite` (e.g. `asskick-2026-12-27_162300-v10.sqlite`).
  - Manual: `asskick-YYYY-MM-DD_HHMMSS-v<N>-manual.sqlite`.
  - Collision: `asskick-YYYY-MM-DD_HHMMSS-v<N>-2.sqlite` (and `-manual-2.sqlite`).
- Add injectable `schemaVersionReader: @Sendable (URL) throws -> String` parameter to `DatabaseBackupService.init` with default closure calling `DatabaseManager.readSchemaVersion(from:)` and extracting `DatabaseManager.shortVersionTag(for:)`. Call it on the verified `localFile` snapshot right after `integrityChecker` passes so the filename tag always reflects the actual snapshot contents (if reading/parsing fails, log via `AppLog.error` under `category: .backup` and fail with `.snapshotCreationFailed(code: "SCHEMA_VERSION_UNREADABLE")`).
- Update `backupFileStem(for:schemaVersionTag:calendar:timeZone:)` to return `"asskick-\(formatter.string(from: date))-\(schemaVersionTag)"`.
- Update `DatabaseBackupRotation.autoBackupRegex` to:
  ```swift
  #"^asskick-(\d{4})-(\d{2})-(\d{2})_(\d{2})(\d{2})(\d{2})(?:-v\d+)?\.sqlite$"#
  ```
  Preserves `match.numberOfRanges == 7` and capture indexes `1...6`, rotates both legacy unversioned auto backups and new `-v<N>` auto backups, and continues rejecting `-manual`, `-pre-release`, `-2`, hidden files, invalid dates/times, and malformed version tags (`-v`, `-v10_extra`, `-10`).

### 9. Dynamic Enum Loading in `connectors/crm_db.py`
- Remove hardcoded `VALID_REL_LEVELS`, `VALID_STAGES`, and `VALID_INTERESTS`.
- In `CRMDatabase.__init__`, query all rows (not only `is_active = 1`, so retired codes on existing records remain valid) from the lookup tables into instance sets (`valid_rel_levels`, `valid_stages`, `valid_interests`, `valid_participant_statuses`, `valid_interaction_sources`, `valid_interaction_types`).
- Validate `upsert_contact` inputs against `valid_rel_levels`, `valid_stages`, and `valid_interests` (falling back to the default code).
- Validate `source`, `interaction_type`, and `status` in `add_interaction` and `upsert_event_participant` against the loaded sets, raising `ValueError` with the offending code on mismatch.

### 10. Update `AGENTS.md`
Apply these exact rule updates in `AGENTS.md`:
1. In **Architecture & Tech Stack -> Single Source of Truth**: include `sql/seed.sql` and note that `migrations/` holds archived/pending/applied SQL scripts (not compiled into the app).
2. In **2. Coding Conventions -> Language**: move `tasks/` to the **English** sentence (`All code, identifiers, SQL schemas, logs, code comments, and tasks/ files MUST be strictly in English. All UI labels, alerts, and docs/ files MUST be in Russian.`).
3. Replace **2. Coding Conventions -> Database Safety** with:
   > - **Database Safety & Schema Versioning:** Never destroy user data and never add `GRDB` `DatabaseMigrator` or runtime migrations back into app code. Whenever changing database structure (`sql/schema.sql`) or seed/lookup data (`sql/seed.sql`), you MUST: (1) update `sql/schema.sql` and/or `sql/seed.sql`, (2) create a standalone, self-contained SQL migration script in `migrations/pending/v<N>_<slug>.sql` (with `PRAGMA foreign_keys = OFF;` outside `BEGIN...COMMIT` when rebuilding tables, pre-checks, row-count assertions, `pragma_foreign_key_check`, and `INSERT` of `('v<N>_<slug>', strftime('%s','now'))` into `schema_migrations`), and (3) bump `DatabaseManager.expectedSchemaVersion` to the exact same `v<N>_<slug>` identifier. Validate pending migrations via `make open` (auto-DEV mode) before applying them to prod via `make release`. Never modify or delete files under `migrations/archive/` or `migrations/done/`.
4. In **3. Agent Workflow**: replace `## Отчёт о выполнении` with `## Completion Report`.

### 11. Tests & Verification
- **Remove** obsolete historical migration tests from `app/Tests/AssKickCoreTests.swift` (`testSocialHandleMigrationAddsColumnsAndPreservesLegacyContactsInMemory`, `testSmartListsMigrationAndUpgradePreservesData`, `testOffersMigrationPreservesContactsAndInteractions`).
- In `app/Tests/CoralOrderRepositoryTests.swift`, keep the current schema assertions in `testCoralOrdersMigrationAndUpgradePreserveContacts` (rename it to `testCoralOrdersSchemaColumnsAndIndexes`).
- **Add** in `app/Tests/AssKickCoreTests.swift`:
  1. `testFreshBootstrapCreatesSchemaSeedsEnumsAndRecordsVersion` — asserts all expected tables exist (including `schema_migrations`, all 9 enum tables, `smart_lists`, `coral_orders`, `coral_order_items`), zero inline `CHECK (... IN (...))` enum constraints remain on the 5 transactional tables, and `schema_migrations` contains `expectedSchemaVersion`.
  2. `testSwiftEnumsMatchSeededLookupTables` — asserts `Set(Enum.allCases.map(\.rawValue))` equals the `code` set in each of the 9 lookup tables.
  3. `testShortVersionTagExtraction` — asserts `v10_enum_lookup_tables` -> `"v10"`, `v9_foo` -> `"v9"`, `v100` -> `"v100"`, invalid strings -> `nil`.
  4. `testResolveDatabaseURLSupportsDbFlagAndRejectsMissingValue` — covers default fallback, `--db /tmp/dev.db`, `--db=/tmp/dev.db`, relative path resolution, `~` expansion, missing/empty value throwing `.invalidDatabaseArgument`, and `isCustomDatabase` being `true` for a dev URL and `false` for `defaultDatabaseURL` / `inMemory()`.
  5. `testExistingDatabaseVersionMismatchThrowsWithoutModifyingData` — creates a temp DB with legacy `grdb_migrations` only and another with an outdated/future `schema_migrations.identifier`, opens `DatabaseManager(url:)`, asserts `.schemaVersionMismatch` is thrown and existing rows remain intact.
- **Update** `app/Tests/DatabaseBackupTests.swift`:
  - Update `testStrictFilenameParsingRejectsManualHiddenCollisionAndInvalidDates` to accept `asskick-2026-12-27_162300-v10.sqlite` and legacy `asskick-2026-12-22_143005.sqlite`, and reject `-v10-manual.sqlite`, `-pre-release.sqlite`, `-v10-2.sqlite`, `-v10-manual-2.sqlite`, `.asskick-2026-12-27_162300-v10.sqlite`, `asskick-2026-12-27_162300-v.sqlite`, `asskick-2026-12-27_162300-v10_extra.sqlite`, `asskick-2026-12-27_162300-10.sqlite`, and invalid dates with `-v10`.
  - Add GFS rotation coverage mixing legacy unversioned and `-v9` / `-v10` filenames (plus `-pre-release.sqlite` never deleted).
  - Update `testVacuumIntoCreatesSelfContainedVerifiedSnapshotFromWALDatabase` and `testManualBackupDoesNotRotateOrUpdateLastAutoBackupDate` to assert exact `-v<N>.sqlite`, `-v<N>-manual.sqlite`, and `-v<N>-manual-2.sqlite` naming (where `v<N>` matches `DatabaseManager.shortVersionTag(for: DatabaseManager.expectedSchemaVersion)`).
- **Standalone migration & parity check (run in `/tmp`, never touching live DB):**
  1. Bootstrap temp DB A from `sql/schema.sql` + `sql/seed.sql` + `schema_migrations` row for `v<N>_enum_lookup_tables`.
  2. Build temp DB B from the pre-enum schema fixture (inline `CHECK` constraints, `grdb_migrations` with `v1`..`v<N-1>`, sample rows across all tables including self-referencing `referred_by_contact_id`, `smart_lists`, `coral_orders`, `coral_order_items`), run `sqlite3 -bail B.db < migrations/pending/v<N>_enum_lookup_tables.sql`, verify:
     - exact row counts preserved,
     - triggers (`trg_contacts_normalize_*`) and indexes intact,
     - `schema_migrations` ordered with `v<N>_enum_lookup_tables` last (`ORDER BY id DESC LIMIT 1`),
     - `ON UPDATE CASCADE` updates referencing rows and unknown enum values fail with FK error,
     - sorted table names and column sets (excluding `grdb_migrations` and `search_index_*` shadow tables) match temp DB A identically.
  3. Build temp DB C containing an unseeded enum value (e.g. invalid `interactions.type` or `contacts.stage`), run `sqlite3 -bail C.db < migrations/pending/v<N>_enum_lookup_tables.sql`, verify non-zero exit code and unchanged rows.
- **Makefile check (syntax + dry test with overridden paths in `/tmp`, never running `make release` against prod):**
  - Run `make -n open` / `make -n release` and test the `DEV_DB_PATH` snapshot/migration shell snippet against temp `PROD_DB_PATH` / `DEV_DB_PATH` / `BACKUP_DIR` paths in `/tmp`, confirming spaces in paths work cleanly and `migrations/pending/` stays untouched on error.
- **Python check:** `python3 -m py_compile connectors/crm_db.py` plus a temp-DB smoke test confirming `CRMDatabase` loads all 6 sets dynamically, accepts valid rows across `upsert_contact`, `add_interaction`, and `upsert_event_participant`, and raises `ValueError` on an unknown `interaction_type`.

## Out of Scope / Constraints
- Do **not** migrate `reminders.source` (no Swift enum for it yet).
- Do **not** modify `Enums.swift` cases or refactor Swift UI pickers/filters to query lookup tables dynamically.
- Do **not** modify `app/Sources/AppLog.swift`, `app/project.yml`, Keychain items, signing certificates, or unrelated `Makefile` targets (`icons`, `cert`, `logs`, `creds-*`, `clean`, `build`, `test`, `run`).
- Do **not** modify `~/Library/Application Support/AssKick/asskick.db` and do **not** execute `make release` or run `migrations/pending/v<N>_enum_lookup_tables.sql` against the live DB — leave the script in `migrations/pending/` for the user to verify with `make open` and apply with `make release`.
- Follow signing (`make sign` / `make verify-sign`, never `--sign -`) and logging (`AppLog`, no PII/secrets/full user paths) rules from `AGENTS.md`.

## Verification & Acceptance Criteria
1. All historical Swift migrations are archived verbatim in `migrations/archive/*.swift.txt`, and `migrations/README.md` exists.
2. `sql/schema.sql` has `-- @table-kind:` comments (`meta`, `enum`, `transactional`, `index`), `schema_migrations`, all 9 enum tables with `REFERENCES ... ON UPDATE CASCADE`, `smart_lists`, `coral_orders`, and `coral_order_items`. `sql/seed.sql` is idempotent and enum-only.
3. `DatabaseManager.swift` has zero `DatabaseMigrator` usage and zero historical migrations — only fresh bootstrap, `--db` URL resolution, and `schema_migrations` version check against `expectedSchemaVersion`.
4. `AssKickApp.swift` / `MainSplitView.swift` isolate `XCTest` on in-memory DB with scheduler disabled, show a Russian `NSAlert` + clean exit on schema mismatch or invalid `--db`, and support `--db` DEV mode with `AssKick [DEV]` window title, disabled scheduler, and disabled backup mutations.
5. `Makefile` fixes `release` signing to target `Release/AssKick.app`, updates `make open` to pick the newest build and auto-run DEV mode when `migrations/pending/*.sql` is non-empty (or `DEV=1`), and updates `make release` to build -> sign -> verify -> close app -> backup + `quick_check` -> migrate -> move to `migrations/done/` -> launch.
6. `migrations/pending/v<N>_enum_lookup_tables.sql` passes all `/tmp` fixture, rollback-on-unknown-value, FK cascade, and schema-parity checks.
7. Backups produce `asskick-YYYY-MM-DD_HHMMSS-v<N>.sqlite` (and `-v<N>-manual.sqlite`); `autoBackupRegex` rotates both legacy and versioned auto backups while preserving `-manual` and `-pre-release`.
8. `connectors/crm_db.py` has no hardcoded `VALID_*` sets; `py_compile` and smoke test pass.
9. `AGENTS.md` includes the schema/seed migration versioning rule (referencing `make open` / `make release`) and English `tasks/` convention.
10. `make test`, `make build`, and `make verify-sign` pass (`Authority=AssKick Local Code Signing`, no `Signature=adhoc`).
11. Fill out `## Completion Report` with exact migration identifier `<N>`, archived files, test results, and any discrepancies found in the live repo.

