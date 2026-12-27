# Database Migrations

This directory lives outside `app/` so `XcodeGen` never compiles or bundles these files into `AssKick.app`.

## Layout
- `archive/` — Historical Swift `DatabaseMigrator` blocks (`v1_initial_schema` .. `v9_contact_stages_v2`) extracted verbatim as plain-text `.swift.txt` files for reference only. Do not compile, invoke, edit, or delete them.
- `pending/` — Unapplied, standalone, self-contained SQL migration scripts named `v<N>_<slug>.sql`.
- `done/` — Archive of SQL migration scripts after they have been applied to the production database. Do not edit or delete them.

## Two-Command Workflow
- `make open`
  - When `migrations/pending/*.sql` is non-empty (or `DEV=1` is passed), automatically copies the production DB to `asskick-dev.db` via `sqlite3 .backup`, applies every pending script in numeric `v<N>` order with `sqlite3 -bail`, and launches `AssKick [DEV]` without touching production data or closing a running production window.
  - When `migrations/pending/` is empty and `DEV` is unset, launches the newest existing build (`Debug` or `Release`) against the production database.
- `make release`
  - Builds, signs, and verifies `Release/AssKick.app` first.
  - Closes any running `AssKick` process so SQLite releases WAL handles.
  - When `migrations/pending/*.sql` is non-empty and the production DB exists, creates a timestamped `-pre-release.sqlite` backup, verifies it with `PRAGMA quick_check`, applies all pending scripts in numeric order with `sqlite3 -bail`, and moves the applied scripts to `migrations/done/`.
  - Launches the fresh `Release/AssKick.app`.
