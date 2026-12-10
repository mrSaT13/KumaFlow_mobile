<div align="center">

<img src="assets/app_icon.png" width="128" alt="KumaFlow Mobile" />

# KumaFlow Mobile

**Клиент для своей музыкальной коллекции — Subsonic / Navidrome, «Моя волна», офлайн**

[![Release](https://img.shields.io/github/v/release/mrSaT13/KumaFlow_mobile)](https://github.com/mrSaT13/KumaFlow_mobile/releases/latest)
[![Platform](https://img.shields.io/badge/platform-Android%20%7C%20Windows%20%7C%20Linux-success)](https://github.com/mrSaT13/KumaFlow_mobile/releases/latest)
[![Flutter](https://img.shields.io/badge/Flutter-3.44-02569B?logo=flutter)](https://flutter.dev)
[![License](https://img.shields.io/badge/license-CC%20BY--NC--SA%204.0-lightgrey)](LICENSE)

[🇷🇺 Русский](#-о-проекте) · [🇬🇧 English](#-about)

</div>

> 📦 **Почему отдельный репозиторий:** раньше мобильный клиент жил внутри десктопного (`kumaflow`, релизы с префиксом `MC_*`). Теперь у него свой дом — код, issues и релизы только здесь.

---

## 🧩 Экосистема KumaFlow

| Репозиторий | Что это | Ссылка |
|---|---|---|
| 🎵 **KumaFlow Player** | Десктопный и web-плеер (Windows · macOS · Linux · Docker). Локальный ML, Vibe Similarity, Smart Auto-DJ, книги, Remote Control | [github.com/mrSaT13/kumaflow](https://github.com/mrSaT13/kumaflow) |
| 🧠 **KumaFlow Brain** | Опциональный серверный слой: sonic-анализ, CLAP-поиск, «Моя волна» per-user, recall/ranker/warm за переключателями, daily-плейлисты, тексты, бэкапы | [github.com/mrSaT13/kumaflow-brain](https://github.com/mrSaT13/kumaflow-brain) |
| 📱 **KumaFlow Mobile** | Этот репозиторий — клиент для Android, Windows и Linux | [github.com/mrSaT13/KumaFlow_mobile](https://github.com/mrSaT13/KumaFlow_mobile) |

**Как это работает вместе:**

```
Navidrome :4533 (музыка)
   ├─→ KumaFlow Mobile (этот репозиторий) — играет, качает в офлайн, ведёт волну
   └─→ KumaFlow Brain :8000 (опционально) — анализирует, рекомендует, присылает новинки
            ↑ клиент отправляет события и лайки, забирает волну и подписки на артистов
```

Без KumaFlow Brain клиент полностью работает на локальном ML. С Brain — умнее волна, подписки на артистов с уведомлениями о новых альбомах и общий вкус между устройствами.

> ⚠️ Проект распространяется под **CC BY-NC-SA 4.0** — только некоммерческое использование. Подробности в [LICENSE](LICENSE).

---

## 🇷🇺 О проекте

### ✨ Возможности

Всё ниже — реально есть в коде, без маркетинговых приписок.

**🎵 Серверы и источники**

- **Subsonic / Navidrome / Airsonic / OpenSubsonic** — основной источник музыки.
- **Navidrome 0.65+** — вход по API key (`apiKeyAuthentication`) без логина и пароля; имя пользователя берётся из `tokenInfo`. Обычная авторизация логином и паролем сохранена.
- **Несколько адресов сервера** — основной и запасные, переключение активного, миграция старого LAN-адреса.
- **Jellyfin** — отдельный клиент в настройках.
- **Audiobookshelf** — аудиокниги: библиотека, главы, «Продолжить», прогресс каждые 30 секунд.
- **Локальные файлы** — музыка с устройства, сливается с серверной библиотекой.
- Радиостанции с сервера Navidrome, подкасты (подписки и эпизоды).

**🔍 Поиск и навигация**

- Поиск по всей библиотеке: артисты, альбомы и треки, независимо от Audiobookshelf и подкастов.
- Умный поиск KumaFlow Brain (если подключён): голосовые и текстовые запросы, исправление ошибок распознавания, алиасы, треки/альбомы/станции.
- Компактная шапка с быстрыми действиями и уведомлениями, без широких баннеров.

**🌊 Моя волна и рекомендации**

- Локальный ML: жанры, эпохи, занятия, настроение, «Боевое», время суток, vibe-фильтрация по BPM/energy/danceability.
- С Brain: `POST /api/wave/continue`, общие настройки волны, синхронизация очереди между устройствами.
- **Продолжить на другом устройстве:** стабильный слот устройства, публикация очереди на play/pause/seek/reorder и heartbeat каждые 15 секунд (`POST /api/wave/publish`).
- Карточка «Продолжить с …» в hero берёт самый свежий чужой слот (`GET /api/wave/resume`), открывает трек с `position_sec`; пауза остаётся паузой, устаревший слот (TTL 10 минут) не запускается автоматически.
- Имена устройств приходят из веба мозга (`/api/me/devices`); работает между телефоном и ПК в обе стороны при одном `user_id` и подключённом мозге.
- Пилюли «занятие / характер / настроение / язык» всегда отправляются на Brain, включая явный сброс; сохранение дожидается ответа перед генерацией.
- Переключатель «Применить после текущего трека» — новые настройки вступают в силу после естественного окончания трека.
- Один запрос волны в полёте: параллельные вызовы схлопываются, сервер не получает несколько пересчётов подряд.
- Общий предохранитель на ответ `429`: `Retry-After` или экспоненциальная пауза 4–60 секунд, буфер событий не теряется.
- Забаненный артист сразу вырезается из очереди, текущий трек и всё до него не трогаются.
- Офлайн-волна: взвешенная выборка, сильный штраф за недавнее, скип-штраф, discovery-бонус для хвоста, ограничение на артиста и жанры, энергия под время суток.
- Микс по треку и волна по артисту работают без Brain: локальный fallback по артисту/жанру/вайбу, таймаут запроса 12 секунд, похожие треки и артисты добираются локально.
- AI-микс, daily-микс, умный Auto-DJ, «Открытия недели» в разделе «Миксы».
- **Фон волны на выбор:** KumaWave V1 (статика), V2 (Canvas-блобы), V3 (живой фрагментный шейдер) — Настройки → Оформление.
- Спиннер генерации, пауза вместо рестарта, счётчик треков в волне.
- Персональная настройка эпохи и глубины рекомендаций (overlay на экране KumaFlow Brain).

**🧠 KumaFlow Brain (опционально)**

- Автосинхронизация вкусов и событий: `play`, `complete`, `replay`, `abandon`, `seek_back`, `like`, `dislike`, а также `star`/`unstar` через `LibraryProvider`.
- Профиль вкуса и список любимых артистов.
- Подписки на артистов колокольчиком → системное уведомление и страница «Новинки»; Brain группирует новинки по альбомам.
- Проверка новинок каждые 15 минут в foreground и каждые 30 минут через WorkManager, с дедупликацией уведомлений.
- Докачка новинок подписанных артистов в офлайн-кеш: переключатель и режим «только по Wi-Fi».
- Серверные тяжёлые функции (recall, ranker, warm batches) включаются на стороне Brain и не требуют обновления клиента — клиент просто получает более точную волну.

**📝 Тексты песен**

- LRC с караоке-подсветкой, построчные и пословные, формат NetEase, подтяжка из LRCLIB.
- Полноэкранный режим с синхронной прокруткой.

**📴 Офлайн**

- Кеширование треков, очередь докачки, индикатор прогресса синхронизации.
- Прогресс скачивания в шторке уведомлений, сохранение очереди и докачка после перезапуска приложения.
- Офлайн-докачка новинок подписанных артистов.

**📡 Трансляции**

- Chromecast, DLNA/UPnP (включая gapless-prefetch), пульт десктопного плеера, Android Auto.

**🎧 Аудио**

- Эквалайзер, кроссфейд по BPM, gapless-очередь окном до 200 треков, sleep-таймер с fade-out.
- Скробблинг ListenBrainz.

**🎨 Интерфейс**

- Светлая и тёмная темы, адаптивная вёрстка для телефонов и планшетов.
- Компактные уведомления, упрощённая шапка, живые фоны KumaWave, единая тема тостов.

### 🚀 Установка

Готовые сборки — только во вкладке [**Releases**](https://github.com/mrSaT13/KumaFlow_mobile/releases) (APK в git не коммитятся).

- **Android:** `KumaFlow Mobile X.Y.Z.apk` → установить, разрешить «неизвестные источники».
- **Windows и Linux:** сборки также публикуются в Releases.
- **Проверка обновлений:** Настройки → О программе; клиент ищет релизы по тегам `v3.7.x` в этом репозитории.

### 🎯 Быстрый старт

```
1. Сервер: URL http://твой-сервер:4533 + логин/пароль Navidrome
   (для Navidrome 0.65+ можно войти по API key)
2. (Опционально) Brain: Настройки → KumaFlow Brain → URL + Token + user_id
3. Лайкни 5–10 треков → «Моя волна» на главной → Play
4. Подписка на артиста: колокольчик на странице артиста → новинки придут уведомлением
```

### 📸 Скриншоты

Скриншоты и демонстрация — в описании релизов и на [kumaflow.app](https://kumaflow.app/).

### 🛠️ Разработка

**Требования:** Flutter 3.44+ · JDK 17+ (собрано на JDK 21) · Android SDK 36 для Android-сборки.
Для Windows нужен Visual Studio 2022 с рабочей нагрузкой «Desktop development with C++», для Linux — `clang`, `ninja` и GTK 3.

```bash
git clone https://github.com/mrSaT13/KumaFlow_mobile.git
cd KumaFlow_mobile
flutter pub get
flutter analyze     # сейчас выдаёт несколько warning'ов — это не ошибки сборки
flutter test
flutter build apk --release      # Android
flutter build windows --release  # Windows
flutter build linux --release    # Linux
```

Подпись релиза: `android/key.properties` и `release.jks` (локально, в git не идут; шаблон — `android/key.properties.example`).

Структура (коротко): `lib/screens/` — экраны, `lib/widgets/` — hero-карточки и волна V1/V2/V3, `lib/providers/` — состояние, `lib/services/` — Subsonic, офлайн, ML, Brain и тексты (клиент Brain — `lib/services/kumaflow_brain/`), `shaders/vibe_wave.frag` — V3-шейдер, `lib/l10n/` — 27 языков.

Вклад приветствуется: Fork → ветка `feature/...` → commit → Push → Pull Request.

---

## 🇬🇧 About

**KumaFlow Mobile** is a cross-platform client for self-hosted music: **Subsonic / Navidrome / Airsonic / OpenSubsonic** servers, plus **Jellyfin**, **Audiobookshelf** (audiobooks), local files, server radio and podcasts. It works fully offline and can optionally connect to **KumaFlow Brain** for smarter recommendations.

### ✨ Features

**Servers and sources**

- Subsonic / Navidrome / Airsonic / OpenSubsonic as the primary source.
- **Navidrome 0.65+** — API key login (`apiKeyAuthentication`) without a password; the username comes from `tokenInfo`. Regular username/password auth is still supported.
- **Multiple server addresses** — primary and backups, active-server switching, migration of the old LAN URL.
- Jellyfin (separate client), Audiobookshelf (audiobooks with chapters and resume), local files, server radio and podcasts.

**Search and navigation**

- Full-library search for artists, albums and tracks, independent of Audiobookshelf and podcasts.
- KumaFlow Brain smart search (optional): voice and text queries, ASR correction, aliases, tracks/albums/stations.
- Compact header with quick actions and notifications.

**My Wave and recommendations**

- Local ML: genres, eras, activities, mood, time of day, BPM/energy/danceability vibe filtering.
- With Brain: `POST /api/wave/continue`, shared wave settings and queue sync between devices.
- **Continue on another device:** a stable device slot, queue publishing on play/pause/seek/reorder plus a heartbeat every 15 seconds (`POST /api/wave/publish`).
- The "Continue from …" hero card picks the freshest other slot (`GET /api/wave/resume`) and opens the track at `position_sec`; a paused track stays paused, and an expired slot (10-minute TTL) is never auto-played.
- Device names come from the brain web UI (`/api/me/devices`); it works between phone and PC in both directions with the same `user_id` and a connected brain.
- Mood/activity/character/language pills are always sent to Brain, including an explicit reset; saving waits for the response before generating the wave.
- "Apply after current track" switch — new settings take effect after the current track ends.
- Single wave request in flight; parallel calls collapse into the latest one.
- Shared `429` gate: `Retry-After` or exponential backoff 4–60 s; buffered events are not lost.
- A banned artist is removed from the current queue immediately; the current track and everything before it stay.
- Offline wave: weighted sampling, strong recency penalty, skip penalty, discovery bonus, per-artist/genre caps, time-of-day energy.
- Track mix and artist wave work without Brain via local artist/genre/vibe fallback; 12 s timeout; similar tracks and artists are added locally.
- AI mix, daily mix, smart Auto-DJ, weekly discoveries in Mixes.
- **Wave background:** KumaWave V1 (static), V2 (Canvas blobs), V3 (live fragment shader) — Settings → Appearance.
- Generation spinner, pause instead of restart, track counter.
- Per-user era/depth tuning on the KumaFlow Brain screen.

**KumaFlow Brain (optional)**

- Automatic taste and event sync: `play`, `complete`, `replay`, `abandon`, `seek_back`, `like`, `dislike`, plus `star`/`unstar` via `LibraryProvider`.
- Taste profile and favorite artists.
- Artist subscriptions via the bell → system notification and a "New releases" page; Brain groups releases by album.
- New-release checks every 15 minutes in the foreground and every 30 minutes via WorkManager, with notification deduplication.
- Offline download of new releases from subscribed artists (toggle, Wi-Fi only).
- Server-side heavy features (recall, ranker, warm batches) are enabled in Brain and require no client update — the client simply receives a better wave.

**Lyrics**

- LRC karaoke highlighting, line-by-line and word-by-word, NetEase format, LRCLIB fallback, fullscreen mode.

**Offline**

- Track caching, download queue, sync progress indicator.
- Download progress in the notification shade, queue persistence and resume after the app is killed.
- Offline download of new releases.

**Casting**

- Chromecast, DLNA/UPnP (with gapless prefetch), desktop player remote, Android Auto.

**Audio**

- Equalizer, BPM crossfade, gapless queue window up to 200 tracks, sleep timer with fade-out, ListenBrainz scrobbling.

**Interface**

- Light and dark themes, responsive layout for phones and tablets.
- Compact notifications, simplified header, live KumaWave backgrounds, themed toasts.

### 🚀 Installation

Prebuilt packages are published only in [**Releases**](https://github.com/mrSaT13/KumaFlow_mobile/releases) (APKs are not committed).

- **Android:** install `KumaFlow Mobile X.Y.Z.apk` and allow "unknown sources".
- **Windows and Linux:** builds are published in Releases as well.
- **Updates:** Settings → About; the client looks for `v3.7.x` tags in this repository.

### 🎯 Quick start

```
1. Server: http://your-server:4533 + Navidrome username/password
   (Navidrome 0.65+ also supports API key login)
2. (Optional) Brain: Settings → KumaFlow Brain → URL + token + user_id
3. Like 5–10 tracks → "My Wave" on the home screen → Play
4. Artist subscription: tap the bell on an artist page → new releases arrive as notifications
```

### 🛠 Development

**Requirements:** Flutter 3.44+ · JDK 17+ (built with JDK 21) · Android SDK 36 for Android builds.
Windows builds need Visual Studio 2022 with the "Desktop development with C++" workload; Linux builds need `clang`, `ninja` and GTK 3.

```bash
git clone https://github.com/mrSaT13/KumaFlow_mobile.git
cd KumaFlow_mobile
flutter pub get
flutter analyze     # currently reports a few warnings — they are not build errors
flutter test
flutter build apk --release      # Android
flutter build windows --release  # Windows
flutter build linux --release    # Linux
```

Release signing: `android/key.properties` and `release.jks` (local only, never committed; template — `android/key.properties.example`).

Structure: `lib/screens/` — screens, `lib/widgets/` — hero cards and wave V1/V2/V3, `lib/providers/` — state, `lib/services/` — Subsonic, offline, ML, Brain and lyrics (Brain client — `lib/services/kumaflow_brain/`), `shaders/vibe_wave.frag` — V3 shader, `lib/l10n/` — 27 languages.

Contributions are welcome: Fork → `feature/...` branch → commit → Push → Pull Request.

---

## 📄 Лицензия / License

CC BY-NC-SA 4.0 — некоммерческое использование / non-commercial use only. См. [LICENSE](LICENSE).
