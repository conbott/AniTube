# AniTube

A cross-platform **Windows & Android** Flutter media client for Anime, Live Action, Manga, and Light Novels—built with a responsive portrait/desktop UI, local-first storage, and optional cloud/tracker sync.

---

## Key Features

- **Cross-Platform Portrait & Desktop UI:** Adaptive layouts for Windows desktop (`fvp`/`libmdk` hardware-accelerated playback) and Android portrait mobile (`ExoPlayer` / `AMediaCodec`).
- **Anime:** Multi-source streaming with automatic **Beta Cno** fallback, episode thumbnails, external multi-provider subtitles, and **AniList** metadata & voice actor cast details.
- **Live Action:** Movies & TV series with IMDb/TMDB ratings, cast details, season relations, and loopback HLS proxy support for non-standard CDN streams.
- **Unified Search:** Single search experience spanning **Anime + Live Action** with relevance filtering and category separation.
- **Manga & Light Novels:**
  - **MangaDex API** + multi-source aggregation (MangaKatana, MangaBall, Comix, MGeko, XComic) and EPUB/inline-illustration novel reader.
  - Built-in **1.1.1.1 DNS over HTTPS** (`DohHttpClient`) with TLS SNI preservation and **one-tap recovery** for ISP-blocked domains.
  - **Cross-source deduplication** (`MangaDeduplicator`) with romaji/diacritic normalization and chapter-gap merging.
  - **Verified author works** using fail-closed author matching so unrelated titles never leak into an author's bibliography.
- **Optional Sync & Backup:** Local-first storage with optional **AniList**, **MyAnimeList (MAL)**, **Google Drive (`appDataFolder`)**, **Appwrite**, or local sync-folder backup.

---

## Prerequisites

- [Flutter SDK](https://docs.flutter.dev/get-started/install) (Dart SDK `^3.11.5`)
- **Windows:** Visual Studio with **Desktop development with C++** workload **and** **C++ ATL for latest build tools** (`Microsoft.VisualStudio.Component.VC.ATL`)
- **Android:** Android SDK & Java / Gradle toolchain

---

## Environment Setup (`.env`)

All external OAuth / API keys are **optional**—AniTube runs out of the box without them. To enable optional sync or SubDL subtitles:

1. Copy `.env.example` to `.env`:
   ```bash
   cp .env.example .env
   ```
2. Fill in only the keys you need (never commit `.env` or `google_oauth.json`).

> **Security note:** `GOOGLE_CLIENT_SECRET` in `lib/core/services/google_oauth_helper.dart` is strictly optional for non-confidential Google Desktop ("Installed") OAuth clients (which use PKCE) and must **never** hold a confidential Web or server client secret.

---

## Running Locally

### Windows
```bash
flutter run -d windows --dart-define-from-file=.env
```
*(Or omit `--dart-define-from-file=.env` to run with default/no OAuth keys.)*

### Android
```bash
flutter run -d android --dart-define-from-file=.env
```

---

## Release Builds

### Android (Split-per-ABI APK)
```bash
flutter build apk --release --split-per-abi --dart-define-from-file=.env
```

### Windows
```bash
flutter build windows --release --dart-define-from-file=.env
```

---

## Running Offline Tests

All unit and widget tests run completely offline using mocked HTTP clients:

```bash
flutter test
```

---

## Documentation

- [Architecture Overview](docs/ARCHITECTURE.md)
- [Privacy Policy](PRIVACY.md)
