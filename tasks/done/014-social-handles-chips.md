# Задача 014: TikTok, LinkedIn и Facebook — парсинг хендлов из ссылок и чипсы в шапке контакта

## Контекст и проблема
- Сейчас в `Contact` есть поля `tgUsername`, `igHandle` и `fbUrl`, но нет отдельных полей для TikTok и LinkedIn (причём в `CRMStore.saveQuickCapture` значение `handles.linkedin` ошибочно записывается в `existing.fbUrl`).
- В шапке `ContactInspectorView` под именем показывается компактный чипс Instagram, но остальные соцсети не выведены удобными кнопками/чипсами, и нет простого способа вставить ссылку (например, `https://www.tiktok.com/@exicutive.chef`) и сохранить только чистый хендл человека.

## Цель
1. Добавить хранение **TikTok** и **LinkedIn** в SQLite и модели `Contact` (плюс нормализацию **Facebook**, оставив существующую колонку `fb_url`).
2. Реализовать единый pure-нормализатор, который принимает как полный URL (с `www.` / `m.` / query-параметрами / trailing slash / подпутями), так и голый хендл (с `@` или без), определяет платформу по URL и возвращает чистый хендл.
3. Показать все заполненные соцсети (**Telegram, Instagram, TikTok, LinkedIn, Facebook**) в шапке `ContactInspectorView` кликабельными чипсами + кнопку **`+`** для быстрой вставки ссылки с автоопределением платформы.
- В эту задачу НЕ входят: сетевые запросы для раскрытия коротких ссылок, парсинг/скрейпинг профилей, переименование/удаление колонки `fb_url`, изменение логики `coral_orders`.
- Все комментарии в коде писать исключительно на английском языке.

## Шаги реализации

### 1. Разведка
- Проверить текущие поля `Contact`, `ContactListItem`, таблицу `contacts`, последнюю GRDB-миграцию в `DatabaseManager`, логику FTS/поиска (`reindexContact`), `Normalization.swift`, `CRMStore.saveQuickCapture` (баг `existing.fbUrl = ... handles.linkedin ...`), а также все формы редактирования/создания контакта и шапку `ContactInspectorView`.
- Проверить, в каком формате сейчас хранятся `tgUsername` и `igHandle` (с `@` или без) — придерживаться **одного единого формата без `@`** для хранения (или согласовать с существующим в `Normalization.swift` и явно отразить в отчёте).
- Проверить, какие иконки уже используются для Telegram / Instagram в `ContactInspectorView`.

### 2. База данных и модели
- Добавить следующую GRDB-миграцию после последней существующей:
  - `ALTER TABLE contacts ADD COLUMN tiktok_handle TEXT;`
  - `ALTER TABLE contacts ADD COLUMN linkedin_handle TEXT;`
  - Существующую колонку `fb_url` не переименовывать и не удалять.
- Обновить `Contact` (`tiktokHandle: String?`, `linkedinHandle: String?`), `ContactListItem` (если там есть соцсети) и `CodingKeys` / маппинг колонок.
- Проверить `reindexContact` / поисковый индекс (и глобальный поиск в `ContactsTableView`, если он ищет по хендлам): добавить `tiktok_handle`, `linkedin_handle` (и `fb_url`, если не включён).
- В `CRMStore.saveQuickCapture`:
  - **исправить баг**: записывать `handles.linkedin` (прогнанный через нормализатор) в `existing.linkedinHandle` / новый контакт, а не в `existing.fbUrl`;
  - если `handles` уже содержит поля `tiktok` / `facebook` (или несложно поддержать существующие поля без переделки LLM-промпта) — также сохранять их через нормализатор.

### 3. Единый парсер/нормализатор соцсетей (`SocialHandleNormalizer` или расширение `Normalization`)
Определить платформу (`enum SocialPlatform: String, CaseIterable`: `telegram`, `instagram`, `tiktok`, `linkedin`, `facebook`) и методы:
- `parseURL(_ raw: String) -> (platform: SocialPlatform, handle: String)?` — автоопределение платформы по домену и извлечение хендла.
- `normalize(_ raw: String, for platform: SocialPlatform) -> String?` — очистка либо URL, либо напрямую введённого хендла.
- `profileURL(for platform: SocialPlatform, handle: String) -> URL?` — сборка кликабельного HTTPS-URL для открытия в браузере.
- `displayHandle(for platform: SocialPlatform, handle: String) -> String` — короткая подпись для чипса.

Правила извлечения (регистронезависимый хост, поддерживать `http://`, `https://`, отсутствие схемы вроде `tiktok.com/@user`, `www.`, `m.`, `mobile.`, `web.`, региональные поддомены `pl.linkedin.com`, query-параметры `?utm_...`, `?is_from_webapp=1`, `?mibextid=...`, фрагменты `#...`, завершающий `/`, percent-decoding и обрезку пробелов):

- **TikTok** (`tiktok.com`):
  - `https://www.tiktok.com/@exicutive.chef` → `exicutive.chef`
  - `https://www.tiktok.com/@exicutive.chef/video/123456?lang=en` → `exicutive.chef`
  - `@exicutive.chef` или `exicutive.chef` → `exicutive.chef`
  - Короткие share-ссылки (`vm.tiktok.com/...`, `vt.tiktok.com/...`) → отклонять (`nil`), без сетевых запросов; в UI показать короткую подсказку: «Вставь ссылку на профиль (`tiktok.com/@имя`), а не короткую share-ссылку».
  - URL для открытия: `https://www.tiktok.com/@<handle>`.
  - Подпись чипса: `@<handle>`.
- **LinkedIn** (`linkedin.com`):
  - `https://www.linkedin.com/in/ivan-petrov/` → `ivan-petrov`
  - `https://pl.linkedin.com/in/ivan-petrov/details/experience/?lipi=...` → `ivan-petrov`
  - `https://www.linkedin.com/company/acme-inc/` → `company/acme-inc` (сохранять префикс `company/`, чтобы `profileURL` открывал `/company/acme-inc`, а не битый `/in/acme-inc`)
  - Голый хендл `ivan-petrov` → `ivan-petrov`
  - URL для открытия: если начинается с `company/` → `https://www.linkedin.com/<value>`, иначе `https://www.linkedin.com/in/<value>`.
  - Подпись чипса: `<handle>` (или `company/...`).
- **Facebook** (`facebook.com`, `fb.com`):
  - `https://www.facebook.com/john.doe?mibextid=...` → `john.doe`
  - `https://m.facebook.com/john.doe/about` → `john.doe`
  - `https://www.facebook.com/profile.php?id=1000123456789&ref=share` → `profile.php?id=1000123456789` (нельзя обрезать до `profile.php`!)
  - `fb.com/john.doe` → `john.doe`
  - Служебные пути (`/share/...`, `/sharer/...`, `/watch`, `/groups/...` без ID профиля) → отклонять или возвращать `nil` (не сохранять `"share"` как хендл).
  - URL для открытия: если начинается с `http://` или `https://` (на случай старого значения в `fb_url`) — открывать как есть; иначе `https://www.facebook.com/<handle>`.
  - Подпись чипса: для `profile.php?id=12345` → `id:12345`, для обычного хендла → `<handle>` (для старого полного URL, если вдруг попадётся, — аккуратно отобразить извлечённый хендл через этот же нормализатор).
- **Telegram** (`t.me`, `telegram.me`):
  - `https://t.me/username?start=1` → `username`, `@username` → `username`.
  - URL: `https://t.me/<handle>`, подпись: `@<handle>`.
- **Instagram** (`instagram.com`):
  - `https://www.instagram.com/nastassia_iia/?igsh=...` → `nastassia_iia`, `@nastassia_iia` → `nastassia_iia`.
  - (Отклонять `/p/...`, `/reel/...`, `/stories/...`, чтобы не записать `"reel"` как хендл.)
  - URL: `https://www.instagram.com/<handle>/`, подпись: `@<handle>`.

*(Для всех платформ при пустой/пробельной строке — возвращать `nil`. Если передана ссылка с чужим доменом при вызове `normalize(raw, for: .tiktok)` — возвращать `nil`.)*

### 4. Интерфейс в `ContactInspectorView` (чипсы сверху + кнопка `+`)
- Под именем контакта в шапке вывести компактную переносимую строку чипсов (`FlowLayout` / `ViewThatFits` / горизонтальный wrap, чтобы чипсы не обрезались в узкой правой колонке — переиспользовать существующий layout-хелпер, если в проекте уже есть):
  - по одному чипсу на каждую заполненную соцсеть в фиксированном порядке: **Telegram, Instagram, TikTok, LinkedIn, Facebook**;
  - иконка/бейдж платформы: для существующих TG/IG оставить текущие иконки; для TikTok / LinkedIn / Facebook (так как в SF Symbols нет брендовых логотипов) — компактные единообразные монограммы-бейджи (`TT`, `in`, `f`) в стиле существующего чипса либо уже имеющиеся ассеты проекта;
  - **клик по чипсу** → открывает `profileURL` в браузере по умолчанию (`NSWorkspace.shared.open`);
  - **контекстное меню (правый клик)** на чипсе:
    - `Открыть профиль`
    - `Копировать хендл`
    - `Копировать ссылку`
    - `Удалить` (очищает только это поле у контакта через `CRMStore`)
- Рядом с чипсами добавить компактную кнопку **`+`** (например, иконка `plus` в стиле чипса с подсказкой/tooltip `Добавить соцсеть по ссылке`):
  - открывает лёгкий поповер с одним полем ввода (`Вставьте ссылку (TikTok, LinkedIn, Facebook, Instagram, TG)`) и кнопкой `Сохранить`;
  - по мере ввода показывает короткий предпросмотр распознанного результата (например: `TikTok: @exicutive.chef`), а при ошибке (неизвестный домен, `vm.tiktok.com`, `share`-ссылка) — краткую понятную подсказку и держит кнопку `Сохранить` неактивной;
  - если у контакта на этой платформе уже задан другой хендл — предупреждает в предпросмотре (`Заменит текущий: @old`);
  - при нажатии `Сохранить` (или `Enter` в этом однострочном поле поповера) записывает только чистый хендл в БД, сразу обновляет инспектор и закрывает поповер.
- **Обычная форма редактирования контакта** (если в приложении есть поля `Telegram`, `Instagram`, `Facebook` в режиме редактирования или в `NewContactSheet`):
  - добавить туда `TikTok` и `LinkedIn`;
  - прогонять все поля соцсетей через `normalize(_:for:)` при сохранении (чтобы даже вставка полной ссылки в обычное поле сохраняла только хендл).
- **Интеграция с задачей `011`:**
  - сохранение/удаление соцсети у открытого контакта перевести на существующий `handleContactListMutation(for:)` — инспектор обновляется сразу, таблица слева не перерисовывается и не перескролливается, выставляется `hasPendingListRefresh = true`.

## Критерии приёмки
- [x] Pure-тесты `SocialHandleNormalizer` в `AssKickCoreTests.swift` покрывают:
  - TikTok: `https://www.tiktok.com/@exicutive.chef` → `exicutive.chef`, ссылка с `/video/...` и query-параметрами, голый `@handle`, отклонение `vm.tiktok.com/...` и `vt.tiktok.com/...`;
  - LinkedIn: `https://www.linkedin.com/in/ivan-petrov/` → `ivan-petrov`, региональный поддомен `pl.linkedin.com`, `details/...` + query, `/company/acme` → `company/acme` с правильным `profileURL`;
  - Facebook: `https://www.facebook.com/john.doe?mibextid=...` → `john.doe`, `m.facebook.com/.../about`, `profile.php?id=1000123456789&ref=share` → `profile.php?id=1000123456789`, `fb.com/...`, отклонение `/share/...`;
  - Telegram и Instagram: ссылки с query-параметрами, `@handle`, отклонение `instagram.com/reel/...` и `instagram.com/p/...`;
  - автоопределение платформы (`parseURL`), ссылка без схемы (`tiktok.com/@user`), пустые строки и чужой домен при `normalize(raw, for:)`.
- [x] Тесты БД / `CRMStore` (на in-memory БД) проверяют:
  - GRDB-миграция добавляет `tiktok_handle` и `linkedin_handle`, не ломая существующие строки;
  - сохранение и удаление хендлов через новый метод `CRMStore` записывают только чистый хендл, сразу обновляют инспектор и сохраняют поведение `011` (`allContacts` и `contactListRevision` не меняются, `hasPendingListRefresh == true`);
  - в `saveQuickCapture` значение `handles.linkedin` сохраняется в `linkedinHandle`, а **не** в `fbUrl`.
- [x] В шапке `ContactInspectorView` все заполненные соцсети выводятся кликабельными чипсами (с контекстным меню) и кнопкой `+` для вставки ссылки с предпросмотром распознанного хендла.
- [x] `xcodegen generate` (если добавлялись файлы), `make test`, `make build` (с `make sign`) и `make verify-sign` проходят (`Authority=AssKick Local Code Signing`, без `Signature=adhoc`).

## Отчёт агента
- **Статус:** выполнено.
- **Изменённые / созданные файлы:** `app/Sources/Database/DatabaseManager.swift`, `app/Sources/Models/Contact.swift`, `app/Sources/Services/CRMStore.swift`, `app/Sources/Services/DeduplicationService.swift`, `app/Sources/Services/Normalization.swift`, `app/Sources/Views/ContactInspectorView.swift`, `app/Sources/Views/NewContactSheet.swift`, `app/Tests/AssKickCoreTests.swift`, `sql/schema.sql`, `tasks/014-social-handles-chips.md`.
- **Имя новой GRDB-миграции и затронутые колонки:** `v8_social_handles`; только `ALTER TABLE ... ADD COLUMN` для `tiktok_handle` и `linkedin_handle`. `fb_url` сохранена. Проверка миграции выполнена на in-memory SQLite, строка старой схемы сохранена.
- **Исправление бага `linkedin` → `fbUrl` в `saveQuickCapture`:** LinkedIn нормализуется и сохраняется в `linkedin_handle`; Facebook остаётся отдельным значением в `fb_url`.
- **Формат хранения хендлов и отображение чипсов/иконок в шапке:** чистые значения без `@`; Telegram и Instagram приводятся к нижнему регистру, остальные сохраняют регистр. Добавлены чипсы Telegram, Instagram, TikTok, LinkedIn и Facebook с переходом в профиль, копированием хендла/ссылки, удалением и кнопкой `+`. Короткие TikTok share-ссылки отклоняются без сетевых запросов.
- **Поиск (`reindexContact`) и форма редактирования контакта:** новые поля включены в переиндексацию и локальный поисковый blob. Форма создания и редактирования принимает ссылки и сохраняет нормализованные значения всех пяти платформ.
- **Совместимость с задачей `011` (`hasPendingListRefresh`):** соц-изменения идут через `handleContactListMutation(for:)`; инспектор получает актуальный контакт сразу, а список отложенно обновляется без изменения revision. Поведение проверено тестом.
- **Проверки (`xcodegen generate`, `make test`, `make build`, `make verify-sign`):** `make test` — 60 тестов, 0 ошибок (команды `make test` и `make build` автоматически запустили `xcodegen generate`); `make build` — успешно, приложение подписано через `make sign`; `make verify-sign` вывел `Authority=AssKick Local Code Signing`, `Signature=adhoc` отсутствует. Новый `.swift` файл не добавлялся.
- **Ручная проверка в UI (клик по чипсам, поповер `+`, перенос строк в узкой колонке):** вручную не выполнялась; проверены сборка и поведение модели/хранилища автоматическими тестами.
- **Открытые вопросы / замечания:** нет.