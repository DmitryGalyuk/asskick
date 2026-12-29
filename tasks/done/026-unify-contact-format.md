# 026 — Format WhatsApp & Viber Numbers with Leading '+' in Display, Copy & ICS

## Context
`whatsapp` and `viber` store digits-only values in `contact_channels.value` (matching `phone`). Keep storage, deep links, and DB schema unchanged, but format numeric values with a leading `+` consistently in `copyValue`, `detailsDisclosure`, and `.ics` calendar exports.

## First Step (Inspect Selectively — Do Not Scan Full Repo)
Read only:
1. `app/Sources/Services/CalendarExportService.swift` (`makeICSContent`).
2. `app/Sources/Services/ContactChannelStrategy.swift` (`WhatsAppChannelStrategy`, `ViberChannelStrategy`, `PhoneChannelStrategy.copyValue`).
3. `app/Sources/Views/ContactInspectorView.swift` (`headerSection`, `channelChip`, `channelDetailRow`).
4. `app/Tests/AssKickCoreTests.swift` (`testPromoteDerivedChannelToPrimary`).

## Scope & Implementation Details
- Add a tiny helper (e.g. `formattedPhoneLike(_ value: String) -> String`) or reuse existing logic so `+` is prepended **only** when the trimmed value is non-empty and `allSatisfy(\.isNumber)` (never produce `++...` or `+https://...`).
- **`CalendarExportService.swift`:** apply leading `+` for `typeCode` in `["phone", "whatsapp", "viber"]` when numeric.
- **`ContactChannelStrategy.swift`:** override `copyValue(for:meta:)` in `WhatsAppChannelStrategy` and `ViberChannelStrategy` to return formatted `+\(digits)` for numeric values. Leave `displayTitle` returning `meta.title` if `headerSection` uses it (do **not** replace `WhatsApp`/`Viber` header chip labels with phone numbers).
- **`ContactInspectorView.swift`:** in `channelDetailRow` (inside `detailsDisclosure`), display numeric `whatsapp` and `viber` values with leading `+`. Leave `headerSection` chip labels (`meta.title`) and `installCopyKeyMonitor()` untouched.
- **`AssKickCoreTests.swift`:**
  - Update `testPromoteDerivedChannelToPrimary()` to assert `Способ связи: <WhatsApp title> — +48501234567`.
  - Add checks for `copyValue` on numeric `whatsapp`/`viber` (`+48501234567`) and legacy full URL (`https://...` unchanged, no leading `+`).
  - Verify `CalendarExportService.makeICSContent` outputs `+` for numeric `phone`/`whatsapp`/`viber` and does not double-prefix `++`.

## Verification
- Run `make test && make build && make verify-sign` outside the sandbox (due to `ModuleCache` write permissions).
- If a test does not match code behavior, check the code first; do not weaken test assertions.

## Out of Scope / Constraints
- Do **not** alter DB schema, `sql/`, `migrations/`, `app/project.yml`, or `Makefile`.
- Do **not** touch `~/Library/Application Support/AssKick/asskick.db`, run `make release`, or append execution reports into `tasks/*.md`.
