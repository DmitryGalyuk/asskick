# AGENTS.md — AssKick Project Rules & Guardrails

## 1. Architecture & Stack
- **Product:** AssKick — native macOS personal CRM & daily touch-rhythm tracker (Swift + SwiftUI, macOS 14+, Swift 5.9, no WebView).
- **Project Generation:** Managed via `XcodeGen` (`app/project.yml`). Never edit `app/AssKick.xcodeproj` manually; run `make gen` after adding/removing files.
- **Database:** Local SQLite 3 at `~/Library/Application Support/AssKick/asskick.db` (`WAL` mode + `FTS5`), accessed in Swift via `GRDB.swift` (`from: "6.29.0"`). App Sandbox is intentionally disabled.
- **SQL & Schema Reality:**
  - `sql/schema.sql` holds the complete current database schema (`meta`, 9 `enum` lookup tables, `transactional`, and `index` tables) with `-- @table-kind:` annotations; `sql/seed.sql` holds idempotent enum lookup rows only (`ON CONFLICT(code) DO NOTHING`).
  - `migrations/` lives outside `app/` (never compiled or bundled): `archive/` holds historical Swift migrations verbatim, `pending/` holds unapplied standalone SQL migrations, and `done/` holds applied migrations.
  - `sql/find_matches.sql` is the shared duplicate detection query used by both Swift and Python (`app/Resources/sql` is a symlink to `../../sql`).
- **External Connectors:** Standalone Python 3.12+ scripts in `connectors/` writing directly to `asskick.db` (never embedded in `.app`): `crm_db.py`, `import_excel.py`, `backfill_coral_orders.py`, `build_cities.py`.
- **AI Scope:** Local LLM (`fm` / Ollama) is strictly for unstructured text tasks, never for generating SQL queries.

## 2. Repository Map (read selectively)
- **App Entry & Logging:**
  - `app/Sources/AssKickApp.swift` (79 L) — root `@main`, shared service instances, `Database` menu.
  - `app/Sources/AppLog.swift` (65 L) — `OSLog` wrapper (`subsystem: com.galyuk.asskick.app`), categories: `.app` (`"AppLog"`), `.db`, `.backup`, `.tasks`, `.sync`.
- **Database & Backups:**
  - `app/Sources/Database/DatabaseManager.swift` — fresh schema bootstrap (`schema.sql` + `seed.sql`), `--db` URL resolution, `schema_migrations` version check (`expectedSchemaVersion`), FTS5 sync, write helpers.
  - `app/Sources/Services/DatabaseBackupService.swift` (867 L) — `DatabaseBackupRotation` GFS `7d/5w/5m` (L73–284), `DatabaseBackupService` `VACUUM INTO` + `PRAGMA quick_check` + atomic commit + `UserDefaults` bookmark (`backups.folderBookmark`, `backups.folderPath`, `backups.lastAutoBackupAt`).
  - `app/Sources/Services/BackgroundTaskManager.swift` (237 L) — serialized priority queue & scheduler (`database.autoBackup` > `coral.ordersSync`, `requiresSuccessOf`).
- **Coral Club Integration (see `docs/coral-auth.md`, `docs/coral-orders-schema.md`):**
  - `CoralSession.swift` (620 L) — `CoralConfig`, `KeychainCoralCredentialsStore`, `CoralSession` actor.
  - `CoralOrdersClient.swift` (193 L), `CoralOrderRepository.swift` (487 L, also defines `ErrorNotifier`/`BackupNotifier`), `CoralOrdersSyncService.swift` (349 L).
- **Core CRM & Helpers (`app/Sources/Services/`):**
  - `CRMStore.swift` (1028 L) — `CRMStore` (L22–844), `InspectorStore` (L850–1006).
  - `DeduplicationService.swift` (409 L), `SmartListSQLService.swift` (397 L), `DemoDataService.swift` (304 L), `Normalization.swift` (267 L), `SearchNormalizer.swift` (172 L), `CalendarExportService.swift` (113 L), `UNUserNotificationCenterErrorNotifier.swift` (194 L).
  - `CountryCatalog.swift` (719 L), `CityCatalog.swift` (306 L, loads `app/Resources/cities.json`).
  - `TransferableContactID.swift` (17 L) — `Int64: @retroactive Transferable` for drag-and-drop (do not delete).
- **Models:** `app/Sources/Models/*.swift` (small, 43–217 L each).
- **Views (`app/Sources/Views/`):**
  - `ContactsTableView.swift` (1424 L), `ContactInspectorView.swift` (1387 L) — **large**, inspect only target sections/ranges via grep.
  - `CoralOrdersSection.swift` (485 L), `MainSplitView.swift` (467 L), `NewContactSheet.swift` (278 L), `SmartListEditorSheet.swift` (251 L), `NewEventSheet.swift` (139 L).
- **Tests (`app/Tests/`):** `AssKickCoreTests.swift` (1251 L), `CoralSessionTests.swift` (616 L), `DatabaseBackupTests.swift` (551 L), `CoralOrderRepositoryTests.swift` (317 L), `CoralOrdersSyncTests.swift` (298 L).
- **Docs & Specs:** `docs/DECISIONS.md` (ADRs), `docs/coral-auth.md`, `docs/coral-orders-schema.md`, `tasks/` (specs kept for reference and cross-platform ports).

## 3. Build, Test, Sign & Keychain Rules
- Always use `Makefile` targets:
  - `make gen` — regenerate `app/AssKick.xcodeproj`.
  - `make test` — generate project and run unit tests.
  - `make build` — generate, build Debug, and sign via `make sign CONFIG=Debug`.
  - `make release` — generate, build Release, sign & verify `Release/AssKick.app`, close app, back up prod DB (`-pre-release.sqlite` + `quick_check`), apply `migrations/pending/*.sql`, archive them to `migrations/done/`, and launch.
  - `make open` — launch newest build (`Debug`/`Release`); auto-runs DEV mode (`--db asskick-dev.db`, background tasks disabled) when `migrations/pending/*.sql` is non-empty or `DEV=1` is passed.
  - `make verify-sign` (or `make verify-sign CONFIG=Release`) — verify signature shows `Authority=AssKick Local Code Signing` and NO `Signature=adhoc`.
  - `make logs` / `make logs-stream` — inspect `OSLog` (`ARGS="--last 10m" CAT=backup`).
- Always sign built `.app` bundles with `make sign` (never `--sign -` / ad-hoc) — Keychain ACLs and folder permissions rely on the stable certificate identity and `com.galyuk.asskick.app`.
- Never run `make cert` or modify certificates/Keychain trust settings automatically. If `make sign` fails due to a missing/untrusted cert, stop and ask the user to run `make cert` manually.
- Use classic macOS Keychain (`login.keychain-db`, `kSecClassGenericPassword`), NOT Data Protection Keychain (`kSecUseDataProtectionKeychain`).
- Do NOT enable App Sandbox (`com.apple.security.app-sandbox`), do NOT add `com.apple.developer.*` entitlements, and do NOT move `asskick.db`.
- Never commit certificates, `.p12`, `.pem`, `.key`, `.har`, credentials, or `prep_*.json`.

## 4. Logging & macOS Notifications
- Use `AppLog` (`OSLog`) with `privacy: .public` — never raw `print()` for runtime logging.
- Strictly NEVER log or include in notifications: passwords, logins, cookies (`PHPSESSID`), Bearer JWTs, `applicationToken`, API keys, auth headers, full HTTP payloads, or PII (names, phones, emails, addresses). Reference records by numeric IDs only (`memberId`, `orderId`, `contactId`).
- Log levels: `debug` (verbose), `info` (maps to OSLog `.notice` for persistent lifecycle events), `warning` (recoverable fallbacks/retries), `error` (failures with operation name, IDs, call site, sanitized error/stderr).
- **macOS Notification Policy (`UNUserNotificationCenter`):**
  - **Success (temporary):** Show transient notifications only for significant completed operations (e.g., orders sync, database backup) — silent (`sound: nil`), `interruptionLevel: .active`, auto-removed from Notification Center after ~6 s via `removeDeliveredNotifications`.
  - **Errors & failures (persistent):** Show persistent notifications for actionable errors, failed background tasks, and fatal/unhandled failures (where safe to post — never from a POSIX signal handler) — `sound: .default`, `interruptionLevel: .timeSensitive`, no auto-dismissal so they remain until dismissed. *(Note: actual Banner vs Alert style is also controlled by the user in macOS System Settings → Notifications.)*
  - **Do NOT notify** on minor/routine actions (saving a contact, editing fields, adding notes/interactions, toggling reminders), transient retries that succeed, expected cancellations, or unavailable-period `404` responses.
  - Keep notifications behind injectable protocols (`ErrorNotifier` / `BackupNotifier`), guarded so `UNUserNotificationCenter.current()` never runs in unit tests or headless runs. Throttle repeated identical errors (e.g., 20 min cooldown), while allowing explicit manual actions to report immediately.
  - Lock-screen-safe error format: title `AssKick — <area/task> failed`, body `<short error/code>. Check logs (category: <category>).`

## 5. Coding & Language Conventions
- **Code, identifiers, SQL, logs, comments, and `tasks/` files:** strictly **English**.
- **Docs (`docs/`):** **Russian**.
- **UI labels & alerts:** existing `Views/` and runtime error alerts are in **Russian**; new/updated `Database` menu actions in `AssKickApp.swift` use **English**. Follow the surrounding file/screen convention unless the task specifies otherwise.
- **Database Safety & Schema Versioning:** Never destroy user data and never add `GRDB` `DatabaseMigrator` or runtime migrations back into app code. Whenever changing database structure (`sql/schema.sql`) or seed/lookup data (`sql/seed.sql`), you MUST: (1) update `sql/schema.sql` and/or `sql/seed.sql`, (2) create a standalone, self-contained SQL migration script in `migrations/pending/v<N>_<slug>.sql` (with `PRAGMA foreign_keys = OFF;` outside `BEGIN...COMMIT` when rebuilding tables, pre-checks, row-count assertions, `pragma_foreign_key_check`, and `INSERT` of `('v<N>_<slug>', strftime('%s','now'))` into `schema_migrations`), and (3) bump `DatabaseManager.expectedSchemaVersion` to the exact same `v<N>_<slug>` identifier. Validate pending migrations via `make open` (auto-DEV mode) before applying them to prod via `make release`. Never modify or delete files under `migrations/archive/` or `migrations/done/`.
- **Dependencies:** no new external SPM packages without explicit approval.

## 6. Agent Workflow & Context Economy
- Work strictly within the assigned task scope and respect `docs/DECISIONS.md`.
- **Save context:** use grep/search and targeted line ranges instead of reading large files (`ContactsTableView.swift`, `ContactInspectorView.swift`, `CRMStore.swift`, `DatabaseBackupService.swift`, `AssKickCoreTests.swift`, `CountryCatalog.swift`) in full unless the change genuinely spans the whole file.
- Verify changes with `make test` (and `make build` + `make verify-sign` when touching app/build/signing/UI code).
- **Do NOT append execution reports into `tasks/*.md` files.** Keep task files clean as reusable specs and return a concise summary in chat only.
