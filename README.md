# NetPulse

Монитор интернет-трафика с живыми скоростями, статистикой по дням и сетям
и встроенным спидтестом (пинг, джиттер, задержка под нагрузкой).

**macOS 2.2** · [Итог проверки на четырёх Mac и журнал разработки](docs/NETPULSE-WIFI-2026-12-17.md). Автозапуск настраивается в **Settings → Launch at login**. Текущий диапазон Wi-Fi отмечен галочкой.

[Опубликованные релизы](https://github.com/zavads/netpulse/releases)

| Платформа | Статус | Файл |
|---|---|---|
| macOS 14+ | ✅ | NetPulse-2.2-universal.zip (локальная сборка arm64 и x86_64) |
| Windows 10/11 | 🧪 | NetPulse.exe — трей + панель в браузере |
| Linux x86_64/arm64 | ✅ | netpulse-linux-* — панель в браузере |
| Android | 🔜 | APK в работе |
| iPhone/iPad | ⛔ | iOS не позволяет постоянный мониторинг трафика |

- `desktop-go/` — Windows/Linux версия (Go, без зависимостей)
- `macos/` — нативное приложение для macOS (Swift) · [История разработки Wi-Fi и проверка сборки](docs/NETPULSE-WIFI-2026-12-17.md)
- `android/` — приложение для Android (Kotlin) — в работе

Сделано в Claude Cowork, август 2026.
