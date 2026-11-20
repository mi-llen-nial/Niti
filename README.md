# niti.

20 ноября 2026 года Apple приняла **Niti 1.0.0 (5)** в обработку для TestFlight. В сборке новая иконка, знакомство с приложением, фотографии пропаж и находок, сворачиваемый список на карте и поиск места по адресу. Backend развернут на действующем адресе Render. [Проверки и подтверждение загрузки](.runtime/ux-build5/verification.json).

19 ноября: проект переименован в **Niti**, подписанные Archive/IPA **1.0.0 (4)** проверены; backend 128/128, iOS core 29/29, native UI 1/1 и HTTP/SMTP 8 групп PASS. Новая версия не загружена и не развернута. [Изменения, сохраненные идентификаторы и внешние настройки](docs/RENAMING.md). Описанные ниже build 1–3 и прежние проверки относятся к выпускам до переименования.

Нативное iPhone-приложение и FastAPI backend городского сообщества. Дела, приватные подсказки, контакт по двум согласиям, чаты, баллы и модерация используют PostgreSQL/PostGIS. Локальная почта — Mailpit.

## Локальный запуск

Нужны Docker Desktop с работающим daemon, Python 3 и Xcode с установленным iOS Simulator. На Apple Silicon локальный Compose запускает официальный PostGIS-образ через amd64 emulation.

```sh
cd /Users/mellennial/Job/Avantage/Niti
make bootstrap
make up
make seed
open ios/Niti.xcodeproj
```

`bootstrap` один раз создает `.env` со случайными ключами и правами `0600`. Существующие ключи не заменяются. `up` запускает БД, однократную миграцию, API, worker и Mailpit; обычное выключение не удаляет данные.

| Адрес | Назначение |
|---|---|
| http://127.0.0.1:8000/docs | OpenAPI и схемы запросов |
| http://127.0.0.1:8000/health/ready | Готовность БД и миграции |
| http://127.0.0.1:8025 | Реальные локальные письма с кодами |
| http://127.0.0.1:8000/admin/login | Вход сотрудников |
| http://127.0.0.1:8000/terms | Правила |
| http://127.0.0.1:8000/privacy | Политика обработки данных |

В Xcode выберите shared scheme **Niti**, конфигурацию **Debug** и iPhone Simulator. Debug обращается к `http://127.0.0.1:8000`. Для командной сборки и тестов:

```sh
make ios-generate
make ios-build
make ios-test
```

Simulator использует ad-hoc signing, чтобы работал Keychain; Apple Team для этого не требуется. `make ios-test SIMULATOR_ID=<UUID>` позволяет выбрать конкретное устройство. UUID можно получить командой `xcrun simctl list devices available`.

## Как войти и проверить сценарий

После `make seed` доступны вымышленные аккаунты `anna@example.com`, `timur@example.com`, `alina@example.com` и `moderator@example.com`. Вводите email в приложении, открывайте письмо в Mailpit и вводите полученный код. Общего кода, пароля или обхода входа нет. Для нового профиля подойдет другой адрес вида `name@example.com`; локальный SMTP перехватывает письмо в Mailpit.

1. Войдите как Anna и создайте дело.
2. В отдельной сессии или после выхода войдите как Timur, откройте дело и отправьте подсказку.
3. Anna читает подсказку и отмечает ее полезной.
4. Alina откликается на дело, проходит проверочный вопрос и выбирает контакт. Anna нажимает «Принять и открыть чат», давая второе согласие. Открывается чат.
5. После подтвержденного результата Anna выбирает полезную подсказку; начисления видны у Timur в истории баллов.

Seed — явные development fixtures: 32 дела, восемь районов, согласованные подсказки, чаты и награды. Он идемпотентен и запрещен вне development. Никогда не запускайте seed против внешней базы с реальными данными.

## Проверки backend

Для локальных Python-команд нужен `uv` (например, установленный через Homebrew). Если есть проектный `.venv/bin/uv`, Make использует его.

```sh
make sync
make lint
make api-test
make smoke
```

Integration tests создают отдельные UUID-схемы в `findudu_test`. `make smoke` поднимает отдельные API на порту 8001 и worker с тестовой БД, получает коды из настоящего Mailpit и проверяет сценарии нескольких пользователей, restart и удаление. Свои процессы он останавливает в конце. OTP и токены в отчет не печатаются.

Точные результаты и ограничения: [docs/VALIDATION.md](docs/VALIDATION.md). Статус покрытия ТЗ: [docs/IMPLEMENTATION_STATUS.md](docs/IMPLEMENTATION_STATUS.md).

Снимки работающего приложения: [лента](docs/screenshots/feed.png), [дело](docs/screenshots/detail.png), [чат](docs/screenshots/chat.png), [профиль](docs/screenshots/profile.png).

## Структура

- `ios/` — SwiftUI, сетевой слой, Keychain, проект и тесты.
- `backend/app/modules/auth/` — OTP, сессии, профиль и справочники.
- `backend/app/modules/product/` — дела, помощь, контакт, чаты, баллы и рейтинги.
- `backend/app/admin/` — жалобы, staff UI, апелляции и удаление данных.
- `backend/app/jobs/`, `integrations/` — outbox worker, SMTP/Resend/Brevo/APNs.
- `backend/migrations/` — зафиксированные Alembic migrations.
- `compose*.yaml`, `infra/`, `scripts/` — локальный запуск и проверки.

Для остановки используйте `make down` без `-v`. Команда `docker compose down -v` разрушает локальные данные и не является обычной процедурой перезапуска.

Для бесплатного закрытого теста подготовлен Render Free + Neon Free. API использует назначенный Render HTTPS-адрес. Нужны подключенные аккаунты хостинга и действующая отправка email через Resend с подтвержденным доменом отправителя. APNs опционален. Развертывание — [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md), сборка и загрузка — [docs/TESTFLIGHT.md](docs/TESTFLIGHT.md). Внешний стенд и TestFlight пока не опубликованы.
