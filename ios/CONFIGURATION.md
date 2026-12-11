# Niti iOS

## Запуск на root phone из Xcode

1. Подключите и разблокируйте iPhone. На этом Mac уже настроены подпись и адрес сервера для устройства.
2. Откройте файл `ios/Niti.xcodeproj` из папки проекта. В верхней панели Xcode рядом с ▶ выберите схему **Niti**.
3. Нажмите на название устройства справа от схемы и выберите **root phone** в списке физических iPhone. В верхней панели должно появиться **Niti › root phone**.
4. Нажмите **⌘R** или ▶ (**Product → Run**). После сборки Niti откроется на телефоне. Следующие изменения устанавливаются так же.

Если устройство пропало из списка, подключите iPhone кабелем, разблокируйте его и подтвердите доверие к Mac, если iOS спросит. [Запуск на устройстве в Xcode](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)

Открыть `Niti.xcodeproj`, схема `Niti`. Deployment target — iOS 17, Swift language mode — 6. Проект воспроизводится командой `python3 ios/generate_project.py` из корня репозитория; внешнего генератора нет. Генерация не перезаписывает `Configuration/Local.xcconfig`.

Для Simulator использовать ad-hoc подпись: `CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-`. Apple Team не требуется. Не отключать подпись полностью: unsigned Simulator-приложение может не иметь доступа к Keychain.

Debug в Simulator обращается к `http://127.0.0.1:8000`. Для физического iPhone скопируйте `Niti/Configuration/DebugDevice.xcconfig.example` в `DebugDevice.local.xcconfig`: этот файл включает рабочий preview API и timeout 120 секунд только для iPhoneOS Debug. Он исключен из Git, сохраняется при генерации проекта и не влияет на Simulator, Staging или Release. Build phase останавливает физическую Debug-сборку с loopback URL, поскольку этот адрес указывает на сам телефон. Для собственного локального backend можно указать адрес Mac в сети и ограниченное Debug ATS-исключение. В Staging/Release по умолчанию стоит недействующий пример HTTPS-адреса, который нужно заменить своим.

Образец переопределений — `Niti/Configuration/Local.xcconfig.example`. Настройки `API_BASE_URL`, `PUBLIC_WEB_URL`, Bundle ID и Team не содержат ключей Resend/APNs: ключи остаются на backend.

## Уведомления на root phone

Сборка Debug для физического iPhone подписывается с правом `aps-environment=development`. В симуляторе используются пустые `Local.entitlements`. Для сборки с настроенными Universal Links можно выбрать `Connected.entitlements` и указать действующий `NITI_ASSOCIATED_DOMAIN`.

В открытой Niti новые события появляются в виде короткого баннера. Системные уведомления при свернутом или закрытом приложении отправляются через APNs после подключения ключа.

1. В Apple Developer откройте **Certificates, Identifiers & Profiles → Keys → +**. Выберите **Apple Push Notifications service (APNs)**. Для установленной через Xcode сборки выберите окружение **Sandbox** и ключ для темы **app.findudu.ios**. Скачайте `.p8` и сохраните Key ID. [Ключи Apple Developer](https://developer.apple.com/account/resources/authkeys/list) · [Область действия ключей APNs](https://developer.apple.com/documentation/usernotifications/establishing-a-token-based-connection-to-apns)
2. В Render откройте сервис **findudu-preview → Environment → Secret Files** и добавьте файл `AuthKey.p8` с содержимым ключа. В переменных сервиса задайте значения из таблицы и примените изменения через **Save and deploy**. Если сервис синхронизируется с Blueprint, задайте те же `APNS_ENABLED` и `APNS_ENVIRONMENT` в `render.yaml`. [Secret Files в Render](https://render.com/docs/configure-environment-variables#secret-files)

| Переменная | Значение для root phone |
| --- | --- |
| `APNS_ENABLED` | `true` |
| `APNS_KEY_ID` | Key ID из Apple Developer |
| `APNS_TEAM_ID` | `A48N5PU8DJ` |
| `APNS_ENVIRONMENT` | `sandbox` |
| `APNS_TOPIC` | `app.findudu.ios` |
| `APNS_PRIVATE_KEY_PATH` | `/etc/secrets/AuthKey.p8` |

3. На root phone откройте **Профиль → Настройки → Уведомления → Разрешить уведомления**. Сверните приложение и попросите второго тестировщика отправить сообщение в ваш открытый чат. Нажатие на полученный баннер открывает переписку.
4. Для TestFlight используется окружение **Production**. Текущая конфигурация backend обслуживает одно окружение APNs. Для одновременной доставки в Debug и TestFlight понадобятся ключи и маршрутизация для обоих окружений.


Тест `LiveFlowTests` использует настоящий API и Mailpit по loopback; при недоступном API он отмечается skipped. Это отдельный результат от unit-тестов. Код не фиксирован и не выводится тестом; поле ввода OTP защищенное. Debug launch argument `-ui-testing-reset-session` очищает только локальную сессию перед UI-тестом, не подменяет вход и не удаляет серверные данные. В Release этот обработчик отсутствует.

## TestFlight

Для выпуска используется Release и устройство `generic/platform=iOS`. В архив включается `PrivacyInfo.xcprivacy`. `ITSAppUsesNonExemptEncryption=false` отражает текущий клиент: системные URLSession/TLS, Security/Keychain, без сторонней криптографии. После изменения сетевого или криптографического кода эту декларацию нужно пересмотреть.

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

Xcode и CLI берут команду подписи, адрес сервера и номер сборки из [Release.xcconfig](Niti/Configuration/Release.xcconfig). Перед следующей загрузкой увеличьте `NITI_BUILD_NUMBER`. Генератор сохраняет этот файл. Для локального переопределения отдельных настроек используйте необязательный `Distribution.local.xcconfig`. В Xcode выберите схему **Niti**, **Any iOS Device (arm64)** и **Product → Archive**. В Organizer выберите новый архив → **Distribute App → App Store Connect → Upload**.

`API_REQUEST_TIMEOUT` по умолчанию 25 секунд; в примере distribution задано 90 секунд для пробуждения тестового сервера. Клиент ограничивает значение диапазоном 25–120 секунд. Preflight GET ожидает до 90 секунд. POST-запросы из-за этого автоматически не повторяются.

В примере явно указана существующая команда metrix `A48N5PU8DJ` (Aktan Artyshov), найденная в действующей Apple Distribution подписи и проекте metrix Pay. Это не создает новый аккаунт и не подтверждает наличие Niti в App Store Connect. Bundle ID `app.findudu.ios` нужно сверить с выбранной карточкой приложения; менять его после первого выпуска нельзя без нового приложения. Скрипт не выбирает команду по найденным сертификатам.

`check` проверяет реальные Xcode build settings. `--online`, `archive` и `upload` дополнительно проверяют HTTPS `/health/ready`, `/terms`, `/privacy`, `/support`. Проверка не подтверждает работу SMTP, сценарии входа и права в App Store Connect: они проверяются отдельно. Release archive из Xcode тоже запускает guard: пустая команда, тестовый/локальный URL, DEBUG и development APNs при включенном push останавливают сборку.

`--allow-provisioning-updates` явно разрешает Xcode создавать/обновлять App ID, профили и сертификаты через выбранный аккаунт. Без флага используются имеющиеся локальные ресурсы. Для автоматической подписи нужен действующий аккаунт Xcode → Settings → Accounts либо ASC team API key. Вариант API key: добавить `--key-path /absolute/path/AuthKey_ID.p8 --key-id ID --issuer-id UUID` к `archive/export/upload`; содержимое ключа читает Xcode. Скрипт не читает, не копирует и не выводит `.p8`. Никогда не помещать ключ в репозиторий или Bundle.

`validate` проверяет локальный `.xcarchive`: device arm64, Bundle ID/версию/адреса, privacy manifest, отсутствие ATS-исключений, подпись выбранной команды и embedded profile. Архив может иметь development-подпись до экспорта. `export` дополнительно проверяет полученный IPA с App Store profile без debug entitlement и списка устройств. Это не равно проверке сервером Apple. `upload` вызывает `xcodebuild -exportArchive` с `destination=upload`; успешное завершение еще не означает, что processing закончился или build добавлен группе TestFlight.

Существующие архивы не перезаписываются. Для следующего номера используйте отдельный `--archive /path/Findudu-2.xcarchive` во всех командах и новый каталог `--output`.

Без Apple-подписи и готового сервера можно отдельно проверить device-компиляцию:

```sh
python3 scripts/ios-release.py unsigned-archive
```

Она явно отключает подпись и создает `Findudu-unsigned.xcarchive`. Такой архив нельзя загрузить в TestFlight; `validate/export/upload` его отклонят. Исключение guard доступно только одновременно с `NITI_UNSIGNED_VALIDATION=YES` и `CODE_SIGNING_ALLOWED=NO`.

Проверено локально 18 ноября 2026: Xcode 27.2, SDK 27.2; действующие development/distribution identities команды A48N5PU8DJ; один аккаунт в настройках Xcode. Стандартные каталоги ASC `.p8` отсутствуют, подходящий AuthKey через metadata-поиск не найден. Наличие карточки Niti и права в App Store Connect этими проверками не подтверждены. Профили других приложений не используются для Niti.

В тот же день `unsigned-archive` завершился успешно: `.runtime/ios-distribution/Findudu-unsigned.xcarchive`, лог `.runtime/ios-distribution/unsigned-archive.log`. Проверены arm64/iPhoneOS, iOS 17, версия 1.0.0 (1), AppIcon, побайтное совпадение privacy manifest с исходником, отсутствие ATS-исключений и декларация encryption. Это компиляционная проверка без подписи; адреса в этом архиве остаются тестовыми заглушками, он не предназначен для загрузки.

Дополнительно выполнены отдельная подписанная device-сборка и локальный App Store export диагностического Debug-архива (`destination=export`, без upload). Xcode через существующий аккаунт создал новый профиль `iOS Team Store Provisioning Profile: app.findudu.ios` для `A48N5PU8DJ.app.findudu.ios`, созданный 18 ноября 2026 и действующий до 14 октября 2027. Подпись Apple Distribution проверена; `get-task-allow=false`, списка устройств нет. Вход, 2FA и принятие соглашений не потребовались. Результат без секретов — `.runtime/ios-distribution/signing-diagnostic/signing-result.json`.

Этот диагностический IPA содержит Debug-код и localhost backend: он явно помечен `NOT_FOR_UPLOAD.txt` и не предназначен для TestFlight. Release validator отвергает диагностический архив из-за Debug ATS-исключения. Проверка подтверждает рабочую Apple portal session и возможность получить distribution profile; карточка ASC, подписанный Release с внешним backend и обработка загрузки Apple еще не проверены.

Источники: [Apple — Upload builds](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds), [App Store provisioning](https://developer.apple.com/help/account/provisioning-profiles/create-an-app-store-provisioning-profile), [SDK requirements](https://developer.apple.com/news/upcoming-requirements/?id=04282026a). Точные параметры export/auth сверены с `xcodebuild -help` установленного Xcode 27.2.
