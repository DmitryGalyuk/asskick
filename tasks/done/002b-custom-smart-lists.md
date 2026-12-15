# Task 002b: Пользовательские умные списки (Smart Lists) и фильтр по реакции на предложения

## Контекст
- Прочитать `AGENTS.md`, `docs/DECISIONS.md` и текущую реализацию `DatabaseManager.swift`, `CRMStore.swift`, `MainSplitView.swift`, `ContactsTableView.swift`.

## Что нужно сделать

### 1. Миграция БД (`DatabaseManager.swift` / `DatabaseMigrator`)
- Добавить последовательную миграцию `v2_smart_lists`, создающую таблицу:

```sql
  CREATE TABLE IF NOT EXISTS smart_lists (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      title TEXT NOT NULL,
      icon TEXT NOT NULL DEFAULT 'line.3.horizontal.decrease.circle',
      sql_query TEXT NOT NULL,
      sort_order INTEGER NOT NULL DEFAULT 0,
      created_at INTEGER NOT NULL
  );

```

* При первом применении миграции засеять 2–3 полезных стартовых списка как примеры (например: «Позитив на предложение» с `SELECT DISTINCT contact_id FROM offers WHERE reaction = 'positive'`, «Без предложений» с `SELECT id FROM contacts WHERE id NOT IN (SELECT DISTINCT contact_id FROM offers)`).

### 2. Безопасное выполнение кастомных SQL-списков (`CRMStore.swift`)

* Реализовать выполнение `sql_query` из таблицы `smart_lists`:
* Валидация перед запуском: разрешены только read-only запросы (`SELECT` или `WITH`), запрещены любые мутирующие ключевые слова (`INSERT`, `UPDATE`, `DELETE`, `DROP`, `ALTER`, `ATTACH`, `PRAGMA`).
* Запрос должен возвращать один столбец с `id` контакта (`Int64`). По полученным ID загружать полные карточки контактов с сохранением работы локального текстового поиска (`FTS5`) поверх выбранного списка.
* Обрабатывать синтаксические ошибки SQL мягко (показывать понятное сообщение в UI вместо падения приложения).



### 3. Расширение панели фильтров и сохранение в список (`ContactsTableView.swift`)

* Добавить в панель быстрых фильтров селектор **«Реакция на предложение»**: `Все`, `Позитивно (positive)`, `Возражение (objection)`, `Без ответа (no_reply)`, `Ещё не предлагал`.
* Когда активен любой фильтр или поисковый запрос, показывать рядом кнопку **«Сохранить как список»**, которая открывает модалку создания `SmartList` с уже сгенерированным эквивалентным `SELECT`-запросом.

### 4. Управление списками в сайдбаре (`MainSplitView.swift` + `SmartListEditorSheet.swift`)

* В разделе «База» левого сайдбара отображать сохранённые записи из `smart_lists` с живым счётчиком найденных контактов и кнопкой `+` для создания нового списка.
* Создать модальное окно `SmartListEditorSheet.swift`:
* Поля: Название, выбор SF Symbol иконки (набор из 8–10 подходящих иконок), многострочный редактор SQL-запроса (`monospaced` шрифт) с подсказкой схемы таблиц (`contacts`, `offers`, `interactions`, `event_participants`, `reminders`).
* Кнопка **«Проверить запрос»**: выполняет SQL и сразу показывает `Найдено контактов: N` (или текст ошибки SQLite).


* Добавить контекстное меню (`.contextMenu`) на пункты пользовательских списков в сайдбаре: «Редактировать» и «Удалить».

## Критерии приёмки

* [x] Существующая база `asskick.db` обновляется через `DatabaseMigrator` без потери данных.
* [x] Можно создать новый список как из панели фильтров, так и написав произвольный `SELECT` с `JOIN` к `offers` или `interactions`.
* [x] Попытка ввести `DELETE` или `DROP` в редакторе блокируется валидатором с понятным предупреждением.
* [x] `cd app && xcodegen generate && xcodebuild test -scheme AssKickApp -destination 'platform=macOS'` проходит без ошибок.

## Отчёт о выполнении

* **Сделано:**
  * Добавлена модель `SmartList` и последовательная миграция `v2_smart_lists` в `DatabaseManager.swift` (таблица `smart_lists` + автозаполнение 3 стартовых списков при первом применении: «Позитив на предложение», «Без предложений», «Возражения по предложениям»).
  * Реализован `SmartListSQLService`: строгая валидация read-only SQL (разрешены только одиночные `SELECT`/`WITH`, блокируются `INSERT`/`UPDATE`/`DELETE`/`DROP`/`ALTER`/`ATTACH`/`PRAGMA` и т.д. и множественные `;`-инструкции с учётом строковых литералов и комментариев), проверка ровно 1 целочисленного столбца `Int64`, фильтрация по существующим контактам, мягкая обработка синтаксических ошибок SQLite и генератор эквивалентного `SELECT`-запроса (`buildFilterSQL`) по активным фильтрам.
  * В `CRMStore` добавлены `SidebarSelection.smartList(Int64)`, реактивное наблюдение `smart_lists` и `offers` через `GRDB.ValueObservation` (живые счётчики, изоляция ошибок SQL по каждому списку), предпросмотр `previewSmartListSQL` и CRUD (`createSmartList`, `updateSmartList`, `deleteSmartList`).
  * В `ContactsTableView` добавлен селектор «Реакция на предложение» (`Все`, `Позитивно (positive)`, `Возражение (objection)`, `Без ответа (no_reply)`, `Ещё не предлагал`), кнопка «Сохранить как список» при наличии активных фильтров или поиска, а также сохранена работа `FTS5` и быстрых фильтров поверх выбранного умного списка.
  * В `MainSplitView` и `SmartListEditorSheet` добавлены отображение пользовательских списков в разделе «База контактов» с живым счётчиком, кнопка `+`, `.contextMenu` («Редактировать» / «Удалить»), выбор из 10 иконок SF Symbols, `monospaced`-редактор SQL со схемой таблиц (`contacts`, `offers`, `interactions`, `event_participants`, `reminders`) и кнопкой «Проверить запрос».
  * Добавлены 3 новых unit-теста в `AssKickCoreTests` (миграция v1→v2, безопасность SQL-валидатора, выполнение `JOIN` + `FTS5` и генерация SQL из фильтров); все 10/10 тестов прошли успешно.
* **Изменённые файлы:**
  * `app/Sources/Models/SmartList.swift` (новый)
  * `app/Sources/Services/SmartListSQLService.swift` (новый)
  * `app/Sources/Views/SmartListEditorSheet.swift` (новый)
  * `app/Sources/Database/DatabaseManager.swift`
  * `app/Sources/Services/CRMStore.swift`
  * `app/Sources/Views/MainSplitView.swift`
  * `app/Sources/Views/ContactsTableView.swift`
  * `app/Tests/AssKickCoreTests.swift`
  * `tasks/002b-custom-smart-lists.md`
* **Нюансы / Техдолг:**
  * Встроенная функция `LOWER()` в SQLite регистронезависима только для ASCII, поэтому в `SmartListSQLService.buildFilterSQL` фильтр локации генерирует условие с проверкой как исходного регистра, так и `LOWER(...)` для корректной работы с кириллическими названиями городов (например, «Варшава»).
