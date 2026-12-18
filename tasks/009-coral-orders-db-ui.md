# Задача 009: БД, слой данных и UI закупок Coral Club («График + Что берёт по месяцам»)

## Контекст и границы
- Реализовать хранение истории закупок в SQLite (GRDB.swift), репозиторий чтения/идемпотентной записи и UI-блок «Закупки» в карточке контакта.
- В эту задачу НЕ входят: сетевые вызовы к API закупок и `PRep`, ежедневный фоновый импорт, кнопка «Обновить из Coral» в тулбаре, Python-скрипт загрузки истории.
- Не искать и не додумывать поля внешнего JSON-ответа API закупок — схему и маппинг API владелец передаст отдельно для следующих задач.
- Опираться на `AGENTS.md`, `docs/DECISIONS.md` и существующую архитектуру проекта. Все комментарии в коде писать исключительно на английском языке.

## Шаги реализации

Схема данных, которая приходит с сервера 
```
{
    "success": true,
    "data": [
        {
            "orderId": 722496518,
            "operatingDay": "2026-11-27",
            "month": "2026-11",
            "type": "SIMPLE",
            "country": "PL",
            "points": 22,
            "currency": "PLN",
            "amount": 153,
            "items": [
                {
                    "code": 2179,
                    "name": "\u0421\u043e\u043b\u043d\u0435\u0447\u043d\u044b\u0439 \u0432\u0438\u0442\u0430\u043c\u0438\u043d D3 \u0441\u043f\u0440\u0435\u0439 400",
                    "quantity": 1,
                    "points": 7,
                    "amount": 48
                },
                {
                    "code": 87135,
                    "name": "Information Brochure LIUMI",
                    "quantity": 1,
                    "points": 0,
                    "amount": 0
                },
                {
                    "code": 610205,
                    "name": "Hydro Boost \u043c\u0430\u0441\u043a\u0430 \u0434\u043b\u044f \u043b\u0438\u0446\u0430 \u0431\u0438\u043e\u0446\u0435\u043b\u043b\u044e\u043b\u043e\u0437\u043d\u0430\u044f",
                    "quantity": 1,
                    "points": 15,
                    "amount": 105
                }
            ]
        }
    ]
}
```

### 1. Разведка существующего кода
- Проверить текущие GRDB-миграции, последнюю версию схемы и точное определение `contacts.cc_club_id` (тип `TEXT`/`INTEGER`, nullable, индекс).
- Проверить `MACOSX_DEPLOYMENT_TARGET` в `app/project.yml` (учесть для API Swift Charts: `chartXSelection` доступен с macOS 14+, для macOS 13 использовать `chartOverlay`).
- Найти в карточке контакта (правая панель) точную границу между секцией мероприятий и секцией реквизитов (контакты, телефоны, дата рождения и т. д.).
- Проверить, существует ли уже протокол `ErrorNotifier` (если нет — определить минимальный протокол + safe wrapper/no-op по `AGENTS.md` для использования в контракте пропущенных клиентов и будущих задачах синхронизации).

### 2. Миграция GRDB: `coral_orders` и `coral_order_items`
- Добавить новую последовательную миграцию GRDB (старые миграции не менять).
- **Правило для ненайденных клиентов:** закупка для `member_id`, которого нет в таблице `contacts` (по `cc_club_id`), **НЕ должна сохраняться** в БД. Фиксируем это и на уровне логики записи, и жёстким внешним ключом на `contacts(id)`.
- Не дублировать `last_purchase_date` в `contacts` — вычислять через `MAX(operating_day)` по `coral_orders`.
- Таблица `coral_orders`:
  - `order_id TEXT PRIMARY KEY` (TEXT безопасно хранит и числовые, и строковые ID без потери ведущих нулей)
  - `contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE`
  - `member_id INTEGER NOT NULL` (Coral Club ID на момент импорта)
  - `period_month TEXT NOT NULL` (`YYYY-MM`)
  - `operating_day TEXT` (`YYYY-MM-DD`, nullable)
  - `amount REAL NOT NULL DEFAULT 0`
  - `currency TEXT NOT NULL DEFAULT ''`
  - `points REAL NOT NULL DEFAULT 0`
  - `synced_at TEXT NOT NULL` (ISO-8601 UTC)
- Таблица `coral_order_items`:
  - `id INTEGER PRIMARY KEY AUTOINCREMENT`
  - `order_id TEXT NOT NULL REFERENCES coral_orders(order_id) ON DELETE CASCADE`
  - `product_code TEXT` (nullable)
  - `product_name TEXT NOT NULL`
  - `quantity REAL` (nullable; отображать в штуках, если задано)
  - `amount REAL` (nullable)
  - `points REAL` (nullable)
- Индексы:
  - `idx_coral_orders_contact_period` на `coral_orders (contact_id, period_month DESC, operating_day DESC)`
  - `idx_coral_orders_member_period` на `coral_orders (member_id, period_month DESC, operating_day DESC)`
  - `idx_coral_orders_period` на `coral_orders (period_month DESC)`
  - `idx_coral_order_items_order_id` на `coral_order_items (order_id)`

### 3. Модели, агрегации и репозиторий (GRDB)
- Модели: `CoralOrder`, `CoralOrderItem`, `CoralOrderWithItems`, а также read-модели для UI:
  - `CoralPurchaseSummary`: `orderCount: Int`, `lastPurchaseDay: String?`, `totalPoints: Double`, `totalsByCurrency: [String: Double]` (ключ — непустой код валюты; **разные валюты никогда не суммировать вместе**, баллы `points` суммировать можно).
  - `CoralMonthlyPoint`: `month: String` (`YYYY-MM`), `points: Double`, `orderCount: Int`, `totalsByCurrency: [String: Double]` (для графика — заполнять нулевыми точками пропущенные месяцы между началом окна и последним месяцем, чтобы были видны паузы).
  - `CoralMonthlyProductRow`: `productKey: String` (`product_code` если есть, иначе нормализованное `product_name`), `productCode: String?`, `productName: String`, `totalQuantity: Double?`, `orderCount: Int`, `monthsBoughtTotal: Int` (в скольких разных месяцах клиент вообще брал этот товар — для лёгкой метки регулярности вроде `×4 мес.`).
  - `CoralMonthlyBucket`: `month: String`, `totalPoints: Double`, `orderCount: Int`, `totalsByCurrency: [String: Double]`, `orderDates: [String]` (отсортированные), `products: [CoralMonthlyProductRow]` (агрегат за месяц), `orders: [CoralOrderWithItems]` (для режима «По заказам»).
- Контракт идемпотентной записи (для unit-тестов, будущего Python-скрипта и будущей Swift-задачи):
  - `enum CoralOrderUpsertResult`: `.saved(orderId: String)` | `.skippedContactNotFound(memberId: Int)`.
  - В одной транзакции:
    1. найти `contacts.id` по `cc_club_id == memberId` (аккуратно привести тип, если `cc_club_id` хранится как `TEXT`, обрезая пробелы);
    2. если контакт не найден -> **ничего не записывать**, залогировать `warning` (`memberId`, `periodMonth`, `privacy: .public`, без PII) и вернуть `.skippedContactNotFound(memberId:)`;
    3. если контакт найден -> `UPSERT` строки в `coral_orders` по `order_id`, затем `DELETE FROM coral_order_items WHERE order_id = ?` и пакетный `INSERT` позиций.
  - Предусмотреть тонкую обёртку (или хелпер для импорта), которая при `.skippedContactNotFound(memberId:)` вызывает `ErrorNotifier` с безопасным текстом без PII (содержит только числовой `memberId`, например: title `AssKick — Клиент не найден`, body `Закупка пропущена: Coral ID <memberId> отсутствует в базе. Check logs (category: sync).`, с дедупликацией по `memberId`).
  - В unit-тестах и репозитории чтения использовать реактивный `ValueObservation` GRDB (как принято в проекте).
  - Также добавить пакетный метод получения `lastPurchaseDay` по списку `contactId` (без N+1).
- Логирование (`OSLog`, subsystem `com.galyuk.asskick.app`): безопасные динамические значения (`contactId`, `memberId`, `orderId`, `periodMonth`, `count`) помечать `privacy: .public`; на ошибки БД писать `error` с `#fileID:#line`, `#function` и типом/кодом/текстом ошибки; ФИО, секреты и названия товаров в `error`/`notice` не логировать.

### 4. UI блока «Закупки» в карточке контакта
- **Расположение:** строго сразу под секцией мероприятий, **между секцией мероприятий и реквизитами** (контакты, телефоны, дата рождения и т. д.), в визуальном стиле текущей правой панели.
- **3 состояния:**
  1. У контакта нет `cc_club_id` -> компактная спокойная строка/заглушка («Не указан Coral ID»).
  2. `cc_club_id` указан, но заказов в БД нет -> спокойное пустое состояние («Закупок пока нет», без пустого графика).
  3. Заказы есть -> компактный составной блок:
     - **Шапка + KPI-строка:** заголовок `Закупки`, справа компактный segmented-переключатель `Что берёт` / `По заказам` (по умолчанию **`Что берёт`**). Ниже компактные показатели: **Последняя** (`operating_day`), **Заказов**, **Баллы**, **Сумма** (отдельно по каждой валюте, напр. `1 240 PLN · 85 EUR`).
     - **График сверху (`Swift Charts`, `BarMark`):**
       - столбцы по месяцам (последние 12 месяцев до самого свежего месяца, либо диапазон данных если короче — с видимыми нулевыми слотами для пауз), ось Y — баллы (`points`), аккуратные подписи месяцев (`янв`, `фев`, ... без визуального шума);
       - высота компактная (~96–120 pt), чтобы блок не выталкивал реквизиты слишком далеко;
       - интерактивность: при наведении/клике по столбцу показывается краткая сводка месяца (месяц, баллы, кол-во заказов, суммы по валютам); клик по столбцу выделяет месяц и фильтрует/прокручивает список ниже к этому месяцу (повторный клик или сброс `Все мес.` возвращает все месяцы).
     - **Скролящаяся область снизу (ограниченная высота, например `maxHeight: 300–340 pt`):**
       - **Всё сразу раскрыто** (без обязательных кликов по аккордеону).
       - Сгруппировано по месяцам (свежие сверху) с выраженными **заголовками-плашками месяца**: месяц и год (`Декабрь 2026`), суммарные баллы месяца, число заказов, сумма по валютам за месяц.
       - В режиме **`Что берёт`** (по умолчанию):
         - подзаголовок с датами заказов в этом месяце (например, `04.12 · 18.12`);
         - плоский список агрегированных товаров за месяц: название (и при наличии тихий `product_code`), справа количество в штуках (`×2`, `×1`; если `quantity == nil` — без мусорного `×0`) и аккуратная метка регулярности, если товар встречался в 2+ месяцах истории (`2 мес.`, `5 мес.`). **Баллы на строках товаров не выводить** (только на уровне месяца/заказа).
       - В режиме **`По заказам`**:
         - под плашкой месяца подзаголовок каждого заказа: дата (`operating_day`, либо `period_month` если дата пустая), номер заказа (`№ ...`), баллы и сумма с валютой;
         - под ним сразу раскрытый список товаров этого заказа (название + количество в штуках, без баллов на товарах).
       - Длинные названия товаров аккуратно переносятся/обрезаются без поломки выравнивания колонок.
- Проверить светлую и тёмную тему macOS.
- При добавлении/изменении/удалении заказов в БД UI обновляется реактивно через GRDB.

### 5. Документация схемы (`docs/coral-orders-schema.md`)
- Зафиксировать фактические имена таблиц, колонок, типов, FK и индексов.
- Зафиксировать фактический тип `contacts.cc_club_id` и правило сопоставления.
- Задокументировать правило: **если `member_id` не найден в `contacts`, заказ НЕ сохраняется** (в Python-скрипте — логировать пропуск и выводить сводку пропущенных `member_id` в конце, в Swift-синхронизации — отправлять системную нотификацию через `ErrorNotifier`).
- Привести точный SQL-паттерн идемпотентной записи в транзакции (поиск `contact_id` -> `UPSERT` заказа -> `DELETE` + `INSERT` позиций) для будущего Python-скрипта.
- Явно отметить раздел «Маппинг JSON API», который будет заполнен после получения реального примера ответа от владельца.

## Критерии приёмки
- [ ] Миграция накатывается на чистую БД и поверх текущей схемы без потери данных (покрыто тестом).
- [ ] Unit-тесты на in-memory / временной БД проверяют:
  - пропуск заказа без сохранения (`.skippedContactNotFound`) и вызов `ErrorNotifier` (без PII), если `cc_club_id` нет в `contacts`;
  - сопоставление `contacts.cc_club_id` с учётом фактического типа колонки (включая пробелы, если `TEXT`);
  - идемпотентный повторный `upsertOrder` (не дублирует `coral_order_items`, корректно сохраняет две одинаковые позиции в заказе при необходимости);
  - `ON DELETE CASCADE` при удалении контакта и при удалении заказа;
  - агрегацию `CoralPurchaseSummary` и `CoralMonthlyBucket` с несколькими валютами (валюты не смешиваются, `points` суммируются);
  - заполнение нулевых месяцев для графика, подсчёт `monthsBoughtTotal` и корректную агрегацию количества товаров в режиме «Что берёт» (включая `quantity == nil`);
  - пакетное получение `lastPurchaseDay` по списку контактов.
- [ ] В карточке контакта секция «Закупки» стоит строго между мероприятиями и реквизитами, отображает все 3 состояния, график по месяцам (Swift Charts) и раскрытый скролящийся список с переключением `Что берёт` / `По заказам`.
- [ ] Создан `docs/coral-orders-schema.md`; фейковых данных в рабочей БД нет; сетевых вызовов и шедулера нет.
- [ ] `xcodegen generate` (если менялся состав файлов), сборка, тесты (`make test` / `xcodebuild`), `make sign` и `make verify-sign` проходят (`Authority=...`, не `Signature=adhoc`).

## Отчёт агента
- **Статус:** Выполнено. Сетевые запросы, фоновый шедулер, кнопка обновления и тестовые данные в пользовательской БД не добавлялись.
- **Фактический тип `contacts.cc_club_id`, `MACOSX_DEPLOYMENT_TARGET` и место вёрстки в карточке:** `cc_club_id` — nullable `TEXT`, индекс `idx_contacts_cc_club_id`; `MACOSX_DEPLOYMENT_TARGET` — `14.0`. В фактическом `ContactDetailEditor` блок вставлен после `eventsSection` и перед `detailsDisclosure` («Реквизиты и связи»).
- **Изменённые / созданные файлы:** `app/Sources/Database/DatabaseManager.swift`, `app/Sources/Models/CoralOrder.swift`, `app/Sources/Services/CoralOrderRepository.swift`, `app/Sources/Views/CoralOrdersSection.swift`, `app/Sources/Views/ContactInspectorView.swift`, `app/Tests/CoralOrderRepositoryTests.swift`, `docs/coral-orders-schema.md`, этот отчёт.
- **Итоговая схема (`coral_orders`, `coral_order_items`) и `ErrorNotifier`:** последовательная миграция `v7_coral_orders`, заданные поля, индексы и каскадные внешние ключи. Репозиторий сопоставляет `member_id` с `TRIM(cc_club_id)`, пропускает неизвестного клиента, пишет безопасный лог и вызывает `ErrorNotifier` с ключом дедупликации по Coral ID. По умолчанию используется `NoopErrorNotifier`; системный обработчик оставлен будущей задаче синхронизации.
- **Проверки (тесты, сборка, `make verify-sign`):** финальные `xcodegen generate` и `make build` / `make sign` — успешно; `make test` — 36 тестов, 0 ошибок, тестовые записи только в in-memory БД. Вывод `make verify-sign`: `Identifier=com.galyuk.asskick.app`, `CDHash=f724f1b504a88195e9dd9b20a848a40c1e0cdd50`, `Authority=AssKick Local Code Signing`, `TeamIdentifier=not set`; `Signature=adhoc` отсутствует.
- **Открытые вопросы / замечания:** путь `docs/coral-auth.md` отсутствовал, прочитан существующий корневой `coral-auth.md`. Светлая и тёмная схемы используют адаптивные системные цвета SwiftUI/AppKit, но визуальное переключение темы вручную не проверялось.