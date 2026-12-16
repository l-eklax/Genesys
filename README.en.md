<p align="center">
  <a href="README.md">Русский</a> ·
  <a href="README.en.md">English</a> ·
  <a href="README.tr.md">Türkçe</a> ·
  <a href="README.fa.md">فارسی</a> ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

# Genesys 1.0

**Genesys** is a sleek GUI for **Windows** and **Android** combining DPI bypass (**zapret 2.0** on PC / **ByeDPI** on Android) and a built-in **Telegram proxy** (MTProto over WebSocket) in one app — no console scripts or root required.

> **[Download Genesys 1.0 (Windows & Android) → Releases](../../releases/latest)**

---

## Features

| Platform | DPI Bypass | Telegram Proxy | Highlights |
| :--- | :--- | :--- | :--- |
| **Windows 10/11 (x64)** | `zapret 2.0` (`winws2` + Lua), 24 profiles | `TgWsProxy` (MTProto over WS) | Game filter (`TCP+UDP`/`TCP`/`UDP`), `YouTube WS`, `IPSet`, Anti-cheat (`EAC`) driver keep-alive, dark themed tray, `Ctrl+Alt+G`, pin on top |
| **Android 7+ (no root)** | `ByeDPI` (`ciadpi`) + `hev-socks5-tunnel`, 18 profiles | Built-in `TgProxy` (DC1–DC5 + ByeDPI fallback) | `IPv6` capture, `QUIC (UDP)` block, `Hostlist`, per-app split tunneling, 4-thread parallel Auto-select, Quick Settings tile, tilt parallax |

### Shared 1.0 Highlights
* **Fast Auto-select & Auto-heal:** tests strategies automatically with ISP block-page filtering and switches profiles if connectivity drops.
* **Multi-language:** English, Русский, Türkçe, فارسی (RTL), 简体中文 — auto-detected and switchable on the fly.
* **Unified Space UI:** interactive foldable satellite, living galaxy scene (`Space / Minimal`), 9 accent themes, card/border customization, and cross-platform settings export/import.
* **0% Background GPU:** animations pause automatically when minimized or covered by another window.

---

## Quick Start

### Windows
1. Download **`Genesys-1.0-Setup.exe`** from **[Releases](../../releases/latest)**.
2. Run the installer (sets up UAC-free launch automatically).
3. Open **Genesys** and click the satellite (or **Find** in Auto-select).

### Android
1. Download and install **`Genesys-1.0-Android.apk`** from **[Releases](../../releases/latest)**.
2. Tap the satellite and accept the system VPN prompt.
3. If sites do not open, run **Auto-select** and make sure Android **Private DNS** is set to *Automatic* or *Off*.

---

## Credits

* **[Flowseal](https://github.com/Flowseal)** — `zapret-discord-youtube 2.0` & `TgWsProxy` (MIT)
* **[bol-van](https://github.com/bol-van/zapret)** — `zapret2` (`winws2`)
* **[basil00](https://github.com/basil00/WinDivert)** — `WinDivert`
* **[hufrea](https://github.com/hufrea/byedpi)** — `ByeDPI` (`ciadpi`)
* **[heiher](https://github.com/heiher/hev-socks5-tunnel)** — `hev-socks5-tunnel`

Licensed under **MIT**. Genesys is an independent frontend project.
