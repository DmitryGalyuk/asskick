# 019 — Новая воронка этапов контактов (убрать `thinking`/`paused`, добавить `declined`)

## Контекст
Текущая 8-этапная воронка содержит два размытых статуса:
- `thinking` («Думает») — смешивает отсутствие ответа, отложенный разговор и интерес без явного следующего шага;
- `paused` («Пауза») — не нужен в сетевой модели: с людьми без интереса мы продолжаем общаться, а жёсткий стоп уже покрывается флагом `do_not_disturb` («Не трогать»).

В то же время не хватает явного статуса **`declined` («Отказ»)** для контактов (в основном холодных), которые отказали сразу и которых дальше не греем и не подбираем на мероприятия. Все контакты, которые сейчас находятся в `thinking` и `paused`, нужно перенести в `pitched`, чтобы пользователь сам просмотрел их глазами и обновил карточки.

## Цель
1. Перевести `ContactStage` и схему БД на **7 этапов**: `new`, `warming`, `need_found`, `pitched`, `client`, `partner`, `declined`.
2. Обновить схему `sql/schema.sql` и добавить безопасную GRDB-миграцию **`v9_contact_stages_v2`** с пересборкой таблицы `contacts` и переносом `thinking` и `paused` в `pitched` (значение `do_not_disturb` сохраняется как есть).
3. Исключить `declined` из «Умного подбора» на мероприятия (`eventSmartMatchList`).
4. Синхронизировать `DemoDataService`, `connectors/crm_db.py`, `connectors/import_excel.py` и юнит-тесты.

## Новая модель этапов (`ContactStage`)

| Ключ в БД | `localizedTitle` | `sortOrder` | Цвет бейджа | Смысл |
|---|---|---|---|---|
| `declined` | `Отказ` | `0` | `.brown` | Отказал, дальше не греем (исключается из подбора) |
| `new` | `Новый` | `1` | `.gray` | Ещё не выходили на связь |
| `warming` | `Прогрев` | `2` | `.orange` | Дружим, общаемся, узнаём друг о друге |
| `need_found` | `Потребность` | `3` | `.cyan` | Сам озвучил запрос / желание что-то поменять |
| `pitched` | `Предложение` | `4` | `.indigo` | Рассказал про здоровье/клуб или бизнес (сюда же мигрируют `thinking` и `paused`) |
| `client` | `Клиент` | `5` | `.green` | Пользуется продуктом |
| `partner` | `Партнёр` | `6` | `.mint` | Строит бизнес вместе |

## Порядок работы

### 1. Инвентаризация (до правок)
Прочитай `AGENTS.md`, `docs/DECISIONS.md` и проверь:
- `sql/schema.sql` (колонки, `CHECK`, индексы и триггеры таблицы `contacts`);
- `app/Sources/Database/DatabaseManager.swift` (миграции `v1_initial_schema` … `v8_social_handles`; учесть `v7_coral_orders` с FK на `contacts(id) ON DELETE CASCADE` и порядок колонок `tiktok_handle`/`linkedin_handle`, добавленных в `v8_social_handles` через `ALTER TABLE`);
- `app/Sources/Models/Enums.swift` (`ContactStage`);
- `app/Sources/Views/ContactsTableView.swift` (`stageColor(_:)` и `eventSmartMatchList`), `app/Sources/Services/DemoDataService.swift`;
- `connectors/crm_db.py`, `connectors/import_excel.py`;
- `app/Tests/AssKickCoreTests.swift` (включая шаблон теста миграции `testOffersMigrationPreservesContactsAndInteractions`).

### 2. Схема БД и миграция (`sql/schema.sql` + `DatabaseManager.swift`)
- В `sql/schema.sql` (L37) обновить ограничение:
  ```sql
  CHECK (stage IN ('new', 'warming', 'need_found', 'pitched', 'client', 'partner', 'declined'))


⚬ В DatabaseManager.swift добавить миграцию v9_contact_stages_v2 с foreignKeyChecks: .deferred (GRDB 6.29+):
  1. Проверить через sqlite_master, содержит ли sql таблицы contacts значение 'declined' в CHECK. Если свежая БД уже создана через обновлённый sql/schema.sql, пересборка таблицы не требуется.
  2. При пересборке таблицы contacts:
    ⚬ Создать contacts_new со схемой, дословно совпадающей с обновлённым sql/schema.sql (включая CHECK для relationship_level, stage, interest_product, interest_business, birth_day, birth_month и referred_by_contact_id REFERENCES contacts(id) ON DELETE SET NULL).
    ⚬ Перенести все данные явным списком всех 28 колонок (не SELECT *, так как в мигрированных с v1 базах tiktok_handle и linkedin_handle находятся в конце таблицы):
      id, full_name, tg_username, tg_id, wa_jid, ig_handle, fb_url, tiktok_handle, linkedin_handle, cc_club_id, cc_registered, cc_upline_id, birth_day, birth_month, birth_year, country_code, city, dossier_summary, relationship_level, stage, interest_product, interest_business, do_not_disturb, referred_by_contact_id, extra_json, last_interaction_at, created_at, updated_at
    ⚬ В SELECT для колонки stage выполнить маппинг:
      CASE
          WHEN stage IN ('thinking', 'paused') THEN 'pitched'
          ELSE stage
      END
      
      Поле do_not_disturb переносить без изменений.
    ⚬ Выполнить DROP TABLE contacts и ALTER TABLE contacts_new RENAME TO contacts.
    ⚬ После переименования заново создать все 7 индексов на contacts:
      ⚬ idx_contacts_tg_username
      ⚬ idx_contacts_tg_id
      ⚬ idx_contacts_wa_jid
      ⚬ idx_contacts_ig_handle
      ⚬ idx_contacts_cc_club_id
      ⚬ idx_contacts_birthday
      ⚬ idx_contacts_stage
    ⚬ После переименования заново создать оба триггера:
      ⚬ trg_contacts_normalize_insert
      ⚬ trg_contacts_normalize_update
        (точно как в sql/schema.sql, чтобы они не запускались во время массового переноса и не потерялись при DROP TABLE).
  3. Убедиться, что внешние ключи всех зависимых таблиц (contacts.referred_by_contact_id, contact_phones, merge_suggestions.contact_id_a/contact_id_b, interactions, event_participants, reminders, coral_orders) сохранены без потерь строк (автопроверка через foreignKeyChecks: .deferred + явная проверка PRAGMA foreign_key_check в тесте).

3. Код Swift

⚬ app/Sources/Models/Enums.swift:
  ⚬ Убрать .thinking и .paused, добавить .declined.
  ⚬ Обновить sortOrder и localizedTitle по таблице выше (warming остаётся "Прогрев", pitched остаётся "Предложение").
  ⚬ (ContactInspectorView.swift и фильтр этапов в ContactsTableView.swift используют ContactStage.allCases и обновятся автоматически.)
⚬ app/Sources/Views/ContactsTableView.swift:
  ⚬ В stageColor(_:) (L1030–1041) убрать .thinking и .paused, добавить .declined → .brown.
  ⚬ В eventSmartMatchList (L821) исключать contact.stage == .declined наряду с contact.doNotDisturb; обновить подсказку (L840) на "Исключены: отказы, сложные контакты и уже добавленные".
⚬ app/Sources/Services/DemoDataService.swift:
  ⚬ У демо-контакта «Артём Громов» (L119, где уже стоит isDnd = true) заменить stage: .paused на stage: .warming.

4. Python-коннекторы

⚬ connectors/crm_db.py (L21):
  VALID_STAGES = {"new", "warming", "need_found", "pitched", "client", "partner", "declined"}
  
⚬ connectors/import_excel.py (L268–301):
  ⚬ L268–269 (already_registered или "уже в корал"): возвращать "acquaintance", "warming", "none", "none", 1 (вместо "paused").
  ⚬ L283 ("подумаю" / "изучают"): всегда stage = "pitched".
  ⚬ L293–296 ("не интересно" / "нет интереса"): stage = "declined", int_prod = "no", int_bus = "no".
  ⚬ L300–301: убрать "paused" из кортежа ("new", "warming").

5. Тесты (app/Tests/AssKickCoreTests.swift)

1. Тест миграции v9_contact_stages_v2 на старой схеме:
  ⚬ Создать временную БД со старым CHECK (с thinking/paused, без declined) и порядком колонок, как после v8_social_handles (tiktok_handle и linkedin_handle в конце через ALTER TABLE), а также со связанными строками в contact_phones, merge_suggestions, interactions, event_participants, reminders, coral_orders и заполненным referred_by_contact_id.
  ⚬ Добавить контакты со всеми старыми этапами (включая thinking, paused с do_not_disturb = 0, и paused с do_not_disturb = 1).
  ⚬ Открыть через DatabaseManager(url:) и проверить:
    ⚬ thinking → pitched, paused → pitched, do_not_disturb сохранён без изменений;
    ⚬ tiktok_handle, linkedin_handle и все остальные поля сохранены;
    ⚬ ни одна связанная строка в зависимых таблицах и referred_by_contact_id не удалена;
    ⚬ PRAGMA foreign_key_check возвращает 0 строк;
    ⚬ вставка контакта с stage = 'declined' проходит, а с 'thinking' или 'paused' отклоняется CHECK-ограничением;
    ⚬ все 7 индексов и оба триггера (trg_contacts_normalize_insert, trg_contacts_normalize_update) существуют и триггер нормализации @Name работает.
2. Тест SQL-фильтрации:
  ⚬ SmartListSQLService.buildFilterSQL(stageFilter: .declined) и stageSelection с .declined корректно находят контакты с этапом .declined.
  ⚬ Убедиться, что существующий тест сортировки CRMStore.sortedContacts проходит с новым sortOrder.

Ограничения

⚬ Не менять строки списка контактов (contactRow в ContactsTableView.swift) — не добавлять метки интересов и не менять вёрстку строк.
⚬ Не трогать разделы сайдбара (включая stale30Days, warmProduct, warmBusiness и т. д.) и SmartListSQLService.swift — разделы будут удалены отдельной следующей задачей.
⚬ Не изменять записи в таблице smart_lists.
⚬ Не трогать реальную базу ~/Library/Application Support/AssKick/asskick.db во время разработки и тестов.
⚬ Не менять логику do_not_disturb, дедупликации, coral_orders и бэкапов.
⚬ Не трогать make cert, make sign, make verify-sign, Keychain и сертификаты; не переключаться на --sign -.
⚬ Комментарии, идентификаторы, SQL и логи — только на английском; UI-строки и отчёт — на русском.
⚬ Никаких новых внешних зависимостей.

Критерии готовности

1. ContactStage, sql/schema.sql, DatabaseManager (v9_contact_stages_v2), DemoDataService, connectors/crm_db.py и connectors/import_excel.py приведены к 7 этапам без thinking/paused и с declined (названия Прогрев и Предложение сохранены).
2. eventSmartMatchList исключает declined.
3. Строки contactRow, разделы сайдбара (stale30Days и др.), SmartListSQLService.swift и smart_lists не изменены.
4. make test проходит полностью (включая новый тест миграции v9_contact_stages_v2) и python3 -m py_compile connectors/crm_db.py connectors/import_excel.py завершается без ошибок.
5. make build собирает и подписывает приложение (make sign).
6. make verify-sign подтверждает Authority=AssKick Local Code Signing и отсутствие Signature=adhoc.

Формат отчёта

⚬ Статус (Выполнено / Есть замечания).
⚬ Список изменённых файлов.
⚬ Описание миграции v9_contact_stages_v2 (пересборка таблицы, сохранность tiktok_handle/linkedin_handle, индексы, триггеры, результат PRAGMA foreign_key_check).
⚬ Что обновлено в ContactsTableView, DemoDataService и Python-коннекторах.
⚬ Вывод проверок: make test (число тестов), py_compile, make build, make verify-sign.
⚬ Короткий чек-лист ручной проверки после бэкапа (Database → Back Up Now):
  1. Проверить в БД, что не осталось thinking/paused, а все бывшие переехали в pitched.
  2. Проверить в UI: 7 этапов в пикере (с названиями Прогрев и Предложение), исключение Отказ из «Умного подбора» на мероприятие.
  3. Вручную поправить свои запросы в smart_lists, если там упоминались thinking или paused.

## Отчёт о выполнении

- **Статус:** Выполнено (без замечаний).
- **Номер миграции:** `v9_contact_stages_v2` (не менялся; последней зарегистрированной в `app/Sources/Database/DatabaseManager.swift` была `v8_social_handles`).
- **Изменённые файлы:**
  - `sql/schema.sql` — обновлён `CHECK` колонки `stage` на 7 значений (`new`, `warming`, `need_found`, `pitched`, `client`, `partner`, `declined`).
  - `app/Sources/Database/DatabaseManager.swift` — добавлена миграция `v9_contact_stages_v2` (`foreignKeyChecks: .deferred`).
  - `app/Sources/Models/Enums.swift` — обновлена `ContactStage` (убраны `thinking` и `paused`, добавлен `declined` с `sortOrder = 0` и `localizedTitle = "Отказ"`; `warming = "Прогрев"` и `pitched = "Предложение"` сохранены).
  - `app/Sources/Views/ContactsTableView.swift` — в `stageColor(_:)` убраны `.thinking` и `.paused`, добавлен `.declined → .brown`; в `eventSmartMatchList` исключён `contact.stage == .declined` и обновлена подсказка на «Исключены: отказы, сложные контакты и уже добавленные». `contactRow` и разделы сайдбара не изменялись.
  - `app/Sources/Services/DemoDataService.swift` — у демо-контакта «Артём Громов» (`isDnd = true`) этап изменён с `.paused` на `.warming`.
  - `connectors/crm_db.py` — обновлён `VALID_STAGES`.
  - `connectors/import_excel.py` — `already_registered` / «уже в корал» → `warming` (с `dnd = 1`), «подумаю» / «изучают» → `pitched`, «не интересно» / «нет интереса» → `declined` (`int_prod = "no"`, `int_bus = "no"`), из кортежа `keep_working` убран `"paused"`.
  - `app/Tests/AssKickCoreTests.swift` — добавлены тесты `testContactStagesV2MigrationPreservesDataAndConstraints` и `testDeclinedStageSQLFilteringAndSortOrder`.
- **Описание миграции `v9_contact_stages_v2`:**
  - Если `sql` таблицы `contacts` в `sqlite_master` уже содержит `'declined'`, пересборка пропускается.
  - На старой схеме создаётся `contacts_new` с обновлённым `CHECK`, данные переносятся явным списком всех 28 колонок (сохранён корректный перенос `tiktok_handle` и `linkedin_handle` даже если они были добавлены в конец через `ALTER TABLE` в `v8_social_handles`), `thinking` и `paused` переводятся в `pitched`, `do_not_disturb` сохраняется без изменений.
  - После `DROP TABLE contacts` и `ALTER TABLE contacts_new RENAME TO contacts` заново создаются все 7 индексов (`idx_contacts_tg_username`, `idx_contacts_tg_id`, `idx_contacts_wa_jid`, `idx_contacts_ig_handle`, `idx_contacts_cc_club_id`, `idx_contacts_birthday`, `idx_contacts_stage`) и оба триггера нормализации (`trg_contacts_normalize_insert`, `trg_contacts_normalize_update`), точно как в `sql/schema.sql`.
  - Все внешние ключи (`referred_by_contact_id`, `contact_phones`, `merge_suggestions`, `interactions`, `event_participants`, `reminders`, `coral_orders` + `coral_order_items`) сохранены; в тесте `PRAGMA foreign_key_check` вернул 0 строк.
- **Что не тронуто:** вёрстка `contactRow`, разделы сайдбара (включая `stale30Days`), `SmartListSQLService.swift`, записи в `smart_lists`, реальная БД `~/Library/Application Support/AssKick/asskick.db`, `Makefile` (`make cert`/`make sign`/`make verify-sign`), Keychain и сертификаты.
- **Результаты проверок:**
  1. `make test` — **PASS**, `Executed 74 tests, with 0 failures (0 unexpected)` (включая `testContactStagesV2MigrationPreservesDataAndConstraints` и `testDeclinedStageSQLFilteringAndSortOrder`, а также `testOffersMigrationPreservesContactsAndInteractions` и `testContactSortingUsesRanksAndKeepsMissingDatesLast`).
  2. `python3 -m py_compile connectors/crm_db.py connectors/import_excel.py` — **PASS** (код выхода 0, без ошибок).
  3. `make build` — **PASS** (`** BUILD SUCCEEDED **`, подпись `AssKick Local Code Signing`, `valid on disk`, `satisfies its Designated Requirement`).
  4. `make verify-sign` — **PASS**:
     - `Identifier=com.galyuk.asskick.app`
     - `CDHash=ef0b14982361331ef7e1d2f5acaf73b6bbb07001`
     - `Authority=AssKick Local Code Signing`
     - `Signature=adhoc` отсутствует.
- **Чек-лист ручной проверки после бэкапа (`Database → Back Up Now`):**
  1. Проверить в БД, что не осталось `thinking`/`paused`, а все бывшие переехали в `pitched`.
  2. Проверить в UI: 7 этапов в пикере (с названиями «Прогрев» и «Предложение»), исключение «Отказ» из «Умного подбора» на мероприятие.
  3. Вручную поправить свои запросы в `smart_lists`, если там упоминались `thinking` или `paused`.

