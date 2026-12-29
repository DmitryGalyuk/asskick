Посмотрел реальный ContactChannelStrategy.swift — нашлись 3 важные детали, которых в первом варианте ТЗ не было:

1. DerivedChannelChip не хранит URL — там только (id, typeCode, title, value). Его менять не нужно; достаточно проверить в ContactInspectorView.swift, что клик по derived-чипу идёт через openChannelURL(primary:fallback:).
2. Формат телефона в Telegram: derived-чип от PhoneChannelStrategy отдаёт value: "+\(channel.value)" (и HandleChannelStrategy для t.me/+48... тоже сохраняет с +). Поэтому TelegramChannelStrategy должен различать телефон (trimmed.hasPrefix("+") или allSatisfy(\.isNumber)) и хендл.
3. Скрытый UX-баг в commands(for:meta:) ("copyURL"): сейчас пункт «Копировать ссылку» берёт openURL(for:meta:). Если не поправить, после 024 он начнёт копировать tg://resolve?domain=... и whatsapp://send?phone=... вместо обычных [https://t.me/](https://t.me/)... и [https://wa.me/](https://wa.me/)..., которые можно скинуть человеку. Логичнее брать fallbackOpenURL ?? openURL.

Плюс мелкая правка по viber://: собирать напрямую URL(string: "viber://chat?number=%2B\(digits)"), а не через URLComponents + URLQueryItem (иначе Swift не закодирует + в %2B).

Ниже обновлённое, точное ТЗ — можно сразу отдавать агенту:

# 024 — Native Messenger Deep Links (Telegram, WhatsApp, Viber) with HTTP Fallback

## Context
Opening messenger links via `https://t.me/...` and `https://wa.me/...` bounces through the browser instead of opening the desktop apps directly. Use native schemes (`tg://`, `whatsapp://`, `viber://`) with an automatic `https://` fallback via `NSWorkspace.shared.urlForApplication(toOpen:)` when the desktop app is not installed.

Built-in messenger strategies construct URLs directly in Swift and intentionally ignore `meta.urlTemplate` (leave DB schema, `sql/seed.sql`, and other built-in strategies untouched).

## First Step (Inspect Selectively — Do Not Scan Full Repo)
1. Read `app/Sources/Services/ContactChannelStrategy.swift` (`ContactChannelStrategy` extension, `TelegramChannelStrategy`, `WhatsAppChannelStrategy`, `ViberChannelStrategy`, `PhoneChannelStrategy.derivedChips`).
2. Search `NSWorkspace.shared.open`, `openURL`, and `DerivedChannelChip` only inside `app/Sources/` to find every open/copy call site (including header chips, detail rows, and context menu actions).
3. Read the matching sections of `app/Sources/Views/ContactInspectorView.swift` (`perform(...)` and derived chip tap handling).
4. Read Telegram / WhatsApp / Viber assertions in `app/Tests/AssKickCoreTests.swift`.

## Scope & Implementation Details

### 1. `app/Sources/Services/ContactChannelStrategy.swift`
- Add `func fallbackOpenURL(for channel: ContactChannel, meta: ContactChannelType) -> URL?` to `ContactChannelStrategy` with default implementation returning `nil` in `extension ContactChannelStrategy` (do not edit unrelated strategies).
- Do not change `DerivedChannelChip` struct fields unless strictly required by a call site.
- Implement `openURL` and `fallbackOpenURL` with a short comment noting `meta.urlTemplate` is intentionally ignored:
  - **Empty / legacy full URL guard (all three):** trim `channel.value`; return `nil` if empty. If lowercased value starts with `http://` or `https://`, `openURL` returns `URL(string: trimmed)` and `fallbackOpenURL` returns `nil`.
  - **Telegram (`TelegramChannelStrategy`):**
    - Note: phone-derived chips and `t.me/+...` store `value` with a leading `+`.
    - Phone case (`trimmed.hasPrefix("+")` or `trimmed.allSatisfy(\.isNumber)`): extract `digits = trimmed.filter(\.isNumber)`; guard `!digits.isEmpty`.
      - `openURL`: `URL(string: "tg://resolve?phone=\(digits)")`
      - `fallbackOpenURL`: `URL(string: "https://t.me/+\(digits)")`
    - Handle case: parse via `ChannelValidation.handle(trimmed)` (strips leading `@`, rejects whitespace/slashes).
      - `openURL`: `tg://resolve?domain=<handle>`
      - `fallbackOpenURL`: `https://t.me/<handle>`
      (Percent-encode via `URLComponents` query item / path or strict handle validation so invalid chars don't produce broken URLs.)
  - **WhatsApp (`WhatsAppChannelStrategy`):**
    - Extract `digits = trimmed.filter(\.isNumber)`; guard `!digits.isEmpty`.
    - `openURL`: `URL(string: "whatsapp://send?phone=\(digits)")`
    - `fallbackOpenURL`: `URL(string: "https://wa.me/\(digits)")`
  - **Viber (`ViberChannelStrategy`):**
    - Extract `digits = trimmed.filter(\.isNumber)`; guard `!digits.isEmpty`.
    - `openURL`: `URL(string: "viber://chat?number=%2B\(digits)")` — construct directly with `%2B` (do **not** use `URLQueryItem`, which leaves `+` unencoded).
    - `fallbackOpenURL`: `nil`.
- **Copy URL command (`commands(for:meta:)`):**
  - Change `"copyURL"` source from `openURL(for: channel, meta: meta)` to `fallbackOpenURL(for: channel, meta: meta) ?? openURL(for: channel, meta: meta)` so copying a Telegram/WhatsApp link copies the shareable `https://` URL instead of `tg://`/`whatsapp://` (and Viber still copies `viber://...`).
  - Keep `TemplateChannelStrategy` unchanged for DB-only custom `type_code`s.

### 2. Opening Logic (`app/Sources/Views/ContactInspectorView.swift`)
- Add a helper (e.g. `openChannelURL(primary:fallback:)`):
  ```swift
  if NSWorkspace.shared.urlForApplication(toOpen: primary) != nil {
      NSWorkspace.shared.open(primary)
  } else if let fallback {
      NSWorkspace.shared.open(fallback)
  } else {
      NSWorkspace.shared.open(primary)
  }


⚬ Route all channel open actions (including "open" command in perform(...), direct taps, and derived-chip taps) through this helper.
⚬ Ensure "copyURL" copies fallbackOpenURL ?? openURL (matching commands(for:meta:)).
⚬ Do not touch installCopyKeyMonitor(), header chip meta.title labels, or NewContactSheet.swift.

3. Tests (app/Tests/AssKickCoreTests.swift)

⚬ Verify exact absoluteString values:
  ⚬ Telegram handle ("ivan" / "@ivan"): openURL = "tg://resolve?domain=ivan", fallbackOpenURL = "https://t.me/ivan".
  ⚬ Telegram phone ("+48501234567" and "48501234567"): openURL = "tg://resolve?phone=48501234567", fallbackOpenURL = "https://t.me/+48501234567".
  ⚬ WhatsApp ("48501234567" and "+48501234567"): openURL = "whatsapp://send?phone=48501234567", fallbackOpenURL = "https://wa.me/48501234567".
  ⚬ Viber ("48501234567" and "+48501234567"): openURL = "viber://chat?number=%2B48501234567" (check exact %2B), fallbackOpenURL = nil.
  ⚬ Empty values return nil for both openURL and fallbackOpenURL.
  ⚬ "copyURL" command appears for Telegram/WhatsApp/Viber and matches the shareable URL logic.
  ⚬ TemplateChannelStrategy still works unchanged for DB-only custom channel types.

Verification

⚬ Run make test && make build && make verify-sign outside the sandbox (due to ModuleCache write permissions).
⚬ If a test does not match code behavior, check the code first; do not weaken test assertions.

Out of Scope / Constraints

⚬ Do not alter sql/schema.sql, sql/seed.sql, migrations/, app/project.yml, or Makefile.
⚬ Do not touch ~/Library/Application Support/AssKick/asskick.db or run make release.
⚬ Do not append execution reports into tasks/*.md.
⚬ Do not modify openURL / url_template behavior of other built-in strategies (Instagram, Threads, TikTok, LinkedIn, Facebook, YouTube, Email).
