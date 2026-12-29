# 023 — Contact Channels Follow-up: Primary Channel, Parity Fixes, Formatting & Tests

## Context
Task 022 shipped unified `contact_channels` (`v11_contact_channels`) along with the critical routing, popover, regex, migration, and FTS fixes. This follow-up closes the remaining functional gaps, UI polish items, readability cleanup, and missing unit test coverage **without changing the database schema or touching applied/archived migrations**.

## First Step (Inspect Selectively — Do Not Scan Full Repo)
Read only the files directly affected:
1. `app/Sources/Database/DatabaseManager.swift` (`reindexContact`, `ContactListItem` `search_content` SQL query, `rebuildFullSearchIndex`, `addChannel`).
2. `app/Sources/Services/CRMStore.swift` (`addChannel`, `updateChannel`, `deleteChannel`, contact merge logic, `refreshInspectorChannels`, `InspectorStore.reloadSelectedContact`, `exportReminderToCalendar`).
3. `app/Sources/Services/ContactChannelStrategy.swift` (commands, single-line structs, `evaluate` fallback on `.error`).
4. `app/Sources/Services/CalendarExportService.swift` (`makeICSContent`, `exportReminder`).
5. `app/Sources/Services/Normalization.swift` (`normalizePhone`).
6. `app/Sources/Views/ContactInspectorView.swift` (`headerSection`, `channelChip`, `channelPopover`, `channelDetailRow`, `perform`).
7. `app/Sources/Views/NewContactSheet.swift` (ambiguous quick-handle buttons and detected channel preview).
8. `app/Tests/AssKickCoreTests.swift` and `AGENTS.md`.

## Scope & Implementation Details

### 1. Primary Channel (`setPrimaryChannel`) & Consistent Ordering
- **Canonical sort order** across the entire app:
  `is_primary DESC`, channel type `sort_order ASC` (from `contact_channel_types`), channel `sort_order ASC`, `id ASC`.
  Apply this consistently in:
  - `CRMStore.refreshInspectorChannels(for:)`
  - `InspectorStore.reloadSelectedContact()`
  - `CalendarExportService.makeICSContent` (keep `isPrimary`, `sortOrder`, `id` tie-breaking aligned).
- **Atomic `setPrimaryChannel(channelId:contactId:)`** in `DatabaseManager` and wrapper in `CRMStore`:
  - Inside one write transaction, verify the channel belongs to `contactId`, set `is_primary = 0` for all channels of `contactId`, set `is_primary = 1` for `channelId`, and call `reindexContact` only if needed (plus `handleContactListMutation(for:)` and `refreshInspectorChannels(for:)`).
- **Primary promotion on delete:** in `deleteChannel`, if the deleted channel had `is_primary == true`, promote the first remaining channel of that contact (by type `sort_order ASC`, channel `sort_order ASC`, `id ASC`) to `is_primary = 1` inside the same transaction.
- **Strategy command & UI:**
  - In `ContactChannelStrategy.commands(for:meta:)`, include `ChannelCommand(id: "setPrimary", title: "Сделать основным", symbolName: "star", isDestructive: false)` when `!channel.isPrimary`.
  - Handle `"setPrimary"` in `ContactInspectorView.perform(...)`.
  - Show a subtle `star.fill` indicator on the primary channel in both `headerSection` chip and `detailsDisclosure` row.

### 2. Store, Search & Merge Parity Fixes
- **`CRMStore.updateChannel(id:input:contactId:)`** — match `addChannel` behavior:
  - Check for duplicate `(contact_id, type_code, value)` where `id != <editedId>` and surface `DatabaseError.invalidDatabaseArgument("Такой способ связи уже добавлен.")`.
  - When `input.typeCode == "phone"`, if the contact's `countryCode` is blank and `CountryCatalog.detectCountry(fromPhone: "+\(input.value)")` returns a value, populate `countryCode` and save contact.
- **Contact merge safety (`CRMStore`):**
  - When reassigning `contact_channels` from secondary (`contactIdB`) to primary (`contactIdA`), check whether `contactIdA` already has a channel with `is_primary = 1`.
  - If `contactIdA` already has a primary channel, insert all channels from `contactIdB` with `is_primary = 0`.
  - If `contactIdA` has none, keep `is_primary = 1` for at most one migrated channel (first by `is_primary DESC, sort_order ASC, id ASC`).
- **Search index parity (`DatabaseManager.swift`):**
  - Update the `ContactListItem` `search_content` SQL projection (`group_concat(ch.value, ' ')`) to also include `+<value>` for `phone` channels, e.g.:
    `CASE WHEN ch.type_code = 'phone' THEN ch.value || ' +' || ch.value ELSE ch.value END`
  - Inspect `rebuildFullSearchIndex()` and apply the same `+<value>` rule for `phone` channels so it matches `reindexContact()`.
- **Dotted phone formats (`Normalization.normalizePhone`):**
  - Keep strict rejection of letters, URLs, `/`, `@`, `%`, and domain-like bare handles (e.g. `ivan.petrov`).
  - Support dotted phone strings (e.g. `48.501.234.567`) **only** when every non-separator character is a decimal digit and digit count >= 7 (or verify in tests that `48.501.234.567` parses as `phone` while `ivan.petrov` and `123.456.com` do not).

### 3. UI & Formatting Polish
- **Avoid duplicate derived chips (`ContactInspectorView.swift`):**
  - In `headerSection`, compute `derivedChannels` (`WhatsApp`, `Viber`, `Telegram` by phone) from **only the first/primary `phone` channel** (using the canonical sort order), rather than every phone channel on the contact.
- **Format phone preview in popovers (`ContactInspectorView.swift` & `NewContactSheet.swift`):**
  - Currently both views display raw `input.value` without `+` for phones. Format `input.typeCode == "phone"` as `+\(input.value)` (and `whatsapp`/`viber` with `+` if appropriate) in the detected-channel preview line.
- **`NewContactSheet.swift` ambiguous buttons layout:**
  - Replace the horizontal `HStack` of platform buttons (up to 8 buttons inside the `520pt` sheet) with `LazyVGrid(columns: [GridItem(.adaptive(minimum: 92))], alignment: .leading, spacing: 6)` to match `ContactInspectorView`.
- **`CalendarExportService.swift` localized channel type title:**
  - Add an optional `channelTitles: [String: String] = [:]` parameter to `makeICSContent` and `exportReminder` (default empty for backward compatibility).
  - Pass titles from `store.channelRegistry.channelTypes` in `CRMStore.exportReminderToCalendar` so `.ics` descriptions output e.g. `Способ связи: Телефон — +48501234567` instead of raw `phone`.
- **Format `ContactChannelStrategy.swift`:**
  - Expand the minified single-line strategy structs (`TelegramChannelStrategy` through `TemplateChannelStrategy`) and compact `ContactChannelRegistry` methods into standard, readable multi-line Swift formatting.
  - Keep existing behavior intact; verify `TemplateChannelStrategy.openURL` opens `http://`/`https://` values directly without double-prefixing or double-encoding, and confirm `ContactChannelRegistry.evaluate` handling of non-profile social URLs (e.g. `linkedin.com/company/...`, `instagram.com/reel/...`, `facebook.com/share/...`) matches the intended behavior documented in tests.
  - Keep header chip `displayTitle` as-is (do not bloat header chips with full URLs/handles).

### 4. Restore Comprehensive Unit Tests (`app/Tests/AssKickCoreTests.swift`)
Keep all existing 80 tests passing and add/restore coverage for:
1. **Social URL & handle normalization:**
   - `Telegram` (`t.me/SomeUser?start=1`, `@SomeUser`).
   - `Instagram` (profile URL, `@handle`, `/p/` and `/reel/` handling).
   - `TikTok` (`/@user/video/123?lang=en`, `@Chef.Name`, `vm.tiktok.com` / `vt.tiktok.com` explicit error).
   - `LinkedIn` (`/in/...` including localized subdomain like `pl.linkedin.com`, `/company/...` routing to `link`).
   - `Facebook` (`m.facebook.com`, `fb.com`, `profile.php?id=...`, `/share/`).
2. **Newer channels & edge cases:**
   - `Threads` (`threads.net/@user`, `threads.com/@user`, `www.`, `parseManualHandle`).
   - `YouTube` (`@handle`, `/channel/...`, `/c/...`, `/user/...`, `youtu.be/dQw4w9WgXcQ` preserving path/query casing, `parseManualHandle`).
   - `WhatsApp` (`wa.me/...`, `api.whatsapp.com/send?phone=...`) and `Viber` (`viber://chat/?number=...`).
   - `GenericLink` (path/query casing preserved, trailing `/` stripped when path/query/fragment are empty, `javascript:` / `file:` / `mailto:` / `data:` / bare words rejected).
   - `TemplateChannelStrategy` (unknown DB-only `type_code`, regex check, percent-encoding of `{value}`, direct `http://`/`https://` URL pass-through).
   - Dotted phone (`48.501.234.567`) vs dotted handle (`ivan.petrov`).
3. **Store, merge, search & export:**
   - `setPrimaryChannel` (switches primary atomically, single `is_primary = 1`, inspector ordering, delete promotion).
   - `addChannel` & `updateChannel` duplicate rejection (`"Такой способ связи уже добавлен."`) and phone country auto-detection on edit.
   - Cascade delete of `contact_channels` when a contact is deleted.
   - Contact merge preserving unique channels across types and enforcing at most one `is_primary = 1`.
   - Search finding contacts by phone (with and without `+`), email, handle, and link URL — tested after both `reindexContact` and `rebuildFullSearchIndex()`.
   - `CalendarExportService` outputting Russian channel title and selecting the `is_primary` channel.

### 5. Docs & Cleanup Verification
- **`AGENTS.md`:** remove the stale `and Python` mention from the `sql/find_matches.sql` line (it is Swift-only now).
- Confirm `connectors/` directory and empty stubs do not exist on disk (`ls -la connectors`).

## Verification
- Run `make test`, `make build`, and `make verify-sign` (`Authority=AssKick Local Code Signing`).
- Note for user after running: if not already done post-v11 migration, run the in-app search index rebuild once on the live DB so Swift `SearchNormalizer` folds `ё` → `е` and diacritics.

## Out of Scope / Constraints
- Do **not** alter `sql/schema.sql`, `sql/seed.sql`, `migrations/archive/`, `migrations/done/`, `app/project.yml`, or `Makefile`.
- Do **not** run `make release` or touch `~/Library/Application Support/AssKick/asskick.db`.
- Do **not** append execution reports into `tasks/*.md`.
- Do **not** add multi-channel input fields to `NewContactSheet` or change header chip labels away from `meta.title`.
