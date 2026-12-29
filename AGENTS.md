# AGENTS.md — AssKick Project Rules & Guardrails

## 1. Architecture & Stack
- **Product:** AssKick — native macOS personal CRM & daily touch-rhythm tracker (Swift 5.9, SwiftUI, macOS 14+, no WebView). App Sandbox is intentionally disabled.
- **Project Generation:** Managed via `XcodeGen` (`app/project.yml`). Never edit `app/AssKick.xcodeproj` manually; run `make gen` after adding or removing files.
- **Database:** Local SQLite 3 at `~/Library/Application Support/AssKick/asskick.db` (`WAL` mode + `FTS5`), accessed in Swift via `GRDB.swift` (`from: "6.29.0"`).
- **SQL & Schema Layout:**
  - `sql/schema.sql` holds the complete current schema (`meta`, 9 `enum` lookup tables, `transactional`, and `index` tables) with `-- @table-kind:` annotations.
  - `sql/seed.sql` holds idempotent enum lookup rows only (`ON CONFLICT(code) DO NOTHING`).
  - `sql/find_matches.sql` is the shared duplicate detection query used by Swift (`app/Resources/sql` is a symlink to `../../sql`).
  - `migrations/` lives outside `app/` (never compiled or bundled): `archive/` holds old Swift migrations, `pending/` holds unapplied SQL migrations, and `done/` holds applied migrations.
- **External Scripts & AI Scope:** Standalone utility `scripts/build_cities.py` (Python 3.12+); Coral Club reference is frozen at `docs/reference/backfill_coral_orders.py`. Local LLM (`fm` / Ollama) is strictly for unstructured text tasks, never for generating SQL.

## 2. Repository Map
*(Paths below are relative to `app/` unless noted.)*

- **Entry & Logging (`Sources/`):**
  - `AssKickApp.swift` — root `@main`, shared services, `Database` menu.
  - `AppLog.swift` — `OSLog` wrapper (`subsystem: com.galyuk.asskick.app`), categories: `.app` (`"AppLog"`), `.db`, `.backup`, `.tasks`, `.sync`.
- **Database (`Sources/Database/`):**
  - `DatabaseManager.swift` — fresh schema bootstrap (`schema.sql` + `seed.sql`), `--db` URL resolution, `schema_migrations` version check (`expectedSchemaVersion`), write helpers.
  - `DatabaseManager+Channels.swift` — contact channel queries and mutations.
  - `DatabaseManager+Search.swift` — FTS5 `search_index` queries and rebuild helpers.
- **Backups & Scheduler (`Sources/Services/`):**
  - `DatabaseBackupService.swift` *(large — inspect selectively)* — `DatabaseBackupRotation` (GFS `7d/5w/5m`), `VACUUM INTO`, `PRAGMA quick_check`, atomic commit, and `UserDefaults` bookmark keys (`backups.folderBookmark`, `backups.folderPath`, `backups.lastAutoBackupAt`).
  - `BackgroundTaskManager.swift` — serialized priority queue and scheduler (`database.autoBackup` before `coral.ordersSync`, `requiresSuccessOf`).
- **Coral Club Integration (`Sources/Services/`; see `docs/coral-auth.md`, `docs/coral-orders-schema.md`):**
  - `CoralSession.swift` — `CoralConfig`, `KeychainCoralCredentialsStore`, `CoralSession` actor.
  - `CoralOrdersClient.swift` — HTTP client.
  - `CoralOrderRepository.swift` — order persistence; also defines `ErrorNotifier` and `BackupNotifier`.
  - `CoralOrdersSyncService.swift` — sync orchestration.
- **Core CRM & Helpers (`Sources/Services/`):**
  - `CRMStore.swift` — main store state, observation, selection, refresh helpers, `rebuildFullSearchIndex`.
  - `CRMStore+Contacts.swift` — contact updates and channel operations.
  - `CRMStore+EventsAndReminders.swift` — interactions, reminders, `.ics` export, events, participants.
  - `CRMStore+MergeAndSmartLists.swift` — duplicate merging, smart lists, demo data.
  - `InspectorStore.swift` — inspector state and async contact detail loading.
  - `ContactChannelStrategy.swift` — protocol, input/command/error models, `ChannelValidation`, default extension.
  - `ContactChannelStrategies+BuiltIn.swift` — built-in channel strategy implementations.
  - `ContactChannelRegistry.swift` — `ChannelRegistryDetection` and `ContactChannelRegistry`.
  - `DeduplicationService.swift`, `SmartListSQLService.swift`, `DemoDataService.swift`, `Normalization.swift`, `SearchNormalizer.swift`, `CalendarExportService.swift`, `UNUserNotificationCenterErrorNotifier.swift`.
  - `CountryCatalog.swift` *(large — inspect selectively)*, `CityCatalog.swift` (loads `app/Resources/cities.json`).
  - `TransferableContactID.swift` — `Int64: @retroactive Transferable` for drag-and-drop (do not delete).
- **Models (`Sources/Models/*.swift`):** small data models.
- **Views (`Sources/Views/`):**
  - `ContactsTableView.swift`, `ContactsTableView+Filters.swift`, `ContactsTableView+SecondaryModes.swift`, `ContactsTableViewQuickFilters.swift`.
  - `ContactInspectorView.swift`, `ContactInspectorView+Channels.swift`, `ContactInspectorView+Activity.swift`, `ContactInspectorView+Details.swift`.
  - `CoralOrdersSection.swift`, `MainSplitView.swift`, `NewContactSheet.swift`, `SmartListEditorSheet.swift`, `NewEventSheet.swift`.
- **Tests (`Tests/`):**
  - `AssKickCoreTests.swift` — shared test helpers (`dbManager`, `dedupService`, `makeStoreContact`) and core DB/catalog/contact tests.
  - `CRMStoreRefreshTests.swift` — touch dates, deferred list refresh, inspector reload/selection.
  - `ContactChannelsTests.swift` *(large — inspect selectively)* — channel strategies, validation, deep links, primary promotion, formatting.
  - `SearchAndDeduplicationTests.swift` — FTS5, phonetic search, deduplication, merging.
  - `SmartListsAndEventsTests.swift` — smart lists, events, birthdays, `.ics` export.
  - `CoralSessionTests.swift`, `DatabaseBackupTests.swift`, `CoralOrderRepositoryTests.swift`, `CoralOrdersSyncTests.swift`.
- **Docs & Specs (repo root):** `docs/DECISIONS.md` (ADRs), `docs/coral-auth.md`, `docs/coral-orders-schema.md`, `tasks/`.

## 3. Build, Test, Sign & Keychain Rules
- Always use `Makefile` targets:
  - `make gen` — regenerate `app/AssKick.xcodeproj`.
  - `make test` — generate project and run unit tests.
  - `make build` — generate, build Debug, and sign via `make sign CONFIG=Debug`.
  - `make release` — generate, build Release, sign and verify `Release/AssKick.app`, quit app, back up prod DB (`-pre-release.sqlite` + `quick_check`), apply `migrations/pending/*.sql`, move them to `migrations/done/`, and launch.
  - `make open` — launch newest build (`Debug`/`Release`); auto-runs DEV mode (`--db asskick-dev.db`, background tasks disabled) when `migrations/pending/*.sql` is non-empty or `DEV=1` is passed.
  - `make verify-sign` (or `make verify-sign CONFIG=Release`) — verify signature shows `Authority=AssKick Local Code Signing` and NO `Signature=adhoc`.
  - `make logs` / `make logs-stream` — inspect `OSLog` (e.g., `ARGS="--last 10m" CAT=backup`).
- Always sign `.app` bundles with `make sign` (never `--sign -` / ad-hoc) — Keychain ACLs and folder permissions rely on the stable certificate identity and `com.galyuk.asskick.app`.
- Never run `make cert` or modify certificates/Keychain trust settings automatically. If `make sign` fails because the cert is missing or untrusted, stop and ask the user to run `make cert` manually.
- Use classic macOS Keychain (`login.keychain-db`, `kSecClassGenericPassword`), NOT Data Protection Keychain (`kSecUseDataProtectionKeychain`).
- Do NOT enable App Sandbox (`com.apple.security.app-sandbox`), do NOT add `com.apple.developer.*` entitlements, and do NOT move `asskick.db`.
- Never commit certificates, `.p12`, `.pem`, `.key`, `.har`, credentials, or `prep_*.json`.

## 4. Logging & macOS Notifications
- Use `AppLog` (`OSLog`) with `privacy: .public` — never raw `print()` for runtime logging.
- Never log or include in notifications: passwords, logins, cookies (`PHPSESSID`), Bearer JWTs, `applicationToken`, API keys, auth headers, full HTTP payloads, or PII (names, phones, emails, addresses). Reference records by numeric IDs only (`memberId`, `orderId`, `contactId`).
- Log levels: `debug` (verbose), `info` (maps to OSLog `.notice` for persistent lifecycle events), `warning` (recoverable fallbacks/retries), `error` (operation name, IDs, call site, sanitized error/stderr).
- **macOS Notifications (`UNUserNotificationCenter`):**
  - Keep notifications behind injectable protocols (`ErrorNotifier` / `BackupNotifier`), guarded so `UNUserNotificationCenter.current()` never runs in unit tests or headless runs.
  - **Success (temporary):** Show only for major completed operations (e.g., orders sync, database backup) — silent (`sound: nil`), `interruptionLevel: .active`, auto-removed after ~6 s via `removeDeliveredNotifications`.
  - **Errors (persistent):** Show for actionable errors, failed background tasks, and fatal failures (never from a POSIX signal handler) — `sound: .default`, `interruptionLevel: .timeSensitive`, no auto-dismissal. Throttle identical errors (~20 min cooldown); manual actions report immediately.
  - **Format (lock-screen safe):** title `AssKick — <area/task> failed`, body `<short error/code>. Check logs (category: <category>).`
  - **Do NOT notify** on routine actions (saving a contact, editing fields, adding notes/interactions, toggling reminders), retries that recover, expected cancellations, or unavailable-period `404` responses.

## 5. Coding & Language Conventions
- **Language:**
  - Code, identifiers, SQL, logs, comments, and `tasks/` files: strictly **English**.
  - Docs (`docs/`): **Russian**.
  - UI labels & alerts: existing `Views/` and runtime error alerts are in **Russian**; new/updated `Database` menu actions in `AssKickApp.swift` use **English**. Follow the surrounding file convention unless the task says otherwise.
- **Database Safety & Schema Versioning:**
  - Never destroy user data and never re-add `GRDB` `DatabaseMigrator` or runtime migrations.
  - Whenever changing `sql/schema.sql` or `sql/seed.sql`, you MUST:
    1. Update `sql/schema.sql` and/or `sql/seed.sql`.
    2. Create a standalone SQL migration in `migrations/pending/v<N>_<slug>.sql` (with `PRAGMA foreign_keys = OFF;` outside `BEGIN...COMMIT` when rebuilding tables, pre-checks, row-count assertions, `pragma_foreign_key_check`, and `INSERT` of `('v<N>_<slug>', strftime('%s','now'))` into `schema_migrations`).
    3. Bump `DatabaseManager.expectedSchemaVersion` to the exact same `v<N>_<slug>` string.
  - Validate pending migrations with `make open` (auto-DEV mode) before applying to prod with `make release`. Never modify or delete files under `migrations/archive/` or `migrations/done/`.
- **Dependencies:** Do not add external SPM packages without explicit approval.

## 6. Agent Workflow & Context Economy
- Stay strictly within the assigned task scope and respect `docs/DECISIONS.md`.
- **Do NOT scan or grep** `tasks/done/`, `migrations/archive/`, `migrations/done/`, or `app/Resources/cities.json` unless explicitly asked.
- For files marked *(large)* above (`DatabaseBackupService.swift`, `CountryCatalog.swift`, `ContactChannelsTests.swift`), use targeted grep/line ranges instead of reading the whole file unless the task truly spans it.
- Verify changes with `make test` (plus `make build && make verify-sign` when touching app, build, signing, or UI code).
- Do NOT append execution reports into `tasks/*.md`; return a concise summary in chat only.
