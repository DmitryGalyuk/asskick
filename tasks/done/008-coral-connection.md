Задача: реализовать с нуля переиспользуемый сетевой модуль авторизации Coral Club в проекте `AssKick` (конфиг, Keychain-хранилище кредов, нормализация JSON, `actor CoralSession` с кешем токена, single-flight и ретраями, документация и unit-тесты).

## Ограничения и границы задачи
- Делать ТОЛЬКО менеджер авторизации и базовый авторизованный HTTP-клиент.
- НЕ реализовывать сейчас: клиент и DTO отчёта `PRep`, поиск/diff новых участников, загрузку закупок/заказов, фоновые шедулеры и UI-экраны.
- Перед началом изучить структуру репозитория, схему сборки/тестов, подпись (`make cert`) и конвенции логирования. Подстроиться под существующую структуру папок и стиль проекта.
- Все комментарии в коде писать исключительно на английском языке.

## 1. Конфигурация и хранение секретов
- **`CoralConfig`** (константы прямо в коде, без парсинга HTML/JS-бандлов):
  - `language = "pl"`
  - `country = "PL"`
  - `origin = URL(string: "https://pl.coral.club")!`
  - `applicationToken = "1ec82603-8332-6dd2-9af6-4309c012a93e"` (статичный идентификатор веб-клиента)
  - `userAgent`: актуальный десктопный Chrome macOS User-Agent
  - `acceptLanguage = "en-GB,en-US;q=0.9,en;q=0.8,ru;q=0.7"`
  - `requestTimeout: TimeInterval = 30`, `resourceTimeout: TimeInterval = 60`
  - `tokenSafetyMargin: TimeInterval = 60` (запас до жёсткого истечения JWT)
  - `tokenIdleTimeout: TimeInterval = 15 * 60` (15 минут с последнего успешного запроса)
- **`CoralCredentials` + `CoralCredentialsStore` (протокол + Keychain-реализация)**:
  - Хранить логин и пароль в стандартной macOS Keychain (`login.keychain-db`, `kSecClassGenericPassword`, с `kSecAttrService` и `kSecAttrAccount`).
  - НЕ использовать Data Protection Keychain (`kSecUseDataProtectionKeychain`) — проект подписывается локальным сертификатом.
  - Операции: `save(login:password:)`, `load() -> CoralCredentials?`, `delete()`. При дубликате обновлять через `SecItemUpdate`.
  - Куки и Bearer JWT в Keychain и на диск НЕ записывать — держать строго в оперативной памяти.
- **Логирование**:
  - Никогда не логировать пароли, значения кук (`PHPSESSID` и т. п.), Bearer JWT и тела ответов API.
  - Можно логировать: этап, HTTP-статус, длительность, номер попытки ретрая, имена и домены кук (без значений), тип ошибки.

## 2. Проверенная схема авторизации (4-й шаг — будущие API-вызовы)
Использовать `URLSessionConfiguration.ephemeral` (не `URLSession.shared`). Куки НЕ схлопывать в словарь `[String: String]` по имени: сервер выставляет **две отдельные куки `PHPSESSID`** на домены `.pl.coral.club` и `.coral.club` — оставить управление куками нативному `HTTPCookieStorage` внутри ephemeral-конфигурации.

Последовательность входа:
0. **Session warm-up:** `GET {origin}/`
   - Заголовки: `Accept: text/html,application/xhtml+xml`, `Accept-Language`, `User-Agent` (без `Content-Type` и `Origin`).
   - Обязателен: без него `modalAuth.php` отклоняет даже валидные креды с `ERROR_TYPE: LOGIN`.
1. **Login:** `POST {origin}/ajax/modalAuth.php`
   - Заголовки: `Accept: application/json, text/plain, */*`, `Content-Type: application/json`, `Origin`, `Referer: {origin}/`, `User-Agent`, `Priority: u=1, i`.
   - Тело: компактный JSON `{"login":"<id>","password":"<password>"}`.
   - Нюанс: сервер возвращает `Content-Type: text/html; charset=UTF-8`, хотя тело — валидный JSON. Парсить тело независимо от `Content-Type`.
   - Успех: JSON содержит `"ACTION": "reload"`.
   - Ошибка кредов: `"TYPE": "ERROR"` и `"ERROR_TYPE": "LOGIN"` -> бросить `CoralError.invalidCredentials` (НЕ ретраить).
2. **Token exchange:** `POST {origin}/restApi/proxyCC4/auth/session` (с куками из шагов 0–1)
   - Заголовки: `Accept: */*`, `Content-Type: application/json;charset=UTF-8`, `Origin`, `Referer: {origin}/`, `User-Agent`, `Priority: u=1, i`.
   - Тело: `{"language": config.language, "applicationToken": config.applicationToken, "country": config.country}`.
   - Проверенный ответ:
     ```json
     {
       "success": true,
       "data": {
         "token_type": "Bearer",
         "expires_in": 1799,
         "access_token": "<jwt>"
       }
     }
     ```
   - Если `success != true`, отсутствует `access_token` или сервер отклоняет токен приложения (`401`/`403`/`422`) -> бросить `CoralError.invalidApplicationToken` либо `CoralError.authFailed` с безопасным логом.

## 3. Нормализация ответов (`CoralJSON`)
- Сделать утилиту очистки сырых `Data` перед `JSONDecoder` / `JSONSerialization`:
  - игнорировать неверный `Content-Type` (`text/html`),
  - срезать один или несколько ведущих `<script ...>...</script>` блоков в самом начале ответа (case-insensitive, dotall, с учётом пробелов). Сервер `proxyCC4` подмешивает инлайн-скрипт `set_current_time_zone` (внутри есть JS `=>`) перед JSON на свежей сессии.
  - НЕ трогать `<script>` внутри самого JSON и НЕ превращать HTML-страницы ошибок (например, `<script>...</script><html>...`) в «валидный» ответ.

## 4. Кеш токена, single-flight и перелогин (`actor CoralSession`)
- **Состояние в памяти**: `accessToken: String`, `issuedAt: Date`, `hardExpiresAt: Date`, `lastUsedAt: Date`, а также `generation` (или проверка `failingToken != currentToken` для защиты от двойного релогина).
- **Расчёт `hardExpiresAt`**:
  - `issuedAt + TimeInterval(expires_in) - config.tokenSafetyMargin` (относительный `expires_in` не зависит от рассинхрона часов клиента).
  - Если `expires_in <= 0` — попробовать посчитать TTL как `exp - iat` из payload JWT; если не получилось — консервативный fallback (например, 15 минут).
- **Критерий валидности токена**:
  - Токен валиден, пока `now < min(hardExpiresAt, lastUsedAt + config.tokenIdleTimeout)`.
  - При каждом успешном авторизованном API-запросе обновлять `lastUsedAt = now`.
- **Single-flight**:
  - Если несколько параллельных задач одновременно запрашивают авторизацию или рефреш, выполнять ровно один цикл логина (шаги 0–2) и раздавать результат всем ожидающим.
  - Если две задачи одновременно получили `401` на старом токене `T1`, первая делает релогин и получает `T2`; вторая, увидев что текущий токен уже `T2 != T1`, использует `T2` без повторного логина.
- **Реактивное обновление**:
  - На `401` от API-запроса (максимум 1 раз на вызов) сбросить устаревшую сессию/куки, перелогиниться и повторить запрос. Повторный `401` вернуть как `CoralError.unauthorized`.
  - Для `requestJSON`: если при HTTP `200` после срезания `<script>` тело всё равно не похоже на JSON (HTML-форма логина вместо данных), один раз перелогиниться и повторить запрос. (Для `502/503/504` с HTML-телом работает транспортный ретрай, НЕ перелогин.)
- **`invalidate()`**:
  - Полностью сбрасывать in-memory токен, timestamps и очищать все куки в `HTTPCookieStorage` (вызывать при смене или удалении кредов в Keychain).

## 5. Ретраи и таймауты
- Экспоненциальный бэкофф с небольшим джиттером через инъектируемый `sleep` (для быстрых unit-тестов без реальных пауз).
- Для обычных запросов (и `GET /`, `auth/session`, API-запросов): до 2 повторов (~1 с, ~3 с + jitter) на:
  - `URLError`: `.timedOut`, `.networkConnectionLost`, `.cannotConnectToHost`, `.dnsLookupFailed`,
  - HTTP: `429`, `502`, `503`, `504`.
- Для `POST /ajax/modalAuth.php`: максимум **1** повтор и только при таймауте/обрыве связи/5xx, чтобы не провоцировать rate-limit.
- НЕ ретраить: `ERROR_TYPE == "LOGIN"`, `400`, `403`, `404`, `422`.

## 6. Переиспользуемый публичный API `CoralSession`
Спроектировать интерфейс так, чтобы следующие задачи (поиск новых людей через `PRep` и загрузка закупок) могли вызывать его без доработок авторизации:
- `func requestData(path: String, method: String = "GET", queryItems: [URLQueryItem] = [], body: Data? = nil, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse)`
  - Собирает URL относительно `config.origin`, добавляет общие заголовки (`Origin`, `Referer`, `User-Agent`, `Accept-Language`, `Priority`) и `Authorization: Bearer <token>`, шлёт запрос с куками ephemeral-сессии.
  - Обрабатывает кеш токена, single-flight, ретраи и 1 реактивный релогин на `401`.
  - Для прочих не-2xx статусов после ретраев бросает `CoralError.httpError(statusCode: Int)` (без логирования тела/секретов).
- `func requestJSON<T: Decodable>(_ type: T.Type, path: String, method: String = "GET", queryItems: [URLQueryItem] = [], body: Data? = nil, headers: [String: String] = [:], decoder: JSONDecoder = JSONDecoder()) async throws -> T`
  - Поверх `requestData` нормализует ответ через `CoralJSON` и декодирует `T`.
- `func invalidate() async` — сброс токена и кук.
- Предусмотреть инъекцию `URLSessionConfiguration` (или `protocolClasses`), `CoralCredentialsStore`, `now: () -> Date`, и `sleep: (Duration) async throws -> Void` для детерминированных unit-тестов.
- Типизированные ошибки `CoralError` (`missingCredentials`, `invalidCredentials`, `invalidApplicationToken`, `authFailed`, `unauthorized`, `httpError(statusCode: Int)`, `invalidResponse`, `decodingFailed`), с понятными локализуемыми сообщениями без утечки секретов.

## 7. Unit-тесты (без реальной сети, на мокнутом `URLProtocol`)
1. Порядок шагов при пустой сессии: `GET /` -> `POST /ajax/modalAuth.php` -> `POST /restApi/proxyCC4/auth/session` -> API-запрос.
2. Заголовки: `GET /` без `Content-Type`/`Origin`; `modalAuth.php` с компактным JSON; API-запрос с `Authorization: Bearer <token>` и куками.
3. Разбор JSON-ответа `modalAuth.php` с `Content-Type: text/html; charset=UTF-8`.
4. `CoralJSON`: срезание одного и нескольких ведущих `<script>...</script>` (включая `=>` внутри JS, регистронезависимость и пробелы), сохранение `<script>` внутри строковых значений JSON, отказ на реальной HTML-странице (`<script>...</script><html>...`).
5. Сохранение двух отдельных кук `PHPSESSID` на `.pl.coral.club` и `.coral.club` и их передача без перезаписи.
6. Кеширование токена:
   - повторный запрос в пределах окна не вызывает повторный логин;
   - истечение по idle-окну 15 минут вызывает новый логин;
   - истечение по `expires_in - 60s` вызывает новый логин даже при частых запросах, продлевающих `lastUsedAt`.
7. Single-flight: 2+ параллельных запроса на пустой сессии делают ровно 1 цикл логина; одновременные `401` на одном старом токене `T1` тоже вызывают ровно 1 перелогин.
8. Реактивный `401` -> перелогин 1 раз -> успешный повтор; двойной `401` бросает `CoralError.unauthorized`.
9. `requestJSON`: HTTP `200` с HTML вместо JSON вызывает 1 перелогин и повтор; `502` с HTML идёт через транспортный ретрай без перелогина.
10. Ретраи: ретрай с задержкой на `timedOut` / `503` (до 2 попыток на обычном запросе, до 1 на `modalAuth.php`); отсутствие ретраев на `ERROR_TYPE == "LOGIN"`, `400`, `403`, `404`, `422`.
11. `invalidate()` сбрасывает токен и куки — следующий запрос проходит полный цикл с `GET /`.
12. `CoralCredentialsStore` (насколько возможно безопасно протестировать в sandboxed/CI окружении, либо через контракт + mock в `CoralSession`-тестах).

## 8. Проверка по завершении
- Прогнать сборку и все unit-тесты проекта.
- В отчёте перечислить созданные/изменённые файлы, публичный API `CoralSession` и результаты тестов (без вывода реальных секретов).

## Отчёт о выполнении
- **Сделано:** Добавлены `CoralConfig`, типизированные ошибки, `CoralJSON`, классическое Keychain-хранилище credentials и actor `CoralSession` с ephemeral URLSession, кэшированием JWT, single-flight входом, реактивным обновлением после `401` и ограниченными транспортными повторами. Поиск участников, `PRep`, загрузка закупок и UI не добавлялись.
- **Публичный API:** `CoralSession.requestData(...)`, `CoralSession.requestJSON(...)`, `CoralSession.invalidate()`, `CoralCredentialsStore`, `KeychainCoralCredentialsStore`, `CoralCredentials`, `CoralConfig`, `CoralError` и `CoralJSON.normalize(_:)`.
- **Изменённые/созданные файлы:** `Makefile` (только `APP_BUNDLE`), `app/Sources/Services/CoralSession.swift`, `app/Tests/CoralSessionTests.swift`, `coral-auth.md`, `tasks/008-coral-connection.md`.
- **Проверки:** `cd app && xcodegen generate` — успешно; `make test` — 30 тестов пройдены; `xcodebuild build` внутри `make build` — `BUILD SUCCEEDED`.
- **Подпись:** `make sign` остановился с `AssKick Local Code Signing: no identity found`. Подходящей identity в `login.keychain-db` нет; `make cert` не запускался. По инструкции дальнейшие действия с подписью остановлены, `make verify-sign` не запускался, поэтому Authority подтвердить нельзя. После ручного восстановления сертификата запустить `make build` и `make verify-sign`.