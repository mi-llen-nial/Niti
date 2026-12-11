# TestFlight: состояние и запуск

20 ноября 2026 года Apple приняла **Niti 1.0.0 (6)** в обработку для TestFlight. Обновлены лента, редактор, карта, входящие и профиль. Идентификатор загрузки `fa78cff6-8efd-435d-96d7-44addea4873f`. [Проверки сборки](../.runtime/redesign6/verification.json).

20 ноября 2026 года Apple приняла **Niti 1.0.0 (5)** в обработку для TestFlight. В сборке новая иконка, знакомство с приложением, фотографии пропаж и находок, сворачиваемый список на карте и поиск места по адресу. Backend развернут на действующем адресе Render. [Проверки и подтверждение загрузки](../.runtime/ux-build5/verification.json).

19 ноября: проект переименован в **Niti**, подписанные Archive/IPA **1.0.0 (4)** проверены; backend 128/128, iOS core 29/29, native UI 1/1 и HTTP/SMTP 8 групп PASS. Новая версия не загружена и не развернута. [Изменения, сохраненные идентификаторы и внешние настройки](RENAMING.md). Описанные ниже build 1–3 и прежние проверки относятся к выпускам до переименования.

19 ноября 2026. Исправлен запуск клиента при долгом ответе сервера. Подписанные Archive/IPA build `1.0.0 (3)` прошли validation. Сборка успешно загружена в App Store Connect с первой попытки 19 ноября в `03:48:37.641863 UTC`, Xcode exit 0, и принята Apple в обработку. Завершение processing и доступность build 3 в TestFlight пока не подтверждены. Developer Release `1.0.0 (3)` из того же финального архива установлен и запущен на физическом iPhone без uninstall; devicectl подтвердил номер 3. HTTPS Render/timeout 120 проверены в устанавливаемом подписанном Bundle. Runtime Bundle через LLDB повторно не читался; успешный пользовательский сценарий после установки пока не подтвержден. [Установка и запуск build 3](../.runtime/physical-findudu-build3-proof.json). [Итог build 3](../.runtime/ios-distribution/release-result-build3.json).

Утром Render Free дважды запускался за 104.7 и 101.4 секунды от старта supervisor до готовности Uvicorn. Миграции и журнал удаления завершились успешно; цикла падений нет, работает прежний commit `c13ad3d`, readiness вернул 200 за 0.493 секунды. Диагностика не выполняла restart/deploy и не меняла тарифы или backend. [Санитизированный отчет](../.runtime/render-incident-20261119-summary.json).

В клиенте ожидание ограничено шестью секундами: после этого доступны статичные сохраненные строки и повторная попытка. Фоновый запрос не отменяется; действия открываются только после свежего refresh и `/auth/session` с актуальными правилами. Повторная попытка присоединяется к текущему refresh, его request ID сохраняется в Keychain; поздний ответ старой сессии не стирает новый вход. Проверены ограниченный аккаунт, правила и отложенные ссылки. **25/25 тестов PASS**, затем **1/1 targeted PASS** после последнего исправления перехода по ссылке после принятия правил; независимый review не выявил оставшихся P1/P2 в проверенном объеме. Финальный повтор трех визуальных Simulator-сценариев также прошел **3/3 PASS**. [Санитизированное подтверждение клиента](../.runtime/startup-client-proof.json). Это локальные проверки с synthetic HTTP, не проверка build 3 на устройстве. [Review и точные source hashes](../.runtime/ios-startup-independent-review-20261119.json).

Backend retry TTL остается 300 секунд, HTTP timeout — 120 секунд. Покупок и платных изменений нет. Пользователь отменил изменение ника; код для него не менялся.

## Установка обновления

На iPhone откройте TestFlight и выберите приложение. После обработки и добавления сборки в вашу группу появится **1.0.0 (6)** с кнопкой «Обновить» или «Установить». [Сборки в App Store Connect](https://appstoreconnect.apple.com/apps/6836439668/testflight/ios).

Для подключенного iPhone выполнена прямая developer-установка того же Release build 3. Это отдельный способ доставки, не установка через TestFlight. Обычный Xcode Run исправлен: iPhoneOS Debug использует рабочий сервер; localhost на физическом iPhone теперь останавливает build phase. Simulator сохраняет локальный API. См. [настройки](../ios/CONFIGURATION.md) и [проверку](../.runtime/device-debug-configuration-proof-20261119.json).

Повторная ошибка в 08:57 Алматы не сопровождалась перезапуском Render: готовность и живые API прошли проверку. На телефоне обнаружена developer-версия 1; точный runtime URL прочитать не удалось. Подтвержденные факты и границы вывода — в [VALIDATION.md](VALIDATION.md).

## Состояние на 18 ноября: build 2

18 ноября 2026. Бесплатный backend и реальная email-авторизация проверены; сборка `1.0.0 (1)` успешно загружена в App Store Connect. Для обновления подготовлены подписанные Archive/IPA `1.0.0 (2)` с HTTPS Render и timeout 120 секунд. Backend commit `c13ad3d725fa896b4224c641f0261c091eff77f8` развернут: deploy `dep-dbuu92t9fdbs73b16f6g` LIVE с 17:48:57 UTC, ready 200 с миграцией `0003_password_auth`. Обычная учетная запись подготовлена: парольный вход, сессия, лента, reauth, refresh и logout проверены через внешний API. Developer Release build 2 установлен и запущен на физическом iPhone с сохранением данных. LLDB подтвердил непосредственно в процессе HTTPS Render, timeout 120 и номер 2; пользователь подтвердил получение OTP и экран ввода кода. Завершение OTP-входа на телефоне пока не подтверждено. Отдельно в нативном Simulator с живым API прошли парольный вход, лента, восстановление сессии после перезапуска и reauth в настройках. Финальная build 2 успешно загружена в App Store Connect с первой попытки в 18:06:27 UTC, Xcode exit 0; Apple приняла пакет в обработку. Завершение обработки и доступность build 2 в TestFlight еще не подтверждены.

## Установленное приложение на iPhone

Ошибка получения кода около 17:33 UTC воспроизвелась в developer-установке `1.0.0 (1)` с локальной конфигурацией: штатный LLDB прочитал из `NSBundle` `API_BASE_URL=http://127.0.0.1:8000` и `API_REQUEST_TIMEOUT=25`. На iPhone loopback указывает на сам телефон, поэтому этот запрос не мог попасть на Render. Это отдельная установка от проверенного Distribution IPA build 1 с HTTPS URL и timeout 90. Данные приложения не читались и не удалялись; диагностический breakpoint удален, процесс detached. [Доказательство конфигурации](../.runtime/physical-findudu-config-proof.json).

Исправленная Developer Release build 2 установлена и запущена обычным способом без uninstall. Повторный LLDB attach к уже запущенному процессу прочитал `https://findudu-preview.onrender.com`, `120`, `2`; процесс затем detached, приложение не перезапускалось при проверке. [Установка](../.runtime/physical-findudu-build2-install.json), [запуск](../.runtime/physical-findudu-build2-launch.json), [прямое подтверждение конфигурации](../.runtime/physical-findudu-build2-config-proof.json). Пользователь после обновления подтвердил: «Да, код пришел». Получение OTP и экран ввода кода отмечены как подтверждение пользователя, не автоматический end-to-end тест. Ввод и успешная проверка кода с завершением входа пока не подтверждены. Отдельная проверка нативного UI с живым API подтвердила парольный вход, реальную ленту, Keychain restore после terminate/relaunch и reauth в настройках. Первый 401 оказался ошибкой ввода XCTest: русская клавиатура теряла латинские буквы; контроль с несекретным текстом и English keyboard прошел. Код приложения не менялся. Отдельный continuation прошел 1/1 PASS: экран удаления, неактивная кнопка при пустом пароле, закрытие крестиком и logout до стартового экрана. Основной XCTest сохранил FAILED из-за test harness locator; все перечисленные live-этапы подтверждены основным прогоном и continuation, единого полностью зеленого прогона нет. Удаление, смена пароля и OTP-запрос в этих тестах не выполнялись. [Санитизированный отчет клиента](../.runtime/password-client-proof.json). [Частичная проверка пользователя](../.runtime/physical-findudu-build2-user-smoke.json).

Позже отдельно подтвержден долгий Render Free cold start: штатная остановка 17:34:37, первый проверочный GET около 17:36:23, запуск Uvicorn 17:38:11 — примерно 109 секунд. Сервис восстановился без restart. Это отдельное ограничение hosting, а не причина обращения установленной сборки к localhost. Build 2 повышает timeout до 120 секунд; безопасные замеры этапов запуска уже отделили вклад миграций от остального времени старта. [Проверка](../.runtime/render-otp-incident-readonly.json), [восстановление](../.runtime/render-otp-incident-recovery.json).

Новые stage logs разделили затраты запуска: configuration 7.689 секунды, migrations 19.405 секунды, журнал 16.102 секунды, затем около 54 секунд до готовности Uvicorn. Все этапы новой instance завершились успешно. Строка `migration exit_code=255` в тот же период относится к старой instance, а не к новой миграции. [Проверка обновления](../.runtime/render-password-live-readonly.json).

## Первый внешний запуск и build 1


Для первого запуска backend и `render.yaml` опубликованы в приватном [mi-llen-nial/niti](https://github.com/mi-llen-nial/findudu): [коммит faf78ed](https://github.com/mi-llen-nial/findudu/commit/faf78ed9e869c40f76889d363827f0e5a0cc99ac). Удаленное дерево содержит ровно 67 проверенных файлов; каждый файл совпадает с локальным манифестом. Секреты и локальные данные не опубликованы. Render развернул этот commit: service `srv-dbutobm1egvs739knf6g`, deploy `dep-dbutoce1egvs739knhpg`, статус `live` с 17:13:37 UTC. `/health/live` и `/health/ready` возвращают 200; heartbeat worker обновляется. [Отчет запуска](../.runtime/render-live-verification.json).

В Neon созданы `findudu-preview` (`frosty-field-45807728`) и `findudu-deletion-journal` (`restless-flower-11922877`): организация Free, PostgreSQL 16, Frankfurt, compute 0.25 CU. При первом запуске основная база обновлена до `0002_domain_integrity`, PostGIS 3.3.10; Alembic check не обнаружил расхождений. Журнал удаления инициализирован отдельно и пуст. Клиентские соединения используют TLS 1.3 с проверкой сертификата и имени хоста. [Отчет проверки](../.runtime/neon-preview-deployment.json). Доступ Render к приватному GitHub-репозиторию настроен, сборка и запуск завершились успешно. [Cloud preflight](../.runtime/preview-preflight-cloud-live.json) подтвердил HTTPS readiness, `/privacy`, `/terms`, `/support` с настроенными оператором и контактом поддержки, а также точное совпадение AASA с `IOS_APPLICATION_IDENTIFIER`. Проверка AASA по HTTP не заменяет Universal Links на устройстве.

## Бесплатный тестовый стенд

Выбран Render Free web + Neon Free PostgreSQL/PostGIS. API использует назначенный Render адрес `https://findudu-preview.onrender.com`: отдельный домен и доступ к DNS metrix.com.ai для него не нужны. Для почты используется уже настроенный домен Resend. Конфигурация — [render.yaml](../render.yaml), процедура — [DEPLOYMENT.md](DEPLOYMENT.md).

API и worker работают в одном тестовом контейнере; база и журнал удаления находятся в отдельных проектах Neon. При остановке web-сервиса фоновые задачи тоже останавливаются. Render усыпляет бесплатный сервис после 15 минут простоя; фактически измеренное пробуждение заняло около 109 секунд. В build 1 timeout был 90 секунд, в подготовленном build 2 — 120 секунд. Это стенд для закрытого тестирования, не постоянный production. [Условия Render](https://render.com/docs/free).

Render Postgres Free не выбран из-за истечения срока через 30 дней. Railway предоставляет ограниченный кредит; сохраненный локальный вход Railway проверен и оказался недействительным. Платные ресурсы не создавались.

Пользователь выбрал Resend и указал отправителя на существующем `oku.com.kz`. API подтвердил DKIM и обе SPF-записи; отправка включена. Общий статус домена `partially_failed` связан только с CNAME `app` для отслеживания ссылок. Niti отправляет plain-text OTP без ссылок; общие DNS и tracking-настройки домена не менялись. Реальное письмо на разрешенный владельцем внешний ящик получило событие Resend `delivered`. Через HTTPS прошли request/delivery/verify/session/refresh (200) и logout (204). Аккаунт остался в scope `onboarding`: правила не принимались, профиль и продуктовые согласия не заполнялись. [Локальный отчет email smoke](../.runtime/live-email-smoke.json) содержит адрес получателя; его не публикуют вместе с документацией. На Free Resend доступны 100 писем в день и 3 000 в месяц; существующий тариф аккаунта пока не проверен, изменения тарифа не выполнялись. [Тарифы Resend](https://resend.com/pricing). Brevo остается альтернативным адаптером, но в этом стенде не используется.

## Подготовленные материалы

- [app-store-connect.json](../release/app-store-connect.json): описание, What to Test, review notes. Неизвестные контакты оставлены `null`, а не выдуманы.
- [Distribution.xcconfig.example](../ios/Niti/Configuration/Distribution.xcconfig.example): образец настроек. Фактический build 2 использует team `A48N5PU8DJ`, Bundle ID `app.findudu.ios`, версию `1.0.0 (2)`, timeout 120 секунд и `https://findudu-preview.onrender.com`; значения подтверждены в артефакте.
- [ios-release.py](../scripts/ios-release.py): проверка настроек и HTTPS, Archive, проверка подписи/IPA, экспорт и явная загрузка.
- [PrivacyInfo.xcprivacy](../ios/Niti/Resources/PrivacyInfo.xcprivacy) и [карта данных](PRIVACY_DATA_MAP.md): сведения о сборе данных и required-reason API.
- `.runtime/ KEEP13 -source-resend-20261118.tar.gz`: пакет первого запуска backend и render.yaml для Resend; рядом manifest с SHA-256 каждого файла. Старый пакет сохранен отдельно. Собирается `python3 scripts/package-preview.py`. Ключей, `.env` и локальных данных в нем нет.
- `.runtime/ios-distribution/Findudu-build3-final.xcarchive` и `export-build3-final/Findudu.ipa`: подписанный Release `1.0.0 (3)`, validation PASS, upload SUCCESS 19 ноября в 03:48:37 UTC, accepted for processing. [Метаданные build 3](../.runtime/ios-distribution/release-result-build3.json).
- `.runtime/ios-distribution/Findudu-build2-final.xcarchive` и `export-build2-final/Findudu.ipa`: подписанный Release `1.0.0 (2)`, HTTPS Render, timeout 120, Archive/IPA validation PASS; upload SUCCESS в 18:06:27 UTC, пакет принят Apple в обработку; завершение processing пока не подтверждено. [Метаданные build 2](../.runtime/ios-distribution/release-result-build2.json).
- `.runtime/ios-distribution/Findudu.xcarchive` и `export/Findudu.ipa`: ранее загруженный подписанный Release `1.0.0 (1)`, Apple Distribution, arm64; действующие HTTPS URL, timeout 90 секунд, ATS-исключений нет, privacy manifest совпадает с исходником. Archive и IPA validation — PASS. [Метаданные проверки](../.runtime/ios-distribution/release-result.json).
- `.runtime/ios-distribution/Findudu-unsigned.xcarchive`: предыдущий диагностический arm64 Archive с URL-заглушкой, не подписан и не пригоден для TestFlight.

Существующий аккаунт Xcode проверен обращением к Apple portal: отдельные подписанная device-сборка, диагностический Debug Archive и локальный `app-store-connect` export завершились успешно. Xcode создал профиль `iOS Team Store Provisioning Profile: app.findudu.ios` для `A48N5PU8DJ.app.findudu.ios` (18 ноября 2026; действителен до 14 октября 2027). Подпись Apple Distribution команды `A48N5PU8DJ` прошла проверку; профиль без debug entitlement и списка устройств. Повторный вход, 2FA и принятие соглашений не потребовались. Метаданные результата — [signing-result.json](../.runtime/ios-distribution/signing-diagnostic/signing-result.json). Диагностический IPA содержит Debug-код и localhost backend, помечен `NOT_FOR_UPLOAD.txt` и не загружался. Release validator отклоняет этот архив. Первая попытка загрузки Release в 17:17 UTC остановилась до передачи сборки из-за отсутствующей карточки `app.findudu.ios`. После создания карточки пользователем повторный upload того же IPA завершился успешно, Xcode exit 0; подпись, сессия Apple и 2FA не были причиной первого отказа. [Итог Release](../.runtime/ios-distribution/release-result.json), [отчет успешной загрузки](../.runtime/ios-distribution/upload-attempt-after-record.json). История первой неуспешной попытки сохранена отдельно: [upload-attempt.json](../.runtime/ios-distribution/upload-attempt.json), [release-result-before-record.json](../.runtime/ios-distribution/release-result-before-record.json).

## Доступ для настройки стенда

Для работы через REST API нужны значения в игнорируемом `.env.preview.local` (права `0600`):

| Поле | Где создать или получить |
| --- | --- |
| `RENDER_API_KEY` | [Render: Account Settings / API keys](https://dashboard.render.com/u/settings?add-api-key=) |
| `NEON_API_KEY` | [Neon Console](https://console.neon.tech): Settings / API keys для бесплатной организации, где будут два проекта Niti. [Инструкция](https://neon.com/docs/manage/api-keys) |
| `RESEND_API_KEY` | [Resend API keys](https://resend.com/api-keys) |
| `EMAIL_FROM` | Адрес на домене с подтвержденной отправкой в Resend |
| `SUPPORT_EMAIL` | Действующий контакт поддержки; может совпадать с отправителем |

Ключи Render и Neon нужны только локальному процессу развертывания: их нельзя включать в исходники, iOS-приложение или переменные контейнера backend. Установка плагина сама по себе не подтверждает доступ к аккаунту; на момент проверки управление Neon через подключение недоступно, Render не отображается установленным. Вход в браузере не дает REST API ключ автоматически.

[provision-free-preview.py](../scripts/provision-free-preview.py) проверяет доступ и планирует создание двух независимых проектов Neon Free и одного Render Free web service из опубликованного репозитория. По умолчанию он выполняет только чтение; создание разрешается флагом `--apply`:

```sh
backend/.venv/bin/python scripts/provision-free-preview.py
backend/.venv/bin/python scripts/provision-free-preview.py --apply
```

Скрипт сохраняет полученные идентификаторы и строки подключения в `.env.preview.local`, повторно использует совпадающие ресурсы и останавливается при несовпадении конфигурации. Не меняет тарифы, не удаляет ресурсы, не отправляет письма. Проверки с MockTransport и Ruff прошли. Через те же API-функции созданы два проекта Neon и Render Free service. Реальные миграции, cloud preflight, работоспособность worker и внешний email smoke подтверждены отдельными отчетами выше. Сам provisioning не выполняет вход, onboarding или продуктовые действия.

## Что остается до TestFlight

1. Проверить завершение обработки уже загруженной `1.0.0 (3)` в App Store Connect; повторный upload не требуется. Парольный вход и восстановление сессии уже проверены в нативном Simulator с живым API; пользовательский вход на физическом iPhone остается отдельной проверкой. Внешний API уже проверен обычной учетной записью, включая отклонение неверного пароля; [санитизированный отчет](../.runtime/apple-review-account-proof.json). Проверять build 3 в [App Store Connect → TestFlight](https://appstoreconnect.apple.com/apps/6836439668/testflight/ios); история загрузки build 1 сохранена выше.
2. Пройти внешний сценарий с несколькими обычными пользователями: onboarding и правила каждым участником, подсказка, согласия, чат, блокировка и удаление. Внешние одиночные smoke подтвердили OTP-вход, парольный вход подготовленной обычной учетной записи, сессию, ленту, reauth, refresh и logout. Парольный вход, восстановление сессии и reauth также прошли в нативном UI с живым API; многопользовательский продуктовый сценарий пока не подтвержден.
3. В созданную карточку App Store Connect перенести сведения из JSON, заполнить реальные контакты. Для внешней beta использовать подготовленный обычный аккаунт: email и пароль находятся только в локальном [защищенном файле](../.runtime/apple-review-credentials.txt) с правами `0600`. Их нужно перенести в приватные поля доступа App Review; в исходники и публичную документацию секреты не добавлять. Этот вход использует пароль и не требует доступа к почтовому ящику или коду OTP. API-проверка аккаунта и live-сценарии нативного UI подтверждены: вход, восстановление сессии, reauth, отмена удаления и logout. Основной XCTest и отдельный continuation документированы раздельно.
4. Для новой сборки увеличьте `NITI_BUILD_NUMBER` в [Release.xcconfig](../ios/Niti/Configuration/Release.xcconfig). Xcode и CLI используют один файл. В примере ниже замените `1.0.0-13` на версию и номер готовящейся сборки.

```sh
build_dir=.runtime/ios-distribution/1.0.0-13
archive="$build_dir/Niti.xcarchive"
mkdir -p "$build_dir"
python3 scripts/ios-release.py check --online
python3 scripts/ios-release.py archive --archive "$archive" --allow-provisioning-updates
python3 scripts/ios-release.py validate --archive "$archive"
python3 scripts/ios-release.py export --archive "$archive" --output "$build_dir/export" --allow-provisioning-updates
python3 scripts/ios-release.py upload --archive "$archive" --output "$build_dir/upload" --allow-provisioning-updates
```

5. Дождаться обработки сборки Apple, проверить ее в TestFlight на физическом iPhone. Для внешних тестеров пройти beta review. Успешная локальная сборка или ответ upload не равны завершенной обработке Apple.

TestFlight требует email для обратной связи и контакт review. Покупка домена для этого не обязательна; подойдет существующий рабочий ящик. Это отдельные поля от email-входа пользователя в Niti. [Требования TestFlight](https://developer.apple.com/testflight/), [доступ для App Review](https://developer.apple.com/help/app-review/before-submitting-for-review/complete-review/).

Simulator cloud smoke на iPhone 17 / iOS 27.2: **2/2 PASS**, 0 warnings, 0 skips, `.runtime/FinduduRenderSmoke.xcresult`. Проверены реальные APIClient-запросы городов/районов, URLSession health 200/ready, HTTPS-конфигурация приложения с timeout 90 секунд, запуск, email-клавиатура и локальная валидация. OTP не запрашивался, новые письма и аккаунты не создавались; Release-код не менялся, добавлены только тесты. Это проверка Simulator, не установки через TestFlight на устройство.

## Основания UI

Нижняя панель использует системный TabView, на iOS 27 — отдельный prominent плюс справа, как в проекте metrix Pay. На iOS 17–26 четыре системные вкладки, плюс в правой части toolbar. Роль поиска не используется для создания дела. В заголовках модальных окон стоят X/check, доступные названия сохранены для VoiceOver. Публикация и разрушительные подтверждения имеют явные подписи.

При сверке использованы [X: compose icon и Post](https://help.x.com/en/using-x/how-to-post), [Reddit: Create и send на iOS](https://support.reddithelp.com/hc/en-us/articles/360060422572-How-do-I-post-and-comment-on-Reddit), [Apple: системные вкладки](https://developer.apple.com/design/human-interface-guidelines/tab-bars). Скриншоты итоговой реализации находятся в [screenshots](screenshots/).
