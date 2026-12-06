# AniTube Architecture

AniTube is a cross-platform Flutter application (Windows desktop & Android mobile) structured around a layered architecture: **UI Screens & Widgets** → **Provider State Management** → **Core Services & Scrapers** → **Local Storage & Networking**.

---

## 1. State Management (`lib/providers/` & `lib/main.dart`)

Application state is wired at startup via `MultiProvider` in [`lib/main.dart`](../lib/main.dart) and backed by `StorageService` (`SharedPreferences` + durable JSON snapshots):

| Provider | Responsibility |
| --- | --- |
| `SettingsProvider` | Theme mode, font scale, NSFW toggle, DNS-over-HTTPS (`1.1.1.1`) flag, sync profile state, and OAuth/Appwrite session helpers. |
| `BookmarkProvider` | Bookmarks across Anime, Live Action, Manga, and Light Novels with non-destructive cloud/local merge. |
| `HistoryProvider` | Watch history (`WatchHistoryItem`, 94% completion threshold) and Read history (`ReadHistoryItem`) with deletion tombstones for sync. |
| `DownloadProvider` | Offline episode/chapter download queue and progress tracking via `DownloadService`. |
| `AnimeProvider` | Home catalog feeds, trending/seasonal lists, and NSFW filtering via `AniListService`. |
| `PlayerProvider` | Stream resolution, automatic fallback across `HiAnimeScraper`, `GogoScraper`, `AnimeggScraper`, and Beta Cno, plus `AniListService` metadata/voice actors and `HlsProxyService` wrapping. |

---

## 2. DNS-over-HTTPS (`DohHttpClient`)

[`lib/core/services/doh_http_client.dart`](../lib/core/services/doh_http_client.dart) extends `http.BaseClient` to bypass ISP DNS blocks without breaking HTTPS certificate validation:

- **TLS SNI Preservation:** Overrides `HttpClient.connectionFactory` so `Socket.startConnect` connects to the resolved IPv4 address while `HttpClient` retains the original `Uri.host` for TLS SNI handshake and certificate verification.
- **1.1.1.1 Resolution & Caching:** Queries `https://1.1.1.1/dns-query` (with fallback to `https://cloudflare-dns.com/dns-query`), deduplicates in-flight lookups, and caches A records with TTL.
- **System DNS Fallback:** Automatically falls back to standard `Socket.startConnect(uri.host, port)` / direct `IOClient` when DoH is disabled, when the host is an IP literal, or when DoH resolution/socket connection fails.

---

## 3. Loopback HLS Relay (`HlsProxyService`)

[`lib/core/services/hls_proxy_service.dart`](../lib/core/services/hls_proxy_service.dart) runs an on-demand `HttpServer` bound to `InternetAddress.loopbackIPv4` so native players (`fvp`/`libmdk` on Windows, `ExoPlayer` on Android) can play non-standard CDN streams:

- **Header Forwarding:** Registers per-stream session headers (`Referer`, `Origin`, `Cookie`) and attaches them to every nested sub-playlist and media segment request.
- **Disguised Segment Unmasking:** Rewrites disguised image/query segment URLs (`.png`, `.jpg`, `.jpeg`, `.webp`, `.gif`, `.bmp`, `.ico`, `.html`, `/_stream?...`) to `.ts`, strips any fake image header bytes preceding the MPEG-TS `0x47` sync byte, and serves them with `Content-Type: video/mp2t`.

---

## 4. Cross-Source Manga Deduplication (`MangaDeduplicator`)

[`lib/core/utils/manga_deduplicator.dart`](../lib/core/utils/manga_deduplicator.dart) unifies search and browse results from MangaDex, MangaKatana, MangaBall, Comix, MGeko, XComic, and AniList:

- **Title & Romaji Normalization:** `cleanDisplayTitle` strips bracketed/parenthetical edition tags (`(Official)`, `[Digital]`), folds diacritics, removes crossover `x` markers and punctuation, and normalizes romaji long-vowel digraphs (`ou` / `oo` → `o`, `uu` → `u`).
- **Alias Clustering & Merging:** `mergeAndDedupe` groups entries sharing an AniList ID, MAL ID, or normalized `aliasKeysFor` key (requiring author compatibility for short titles `< 6` chars), then merges them into a single `MangaSummary` retaining the highest-priority metadata, largest chapter count, cleanest cover, and all matched `sourceIds` / `sourceUrls`.

---

## 5. Fail-Closed Author Search Verification

When navigating to an author's bibliography (`AuthorWorksScreen` in [`lib/ui/screens/author_works_screen.dart`](../lib/ui/screens/author_works_screen.dart)) or querying author endpoints across `MangaBallService`, `MangaKatanaService`, and `XComicService`:

- Results are verified using `MangaDeduplicator.authorMatchesQuery(query, candidates)`, which normalizes spacing/casing/Unicode tokens (e.g., `"StanLee"` vs `"Stan Lee"`).
- Entries whose author metadata does not match the queried author—or HTML redirects/headings that fail verification—are **rejected (fail-closed)** rather than returning unrelated catalog items.

---

## 6. Offline Widget & Unit Test Suite (`test/`)

The `test/` directory provides an offline-first test suite powered by `flutter_test` and `http/testing.dart` (`MockClient`) with zero live network dependencies:

- `test/widget_test.dart`: Core models, sync tombstones, `HlsProxyService` unmasking, `AppwriteSyncService` REST flows, `LiveActionService` / `EpubReaderService` / `UnifiedNovelService` parsers, and multi-source `MangaDetailScreen` / `MangaScreen` widget tests.
- `test/anime_cno_and_search_test.dart`: Beta Cno fallback and unified Anime + Live Action search tests.
- `test/manga_merge_and_cast_test.dart`: Cross-source manga deduplication, single-source isolation, MangaDex, and cast/author tests.
- `test/portrait_ui_test.dart`: Android portrait / responsive layout tests.
- `test/stream_test.dart` & `test/subtitle_test.dart`: Stream extraction and multi-provider subtitle parsing tests.
