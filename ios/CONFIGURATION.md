# Niti iOS

Открыть `Niti.xcodeproj`, схема `Niti`. Deployment target — iOS 17, Swift language mode — 6. Проект воспроизводится командой `python3 ios/generate_project.py` из корня репозитория; внешнего генератора нет. Генерация не перезаписывает `Configuration/Local.xcconfig`.

Для Simulator использовать ad-hoc подпись: `CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-`. Apple Team не требуется. Не отключать подпись полностью: unsigned Simulator-приложение может не иметь доступа к Keychain.

Debug в Simulator обращается к `http://127.0.0.1:8000`. Для физического iPhone скопируйте `Niti/Configuration/DebugDevice.xcconfig.example` в `DebugDevice.local.xcconfig`: этот файл включает рабочий preview API и timeout 120 секунд только для iPhoneOS Debug. Он исключен из Git, сохраняется при генерации проекта и не влияет на Simulator, Staging или Release. Build phase останавливает физическую Debug-сборку с loopback URL, поскольку этот адрес указывает на сам телефон. Для собственного локального backend можно указать адрес Mac в сети и ограниченное Debug ATS-исключение. В Staging/Release по умолчанию стоит недействующий пример HTTPS-адреса, который нужно заменить своим.

Образец переопределений — `Niti/Configuration/Local.xcconfig.example`. Настройки `API_BASE_URL`, `PUBLIC_WEB_URL`, Bundle ID и Team не содержат ключей Resend/APNs: ключи остаются на backend.

`NITI_ENTITLEMENTS` выбирает подписываемый файл прав. По умолчанию `Local.entitlements` пустой. Для Universal Links задайте настоящий `NITI_ASSOCIATED_DOMAIN` и выберите `Links.entitlements`; backend AASA должен использовать фактический application identifier из профиля подписи. Для push + links используйте `Connected.entitlements`, включите capability в Apple Developer и `APNS_ENABLED=YES`. `APNS_ENVIRONMENT` для entitlement — `development` или `production`; клиент передает backend соответствующее `sandbox`/`production`. Внешняя доставка APNs требует реальных настроек и проверки на устройстве.

Тест `LiveFlowTests` использует настоящий API и Mailpit по loopback; при недоступном API он отмечается skipped. Это отдельный результат от unit-тестов. Код не фиксирован и не выводится тестом; поле ввода OTP защищенное. Debug launch argument `-ui-testing-reset-session` очищает только локальную сессию перед UI-тестом, не подменяет вход и не удаляет серверные данные. В Release этот обработчик отсутствует.

## TestFlight

Для выпуска используется Release и устройство `generic/platform=iOS`. В архив включается `PrivacyInfo.xcprivacy`. `ITSAppUsesNonExemptEncryption=false` отражает текущий клиент: системные URLSession/TLS, Security/Keychain, без сторонней криптографии. После изменения сетевого или криптографического кода эту декларацию нужно пересмотреть.

```sh
cp ios/Niti/Configuration/Distribution.xcconfig.example ios/Niti/Configuration/Distribution.local.xcconfig
# Заполнить действительные API_BASE_URL и PUBLIC_WEB_URL, подтвердить Bundle ID и номер сборки.
python3 scripts/ios-release.py check --online
python3 scripts/ios-release.py archive --allow-provisioning-updates
python3 scripts/ios-release.py validate
python3 scripts/ios-release.py export
# Только когда приложение и сервер готовы к передаче тестировщикам:
python3 scripts/ios-release.py upload --output .runtime/ios-distribution/upload --allow-provisioning-updates
```

`Distribution.local.xcconfig` исключен из Git и передается через `-xcconfig`, поэтому имеет приоритет над настройками проекта. `NITI_MARKETING_VERSION` задает публичную версию, `NITI_BUILD_NUMBER` — новый положительный номер сборки. Генератор проекта не перезаписывает локальные конфигурации. Сценарий экспорта не меняет номер автоматически (`manageAppVersionAndBuildNumber=false`).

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
