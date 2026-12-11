# Развертывание и восстановление

Локальная конфигурация проверена. Подготовлены два варианта: бесплатный закрытый тестовый стенд без собственного DNS и отдельный production-сервер. Наличие конфигурации не подтверждает создание внешних аккаунтов, доставку писем или публикацию сервиса. Для выпуска остается [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md).

## Бесплатный тестовый стенд

Выбран **Render Free web + два Neon Free проекта**, конфигурация — [render.yaml](../render.yaml). URL назначает Render (`https://<имя>.onrender.com`); для самого API покупать домен или менять DNS metrix не требуется. Почта стенда использует Resend и отдельно проверенный домен отправителя. `findudu.metrix.com.ai` можно подключить к API позже при доступе к DNS.

На 18 ноября 2026 года официальные условия следующие:

| Сервис | Подходит для этого стенда | Ограничения |
|---|---|---|
| Render Free web | API и worker в одном бесплатном контейнере; HTTPS поддомен | Сон после 15 минут без входящего трафика, пробуждение около минуты, 750 часов на workspace в месяц; локальные файлы теряются. Бесплатного отдельного worker и persistent disk нет; SMTP 25/465/587 закрыт. [Render Free](https://render.com/docs/free) |
| Neon Free | Основной PostgreSQL/PostGIS и второй проект только для tombstones | 100 CU-часов и 1 GB на проект, 5 GB внешнего трафика; сон compute после 5 минут простоя. Расширение PostGIS поддерживается. [Планы](https://neon.com/docs/introduction/plans), [PostGIS](https://neon.com/docs/extensions/postgis) |
| Railway Free | Возможен короткий эксперимент, не выбран для этого стенда | $5 trial на 30 дней, затем $1 месячного кредита; это небольшой лимит расхода, а не постоянно работающий бесплатный сервер. [Railway](https://railway.com/pricing) |

В blueprint явно указан `plan: free`; платных worker, disk, cron и Render Postgres в нем нет. Не подключать платные дополнения. У бесплатных планов остаются квоты: при их исчерпании стенд может остановиться. Проверить Free в обоих аккаунтах перед созданием ресурсов; если интерфейс предлагает платный тариф, не продолжать оплату.

### Что нужно предоставить

- Доступ к Render и Neon для создания бесплатного web service и **двух разных Free проектов** в одном регионе, желательно Frankfurt. Нужен подключенный репозиторий, который Render может прочитать.
- Два direct connection URL Neon с TLS: `DATABASE_URL` основной БД и `DELETION_JOURNAL_DATABASE_URL` отдельного проекта. Не использовать URL с `-pooler`: этот путь выполняет миграции. Не отправлять URL с паролями в чат.
- Аккаунт Resend, API key в `RESEND_API_KEY`, фактический отправитель `EMAIL_FROM` на подтвержденном в Resend домене и реальный адрес `SUPPORT_EMAIL`. В blueprint установлен `EMAIL_PROVIDER=resend`; используется HTTPS API. Домен не подставляется из названия бренда или URL Render: его берут из подтвержденных настроек аккаунта. Настоящее письмо на внешний ящик подтверждает доставку. [Домены Resend](https://resend.com/docs/dashboard/domains/introduction)
- Оператор в тестовой конфигурации — `metrix`, как указал владелец. `LEGAL_OPERATOR_ADDRESS` необязателен. Перед внешним использованием проверить публичные тексты и контакт поддержки.
- Фактические `APPLE_TEAM_ID`, `IOS_BUNDLE_ID` и `IOS_APPLICATION_IDENTIFIER` из подписанной сборки для AASA. Они не являются секретами. APNs отключен и не мешает тесту через inbox/polling.

Рекомендуемый путь — импортировать `render.yaml` через Blueprint и заполнить поля `sync: false`. Render генерирует независимые секреты при создании и сохраняет их при следующих deploy; формат `generateValue` — base64 из 256 случайных бит, подходящий для Fernet. Не заменять ключи шифрования работающего стенда без миграции зашифрованных данных. [Blueprint reference](https://render.com/docs/blueprint-spec)

Для безопасной локальной подготовки уже предусмотрены команды:

```sh
python3 scripts/init-production-env.py --preview
backend/.venv/bin/python scripts/preview-preflight.py
```

Первая команда создает `.env.preview.local` с правами 0600 и новыми независимыми секретами; существующий файл не перезаписывает. Адреса БД, ключ почтового провайдера и URL сервиса остаются пустыми до реального подключения. Файл игнорируется Git. Если ключи уже сгенерированы Render, сохранить именно работающие значения в защищенное хранилище оператора вместо генерации нового набора.

После создания внешних ресурсов заполнить файл фактическими значениями, включая назначенный `RENDER_EXTERNAL_URL`, затем выполнить:

```sh
backend/.venv/bin/python scripts/preview-preflight.py --database-check
backend/.venv/bin/python scripts/preview-preflight.py --database-check --live
```

Проверка читает настройки, сверяет почтовый провайдер с blueprint и наличие только его runtime key, соединяется с БД по проверенному TLS, проверяет доступность PostGIS, HTTPS readiness, публичные страницы и AASA. Она не создает ресурсы, не отправляет письма и не изменяет данные. Отчет `.runtime/preview-preflight.json` содержит только результаты и имена недостающих параметров, без секретов. Доставка OTP, учетные записи Free и устройство всегда отмечаются отдельно от статических проверок.

### Как запускается бесплатный стенд

`python -m app.hosting.free_preview` разрешен только при `APP_ENV=staging` и `HOSTING_MODE=free_preview`. До импорта Settings он берет публичные URL из `RENDER_EXTERNAL_URL`; затем применяет Alembic и создает таблицу независимого журнала. После этого запускает отдельные процессы API и worker. Если один падает, supervisor останавливает второй; SIGTERM корректно передается обоим. Keepalive и внешних пингов для обхода сна нет.

Все основные данные, задания и зашифрованные payload находятся в Neon. Пока Render спит, обработка почты/удаления/maintenance приостановлена и возобновляется после пробуждения. Постоянный polling worker удерживает compute Neon активным во время работы web service: следить за квотой CU-часов. Этот режим предназначен для небольшой закрытой группы, без обещания круглосуточной доступности.

Для Render пока отключено доверие произвольным forwarded headers. Ограничение по email действует отдельно, а IP-бюджет может быть общим для запросов через proxy (30 запросов кода в час). Не включать `--forwarded-allow-ips='*'`: цепочка Render может содержать присланный клиентом X-Forwarded-For. Точный доверенный proxy boundary проверяется на фактическом развертывании. [Uvicorn](https://github.com/Kludex/uvicorn/blob/main/docs/deployment/index.md)

### Удаление и восстановление в бесплатном варианте

`DELETION_JOURNAL_DATABASE_URL` должен указывать на **второй проект Neon**, который не восстанавливается вместе с основной БД. Tombstone содержит только user UUID, job UUID и время. API фиксирует его отдельной транзакцией до подтверждения запроса удаления; ошибка записи не считается успешным удалением. Падение primary-транзакции не убирает уже подтвержденное намерение. Старые записи не перезаписываются повторным job.

При restore остановить API/worker, сохранить актуальные tombstones из второго проекта, затем восстановить основную БД в отдельный клон:

```sh
cd backend
python -m app.integrations.deletion_journal export /secure/latest-deletions.jsonl
# DATABASE_URL далее указывает на восстановленный клон, journal URL остается исходным.
python -m app.admin.cli replay-deletions /secure/latest-deletions.jsonl
```

Экспорт создается с правами 0600 и публикуется атомарно только после полного чтения; частичный файл не используется для replay. Существующий файл не перезаписывается. Открывать API после проверки удаления и ACL. Free restore window Neon ограничен; это не замена собственным зашифрованным резервным копиям. Не восстанавливать основной и journal проекты одновременно из старого состояния.

## Отдельный production-сервер

## Сервер и конфигурация

Используйте сервер с Docker Compose, постоянными дисками и доступными 80/443. Официальный PostGIS-образ в этой конфигурации amd64; на другом процессоре заранее проверить совместимость. Не переносите локальные seed-данные в production.

`python3 scripts/init-production-env.py` создает отдельный `.env.production.local` с правами 0600 и новыми случайными секретами по структуре `infra/production.env.example`. Ключи из development не подходят для staging/production. Секреты должны попадать в защищенное хранилище оператора, а не в Git, сборку iOS, логи или инструкцию.

| Значение | Что указать |
|---|---|
| APP_ENV | staging или production |
| POSTGRES_USER / PASSWORD / DB | Собственная БД и сильный пароль |
| JWT_SIGNING_KEY, OTP_PEPPER, ANSWER_PEPPER | Независимые случайные значения не менее 32 символов |
| OUTBOX_ENCRYPTION_KEY, PRIVATE_DATA_ENCRYPTION_KEY | Два независимых Fernet key; хранить резервные копии отдельно от dump |
| EMAIL_PROVIDER / RESEND_API_KEY или BREVO_API_KEY / EMAIL_FROM | HTTPS provider, серверный API key, действующий подтвержденный sender |
| PUBLIC_HOST | DNS-имя Caddy; подготовлен findudu.metrix.com.ai |
| PUBLIC_WEB_URL / API_PUBLIC_URL | Реальные HTTPS URL без завершающего `/` |
| SUPPORT_EMAIL | Рабочий адрес поддержки |
| LEGAL_OPERATOR_NAME / LEGAL_OPERATOR_ADDRESS | Имя оператора; адрес необязателен |
| DEV_SEED_ENABLED | false |
| IOS_BUNDLE_ID / IOS_APPLICATION_IDENTIFIER | Фактический Bundle ID и application identifier из provisioning profile |
| APP_STORE_URL | Реальная страница приложения после появления |
| APNS_ENABLED | false до настройки APNs; push не нужен для polling/активности |

Подтвердите домен отправителя в Resend и добавьте DNS записи, предоставленные Resend. Укажите A/AAAA сервера для PUBLIC_HOST. Отправьте тестовый код на контролируемый реальный ящик и проверьте получение; локальный Mailpit не доказывает доставку Resend.

## Запуск

Используйте `compose.yaml` вместе с `compose.production.yaml`, без `compose.local.yaml` и dev profile: наружу выходят только Caddy 80/443; БД и API не публикуют host ports. Отдельное имя проекта отделяет production volumes от локальных. Перед запуском проверить конфигурацию и совпадение DNS с фактическим IP сервера:

```sh
backend/.venv/bin/python scripts/production-preflight.py --dns --expected-ip REAL_SERVER_IP
export NITI_ENV_FILE="$PWD/.env.production.local"
docker compose --env-file "$NITI_ENV_FILE" -f compose.yaml -f compose.production.yaml --profile deployment build
docker compose --env-file "$NITI_ENV_FILE" -f compose.yaml -f compose.production.yaml --profile deployment up -d
backend/.venv/bin/python scripts/production-preflight.py --live --expected-ip REAL_SERVER_IP
```

Миграции выполняются одноразовым сервисом migrate до API/worker. Caddy получает сертификат для PUBLIC_HOST. Сначала проверить `https://<host>/health/ready`, затем email, web-страницы и подписанное приложение. Не обходить неуспешную миграцию ручным созданием таблиц.

Production override назначает Caddy стабильный `PROXY_IPV4_ADDRESS` в `PROXY_NETWORK_CIDR`; Uvicorn доверяет только этому адресу. Если подсеть пересекается с сетью сервера, изменить оба значения и снова пройти preflight. БД находится в отдельной internal network; worker имеет внешний выход для HTTPS почты. Контейнеры API/worker работают без capabilities и с read-only root filesystem; `/data` остается постоянным volume, `/tmp` — tmpfs. Worker healthcheck проверяет свежесть heartbeat, Caddy ограничивает body и timeouts, Docker ротирует журналы.

## Обновление, фоновые задания, диагностика

Перед обновлением создать backup и проверить, что migration совместима с текущей версией. Повторить build/up из раздела «Запуск» с теми же двумя Compose-файлами и production env; volumes не удалять. Rollback приложения допустим только при совместимой схеме; для разрушительной миграции нужен отдельный план восстановления, а не автоматический downgrade.

`/health/live` проверяет процесс. `/health/ready` проверяет БД/PostGIS и совпадение migration head. Heartbeat worker виден staff в `/admin`; отдельно мониторьте его возраст, число failed/outstanding outbox jobs и время самой старой задачи. Настроить внешнее оповещение об HTTP 5xx/503 и остановке worker — задача оператора.

Outbox использует lease/fencing, backoff и ограничение попыток. OTP после expiry не повторяется. Resend получает стабильный idempotency key и неизменный зашифрованный payload; доставка SMTP может повторить то же письмо при неопределенном результате. Доменное событие и награда при этом не дублируются.

Для безопасного повтора failed не-OTP задания:

```sh
docker compose --env-file "$NITI_ENV_FILE" -f compose.yaml -f compose.production.yaml exec api python -m app.admin.cli retry-job JOB_UUID
```

Просроченный OTP запрашивается заново пользователем. Не переписывать статус успешной задачи в pending вручную. Логи не должны содержать body, Authorization, email, OTP, точную геопозицию или query string. Не включать стандартный access log Uvicorn/proxy без редактирования этих данных.

## Резервные копии и удаление после восстановления

Храните ежедневные зашифрованные `pg_dump --format=custom`, отдельную защищенную копию ключей и независимый журнал `deletion_journal` из volume `/data`. Копия ключей должна быть доступна только операторам восстановления: без нее приватные поля не читаются. Не помещать ключ и dump в один общедоступный архив. Срок хранения резервных копий — до 30 дней; настроить и проверить ротацию в выбранном хранилище. Планировщик и внешнее хранилище не создаются локальным Compose.

Удаление пишет и fsync-ит журнал намерения до ответа API. Журнал содержит opaque user_id и время, без email/текстов; нужен, чтобы старый dump не вернул удаленные сведения. В production реплицируйте этот журнал независимо от snapshots БД; fsync локального volume не защищает от потери всего сервера. Хранить журнал не короче самого старого доступного backup.

Порядок restore:

1. Закрыть внешний доступ и остановить API/worker. Работать сначала с новой пустой БД в отдельном окружении.
2. Расшифровать dump в защищенный поток, восстановить через pg_restore, подключить соответствующие ключи и код. Применить совместимые миграции; проверить head.
3. Смонтировать самый свежий независимый deletion journal и выполнить `python -m app.admin.cli replay-deletions /data/deletions.jsonl` с DATABASE_URL восстановленной БД. Не открывать API до успеха.
4. Проверить удаленные аккаунты/тексты, независимые дела, начисления, health и права доступа. Отозвать старые сессии, если восстанавливается устаревший snapshot с неизвестным состоянием токенов.
5. Переключить рабочий URL БД и запустить worker/API, затем открыть доступ. Исходную БД/backup не удалять до проверки.

Локальная команда `make restore-check` уже выполняет восстановление в изолированный клон и повтор удаления; ее результат записан в [VALIDATION.md](VALIDATION.md). Это доказательство процедуры на локальном хранилище, а не проверка выбранного внешнего backup-провайдера.

## Apple и APNs

Настройте собственный Bundle ID, signing Team и provisioning profile. AASA должен содержать точный application identifier из подписи, а Associated Domains — реальный web domain. Проверить ссылки `/c/*` и `/i/*` на устройстве.

APNs опционален. Для него нужны APNS_KEY_ID, APNS_TEAM_ID, APNS_TOPIC (= Bundle ID), APNS_PRIVATE_KEY_PATH с путем к `.p8`, доступному API для проверки конфигурации и worker для доставки, окружение sandbox для Xcode, production для TestFlight или both для ключа с доступом к обеим средам и включенная capability в Apple Developer. Монтировать ключ read-only через отдельный override; не копировать в Docker image. В приложении выбрать Connected.entitlements. В push для обсуждений и чатов приходит только тип события. Текст сообщений, имена и места остаются в приложении. В рассылке «Новости Niti» подписчик видит публичный текст издателя на экране блокировки. Доставка на физическое устройство требует отдельной проверки.


## Realtime: PostgreSQL LISTEN + SSE

Миграция `0013_realtime_changes` должна примениться до запуска API. Триггеры передают только тип сущности, идентификаторы и адресатов через `pg_notify`; PostgreSQL доставляет сигнал после commit, при rollback сигнал пропадает. Каждый API worker держит одно прямое подключение `LISTEN niti_changes`, пока есть хотя бы один SSE-клиент. Это подключение не занимает слот SQLAlchemy-пула. Сессии, видимость объявления, блокировки и приватные участники проверяются перед отправкой события. Worker задач и несколько API workers используют тот же канал БД.

По умолчанию используется `DATABASE_URL`. Для Neon адрес с суффиксом `.neon.tech` и `-pooler.` автоматически переводится в прямой endpoint с теми же credentials и проверенным TLS. Для другого PgBouncer/transaction pool задайте `REALTIME_DATABASE_URL` с прямым соединением. Не выводите URL в логи. Убедитесь, что лимит подключений Neon покрывает существующие pools и еще одно соединение на активный API worker. Постоянный LISTEN может удерживать compute Neon активным; free-preview не дает SLA и Render все еще может остановить процесс после простоя.

Reverse proxy должен пропускать `text/event-stream` без buffering; ответ содержит `X-Accel-Buffering: no` и `Cache-Control: no-store`. Heartbeat идет раз в 20 секунд, не опрашивая таблицы. Очередь ограничена 64 событиями на соединение; переполнение дает reset. Один worker ограничивает 4 соединения на аккаунт и 512 суммарно; это предел защиты памяти, не заявленная производительность. Дополнительный платный realtime-сервис не используется.

При разрыве LISTEN сервер переподключается с backoff до 30 секунд и после восстановления отправляет reset. При разрыве SSE клиент переподключается и обновляет активные снимки. Истории событий нет: гарантируется актуализация снимка после reconnect, а не доставка каждой промежуточной анимации. Отзыв сессии и блокировка попадают в тот же transactional stream; истекший JWT завершает даже простаивающее соединение.

Для отката сначала верните API без SSE, затем `alembic downgrade 0012_comment_photos`. Downgrade удаляет только триггеры/функцию. Данные пользователей, чаты, сессии и действующие адреса API сохраняются.
