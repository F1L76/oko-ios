# Око для iPhone

Нативное приложение для фотоосмотра автомобиля. Здесь подготовлены Swift-исходники и конфигурация Xcode текущей рабочей версии. Они не заявлены как точное соответствие архиву 1.0 (6).

## Сборка

1. Откройте `Oko.xcodeproj` в Xcode и выберите схему Oko. Проект поддерживает iOS 17 и новее.
2. Xcode загрузит ONNX Runtime из официального архива Microsoft. Версия и контрольная сумма закреплены в локальном Swift-пакете.
3. Для запуска на устройстве выберите свою команду в Signing & Capabilities и задайте собственный bundle identifier.
4. Модели и связанные с ними данные лежат в `Models/` и включаются в приложение при сборке.

## Модели и связанные материалы

`Models/` содержит восемь ONNX-моделей, метки классов и справочные данные. ONNX-файлы содержат сведения о лицензии AGPL-3.0; см. [лицензию проекта](LICENSE), [заметки о моделях](Models/README.md) и [лицензию Ultralytics](https://github.com/ultralytics/ultralytics/blob/main/LICENSE). Контрольные суммы находятся в `Models/SHA256SUMS`.

## Лицензии

- Исходники приложения и модели: GNU AGPL v3, см. `LICENSE` и `Models/README.md`.
- ONNX Runtime: MIT, см. `Vendor/ORT/LICENSE` и [уведомления Microsoft](https://github.com/microsoft/onnxruntime/blob/main/ThirdPartyNotices.txt).
