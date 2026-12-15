import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:anitube/core/models/manga.dart';
import 'package:anitube/core/services/anilist_service.dart';
import 'package:anitube/core/services/archive_org_service.dart';
import 'package:anitube/core/services/download_service.dart';
import 'package:anitube/core/services/novel_service.dart';
import 'package:anitube/core/services/storage_service.dart';
import 'package:anitube/core/services/torrent_rss_service.dart';
import 'package:anitube/providers/anime_provider.dart';
import 'package:anitube/providers/bookmark_provider.dart';
import 'package:anitube/providers/download_provider.dart';
import 'package:anitube/providers/history_provider.dart';
import 'package:anitube/providers/settings_provider.dart';
import 'package:anitube/ui/screens/library_screen.dart';
import 'package:anitube/ui/screens/movies_screen.dart';
import 'package:anitube/ui/screens/novel_reader_screen.dart';
import 'package:anitube/ui/screens/settings_screen.dart';
import 'package:anitube/ui/widgets/magnet_handoff_dialog.dart';

Uint8List _buildMinimalValidEpub({
  String chapterTitle = 'Chapter 1: Offline Beginning',
  String bodyText = 'Saved cleanly for offline reading.',
}) {
  final archive = Archive()
    ..addFile(ArchiveFile.string(
      'META-INF/container.xml',
      '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
          '<rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>',
    ))
    ..addFile(ArchiveFile.string(
      'content.opf',
      '<package xmlns="http://www.idpf.org/2007/opf">'
          '<manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>'
          '<spine><itemref idref="c1"/></spine></package>',
    ))
    ..addFile(ArchiveFile.string(
      'ch1.xhtml',
      '<html><body><h1>$chapterTitle</h1><p>$bodyText</p></body></html>',
    ));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ArchiveOrgService Texts & Movies Tests', () {
    test('texts search & metadata skip access-restricted-item and private files while building EPUB & torrent URLs',
        () async {
      int metaCalls = 0;
      final client = MockClient((req) async {
        final uri = req.url;
        if (uri.path.contains('advancedsearch.php')) {
          return http.Response(
            jsonEncode({
              'response': {
                'docs': [
                  {
                    'identifier': 'restricted_borrow_book',
                    'title': 'Restricted Borrow Item',
                    'mediatype': 'texts',
                    'access-restricted-item': 'true',
                  },
                  {
                    'identifier': 'open_classic_ln_01',
                    'title': 'Classic Light Novel Collection',
                    'creator': ['Archive Author'],
                    'mediatype': 'texts',
                    'date': '2023-05-01',
                    'downloads': 5400,
                  },
                ],
              },
            }),
            200,
          );
        }
        if (uri.path.contains('/metadata/restricted_borrow_book')) {
          return http.Response(
            jsonEncode({
              'metadata': {
                'identifier': 'restricted_borrow_book',
                'title': 'Restricted Borrow Item',
                'access-restricted-item': 'true',
              },
              'files': [
                {'name': 'locked.epub', 'format': 'EPUB'},
              ],
            }),
            200,
          );
        }
        if (uri.path.contains('/metadata/open_classic_ln_01')) {
          metaCalls++;
          return http.Response(
            jsonEncode({
              'metadata': {
                'identifier': 'open_classic_ln_01',
                'title': 'Classic Light Novel Collection',
                'creator': 'Archive Author',
                'date': '2023-05-01',
              },
              'files': [
                {
                  'name': 'secret_draft.epub',
                  'format': 'EPUB',
                  'private': 'true',
                  'size': '1000',
                },
                {
                  'name': 'Volume 2 - Second Arc.epub',
                  'format': 'EPUB',
                  'size': '245000',
                },
                {
                  'name': 'Volume 1 - First Arc.epub',
                  'format': 'EPUB',
                  'size': '210000',
                },
                {
                  'name': 'open_classic_ln_01_archive.torrent',
                  'format': 'BitTorrent',
                  'size': '14000',
                },
              ],
            }),
            200,
          );
        }
        return http.Response('Not found', 404);
      });

      final service = ArchiveOrgService(
        client: client,
        retryDelay: Duration.zero,
      );

      final searchHits = await service.searchTexts('Classic Light Novel');
      expect(searchHits.length, equals(1));
      expect(searchHits.first.identifier, equals('open_classic_ln_01'));
      expect(
        searchHits.first.coverUrl,
        equals('https://archive.org/services/img/open_classic_ln_01'),
      );

      final restrictedDetail =
          await service.getTextItemFiles('restricted_borrow_book');
      expect(restrictedDetail, isNull);

      final detail = await service.getTextItemFiles('open_classic_ln_01');
      expect(detail, isNotNull);
      expect(detail!.epubFiles.length, equals(2));
      expect(detail.epubFiles[0].name, equals('Volume 1 - First Arc.epub'));
      expect(
        detail.epubFiles[0].url,
        equals(
          'https://archive.org/download/open_classic_ln_01/Volume%201%20-%20First%20Arc.epub',
        ),
      );
      expect(detail.epubFiles[1].name, equals('Volume 2 - Second Arc.epub'));
      expect(
        detail.primaryTorrentUrl,
        equals(
          'https://archive.org/download/open_classic_ln_01/open_classic_ln_01_archive.torrent',
        ),
      );

      // Cached second call should not hit HTTP again
      await service.getTextItemFiles('open_classic_ln_01');
      expect(metaCalls, equals(1));
    });

    test('strips raw HTML tags from Archive.org descriptions and prefers clean primary synopsis on merge',
        () async {
      final rawHtmlDesc =
          '<div><p>Uploader note: <b>Rare</b> &amp; open edition!<br />Second line.</p></div>';
      expect(
        ArchiveOrgService.cleanDescriptionText(rawHtmlDesc),
        equals('Uploader note: Rare & open edition!\nSecond line.'),
      );

      final client = MockClient((req) async {
        final u = req.url.toString();
        if (u.contains('bunkobon.moe/api/series') && u.contains('lang=en')) {
          return http.Response(
            jsonEncode({
              'id': 501,
              'description': 'Clean official synopsis from Bunkobon.',
              'staff': [
                {'name': 'Nisio Isin'},
              ],
              'books': [
                {'id': 201, 'title': 'Zaregoto Volume 1'},
              ],
            }),
            200,
          );
        }
        if (u.contains('bunkobon.moe/api/series') && u.contains('lang=ut')) {
          return http.Response(jsonEncode({'books': []}), 200);
        }
        if (u.contains('archive.org/advancedsearch.php')) {
          return http.Response(
            jsonEncode({
              'response': {
                'docs': [
                  {
                    'identifier': 'zaregoto_arch_v2',
                    'title': 'Zaregoto',
                    'creator': ['nisio isin'],
                    'description': rawHtmlDesc,
                    'mediatype': 'texts',
                  },
                ],
              },
            }),
            200,
          );
        }
        if (u.contains('archive.org/metadata/zaregoto_arch_v2')) {
          return http.Response(
            jsonEncode({
              'metadata': {
                'identifier': 'zaregoto_arch_v2',
                'title': 'Zaregoto',
                'creator': ['Nisio Isin', 'nisio isin'],
                'description': rawHtmlDesc,
              },
              'files': [
                {'name': 'Zaregoto Volume 2.epub', 'format': 'EPUB'},
              ],
            }),
            200,
          );
        }
        return http.Response('', 404);
      });

      final novelSvc = UnifiedNovelService(client: client);
      final detail = await novelSvc.getNovelDetail(
        const MangaSummary(
          id: 'bk_501_en',
          title: 'Zaregoto',
          url: 'https://bunkobon.moe/series/501/en',
          coverImage: '',
          source: 'novel',
          type: 'novel',
          authors: ['Nisio Isin'],
        ),
      );
      expect(detail.description, equals('Clean official synopsis from Bunkobon.'));
      expect(detail.authors, equals(['Nisio Isin']));
      expect(detail.volumes.length, equals(2));

      // Fallback when only Archive.org supplies description still has HTML stripped
      final archiveOnlyDetail = await novelSvc.getNovelDetail(
        const MangaSummary(
          id: 'ia_zaregoto_arch_v2',
          title: 'Zaregoto',
          url: 'https://archive.org/details/zaregoto_arch_v2',
          coverImage: '',
          source: 'novel',
          type: 'novel',
        ),
      );
      expect(
        archiveOnlyDetail.description,
        equals('Uploader note: Rare & open edition!\nSecond line.'),
      );
    });

    test('movies detail prefers .mp4, skips _thumb/sample/trailer & clips <300s, and sorts multi-episode files naturally',
        () async {
      int attempts = 0;
      final client = MockClient((req) async {
        if (req.url.path.contains('/metadata/retro_mecha_ova')) {
          attempts++;
          if (attempts == 1) {
            return http.Response('Busy', 503);
          }
          return http.Response(
            jsonEncode({
              'metadata': {
                'identifier': 'retro_mecha_ova',
                'title': 'Retro Mecha OVA',
                'year': '1988',
                'subject': ['Animation', 'Classic Anime'],
              },
              'files': [
                {
                  'name': 'retro_mecha_ep10.mp4',
                  'format': 'MPEG4',
                  'length': '1420.5',
                },
                {
                  'name': 'retro_mecha_ep02.mp4',
                  'format': 'h.264',
                  'length': '24:05',
                },
                {
                  'name': 'retro_mecha_ep02_512kb.mp4',
                  'format': '512Kb MPEG4',
                  'length': '1445',
                },
                {
                  'name': 'retro_mecha_ep01.mp4',
                  'format': 'MPEG4',
                  'length': '1400',
                },
                {
                  'name': 'retro_mecha_ep01.ogv',
                  'format': 'Ogg Video',
                  'length': '1400',
                },
                {
                  'name': 'retro_mecha_trailer.mp4',
                  'format': 'MPEG4',
                  'length': '420',
                },
                {
                  'name': 'retro_mecha_ep01_thumb.mp4',
                  'format': 'MPEG4',
                  'length': '400',
                },
                {
                  'name': 'short_bumper.mp4',
                  'format': 'MPEG4',
                  'length': '180',
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      final service = ArchiveOrgService(
        client: client,
        retryDelay: Duration.zero,
      );
      final detail = await service.getVideoDetail('retro_mecha_ova');
      expect(attempts, equals(2));
      expect(detail, isNotNull);
      expect(
        detail!.videoFiles.map((f) => f.name).toList(),
        equals([
          'retro_mecha_ep01.mp4',
          'retro_mecha_ep02.mp4',
          'retro_mecha_ep10.mp4',
        ]),
      );
    });
  });

  group('Sway Translations Adapter & Deduplicated Volume Merging Tests', () {
    test('rewrites Google Drive view links and confirms virus-scan HTML warning before unzipping EPUB',
        () async {
      expect(
        UnifiedNovelService.resolveGoogleDriveDirectUrl(
          'https://drive.google.com/file/d/1AbCdEfGhIjKlMnOpQrStUvWxYz/view?usp=sharing',
        ),
        equals('https://drive.google.com/uc?export=download&id=1AbCdEfGhIjKlMnOpQrStUvWxYz'),
      );

      final validEpub = _buildMinimalValidEpub(
        chapterTitle: 'Sway Vol 4 Prologue',
        bodyText: 'Downloaded through virus scan confirm form.',
      );

      final client = MockClient((req) async {
        if (req.url.host == 'drive.google.com' && req.url.path == '/uc') {
          return http.Response(
            '<html><body><form id="download-form" action="https://drive.usercontent.google.com/download" method="get">'
            '<input type="hidden" name="id" value="FILE_123"/>'
            '<input type="hidden" name="export" value="download"/>'
            '<input type="hidden" name="confirm" value="t"/>'
            '<input type="hidden" name="uuid" value="uuid-999"/>'
            '</form></body></html>',
            200,
            headers: {
              'content-type': 'text/html; charset=utf-8',
              'set-cookie': 'NID=abc123; Path=/; HttpOnly',
            },
          );
        }
        if (req.url.host == 'drive.usercontent.google.com' &&
            req.url.queryParameters['confirm'] == 't' &&
            req.url.queryParameters['uuid'] == 'uuid-999') {
          return http.Response.bytes(validEpub, 200);
        }
        return http.Response('Bad request', 404);
      });

      final service = UnifiedNovelService(client: client);
      final chapters = await service.loadVolumeChapters(
        const NovelVolume(
          id: 'sway_v4',
          title: 'Volume 4',
          volumeNumber: 4,
          sourceName: 'sway',
          sourceBadge: 'Fan Translation • Sway',
          readerType: 'sway_epub',
          epubUrl: 'https://drive.google.com/file/d/FILE_123/view?usp=drive_link',
        ),
      );
      expect(chapters.length, equals(1));
      expect(chapters.first.title, equals('Sway Vol 4 Prologue'));
      expect(
        chapters.first.paragraphs,
        contains('Downloaded through virus scan confirm form.'),
      );
    });

    test('parses WP REST JSON, preserves external MEGA/PDF fallbacks, and deduplicates Official Vols 1-3 + Sway Vols 4-9 into 9 volumes',
        () async {
      final wpPages = [
        {
          'id': 88,
          'link': 'https://swaytranslations.wordpress.com/test-series/',
          'title': {'rendered': 'The Eminence in Archival'},
          'content': {
            'rendered': '''
              <p>Fan translated volumes:</p>
              <ul>
                <li><a href="https://drive.google.com/file/d/G_V1/view">Volume 1 EPUB</a></li>
                <li><a href="https://drive.google.com/file/d/G_V2/view">Volume 2 EPUB</a></li>
                <li><a href="https://drive.google.com/file/d/G_V3/view">Volume 3 EPUB</a></li>
                <li><a href="https://drive.google.com/file/d/G_V4/view">Volume 4 EPUB</a></li>
                <li><a href="https://cdn.example.org/files/vol5.epub">Volume 5 EPUB</a></li>
                <li><a href="https://drive.google.com/file/d/G_V6/view">Volume 6</a></li>
                <li><a href="https://drive.google.com/file/d/G_V7/view">Volume 7</a></li>
                <li><a href="https://mega.nz/file/abc#key">Volume 8 MEGA</a></li>
                <li><a href="https://cdn.example.org/files/vol9.pdf">Volume 9 (PDF)</a></li>
              </ul>
            ''',
          },
        },
      ];

      final bunkobonEn = {
        'id': 777,
        'mal_id': 9991,
        'books': [
          {'id': 101, 'title': 'The Eminence in Archival Volume 1', 'c_release_date': '20200101'},
          {'id': 102, 'title': 'The Eminence in Archival Volume 2', 'c_release_date': '20200601'},
          {'id': 103, 'title': 'The Eminence in Archival Volume 3', 'c_release_date': '20210101'},
        ],
      };

      final client = MockClient((req) async {
        final u = req.url.toString();
        if (u.contains('public-api.wordpress.com')) {
          return http.Response(jsonEncode(wpPages), 200);
        }
        if (u.contains('bunkobon.moe/api/series') && u.contains('lang=en')) {
          return http.Response(jsonEncode(bunkobonEn), 200);
        }
        if (u.contains('bunkobon.moe/api/series') && u.contains('lang=ut')) {
          return http.Response(jsonEncode({'books': []}), 200);
        }
        if (u.contains('archive.org/advancedsearch.php')) {
          return http.Response(jsonEncode({'response': {'docs': []}}), 200);
        }
        return http.Response('', 404);
      });

      final service = UnifiedNovelService(client: client);
      final detail = await service.getNovelDetail(
        const MangaSummary(
          id: 'bk_777_en',
          title: 'The Eminence in Archival',
          url: 'https://bunkobon.moe/series/777/en',
          coverImage: '',
          source: 'novel',
          type: 'novel',
        ),
      );

      expect(detail.volumes.length, equals(9));
      final byVol = {
        for (final v in detail.volumes) v.volumeNumber!.round(): v,
      };
      expect(byVol.keys.toSet(), equals({1, 2, 3, 4, 5, 6, 7, 8, 9}));
      // Official Vols 1-3 preserved
      expect(byVol[1]!.sourceBadge, equals('Bunkobon • Official'));
      expect(byVol[2]!.sourceBadge, equals('Bunkobon • Official'));
      expect(byVol[3]!.sourceBadge, equals('Bunkobon • Official'));
      // Sway Vols 4-9 added with Fan Translation badge & external fallbacks for MEGA/PDF
      expect(byVol[4]!.sourceBadge, equals('Fan Translation • Sway'));
      expect(byVol[4]!.isEpubBacked, isTrue);
      expect(
        byVol[4]!.epubUrl,
        equals('https://drive.google.com/uc?export=download&id=G_V4'),
      );
      expect(byVol[5]!.isEpubBacked, isTrue);
      expect(byVol[8]!.hasExternalFallback, isTrue);
      expect(byVol[8]!.downloadHostLabel, equals('MEGA'));
      expect(byVol[9]!.hasExternalFallback, isTrue);
      expect(byVol[9]!.isPdfOnly, isTrue);
    });
  });

  group('Direct Offline EPUB Save / Load / Delete Lifecycle Tests', () {
    testWidgets('downloads EPUB to local storage, reads it offline in NovelReaderScreen, and deletes from LibraryScreen',
        (tester) async {
      late Directory tempDir;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('anitube_epub_test_');
      });
      addTearDown(() async {
        await tester.runAsync(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });
      });

      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final epubBytes = _buildMinimalValidEpub(
        chapterTitle: 'Offline Chapter Alpha',
        bodyText: 'Zero internet needed once saved.',
      );

      final dlClient = MockClient((req) async {
        return http.Response.bytes(epubBytes, 200);
      });
      final dlService = DownloadService(
        client: dlClient,
        epubDirOverride: () async => tempDir,
      );
      final dlProv = DownloadProvider(storage, dlService);

      const series = MangaSummary(
        id: 'sway_88',
        title: 'Zaregoto: <Special>?',
        url: 'https://example.org/series',
        coverImage: '',
        source: 'novel',
        type: 'novel',
      );
      const vol = NovelVolume(
        id: 'sway_offline_v1',
        title: '1. The Kubikiri Cycle',
        volumeNumber: 1,
        sourceName: 'sway',
        sourceBadge: 'Fan Translation • Sway',
        readerType: 'sway_epub',
        epubUrl: 'https://cdn.example.org/offline_v1.epub',
      );

      final expectedClean = DownloadService.buildCleanEpubFilename(
        seriesTitle: series.title,
        volumeTitle: vol.title,
        volumeNumber: vol.volumeNumber,
      );
      expect(
        expectedClean,
        equals('Zaregoto Special - 1. The Kubikiri Cycle.epub'),
      );

      late bool ok;
      await tester.runAsync(() async {
        ok = await dlProv.downloadEpub(series: series, volume: vol);
      });
      expect(ok, isTrue);
      expect(dlProv.epubDownloads.length, equals(1));

      final saved = dlProv.getDownloadedEpub(vol.id);
      expect(saved, isNotNull);
      expect(File(saved!.localPath).existsSync(), isTrue);
      expect(
        saved.localPath,
        endsWith('Zaregoto Special - 1. The Kubikiri Cycle.epub'),
      );
      expect(saved.displayPath, equals(saved.localPath));

      // Saving same filename again appends (2) collision suffix cleanly
      late ({String filePath, String displayPath, int fileSizeBytes}) secondSave;
      await tester.runAsync(() async {
        secondSave = await dlService.downloadEpubToDevice(
          epubUrl: vol.epubUrl!,
          cleanFileName: expectedClean,
          onProgress: (_) {},
        );
      });
      expect(
        secondSave.filePath,
        endsWith('Zaregoto Special - 1. The Kubikiri Cycle (2).epub'),
      );

      // Network client fails on any HTTP call -> proves NovelReaderScreen loads purely offline
      final offlineFailNovelSvc = UnifiedNovelService(
        client: MockClient((_) async => throw const SocketException('Offline')),
      );
      final historyProv = HistoryProvider(storage);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: historyProv),
            ChangeNotifierProvider.value(value: dlProv),
          ],
          child: MaterialApp(
            home: NovelReaderScreen(
              seriesTitle: series.title,
              volumes: const [vol],
              initialVolumeIndex: 0,
              seriesSummary: series,
              novelService: offlineFailNovelSvc,
            ),
          ),
        ),
      );
      for (int i = 0; i < 25; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (find.text('Offline Chapter Alpha').evaluate().isNotEmpty) break;
      }

      expect(find.text('Offline Chapter Alpha'), findsWidgets);
      expect(find.text('Zero internet needed once saved.'), findsOneWidget);
      expect(find.textContaining('• Offline'), findsOneWidget);

      // LibraryScreen lists displayPath under Offline Downloads and deleting removes both list entry & file
      final settingsProv = SettingsProvider(storage);
      final bookmarksProv = BookmarkProvider(storage);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settingsProv),
            ChangeNotifierProvider.value(value: historyProv),
            ChangeNotifierProvider.value(value: bookmarksProv),
            ChangeNotifierProvider.value(value: dlProv),
          ],
          child: const MaterialApp(
            home: LibraryScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Offline Downloads (1)'), findsOneWidget);
      expect(
        find.text('Zaregoto: <Special>? — 1. The Kubikiri Cycle'),
        findsOneWidget,
      );
      expect(find.textContaining(saved.displayPath), findsOneWidget);

      await tester.ensureVisible(find.byTooltip('Delete offline EPUB'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete offline EPUB'));
      for (int i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (dlProv.epubDownloads.isEmpty) break;
      }
      await tester.pumpAndSettle();

      expect(dlProv.epubDownloads, isEmpty);
      expect(File(saved.localPath).existsSync(), isFalse);
      expect(find.text('Offline Downloads (0)'), findsOneWidget);
    });
  });

  group('On-Demand Internet Archive Movies Integration Test', () {
    testWidgets('MoviesScreen never queries Archive.org by default and loads Archive items when chip is tapped',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final settingsProv = SettingsProvider(storage);

      int anilistCalls = 0;
      int archiveCalls = 0;

      final anilistSvc = AniListService(
        retryDelay: Duration.zero,
        client: MockClient((_) async {
          anilistCalls++;
          return http.Response(
            jsonEncode({'data': {'Page': {'media': []}}}),
            200,
          );
        }),
      );
      final animeProv = AnimeProvider(anilistSvc);

      final archiveSvc = ArchiveOrgService(
        retryDelay: Duration.zero,
        client: MockClient((req) async {
          archiveCalls++;
          return http.Response(
            jsonEncode({
              'response': {
                'docs': [
                  {
                    'identifier': 'public_domain_classic_film',
                    'title': 'Public Domain Classic Film',
                    'mediatype': 'movies',
                    'year': '1965',
                    'downloads': 9100,
                  },
                ],
              },
            }),
            200,
          );
        }),
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: animeProv),
            ChangeNotifierProvider.value(value: settingsProv),
          ],
          child: MaterialApp(
            home: MoviesScreen(
              isActive: true,
              archiveOrgService: archiveSvc,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(anilistCalls, equals(1));
      expect(archiveCalls, equals(0));

      await tester.ensureVisible(
          find.byKey(const ValueKey('movies_internet_archive_chip')));
      await tester.tap(find.byKey(const ValueKey('movies_internet_archive_chip')));
      await tester.pumpAndSettle();

      expect(archiveCalls, equals(1));
      expect(find.text('Public Domain Classic Film'), findsOneWidget);
    });
  });

  group('RSS 2.0 Magnet Parsing & Confirmation Hand-Off Tests', () {
    test('parses RSS 2.0 items with direct magnet, torznab attrs, infohash, size, and seeders',
        () async {
      const sampleXml = '''
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:torznab="http://torznab.com/schemas/2015/feed">
  <channel>
    <title>Custom Legal Releases</title>
    <item>
      <title><![CDATA[Public Domain OVA [1080p]]]></title>
      <link>https://example.org/items/1</link>
      <enclosure url="magnet:?xt=urn:btih:ABCDEF1234567890ABCDEF1234567890ABCDEF12&amp;dn=OVA" length="1073741824" type="application/x-bittorrent" />
      <torznab:attr name="seeders" value="42" />
    </item>
    <item>
      <title>Archive Classic Documentary</title>
      <nyaa:infoHash>0123456789ABCDEF0123456789ABCDEF01234567</nyaa:infoHash>
      <nyaa:size>512 MiB</nyaa:size>
      <nyaa:seeders>9</nyaa:seeders>
    </item>
  </channel>
</rss>
''';

      final parsed = TorrentRssService.parseRssFeed(sampleXml);
      expect(parsed.length, equals(2));
      expect(parsed[0].title, equals('Public Domain OVA [1080p]'));
      expect(parsed[0].isMagnet, isTrue);
      expect(parsed[0].sizeLabel, equals('1.00 GB'));
      expect(parsed[0].seeders, equals(42));

      expect(parsed[1].title, equals('Archive Classic Documentary'));
      expect(
        parsed[1].launchUri,
        startsWith('magnet:?xt=urn:btih:0123456789ABCDEF0123456789ABCDEF01234567'),
      );
      expect(parsed[1].sizeLabel, equals('512 MiB'));
      expect(parsed[1].seeders, equals(9));

      // Persistence in SharedPreferences with zero hardcoded feeds
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      expect(TorrentRssService.loadSavedFeeds(prefs), isEmpty);
      await TorrentRssService.addFeed(
        prefs,
        url: 'https://example.org/my-feed.xml',
        name: 'My Legal Feed',
      );
      final saved = TorrentRssService.loadSavedFeeds(prefs);
      expect(saved.length, equals(1));
      expect(saved.first.name, equals('My Legal Feed'));
      await TorrentRssService.removeFeed(prefs, 'https://example.org/my-feed.xml');
      expect(TorrentRssService.loadSavedFeeds(prefs), isEmpty);
    });

    testWidgets('confirmation dialog shows privacy warning, 3 actions, and falls back to clipboard when launchUrl returns false',
        (tester) async {
      String? copiedClipboardText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedClipboardText =
              (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      const magnetUri =
          'magnet:?xt=urn:btih:ABCDEF1234567890ABCDEF1234567890ABCDEF12&dn=Test';
      late MagnetHandoffAction result;
      final launchedUrls = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    result = await confirmAndLaunchTorrentHandoff(
                      context,
                      title: 'Test Archival Film',
                      uri: magnetUri,
                      sizeLabel: '750 MB',
                      seeders: 15,
                      isAndroidOverride: false,
                      launcherOverride: (u) async {
                        launchedUrls.add(u.toString());
                        return !u.toString().startsWith('magnet:');
                      },
                    );
                  },
                  child: const Text('Trigger Handoff'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Trigger Handoff'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Opening a torrent/magnet link in an external app. Peer-to-peer downloads share your IP address with peers and use upload data.',
        ),
        findsOneWidget,
      );
      expect(find.text('Open in Torrent App'), findsOneWidget);
      expect(find.text('Copy Magnet Link'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      expect(find.text('Size: 750 MB'), findsOneWidget);
      expect(find.text('Seeders: 15'), findsOneWidget);

      await tester.tap(find.text('Open in Torrent App'));
      await tester.pumpAndSettle();

      expect(copiedClipboardText, equals(magnetUri));
      expect(
        find.text('No torrent app found — magnet link copied'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('no_torrent_app_fallback_dialog')),
        findsOneWidget,
      );
      expect(find.text('Get Free Torrent App (qBittorrent)'), findsOneWidget);

      await tester.tap(find.text('Get Free Torrent App (qBittorrent)'));
      await tester.pumpAndSettle();

      expect(result, equals(MagnetHandoffAction.copiedFallback));
      expect(launchedUrls, contains(kQbittorrentUrl));
    });

    testWidgets('SettingsScreen shows Downloads, Torrents & Magnet Hand-Off, How It Works guide, and adds a feed',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final settingsProv = SettingsProvider(storage);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settingsProv,
          child: const MaterialApp(
            home: SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('add_custom_rss_feed_button')),
        400,
      );
      expect(find.text('Downloads, Torrents & Magnet Hand-Off'), findsOneWidget);
      expect(find.text('Offline Download Folder'), findsOneWidget);
      expect(find.text('Torrents & Magnet Links (Optional)'), findsOneWidget);

      // Open ? How It Works beginner guide
      await tester.tap(find.byKey(const ValueKey('torrent_how_it_works_button')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('torrent_how_it_works_dialog')),
        findsOneWidget,
      );
      expect(find.textContaining('qBittorrent'), findsWidgets);
      expect(find.textContaining('LibreTorrent'), findsWidgets);
      await tester.tap(find.text('Got It'));
      await tester.pumpAndSettle();

      // Add a custom RSS feed
      await tester.tap(find.byKey(const ValueKey('add_custom_rss_feed_button')));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).at(0), 'Test Feed');
      await tester.enterText(
          find.byType(TextField).at(1), 'https://example.org/rss.xml');
      await tester.tap(find.text('Save Feed'));
      await tester.pumpAndSettle();

      expect(find.text('Test Feed'), findsOneWidget);
      expect(find.text('https://example.org/rss.xml'), findsOneWidget);
    });
  });
}
