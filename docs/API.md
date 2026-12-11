# API Niti

Версия `/v1`, JSON `snake_case`, UUID, время ISO 8601 в UTC. Полный снимок схем — [openapi.json](openapi.json), интерактивный контракт локально — `http://127.0.0.1:8000/docs`. Детали продуктовых DTO — [CLIENT_CONTRACT.md](CLIENT_CONTRACT.md). Снимок генерируется из работающего приложения, вручную его не редактируют.

## Авторизация

| Метод и путь после `/v1` | Запрос / результат |
|---|---|
| POST `/auth/email/request` | `{email}` + Idempotency-Key → challenge, expiry, cooldown, delivery_state |
| POST `/auth/email/verify` | `{challenge_id,code}` + Idempotency-Key → access/refresh, scope, user |
| POST `/auth/refresh` | `{refresh_token,refresh_request_id}` (UUID запроса в теле) → новая пара токенов |
| POST `/auth/logout` | Bearer; отзыв текущей сессии, 204 |
| POST `/auth/logout-all` | Bearer; отзыв всех сессий, 204 |
| GET `/auth/session` | Bearer; актуальные user, scope и версия правил |
| POST `/auth/reauth/request` | Bearer + `{operation:"delete_account"}` + Idempotency-Key → отдельный challenge |
| POST `/auth/reauth/verify` | Bearer + `{challenge_id,code}` + Idempotency-Key → одноразовый reauth_proof |
| POST `/me/onboarding` | username, city_id, district_id, adult_confirmed, terms_accepted, terms_version |
| GET / PATCH `/me` | Собственный профиль / разрешенные поля |
| GET / PATCH `/me/settings` | Настройки уведомлений |

Обычные операции требуют `Authorization: Bearer …`. Области сессии: `onboarding`, `product`, `account_limited`. Ограниченная сессия после ban допускает собственные решения/апелляции, повторное подтверждение email, удаление и выход. Она не становится обычной сессией после снятия ban: нужен новый вход.

Код действует 10 минут, повторная отправка — через 60 секунд, до 5 попыток. Ограничения запросов кода: 5/час и 20/сутки на email, 30/час на IP. Access действует 15 минут; срок сессии — 30 дней. Повтор verify/refresh с тем же idempotency key допустим в течение 60 секунд; использование старого refresh с другим запросом отзывает его семейство. Значения задаются настройками backend.

## Основные группы

| Группа | Права и правила |
|---|---|
| `/cities`, `/cities/{id}/districts`, `/usernames/{username}/availability` | Справочники и проверка ника, окончательная уникальность в БД |
| `/cases`, `/cases/nearby`, `/cases/map` | Фильтры, курсор, публичные поля, приблизительная координата; radius_m только 1000/2000/5000 |
| `/cases/{id}/comments`, `/cases/{id}/comments/{comment_id}` | Список, ответы на выбранный комментарий через `reply_to_id`, переход по ссылке |
| `/cases/{id}/comments/{comment_id}/photos/{index}` | Фото комментария по индексу с 0. Параметр `thumbnail=true` возвращает превью |
| `/comments/{id}/reaction`, `/comments/{id}/helpful` | Личная реакция и отдельная отметка пользы автором объявления |
| `/comments/{id}/bookmark`, `/me/saved-comments` | Добавление, удаление и приватный список сохраненных комментариев |
| `/cases/{id}/hints`, `/hints/{id}` | Только помощник и владелец; приглашение не раскрывает текст подсказки |
| `/cases/{id}/check-answer`, `/cases/{id}/claims`, `/claims/{id}/*` | Проверочный proof привязан к человеку/делу/версии вопроса; ответ не открывает контакт |
| `/cases/{id}/resolution`, `/resolutions/{id}/*` | Результат и начисления подтверждаются сервером |
| `/conversations`, `/conversations/{id}`, `/conversations/{id}/messages` | Одна переписка на пару участников. Любой прежний ID чата открывает общую историю |
| `/chats`, `/chats/{id}/messages` | Только участники; сообщение дедуплицируется по client_message_id, seq монотонен |
| `/sync/events` | Авторизованный поток SSE: точечные изменения, reset после переподключения, без содержимого сообщений |
| `/notifications`, `/me/*`, `/rankings/*` | Данные аккаунта, история баллов и реальные агрегаты |
| `/cases/{id}/thanks`, `/thanks/{id}/publication-consent` | Публикация требует согласия получателя и допустимого moderation_status |
| `/blocks/{id}`, `/cases/{id}/block-author`, `/claims/{id}/block-counterparty` | Сервер сам разрешает скрытого участника; разблокировка не возобновляет контакт |

При создании объявления координаты соответствуют точке, которую выбрал автор. Город объявления может отличаться от города профиля. В каталоге у записи «Весь город» совпадают `id` и `city_id`. Она подходит, если точный район неизвестен. Такая запись не участвует в рейтинге районов, районных рассылках и бонусе за помощь в своем районе. При переносе объявления в другой город с `PATCH /cases/{id}` передаются `city_id`, `district_id`, `latitude`, `longitude` и `place_label`. Для обычной правки прежней записи город указывать необязательно.

В списках ответ `{items, next_cursor, has_more}`. Курсор подписан и привязан к фильтрам/аккаунту; для сообщений в `/chats` используются числовые `after_seq` и `before_seq`. В общей истории `/conversations/{id}/messages` параметры `after` и `before` принимают ID сообщения из этой же переписки. Права и блокировки применяются до ограничения страницы. Карта дополнительно возвращает truncated. Изменение состояния/согласия принимает `expected_version`; при конфликте перечитать объект. Для создания дела, подсказки, отклика и других создающих POST требуется `Idempotency-Key`; точное тело определяет OpenAPI. Повтор с тем же ключом и другим телом дает 409.

## Переписка по нескольким объявлениям

`GET /conversations/{id}` возвращает канонический ID, список `contexts` и `compose_chat_id` для отправки по последнему открытому объявлению. Каждый контекст соответствует одному принятому отклику с обоюдным согласием. В нем есть ID объявления, доступная участнику карточка, статус и курсоры прочтения и правок.

Каждое сообщение общей истории содержит исходный `chat_id`. Для отправки, редактирования и подтверждения прочтения используйте маршрут `/chats/{chat_id}` выбранного контекста. Нумерация `seq` и `edit_seq` независима для разных объявлений.

`POST /chats/{chat_id}/revoke-consent` завершает общение по одному объявлению. `POST /conversations/{id}/revoke-consent` завершает общение по всем текущим объявлениям этой пары. Второй маршрут принимает `expected_version` из ответа `GET /conversations/{id}`. Старые сообщения доступны участникам после отзыва согласия.

## Фотографии объявлений

Для всех категорий создание и редактирование объявления принимают необязательное поле `photos`. Это упорядоченный массив до пяти JPEG в Base64, до 192 КиБ и 1600 пикселей по длинной стороне на снимок. При редактировании переданный массив заменяет фотографии, пустой массив их удаляет. Если поле опущено, фотографии сохраняются.

Лента и карточка возвращают `photo_count`. Авторизованный запрос `GET /v1/cases/{case_id}/photos/{index}` возвращает поле `image` с JPEG в Base64. Индекс начинается с нуля. Параметр `?thumbnail=true` возвращает JPEG с длинной стороной до 640 пикселей. Обе версии доступны по правам карточки дела.

## Жалобы и удаление

`POST /reports`: `{target_type,target_id,reason,details}` + Idempotency-Key. Типы: case, comment, hint, claim, message, thanks, user. Причины: personal_data, harassment, minor, false_hint, spam, abuse, other. Нельзя пожаловаться на недоступный приватный объект.

`GET /me/reports`, `/me/moderation-actions`, `/me/appeals` возвращают только собственные записи с пагинацией. `POST /moderation-actions/{id}/appeals` принимает `{body}`; одна апелляция на свое решение.

`DELETE /me` принимает `{reauth_proof}`. Ответ `{receipt,status}` означает, что сессии отозваны и данные скрыты; фоновая очистка еще может выполняться. После очистки локальной сессии `GET /me/deletion-status?receipt=…` доступен по непредсказуемому receipt 30 дней; не возвращает email, user_id и тексты. Не записывать query string в логи.

`GET /community-reviews?cursor=&limit=` — безопасные отрывки для звания Инспектор и выше, без участников дела. `PUT /community-reviews/{id}/vote` принимает violation / no_violation / insufficient_context. Это рекомендация, а не автоматический ban или штраф.

## Ошибки

```json
{"error":{"code":"version_conflict","message":"Данные изменились. Обновите экран.","field_errors":{},"request_id":"..."}}
```

| HTTP | Что делать клиенту |
|---|---|
| 401 | Один single-flight refresh, затем повтор; при неуспехе очистить сессию |
| 403 | Недостаточная область сессии/роль/ранг; обновить состояние, не повторять молча |
| 404 | Объект удален, скрыт или недоступен; не раскрывать факт существования |
| 409 | Конфликт версии/состояния/идемпотентности; перечитать данные |
| 422 | Валидация; привязать field_errors к полям формы |
| 429 | Учитывать Retry-After, не отправлять в цикле |
| 500 | Нейтральная ошибка и ручной retry; request_id для диагностики |

Пользовательские тексты известных кодов находятся в String Catalog. Сырой backend message не заменяет локализацию клиента.

## HTML и эксплуатация

`/admin/login`, `/admin`, `/admin/reports/{id}`, `/admin/appeals/{id}`, `/admin/audit` — web-панель с отдельной cookie-сессией и CSRF. `/terms`, `/privacy`, `/support` — доступные страницы. `/c/{number}` и `/i/{token}` — безопасный fallback ссылок, без приватных данных. `/.well-known/apple-app-site-association` требует настроенного application identifier. `/health/live` проверяет процесс; `/health/ready` — БД, PostGIS и точное совпадение Alembic head.


## Точечная синхронизация

Контракт SSE, фильтр `ids` для лент и `around` для перехода к сообщению описаны в [CLIENT_CONTRACT.md](CLIENT_CONTRACT.md#foreground-realtime-build-20). Установленные приложения со старым REST-контрактом продолжают работать; новые поля уведомлений необязательны. Миграция `0013_realtime_changes` добавляет только PostgreSQL-функцию и триггеры, не меняет пользовательские строки и идентификаторы.
