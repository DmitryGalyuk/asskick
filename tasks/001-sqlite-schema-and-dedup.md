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
- [ ] `cd app && xcodegen generate` и `xcodebuild test -scheme AssKickApp -destination 'platform=macOS'` проходят без ошибок.
- [ ] Все unit-тесты зелёные.
- [ ] Схема БД и запрос `find_matches.sql` читаются из общих файлов в `sql/` без дублирования SQL-строк в Swift-коде.

## Отчёт о выполнении
- **Сделано:**
- **Изменённые файлы:**
- **Нюансы / Техдолг:**