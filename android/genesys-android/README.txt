Genesys Android 1.0 (v9g1)
==========================
Локальный обход DPI (ByeDPI + hev-socks5-tunnel) и встроенный Telegram WS Proxy без root.

Сборка APK (2 способа):
1) GitHub Actions (проще всего):
   - Залейте папку genesys-android в репозиторий GitHub.
   - Откройте вкладку Actions -> build-apk -> Run workflow.
   - Скачайте готовый APK из артефакта genesys-apk.

2) Android Studio:
   - Установите Git и NDK 26.1.10909125 (SDK Manager -> SDK Tools -> NDK Side by side).
   - Откройте папку genesys-android -> дождитесь Gradle Sync (сам скачает и соберёт ByeDPI и hev-socks5-tunnel).
   - Build -> Build Bundle(s) / APK(s) -> Build APK(s).

Если на телефоне не открываются сайты:
- Нажмите «Подобрать» в строке «Автоподбор» (проверяет 18 профилей в 4 потока).
- Проверьте, что в настройках Android выключен строгий «Частный DNS» (поставьте «Автоматически» или «Выкл.»).
- В «Настройки -> Основные» оставьте включёнными «Перехват IPv6» и «Блокировать QUIC (UDP)».
