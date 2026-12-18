# Схема истории закупок Coral Club

## Идентификатор клиента

В `contacts.cc_club_id` используется nullable-тип `TEXT`; на столбце есть индекс `idx_contacts_cc_club_id`. При импорте `member_id` преобразуется в десятичную строку, а пробелы в значении `cc_club_id` удаляются через `TRIM` перед сравнением. При нескольких совпадениях выбирается контакт с минимальным `id`.

Бэкенд Coral Club отдаёт историю заказов максимум за последние 6 месяцев. Приложение не запрашивает месяцы за пределами этого окна. Синхронизация приложения выбирает клиентов исключительно из локальной таблицы `contacts`: берёт непустые числовые `cc_club_id`, пропускает некорректные значения и дедуплицирует одинаковые `member_id`. Эндпоинт структуры `/personal-new/structure/reports` (PRep) приложением не вызывается.

## Таблицы

Схема добавлена последовательной миграцией GRDB `v7_coral_orders`.

### `coral_orders`

| Столбец | SQLite | Ограничения |
| --- | --- | --- |
| `order_id` | `TEXT` | Первичный ключ |
| `contact_id` | `INTEGER` | `NOT NULL`, внешний ключ на `contacts(id) ON DELETE CASCADE` |
| `member_id` | `INTEGER` | `NOT NULL`, Coral ID на момент импорта |
| `period_month` | `TEXT` | `NOT NULL`, формат `YYYY-MM` |
| `operating_day` | `TEXT` | Nullable, формат `YYYY-MM-DD` |
| `amount` | `REAL` | `NOT NULL DEFAULT 0` |
| `currency` | `TEXT` | `NOT NULL DEFAULT ''` |
| `points` | `REAL` | `NOT NULL DEFAULT 0` |
| `synced_at` | `TEXT` | `NOT NULL`, ISO-8601 UTC |

`lastPurchaseDay` вычисляется по `MAX(operating_day)` и отдельно в `contacts` не хранится.

### `coral_order_items`

| Столбец | SQLite | Ограничения |
| --- | --- | --- |
| `id` | `INTEGER` | `PRIMARY KEY AUTOINCREMENT` |
| `order_id` | `TEXT` | `NOT NULL`, внешний ключ на `coral_orders(order_id) ON DELETE CASCADE` |
| `product_code` | `TEXT` | Nullable |
| `product_name` | `TEXT` | `NOT NULL` |
| `quantity` | `REAL` | Nullable |
| `amount` | `REAL` | Nullable |
| `points` | `REAL` | Nullable |

### Индексы

- `idx_coral_orders_contact_period` — `(contact_id, period_month DESC, operating_day DESC)`
- `idx_coral_orders_member_period` — `(member_id, period_month DESC, operating_day DESC)`
- `idx_coral_orders_period` — `(period_month DESC)`
- `idx_coral_order_items_order_id` — `(order_id)`

## Неизвестный клиент и повторный импорт

Если `member_id` не найден в `contacts` после сопоставления с `cc_club_id`, заказ и его позиции **не сохраняются**. Репозиторий возвращает `.skippedContactNotFound(memberId:)`. Обычная синхронизация приложения отключает уведомления о таких пропусках (`notifyMissingContact: false`), пишет безопасное предупреждение и учитывает пропущенные заказы в сводке. Это покрывает конкурентное удаление/изменение контакта после чтения целевых ID. При других вызовах репозитория сохраняется прежний контракт с `ErrorNotifier`. Python-импортёр должен пропускать такой заказ, логировать `member_id` и выводить список пропусков в итоговой сводке.

Идемпотентная запись выполняется в одной транзакции:

```sql
SELECT id
FROM contacts
WHERE TRIM(cc_club_id) = :member_id_as_text
ORDER BY id
LIMIT 1;

-- If no contact is found, finish the transaction without writing.
INSERT INTO coral_orders (
    order_id, contact_id, member_id, period_month, operating_day,
    amount, currency, points, synced_at
)
VALUES (
    :order_id, :contact_id, :member_id, :period_month, :operating_day,
    :amount, :currency, :points, :synced_at
)
ON CONFLICT(order_id) DO UPDATE SET
    contact_id = excluded.contact_id,
    member_id = excluded.member_id,
    period_month = excluded.period_month,
    operating_day = excluded.operating_day,
    amount = excluded.amount,
    currency = excluded.currency,
    points = excluded.points,
    synced_at = excluded.synced_at;

DELETE FROM coral_order_items WHERE order_id = :order_id;

-- Insert every order item; duplicate items are intentionally preserved.
INSERT INTO coral_order_items (
    order_id, product_code, product_name, quantity, amount, points
)
VALUES (
    :order_id, :product_code, :product_name, :quantity, :item_amount, :item_points
);
```

## Маппинг JSON API

Эндпоинт: `GET /restApi/proxyCC4/personal-new/structure/up/profile/order/cid/{memberId}?language=pl&memberId={memberId}&month=YYYY-MM`
(перед парсингом JSON срезать возможные ведущие `<script>...</script>` блоки).

| JSON-поле | Тип в JSON | Колонка SQLite | Преобразование |
| --- | --- | --- | --- |
| `data[].orderId` | `number` | `coral_orders.order_id` (`TEXT`) | Привести к строке (`str(orderId)`) |
| `data[].month` | `string` (`YYYY-MM`) | `coral_orders.period_month` (`TEXT`) | Как есть; fallback — запрошенный `month` |
| `data[].operatingDay` | `string` (`YYYY-MM-DD`) | `coral_orders.operating_day` (`TEXT`, nullable) | Пустую строку/`null` писать как `NULL` |
| `data[].amount` | `number` | `coral_orders.amount` (`REAL`) | `float`, fallback `0` |
| `data[].currency` | `string` | `coral_orders.currency` (`TEXT`) | Как есть, fallback `""` |
| `data[].points` | `number` | `coral_orders.points` (`REAL`) | `float`, fallback `0` |
| `data[].type` | `string` (напр. `"SIMPLE"`) | — | Игнорируется |
| `data[].country` | `string` (напр. `"PL"`) | — | Игнорируется |
| `data[].items[].code` | `number` / `null` | `coral_order_items.product_code` (`TEXT`, nullable) | Привести к строке; `null`/пусто → `NULL` |
| `data[].items[].name` | `string` | `coral_order_items.product_name` (`TEXT`) | Как есть (UTF-8) |
| `data[].items[].quantity` | `number` / `null` | `coral_order_items.quantity` (`REAL`, nullable) | `float` или `NULL` |
| `data[].items[].amount` | `number` / `null` | `coral_order_items.amount` (`REAL`, nullable) | `float` или `NULL` (`0` сохранять как `0.0`) |
| `data[].items[].points` | `number` / `null` | `coral_order_items.points` (`REAL`, nullable) | `float` или `NULL` (`0` сохранять как `0.0`) |

Примечание: в `items` встречаются позиции с `points: 0` и `amount: 0` (например, информационные брошюры) — они сохраняются как обычные позиции заказа.