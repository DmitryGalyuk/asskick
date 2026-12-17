Один технический нюанс перед задачей: написать в терминале буквально `make logs --last 1h` GNU Make (на macOS стоит 3.81) не даст — он съест `--last` как свой собственный флаг и упадёт. Костыль с catch-all правилом `%:` лучше не тащить (он ломает сообщения об опечатках в обычных целях вроде `make bild`). Самый чистый рабочий вариант — передавать аргументы через `ARGS="..."`, например:

* `make logs` (по умолчанию `--last 30m`)
* `make logs ARGS="--last 2h --debug"`
* `make logs ARGS='--start "2026-12-17 18:00:00"' | grep -i error`
* `make logs CAT=AppLog ARGS="--last 10m"`

Ниже — готовое задание для `tasks/` (можно сразу скормить Copilot или Claude Code):

```markdown
# Задача: добавить AppLog на базе OSLog и цели логирования в Makefile

## Цель
Добавить лёгкую обёртку над системным логированием macOS (`OSLog`) со своим `subsystem` и категориями, чтобы отделять логи кода приложения от шума системных фреймворков. Плюс добавить в `Makefile` команды для чтения логов через `log show` и `log stream`.

Не делать: запись логов в файлы, ручную ротацию, изменения в UI.

## Контекст
- Прочитай `AGENTS.md`, `Makefile` и конфиг проекта (`project.yml` / `Info.plist` / `.xcodeproj`), чтобы взять реальный bundle ID приложения и соблюсти принятые пути и сборку (`xcodegen`, если используется).
- Комментарии и doc-комментарии в коде писать только на английском.

## Что нужно сделать

### 1. Добавить `AppLog.swift`
Разместить файл в подходящей папке утилит/инфраструктуры таргета приложения (если используется `xcodegen` — при необходимости перегенерировать проект).

Требования:
- Использовать `import OSLog` и `Logger(subsystem:category:)`.
- Задать `subsystem` строковой константой, совпадающей с реальным bundle ID приложения (не оставлять пустой `Logger()` и не завязываться только на `Bundle.main.bundleIdentifier`, чтобы `subsystem` не менялся в тестах).
- Завести `enum Category: String`:
  - `case app = "AppLog"`
  - `case db = "db"`
  - `case tasks = "tasks"`
  - `case sync = "sync"`
- Кэшировать `Logger` по категориям (без создания нового экземпляра на каждый вызов).
- Публичный API:
  - `AppLog.debug(_ message: String, category: Category = .app)` → `logger.debug("\(message, privacy: .public)")`
  - `AppLog.info(_ message: String, category: Category = .app)` → `logger.notice("\(message, privacy: .public)")` *(именно `.notice`, а не `.info`, чтобы события гарантированно сохранялись на диск и были видны в `log show` без доп. настройки `log config` — добавить короткий английский комментарий об этом)*
  - `AppLog.warning(_ message: String, category: Category = .app)` → `logger.warning("\(message, privacy: .public)")`
  - `AppLog.error(_ message: String, category: Category = .app)` → `logger.error("\(message, privacy: .public)")`
- Добавить короткий английский doc-comment к `AppLog`: не логировать пароли, токены, куки и сырые дампы персональных данных (так как используется `privacy: .public`).

### 2. Минимальные точки логирования для проверки
Без массового рефакторинга существующих `print` / `NSLog` добавить 2–3 точечных вызова в уже существующий код:
- при падении приложения, непойманном исключении на уровне всего приложения
- при инициализации/миграции БД (категория `.db`): успех и/или ошибка, если есть явный catch/bootstrap.

### 3. Добавить цели в `Makefile`
Использовать тот же `subsystem`, что и в `AppLog.swift`:

```makefile
LOG_SUBSYSTEM ?= <bundle-id-из-проекта>
ARGS ?= --last 30m

.PHONY: logs logs-stream
logs:
	@log show --style compact --info --predicate 'subsystem == "$(LOG_SUBSYSTEM)"$(if$(CAT), AND category == "$(CAT)")' $(ARGS)

logs-stream:
	@log stream --style compact --level info --predicate 'subsystem == "$(LOG_SUBSYSTEM)"$(if$(CAT), AND category == "$(CAT)")'

```

Требования:

* Префикс `@` обязателен, чтобы команда не печаталась в stdout и вывод чисто пайпился в `grep` / `tail`.
* Параметр `ARGS` должен пробрасываться в `log show` как есть, без дополнительной обёртки.
* В `Makefile` есть `help` / список команд — кратко упомянуть `logs` (с примерами `ARGS=` и `CAT=`) и `logs-stream`.
* Никакого catch-all правила `%:` не добавлять.

## Проверка

1. Перегенерировать `.xcodeproj` (если требуется `xcodegen`), выполнить `make build` и `make test` — всё должно проходить без новых предупреждений.
2. Запустить приложение (или проверить, что сборка запускается), затем выполнить:
* `make logs ARGS="--last 5m"`
* `make logs CAT=AppLog ARGS="--last 5m"`
и убедиться, что видны только сообщения от `AppLog` (без `<private>` и системного шума).


3. Если интерактивный запуск GUI в окружении агента недоступен — явно написать об этом в отчёте и перечислить команды для ручной проверки.
4. Не трогать посторонние файлы и не переписывать существующую логику вне задачи.

## Отчёт о выполнении

- Добавлены `app/Sources/AppLog.swift`, вызов установки обработчика в `app/Sources/AssKickApp.swift`, логирование результата и ошибки миграции в `app/Sources/Database/DatabaseManager.swift`, а также цели `logs` и `logs-stream` и подсказки в `Makefile`.
- Перехватываются непойманные Objective-C/Cocoa-исключения через `NSSetUncaughtExceptionHandler`: записываются имя, причина и первые 8 кадров стека, после чего вызывается предыдущий обработчик. Swift traps и POSIX-сигналы не перехватываются; логирование из signal handler не добавлялось.
- `xcodegen` и `make build` завершились успешно. `make test` завершился успешно. Xcode вывел предупреждение `Metadata extraction skipped, no AppIntents.framework dependency found`; предупреждений компилятора Swift по изменённому коду нет.
- `make logs ARGS="--last 5m"` и `make logs CAT=AppLog ARGS="--last 5m"` завершились с кодом 0 без синтаксических ошибок; вывод пустой.
- Интерактивный GUI вручную не запускался. Для ручной проверки запустить `make run`, затем выполнить `make logs ARGS="--last 5m"` (события БД) и `make logs CAT=AppLog ARGS="--last 5m"` (события приложения); для наблюдения в реальном времени — `make logs-stream CAT=AppLog`.

