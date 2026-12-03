<p align="center">
    <a href="README.md">🇺🇸 English</a>
</p>

# ReVanced Extended Module

Проект собирает пропатченные APK и модули Magisk/KernelSU для YouTube и
YouTube Music на базе экосистемы ReVanced Extended и Reseam.

Получите [последний релиз CI](https://github.com/Tenn888/revanced-extended-module/releases).

## Собираемые варианты

- ReVanced Extended YouTube:
  - `21.39.525`
  - `21.13.164`
  - `20.05.46`
- ReVanced Extended YouTube Music:
  - `9.40.51`
  - `9.15.51`
  - `8.30.54`
- Reseam YouTube: последняя поддерживаемая версия
- Reseam YouTube Music: последняя поддерживаемая версия

Сборки Extended используют `anddea/revanced-patches`, а сборки Reseam —
`Reseam/patches`. Сборщик работает через Reseam CLI и создаёт APK и
root-модули для каждого доступного варианта.

Используйте [**zygisk-detach**](https://github.com/j-hc/zygisk-detach), чтобы
Google Play не заменял и не обновлял стоковые приложения при использовании root-модулей.

## Установка

<details>
<summary><big>Non-Root APK</big></summary>

1. Установите [Reseam GmsCore](https://github.com/Reseam/gmscore/releases). Он необходим для входа в Google-аккаунт и работы сервисов Google в пропатченном приложении.
2. Скачайте подходящий APK из [релизов](https://github.com/Tenn888/revanced-extended-module/releases/) и установите его.
3. Для обновления установите новую версию APK поверх предыдущей.

</details>

<details>
<summary><big>Root-модули</big></summary>

1. Установите ZIP-модуль через Magisk или KernelSU и перезагрузите устройство.
2. В KernelSU откройте **Superuser**, выберите YouTube или YouTube Music и отключите параметр **Unmount modules**. Если доступен раздел **Custom**, измените параметр там.
3. Для обновления используйте функцию обновления root-менеджера или установите новый ZIP поверх текущего модуля.
4. Чтобы Google Play не заменял стоковое приложение, установите [zygisk-detach](https://github.com/j-hc/zygisk-detach/releases) и отвяжите YouTube или YouTube Music.

</details>

## Если у вас проблемы с классическим методом монтирования модулей
Например:
- **«Требуется перепрошивка»** ошибка после перезагрузок
- **«Обнаружено подозрительное монтирование»** предупреждения от приложений-детекторов рута

Рассмотрите использование [rvmm-zygisk-mount](https://github.com/j-hc/rvmm-zygisk-mount),
оно обеспечивает Zygisk-монтирование и может улучшить совместимость с современными
root-системами.

## Сборка локально

### Требования

- Linux x86_64
- Java 21
- `curl`, `git`, `jq`, `unzip` и `zip`

### В Linux
```console
$ git clone https://github.com/Tenn888/revanced-extended-module --depth 1
$ cd revanced-extended-module
$ ./build.sh
```

## Автоматические сборки

GitHub Actions проверяет обновления патчей и приложений ежедневно в 21:00 UTC.
При обнаружении обновлений создаётся нумерованный релиз, публикуются APK и ZIP-модули,
а JSON-файлы обновлений модулей обновляются в ветке `update`.
