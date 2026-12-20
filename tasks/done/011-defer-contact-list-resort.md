# Задача 011: Неподвижный список контактов при записи взаимодействия

## Контекст и проблема
- Сейчас при добавлении взаимодействия у открытого в инспекторе контакта сразу обновляется строка в `allContacts` и увеличивается `contactListRevision`, из-за чего `ContactsTableView` заново фильтрует и пересортировывает таблицу.
- При сортировке по дате последнего контакта (или активном фильтре по давности) карточка сразу улетает, прокрутка и фокус сбиваются, и неудобно последовательно проходить по людям в списке.

## Цель
- При записи взаимодействия у текущего выбранного контакта:
  1. запись **сразу** сохраняется в SQLite без лишних полных чтений таблицы контактов;
  2. инспектор справа (`InspectorStore`) обновляется **сразу**;
  3. список контактов слева (`allContacts`, `contactListRevision`, порядок строк, позиция прокрутки и положение выбранного контакта) **не меняется** ни сразу после сохранения, ни при последующем переключении на другой контакт.
- Перечитывание и пересортировка списка выполняются только при смене раздела сайдбара, сортировки, поиска/фильтров или при явном обновлении списка (а также при создании нового контакта).
- В эту задачу НЕ входят: изменение схемы БД, добавление новых режимов сортировки, изменение логики синхронизации Coral Club, создание новых сложных элементов UI.
- Все комментарии в коде писать исключительно на английском языке.

## Шаги реализации

### 1. Разведка обсерверов и точек входа
- Проверить `startMainObservation()` (`mainCancellable`) в `CRMStore.swift` и подтвердить, что запись в таблицу взаимодействий не перезаписывает `allContacts` и не увеличивает `contactListRevision`. Если есть скрытые подписки/наблюдатели, влияющие на список при записи взаимодействий, отразить это в отчёте.
- Найти все точки входа для записи/изменения взаимодействий (включая `CRMStore.addInteraction` и `CRMStore.saveQuickCapture`).
- Проверить, как в `ContactsTableView` работает `.task(id: contactFilterRequest)` и вызов `updateFilteredContacts()`, а также есть ли в UI кнопка/команда ручного обновления списка (`refreshAllContacts()`).

### 2. Лёгкий флаг отложенного обновления в `CRMStore`
- Добавить в `CRMStore.swift` свойство:
  - `@ObservationIgnored private(set) var hasPendingListRefresh = false`
  - Так как свойство помечено `@ObservationIgnored`, его изменение не должно вызывать перерисовку `ContactsTableView`.
- Добавить методы:
  - `func flushPendingListRefreshIfNeeded()` — если `hasPendingListRefresh == true`, вызывает `refreshAllContacts()` (который перечитывает список из БД и сбрасывает `hasPendingListRefresh = false`). Если `false` — ничего не делает.
  - `func contactListQueryDidChange()` — вызывает `flushPendingListRefreshIfNeeded()`.
- В `refreshAllContacts()` сбрасывать `hasPendingListRefresh = false` (до или сразу после успешного обновления `allContacts` и `contactListRevision`).

### 3. Путь сохранения взаимодействий
- **Не** вызывать `fetchContactListItems(in: db)` на пути сохранения взаимодействия.
- **`CRMStore.addInteraction(...)`:**
  - Записать взаимодействие в SQLite.
  - Если `result.inserted` и `contactId == selectedContactId`: выставить `hasPendingListRefresh = true` и **не** вызывать `refreshContactListItem` / `refreshAllContacts`.
  - Если контакт не выбран (`contactId != selectedContactId`): оставить существующий точечный `refreshContactListItem(contactId:)`.
  - Если `result.inserted == false` (дубль/без вставки): ничего лишнего не перечитывать.
  - Сразу вызвать `inspectorStore.reloadSelectedContact()`.
- **`CRMStore.saveQuickCapture(...)`:**
  - Сохранить транзакцию в SQLite (определить, создавался ли новый контакт и были ли вставлены взаимодействия).
  - Если обновлялся **существующий** контакт (`contactId != nil`), были вставлены взаимодействия (`insertedInteraction == true`) и `selectedContactId == result.contactId`: выставить `hasPendingListRefresh = true` и **не** вызывать `refreshContactListItem` / `refreshAllContacts`.
  - Если **создан новый** контакт (`contactId == nil`) или взаимодействия не вставлялись (менялись только поля карточки) либо обновлялся невыбранный контакт: оставить `refreshContactListItem(contactId: result.contactId)`.
  - Если `selectedContactId == result.contactId`, сразу вызвать `inspectorStore.reloadSelectedContact()`.

### 4. Переключение контакта
- В `CRMStore.selectContact(_ id: Int64?)` вызывать только `inspectorStore.selectContact(id)` (при изменении `id`).
- **Не** менять `allContacts`, **не** увеличивать `contactListRevision` и **не** сбрасывать `hasPendingListRefresh`.
- Проверить в `ContactsTableView`, что переключение контакта `A → B` или `A → nil` не запускает пересчёт/пересортировку таблицы и не сдвигает прокрутку.

### 5. Когда список реально перечитывается и пересортировывается
- В `CRMStore.swift` вызывать `flushPendingListRefreshIfNeeded()` при изменении:
  - `sidebarSelection` (в `didSet`, если значение изменилось);
  - `sortOption` (в `didSet`, если значение изменилось);
  - `sortAscending` (в `didSet`, если значение изменилось).
- В `ContactsTableView.swift` сбрасывать отложенное обновление через `store.contactListQueryDidChange()` при изменении поиска или любого фильтра (`searchText`, `locationFilter`, `relationshipFilter`, `stageFilter`, `interestFilter`, `hideDoNotDisturb`).
  - Проверить, чтобы это не вызывало двойной прогон `updateFilteredContacts()` в `.task(id: contactFilterRequest)` (если лучше подгрузить актуальные данные один раз перед пересчётом или перечитывать внутри `updateFilteredContacts()`, выбрать самый простой и чистый вариант без лишнего пересчёта).
- Убедиться, что существующая кнопка/команда ручного обновления (если она есть в UI) вызывает `refreshAllContacts()`.

### 6. Границы и компромиссы
- До явного обновления или смены фильтра/сортировки строка контакта в самом списке может показывать прежнюю дату последнего контакта — это намеренно, чтобы строка не перерисовывалась и таблица не сдвигалась. Справа в инспекторе дата и история всегда актуальны сразу.
- Логирование (если понадобится) — только `os.Logger` (subsystem `com.galyuk.asskick.app`), безопасные ID и булевы флаги с `privacy: .public`, без ФИО, заметок и секретов.

## Критерии приёмки
- [ ] В `AssKickCoreTests.swift` добавлены unit-тесты (на in-memory БД, без реальной БД пользователя):
  - `addInteraction` для выбранного контакта сохраняет запись в БД и обновляет инспектор, при этом `allContacts` и `contactListRevision` не меняются, `hasPendingListRefresh == true`;
  - `saveQuickCapture` для существующего выбранного контакта со вставленным взаимодействием сохраняет запись и обновляет инспектор, `allContacts` и `contactListRevision` не меняются, `hasPendingListRefresh == true`;
  - `saveQuickCapture` при создании нового контакта сразу добавляет его в `allContacts`;
  - `saveQuickCapture` для существующего контакта без новых взаимодействий (правка полей карточки) сразу обновляет строку в `allContacts`;
  - `selectContact(B)` и `selectContact(nil)` не меняют `allContacts`, `contactListRevision` и `hasPendingListRefresh`;
  - смена `sidebarSelection`, `sortOption`, `sortAscending`, вызов `contactListQueryDidChange()` и явный `refreshAllContacts()` перечитывают список и сбрасывают `hasPendingListRefresh = false` (и при `hasPendingListRefresh == false` смена фильтра/сортировки не делает лишнего `refreshAllContacts()`).
- [ ] На сохранении взаимодействия нет вызова `fetchContactListItems(in: db)`.
- [ ] В `ContactsTableView` нет лишнего двойного прогона `updateFilteredContacts()` при смене фильтра (либо явно описано, почему это безопасно и не создаёт лага).
- [ ] `xcodegen generate` (если менялся состав файлов), `make test`, `make build` (с `make sign`) и `make verify-sign` проходят (`Authority=AssKick Local Code Signing`, без `Signature=adhoc`).

## Отчёт агента
- **Статус:** выполнено; отложенное обновление расширено на все изменения выбранного существующего контакта, его телефонов, взаимодействий и напоминаний.
- **Проверка `startMainObservation()` и других путей изменения:** наблюдение читает взаимодействия для счётчика касаний за сегодня, но не присваивает `allContacts` и не увеличивает `contactListRevision`. В `CRMStore` прямые изменения кэша/ревизии находятся в начальной загрузке, `refreshAllContacts()` и `refreshContactListItem()`. `loadDemoData()` и `rebuildFullSearchIndex()` делают полный refresh. `NewContactSheet` немедленно обновляет созданную/слитую запись. Вью инспектора меняют существующий контакт через `updateContact`, телефоны и напоминания — через методы `CRMStore`; других прямых обновлений контактов из вью/сторов не найдено. `dismissSuggestion()` меняет только статус предложения. `mergeSuggestion()` выполняет настоящее слияние и удаляет вторичный контакт; обе строки обновляются немедленно. Отдельного пути удаления контакта из стора/вью нет (есть только DB-метод `DatabaseManager.deleteContact`).
- **Инвентаризация десяти прежних вызовов `refreshContactListItem(contactId:)`:**

  | Строка из запроса | Метод / ветка | Поведение |
  |---:|---|---|
  | 289 | `updateContact` | Существующий выбранный — defer через хелпер; невыбранный — точечный refresh. Новый контакт — immediate. |
  | 300 | `addPhone` | Хелпер: выбранный — defer, невыбранный — immediate. |
  | 314 | `deletePhone` | Хелпер: выбранный — defer, невыбранный — immediate. |
  | 345 | `addInteraction` | При фактической вставке — хелпер; дубль без вставки не обновляет список. |
  | 369 | `addReminder` | Хелпер: выбранный — defer, невыбранный — immediate. |
  | 383 | `toggleReminderDone` | Хелпер: выбранный — defer, невыбранный — immediate. |
  | 396 | `deleteReminder` | Хелпер: выбранный — defer, невыбранный — immediate. |
  | 582 | `mergeSuggestion`, первичный контакт | Immediate: изменяется запись при слиянии. |
  | 583 | `mergeSuggestion`, вторичный контакт | Immediate: контакт удаляется из состава списка; при отсутствии контактов предложение лишь отклоняется. |
  | 844 | `saveQuickCapture` | Существующий контакт — хелпер даже без новых взаимодействий; новый (`contactId == nil`) — immediate. |

- **Обновление инспектора:** существующие пути после записи продолжают сразу обновлять инспектор через `updateContact` или `reloadSelectedContact()`. Добавлены проверки полей контакта, степени знакомства, этапа, телефона и напоминания.
- **Единый хелпер:** `handleContactListMutation(for:)` помечает список ожидающим обновления для выбранного контакта и выполняет точечный refresh для невыбранного. Используется в `updateContact`, телефонах, фактически вставленном взаимодействии, напоминаниях и для любого обновления существующего контакта через `saveQuickCapture`.
- **Перечитывание списка:** отложенные изменения сбрасываются только при смене раздела/сортировки/поиска/фильтра или явном `refreshAllContacts()`. Создание нового контакта и слияние с удалением вторичного остаются немедленными.
- **Покрытые точки входа:** тесты проверяют правку полей выбранного контакта, добавление/удаление телефона, добавление/переключение/удаление напоминания, быстрый захват существующего выбранного контакта без новых взаимодействий, правку невыбранного и создание нового контакта. Проверены сохранение в in-memory БД, немедленное обновление инспектора, неизменность `allContacts`/`contactListRevision` и сброс флага при query/sort/sidebar/явном refresh.
- **`ContactsTableView`:** в этой части задачи файл не менялся; предыдущее поведение фильтра с debounce и отменой устаревшего прохода сохранено.
- **Проверки (`make test`, `make build`, `make verify-sign`):** `make test` — 51 тест, 0 ошибок; `make build` — успешно, приложение подписано через `make sign`; `make verify-sign` — `Authority=AssKick Local Code Signing`, `Signature=adhoc` отсутствует.
- **Открытые вопросы / замечания:** нет.