import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/manga.dart';
import '../../core/services/anilist_service.dart';
import '../../core/services/mangaball_service.dart';
import '../../core/services/mangadex_service.dart';
import '../../core/services/mangakatana_service.dart';
import '../../core/services/xcomic_service.dart';
import '../../core/utils/manga_deduplicator.dart';
import '../../providers/bookmark_provider.dart';
import '../../providers/settings_provider.dart';
import '../widgets/manga_network_image.dart';
import 'manga_detail_screen.dart';

/// Displays all manga, comic & light novel works by a clicked author / writer.
class AuthorWorksScreen extends StatefulWidget {
  final String authorName;
  final String? originSource;
  final String? authorUrl;
  final AniListService? aniListService;
  final MangaDexService? mangaDexService;
  final MangaBallService? mangaBallService;
  final MangaKatanaService? mangaKatanaService;
  final XComicService? xcomicService;

  const AuthorWorksScreen({
    super.key,
    required this.authorName,
    this.originSource,
    this.authorUrl,
    this.aniListService,
    this.mangaDexService,
    this.mangaBallService,
    this.mangaKatanaService,
    this.xcomicService,
  });

  @override
  State<AuthorWorksScreen> createState() => _AuthorWorksScreenState();
}

class _AuthorWorksScreenState extends State<AuthorWorksScreen> {
  late final AniListService _aniList;
  late final MangaDexService _md;
  late final MangaBallService _mb;
  late final MangaKatanaService _mk;
  late final XComicService _xcomic;

  bool _isLoading = true;
  List<MangaSummary> _works = [];
  String? _error;

  String get _displayAuthorName {
    final formatted = XComicService.formatAuthorLabel(widget.authorName);
    return formatted.isNotEmpty ? formatted : widget.authorName.trim();
  }

  @override
  void initState() {
    super.initState();
    _aniList = widget.aniListService ?? AniListService();
    _md = widget.mangaDexService ?? MangaDexService();
    _mb = widget.mangaBallService ?? MangaBallService();
    _mk = widget.mangaKatanaService ?? MangaKatanaService();
    _xcomic = widget.xcomicService ?? XComicService();
    _loadWorks();
  }

  Future<void> _loadWorks() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    bool includeNsfw = false;
    try {
      includeNsfw = Provider.of<SettingsProvider>(context, listen: false).showNsfw;
    } catch (_) {}

    final queryAuthor = _displayAuthorName;
    final origin = (widget.originSource ?? '').trim().toLowerCase();
    final directUrl = widget.authorUrl?.trim() ?? '';
    final lowerDirect = directUrl.toLowerCase();
    final isXComicOrigin =
        origin == 'xcomic' || lowerDirect.contains('xcomic.');
    final isXComicAuthorUrl = isXComicOrigin &&
        directUrl.isNotEmpty &&
        (lowerDirect.contains('/author/') ||
            lowerDirect.contains('/writer/') ||
            (lowerDirect.contains('/search') && lowerDirect.contains('word=')));
    final isMkAuthorUrl = directUrl.isNotEmpty &&
        (origin == 'mangakatana' || lowerDirect.contains('mangakatana.')) &&
        lowerDirect.contains('/author/');

    try {
      final staffLookup = await _aniList
          .fetchStaffByName(queryAuthor, includeNsfw: includeNsfw)
          .catchError((_) => null);

      final authorAliases = <String>{
        queryAuthor,
        widget.authorName.trim(),
        ...?staffLookup?.allNameAliases,
      }.where((s) => s.isNotEmpty).toList();

      final verifiedTitleKeys = <String>{
        for (final t in staffLookup?.mediaTitles ?? const <String>[])
          MangaDeduplicator.normalizeTitle(t),
      }.where((k) => k.length >= 4).toSet();

      final alItems = staffLookup?.works ?? const <MangaSummary>[];

      final Future<List<MangaSummary>> xcomicFuture = isXComicAuthorUrl
          ? _xcomic
              .fetchAuthorWorksByUrl(
                directUrl,
                authorName: widget.authorName,
                aliasQueries: authorAliases,
                includeNsfw: includeNsfw,
              )
              .catchError((_) => const <MangaSummary>[])
          : _xcomic
              .searchManga(
                queryAuthor,
                byAuthor: true,
                aliasQueries: authorAliases,
                verifiedTitleKeys: verifiedTitleKeys,
                includeNsfw: includeNsfw,
              )
              .catchError((_) => const <MangaSummary>[]);

      final Future<List<MangaSummary>> mkFuture = isXComicAuthorUrl
          ? Future.value(const <MangaSummary>[])
          : (isMkAuthorUrl
              ? _mk
                  .fetchAuthorWorksByUrl(
                    directUrl,
                    authorName: queryAuthor,
                    aliasQueries: authorAliases,
                    includeNsfw: includeNsfw,
                  )
                  .catchError((_) => const <MangaSummary>[])
              : _mk
                  .searchManga(
                    queryAuthor,
                    byAuthor: true,
                    aliasQueries: authorAliases,
                    includeNsfw: includeNsfw,
                  )
                  .catchError((_) => const <MangaSummary>[]));

      final Future<List<MangaSummary>> mbFuture = isXComicAuthorUrl
          ? Future.value(const <MangaSummary>[])
          : _mb
              .searchManga(
                queryAuthor,
                byAuthor: true,
                aliasQueries: authorAliases,
                verifiedTitleKeys: verifiedTitleKeys,
                includeNsfw: includeNsfw,
              )
              .catchError((_) => const <MangaSummary>[]);

      final results = await Future.wait([
        xcomicFuture,
        _md
            .searchMangaByAuthor(
              queryAuthor,
              includeNsfw: includeNsfw,
              aliasVariants: authorAliases,
            )
            .catchError((_) => const <MangaSummary>[]),
        mkFuture,
        mbFuture,
      ]);

      bool matchesVerifiedTitle(MangaSummary item) =>
          verifiedTitleKeys.isNotEmpty &&
          MangaDeduplicator.aliasKeysFor(item)
              .any((k) => k.length >= 4 && verifiedTitleKeys.contains(k));

      bool acceptScraperItem(MangaSummary item, {required bool verifiedEndpoint}) {
        // Defense-in-depth: ALWAYS reject any item whose non-empty author field
        // fails authorMatchesAnyAlias, even from a dedicated author endpoint.
        if (item.authors.isNotEmpty) {
          return MangaDeduplicator.authorMatchesAnyAlias(authorAliases, item.authors);
        }
        if (verifiedEndpoint) return true;
        return matchesVerifiedTitle(item);
      }

      final xcomicItems = results[0]
          .where((m) => acceptScraperItem(
                m,
                verifiedEndpoint: isXComicAuthorUrl,
              ))
          .toList();
      final mdItems = results[1]
          .where((m) => acceptScraperItem(m, verifiedEndpoint: true))
          .toList();
      final mkItems = results[2]
          .where((m) => acceptScraperItem(m, verifiedEndpoint: isMkAuthorUrl))
          .toList();
      final mbItems = results[3]
          .where((m) => acceptScraperItem(m, verifiedEndpoint: false))
          .toList();

      debugPrint('[AuthorSearch] xcomic: ${xcomicItems.length} items');
      debugPrint('[AuthorSearch] anilist: ${alItems.length} items');
      debugPrint('[AuthorSearch] mangadex: ${mdItems.length} items');
      debugPrint('[AuthorSearch] mangakatana: ${mkItems.length} items');
      debugPrint('[AuthorSearch] mangaball: ${mbItems.length} items');

      var combined = MangaDeduplicator.mergeAndDedupe([
        ...xcomicItems,
        ...alItems,
        ...mdItems,
        ...mkItems,
        ...mbItems,
      ]);

      if (isXComicOrigin && xcomicItems.isNotEmpty) {
        final prioritized = combined
            .where((m) => m.effectiveSourceIds.containsKey('xcomic'))
            .toList();
        final additional = combined
            .where((m) => !m.effectiveSourceIds.containsKey('xcomic'))
            .toList();
        combined = [...prioritized, ...additional];
      }

      // Fall back to AniList / MangaDex covers for any entry still missing a thumbnail.
      final enriched = List<MangaSummary>.from(combined);
      final missingIndices = <int>[
        for (int i = 0; i < enriched.length; i++)
          if (enriched[i].coverImage.trim().isEmpty) i,
      ];
      for (int start = 0; start < missingIndices.length && start < 12; start += 4) {
        final chunk = missingIndices.sublist(start, (start + 4).clamp(0, missingIndices.length));
        await Future.wait(chunk.map((idx) async {
          final item = enriched[idx];
          String? cover = await _aniList.fetchMangaCover(item.title);
          if (cover == null || cover.trim().isEmpty) {
            final mdHits = await _md
                .searchManga(item.title, limit: 1, includeNsfw: includeNsfw)
                .catchError((_) => const <MangaSummary>[]);
            if (mdHits.isNotEmpty && mdHits.first.coverImage.isNotEmpty) {
              cover = mdHits.first.coverImage;
            }
          }
          if (cover != null && cover.trim().isNotEmpty) {
            enriched[idx] = item.copyWith(coverImage: cover.trim());
          }
        }));
      }

      if (!mounted) return;
      setState(() {
        _works = enriched;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Failed to load author works: $e';
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final cols = width > 1150 ? 6 : (width > 780 ? 4 : (width > 500 ? 3 : 2));
    BookmarkProvider? bookmarks;
    try {
      bookmarks = Provider.of<BookmarkProvider>(context);
    } catch (_) {}

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _displayAuthorName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            Text(
              _isLoading ? 'Loading works...' : '${_works.length} works found',
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
          ],
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: AppColors.lemonGreen))
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!, style: const TextStyle(color: Colors.redAccent)),
                      const SizedBox(height: 10),
                      ElevatedButton(
                        onPressed: _loadWorks,
                        style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
                        child: const Text('Retry', style: TextStyle(color: Colors.black)),
                      ),
                    ],
                  ),
                )
              : _works.isEmpty
                  ? Center(
                      child: Text(
                        'No works indexed for "$_displayAuthorName".',
                        style: const TextStyle(color: Colors.grey),
                      ),
                    )
                  : GridView.builder(
                      padding: const EdgeInsets.all(16),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        childAspectRatio: 0.60,
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 14,
                      ),
                      itemCount: _works.length,
                      itemBuilder: (context, idx) {
                        final item = _works[idx];
                        final followed = bookmarks?.isMangaBookmarked(item.id, source: item.source) ?? false;
                        return InkWell(
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => MangaDetailScreen(
                                  summary: item,
                                  aniListService: _aniList,
                                  mangaDexService: _md,
                                  mangaBallService: _mb,
                                  mangaKatanaService: _mk,
                                  xcomicService: _xcomic,
                                ),
                              ),
                            );
                          },
                          borderRadius: BorderRadius.circular(10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      MangaNetworkImage(
                                        imageUrl: item.coverImage,
                                        fit: BoxFit.cover,
                                        cacheWidth: 420,
                                        errorWidget: Container(
                                          color: AppColors.darkCard,
                                          child: const Icon(Icons.menu_book, color: Colors.grey),
                                        ),
                                      ),
                                      Positioned(
                                        top: 6,
                                        left: 6,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: Colors.black.withValues(alpha: 0.8),
                                            borderRadius: BorderRadius.circular(4),
                                          ),
                                          child: Text(
                                            item.displayType.toUpperCase(),
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 9,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                      ),
                                      if (followed)
                                        Positioned(
                                          top: 6,
                                          right: 6,
                                          child: Container(
                                            padding: const EdgeInsets.all(4),
                                            decoration: const BoxDecoration(
                                              color: AppColors.lemonGreen,
                                              shape: BoxShape.circle,
                                            ),
                                            child: const Icon(Icons.bookmark, size: 12, color: Colors.black),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                item.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  height: 1.18,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
    );
  }
}
