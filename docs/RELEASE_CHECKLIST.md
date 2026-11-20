# Выпуск

19 ноября: проект переименован в **Niti**, подписанные Archive/IPA **1.0.0 (4)** проверены; backend 128/128, iOS core 29/29, native UI 1/1 и HTTP/SMTP 8 групп PASS. Новая версия не загружена и не развернута. [Изменения, сохраненные идентификаторы и внешние настройки](RENAMING.md). Описанные ниже build 1–3 и прежние проверки относятся к выпускам до переименования.

Бесплатный внешний preview уже работает; это не подтверждение готовности App Store или production. Проверенные результаты и артефакты — в [VALIDATION.md](VALIDATION.md), порядок выпуска — в [TESTFLIGHT.md](TESTFLIGHT.md).

## Обновление запуска build 3 — 19 ноября

- [x] Read-only диагностика подтвердила cold start Render 101–105 секунд, успешные migrations/journal и отсутствие crash loop; прежний backend LIVE и ready. Restart/deploy, изменения TTL и тарифов не выполнялись. [Отчет](../.runtime/render-incident-20261119-summary.json).
- [x] UI ожидания ограничен шестью секундами; cache остается статичным до свежего refresh и актуальной session policy. Pending HTTP не отменяется.
- [x] Проверены общий refresh, сохранение request ID, late-401/generation/epoch guards, limited/terms routing и отложенные ссылки после принятия правил.
- [x] Simulator startup/contract **25/25 PASS** и последующий targeted policy/deep-link **1/1 PASS**, без failures/skips/runtime warnings; [независимый review](../.runtime/ios-startup-independent-review-20261119.json) закрыт.
- [x] Финальный повтор трех визуальных startup-сценариев — **3/3 PASS**, synthetic HTTP/Simulator. [Client proof](../.runtime/startup-client-proof.json).
- [x] Подписанный Archive и IPA build 3 готовы, validation PASS; реальный HTTPS Render URL, timeout 120. [Отчет](../.runtime/ios-distribution/release-result-build3.json).
- [x] Build 3 успешно загружен с первой попытки в `2026-11-19T03:48:37.641863Z`, Xcode exit 0; Apple приняла пакет в обработку.
- [x] Developer Release build 3 установлен и запущен на физическом iPhone без uninstall; номер 3 подтвержден devicectl, рабочая конфигурация проверена в подписанном Bundle. [Установка и запуск build 3](../.runtime/physical-findudu-build3-proof.json).
- [x] Обычный Xcode Run настроен на preview для физического Debug; guard отклоняет loopback, Simulator/Distribution settings проверены отдельно.
- [x] При повторной ошибке 08:57 Алматы live API smoke PASS; полный локальный backend повтор — 122/122 PASS.
- [ ] Пользователь подтвердил ленту/профиль и восстановление входа после перезапуска установленной build 3.
- [ ] Processing build 3 завершен и сборка доступна в TestFlight.
- [ ] Build 3 установлен через TestFlight и проверен на физическом iPhone; такая установка пока не выполнялась.

Изменение ника отменено пользователем, соответствующий код не менялся. Backend retry TTL остается 300 секунд, HTTP timeout — 120 секунд.

## Подтверждено для закрытого preview

- [x] Render Free service развернут из приватного GitHub; [HTTPS API](https://findudu-preview.onrender.com/health/ready) возвращает ready, миграция `0002_domain_integrity` применена.
- [x] Основная БД и независимый журнал удаления находятся в разных проектах Neon Free; TLS проверяет сертификат и имя хоста, PostGIS доступен, heartbeat worker обновляется.
- [x] Отдельные staging-секреты настроены; `DEV_SEED_ENABLED=false`, Mailpit не используется, provisioning-токены не переданы в runtime backend.
- [x] Настроенный Resend sender доставил настоящий OTP на разрешенный внешний ящик; request/verify/session/refresh/logout прошли. Аккаунт остался в onboarding, правила и согласия не принимались.
- [x] Privacy, terms и support публично доступны с настроенными оператором и контактом; AASA содержит фактический application identifier. Юридическая проверка владельцем и Universal Links на устройстве остаются отдельными задачами.
- [x] Выбраны `app.findudu.ios`, Apple Team `A48N5PU8DJ`, версия `1.0.0 (1)`; диагностические Apple Distribution signing/provisioning/export проверены. Диагностический Debug IPA не предназначен для загрузки.
- [x] APNs отключен (`APNS_ENABLED=false`); серверный inbox/polling реализован. Доставка push не заявляется.
- [x] Simulator cloud smoke — 2/2 PASS, 0 warnings/skips: реальный APIClient городов/районов, URLSession health, HTTPS-конфигурация/timeout 90 секунд и локальный email UI. Без OTP, новых писем и аккаунтов; Release-код не менялся.

## Обновление build 2

- [x] Установлена причина ошибки физического iPhone: developer-установка build 1 использовала localhost:8000/timeout 25; Bundle значения прочитаны LLDB, debugger detached без удаления данных.
- [x] Подготовлены подписанные Archive/IPA `1.0.0 (2)` с HTTPS Render/timeout 120; validation PASS. Backend 122 теста, iOS 14 + 2 теста PASS.
- [x] Deploy `dep-dbuu92t9fdbs73b16f6g` LIVE; ready 200, миграция `0003_password_auth` и canonical UUID request ID подтверждены.
- [x] Обычная учетная запись `user`/`product` подготовлена; парольный вход, сессия, лента, reauth, refresh и logout прошли через внешний API; неверный пароль дает 401. Специального обхода авторизации нет. [Отчет](../.runtime/apple-review-account-proof.json).
- [x] В нативном Simulator с живым API проверены обычный парольный вход, лента, terminate/relaunch с Keychain restore и reauth в настройках. Первый 401 вызвал тестовый ввод латиницы на русской клавиатуре; код приложения не менялся.
- [x] Оставшиеся live UI-этапы подтверждены отдельным continuation 1/1 PASS: экран удаления, пустой пароль блокирует удаление, X закрывает экран, logout возвращает стартовый экран. Основной XCTest остался FAILED из-за test harness locator; единый suite PASS не заявляется. Пароль и аккаунт не менялись. [Отчет](../.runtime/password-client-proof.json).
- [x] Developer Release build 2 установлен и запущен на физическом iPhone с сохранением данных; LLDB подтвердил HTTPS Render/timeout 120/build 2, затем отключен. [Проверка](../.runtime/physical-findudu-build2-config-proof.json).
- [x] Пользователь подтвердил получение OTP и экран ввода кода на обновленном физическом iPhone. [Частичная проверка](../.runtime/physical-findudu-build2-user-smoke.json).
- [ ] Ввод OTP, завершение входа и продуктовый сценарий пройдены на физическом iPhone; получение письма само по себе не закрывает эти шаги.
- [x] Финальная build 2 загружена в App Store Connect с первой попытки: 18:06:27 UTC, Xcode exit 0, пакет принят в обработку.
- [ ] Обработка build 2 в App Store Connect завершена, сборка доступна в TestFlight.

## До распространения через TestFlight

- [x] Подписанный Release Archive и export IPA `1.0.0 (1)` прошли validation: Apple Distribution, действующий HTTPS backend, timeout 90 секунд, без ATS-исключений; privacy manifest совпадает с исходником. [Отчет](../.runtime/ios-distribution/release-result.json).
- [x] Пользователь создал карточку Niti в App Store Connect для Bundle ID `app.findudu.ios`; карточка подтверждена интерфейсом App Store Connect. Заполнение review-контактов и деклараций проверяется отдельно ниже.
- [ ] App Privacy declarations, описания разрешений и age rating заполнены по фактической карте данных; публичные тексты и версия правил проверены владельцем.
- [ ] Подготовленные email и пароль обычного аккаунта перенесены из локального защищенного файла в приватные поля доступа App Review; безопасные тестовые дела доступны. Вход и reauth в нативном UI уже проверены. API-проверка аккаунта уже прошла. Для этого парольного входа почтовый код не требуется.
- [ ] Основной сценарий A/B/C пройден на внешнем HTTPS staging: onboarding каждым участником, подсказки, согласия, чат, результат, отказ от контакта, блокировка, удаление и перезапуск. Локальный многопользовательский smoke не заменяет эту проверку.
- [ ] На внешнем email-сервисе проверены cooldown, повтор, expiry, recovery и отказ провайдера; успешный одиночный вход не закрывает эти сценарии.
- [x] После создания карточки тот же проверенный Release IPA `1.0.0 (1)` успешно загружен 17:20:58 UTC, Xcode exit 0, без пересборки. Первая попытка завершилась `app_record_not_found` до передачи сборки; эта причина устранена.
- [ ] Сборка обработана App Store Connect и установлена через TestFlight на физический iPhone. Для внешней beta завершен beta review.
- [ ] На устройстве проверены геолокация/уведомления, offline, Dynamic Type, VoiceOver, клавиатура и маленький экран.
- [ ] Associated Domains + Universal Links проверены на устройстве с фактической подписью; web fallback работает.
- [ ] Назначен ответственный за модерацию и настроен отдельный staff-доступ через OTP/CLI; приватный контекст, CSRF и audit проверены на внешнем стенде.

## До постоянного production

- [ ] Выбраны инфраструктура и режим доступности, подходящие для постоянной работы. Render Free sleep и ограниченные квоты Neon не считаются SLA.
- [ ] Настроены управление production-секретами и доступ операторов, доверенный proxy IP, health/worker alerts и реагирование на сбои.
- [ ] Настроены внешние зашифрованные backups, rotation и независимое хранение журнала удаления; внешний restore drill с replay выполнен до открытия восстановленного API. Локальный restore PASS не подтверждает внешнюю процедуру.
- [ ] Если включается push: настроены APNs key/Team/Topic/environment и entitlements; на устройстве проверены доставка и отзыв токена.

## Инструкция для проверки продукта

Описать проверяющему обычный путь: вход по email и паролю подготовленного аккаунта → лента → публикация дела → второй аккаунт отправляет подсказку → автор отмечает полезность → отклик и два согласия → чат → подтверждение результата. У подготовленного аккаунта onboarding уже завершен обычным API; новый участник проходит город/район и правила самостоятельно. Дать отдельный путь к жалобе, блоку и удалению в настройках. Email и пароль брать из локального [защищенного файла](../.runtime/apple-review-credentials.txt); вход, реальная лента, восстановление сессии и reauth в нативном UI проверены; полный многопользовательский сценарий остается отдельной проверкой.

Внешний backend развернут на бесплатных ресурсах. Платные изменения не выполнялись. Build 1 загружена после создания карточки; финальная build 2 загружена с первой попытки в 18:06:27 UTC. Пакет build 2 принят в обработку; ее завершение и доступность в TestFlight пока не подтверждены.
