# AGENTS.md — AssKick Project Rules & Guardrails

## 1. Architecture & Tech Stack
- **Product:** AssKick — personal CRM & daily touch-rhythm tracker for macOS.
- **Desktop App:** Native macOS application in Swift + SwiftUI (no WebView). Project generated via `XcodeGen` (`app/project.yml`).
- **Database:** Local SQLite 3 at `~/Library/Application Support/AssKick/asskick.db` in `WAL` mode with `FTS5` enabled. Accessed in Swift via `GRDB.swift`.
- **Single Source of Truth:** Database schema (`sql/schema.sql`) and duplicate detection query (`sql/find_matches.sql`) live in `sql/` and are shared between the Swift app and external Python connectors.
- **External Connectors (Phase 2+):** Standalone Python 3.12+ scripts in `connectors/` (using `connectors/.venv`) that write directly to `asskick.db`. Python MUST NOT be embedded inside the `.app` bundle, and there is no intermediate CLI wrapper binary.
- **AI Scope:** Local LLM (`Apple Foundation Models / fm` or `Ollama`) is used strictly for unstructured text tasks (summarizing chat history into a dossier and parsing active browser tab text in the Floating HUD) — never for generating SQL queries.

## Code Signing & Keychain Rules (macOS)

- Always sign the built app bundle via `make sign` after every app build or before running/launching `AssKick.app`. Never use ad-hoc signing (`--sign -`) or leave a runnable build unsigned — Keychain ACLs rely on a stable certificate identity and `com.galyuk.asskick.app`.
- Verify the signature when touching build/packaging/auth code via `make verify-sign`: output must show `Authority=<CERT_NAME>` and must NOT show `Signature=adhoc`.
- Never run `make cert`, generate/import/delete certificates, or modify Keychain trust settings automatically. If `make sign` fails because the certificate is missing or untrusted, stop and ask the user to run `make cert` manually.
- Always use the classic macOS Keychain (`login.keychain-db`, `kSecClassGenericPassword`). Do NOT use Data Protection Keychain (`kSecUseDataProtectionKeychain`) — the app is signed with a local self-signed certificate, not an Apple Developer profile.
- Never commit certificates, `.p12`, `.pem`, `.key`, `.har`, credentials, or local exports (`prep_*.json`).

## Logging & Error Notification Rules (macOS)

- Use Apple's Unified Logging (`OSLog` / `os.Logger`) with the app's configured subsystem and logical categories (reuse existing `AppLog`, `db`, `tasks`, `sync`, and add categories such as `auth`, `network`, `notifications` when needed). Do not use raw `print()` for runtime logging.
- Always mark safe dynamic string values with `privacy: .public` so entries stay readable in `Console.app` and `log show` (without `<private>` redaction).
- Because logs use `privacy: .public`, strictly follow a denylist/allowlist rule — NEVER log:
  - credentials, passwords, logins, cookies (e.g., `PHPSESSID`), Bearer JWTs, `applicationToken`, API keys, or `Authorization`/`Set-Cookie` headers;
  - full HTTP request/response bodies or raw payloads;
  - personal data (full names, phone numbers, emails, addresses). Reference records by numeric/internal IDs only (e.g., `memberId`, `orderId`).
- Log background tasks and key operations with clear severity levels:
  - `debug` / `info`: verbose development and step-level traces (not relied on for persistence).
  - `notice`: persistent lifecycle and outcome logs for every background job and sync operation (start, fetched entity ID/period/count, duration, completion — e.g., purchases read for `memberId=...`, `month=YYYY-MM`, `rows=...`).
  - `warning`: recoverable anomalies (transient retry, fallback path, missing optional field, rate-limit backoff).
  - `error`: failed operations or background tasks (auth failure, HTTP error after retries, decoding/DB failure, non-zero subprocess exit).
  - `fault`: unexpected invariant violations, corrupted state, or unrecoverable internal failures.
- On every `error` / `fault`, log structured failure context: operation/task name, identifiers (`memberId`, `month`, `httpStatus`, `attempt`), call site (`#fileID:#line`, `#function`), error type/domain/code and sanitized error message. Include sanitized, truncated `stderr` for subprocess calls (never full secrets/dumps), and capture `Thread.callStackSymbols` on `fault` (truncated cleanly to avoid OSLog payload truncation). Do not spam stack traces on expected errors like `404` or `invalidCredentials`.
- Trigger a macOS system notification (`UNUserNotificationCenter`) on actionable `error` / `fault` failures in background tasks or auth/sync flows so the user knows to check the logs. Do NOT notify on transient retries that succeed, expected cancellations, or unit tests.
- Keep notification code behind an injectable protocol (e.g., `ErrorNotifier`) and guard `UNUserNotificationCenter.current()` so it only runs inside a signed `.app` bundle (never in unit tests or headless runs). Throttle/deduplicate repeated identical errors (e.g., 15–30 min cooldown per error key).
- Never include secrets, tokens, cookies, raw bodies, or personal data in notification titles or bodies (they appear on banners/lock screen). State what failed, a short error code/category, and tell the user to check logs (including the OSLog category).
- Never let logging or notification errors crash or interrupt the primary workflow.
- Do NOT trigger notifications for unavailable-period `404` responses. Request `.alert`/`.sound` permission once on startup (with `willPresent` for foreground banners); if denied, fall back silently to logging.
- Notification format (safe for lock screen, no PII/secrets): title `AssKick — <area/task> failed`, body `<short error/code>. Check logs (category: <category>).`
- Log inspection command: `log show --last 1h --predicate 'subsystem == "com.galyuk.asskick.app"' --info`

## 2. Coding Conventions
- **Language:** All code, identifiers, SQL schemas, logs, and code comments MUST be strictly in **English**. All UI labels, alerts, `docs/`, and `tasks/` files MUST be in **Russian**.
- **Xcode Project:** Never edit `.xcodeproj` manually. Add/remove Swift files under `app/` and run `xcodegen generate` inside `app/`.
- **Database Safety:** Never destroy user data. Schema changes after initial setup must go through sequential `GRDB` `DatabaseMigrator` migrations.

## 3. Agent Workflow
- Work strictly within the scope of the assigned file in `tasks/`.
- Respect all architectural decisions recorded in `docs/DECISIONS.md`.
- Before completing a task, verify build and unit tests (`xcodegen generate` + `xcodebuild`), then fill out the `## Отчёт о выполнении` section in the task file.