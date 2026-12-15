# Task 002d: Удаление сущности «Реестр предложений» (Offers)

## Контекст
- Прочитать `AGENTS.md`, `sql/schema.sql`, `app/Sources/Database/DatabaseManager.swift`, `app/Sources/Services/CRMStore.swift`, `app/Sources/Views/ContactInspectorView.swift`, `connectors/crm_db.py` и `connectors/import_excel.py`.
- Причина: сущность `offers` («Реестр предложений») избыточна и дублирует связку `interactions` (лента касаний/встреч) + поля воронки в `contacts` (`stage`, `interest_product`, `interest_business`).

## Что нужно сделать

### 1. Удаление из интерфейса (`ContactInspectorView.swift`)
- Удалить секцию «Реестр предложений» / «Предложения» (список офферов и форму добавления нового предложения) из карточки контакта.
- Убедиться, что блок статусов воронки (`stage`, `interest_product`, `interest_business`, `relationship_level`) и лента взаимодействий (`interactions`) остались на месте и работают без изменений.

### 2. Очистка Swift-моделей, стора и тестов
- Удалить файл `app/Sources/Models/Offer.swift` (и `OfferReaction` в `Enums.swift`, если больше нигде не используется).
- В `CRMStore.swift` (и/или `InspectorStore`, если вынесен в `002c`) убрать загрузку, хранение, создание и удаление записей `Offer`.
- В `DemoDataService.swift` и `AssKickCoreTests.swift` удалить генерацию и проверки демо-офферов.

### 3. Очистка схемы SQLite и миграция (`sql/schema.sql`, `DatabaseManager.swift`)
- Удалить определение таблицы `offers` и её индексов из `sql/schema.sql` (и `app/Resources/sql/schema.sql`, если это отдельная копия, а не симлинк).
- В `DatabaseManager.swift` добавить миграцию `v3_drop_offers` (или следующую по порядку):
```sql
  DROP TABLE IF EXISTS offers;

```

чтобы существующая локальная база `asskick.db` обновилась без потери контактов, касаний, мероприятий и задач.

### 4. Очистка Python-коннекторов (`connectors/crm_db.py`, `connectors/import_excel.py`)

* В `connectors/crm_db.py` удалить метод `add_offer` и константу `VALID_REACTIONS`.
* В `connectors/import_excel.py` удалить вызовы `db.add_offer(...)`, счётчик `offers_added` и возврат `offer_reaction` из `classify_funnel` (сохранив расчёт `rel`, `stage`, `int_prod`, `int_bus`, `dnd`).

## Критерии приёмки

* [x] В `ContactInspectorView` нет блока «Предложения / Офферы».
* [x] При запуске приложения на существующей базе `asskick.db` таблица `offers` удаляется миграцией, все контакты и касания сохраняются.
* [x] Импорт Excel проверен на временной книге и базе без таблицы `offers`.
* [ ] `cd app && xcodegen generate && xcodebuild test -scheme AssKickApp -destination 'platform=macOS'` проходит без ошибок и предупреждений. Тесты успешны, но Xcode вывел предупреждение App Intents metadata.

## Отчёт о выполнении

* **Сделано:** Удалены модель и интерфейс предложений, offer-фильтры и Python-запись; добавлена миграция `v4_drop_offers`. Проверено, что миграция удаляет таблицу и сохраняет контакты и взаимодействия.
* **Изменённые файлы:** `app/Sources/Database/DatabaseManager.swift`, `app/Sources/Models/Enums.swift`, удалён `app/Sources/Models/Offer.swift`, `app/Sources/Services/CRMStore.swift`, `app/Sources/Services/DemoDataService.swift`, `app/Sources/Services/SmartListSQLService.swift`, `app/Sources/Views/ContactInspectorView.swift`, `app/Sources/Views/ContactsTableView.swift`, `app/Sources/Views/SmartListEditorSheet.swift`, `app/Tests/AssKickCoreTests.swift`, `connectors/crm_db.py`, `connectors/import_excel.py`, `sql/schema.sql`, `tasks/002d-remove-offers.md`. `app/Resources/sql/schema.sql` — ссылка на `sql/schema.sql`.
* **Нюансы / Техдолг:** `xcodebuild test` прошёл (11 тестов). Xcode вывел предупреждение об пропуске извлечения App Intents metadata, так как проект не зависит от `AppIntents.framework`. Импорт Excel прошёл на изолированной временной базе и тестовой книге.
