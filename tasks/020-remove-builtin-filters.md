# 020 — Удаление встроенных фильтров в сайдбаре и одноразового `import_excel.py`

## Контекст
В секции сайдбара «База контактов» сейчас зашиты 5 жёстких фильтров:
- `warmProduct` («Тёплые (продукт)»)
- `warmBusiness` («Тёплые (бизнес)»)
- `clients` («Клиенты»)
- `partners` («Партнёры»)
- `stale30Days` («Давно не касались (30+ дн.)»)

Они дублируют верхнюю панель фильтров и пользовательские смарт-списки (`smart_lists`). Секция должна содержать только «Все контакты» и пользовательские смарт-списки (плюс кнопку `+` для создания нового списка).


## Цель
1. Удалить 5 встроенных фильтров (`.warmProduct`, `.warmBusiness`, `.clients`, `.partners`, `.stale30Days`) из модели навигации, сайдбара, фильтрации списка, генератора SQL и тестов.
2. Сохранить без изменений секции «Фокус» (`todayTasks`, `upcomingBirthdays`, `mergeSuggestions`), мероприятия (`event`), «Все контакты» (`allContacts`), смарт-списки (`smartList`), верхнюю панель фильтров и кнопку «Сохранить как список».

## Порядок работы

### 1. Инвентаризация (до правок)
Прочитай `AGENTS.md` и найди все упоминания `warmProduct`, `warmBusiness`, `.clients`, `.partners`, `stale30Days`, `staleCutoff` и `import_excel` по всему репозиторию (кроме `tasks/done/`).

### 2. Код Swift
- **`app/Sources/Services/CRMStore.swift`:**
  - В `enum SidebarSelection` удалить кейсы: `warmProduct`, `warmBusiness`, `clients`, `partners`, `stale30Days`.
  - Оставить: `todayTasks`, `upcomingBirthdays`, `mergeSuggestions`, `event(Int64)`, `allContacts`, `smartList(Int64)`.
- **`app/Sources/Views/MainSplitView.swift`:**
  - В секции `"База контактов"` удалить 5 строк `Label(...)` с тегами удалённых кейсов.
  - Оставить строку `"Все контакты"`, `ForEach(store.smartLists)` с контекстным меню и заголовок с кнопкой `+` («Создать умный список»).
  - Секции `"Фокус"`, `"Активные мероприятия"` и `"Прошедшие мероприятия"` не менять.
- **`app/Sources/Views/ContactsTableView.swift`:**
  - В `navigationTitle` удалить ветки для 5 удалённых кейсов.
  - В `ContactListFiltering.filter(_:request:)` удалить ветки для 5 удалённых кейсов и неиспользуемую переменную `staleCutoff`.
  - Верхнюю панель фильтров, `contactRow`, `eventSmartMatchList` и кнопку «Сохранить как список» не менять.
- **`app/Sources/Services/SmartListSQLService.swift`:**
  - В `buildFilterSQL(...)` удалить 5 удалённых кейсов из `switch sidebarSelection` (оставить `case .smartList:` и `default: break`).

### 3. Тесты (`app/Tests/AssKickCoreTests.swift`)
- В `testPendingListRefreshFlushesOnlyOnQueryOrExplicitRefresh` заменить `store.sidebarSelection = .warmProduct` на `store.sidebarSelection = .upcomingBirthdays`, чтобы сохранить проверку сброса `hasPendingListRefresh` при переключении раздела сайдбара.
- Убедиться, что после удаления 5 кейсов все тесты компилируются и проходят.

## Ограничения
- **Без миграций БД** — реальную базу `~/Library/Application Support/AssKick/asskick.db` и таблицу `smart_lists` не трогать.
- **Не менять** секции «Фокус» (включая `upcomingBirthdays`), мероприятия, верхнюю панель фильтров и вёрстку `contactRow`.
- **Не трогать** `make cert`, `make sign`, `make verify-sign`, Keychain и сертификаты; не переключаться на `--sign -`.
- Комментарии, идентификаторы и логи — на английском; UI и отчёт — на русском. Без новых зависимостей.

## Критерии готовности
1. Поиск по `app/` и `connectors/` (кроме `tasks/`) не находит ссылок на `warmProduct`, `warmBusiness`, `stale30Days`, `staleCutoff`, `import_excel`.
2. В секции «База контактов» остались только «Все контакты», смарт-списки пользователя и кнопка `+`.
3. `make test` проходит полностью (0 failures).
4. `make build` собирает и подписывает приложение (`make sign`).
5. `make verify-sign` подтверждает `Authority=AssKick Local Code Signing` и отсутствие `Signature=adhoc`.

## Формат отчёта
- Статус (`Выполнено` / `Есть замечания`).
- Список изменённых и удалённых файлов.
- Подтверждение отсутствия оставшихся ссылок на удалённые кейсы
- Вывод проверок: `make test` (число тестов), `make build`, `make verify-sign`.
- Короткий чек-лист ручной проверки в UI: в «Базе контактов» видны только «Все контакты» и твои смарт-списки; «Фокус», мероприятия и сохранение фильтра как нового смарт-списка работают как прежде.

## Отчёт о выполнении
- **Статус:** Выполнено
- **Изменённые файлы:**
  - `app/Sources/Services/CRMStore.swift` (`-5`): из `enum SidebarSelection` удалены кейсы `warmProduct`, `warmBusiness`, `clients`, `partners`, `stale30Days`.
  - `app/Sources/Views/MainSplitView.swift` (`-15`): из секции «База контактов» удалены 5 строк `Label(...)` с тегами удалённых кейсов; сохранены «Все контакты», `ForEach(store.smartLists)` с контекстным меню и кнопка `+`.
  - `app/Sources/Views/ContactsTableView.swift` (`-18`): удалены 5 веток в `navigationTitle`, 5 веток в `ContactListFiltering.filter(_:request:)` и неиспользуемая переменная `staleCutoff`.
  - `app/Sources/Services/SmartListSQLService.swift` (`-10`): удалены 5 веток в `switch sidebarSelection` внутри `buildFilterSQL(...)`.
  - `app/Tests/AssKickCoreTests.swift` (`+1/-1`): в `testPendingListRefreshFlushesOnlyOnQueryOrExplicitRefresh` заменено `store.sidebarSelection = .warmProduct` на `store.sidebarSelection = .upcomingBirthdays`.
- **Удалённые файлы:** нет (`connectors/import_excel.py` уже отсутствовал в репозитории до начала задачи).
- **Проверка оставшихся ссылок (`rg` вне `tasks/`):**
  - `warmProduct`, `warmBusiness`, `stale30Days`, `staleCutoff`, `.clients`, `.partners`, `case clients`, `case partners` — **0 совпадений** в `app/`, `connectors/`, `sql/`, `docs/`.
  - `import_excel` — **0 совпадений** в `app/`, `connectors/`, `sql/`, `docs/`; единственное упоминание вне `tasks/` осталось в `AGENTS.md` (строка 10, описание проекта — файл не изменялся как выходящий за рамки задачи).
- **Ограничения соблюдены:** миграции БД не добавлялись, реальная база, `Makefile`, Keychain и сертификаты не затрагивались, секция «Фокус», мероприятия, `allContacts`, `smart_lists`, верхняя панель фильтров и `contactRow` не изменялись.
- **Результаты проверок:**
  - `make test`: **TEST SUCCEEDED** — Executed **74 tests**, with **0 failures** (0 unexpected) in 1.712 (1.744) seconds.
  - `make build`: **BUILD SUCCEEDED** — подписано через `make sign CONFIG=Debug` (`AssKick Local Code Signing`).
  - `make verify-sign`:
    - `valid on disk`, `satisfies its Designated Requirement`
    - `Identifier=com.galyuk.asskick.app`
    - `CDHash=26530e344ab8e08a3c7859a23b3ac7bcd51ed913`
    - `Authority=AssKick Local Code Signing`
    - `TeamIdentifier=not set`
    - `Signature=adhoc` отсутствует.
- **Чек-лист ручной проверки в UI:**
  - [ ] В секции сайдбара «База контактов» отображаются только «Все контакты», пользовательские смарт-списки и кнопка `+`.
  - [ ] Секция «Фокус» («Задачи на сегодня», «Ближайшие дни рождения», «Потенциальные дубли») работает как прежде.
  - [ ] Активные и прошедшие мероприятия, верхняя панель фильтров, `contactRow` и кнопка «Сохранить как список» работают как прежде.
