# 025 — Promote Derived Messenger Chip to Primary Channel

## Context
Derived chips (`WhatsApp`, `Viber`, `Telegram` generated from a `phone` channel via `PhoneChannelStrategy.derivedChips`) have no row in `contact_channels`, so users cannot mark them as primary.

Fix this **without schema changes**: when the user clicks "Сделать основным" on a derived chip, materialize it into a real `contact_channels` row and set it as `is_primary = 1` atomically. `PhoneChannelStrategy.derivedChips` already suppresses any derived chip whose `typeCode` exists in `existingTypeCodes`, so no duplicate chip will appear.

## First Step (Inspect Selectively — Do Not Scan Full Repo)
Read only:
1. `app/Sources/Database/DatabaseManager.swift` (`addChannel`, `setPrimaryChannel`, `reindexContact`).
2. `app/Sources/Services/CRMStore.swift` (`addChannel`, `setPrimaryChannel`).
3. `app/Sources/Views/ContactInspectorView.swift` (`derivedChannelChip` and its context menu).
4. `app/Tests/AssKickCoreTests.swift` (existing `setPrimaryChannel` test).

## Scope & Implementation Details

### 1. Atomic Promote Method (`DatabaseManager.swift` & `CRMStore.swift`)
- Add `promoteChannelToPrimary(contactId:typeCode:value:sortOrder:)` (or similar clear name) in `DatabaseManager` and wrapper in `CRMStore`:
  - Validate and normalize `value` using `channelRegistry.strategy(for: typeCode).parseAndNormalize(value, meta:)` (must confirm `meta(for: typeCode)` exists; this keeps `whatsapp`/`viber` digits-only and phone-derived `telegram` as `+\(digits)` matching existing strategy expectations).
  - Inside a single write transaction (`dbQueue.write`):
    1. Look up an existing row in `contact_channels` matching `(contact_id, type_code, value)`.
    2. If found, reuse its `id`; otherwise insert a new row using the same defaults/logic as `addChannel` (verify column list and `sort_order` convention against `addChannel`). Do **not** fail with a duplicate error if it already exists — just promote it.
    3. Set `is_primary = 0` for all channels of `contactId`.
    4. Set `is_primary = 1` for the target channel `id`.
    5. Run the same post-write indexing as `addChannel` / `setPrimaryChannel` (`reindexContact`).
  - In `CRMStore`, call `handleContactListMutation(for: contactId)` and `refreshInspectorChannels(for: contactId)` after the write, matching `setPrimaryChannel`.
  - Check `CRMStore.addChannel` / `updateChannel` only to confirm whether `countryCode` or any extra side effect matters (do not modify unrelated methods).

### 2. UI Context Menu (`ContactInspectorView.swift`)
- In `derivedChannelChip`'s context menu, add a button:
  - Title: `"Сделать основным"`
  - Symbol: `"star"`
  - Action: call `store.promoteChannelToPrimary(contactId: chipContactId, typeCode: chip.typeCode, value: chip.value)` using the same error-handling pattern as `perform(...)`.
- Do **not** touch `installCopyKeyMonitor()`, header chip `meta.title` labels, `NewContactSheet.swift`, or `ContactChannelStrategy.swift`.

### 3. Tests (`app/Tests/AssKickCoreTests.swift`)
- Add a focused test covering:
  - Contact has a primary `phone` channel (e.g. `48501234567`).
  - Promoting derived `whatsapp` (`48501234567`) creates a real `whatsapp` row, sets it as the sole `is_primary = 1`, demotes `phone` to `is_primary = 0`, and hides `whatsapp` from `derivedChips` (no duplicate) while `viber` and `telegram` remain derived.
  - Promoting phone-derived `telegram` (`+48501234567`) stores `+\(digits)` cleanly, sets `is_primary = 1`, and yields `tg://resolve?phone=48501234567` / fallback `https://t.me/+48501234567`.
  - Calling promote on an already-existing `(contactId, typeCode, value)` row reuses it (no duplicate row) and promotes it to `is_primary = 1`.
  - Deleting the promoted `whatsapp` row promotes the next channel (e.g. `phone`) back to `is_primary = 1`, and `whatsapp` reappears in `derivedChips`.
  - `CalendarExportService.makeICSContent` selects the promoted `WhatsApp` primary channel.

## Verification
- Run `make test && make build && make verify-sign` outside the sandbox (due to `ModuleCache` write permissions).
- If a test does not match code behavior, check the code first; do not weaken test assertions.

## Out of Scope / Constraints
- Do **not** alter `sql/schema.sql`, `sql/seed.sql`, `migrations/`, `app/project.yml`, or `Makefile`.
- Do **not** touch `ContactChannelStrategy.swift`, `~/Library/Application Support/AssKick/asskick.db`, or run `make release`.
- Do **not** append execution reports into `tasks/*.md`.
