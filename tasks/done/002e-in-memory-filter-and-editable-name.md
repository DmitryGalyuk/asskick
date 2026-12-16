# Task 002e: In-Memory фильтрация списка контактов и редактирование имени с обновлением FTS5

## Контекст
- Прочитать `AGENTS.md`, `sql/schema.sql`, `app/Sources/Models/Contact.swift`, `app/Sources/Database/DatabaseManager.swift`, `app/Sources/Services/CRMStore.swift`, `app/Sources/Views/ContactsTableView.swift` и `app/Sources/Views/ContactInspectorView.swift`.
- Проблемы:
  1. Поиск и фильтрация в списке контактов при каждом изменении запроса (особенно при стирании текста до пустой строки) обращаются к SQLite и заново вычитывают всю базу (~1 830+ записей), вызывая микрофризы интерфейса.
  2. Имя контакта в `ContactInspectorView` заблокировано от редактирования, хотя после импорта из Excel многие имена требуют ручной правки.

## Что нужно сделать

### 1. In-Memory кэш списка контактов и мгновенная фильтрация (`CRMStore.swift`)
- Хранить в `CRMStore` полный массив лёгких элементов списка `allContacts: [ContactListItem]` (загружается из SQLite один раз при старте приложения и после импорта).
- В `ContactListItem` включить все поля, нужные для отображения строки таблицы и фильтрации (этап, уровень отношений, интересы продукт/бизнес, `do_not_touch`, страна, город, дата последнего касания, ближайшее напоминание, дата создания), а также предвычисленную строку `searchBlob: String` в `.lowercased()`, собранную из:
  - имени контакта;
  - телефонов (`contact_phones`), Instagram, Telegram, LinkedIn/соцсетей;
  - страны, города, тегов/меток;
  - текста досье (`dossier_summary`) и текста взаимодействий (`interactions`).
- **Фильтрация без обращений к SQLite:**
  - При вводе текста в строку поиска, стирании символов (включая возврат к пустой строке), переключении быстрых фильтров или умных списков фильтровать `allContacts` исключительно в памяти (`filteredContacts`) без SQL-запросов и без тяжелой перезагрузки из базы.
  - Разбивать поисковый запрос по пробелам на токены (`query.lowercased().split(separator: " ")`) и проверять `tokens.allSatisfy { item.searchBlob.contains($0) }` — это даст мгновенный поиск по комбинации «имя + город + заметка» даже на 10 000 контактах.

### 2. Редактирование имени контакта в `ContactInspectorView.swift`
- Сделать имя контакта в шапке `ContactInspectorView` редактируемым `TextField` (сохранение по `onSubmit`, потере фокуса или короткому дебаунсу при вводе, аналогично остальным полям карточки).
- Валидировать, чтобы пустое имя не затирало запись в базе (при пустой строке возвращать предыдущее значение).

### 3. Точечное обновление FTS5 и In-Memory массива при правке контакта
- В `DatabaseManager` / `CRMStore` реализовать метод обновления индекса для одного контакта `reindexContact(contactId: Int64, in db: Database)` (вызывается внутри транзакции при сохранении имени, города, телефонов, соцсетей, досье или нового касания):
  - удаляет старую строку из `search_index` по `contact_id` и вставляет актуальную с новым именем и связанными данными;
  - после коммита точечно обновляет соответствующий элемент `ContactListItem` (включая его `searchBlob` и `displayName`) в массиве `allContacts` и переприменяет текущий фильтр в памяти без перечитывания всей таблицы `contacts`.
- Также добавить метод полного перестроения индекса `rebuildFullSearchIndex()` (и пункт в меню приложения «База данных → Перестроить поисковый индекс») на случай массовых внешних правок.

## Критерии приёмки
- [x] Ввод текста в поиск и быстрое стирание запроса до пустой строки работают мгновенно без обращений к SQLite на каждый символ.
- [x] Имя контакта можно изменить прямо в `ContactInspectorView`; новое имя сохраняется в SQLite, сразу обновляется в таблице слева и находится через поиск.
- [x] `cd app && xcodegen generate && xcodebuild test -scheme AssKickApp -destination 'platform=macOS'` проходит без ошибок.

## Отчёт о выполнении
- **Сделано:** Добавлен кэш `allContacts` с предвычисленным `searchBlob`; фильтрация выполняется в отменяемой фоновой задаче с объединением быстрых изменений ввода, а большой список публикуется в интерфейс небольшими порциями. Имя сохраняется по Enter или кнопке, а обновление модели инспектора не перезагружает экран и не сбрасывает фокус. Добавлены точечная переиндексация контакта/касания и обновление элемента кэша, полное перестроение FTS5 и команда меню «База данных → Перестроить поисковый индекс».
- **Изменённые файлы:** `app/Sources/Models/ContactListItem.swift`, `app/Sources/Models/Enums.swift`, `app/Sources/Database/DatabaseManager.swift`, `app/Sources/Services/CRMStore.swift`, `app/Sources/Services/SmartListSQLService.swift`, `app/Sources/Views/ContactInspectorView.swift`, `app/Sources/Views/ContactsTableView.swift`, `app/Sources/Views/MainSplitView.swift`, `app/Sources/Views/NewContactSheet.swift`, `app/Sources/AssKickApp.swift`, `app/Tests/AssKickCoreTests.swift`.
- **Нюансы / Техдолг:** После массовых внешних изменений базы следует вызвать `refreshAllContacts()`; пункт перестроения индекса в меню также обновляет кэш. Проверка после исправления: `xcodegen generate` и `xcodebuild test -scheme AssKickApp -destination 'platform=macOS'` — успешно, 12 тестов без ошибок.