# Локальная разработка

## Подготовка

Рабочая директория — корень Niti. Нужны Docker Desktop, Python 3 и Xcode с iOS Simulator. Для Python-тестов нужен `uv`; используется Python 3.12 из `backend/.python-version`. Зависимости зафиксированы в `backend/uv.lock`.

```sh
make bootstrap
make up
make seed
open ios/Niti.xcodeproj
```

Bootstrap генерирует случайные секреты в `.env` с правами 0600 и не перезаписывает существующий файл. Compose поднимает PostgreSQL/PostGIS, миграцию, API, worker и Mailpit. На Apple Silicon официальный PostGIS запускается через amd64 emulation. Первый запуск требует загрузки образов.

| Адрес | Назначение |
|---|---|
| `http://127.0.0.1:8000` | API и web-страницы |
| `http://127.0.0.1:8000/docs` | OpenAPI |
| `http://127.0.0.1:8000/health/ready` | Ожидается 200 и текущая migration |
| `http://127.0.0.1:8025` | Mailpit, коды входа |
| `127.0.0.1:55432` | PostgreSQL для native тестов |
| `127.0.0.1:11025` | Локальный SMTP |

`make seed` разрешен только development + SMTP + DEV_SEED_ENABLED. Он дополняет вымышленные fixtures без удаления существующих данных. Есть 32 дела, 8 районов Алматы, истории подсказок, откликов, согласий, чата и баллов. Вход: `anna@example.com`, `timur@example.com`, `alina@example.com`, `moderator@example.com` через настоящее письмо в Mailpit. Для нового профиля используйте новый email. Пользователям не назначается общий пароль или статический OTP.

## iOS

Схема Niti, Debug, любой установленный iPhone Simulator. Debug обращается к localhost:8000. `make ios-build` собирает для Simulator; `make ios-test` запускает тесты на доступном симуляторе. Конкретный UUID: `make ios-test SIMULATOR_ID=…`. Для Simulator включена ad-hoc подпись: отключение signing целиком может сломать Keychain.

На физическом iPhone localhost указывает на телефон. Предпочтителен HTTPS staging. Для локального устройства потребуется адрес Mac и временная привязка API к локальной сети вместо loopback, разрешение firewall/local network, Debug ATS-исключение; не переносить его в Release. Настройки и entitlements: [ios/CONFIGURATION.md](../ios/CONFIGURATION.md), образец `ios/Niti/Configuration/Local.xcconfig.example`. Apple Team и профиль нужны для физического устройства.

### Simulator и физический iPhone: проверка адреса

Debug по умолчанию использует `http://127.0.0.1:8000` и timeout 25 секунд для локального Simulator. Эта конфигурация не подходит для внешнего стенда на физическом iPhone: loopback телефона не ведет на Mac. Для устройства используйте подписанную сборку с `API_BASE_URL` и `PUBLIC_WEB_URL`, равными `https://findudu-preview.onrender.com`; подготовленный build 2 использует timeout 120 секунд.

Проверяйте фактический `Info.plist` устанавливаемого `.app` или IPA. Совпадение Bundle ID, версии и номера build не доказывает одинаковую конфигурацию: Xcode developer-установка может иметь те же `app.findudu.ios` и `1.0.0 (1)`, что ранее загруженный Distribution IPA. Именно это произошло 18 ноября: LLDB на подключенном iPhone подтвердил localhost/25, тогда как загруженный build 1 содержал HTTPS Render/90. [Доказательство](../.runtime/physical-findudu-config-proof.json). При обновлении выбирайте проверенный артефакт и сохраняйте данные; удаление приложения для исправления URL не требуется.

Для read-only диагностики уже установленной developer-сборки подходят штатные `devicectl` и LLDB. После остановки на `UIApplicationMain` достаточно прочитать `[[NSBundle mainBundle] objectForInfoDictionaryKey:@"API_BASE_URL"]` и `API_REQUEST_TIMEOUT`, затем удалить breakpoint и выполнить `process detach`. Доступ к контейнеру пользовательских данных или учетным данным для этой проверки не нужен.

`python3 ios/generate_project.py` воспроизводит Xcode project; `Local.xcconfig` не перезаписывается. Нет SPM/CocoaPods зависимостей.

## Backend вне контейнера

```sh
make services
make sync
make migrate
```

Для разработки остановите только контейнерные API/worker, чтобы не получить конфликт порта или два обработчика разных версий. Затем в двух терминалах из `backend/`:

```sh
uv run uvicorn app.main:app --host 127.0.0.1 --port 8000 --no-access-log
uv run python -m app.jobs.worker
```

Команды выше запускаются отдельно. `.env` содержит host URL БД; Compose переопределяет его на имя сервиса db. Worker обязателен для почты, удаления и фоновых пересчетов.

## Проверки и сохранность данных

```sh
make lint
make api-test
make smoke
make restore-check
```

Pytest создает отдельную схему в test DB на каждый тест и удаляет только ее. Smoke использует `findudu_test`, API на 8001, отдельный worker и реальный Mailpit; сбрасывает только выделенную test DB, создает три аккаунта, останавливает собственные процессы в finally. Не подставлять рабочую БД в TEST_DATABASE_URL. Smoke не открывает iOS и не заменяет UI-тесты.

`make backup` сохраняет зашифрованный dump в `.runtime/backups/`. `make restore-check` дополнительно восстанавливает его в новую `findudu_restore_<uuid>`, проверяет миграцию/данные и повтор удаления из журнала, затем удаляет только этот клон. Эти команды доступны только development/test.

`make down` останавливает сервисы, сохраняя volumes. `make up` после изменения кода пересобирает API/worker и применяет миграции. Не использовать `down -v` для обновления: это уничтожит БД и письма. Если требуется намеренный полный reset локальных fixtures, сначала сохранить backup; сброс не предусмотрен в приложении и недоступен через API.

При 503 ready проверьте `make logs` и совпадение версии контейнера/миграции. При отсутствии письма — worker heartbeat и OutboxJob state; не печатайте payload, код или ключи. Не запускайте тестовые миграции параллельно в одной базе без изоляции.
