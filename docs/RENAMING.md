# Переименование Findudu → Niti

19 ноября 2026. Исходная папка уже была переименована владельцем в `/Users/mellennial/Job/Avantage/Niti` до начала работы. Корневая `.git` отсутствует; перед применением изменений сохраняется локальная резервная копия изменяемых исходников.

## Инвентаризация до изменений

Поиск без учета регистра обнаружил **736 вхождений в 86 файлах**. Проверены 162 текстовых исходника/конфигурации. Зависимости, `.runtime` с историческими архивами и отчетами, кеши, Xcode user state и секретные `.env` исключены из массовой замены. Локальные xcconfig проверены отдельно; секретов в них нет. Полный список с файлами, строками и первоначальной классификацией: [occurrences-before.json](rebrand/occurrences-before.json).

| Первичная категория | Вхождений | Решение |
|---|---:|---|
| Пользовательский бренд и имя пакета | 48 | Niti: SwiftUI Brand, accessibility, ранги, OpenAPI, HTML, письма, push title, Python package |
| Проект и скрипты | 360 | Niti.xcodeproj, Niti/NitiTests/NitiUITests, scheme/module/executable, пути, NITI build settings |
| Документация и спецификации | 163 | Обновить текущий бренд; сохранить ссылки на реальные исторические артефакты |
| Техническая совместимость — ручная проверка | 150 | Сохранить адреса, auth/storage/provisioning identifiers; обновить только действительно брендовые части |
| Приватные локальные build settings | 14 | Перенести файл и имена переменных, сохранив значения API/signing |
| История примененных миграций | 1 | Сохранить без изменений |

После изменений осталось 217 строк с прежним названием в 58 исходных файлах: стабильные идентификаторы, адреса, проверки совместимости и исторические ссылки. [Классификация остаточных вхождений](rebrand/occurrences-after.json). В пользовательских шаблонах старого названия нет.

В проекте **нет XcodeGen/project.yml**. Фактический источник генерации — `ios/generate_project.py`; он обновлен вместе с проверяемым `.xcodeproj`, plist, xcconfig и scheme. Не добавляется второй, расходящийся генератор.

## Сохраненные контракты

- Bundle ID `app.findudu.ios`, test Bundle IDs, team `A48N5PU8DJ`, automatic signing и существующие entitlements по смыслу. Пути entitlements теперь внутри `ios/Niti`.
- Keychain service `findudu.session`, accounts/JSON форматы, UserDefaults keys, каталог кеша `Findudu`, черновики `Drafts`. Автоматического logout, очистки или миграции пользовательских данных нет.
- JWT issuer `findudu`, audience `findudu-ios`, signing/encryption keys, refresh rotation, terms version, server sessions и staff cookies `findudu_staff`/`findudu_csrf`.
- Базы/роли, таблица deletion journal, примененные Alembic migrations; Compose project names `findudu` и `findudu-production`, именованные volumes. Переименование Docker image/package не создает новую БД.
- API/public web URL `https://findudu-preview.onrender.com`, GitHub URL, действительные email-адреса, support/legal operator, App Store Connect app ID/SKU. Примерные домены также не заменяются выдуманными адресами Niti.
- APNs/email idempotency namespaces, SMTP Message-ID domain, notification names и logging namespaces оставлены стабильными.
- `findudu://case/...`, `findudu://invite/...`, HTTPS `/c/...` и `/i/...` принимаются клиентом. Добавлена схема `niti://` для тех же двух типов. Backend продолжает выдавать `findudu://`, чтобы ссылки открывались и в старых сборках.
- Старые `FINDUDU_ENV_FILE`, `FINDUDU_UNSIGNED_VALIDATION`, `FINDUDU_PASSWORD_UI_CREDENTIALS` поддерживаются как aliases. Основные настройки и примеры используют NITI.

Новые письма показывают Niti и сохраняют прежний sender address. Уже сохраненные outbox payloads не переписываются: повтор отправляет те же bytes/ключ идемпотентности. UI и публичные страницы сохраняют прежнюю структуру и функции.

## Проверки

Новый номер — **1.0.0 (4)**. [Машинный отчет](rebrand/verification.json), [снимки UI](../.runtime/rebrand-20261119/ui-attachments/manifest.json).

| Проверка | Результат |
|---|---|
| Backend на изолированной локальной PostgreSQL `findudu_test` | **128/128 PASS**, 52.24 s, без failed/errors/skipped; [JUnit](../.runtime/rebrand-20261119/backend-tests.xml) |
| iOS contract/startup/rename + read-only preview catalog | **29/29 PASS**, 0 skips/runtime warnings; [xcresult](../.runtime/rebrand-20261119/NitiCoreFinal.xcresult) |
| Native UI, iPhone 17 / iOS 27.2 Simulator | **1/1 PASS**, реальное локальное OTP-письмо с именем Niti, onboarding, лента, карта, публикация, профиль, настройки, terminate/relaunch с сохранением входа; [xcresult](../.runtime/rebrand-20261119/NitiLiveUI.xcresult) |
| HTTP/SMTP smoke с тремя локальными аккаунтами | **8 групп PASS**: приватность/ACL, подсказки, согласия/чат, награды, restart, блокировка, reauth/удаление; [отчет](../.runtime/rebrand-20261119/smoke/smoke-result.json) |
| Публичные страницы и OpenAPI на новом локальном backend | **PASS**, 5 HTML routes с Niti; старый `findudu://case/` остается в публичном preview; [отчет](../.runtime/rebrand-20261119/public-pages.json) |
| Подписанный Release Archive + distribution IPA | **PASS**, arm64, `Niti`/build 4, прежние Bundle ID/team/application-identifier, прежний Keychain access-group entitlement, HTTPS/120, без ATS-исключений, прежний privacy manifest; distribution `get-task-allow=false` |
| Генератор / Debug config / Ruff / Docker | **PASS**: воспроизводимы project/scheme/plist/strings; device HTTPS120, Simulator loopback25; backend image собирается; Ruff чистый |
| Секреты, email addresses, миграции | **PASS**, сравнение с резервной копией; изменены только display name EMAIL_FROM и путь локального deletion journal после перемещения корня |

Архив: [Niti-build4.xcarchive](../.runtime/rebrand-20261119/Niti-build4.xcarchive). IPA: [Niti.ipa](../.runtime/rebrand-20261119/export-build4/Niti.ipa). Проверенный backend-пакет: [niti-preview-source.tar.gz](../.runtime/rebrand-20261119/niti-preview-source.tar.gz), 69 файлов без секретов.

Первая попытка iOS compile выявила отсутствующий initializer ProductRepository(api:); исправлено до финального зеленого прогона и Release archive. Native UI повторил известное до переименования предупреждение `Invalid frame dimension (negative or non-finite)`; тест прошел, снимки стартового экрана и ленты просмотрены. Источник предупреждения не локализован, отсутствие runtime warnings для UI не заявляется. Чистый core suite — без предупреждений.

**Границы проверки:** это локальный backend/Simulator и подписанный экспорт. Niti build 4 не загружен в App Store Connect, backend не развернут в Render, физический iPhone не обновлялся. Исторический upload build 3 не относится к новой сборке. Все временные API/worker, поднятые для проверки, остановлены; существующие контейнеры и primary DB не пересоздавались.


## Внешние настройки — вручную

| Сервис | Действие | Что сохранить |
|---|---|---|
| App Store Connect, существующая карточка `6836439668` | Изменить локализованное название на Niti; обновить описание beta/app, What to Test, review notes и снимки. Подготовленный текст в `release/app-store-connect.json`. Доступность имени проверяется в Apple. Добавить следующую сборку в текущие группы TestFlight после ее загрузки/обработки | Ту же карточку, Bundle ID, SKU, владельца и тестировщиков |
| Apple Developer → Identifiers | При необходимости изменить только описание App ID на Niti | `app.findudu.ios`, team, capabilities, сертификаты и provisioning identity |
| Render → Environment | Привести display name в `EMAIL_FROM` к `Niti <существующий адрес>`; затем развернуть проверенный backend. Новый код также распознает старый display name Findudu | Точный email address, все секреты, database URLs и `findudu-preview.onrender.com` |
| Resend/Brevo | При наличии вручную заданного sender display name или шаблонов обновить их на Niti. В используемом Resend имя отправителя передается backend в `from` | Проверенный домен/адрес, API keys и историю доставок; новый домен не нужен |
| Render, Neon, GitHub | Переименование технических resource/repository names **не требуется** для пользовательского бренда. Не менять отдельно от provisioning/deploy configuration: в проекте сохранены действующие имена/URL | Service/project IDs, hostname, repo URL, database/role names и bindings |

Эта работа не создает новые облачные ресурсы и не публикует новую сборку автоматически. Исторические `.runtime` файлы с названием Findudu оставлены неизменными как доказательства прежних выпусков.

## Иконка

Wordmark — нативный текст `Niti` в SwiftUI и HTML. Растровый AppIcon обновлен встроенным imagegen (навык imagegen), затем экспортирован в требуемые 1024×1024 без alpha. Итог: `ios/Niti/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png`.

Final prompt: “Refine this existing Niti app icon without changing its glyph or orange dot identity. Strict production asset requirements: exact square 1024 by 1024 pixels, completely flat solid pure white #FFFFFF opaque background, flat black #121212 lowercase n, flat orange #CC5200 circular dot, absolutely no texture, grain, gradients, shading or shadows. Vertically and horizontally center the combined n-and-dot mark optically within the square, keeping generous equal outer whitespace above and below. Preserve the heavy rounded sans-serif n and the dot to its lower right. Keep only n. and no other text. Sharp vector-like edges.”
