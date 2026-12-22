# 018 — Устранение подвисаний при сбросе фильтров

## Контекст
При сбросе фильтров приложение подвисает на 2–3 секунды на Main Thread (крутится шарик) из-за трёх причин:
1. В `CityCatalog.canonicalize` при любом промахе мимо словаря запускается полный линейный перебор `records` (862 города / 1745 строк), хотя все эти ключи уже предрассчитаны в `recordsByFoldedName`.
2. В `ContactsTableView` цикл догрузки `displayedContactCount` (`0 → +120` каждые `12 ms`) многократно перерисовывает весь `body`, включая двойной пересчёт опций фильтров на каждый рендер, а в `contactRow` и `CRMStore.upcomingBirthdayContactIDs` на каждую строку заново строятся `Set` и линейный поиск.
3. При редактировании выбранного контакта `handleContactListMutation` ставит `hasPendingListRefresh = true`, и при сбросе фильтров `flushPendingListRefreshIfNeeded()` синхронно вызывает полный `refreshAllContacts()` с `group_concat(i.content)` и `SearchNormalizer.indexableText` для всех контактов на Main Thread.

## Цель
Убрать фризы Main Thread при сбросе фильтров без изменения логики фильтрации, сортировки, дедупликации и без поломки существующих тестов.

## Шаг 1 — `CityCatalog.swift` и `CRMStore.swift` (данные и кэши)
1. **`app/Sources/Services/CityCatalog.swift` (L174–186):**
   - Удалить избыточный fallback-цикл `if matches.isEmpty { matches = records.filter ... }` — `recordsByFoldedName` (L54–70) уже содержит все те же ключи.
   - Убедиться, что существующие тесты `CityCatalog.canonicalize` (включая неизвестный город) проходят без изменений.
2. **`app/Sources/Services/CRMStore.swift`:**
   - Закэшировать `upcomingBirthdayContactIDs: Set<Int64>` и `upcomingBirthdaysByContactId: [Int64: UpcomingBirthday]`, обновляя их один раз при присвоении `self.upcomingBirthdays = birthdays` в `startMainObservation()` (L295), вместо пересчёта `Set` в вычисляемом свойстве (L172–174).
   - Заменить `hasPendingListRefresh` (`Bool`, L66) на множество изменённых ID `@ObservationIgnored private var pendingListRefreshContactIDs: Set<Int64> = []`, оставив совместимое вычисляемое свойство `var hasPendingListRefresh: Bool { !pendingListRefreshContactIDs.isEmpty }`.
   - В `handleContactListMutation(for: contactId)` (L826–832) добавлять `contactId` в `pendingListRefreshContactIDs` (вместо флага `true`).
   - Добавить `refreshContactListItems(ids: Set<Int64>)` (или цикл по `fetchContactListItem(id:in:)` внутри одного `dbWriter.read`, с одним `contactListRevision &+= 1` в конце) и вызывать его из `flushPendingListRefreshIfNeeded()` (L796–799) вместо полного `refreshAllContacts()`.
   - `refreshAllContacts()` оставить синхронным (используется в `loadDemoData()` L772, `rebuildFullSearchIndex()` L837 и явном тесте `AssKickCoreTests.swift` L612) — при необходимости добавить очистку `pendingListRefreshContactIDs.removeAll()` в `refreshAllContacts()` (L790).
   - **Не менять** контракт `hasPendingListRefresh` и синхронный инкремент `contactListRevision` после `flushPendingListRefreshIfNeeded()` / `contactListQueryDidChange()` — на них опираются тесты в `AssKickCoreTests.swift` (L572–614).

## Шаг 2 — `ContactsTableView.swift` (UI и рендеринг)
1. **Кэш опций фильтров (L379–496):**
   - Кэшировать вычисленные опции (`location`, `relationship`, `stage`, `interest`) в `@State` структуре (пересчёт только при старте / смене `store.contactListRevision`, не на каждый вызов `body` и не дважды на `label:`/`options:`).
   - Для `locationFilterOptions` при наличии выбранных значений из `locationFilter`, которых нет в кэше (count `0`), дописывать только их из маленького `Set` без повторного обхода `store.allContacts`.
   - Проверить, что счётчики, `(Пусто)` и `selectionLabel` ведут себя точно так же.
2. **Отказ от шторма батчинга (L12, L105, L358–376, L1227–1229):**
   - Убрать сброс `displayedContactCount = 0` и цикл `while displayedContactCount < result.count` с шагом `120` каждые `12 ms`.
   - Передавать `filteredContacts` напрямую в `List(filteredContacts, selection: $displayedContactSelection)` (macOS `List` поверх `NSTableView` сам виртуализирует видимые строки) и обновлять `filteredContacts = result` одним `withTransaction(Transaction(animation: nil))`.
3. **Облегчение `contactRow` (L254–313, L994–998):**
   - Брать `isUpcomingBirthday` и `birthdayEntry` из закэшированных `store.upcomingBirthdayContactIDs` и `store.upcomingBirthdaysByContactId[contactId]` (без линейного `first(where:)`).
   - Сохранять опорную дату `relativeReferenceDate = Date()` на момент обновления `filteredContacts`, чтобы не создавать новый `Date()` в каждой строке.

## Ограничения
- Не менять схему БД, `sql/`, `DatabaseManager.swift`, `CountryCatalog.swift`, `CoralOrders*`, `DatabaseBackupService.swift`, `Makefile` и подпись.
- Не добавлять внешние зависимости.
- Не читать целиком крупные файлы, кроме указанных диапазонов строк.
- Комментарии в коде — на английском. UI-тексты оставить на русском.
- Не дописывать отчёт о выполнении в `tasks/*.md`.

## Проверки
- После Шага 1: `make test` (все существующие тесты, включая `AssKickCoreTests` L572–614 и тесты `CityCatalog.canonicalize`, должны пройти).
- После Шага 2: `make test`, `make build`, `make verify-sign` (`Authority=AssKick Local Code Signing`, без `Signature=adhoc`).
- Ручная проверка: выбрать фильтр → поправить поле/добавить заметку у открытого контакта → нажать «Сбросить все» и убедиться, что шарик не появляется.
