# Проверка Niti

19 ноября: проект переименован в **Niti**, подписанные Archive/IPA **1.0.0 (4)** проверены; backend 128/128, iOS core 29/29, native UI 1/1 и HTTP/SMTP 8 групп PASS. Новая версия не загружена и не развернута. [Изменения, сохраненные идентификаторы и внешние настройки](RENAMING.md). Описанные ниже build 1–3 и прежние проверки относятся к выпускам до переименования.

Обновлено: 19 ноября 2026; история проверок 18 ноября сохранена ниже. Рабочая директория `/Users/mellennial/Job/Avantage/Niti`. Проверки выполнены на macOS Apple Silicon, Xcode 27.2 / Swift 6.4.2, Python 3.12.14, Docker Desktop 28.5.1, PostgreSQL 16 с PostGIS 3.7. iOS deployment target 17; фактические Simulator-прогоны используют iOS 27.2.

## Повторная ошибка подключения в 08:57 Алматы — 19 ноября

В этом окне холодный старт не подтвержден: Render не перезапускался, 28/28 readiness в 03:56–03:58 UTC вернули 200 за 41–106 ms. Пользователь открыл `/health/ready` в Safari на том же iPhone и получил `status: ready`. Отдельный live API smoke в 04:00 UTC прошел health, парольный вход тестового аккаунта, session, profile, cities/districts, feed, refresh, восстановленную session и logout; контент и учетная запись не менялись. [Логи сервера](../.runtime/render-recurrence-20261119-summary.json), [API smoke](../.runtime/server-incident-20261119-recurrence-api.json).

Devicectl обнаружил на iPhone developer-установку `1.0.0 (1)`, а не Distribution build 3. Исходная Debug-конфигурация без локального override указывала на `127.0.0.1:8000`; это согласуется с сообщением об ошибке соединения. **Точный runtime URL текущей установки не прочитан**: LLDB завершился аварийно до чтения полей, после чего процесс приложения успешно возобновлен через SIGCONT. Данные сессии и Keychain не читались. [Границы диагностики](../.runtime/physical-findudu-config-diagnostic-20261119.json).

Исправлен обычный Run в Xcode: игнорируемый `DebugDevice.local.xcconfig` задает HTTPS preview/120 s только для iPhoneOS Debug; generator сохраняет Debug-only include, а build phase отклоняет физический Debug с loopback URL. Реальные `xcodebuild -showBuildSettings` подтвердили device Debug HTTPS/120, Simulator Debug loopback/25 и неизменный Distribution Release HTTPS/120/build 3. Guard проверен для IPv4, IPv6 и localhost; независимый review прошел. [Проверка конфигурации](../.runtime/device-debug-configuration-proof-20261119.json).

Developer Release `1.0.0 (3)` из того же финального архива установлен и запущен на физическом iPhone без uninstall; devicectl подтвердил номер 3. HTTPS Render/timeout 120 проверены в устанавливаемом подписанном Bundle. Runtime Bundle через LLDB повторно не читался; успешный пользовательский сценарий после установки пока не подтвержден. [Установка и запуск build 3](../.runtime/physical-findudu-build3-proof.json).

Сразу после успешного запуска build 3 (04:07:23 UTC по mtime launch-отчета) Render зарегистрировал `/auth/refresh` 200, `/auth/session` 200, `/cases` 200 и остальные запросы каталога/активности 200. Отдельных проверочных login/health запросов в этом окне не выполнялось. Это согласуется с восстановлением сессии установленным приложением, но логи не содержат атрибуции устройству/пользователю и не заменяют визуальную проверку. [Логи после установки](../.runtime/render-after-build3-install-20261119.json).

Полный повтор backend на локальной изолированной `findudu_test`: **122/122 PASS**, 47.81 s, без failed/errors/skipped. Production DB, email и APNs не использовались. Проверены auth/password/session, доменные ACL и согласия/чат, модерация, API, hosting и провайдеры. [Отчет](../.runtime/backend-recurrence-20261119-20261119T040525Z.json). Это локальная функциональная проверка; многопользовательский сценарий на реальных устройствах остается отдельным шагом.

## Запуск клиента и выпуск build 3 — 19 ноября

| Проверка | Результат | Свидетельство |
|---|---|---|
| Render: два утренних запуска | **104.7 s** (02:48:12–02:49:57 UTC) и **101.4 s** (03:23:54–03:25:36 UTC); migrations/journal SUCCESS, штатные остановки по signal, цикла падений нет | [Incident summary](../.runtime/render-incident-20261119-summary.json) |
| Текущее состояние backend | Тот же LIVE commit `c13ad3d`/migration `0003_password_auth`, service `not_suspended`; ready 200/0.493 s в 03:31:44 UTC, Neon SELECT успешен | `.runtime/render-incident-20261119-readonly.json` |
| Startup и прежние контракты | **25/25 PASS**, 0 failures/skips/runtime warnings, iPhone 17 / iOS 27.2 Simulator; synthetic URLProtocol | `.runtime/FinduduStartupFinal.xcresult` |
| Принятие правил и отложенная ссылка | **1/1 PASS** после узкой финальной правки; 0 failures/skips/runtime warnings | `.runtime/FinduduStartupPolicyFinal.xcresult` |
| Независимый review | Прежние findings закрыты; оставшихся P1/P2 в проверенных AppState/APIClient/Repositories не выявлено; source SHA-256 зафиксированы | [Review](../.runtime/ios-startup-independent-review-20261119.json) |
| Визуальный повтор startup-сценариев | **3/3 PASS**, synthetic HTTP/Simulator; медленный ответ, offline и повтор | [Client proof](../.runtime/startup-client-proof.json), `.runtime/FinduduStartupVisualFinal.xcresult` |
| Build 3 | **Archive/IPA validation PASS; upload SUCCESS**, одна попытка, `2026-11-19T03:48:37.641863Z`, Xcode exit 0; Apple accepted for processing. Завершение processing не подтверждено; отдельная прямая установка и запуск описаны выше | [Release report](../.runtime/ios-distribution/release-result-build3.json) |

Проверены шестисекундный предел ожидания UI без отмены сети, статичный cache до свежего refresh и `/auth/session`, актуальные terms/ограниченный аккаунт, один общий refresh и сохраненный request ID, повтор policy-read без новой ротации, защита нового входа от позднего 401 и epoch-границы deep link/catalog/session. Отдельная регрессия подтвердила открытие отложенной ссылки после принятия актуальных правил. Полный прогон 25 тестов предшествует последней узкой правке; после нее выполнен целевой тест, эти результаты не объединяются в новый полный прогон.

Метаданные БД подтвердили одну цепь: старый refresh token использован 02:50:05 UTC, выданный replacement ни разу не использован; повтор старого токена 03:25:42 вызвал `refresh_reused` и отзыв семейства. Интервал 35 минут 37 секунд превышает retry cache 300 секунд. Потеря HTTP-ответа или ошибка сохранения на клиенте остаются гипотезами; точная причина на устройстве и равенство body request IDs серверными логами не доказаны. Пароли пользователей, access/refresh tokens и персональные поля БД не считывались.

Внешняя диагностика выполняла только чтение: restart/deploy, изменения backend, TTL и платных планов не было. Изменение ника отменено пользователем; соответствующий код не менялся. Upload build 3 подтвержден; завершение processing и установка через TestFlight остаются отдельными шагами. Прямая developer-установка и запуск выполнены позднее, см. выше. Пользователь сообщил об успешном открытии прежнего приложения до установки исправления; это не проверка build 3.

## Диагностика физического iPhone и build 2 — 18 ноября

Причина сбоя получения кода около 17:33 UTC подтверждена на самом iPhone: у установленного `app.findudu.ios`, версия `1.0.0 (1)`, Bundle содержит `API_BASE_URL=http://127.0.0.1:8000` и `API_REQUEST_TIMEOUT=25`. Devicectl показывает developer-установку; LLDB прочитал только эти поля и номер build через `NSBundle`. Compiler DEBUG flag отдельно не считывался. Это localhost самого телефона, поэтому запрос не поступал во внешний backend. Диагностический breakpoint удален, процесс detached; ни переустановки, ни удаления данных при диагностике не было. [Санитизированный proof](../.runtime/physical-findudu-config-proof.json).

В 17:33 Render отвечал на readiness 200 за 26–149 мс; новых auth challenges за 17:20–17:35 не было. Отдельный последующий hosting-инцидент: штатный shutdown в 17:34:37, первый GET пробуждения около 17:36:23, новый Uvicorn в 17:38:11 — около 109 секунд. DNS/TLS устанавливались быстро, HTTP-ответ ожидался дольше тайм-аута; позже ready восстановился до 200/0.234 секунды без restart или нового deploy. [Начальная проверка](../.runtime/render-otp-incident-readonly.json), [восстановление](../.runtime/render-otp-incident-recovery.json). Долгий cold start не является установленной причиной обращения приложения к localhost.

| Проверка обновления | Результат | Свидетельство |
|---|---|---|
| Полный backend, включая пароль/reauth/удаление и диагностику | **122 PASS**, 43.25 s | `.runtime/backend-password-full-tests.log` |
| Canonical UUID request ID и безопасные stage durations | **22 targeted PASS**, 1 DB-сценарий исключен из этого узкого прогона; Ruff PASS | `backend/tests/test_api_contract.py`, `backend/tests/test_hosting.py` |
| iOS password/network core | **14/14 PASS**, 0 failures/skips | `.runtime/FinduduPasswordCore.xcresult` |
| iOS маленький экран / темная тема | **2/2 PASS**, 0 failures/skips | `.runtime/FinduduPasswordSmall.xcresult` |
| Подписанные Release Archive / IPA build 2 | **PASS**: `1.0.0 (2)`, Apple Distribution, HTTPS Render, timeout 120, без ATS-исключений, privacy manifest совпадает | `.runtime/ios-distribution/release-result-build2.json` |
| Физический iPhone: установка, запуск и конфигурация build 2 | **PASS**: Developer Release установлен без удаления данных, процесс запущен; LLDB напрямую подтвердил HTTPS Render/120/build 2, затем detached | `.runtime/physical-findudu-build2-install.json`, `.runtime/physical-findudu-build2-launch.json`, `.runtime/physical-findudu-build2-config-proof.json` |
| Физический iPhone: запрос OTP пользователем | **Частично подтверждено пользователем**: код получен, экран ввода кода показан; успешная проверка кода и завершение входа не подтверждены | `.runtime/physical-findudu-build2-user-smoke.json` |
| Нативный Simulator с живым API: парольный вход | **Шаги PASS**: login → реальная лента → terminate/relaunch → Keychain restore → Settings password reauth. Основной XCTest имеет FAILED из-за test harness locator следующего шага | `.runtime/password-client-proof.json`; приватный `.runtime/FinduduPasswordLiveFinal.xcresult` |
| Нативный live continuation | **1/1 PASS**: экран удаления/поле пароля, пустой пароль блокирует удаление, X закрывает экран, logout возвращает стартовый экран. Пароль и аккаунт не менялись, OTP не запрашивался | `.runtime/password-client-proof.json`; приватный `.runtime/FinduduPasswordContinuationFinal.xcresult` |
| Upload финальной build 2 | **SUCCESS**, первая попытка, 18:06:27 UTC, Xcode exit 0; Apple приняла пакет в обработку. Завершение обработки не подтверждено | `.runtime/ios-distribution/release-result-build2.json` |
| Обычная учетная запись и внешний парольный вход | **PASS**: login/session/feed/reauth/refresh/logout 200/204, неверный пароль 401; роль `user`, scope `product`, без специального обхода авторизации | `.runtime/apple-review-account-proof.json` |
| Новый backend rollout | **LIVE с 17:48:57 UTC**: commit `c13ad3d725fa896b4224c641f0261c091eff77f8`, deploy `dep-dbuu92t9fdbs73b16f6g`; ready 200/0.208 s, migration `0003_password_auth`, client request UUID возвращается | `.runtime/render-password-live-readonly.json` |

Повторный read-only GET Render API в 18:06:54 UTC подтвердил deploy `dep-dbuu92t9fdbs73b16f6g` в статусе `live`, `finishedAt=2026-11-18T17:48:57.669851Z`. [Отчет deployment](../.runtime/render-password-deployment.json).

Stage durations новой instance `-dgj8r`: configuration 7.689 s, migrations 19.405 s, deletion journal 16.102 s, initialization total 43.197 s; дочерние процессы запущены 17:47:58, Uvicorn готов 17:48:52. Миграция и журнал завершились успешно, пропуска миграций нет. Сообщение `preview_start_failed stage=migrations exit_code=255` в 17:48:56 помечено другой, старой instance `-b6tjz`; оно не означает провал новой миграции. Точный stderr старой instance не сохранялся и причина ее exit 255 не установлена.

Обычная учетная запись подготовлена и проверена через внешний API; ее пароль и email не включены в эти документы. Установка, запуск и фактическая конфигурация build 2 на физическом iPhone подтверждены отдельно. Пользователь подтвердил получение OTP и экран ввода кода, но не завершение входа. Отдельный парольный вход в нативном Simulator с живым API, лента, восстановление сессии и reauth в настройках прошли. Первый 401 вызвал XCTest: ввод латиницы на русской клавиатуре терял буквы; после English keyboard контроль с несекретным текстом прошел. Код приложения для этого не менялся. Продолжение теста открыло экран удаления и поле пароля, затем остановилось на неоднозначном locator одинаковых подписей строки настроек и кнопки подтверждения. После уточнения locator отдельный continuation завершился 1/1 PASS: пустой пароль оставляет удаление недоступным, X закрывает экран, logout возвращает стартовый экран. Удаления, смены пароля и OTP-запроса в этих тестах не было. Основной XCTest сохраняет FAILED; все live-этапы подтверждены двумя прогонами, единый suite PASS не заявляется. Санитизированный отчет — [password-client-proof.json](../.runtime/password-client-proof.json); исходные XCTest logs/result bundles с Type events имеют приватный доступ и не предназначены для публикации. Финальная build 2 успешно загружена в 18:06:27 UTC с первой попытки, Xcode exit 0, принята Apple в обработку. Processing completion и установка через TestFlight еще не подтверждены. Далее сохранены доказательства первого внешнего запуска и предыдущих сборок.

## Внешний preview и реальная email-авторизация

Проверено 18 ноября 2026, 17:13–17:15 UTC. Бесплатный стенд [findudu-preview.onrender.com](https://findudu-preview.onrender.com) развернут из commit `faf78ed9e869c40f76889d363827f0e5a0cc99ac` приватного GitHub-репозитория.

| Проверка | Фактический результат | Свидетельство |
|---|---|---|
| Render deployment | **LIVE**; service `srv-dbutobm1egvs739knf6g`, deploy `dep-dbutoce1egvs739knhpg`, завершен 17:13:37 UTC | `.runtime/render-live-verification.json` |
| HTTPS API и worker | `/health/live` и `/health/ready` **200**; heartbeat свежий и продвигается; в проверенных 52 строках startup/app logs нет ошибок запуска или worker cycle | `.runtime/render-live-verification.json` |
| Основная Neon БД | PostgreSQL 16, PostGIS 3.3.10, migration `0002_domain_integrity`; Alembic no drift, TLS 1.3 с проверкой сертификата и hostname | `.runtime/neon-preview-deployment.json`, `.runtime/preview-preflight-cloud-live.json` |
| Независимый журнал | Отдельный Neon Free проект, таблица журнала инициализирована; проверенное TLS-соединение | `.runtime/neon-preview-deployment.json`, `.runtime/render-live-verification.json` |
| Cloud preflight | **PASS**: настройки staging, независимые секреты, обе TLS БД/PostGIS, HTTPS readiness | `.runtime/preview-preflight-cloud-live.json` |
| Публичные страницы и AASA | `/privacy`, `/terms`, `/support` доступны с настроенными оператором и support; AASA содержит точный `IOS_APPLICATION_IDENTIFIER` | `.runtime/preview-preflight-cloud-live.json` |
| Реальный внешний OTP через Resend | **PASS**: provider event `delivered`, delivery state `sent`; request/delivery/verify/session/refresh **200**, logout **204** | `.runtime/live-email-smoke.json` — локальный отчет с адресом получателя, не для публикации |
| Целевые hosting/email проверки после выбора Resend | **20 PASS**, Ruff PASS; проверены provider/key drift, приватный runtime key и Resend default в initializer/blueprint | `backend/tests/test_hosting.py`, `backend/tests/test_email_providers.py` |

Email smoke выполнен только для разрешенного владельцем внешнего ящика. Сессия осталась в scope `onboarding`, `onboarding_completed=false`, правила не принимались. Внешний многопользовательский продуктовый сценарий, согласия, чат и удаление этим тестом не проверены. В cloud preflight поле `unverified` перечисляет проверки вне его собственного scope; отдельный email smoke выше подтверждает фактическую доставку.

Подписанный Release Archive и экспортированный IPA `1.0.0 (1)` прошли validation 17:17 UTC: Apple Distribution, профиль `A48N5PU8DJ.app.findudu.ios`, arm64, реальные HTTPS URL, timeout 90 секунд, ATS-исключений нет, privacy manifest совпадает с source. Артефакты: `.runtime/ios-distribution/Findudu.xcarchive`, `.runtime/ios-distribution/export/Findudu.ipa`; [метаданные](../.runtime/ios-distribution/release-result.json). Первая попытка upload в 17:17 UTC остановилась **до передачи сборки**: `App record with bundle identifier app.findudu.ios not found on App Store Connect`. Пользователь создал карточку Niti, после чего **повторный upload того же IPA `1.0.0 (1)` завершился успешно 17:20:58 UTC, Xcode exit 0**, без пересборки. [Отчет успешной загрузки](../.runtime/ios-distribution/upload-attempt-after-record.json), [итог Release](../.runtime/ios-distribution/release-result.json). Первая неуспешная попытка сохранена в `upload-attempt.json` и `release-result-before-record.json`; это не было ошибкой signing, сессии Apple или 2FA. Xcode принял сборку для обработки (`accepted_for_processing`, состояние `processing` на момент окончания upload). Завершение обработки Apple, доступность в TestFlight и установка именно через TestFlight на физический iPhone пока не подтверждены. HTTP-проверка AASA не доказывает работу Universal Links на устройстве. Предыдущий диагностический Debug IPA с localhost помечен `NOT_FOR_UPLOAD.txt` и не используется для загрузки.

## Обновление UI и подготовка TestFlight

Последние iOS-прогоны после перехода на native TabView и X/check в модальных заголовках:

| Прогон | Результат | Артефакт |
|---|---|---|
| Simulator cloud smoke, iPhone 17 / iOS 27.2 | **2/2 PASS**, 0 warnings, 0 skips: реальный APIClient города/районы, URLSession health 200/ready, app HTTPS config/timeout 90, launch/email keyboard/local validation | `.runtime/FinduduRenderSmoke.xcresult` |
| 4 вкладки, отдельный plus, возврат на выбранную вкладку, нажатия по краям X/check | **2/2 PASS**, без пропусков | `.runtime/FinduduNativeNavigation2.xcresult` |
| 7 unit + новый реальный OTP, onboarding, карта, публикация, завершение дела, профиль | **8/8 PASS**, без пропусков | `.runtime/FinduduNativeLive.xcresult` |
| iPhone 17e dark: OTP, чат, крупный текст, вкладки и модальные окна | **3/3 PASS**, без пропусков | `.runtime/FinduduNativeSmallDark.xcresult` |
| Device Release Archive arm64 | **PASS, unsigned**; manifest совпадает с source, AppIcon и encryption declaration присутствуют, ATS-исключений нет | `.runtime/ios-distribution/Findudu-unsigned.xcarchive`, `unsigned-archive.log` в той же директории |
| Почтовый адаптер Brevo | **9/9 PASS**, mock transport: неизменный payload/UUID, дубликаты, 3xx/4xx/5xx, отсутствие приватных данных в ошибке | `backend/tests/test_email_providers.py` |
| Полный backend после подготовки hosting/email | **75/75 PASS**, 31.49 s; Ruff app/tests/migrations PASS | `.runtime/backend-preview-tests.log` |
| HTTP/SMTP smoke после изменений | **8 групп PASS**, включая restart, согласия и удаление | `.runtime/backend-preview-smoke.log` |
| Обновленный Docker Compose | API/DB/Mailpit healthy, worker running, ready=200; Alembic no drift | `.runtime/compose-preview-build.log` |
| Пакет первого запуска Render/Resend | **67 файлов**, 163993 bytes; каждый remote Git blob совпадает с manifest, проверен allowlist и отсутствие приватных значений | `.runtime/ KEEP7 -source-resend-20261118.tar.gz`, `.runtime/ KEEP8 -github-publication-resend.json` |

Simulator cloud smoke не запрашивал OTP, не создавал новых писем или аккаунтов. Release-код и загруженный IPA не менялись: добавлены только тесты. Этот прогон не заменяет вход, onboarding, продуктовый сценарий или физический TestFlight.

Во время проверки исправлен `points-ledger limit=100 → 50`: прежний запрос давал 422 и ломал экран активности. Выбранная вкладка сохраняется после закрытия composer. Проверены реальные области нажатия до 21 pt от центра toolbar-кнопок, даже когда UIKit сообщает внутренний AX frame 36 pt.

В NativeLive есть один runtime warning `Invalid frame dimension (negative or non-finite)` без source/backtrace; причина не установлена, визуального дефекта на снимке не найдено. В отдельных navigation и small-dark прогонах runtime warnings отсутствуют. Нельзя считать это доказательством полного отсутствия runtime предупреждений.

Актуальные снимки: feed/nearby/activity/profile, filters, composer-empty и small-dark*. Большие светлые `large-text*.png` ниже относятся к предыдущей версии панели. На физическом iPhone и runtime iOS 17–26 новая навигация еще не проверялась.

Unsigned архив выше не пригоден для распространения: подписи нет, URL остаются заглушками. Внешний HTTPS стенд и email-доставка уже подтверждены отдельными проверками выше. Новый подписанный Release Archive и IPA с реальным URL проверены отдельно выше; повторный upload после создания карточки App Store Connect прошел, processing и TestFlight installation пока не подтверждены. [Текущее состояние выпуска](TESTFLIGHT.md).

Далее сохранены результаты предыдущего полного локального этапа.

## Backend и данные

| Проверка | Фактический результат | Свидетельство |
|---|---|---|
| Полный pytest на настоящем PostgreSQL/PostGIS | **56 passed**, 31.78 s | `.runtime/backend-final-tests.log` |
| Ruff app/tests/migrations | **PASS** | `backend/.venv/bin/ruff check backend/app backend/tests backend/migrations` |
| Реальная конфигурация INFO-логов API и редактирование ошибок | **1/1 targeted PASS** после настройки handler | `tests/test_api_contract.py`, без искусственного повышения уровня в тесте |
| Alembic upgrade + check | **PASS**, head `0002_domain_integrity`, no drift | `uv run alembic check` |
| Сетевой smoke с API/worker/Mailpit | **8 групп PASS**, три отдельных аккаунта | `.runtime/backend-final-smoke.log`, `.runtime/smoke-result.json` |
| Encrypted backup → отдельный restore clone → deletion replay | **PASS**, восстановлено 34 дела | `.runtime/backup-final-check.log`, `.runtime/backups/20261118T155319Z.dump.fernet` |
| Docker image, Compose migrations/API/worker/Mailpit | Финальный образ запущен; API, БД и Mailpit healthy, worker running; ready=200 | `.runtime/docker-final-build.log`, `.runtime/compose-final-up.log` |
| OpenAPI из текущего приложения | 95 paths, 86 schemas | `docs/openapi.json` |
| Seed повторный запуск | 0 новых дел при повторе, без reset | `python -m app.seed` |

Тесты изолированы от основной БД: pytest использует временные схемы, smoke выделенную test DB, restore новую БД `findudu_restore_<uuid>`. Восстановление не заменяло основную БД. Тестовые аккаунты и вымышленные публикации UI создавались в локальной development БД.

56 тестов покрывают 22 сценария auth/worker/provider, 26 доменных сценариев, 7 staff/privacy/deletion и один контракт ошибок. Включены concurrent accept, смена версии вопроса, revoke/block, ledger dedup/множители/месяц/коррекции, георадиусы/FTS, анонимные DTO, недопустимый private доступ, idempotency, refresh replay, worker lease/fencing, ограниченная сессия, CSRF, HTML escaping, доступ к благодарностям после block/ban и очистка вторичных данных.

Сетевой smoke проходит реальную цепочку: случайные OTP через SMTP→Mailpit; публикация A; приватная подсказка B, закрытая C; полезность +20; отклик и два согласия; обмен сообщениями и retry; подтвержденное раскрытие +100/+50 ровно один раз; перезапуск API/worker с сохранением данных; отказ от контакта и внешний результат без ложной награды; блокировка; два принятых свидетеля; reauth и удаление через worker с сохранением независимого чужого дела. Итого в контрольном сценарии 170 баллов, повтор не меняет сумму.

## iOS: предыдущие локальные прогоны

Следующие результаты относятся к ранним локальным артефактам, а не к новому подписанному Release с внешним backend. Debug и Release Simulator собирались успешно. Release проверялся отдельной командой с ad-hoc подписью, без Apple Team и без физического Archive; журнал `.runtime/ios-release-build.log`. Отсутствие AppIntents dependency дает предупреждение metadata extraction, не ошибку сборки.

В первоначальном Release bundle до подключения внешнего стенда проверены `API_BASE_URL`/`PUBLIC_WEB_URL`: использовались ожидающие настройки HTTPS `example.invalid`, ATS-исключений не было. Текущая подписанная build 2 содержит действующий HTTPS Render URL, проверенный выше. Строка debug launch argument `ui-testing-reset-session` в бинарнике отсутствует. Это не заменяет настройку действующих production URL перед Archive.

На iPhone 17 / iOS 27.2 прошли **7 нативных тестов**: nullable privacy DTO, неизвестные состояния/даты, операции Keychain, изоляция черновиков по аккаунту, сохранение исходных snake_case ключей динамических ответов. Последний тест воспроизвел реальную ошибку до ее исправления.

**MainFinal PASS**: `.runtime/FinduduMainFinal.xcresult` содержит 7 unit + UI-сценарий настоящего случайного email OTP через Mailpit → новый профиль/район/правила → лента → карта → заполнение и публикация дела → чтение созданных деталей → активность → профиль → настройки. Обхода авторизации и фиксированного кода в этом сценарии нет.

Отдельно прошел UI-сценарий seed-аккаунта: email OTP → существующий чат → отправка текста → подтвержденное сообщение без pending → перезапуск приложения с восстановлением из Keychain → максимальный Dynamic Type. **SmallDark PASS**: `.runtime/FinduduSmallDark.xcresult` — 7 unit + 2 UI на меньшем iPhone 17e / iOS 27.2 в темной теме: тот же сценарий чата и проверка четырех вкладок. Итого в этом bundle 9 passed, 0 failed, 0 skipped; в MainFinal 8 passed, 0 failed, 0 skipped.

После последней правки цвета вторичного текста отдельно повторен **VisualFinal PASS**, 1 UI test / четыре вкладки, `.runtime/FinduduVisualFinal.xcresult`. Финальные снимки меньшего экрана: [темная лента](screenshots/small-dark.png), [карта](screenshots/small-dark-nearby.png), [активность](screenshots/small-dark-activity.png), [профиль](screenshots/small-dark-profile.png), [чат с клавиатурой](screenshots/small-dark-chat.png).

Просмотрены фактические снимки [ленты](screenshots/feed.png), [карты](screenshots/nearby.png), [дела](screenshots/detail.png), [чата с клавиатурой](screenshots/chat.png), [профиля](screenshots/profile.png), [настроек](screenshots/settings.png), [ленты с крупным текстом](screenshots/large-text.png) и [профиля с крупным текстом](screenshots/large-text-profile.png). Это результаты работы с локальной БД, не SwiftUI Preview или статические макеты. Проверка Simulator не заменяет проверку физического устройства.

## Исправления, найденные исполнением

- API раньше мог отвечать до commit: следующий DELETE не видел только что созданный reauth proof. DB dependencies переведены на function scope, сетевой сценарий повторен успешно.
- Unsigned Simulator не сохранял сессию в Keychain. Воспроизводимые команды используют ad-hoc signing; операции Keychain проверены нативным тестом.
- Dynamic Record декодировал snake_case ключи иначе, чем ожидали экраны статистики. Добавлена проверка исходного JSON и исправлено декодирование словаря.
- API INFO-журнал подавлялся конфигурацией Uvicorn; добавлен отдельный handler с безопасными метаданными. Проверка контракта подтверждает level, runtime ответы и отсутствие query/private input.
- Исправлены тела запросов апелляции и reject/withdraw отклика, а также выбор keep/replace/remove при правке проверочного вопроса.
- В чате проверены отправка при открытой клавиатуре и отсутствие перекрытия нижней навигацией. Обычное privacySensitive поле проверочного ответа больше не вызывает системное предложение сохранить пароль; ответ доступен автору до публикации. OTP остается защищенным полем.
- Community excerpt, старый ник в blocked list и device_label очищаются при удалении; благодарности применяют единый ACL в профиле, прямом доступе и жалобе.

## Что этими проверками не доказано

- Внешние многопользовательские продуктовые сценарии, удаление/restore на cloud-стенде, а также cooldown/recovery/ошибки реального почтового провайдера. Одиночный внешний email-вход подтвержден; локальные SMTP и mock transport проверки покрывают дополнительные сценарии отдельно.
- APNs на физическое устройство: push отключен, реальная доставка не проверена.
- Полный продуктовый сценарий на физическом iPhone, Universal Links на устройстве, завершенная обработка Apple и доступность сборки в TestFlight, App Review и юридическая проверка документов. HTTPS staging, AASA по HTTP и подписанный Release Archive/export с реальным URL подтверждены отдельно.
- Нагрузочные пределы, внешний backup storage/ротация/репликация журнала удаления и мониторинг выбранного VPS.
- Визуальная проверка staff web-панели в браузере: browser access host оказался недоступен, попытка native fallback не дала подтвержденной страницы. Проверены серверные HTML-ответы, авторизация, CSRF, ACL и escaping; это не браузерное визуальное доказательство.
- Полное прохождение VoiceOver и всех сценариев разрешений на физическом устройстве. У компонентов есть accessibility labels и системные controls; окончательная проверка включена в release checklist.

Повторяемые команды — [LOCAL_DEVELOPMENT.md](LOCAL_DEVELOPMENT.md). Допуск к внешнему выпуску — [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md).
