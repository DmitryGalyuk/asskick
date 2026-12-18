# Coral Club Auth & REST API

## Как работает авторизация (актуально на 2026-12-18)

Авторизация состоит из двух шагов, оба нужны для доступа к `/restApi/proxyCC4/...`:

1. **Вход и получение PHP-кук**
   - `POST https://{lang}.coral.club/ajax/modalAuth.php`
   - Заголовки: `Accept: application/json, text/plain, */*`, `Content-Type: application/json`
   - Тело: `{"login": "<id>", "password": "<password>"}`
   - Ответ: `{"ACTION":"reload","STATUS":"DISTRIBUTOR","BACKURL":null}` + `Set-Cookie` (`PHPSESSID`, `CC_2019_*`).
   - Нюанс: сервер отдаёт `Content-Type: text/html; charset=UTF-8`, хотя тело — валидный JSON. Проверять ответ парсингом тела, а не по заголовку.

2. **Обмен кук на Bearer-токен**
   - `POST https://{lang}.coral.club/restApi/proxyCC4/auth/session`
   - Куки из шага 1 обязательны (`credentials: include`).
   - Заголовки: `Content-Type: application/json;charset=UTF-8`
   - Тело: `{"language": "pl", "applicationToken": "1ec82603-8332-6dd2-9af6-4309c012a93e", "country": "PL"}`
   - Ответ: JSON с Bearer-токеном *(точное имя поля и TTL дописать после первого прогона POC)*.
   - `applicationToken` — не секрет пользователя, а статичный идентификатор веб-клиента (UUIDv6 от 2022-01-31 UTC).

3. **Запросы к REST API**
   - Пример (`PRep` — структура клиентов):
     `GET https://{lang}.coral.club/restApi/proxyCC4/personal-new/structure/reports?language=pl&month=2026-12&type=PRep`
   - Заголовки: `Authorization: Bearer <token>`, `Content-Type: application/json;charset=UTF-8`
   - Куки из шага 1 передаём вместе с токеном.

Сессия протухает: в приложении куки и Bearer-токен держим только в памяти (`URLSessionConfiguration.ephemeral`) и логинимся заново перед каждой серией запросов. Логин и пароль храним в классической связке ключей macOS (`login.keychain-db`).

## Управление учётными данными

- `make creds-status` проверяет наличие записи Coral Club в `login.keychain-db`; команда не выводит её содержимое.
- `make creds-set` отдельно запросит логин и пароль без отображения ввода, затем добавит или обновит запись по фиксированным `service` и `account` в классической `login.keychain-db`. Helper формирует совместимый с приложением JSON только в памяти и использует Security.framework; секреты не попадают в аргументы, окружение или файлы. Доступ для всех приложений не включается.

## Если авторизация сломалась — как вытянуть новые значения через DevTools

1. Открой `https://pl.coral.club/` → DevTools → вкладка **Network** → включи **Preserve log**.
2. Войди в аккаунт и открой страницу отчёта по структуре.
3. В фильтре Network вбей `auth/session` → открой `POST /restApi/proxyCC4/auth/session`:
   - вкладка **Payload** → забери актуальные `applicationToken`, `language`, `country`;
   - вкладка **Response** → проверь имя поля, в котором приходит Bearer-токен.
4. Если `modalAuth.php` изменился — отфильтруй по `modalAuth` и сравни URL, тело и поле успеха.
5. Если отчёт не грузится — отфильтруй по `PRep` и проверь путь, query-параметры и заголовки.
6. Обнови константы прямо в коде. Сырые `.har`, куки, пароли и выгруженные JSON с клиентами в git не коммитить.