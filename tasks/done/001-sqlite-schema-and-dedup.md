# Task 001: Инициализация XcodeGen-проекта, БД SQLite и сервиса дедупликации

## Контекст
- Прочитать `AGENTS.md`, `sql/schema.sql`, `sql/find_matches.sql` и `docs/DECISIONS.md`.

## Что нужно сделать
1. **Конфигурация сборки (`app/project.yml`):**
   - Настроить проект `AssKick` (macOS 14.0+, Swift 5.9+) через `XcodeGen`.
   - Подключить пакет `GRDB.swift` через Swift Package Manager.
   - Настроить таргет `AssKickApp` и тестовый таргет `AssKickTests`, включив `app/Resources/sql` в ресурсы бандла.
2. **Слой базы данных (`DatabaseManager.swift`):**
   - Реализовать инициализацию SQLite в `~/Library/Application Support/AssKick/asskick.db` (с поддержкой in-memory БД для unit-тестов).
   - При первом запуске применять `sql/schema.sql`.
   - Реализовать автоматическую синхронизацию таблицы `search_index` (`FTS5`) при создании/обновлении контактов (имя, ники, досье, телефоны) и добавлении записей в `interactions`.
3. **Модели данных (`app/Sources/Models/`):**
   - Создать `GRDB`-модели (`FetchableRecord`, `PersistableRecord`) для `Contact`, `ContactPhone`, `Interaction`, `Offer`, `Event`, `EventParticipant`, `Reminder`, `MergeSuggestion`.
4. **Сервис дедупликации и базовых выборок (`DeduplicationService.swift`):**
   - Загружать и выполнять `sql/find_matches.sql` перед сохранением нового контакта.
   - Реализовать `findMatches(for input: ContactDraft) -> [DuplicateCandidate]`.
   - Реализовать `saveOrMerge(draft: ContactDraft, forceCreate: Bool)`: если найден кандидат с `confidence >= 90`, дополнять пустые поля существующей карточки и добавлять новые телефоны; если `confidence == 60` и `forceCreate == false`, возвращать список кандидатов для подтверждения в UI.
   - Реализовать выборку ближайших дней рождения `fetchUpcomingBirthdays(withinDays: Int)` с корректным переходом через границу года (декабрь -> январь).
5. **Unit-тесты (`app/Tests/`):**
   - Покрыть тестами нормализацию `@username` триггерами, поиск дублей по последним 9 цифрам телефона, поиск похожего имени через `FTS5`, идемпотентность `external_hash` в `interactions` и переход дней рождения через Новый год.

## Критерии приёмки
- [x] `cd app && xcodegen generate` и `xcodebuild test -scheme AssKickApp -destination 'platform=macOS'` проходят без ошибок.
- [x] Все unit-тесты зелёные.
- [x] Схема БД и запрос `find_matches.sql` читаются из общих файлов в `sql/` без дублирования SQL-строк в Swift-коде.

## Отчёт о выполнении
- **Сделано:**
  - Настроен `app/project.yml` для `XcodeGen` (macOS 14.0+, Swift 5.9+, таргеты `AssKickApp` и `AssKickTests`, зависимость `GRDB.swift` 6.29.3, включение `app/Resources/sql` как ресурсов бандла).
  - Реализован `DatabaseManager` (инициализация WAL-базы в `~/Library/Application Support/AssKick/asskick.db` и in-memory режима, применение `sql/schema.sql` через `GRDB.DatabaseMigrator`, синхронизация `search_index` (`FTS5`) при изменениях контактов, телефонов и `interactions`, идемпотентность по `external_hash`).
  - Реализованы `GRDB`-модели для всех таблиц (`Contact`, `ContactPhone`, `Interaction`, `Offer`, `Event`, `EventParticipant`, `Reminder`, `MergeSuggestion` и доменные enum-ы).
  - Реализован `DeduplicationService` с загрузкой `sql/find_matches.sql`, `findMatches(for:)`, `saveOrMerge(draft:forceCreate:)` (авто-слияние при `confidence >= 90` и подтверждение при `confidence == 60`), а также `fetchUpcomingBirthdays(withinDays:referenceDate:calendar:)` с переходом через Новый год.
  - Написаны и успешно пройдены 5 unit-тестов (`AssKickCoreTests`: триггеры нормализации `@username`, поиск по последним 9 цифрам телефона, поиск через `FTS5`, идемпотентность `external_hash`, переход дней рождения через Новый год).
- **Изменённые файлы:**
  - `app/project.yml`
  - `app/Sources/AssKickApp.swift`
  - `app/Sources/Database/DatabaseManager.swift`
  - `app/Sources/Models/Enums.swift`
  - `app/Sources/Models/Contact.swift`
  - `app/Sources/Models/Interaction.swift`
  - `app/Sources/Models/Offer.swift`
  - `app/Sources/Models/Event.swift`
  - `app/Sources/Models/Reminder.swift`
  - `app/Sources/Models/MergeSuggestion.swift`
  - `app/Sources/Services/Normalization.swift`
  - `app/Sources/Services/DeduplicationService.swift`
  - `app/Tests/AssKickCoreTests.swift`
- **Нюансы / Техдолг:**
  - При выполнении `sql/schema.sql` внутри транзакции `GRDB.DatabaseMigrator` строка `PRAGMA journal_mode = WAL;` фильтруется, так как SQLite запрещает изменение `journal_mode` внутри транзакции (WAL-режим управляется `DatabasePool` автоматически для файловых БД).
  - Установлен `xcodegen` (`2.49.1`) через Homebrew и задан `TEST_HOST` в `app/project.yml` под `PRODUCT_NAME: AssKick`.