# AGENTS.md — AssKick Project Rules & Guardrails

## 1. Architecture & Tech Stack
- **Product:** AssKick — personal CRM & daily touch-rhythm tracker for macOS.
- **Desktop App:** Native macOS application in Swift + SwiftUI (no WebView). Project generated via `XcodeGen` (`app/project.yml`).
- **Database:** Local SQLite 3 at `~/Library/Application Support/AssKick/asskick.db` in `WAL` mode with `FTS5` enabled. Accessed in Swift via `GRDB.swift`.
- **Single Source of Truth:** Database schema (`sql/schema.sql`) and duplicate detection query (`sql/find_matches.sql`) live in `sql/` and are shared between the Swift app and external Python connectors.
- **External Connectors (Phase 2+):** Standalone Python 3.12+ scripts in `connectors/` (using `connectors/.venv`) that write directly to `asskick.db`. Python MUST NOT be embedded inside the `.app` bundle, and there is no intermediate CLI wrapper binary.
- **AI Scope:** Local LLM (`Apple Foundation Models / fm` or `Ollama`) is used strictly for unstructured text tasks (summarizing chat history into a dossier and parsing active browser tab text in the Floating HUD) — never for generating SQL queries.

## 2. Coding Conventions
- **Language:** All code, identifiers, SQL schemas, logs, and code comments MUST be strictly in **English**. All UI labels, alerts, `docs/`, and `tasks/` files MUST be in **Russian**.
- **Xcode Project:** Never edit `.xcodeproj` manually. Add/remove Swift files under `app/` and run `xcodegen generate` inside `app/`.
- **Database Safety:** Never destroy user data. Schema changes after initial setup must go through sequential `GRDB` `DatabaseMigrator` migrations.

## 3. Agent Workflow
- Work strictly within the scope of the assigned file in `tasks/`.
- Respect all architectural decisions recorded in `docs/DECISIONS.md`.
- Before completing a task, verify build and unit tests (`xcodegen generate` + `xcodebuild`), then fill out the `## Отчёт о выполнении` section in the task file.