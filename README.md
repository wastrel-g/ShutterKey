<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/header-dark.png">
    <img src="Docs/header-light.png" alt="ShutterKey" width="864">
  </picture>
</p>

<p align="center">
  <strong>Блокировка камеры из строки меню macOS</strong><br>
  macOS 14 и новее &nbsp; / &nbsp; Apple Silicon и Intel
</p>

<p align="center">
  <a href="https://github.com/wastrel-g/ShutterKey/releases/latest/download/ShutterKey.dmg"><strong>Скачать для Mac</strong></a>
  &nbsp;&nbsp; <a href="https://github.com/wastrel-g/ShutterKey/releases/latest/download/ShutterKey.zip">ZIP</a>
  &nbsp;&nbsp; <a href="https://github.com/wastrel-g/ShutterKey/releases">Все версии</a>
  &nbsp;&nbsp; <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="Docs/menu-ru-light.png" alt="Блокировка включена. Верхняя строка снимает запрет." width="310">
  <img src="Docs/menu-ru-dark.png" alt="Блокировка выключена. При первой установке можно включить автозапуск." width="344">
</p>

ShutterKey устанавливает системный запрет камеры для всех пользователей Mac. Он сохраняется после выхода из приложения. Для снятия запрета через меню на Mac с настроенным Touch ID нужен отпечаток. **При каждом повторном включении macOS просит установить профиль заново.**

## Установка

1. Откройте [ShutterKey.dmg](https://github.com/wastrel-g/ShutterKey/releases/latest/download/ShutterKey.dmg), перетащите ShutterKey в папку «Программы» и запустите оттуда.
2. Завершите видеозвонок. Нажмите на красное кольцо в строке меню, затем на круг с камерой. Также можно нажать на текст или клавишу Return.
3. В Системных настройках выберите «Основные», затем «Управление устройством». В разделе «Загружено» откройте **ShutterKey**. Проверьте единственное ограничение камеры и подтвердите [установку профиля](https://support.apple.com/ru-ru/guide/mac-help/mh35561/mac) с правами администратора.

Сборка подписана локально без нотариальной проверки Apple. Gatekeeper может заблокировать первый запуск. См. [рекомендации Apple](https://support.apple.com/ru-ru/102445) или [соберите приложение из исходников](Docs/Development.md).

## Управление

| Значок | Что происходит |
| --- | --- |
| ⏻ | macOS запрещает доступ к камере, список видеоустройств пуст. Для снятия запрета нажмите на синий круг. |
| Красное кольцо | Блокировка выключена или её не удалось подтвердить. Причина указана в меню. |

Если отпечатки не настроены, ShutterKey использует системную проверку личности. Для удаления профиля macOS может отдельно запросить права администратора. Обычный выход и отключение автозапуска через меню также требуют подтверждения.

Приложение не запрашивает доступ к видео или микрофону, не создаёт виртуальную камеру и не записывает изображение. [Профиль](Resources/ShutterKey-Camera.mobileconfig) задаёт только `allowCamera = false`. Администратор Mac может удалить его вне приложения. Apple помечает поддержку [этого ограничения](https://developer.apple.com/documentation/devicemanagement/restrictions) на устройствах без надзора как устаревающую.

## Обновление

Нажмите **Проверить обновления**. Если доступен новый выпуск, нажмите **Скачать ShutterKey**. Выйдите из приложения, откройте скачанный DMG и замените прежнюю копию в той же папке. Откройте ShutterKey и проверьте автозапуск. Установленный профиль удалять не нужно.

ShutterKey обращается к GitHub только по вашей команде. Скачать установщик и файл с контрольными суммами можно на [странице выпуска](https://github.com/wastrel-g/ShutterKey/releases/latest).

## Удаление

Снимите блокировку, отключите автозапуск, выйдите через меню и перенесите приложение в Корзину. Если приложение уже удалено, профиль ShutterKey можно снять в разделе «Управление устройством».

<p align="center"><a href="LICENSE">MIT</a> &nbsp;&nbsp; <strong>Created by wstrl</strong></p>
