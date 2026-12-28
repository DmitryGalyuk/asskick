# 022 — Unified Contact Channels (`contact_channel_types` + `contact_channels`), Strategy/Command Layer, and `connectors/` Cleanup

## Context
Contact reachability data is currently split across `contact_phones` and five hardcoded social columns on `contacts` (`tg_username`, `ig_handle`, `fb_url`, `tiktok_handle`, `linkedin_handle`), with no support for email, Threads, YouTube, or arbitrary URLs. Meanwhile, `connectors/` contains only an obsolete Python wrapper (`crm_db.py`), empty placeholder stubs, a utility script (`build_cities.py`), and `backfill_coral_orders.py` (whose Coral Club sync logic already lives in Swift as `CoralOrdersSyncService`).

This task delivers three cohesive changes under schema version `v11_contact_channels`:
1. Replaces `contact_phones` and the 5 hardcoded social columns with a minimal flat `contact_channel_types` (pure metadata and UI templates, no `value_kind`) + `contact_channels` schema storing normalized values directly in a single `value` column (no `normalized_value`, no `url`, no `label`). Technical sync keys `tg_id` and `wa_jid` stay on `contacts`.
2. Introduces a Swift `ContactChannelStrategy` / command layer and updates the contact inspector UI with one flat list and a **dropdown-free** `+` popover (auto-detect for unambiguous input, one-click platform buttons for bare handles, no label field).
3. Removes `connectors/` (deleting `crm_db.py` and empty stubs, archiving `backfill_coral_orders.py` in `docs/reference/`, and moving `build_cities.py` to `scripts/`).

## First Step (Inspect Live Working Tree)
Before editing, inspect every live reference to `contact_phones`, `tg_username`, `ig_handle`, `fb_url`, `tiktok_handle`, `linkedin_handle`, `SocialPlatform`, and `connectors/`:
1. `sql/schema.sql`, `sql/seed.sql` (follow the exact `v10` convention for where `-- @table-kind: lookup` rows live), `DatabaseManager.swift` (confirm `expectedSchemaVersion == "v10_enum_lookup_tables"`), `migrations/README.md`, `AGENTS.md`, and `README*`.
2. All triggers, indexes, views, and `FTS5` virtual tables in `sql/schema.sql` referencing `contacts` or `contact_phones`.
3. Swift codebase: `Contact`, `ContactPhone`, `SocialPlatform`, `SocialHandleNormalizer`, `Normalization`, `CRMStore`, `InspectorStore`, repository layer, contact merge logic, `ContactsTableView`, `ContactInspectorView`, and phone-to-country auto-detection.
4. `connectors/` and any references to `connectors/`, `crm_db`, `backfill_coral_orders`, or `build_cities` across `Makefile`, `AGENTS.md`, `README*`, `tests/`, `scripts/`, and `app/`.
5. `app/Tests/AssKickCoreTests.swift` and `app/Tests/DatabaseBackupTests.swift`.

## Scope & Implementation Details

### 1. Schema Definition (`sql/schema.sql` — Fresh Empty DB Bootstrap Only)
> **Note:** `sql/schema.sql` is used **only** to bootstrap a brand-new empty database from scratch; it is never executed against an existing/production database. Existing databases are upgraded exclusively by `migrations/pending/v11_contact_channels.sql` (Section 2).

- Add lookup table under `-- @table-kind: lookup` (no `value_kind` — parsing/validation lives strictly in Swift strategies):
  ```sql
  -- @table-kind: lookup
  CREATE TABLE IF NOT EXISTS contact_channel_types (
      code         TEXT PRIMARY KEY,
      title        TEXT NOT NULL,
      icon         TEXT NOT NULL,
      url_template TEXT NOT NULL,
      match_regex  TEXT,
      sort_order   INTEGER NOT NULL,
      is_active    INTEGER NOT NULL DEFAULT 1
  );
  ```
- Seed all 12 active rows idempotently (`INSERT OR IGNORE`, matching the live `v10` convention). Every `url_template` uses `{value}` uniformly:

  | `code` | `title` | `icon` | `url_template` | `match_regex` (detection hint) | `sort_order` |
  | --- | --- | --- | --- | --- | ---: |
  | `phone` | `Телефон` | `phone` | `tel:+{value}` | phone-pattern hint (strategy validates E.164) | 10 |
  | `email` | `Почта` | `envelope` | `mailto:{value}` | `^[^@\s]+@[^@\s]+\.[^@\s]+$` | 20 |
  | `telegram` | `Telegram` | `paperplane` | `https://t.me/{value}` | `(?:^\|/)(?:t\.me\|telegram\.me)/` | 30 |
  | `whatsapp` | `WhatsApp` | `message` | `https://wa.me/{value}` | `(?:wa\.me\|api\.whatsapp\.com)` | 40 |
  | `viber` | `Viber` | `message` | `viber://chat/?number=%2B{value}` | `^viber://` | 50 |
  | `instagram` | `Instagram` | `camera` | `https://www.instagram.com/{value}/` | `instagram\.com/` | 60 |
  | `threads` | `Threads` | `at` | `https://www.threads.net/@{value}` | `threads\.(?:net\|com)/` | 70 |
  | `youtube` | `YouTube` | `play.rectangle` | `{value}` | `(?:youtube\.com\|youtu\.be)/` | 80 |
  | `tiktok` | `TikTok` | `monogram:TT` | `https://www.tiktok.com/@{value}` | `tiktok\.com/` | 90 |
  | `linkedin` | `LinkedIn` | `monogram:in` | `https://www.linkedin.com/in/{value}/` | `linkedin\.com/in/` | 100 |
  | `facebook` | `Facebook` | `monogram:f` | `https://www.facebook.com/{value}` | `(?:facebook\.com\|fb\.com)/` | 110 |
  | `link` | `Ссылка` | `link` | `{value}` | `NULL` | 999 |

- Replace `contact_phones` with `contact_channels` under `-- @table-kind: transactional`:
  ```sql
  -- @table-kind: transactional
  CREATE TABLE IF NOT EXISTS contact_channels (
      id         INTEGER PRIMARY KEY AUTOINCREMENT,
      contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
      type_code  TEXT NOT NULL REFERENCES contact_channel_types(code),
      value      TEXT NOT NULL,
      is_primary INTEGER NOT NULL DEFAULT 0,
      sort_order INTEGER NOT NULL DEFAULT 0,
      created_at INTEGER NOT NULL,
      UNIQUE(contact_id, type_code, value)
  );

  CREATE INDEX IF NOT EXISTS idx_contact_channels_contact_id
      ON contact_channels(contact_id, sort_order, id);
  CREATE INDEX IF NOT EXISTS idx_contact_channels_lookup
      ON contact_channels(type_code, value);
  ```
- Normalization contract for `contact_channels.value`:
  - `phone`, `whatsapp`, `viber`: digits only without `+` (e.g. `48123456789`). Display/copy adds `+`.
  - `email`: trimmed, lowercased (`ivan@mail.com`).
  - `telegram`, `instagram`, `threads`, `tiktok`, `linkedin`, `facebook`: trimmed, lowercased, no leading `@` (numeric FB uses `profile.php?id=123456`).
  - `youtube`, `link`: trimmed, scheme and host lowercased, trailing `/` stripped when path/query/fragment are empty; **preserve path and query casing** (e.g. `https://youtu.be/dQw4w9WgXcQ`).
- Remove `contact_phones` and the 5 social columns from `contacts`: `tg_username`, `ig_handle`, `fb_url`, `tiktok_handle`, `linkedin_handle`.
- **Keep** `tg_id` and `wa_jid` on `contacts` as technical sync keys.
- Update any `FTS5` virtual table, triggers, views, and indexes referencing `contact_phones` or the 5 dropped columns (no stale references). Keep global contact search working across phones, emails, handles, and URLs via `contact_channels` (`idx_contact_channels_lookup` / updated FTS index).

### 2. Safe Data-First Migration (`migrations/pending/v11_contact_channels.sql`)
Create a self-contained SQL script runnable via `sqlite3 -bail <db_path> < migrations/pending/v11_contact_channels.sql`.
Strictly **copy data first, verify normalized distinct counts, and only then drop old schema objects** — all inside one transaction:
- Set `PRAGMA foreign_keys = OFF;` **before** `BEGIN TRANSACTION;`.
- Inside `BEGIN TRANSACTION; ... COMMIT;`:
  1. Create `TEMP TABLE _mig_check (name TEXT PRIMARY KEY, ok INTEGER NOT NULL CHECK (ok = 1))` and verify the latest `schema_migrations.identifier` is `'v10_enum_lookup_tables'` (emit a diagnostic `SELECT` and fail closed on mismatch).
  2. Create `TEMP TABLE _mig_source_counts` computing `COUNT(DISTINCT ...)` using the **exact same normalization expressions** as steps 4–5 (so legacy case or leading-`@` duplicates do not cause false count mismatches):
     - `phone`: distinct `(contact_id, normalized phone digits)` from `contact_phones` (stripping any stray leading `+`/whitespace if present).
     - `telegram`, `instagram`, `tiktok`, `linkedin`, `facebook`: distinct `(contact_id, normalized value)` for non-blank trimmed values from `contacts`.
  3. Create `contact_channel_types` (seed all 12 rows via `INSERT OR IGNORE`), `contact_channels`, `idx_contact_channels_contact_id`, and `idx_contact_channels_lookup`.
  4. Migrate `contact_phones` -> `contact_channels` (`INSERT OR IGNORE`, `type_code = 'phone'`, `value = normalized phone digits`, preserving `is_primary` and `created_at`; `contact_phones.label` is intentionally dropped).
  5. Migrate all 5 non-blank social columns from `contacts` -> `contact_channels` (`INSERT OR IGNORE`, `is_primary = 1`, `created_at = strftime('%s', 'now')` or existing contact `created_at` if present):
     - Trim whitespace; skip NULL/blank strings.
     - **Preserve legacy/unusual values rather than dropping or skipping them.**
     - Strip leading `@` and lowercase ASCII handle values for `telegram`, `instagram`, `tiktok`, `linkedin`, `facebook`.
     - For legacy `facebook` URLs matching `facebook.com/` / `fb.com/` (including `m.` / `www.`), strip scheme + domain prefix so `profile.php?id=123` or the handle lands cleanly in `value`. Any other unusual legacy `http://` / `https://` URL stays trimmed in `value` (strategies open full URLs directly without double-prefixing).
  6. **Pre-drop safety gate:** assert via `_mig_check` that `contact_channels` row count per `type_code` matches `_mig_source_counts` for all 6 migrated types (`phone`, `telegram`, `instagram`, `tiktok`, `linkedin`, `facebook`). Emit diagnostic counts on mismatch so execution aborts and rolls back **before** dropping `contact_phones` or rebuilding `contacts`.
  7. **Only after step 6 passes:**
     - Drop dependent views/triggers/FTS5 referencing `contacts` or `contact_phones`.
     - Drop `contact_phones`.
     - Rebuild `contacts` without `tg_username`, `ig_handle`, `fb_url`, `tiktok_handle`, `linkedin_handle` (copying all remaining columns verbatim, preserving `id`, `tg_id`, `wa_jid`, timestamps, and relations) via `contacts_new` -> `DROP TABLE contacts` -> `ALTER TABLE contacts_new RENAME TO contacts`.
     - Recreate all `contacts` indexes, views, triggers, and `FTS5` virtual tables matching `sql/schema.sql` (and rebuild the FTS index if present).
  8. Insert `('v11_contact_channels', strftime('%s', 'now'))` into `schema_migrations`.
  9. Re-assert final schema state via `_mig_check`:
     - Latest `schema_migrations.identifier == 'v11_contact_channels'`.
     - `contact_channel_types` contains all 12 expected codes (including `email`, `threads`, `youtube`, `link`) and does **not** contain `value_kind`.
     - `contact_channels` does **not** contain `normalized_value`, `url`, or `label`.
     - `contact_phones` no longer exists in `sqlite_master`.
     - None of the 5 dropped columns exist in `PRAGMA table_info(contacts)`.
     - `tg_id` and `wa_jid` still exist in `PRAGMA table_info(contacts)`.
  10. Drop temp tables (`_mig_check`, `_mig_source_counts`).
- After `COMMIT;`: run `PRAGMA foreign_keys = ON;`, run `PRAGMA foreign_key_check;` (must return zero rows), and finish with `PRAGMA integrity_check;`.
- **Bump `DatabaseManager.expectedSchemaVersion`** to `"v11_contact_channels"`. Do **not** reintroduce `DatabaseMigrator` or runtime migrations.

### 3. Swift Models, Strategy/Command Layer & Registry
- Add `ContactChannelType` (mapped to `contact_channel_types`: `code`, `title`, `icon`, `urlTemplate`, `matchRegex`, `sortOrder`, `isActive`) and `ContactChannel` (mapped to `contact_channels`: `id`, `contactId`, `typeCode`, `value`, `isPrimary`, `sortOrder`, `createdAt`) matching live GRDB/`Codable`/`Identifiable`/`Hashable` conventions. Remove `ContactPhone` and the 5 dropped social properties from `Contact`.
- Implement a clean Strategy/Command layer (`ContactChannelStrategy.swift` or small cohesive files):
  - **`NormalizedChannelInput`**: `{ typeCode, value }`
  - **`ChannelCommand` / `ChannelAction`**: actions exposed on a channel chip/row (`open`, `copyValue`, `copyURL` when distinct from copy value, `edit`, `delete`) with Russian title, SF Symbol, optional destructive role, and execution handler.
  - **`DerivedChannelChip`**: read-only quick-action chips computed from another saved channel (`WhatsApp`, `Viber`, `Telegram` by phone derived from a `phone` channel).
  - **`protocol ContactChannelStrategy`**:
    - `var typeCode: String { get }`
    - `var supportsQuickHandleButton: Bool { get }` (`true` for `telegram`, `instagram`, `threads`, `youtube`, `tiktok`, `linkedin`, `facebook`; `false` otherwise)
    - `func matches(_ raw: String, meta: ContactChannelType) -> Bool`
    - `func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError>`
    - `func parseManualHandle(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError>`
    - `func displayTitle(for channel: ContactChannel, meta: ContactChannelType) -> String`
    - `func openURL(for channel: ContactChannel, meta: ContactChannelType) -> URL?`
    - `func copyValue(for channel: ContactChannel, meta: ContactChannelType) -> String`
    - `func commands(for channel: ContactChannel, meta: ContactChannelType) -> [ChannelCommand]`
    - `func derivedChips(from channel: ContactChannel, existingTypeCodes: Set<String>) -> [DerivedChannelChip]` (default `[]`)
  - **Shared URL builder rule:** if `channel.value` already starts with `http://` or `https://` (handles `youtube`, `link`, and any legacy unparsed URLs), open `URL(string: channel.value)` directly; otherwise substitute `{value}` into `meta.urlTemplate`.
  - **Concrete strategies** (one lightweight struct per known channel type):
    - `PhoneChannelStrategy` (`phone`): reuses `Normalization.normalizePhone` to validate E.164 and extract digits only (`value`); `displayTitle` / `copyValue` prepend `+` (e.g. `+48123456789`); `openURL` produces `tel:+<digits>`; `derivedChips` emits `WhatsApp`, `Viber`, and `Telegram` (by phone, only when contact has no explicit `telegram` channel; suppress `whatsapp`/`viber` if an explicit channel of that type exists).
    - `EmailChannelStrategy` (`email`): trims, validates email format (rejects whitespace, missing `@`, invalid domain), lowercases into `value`, opens `mailto:<value>`.
    - `TelegramChannelStrategy`, `InstagramChannelStrategy`, `TikTokChannelStrategy`, `LinkedInChannelStrategy`, `FacebookChannelStrategy`: preserve all existing `SocialHandleNormalizer` rules, storing normalized handle (lowercased, no `@`) in `value`. `TikTokChannelStrategy` keeps explicit rejection of short share links (`vm.tiktok.com` / `vt.tiktok.com`) so they never fall through to `link`. `FacebookChannelStrategy` keeps `profile.php?id=...` cleanly in `value`. All five implement `parseManualHandle` for bare `handle` / `@handle`.
    - `WhatsAppChannelStrategy` (`whatsapp`) & `ViberChannelStrategy` (`viber`): parse `wa.me/<digits>`, `api.whatsapp.com/send?phone=...`, and `viber://chat/?number=...` into digits only (`value`).
    - `ThreadsChannelStrategy` (`threads`): parses `threads.net/@handle`, `threads.com/@handle` (ignoring `www.`), and bare `handle`/`@handle` via `parseManualHandle` into lowercased handle without `@`; displays `"Threads"`; tooltip shows `@handle` / `https://www.threads.net/@<handle>`.
    - `YouTubeChannelStrategy` (`youtube`): parses `youtube.com` (`/@handle`, `/channel/...`, `/c/...`, `/user/...`, video/playlist URLs), `youtu.be/...`, and bare `handle`/`@handle` via `parseManualHandle` -> canonical `https://www.youtube.com/@<handle>` (scheme/host lowercased, path/query case preserved); displays `"YouTube"`; tooltip shows full URL.
    - `GenericLinkChannelStrategy` (`link`): accepts valid `http`/`https` URLs or domain-like inputs (must contain `.` and TLD >= 2 ASCII letters; reject `javascript:`, `file:`, `mailto:`, `data:`, whitespace in URL, bare words); lowercases scheme/host, strips trailing `/` when path/query/fragment are empty, preserves path/query casing; displays host without leading `www.`. Non-profile URLs (e.g. `linkedin.com/company/...`) safely fall through here.
    - `TemplateChannelStrategy`: safe fallback for any unknown `type_code` added later in `contact_channel_types` — basic `trim`, `match_regex` check, and `{value}` substitution into `url_template` (or direct open if `value` starts with `http://`/`https://`).
  - **`ContactChannelRegistry`**:
    - Holds active `ContactChannelType` rows loaded from SQLite (ordered by `sort_order`) and maps `type_code -> strategy`.
    - Evaluates popover input in unambiguous-first order:
      - **Unambiguous input:** full URL with `http://`/`https://` or `www.` or `/`, email (`@` + valid domain), phone, `wa.me`, `viber://`, or recognized social domain -> returns single detected match (or explicit error, e.g. short TikTok share link).
      - **Ambiguous bare string (no scheme, no `www.`, no `/`):** including dotted handles like `ivan.petrov` or `@ivan.petrov` -> **must NOT be silently hijacked as `link`**. Returns ambiguous-handle state so the popover renders one-click quick-handle buttons (and adds `"Ссылка"` alongside if the string also looks domain-like).
    - Icon helper: `"monogram:XX"` renders monogram badge; otherwise SF Symbol with safe fallback to `"link"`.

### 4. Repository, Store, Search & Merge
- Replace `contact_phones` CRUD and social-handle setters in repository / `CRMStore` / `InspectorStore` with flat `contact_channels` operations:
  - Load `contact_channel_types` (cached on launch/reload) and `contact_channels` per contact ordered by type `sort_order`, `is_primary DESC`, `sort_order ASC`, `id ASC`.
  - Insert / update / delete channel; handle `UNIQUE(contact_id, type_code, value)` cleanly with a Russian error message (`"Такой способ связи уже добавлен."`).
  - Preserve existing country auto-detection when adding a `phone` channel (passing `+\(value)` or digits as expected, if contact has no `countryCode`).
  - Ensure `ContactsTableView` and global search/filter queries work without the dropped columns and find contacts by phone (with or without `+`), email, handle, or URL via `contact_channels` (`idx_contact_channels_lookup`).
- **Contact merge safety:** reassign `contact_channels` from contact `B` to `A` via `INSERT OR IGNORE` semantics (never lose unique channels across any type, never fail on duplicate `(type_code, value)`).

### 5. Remove `connectors/` and Archive Coral Orders Reference
- **Delete** `connectors/crm_db.py` (and any Python tests/scripts whose sole purpose is testing or wrapping `crm_db.py`).
- **Delete** the empty placeholder stubs: `connectors/import_apple_notes.py`, `connectors/sync_telegram.py`, `connectors/sync_whatsapp.py`, and `connectors/hud_parsers/browser_reader.py`.
- **Move** `connectors/backfill_coral_orders.py` to `docs/reference/backfill_coral_orders.py` (creating `docs/reference/` if needed) as a frozen reference for Coral Club's 3-step authentication and `coral_orders` / `coral_order_items` JSON/UPSERT contract. Add a brief header comment marking it archival/unmaintained; do **not** alter its auth/API logic and confirm no credentials are embedded.
- **Move** `connectors/build_cities.py` to `scripts/build_cities.py` (update any doc/script path pointing to it).
- Remove the empty `connectors/` directory.
- Do **not** touch `scripts/set_coral_credentials.swift` or Swift's `CoralOrdersSyncService`.
- Update `AGENTS.md` / `README*` if they still list `connectors/` as active code.
- Confirm no stale SQL references to `contact_phones` or the 5 dropped `contacts` columns remain anywhere in active code or SQL files (excluding `migrations/archive/`, `migrations/done/`, and archival docs).

### 6. Inspector UI (`ContactInspectorView.swift`, Russian Labels)
- **Unified header `FlowLayout`:** render one flat list of `inspectorStore.channels` chips plus `derivedChips` from `PhoneChannelStrategy` (location chip stays first if present).
  - Left-click runs the strategy's primary command (`openURL` for `tel:`, `mailto:`, messengers, browser links).
  - Context menu renders strategy `commands(...)` (`"Открыть"`, `"Копировать..."`, `"Редактировать..."`, `"Удалить"`, `"Главный контакт"`).
  - Tooltip (`.help`) shows the full target / URL.
- **Unified `+` popover (no dropdown, no label field):**
  - Keep the single `+` button opening one popover with an autofocused text field (`"Телефон, почта, соцсеть или ссылка…"`) and tooltip `"Добавить способ связи"`.
  - **Unambiguous input** (full URL with scheme/`www.`/path, email, phone, `wa.me`, `viber://`, recognized social domain) -> show detected type icon/title + normalized preview + `"Сохранить"` (`Enter` submits).
  - **Ambiguous bare string** (no scheme, no `www.`, no `/`, including dotted handles like `ivan.petrov` / `@ivan.petrov`) -> show a compact wrapping row/grid of **one-click platform buttons** (`Telegram`, `Instagram`, `Threads`, `YouTube`, `TikTok`, `LinkedIn`, `Facebook`, plus `"Ссылка"` if the string also looks domain-like). Clicking a button saves immediately as that type and closes the popover — no dropdown, no second confirmation click.
  - Show inline Russian validation / duplicate error and disable saving when invalid or already present.
- **Flat `detailsDisclosure` section:** remove the 5 hardcoded social text fields and separate `"Телефоны"` block; replace them with one flat `"Способы связи"` list showing all saved `contact_channels` (icon, title/value, copy/edit/delete actions) and a `+` button opening the same popover.
- No PII (phones, emails, handles, URLs) logged via `AppLog`.

### 7. Tests & Verification
- **Swift unit tests** (`app/Tests/`):
  1. Fresh bootstrap reaches `v11_contact_channels` (`shortVersionTag == "v11"`), seeds all 12 `contact_channel_types` rows (no `value_kind`, every `url_template` non-null with `{value}`), creates `contact_channels` with **no** `normalized_value`/`url`/`label`, has no `contact_phones`, and has no 5 dropped columns on `contacts`.
  2. Strategy registry routing & normalization:
     - Unambiguous detection for phone (digits-only storage, `+` display/copy, country detection hook), email (trim/lowercase, invalid rejected), Telegram/Instagram/Threads (`threads.net` + `threads.com`), TikTok (including short share URL error), LinkedIn (`/in/` handle vs `/company/` falling back to `link`), Facebook (handles + `profile.php?id=...`), YouTube (`@handle`, `/channel/...`, `youtu.be` preserving path/query casing), WhatsApp (`wa.me/...`), Viber (`viber://...`), generic URL (`https://www.example.com/Path` keeping case, trailing `/` stripped on empty path, `javascript:` / `file:` / bare words rejected), plus unknown DB-only `type_code` fallback to `TemplateChannelStrategy` (`trim` + `url_template`).
     - **Dotted bare handle guard:** `ivan.petrov` and `@ivan.petrov` are classified as ambiguous bare strings (NOT silently hijacked as `link`), while `https://ivan.petrov` / `www.ivan.petrov` route to `link`.
     - **One-click manual handle saving:** `parseManualHandle` works for all 7 quick-button platforms (`Telegram`, `Instagram`, `Threads`, `YouTube`, `TikTok`, `LinkedIn`, `Facebook`), including bare `@handle` -> lowercased handle for `Threads` and canonical URL for `YouTube`.
  3. Strategy commands (`openURL`, including legacy `http://` guard without double-prefixing, `copyValue`, `commands`) and derived chips from `phone` (WA/Viber/TG-by-phone, suppressed when explicit channel exists).
  4. CRUD, duplicate `(contact_id, type_code, value)` rejection, cascade delete when contact is removed.
  5. Contact merge preserving unique channels across all types without failing on duplicates.
  6. Search finding contacts by phone (with or without `+`), email, handle, and link URL via `contact_channels`.
- **Repo cleanup check:** confirm `connectors/` is gone, no active references to `crm_db.py` or `connectors/` remain, `docs/reference/backfill_coral_orders.py` exists intact with no embedded credentials, and no stale SQL references to `contact_phones` or the 5 dropped columns remain in active code/SQL.
- **Standalone `/tmp` migration check (never touching live DB):**
  - Build temp DB from `v10` schema + sample rows covering phones (including duplicates), all 5 socials (including full `fb_url` with `profile.php?id=...`, leading `@`, mixed-case duplicates, blank strings, and an unusual legacy URL/value), `tg_id`, `wa_jid`, and FTS search -> run `sqlite3 -bail <tmp>.db < migrations/pending/v11_contact_channels.sql` -> verify counts match, unusual legacy values preserved, `tg_id`/`wa_jid` intact, old columns & `contact_phones` dropped, `value_kind` absent on `contact_channel_types`, `normalized_value`/`url`/`label` absent on `contact_channels`, search working, `PRAGMA foreign_key_check` empty, `PRAGMA integrity_check` = `ok`.
  - Run against a wrong base version (`v9`) -> confirm non-zero exit code and rollback.
  - Verify the pre-drop count-check gate aborts and rolls back before dropping `contact_phones` / rebuilding `contacts` if a simulated row mismatch occurs.
- Run `make test`, `make build`, and `make verify-sign` (`Authority=AssKick Local Code Signing`, no `Signature=adhoc`).

## Out of Scope / Constraints
- Do **not** modify `migrations/archive/`, `migrations/done/`, `app/project.yml`, or `Makefile`.
- Do **not** run `make release` or touch `~/Library/Application Support/AssKick/asskick.db` — leave `migrations/pending/v11_contact_channels.sql` in place for `make open` -> `make release`.
- Do **not** append execution reports into `tasks/*.md` (per live `AGENTS.md`).
- Keep full `JOIN`-based refactoring of the `v10` enum lookup tables (`stage`, `relationship_level`, interests) for a separate task.
