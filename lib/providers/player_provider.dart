import 'package:flutter/material.dart';
import '../core/models/anime.dart';
import '../core/models/episode.dart';
import '../core/models/stream_source.dart';
import '../core/services/hianime_scraper.dart';
import '../core/services/anilist_service.dart';
import '../core/services/subtitle_service.dart';
import '../core/services/gogo_scraper.dart';
import '../core/services/animegg_scraper.dart';
import '../core/services/aniskip_service.dart';
import '../core/services/anisearch_service.dart';
import '../core/services/anizip_service.dart';
import '../core/services/hls_proxy_service.dart';
import '../core/services/live_action_service.dart';
import '../core/services/mal_score_service.dart';
import '../core/services/nsfw_sources_service.dart';

class PlayerProvider with ChangeNotifier {
  final HiAnimeScraper _scraper;
  final AniListService? _aniListService;
  final GogoScraper _gogoScraper;
  final AnimeggScraper _animeggScraper;
  final AniZipService _aniZipService;
  final LiveActionService _liveActionService;
  final NsfwSourcesService _nsfwService;
  final SubtitleService _subtitleService;
  final AniSkipService _aniSkipService;
  bool _disposed = false;

  Anime? _currentAnime;
  List<Episode> _episodes = [];
  Episode? _currentEpisode;
  String _currentCategory = 'sub'; // 'sub' or 'dub'

  LiveActionItem? _externalLiveActionItem;
  List<LiveActionEpisode> _externalLiveActionEpisodes = const [];
  List<StreamSource> _cachedLiveActionSources = const [];
  NsfwVideoItem? _externalNsfwVideoItem;
  List<StreamSource> _cachedNsfwSources = const [];

  List<HiAnimeServer> _servers = [];
  HiAnimeServer? _currentServer;

  StreamSource? _currentStream;
  String _selectedQuality = 'auto'; // 'auto', '1080p', '720p' (adaptive HLS prevents forced-1080p buffering)
  String _preferredServerName = 'MegaPlay (Mirror HD)';
  String? _activeVideoUrl;
  int _extractRequestId = 0;

  // Subtitles
  List<SubtitleCue> _subtitles = [];
  String? _currentSubtitleText;
  bool _subtitlesEnabled = true;
  SubtitleTrack? _selectedSubtitleTrack;
  List<SubtitleTrack> _openSubtitleTracks = const [];
  String _subtitleProvider = 'all'; // 'all', 'builtin', 'opensubtitles'
  int _subtitleOffsetMs = 0;
  bool _isLoadingOpenSubtitles = false;

  bool _isLoadingEpisodes = false;
  bool _isLoadingStream = false;
  String? _errorMessage;
  String? _alternateCategoryAvailable;
  String? _cachedHianimeId;
  int? _cachedHianimeAnimeId;
  AniZipBundle? _currentAniZipBundle;
  final Set<int> _expandedAnimeIds = {};

  PlayerProvider(
    this._scraper, {
    AniListService? aniListService,
    GogoScraper? gogoScraper,
    AnimeggScraper? animeggScraper,
    AniZipService? aniZipService,
    LiveActionService? liveActionService,
    NsfwSourcesService? nsfwService,
    SubtitleService? subtitleService,
    AniSkipService? aniSkipService,
  })  : _aniListService = aniListService,
        _gogoScraper = gogoScraper ?? GogoScraper(),
        _animeggScraper = animeggScraper ?? AnimeggScraper(),
        _aniZipService = aniZipService ?? AniZipService(),
        _liveActionService = liveActionService ?? LiveActionService(),
        _nsfwService = nsfwService ?? NsfwSourcesService(),
        _subtitleService = subtitleService ?? SubtitleService(),
        _aniSkipService = aniSkipService ?? AniSkipService();

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    ++_extractRequestId;
    super.dispose();
  }

  /// Preloads an external catalog item (Live Action or gated 18+ Video) before pushing `PlayerScreen`.
  void loadExternalCatalog({
    required Anime anime,
    required List<Episode> episodes,
    LiveActionItem? liveActionItem,
    List<LiveActionEpisode> liveActionEpisodes = const [],
    NsfwVideoItem? nsfwVideoItem,
  }) {
    _currentAnime = anime;
    _episodes = episodes;
    _currentEpisode = episodes.isNotEmpty ? episodes.first : null;
    _externalLiveActionItem = liveActionItem;
    _externalLiveActionEpisodes = liveActionEpisodes;
    _cachedLiveActionSources = const [];
    _externalNsfwVideoItem = nsfwVideoItem;
    _cachedNsfwSources = const [];
    _errorMessage = null;
    _activeVideoUrl = null;
    _currentStream = null;
    _servers = liveActionItem != null
        ? [
            HiAnimeServer(
              serverName: '${liveActionItem.source.toUpperCase()} (Auto)',
              category: 'sub',
              embedUrl: 'live_action_auto',
            ),
          ]
        : (nsfwVideoItem != null
            ? [
                HiAnimeServer(
                  serverName: nsfwVideoItem.source.toUpperCase(),
                  category: 'sub',
                  embedUrl: 'nsfw_video_auto',
                ),
              ]
            : []);
    _currentServer = _servers.isNotEmpty ? _servers.first : null;
    notifyListeners();
  }

  Anime? get currentAnime => _currentAnime;
  List<Episode> get episodes => _episodes;
  Episode? get currentEpisode => _currentEpisode;
  String get currentCategory => _currentCategory;
  List<HiAnimeServer> get servers => _servers;
  HiAnimeServer? get currentServer => _currentServer;
  StreamSource? get currentStream => _currentStream;
  String get selectedQuality => _selectedQuality;
  String? get activeVideoUrl => _activeVideoUrl;
  bool get isLoadingEpisodes => _isLoadingEpisodes;
  bool get isLoadingStream => _isLoadingStream;
  String? get errorMessage => _errorMessage;
  String? get alternateCategoryAvailable => _alternateCategoryAvailable;

  // Subtitle getters
  String? get currentSubtitleText => _subtitlesEnabled ? _currentSubtitleText : null;
  bool get subtitlesEnabled => _subtitlesEnabled;
  String get subtitleProvider => _subtitleProvider;
  int get subtitleOffsetMs => _subtitleOffsetMs;
  bool get isLoadingOpenSubtitles => _isLoadingOpenSubtitles;
  List<SubtitleTrack> get availableSubtitles {
    final builtin = _currentStream?.subtitles ?? const <SubtitleTrack>[];
    if (_subtitleProvider == 'builtin') return builtin;
    if (_subtitleProvider != 'all') {
      return _openSubtitleTracks
          .where((t) => t.provider == _subtitleProvider)
          .toList();
    }
    if (_openSubtitleTracks.isEmpty) return builtin;
    final seen = <String>{};
    final merged = <SubtitleTrack>[];
    for (final t in [...builtin, ..._openSubtitleTracks]) {
      if (t.file.isNotEmpty && seen.add(t.file)) {
        merged.add(t);
      }
    }
    return merged;
  }
  SubtitleTrack? get selectedSubtitleTrack => _selectedSubtitleTrack;

  /// Active intro/outro interval at the given playback position, if any.
  SkipInterval? getActiveSkip(Duration position) {
    final intervals = _currentStream?.skipIntervals;
    if (intervals == null || intervals.isEmpty) return null;
    for (final interval in intervals) {
      if (interval.contains(position)) {
        return interval;
      }
    }
    return null;
  }

  bool get hasNextEpisode {
    if (_currentEpisode == null || _episodes.isEmpty) return false;
    final index = _episodes.indexWhere((e) => e.number == _currentEpisode!.number);
    return index >= 0 && index + 1 < _episodes.length;
  }

  Episode? get nextEpisode {
    if (!hasNextEpisode) return null;
    final index = _episodes.indexWhere((e) => e.number == _currentEpisode!.number);
    return _episodes[index + 1];
  }

  /// Stop and reset player state (called when navigating away from player)
  void stop() {
    _activeVideoUrl = null;
    _currentStream = null;
    _isLoadingStream = false;
    _subtitles = [];
    _currentSubtitleText = null;
    notifyListeners();
  }

  /// Initialize anime playback and load episode list
  Future<void> loadAnime(
    Anime anime, {
    int? targetEpisodeNumber,
    String? preferredCategory,
    String? preferredQuality,
    String? preferredServer,
    String? preferredSubtitleProvider,
    bool autoPlay = false,
  }) async {
    _currentAnime = anime;
    _currentCategory = preferredCategory ?? _currentCategory;
    if (preferredQuality != null && preferredQuality.isNotEmpty) {
      _selectedQuality = preferredQuality;
    }
    if (preferredServer != null && preferredServer.isNotEmpty) {
      _preferredServerName = preferredServer;
    }
    if (preferredSubtitleProvider != null && preferredSubtitleProvider.isNotEmpty) {
      _subtitleProvider = preferredSubtitleProvider;
    }
    if (_cachedHianimeAnimeId != anime.id) {
      _cachedHianimeId = null;
      _cachedHianimeAnimeId = anime.id;
    }
    _errorMessage = null;
    _alternateCategoryAvailable = null;
    _isLoadingEpisodes = false;
    _isLoadingStream = false;
    _activeVideoUrl = null;
    _currentStream = null;
    _subtitles = [];
    _openSubtitleTracks = const [];
    _selectedSubtitleTrack = null;
    _currentSubtitleText = null;

    final slug = anime.hianimeSlug ?? '';
    final isExternal = slug.startsWith('live_action::') || slug.startsWith('nsfw_video::');
        if (!isExternal) {
      _externalLiveActionItem = null;
      _externalLiveActionEpisodes = const [];
      _cachedLiveActionSources = const [];
      _externalNsfwVideoItem = null;
      _cachedNsfwSources = const [];
      _buildDefaultServers();
    } else {
      if (_externalLiveActionItem == null && slug.startsWith('live_action::')) {
        final parts = slug.split('::');
        final laSource = parts.length > 1 && parts[1].isNotEmpty ? parts[1] : 'beta_cno';
        final laId = parts.length > 2 && parts[2].isNotEmpty ? parts[2] : '${anime.id}';
        final cleanSlug = laId.replaceFirst(RegExp(r'^cc_(?:movie|tv)_'), '');
        final syntheticItem = LiveActionItem(
          id: laId,
          title: anime.displayTitle,
          posterUrl: anime.coverImage,
          source: laSource,
          country: anime.countryOfOrigin ?? '',
          year: anime.seasonYear?.toString() ?? '',
          status: anime.format,
          description: anime.description,
          detailSlug: cleanSlug,
          isAnimated: !anime.format.toUpperCase().contains('LIVE ACTION'),
        );
        _externalLiveActionItem = syntheticItem;
        _externalLiveActionEpisodes = const [];
        _cachedLiveActionSources = const [];
        _servers = [
          HiAnimeServer(
            serverName: '${laSource.toUpperCase()} (Auto)',
            category: _currentCategory,
            embedUrl: 'live_action_auto',
          ),
        ];
        _currentServer = _servers.first;
        final total = (anime.episodes != null && anime.episodes! > 0) ? anime.episodes! : 1;
        _episodes = List.generate(
          total,
          (i) => Episode(
            id: anime.format.toUpperCase().contains('MOVIE') ? 'movie_1' : 's1_e${i + 1}',
            number: i + 1,
            title: total == 1 && anime.format.toUpperCase().contains('MOVIE')
                ? 'Full Movie'
                : 'Episode ${i + 1}',
          ),
        );
      } else if (_episodes.isEmpty) {
        _episodes = [
          Episode(
            id: 'ext-1',
            number: 1,
            title: 'Episode 1',
          ),
        ];
      }
      final target = targetEpisodeNumber != null
          ? _episodes.firstWhere(
              (e) => e.number == targetEpisodeNumber,
              orElse: () => _episodes.first,
            )
          : _episodes.first;
      _currentEpisode = target;
      notifyListeners();
      if (autoPlay) {
        await selectEpisode(target);
      }
      return;
    }
    notifyListeners();

    try {
      // 1. Always expand full franchise relations & missing metadata in background
      // (fixes shows like Mugen Train showing only 3 1-hop relations instead of all 8+)
      if (!_expandedAnimeIds.contains(anime.id) ||
          anime.malId == null ||
          anime.description.isEmpty ||
          anime.averageScore == 0.0 ||
          anime.startDateNum == null) {
        _restoreFullDetailsInBackground(anime.id);
      }

      // 2. Determine episode count (don't render fake episodes for unreleased titles)
      if (anime.isUpcoming) {
        _episodes = const [];
        _currentEpisode = null;
        notifyListeners();
        return;
      }

      int total = 1;
      if (anime.episodes != null && anime.episodes! > 0) {
        total = anime.episodes!;
      } else if (anime.status.toLowerCase().contains('releasing') ||
          anime.title.toLowerCase().contains('one piece')) {
        total = 1180; // Default high ceiling for ongoing long-running series
      }

      _episodes = List.generate(
        total,
        (i) => Episode(
          id: 'ep-${i + 1}',
          number: i + 1,
          title: 'Episode ${i + 1}',
        ),
      );

      // 3. Determine target episode
      Episode episodeToPlay;
      if (targetEpisodeNumber != null) {
        episodeToPlay = _episodes.firstWhere(
          (e) => e.number == targetEpisodeNumber,
          orElse: () => _episodes.first,
        );
      } else {
        episodeToPlay = _episodes.first;
      }
      _currentEpisode = episodeToPlay;
      _currentAniZipBundle = null;
      _mergeEpisodeMetadata();
      notifyListeners();

      // 4. Only start stream extraction if autoPlay is explicitly true and anime is released
      if (autoPlay && !anime.isUpcoming) {
        await selectEpisode(episodeToPlay);
      }

      // 5. Background non-blocking enrichment for HiAnime episode IDs & AniZip thumbnails
      if (!anime.isUpcoming) {
        _enrichHiAnimeInBackground(anime);
        _enrichWithAniZipInBackground(anime.id);
      }
    } catch (e) {
      _errorMessage = 'Failed to load anime: $e';
      _isLoadingEpisodes = false;
      _isLoadingStream = false;
      notifyListeners();
    }
  }

  void _buildDefaultServers() {
    final base = [
      HiAnimeServer(serverName: 'MegaPlay (Mirror HD)', category: _currentCategory, embedUrl: 'megaplay_hianime'),
      HiAnimeServer(serverName: 'AnimeGG (Direct MP4)', category: _currentCategory, embedUrl: 'animegg_direct'),
      HiAnimeServer(serverName: 'Vidstream-1 (Fast HD)', category: _currentCategory, embedUrl: 'zoko_mal'),
      HiAnimeServer(serverName: 'Gogo-1 (Direct HD)', category: _currentCategory, embedUrl: 'gogo_direct'),
      HiAnimeServer(serverName: 'Vidstream-2 (Backup)', category: _currentCategory, embedUrl: 'zoko_mal_mirror'),
      HiAnimeServer(serverName: 'Beta Cno (Fallback)', category: _currentCategory, embedUrl: 'beta_cno_fallback'),
    ];
    // Move user's preferred default server to the top of the list
    final idx = base.indexWhere((s) => s.serverName == _preferredServerName);
    if (idx > 0) {
      final preferred = base.removeAt(idx);
      base.insert(0, preferred);
    }
    _servers = base;
    _currentServer = _servers.first;
  }

  void _restoreFullDetailsInBackground(int animeId) async {
    try {
      if (_disposed || _aniListService == null) return;
      final fullAnime = await _aniListService.getDetails(animeId, expandFranchise: true);
      if (_disposed) return;
      if (fullAnime != null) {
        _expandedAnimeIds.add(animeId);
        if (_currentAnime?.id == animeId) {
          _currentAnime = fullAnime;
          if (fullAnime.malId != null && fullAnime.malId! > 0) {
            MalScoreService.instance
                .fetchScore(kind: 'anime', malId: fullAnime.malId!)
                .then((malScore) {
              if (_disposed) return;
              if (malScore != null && _currentAnime?.id == animeId) {
                _currentAnime = _currentAnime!.copyWith(malScore: malScore);
                notifyListeners();
              }
            });
          }
          if (!fullAnime.isUpcoming &&
              fullAnime.episodes != null &&
              fullAnime.episodes! > _episodes.length) {
            _episodes = List.generate(
              fullAnime.episodes!,
              (i) => Episode(
                id: 'ep-${i + 1}',
                number: i + 1,
                title: 'Episode ${i + 1}',
              ),
            );
          }
          _mergeEpisodeMetadata();
          notifyListeners();
        }
      }
    } catch (_) {}
  }

  void _enrichHiAnimeInBackground(Anime anime) async {
    try {
      if (_disposed) return;
      final isMovie = anime.format.toUpperCase().contains('MOVIE');
      String? hianimeId = anime.hianimeSlug;
      if (hianimeId == null || hianimeId.isEmpty) {
        hianimeId = await _scraper.searchAnimeSlug(
          anime.displayTitle,
          isMovie: isMovie,
          expectedEpisodes: anime.episodes,
        );
        if (_disposed) return;
        if (hianimeId == null && anime.title.isNotEmpty && anime.title != anime.displayTitle) {
          hianimeId = await _scraper.searchAnimeSlug(
            anime.title,
            isMovie: isMovie,
            expectedEpisodes: anime.episodes,
          );
          if (_disposed) return;
        }
      }

      if (hianimeId != null && _currentAnime?.id == anime.id) {
        final scraped = await _scraper.getEpisodes(hianimeId);
        if (_disposed) return;
        final isSingleMovie = isMovie && (anime.episodes ?? 1) <= 3;
        // Guard: reject obvious wrong HiAnime TV match when user opened a 1-ep movie (e.g. 'Eri' returning 50 eps)
        if (isSingleMovie && scraped.length > (anime.episodes ?? 1) + 2) {
          return;
        }
        _cachedHianimeId = hianimeId;
        _cachedHianimeAnimeId = anime.id;
        if (scraped.isNotEmpty && _currentAnime?.id == anime.id) {
          _episodes = scraped;
          _mergeEpisodeMetadata();
          if (_currentEpisode != null) {
            final match = _episodes.where((e) => e.number == _currentEpisode!.number);
            if (match.isNotEmpty) {
              _currentEpisode = match.first;
            }
          }
          notifyListeners();
        }
      }
    } catch (_) {}
  }

  void _enrichWithAniZipInBackground(int animeId) async {
    try {
      if (_disposed) return;
      final bundle = await _aniZipService.fetchBundle(animeId);
      if (_disposed) return;
      if (bundle != null && _currentAnime?.id == animeId) {
        _currentAniZipBundle = bundle;
        if (_currentAnime!.malId == null && bundle.malId != null) {
          _currentAnime = _currentAnime!.copyWith(malId: bundle.malId);
        }
        _mergeEpisodeMetadata();
        notifyListeners();
      }
    } catch (_) {}
  }

  void _mergeEpisodeMetadata() {
    if (_episodes.isEmpty) return;
    final azEps = _currentAniZipBundle?.episodes ?? const <int, AniZipEpisodeMeta>{};
    final streamThumbs = _currentAnime?.streamingEpisodes ?? const <StreamingEpisodeThumb>[];

    _episodes = _episodes.map((ep) {
      final az = azEps[ep.number];
      String? thumb = ep.thumbnail ?? az?.image;
      String title = ep.title;
      if (!AniZipService.isReadableEnglishTitle(title)) {
        title = 'Episode ${ep.number}';
      }
      if ((title == 'Episode ${ep.number}' || title.trim().isEmpty) &&
          AniZipService.isReadableEnglishTitle(az?.title)) {
        title = az!.title!;
      }

      // Fallback thumbnail + English episode title from AniList streamingEpisodes
      if (streamThumbs.isNotEmpty) {
        final matching = streamThumbs.where(
          (st) => RegExp('\\b(?:Episode|Ep)\\s*${ep.number}\\b', caseSensitive: false).hasMatch(st.title),
        );
        final st = matching.isNotEmpty
            ? matching.first
            : (ep.number - 1 >= 0 && ep.number - 1 < streamThumbs.length
                ? streamThumbs[ep.number - 1]
                : null);
        if (st != null) {
          if (thumb == null || thumb.isEmpty) {
            thumb = st.thumbnail;
          }
          if (title == 'Episode ${ep.number}' &&
              st.title.isNotEmpty &&
              AniZipService.isReadableEnglishTitle(st.title)) {
            title = st.title;
          }
        }
      }

      return ep.copyWith(
        title: title,
        thumbnail: thumb,
        airDate: ep.airDate ?? az?.airDate,
        runtimeMinutes: ep.runtimeMinutes ?? az?.runtimeMinutes ?? _currentAnime?.duration,
        overview: ep.overview ?? az?.overview,
      );
    }).toList();
  }

  Future<StreamSource?> _tryExtractForServer(
    HiAnimeServer server,
    Episode episode,
    int? malId,
  ) async {
    try {
      if (server.embedUrl.startsWith('zoko_mal')) {
        if (malId == null) return null;
        return await _scraper.getDirectZokoStream(
          malId: malId,
          episodeNumber: episode.number,
          category: _currentCategory,
        );
      }

      if (server.embedUrl == 'animegg_direct' || server.serverName.contains('AnimeGG')) {
        var stream = await _animeggScraper.getEpisodeStream(
          animeTitle: _currentAnime?.displayTitle ?? '',
          episodeNumber: episode.number,
          category: _currentCategory,
        );
        if (stream == null &&
            _currentAnime != null &&
            _currentAnime!.title.isNotEmpty &&
            _currentAnime!.title != _currentAnime!.displayTitle) {
          stream = await _animeggScraper.getEpisodeStream(
            animeTitle: _currentAnime!.title,
            episodeNumber: episode.number,
            category: _currentCategory,
          );
        }
        return stream;
      }

      if (server.embedUrl == 'gogo_direct' || server.serverName.contains('Gogo')) {
        return await _gogoScraper.getEpisodeStream(
          animeTitle: _currentAnime?.displayTitle ?? '',
          episodeNumber: episode.number,
          category: _currentCategory,
          malId: malId,
        );
      }

      if (server.embedUrl == 'megaplay_hianime') {
        final isMovie = _currentAnime?.format.toUpperCase() == 'MOVIE';
        String? hId = _cachedHianimeAnimeId == _currentAnime?.id ? _cachedHianimeId : null;
        if (hId == null && _currentAnime != null) {
          hId = await _scraper.searchAnimeSlug(
            _currentAnime!.displayTitle,
            isMovie: isMovie,
            expectedEpisodes: _currentAnime!.episodes,
          );
          if (hId == null && _currentAnime!.title.isNotEmpty && _currentAnime!.title != _currentAnime!.displayTitle) {
            hId = await _scraper.searchAnimeSlug(
              _currentAnime!.title,
              isMovie: isMovie,
              expectedEpisodes: _currentAnime!.episodes,
            );
          }
          if (hId != null) {
            _cachedHianimeId = hId;
            _cachedHianimeAnimeId = _currentAnime!.id;
          }
        }
        if (hId != null) {
          String epId = episode.id;
          if (epId.startsWith('ep-') || epId.isEmpty) {
            final epList = await _scraper.getEpisodes(hId);
            if (isMovie &&
                (_currentAnime?.episodes ?? 1) <= 3 &&
                epList.length > (_currentAnime?.episodes ?? 1) + 4) {
              return null;
            }
            if (epList.isNotEmpty) {
              final ep = epList.firstWhere(
                (e) => e.number == episode.number,
                orElse: () => epList.first,
              );
              // Only accept if episode number actually matches
              if (ep.number == episode.number) {
                epId = ep.id;
              } else {
                epId = '';
              }
            }
          }
          if (epId.isNotEmpty && !epId.startsWith('ep-')) {
            final servers = await _scraper.getEpisodeServers(epId);
            // STRICT category check: NEVER silently fall back to DUB when SUB is requested (or vice versa)
            final matchingServers = servers
                .where((s) => s.category.toLowerCase() == _currentCategory.toLowerCase())
                .toList();
            if (matchingServers.isNotEmpty) {
              final preferred = matchingServers.firstWhere(
                (s) => s.serverName.toLowerCase() == 'hd-1',
                orElse: () => matchingServers.first,
              );
              return await _scraper.extractStream(preferred.embedUrl, server.serverName, _currentCategory);
            } else if (servers.isNotEmpty) {
              _alternateCategoryAvailable = _currentCategory == 'sub' ? 'dub' : 'sub';
            }
          }
        }
        return null;
      }

      if (server.embedUrl == 'beta_cno_fallback' || server.serverName.contains('Beta Cno')) {
        final anime = _currentAnime;
        if (anime == null) return null;
        return await _liveActionService.resolveBetaCnoAnimeFallback(
          anime: anime,
          episodeNumber: episode.number,
          category: _currentCategory,
        );
      }

      if (server.embedUrl.startsWith('http')) {
        return await _scraper.extractStream(
          server.embedUrl,
          server.serverName,
          _currentCategory,
        );
      }
    } catch (_) {}
    return null;
  }

  /// Select an episode and fetch stream sources honoring user's preferred default server + multi-source failover
  Future<void> selectEpisode(Episode episode) async {
    final reqId = ++_extractRequestId;
    _currentEpisode = episode;
    _isLoadingStream = true;
    _errorMessage = null;
    _alternateCategoryAvailable = null;
    _activeVideoUrl = null;
    _currentStream = null;
    _subtitles = [];
    _openSubtitleTracks = const [];
    _selectedSubtitleTrack = null;
    _currentSubtitleText = null;
    if (_externalLiveActionItem == null && _externalNsfwVideoItem == null) {
      _buildDefaultServers();
    }
    notifyListeners();

    try {
      // External catalog stream resolution (Live Action / gated 18+ Video)
      if (_externalLiveActionItem != null) {
        final laEp = _externalLiveActionEpisodes.firstWhere(
          (e) => e.number == episode.number,
          orElse: () => LiveActionEpisode(
            id: '${episode.number}',
            number: episode.number,
            title: episode.title,
          ),
        );
        final resolved = await _liveActionService.resolveEpisodeStream(
          _externalLiveActionItem!,
          laEp,
        );
        if (_disposed || reqId != _extractRequestId) return;
        _cachedLiveActionSources = resolved.sources;
        if (resolved.sources.isNotEmpty) {
          final first = resolved.sources.first;
          _servers = resolved.sources
              .map((s) => HiAnimeServer(
                    serverName: s.serverName,
                    category: s.category,
                    embedUrl: s.masterUrl,
                  ))
              .toList();
          _currentServer = _servers.first;
          await _activateStream(first, reqId);
        } else {
          final isUnrel = LiveActionService.isUnreleasedOrTheatrical(_externalLiveActionItem!);
          final relLabel = _externalLiveActionItem!.releaseDate.isNotEmpty
              ? _externalLiveActionItem!.releaseDate
              : _externalLiveActionItem!.year;
          _errorMessage = isUnrel
              ? '"${_externalLiveActionItem!.title}"${relLabel.isNotEmpty ? " ($relLabel)" : ""} is not yet released digitally on streaming servers.'
              : 'No active streaming mirror found for "${_externalLiveActionItem!.title}" Ep ${episode.number}.';
        }
        return;
      }

      if (_externalNsfwVideoItem != null) {
        final streams = await _nsfwService.resolveNsfwVideoStreams(
          _externalNsfwVideoItem!,
          includeNsfw: true,
        );
        if (_disposed || reqId != _extractRequestId) return;
        _cachedNsfwSources = streams;
        if (streams.isNotEmpty) {
          final first = streams.first;
          _servers = streams
              .map((s) => HiAnimeServer(
                    serverName: s.serverName,
                    category: s.category,
                    embedUrl: s.masterUrl,
                  ))
              .toList();
          _currentServer = _servers.first;
          await _activateStream(first, reqId, loadSubtitles: false);
        } else {
          _errorMessage = 'Could not extract video stream for this post.';
        }
        return;
      }

      // Check if anime or specific episode hasn't released yet
      if (_currentAnime != null && _currentAnime!.isEpisodeUnreleased(episode.number)) {
        final dateStr = _currentAnime!.releaseDateLabel;
        _errorMessage = _currentAnime!.isUpcoming
            ? 'This ${_currentAnime!.format.toLowerCase()} is not yet released${dateStr != null ? " (Expected: $dateStr)" : ""}.'
            : 'Episode ${episode.number} is not yet released.';
        return;
      }

      // 1. Resolve MAL ID if missing
      int? malId = _currentAnime?.malId;
      if (malId == null && _aniListService != null && _currentAnime != null) {
        try {
          final details = await _aniListService.getDetails(_currentAnime!.id);
          if (details != null) {
            _currentAnime = details;
            malId = details.malId;
            if (details.isEpisodeUnreleased(episode.number)) {
              final dateStr = details.releaseDateLabel;
              _errorMessage = details.isUpcoming
                  ? 'This ${details.format.toLowerCase()} is not yet released${dateStr != null ? " (Expected: $dateStr)" : ""}.'
                  : 'Episode ${episode.number} is not yet released.';
              return;
            }
          }
        } catch (_) {}
      }

      // 2. Try servers in order (starting with user's preferred default provider).
      // If a server only returns a lower-resolution/CAM print (no 720p/1080p),
      // keep it as fallback and check remaining servers for a true HD stream.
      bool isHdStream(StreamSource s) =>
          s.qualities.containsKey('1080p') || s.qualities.containsKey('720p');

      StreamSource? stream;
      StreamSource? fallbackStream;
      HiAnimeServer? fallbackServer;

      for (final server in _servers) {
        if (_disposed || reqId != _extractRequestId) return;
        if (server.embedUrl == 'beta_cno_fallback' &&
            fallbackStream != null &&
            _preferredServerName != 'Beta Cno (Fallback)') {
          continue;
        }
        final candidate = await _tryExtractForServer(server, episode, malId);
        if (_disposed || reqId != _extractRequestId) return;
        if (candidate != null && candidate.masterUrl.isNotEmpty) {
          if (isHdStream(candidate)) {
            stream = candidate;
            _currentServer = server;
            break;
          } else if (fallbackStream == null) {
            fallbackStream = candidate;
            fallbackServer = server;
          }
        }
      }

      if (stream == null && fallbackStream != null) {
        stream = fallbackStream;
        _currentServer = fallbackServer;
      }

      if (stream != null) {
        if (_disposed || reqId != _extractRequestId) return;
        await _activateStream(stream, reqId, malId: malId, loadAniSkip: true);
      } else {
        final anime = _currentAnime;
        final nowYear = DateTime.now().year;
        final isRecentMovie = anime != null &&
            anime.format.toUpperCase().contains('MOVIE') &&
            (anime.isInTheatricalWindow ||
                (anime.seasonYear != null && anime.seasonYear! >= nowYear - 1));
        final isShortOna = anime != null &&
            anime.format.toUpperCase() == 'ONA' &&
            (anime.duration == null || anime.duration! <= 5);
        if (_alternateCategoryAvailable != null) {
          _errorMessage =
              '${_currentCategory.toUpperCase()} stream is unavailable for Episode ${episode.number} (only ${_alternateCategoryAvailable!.toUpperCase()} exists on servers).';
        } else if (isRecentMovie) {
          _errorMessage =
              'This movie (${anime.releaseDateLabel ?? anime.seasonYear}) is not yet available on streaming servers (likely still in theatrical/pre-digital window).';
        } else if (isShortOna) {
          _errorMessage =
              'Episode ${episode.number} of "${anime.displayTitle}" (short ONA) is not indexed on streaming servers.';
        } else if (anime != null && anime.status.toUpperCase().contains('RELEASING') && episode.number > 100) {
          _errorMessage =
              'Episode ${episode.number} may not be released/subbed on streaming servers yet.';
        } else {
          _errorMessage = 'Could not extract video stream for Episode ${episode.number}.';
        }
      }
    } catch (e) {
      _errorMessage = 'Error loading stream: $e';
    } finally {
      if (!_disposed) {
        _isLoadingStream = false;
        notifyListeners();
      }
    }
  }

  /// Update video playback position to sync subtitles
  void updatePosition(Duration position) {
    if (!_subtitlesEnabled || _subtitles.isEmpty) {
      if (_currentSubtitleText != null) {
        _currentSubtitleText = null;
        notifyListeners();
      }
      return;
    }

    final adjusted = position + Duration(milliseconds: _subtitleOffsetMs);
    final queryPos = adjusted < Duration.zero ? Duration.zero : adjusted;

    SubtitleCue? activeCue;
    for (final cue in _subtitles) {
      if (cue.isActiveAt(queryPos)) {
        activeCue = cue;
        break;
      }
    }

    final newText = activeCue?.text;
    if (newText != _currentSubtitleText) {
      _currentSubtitleText = newText;
      notifyListeners();
    }
  }

  /// Adjust subtitle timing offset in milliseconds (`-30000` to `+30000`)
  void setSubtitleOffsetMs(int offsetMs) {
    final clamped = offsetMs.clamp(-30000, 30000);
    if (_subtitleOffsetMs == clamped) return;
    _subtitleOffsetMs = clamped;
    notifyListeners();
  }

  /// Toggle subtitles ON/OFF
  void toggleSubtitles([bool? enable]) {
    _subtitlesEnabled = enable ?? !_subtitlesEnabled;
    if (!_subtitlesEnabled) {
      _currentSubtitleText = null;
    }
    notifyListeners();
  }

  /// Switch subtitle provider (`all`, `builtin`, `opensubtitles`, `opensubtitles_rest`, `yify`)
  Future<void> setSubtitleProvider(String provider) async {
    if (_subtitleProvider == provider) return;
    _subtitleProvider = provider;
    notifyListeners();

    if (provider != 'builtin' &&
        _openSubtitleTracks.isEmpty &&
        (_currentAnime != null || _externalLiveActionItem != null)) {
      await _fetchOpenSubtitlesNonBlocking(
        _extractRequestId,
        autoSelectIfEmpty: true,
      );
    }

    final list = availableSubtitles;
    if (list.isNotEmpty) {
      final stillValid = _selectedSubtitleTrack != null &&
          list.any((t) => t.file == _selectedSubtitleTrack!.file);
      if (!stillValid) {
        final preferred = _pickPreferredTrack(list);
        await selectSubtitleTrack(preferred);
      }
    }
  }

  /// Switch subtitle track / language
  Future<void> selectSubtitleTrack(SubtitleTrack track) async {
    _subtitlesEnabled = true;
    _selectedSubtitleTrack = track;
    _currentSubtitleText = null;
    _subtitles = [];
    notifyListeners();

    if (track.file.isNotEmpty) {
      final headers = track.provider == 'builtin'
          ? (_currentStream?.headers ?? const <String, String>{})
          : const <String, String>{};
      final cues = await _subtitleService.loadSubtitles(track.file, headers: headers);
      if (_disposed) return;
      _subtitles = cues;
      notifyListeners();
    }
  }

  /// Manual interactive SubSearch query triggered from Player Settings / Audio & Subtitles UI.
  Future<List<SubtitleTrack>> searchSubtitlesManually({
    required String query,
    int? season,
    int? episode,
    bool isMovie = false,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    _isLoadingOpenSubtitles = true;
    notifyListeners();
    try {
      final results = await _subtitleService.searchSubtitlesManual(
        query: trimmed,
        season: isMovie ? null : (season ?? 1),
        episode: isMovie ? null : (episode ?? 1),
        isMovie: isMovie,
      );
      if (results.isNotEmpty) {
        final seen = <String>{};
        final merged = <SubtitleTrack>[];
        for (final t in [...results, ..._openSubtitleTracks]) {
          if (t.file.isNotEmpty && seen.add(t.file)) {
            merged.add(t);
          }
        }
        _openSubtitleTracks = merged;
        if (_subtitleProvider == 'builtin') {
          _subtitleProvider = 'all';
        }
      }
      return results;
    } catch (_) {
      return const [];
    } finally {
      _isLoadingOpenSubtitles = false;
      notifyListeners();
    }
  }

  static final RegExp _englishTrackRegex =
      RegExp(r'(?:^|[^a-z])(english|eng|en)(?:[^a-z]|$)');

  /// Returns true when [track] represents an English subtitle track.
  static bool isEnglishSubtitleTrack(SubtitleTrack track) {
    final lower = track.label.trim().toLowerCase();
    return _englishTrackRegex.hasMatch(lower);
  }

  SubtitleTrack? pickPreferredEnglishTrack(List<SubtitleTrack> tracks) {
    final english = tracks.where(isEnglishSubtitleTrack).toList();
    if (english.isEmpty) return null;
    return _pickPreferredTrack(english);
  }

  Future<bool> _selectFirstWorkingEnglishTrack(List<SubtitleTrack> tracks) async {
    final remaining = tracks.where(isEnglishSubtitleTrack).toList();
    if (remaining.isEmpty) return false;
    final ordered = <SubtitleTrack>[];
    while (remaining.isNotEmpty && ordered.length < 3) {
      final best = _pickPreferredTrack(remaining);
      ordered.add(best);
      remaining.remove(best);
    }
    for (final cand in ordered) {
      await selectSubtitleTrack(cand);
      if (_subtitles.isNotEmpty) return true;
    }
    _selectedSubtitleTrack = null;
    _subtitles = [];
    _currentSubtitleText = null;
    notifyListeners();
    return false;
  }

  SubtitleTrack _pickPreferredTrack(List<SubtitleTrack> tracks) {
    int scoreTrack(SubtitleTrack s) {
      final lower = s.label.toLowerCase();
      int score = 0;
      if (lower.contains('english') || lower == 'en' || lower.startsWith('eng')) {
        score += 100;
      }
      if (!lower.contains('forced')) score += 20;
      if (!lower.contains('sdh') && !lower.contains('hearing')) score += 15;
      if (lower.contains('web') ||
          lower.contains('nf') ||
          lower.contains('amzn') ||
          lower.contains('dsnp') ||
          lower.contains('atvp') ||
          lower.contains('hulu')) {
        score += 10;
      }
      score += switch (s.provider) {
        'builtin' => 12,
        'cno' => 10,
        'gestdown' => 9,
        'cc_edatribe' => 8,
        'subsource' => 7,
        'opensubtitles' => 4,
        _ => 2,
      };
      return score;
    }

    var best = tracks.first;
    var bestScore = scoreTrack(best);
    for (final t in tracks.skip(1)) {
      final sc = scoreTrack(t);
      if (sc > bestScore) {
        bestScore = sc;
        best = t;
      }
    }
    return best;
  }

  /// Switch SUB / DUB category
  Future<void> setCategory(String category) async {
    if (_currentCategory == category) return;
    _currentCategory = category;
    notifyListeners();
    if (_currentEpisode != null) {
      await selectEpisode(_currentEpisode!);
    }
  }

  /// Switch Quality (e.g. '1080p', '720p', '360p', 'auto')
  void setQuality(String quality) {
    if (_selectedQuality == quality || _currentStream == null) return;
    _selectedQuality = quality;
    _applyQuality(_currentStream!, quality);
    notifyListeners();
  }

  Future<void> _activateStream(
    StreamSource rawStream,
    int reqId, {
    bool loadSubtitles = true,
    bool loadAniSkip = false,
    int? malId,
  }) async {
    final effectiveStream = await HlsProxyService.instance.wrapStreamIfNeeded(rawStream);
    if (_disposed || reqId != _extractRequestId) return;
    _currentStream = effectiveStream;
    _applyQuality(effectiveStream, _selectedQuality);
    if (loadAniSkip) {
      _loadAniSkip(malId, _currentEpisode?.number ?? 1);
    }
    if (loadSubtitles) {
      _loadSubtitlesNonBlocking(effectiveStream, reqId);
    }
  }

  void _applyQuality(StreamSource stream, String quality) {
    if (quality == 'auto') {
      _activeVideoUrl = stream.masterUrl.isNotEmpty
          ? stream.masterUrl
          : stream.defaultStreamUrl;
    } else if (stream.qualities.containsKey(quality)) {
      _activeVideoUrl = stream.qualities[quality];
    } else if (quality == '1080p' && stream.qualities.containsKey('720p')) {
      _activeVideoUrl = stream.qualities['720p'];
    } else if (stream.qualities.containsKey('720p')) {
      _activeVideoUrl = stream.qualities['720p'];
    } else {
      _activeVideoUrl = stream.defaultStreamUrl;
    }
  }

  /// Switch Streaming Server (e.g. MegaPlay, AnimeGG, Vidstream-1, Gogo-1)
  Future<void> switchServer(HiAnimeServer server) async {
    if (_currentEpisode == null) return;
    final reqId = ++_extractRequestId;
    _isLoadingStream = true;
    _errorMessage = null;
    _alternateCategoryAvailable = null;
    // Drop the active buffering URL right away so the player stops hogging bandwidth and shows loading immediately
    _activeVideoUrl = null;
    _currentStream = null;
    _subtitles = [];
    _openSubtitleTracks = const [];
    _selectedSubtitleTrack = null;
    _currentSubtitleText = null;
    notifyListeners();

    try {
      if (_externalLiveActionItem != null) {
        StreamSource? match = _cachedLiveActionSources
            .where((s) =>
                s.serverName == server.serverName || s.masterUrl == server.embedUrl)
            .firstOrNull;
        if (match == null) {
          final laEp = _externalLiveActionEpisodes.firstWhere(
            (e) => e.number == _currentEpisode!.number,
            orElse: () => LiveActionEpisode(
              id: '${_currentEpisode!.number}',
              number: _currentEpisode!.number,
              title: _currentEpisode!.title,
            ),
          );
          final resolved = await _liveActionService.resolveEpisodeStream(
            _externalLiveActionItem!,
            laEp,
          );
          if (_disposed || reqId != _extractRequestId) return;
          _cachedLiveActionSources = resolved.sources;
          match = resolved.sources
              .where((s) => s.serverName == server.serverName)
              .firstOrNull ??
              resolved.sources.firstOrNull;
        }
        if (match != null && match.masterUrl.isNotEmpty) {
          _currentServer = server;
          await _activateStream(match, reqId);
        } else {
          _errorMessage = 'Mirror ${server.serverName} unavailable. Try another mirror.';
        }
        return;
      }

      if (_externalNsfwVideoItem != null && _cachedNsfwSources.isNotEmpty) {
        final match = _cachedNsfwSources
            .where((s) =>
                s.serverName == server.serverName || s.masterUrl == server.embedUrl)
            .firstOrNull;
        if (match != null && match.masterUrl.isNotEmpty) {
          _currentServer = server;
          await _activateStream(match, reqId, loadSubtitles: false);
        } else {
          _errorMessage = 'Mirror ${server.serverName} unavailable.';
        }
        return;
      }

      final candidate = await _tryExtractForServer(
        server,
        _currentEpisode!,
        _currentAnime?.malId,
      );
      if (_disposed || reqId != _extractRequestId) return;

      if (candidate != null && candidate.masterUrl.isNotEmpty) {
        _currentServer = server;
        await _activateStream(
          candidate,
          reqId,
          malId: _currentAnime?.malId,
          loadAniSkip: true,
        );
      } else {
        _errorMessage = _alternateCategoryAvailable != null
            ? '${_currentCategory.toUpperCase()} unavailable on ${server.serverName}. Try another server or switch to ${_alternateCategoryAvailable!.toUpperCase()}.'
            : 'Server ${server.serverName} unavailable. Try another server.';
      }
    } catch (e) {
      if (reqId == _extractRequestId) {
        _errorMessage = 'Failed to switch server: $e';
      }
    } finally {
      if (!_disposed && reqId == _extractRequestId) {
        _isLoadingStream = false;
        notifyListeners();
      }
    }
  }

  /// Fetch & parse VTT/ASS/SRT subtitles asynchronously so video playback initializes immediately.
  Future<void> _loadSubtitlesNonBlocking(StreamSource stream, int reqId) async {
    if (_disposed || reqId != _extractRequestId) return;
    final subs = stream.subtitles;
    if (_externalLiveActionItem != null || subs.isEmpty || _subtitleProvider != 'builtin') {
      _fetchOpenSubtitlesNonBlocking(
        reqId,
        autoSelectIfEmpty: subs.isEmpty || _subtitleProvider != 'builtin',
      );
    }
    if (subs.isEmpty || (_subtitleProvider != 'all' && _subtitleProvider != 'builtin')) {
      return;
    }

    final subTrack = pickPreferredEnglishTrack(subs);
    if (subTrack == null) {
      _selectedSubtitleTrack = null;
      _subtitles = [];
      _currentSubtitleText = null;
      notifyListeners();
      if (_openSubtitleTracks.isNotEmpty) {
        await _selectFirstWorkingEnglishTrack(_openSubtitleTracks);
        if (_disposed) return;
      }
      return;
    }
    _selectedSubtitleTrack = subTrack;
    if (subTrack.file.isEmpty) return;
    try {
      var loaded = await _subtitleService.loadSubtitles(subTrack.file, headers: stream.headers);
      if (_disposed || reqId != _extractRequestId) return;
      if (loaded.isEmpty && subs.length > 1) {
        for (final alt in subs) {
          if (_disposed || reqId != _extractRequestId) return;
          if (alt.file == subTrack.file || alt.file.isEmpty) continue;
          final candidateCues = await _subtitleService.loadSubtitles(alt.file, headers: stream.headers);
          if (_disposed || reqId != _extractRequestId) return;
          if (candidateCues.isNotEmpty) {
            _selectedSubtitleTrack = alt;
            loaded = candidateCues;
            break;
          }
        }
      }
      if (!_disposed && reqId == _extractRequestId && _currentStream?.masterUrl == stream.masterUrl) {
        _subtitles = loaded;
        // If all built-in tracks failed to produce cues, auto-select working external track if ready
        if (_subtitles.isEmpty && _openSubtitleTracks.isNotEmpty) {
          await _selectFirstWorkingEnglishTrack(_openSubtitleTracks);
          if (_disposed) return;
          return;
        }
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> _fetchOpenSubtitlesNonBlocking(
    int reqId, {
    bool autoSelectIfEmpty = true,
  }) async {
    if (_disposed || reqId != _extractRequestId) return;
    final title = _externalLiveActionItem?.title ?? _currentAnime?.title ?? '';
    if (title.trim().isEmpty) return;
    _isLoadingOpenSubtitles = true;
    notifyListeners();
    try {
      final isMovie =
          (_externalLiveActionItem?.status.toUpperCase().contains('MOVIE') ?? false) ||
          (_externalLiveActionItem?.id.startsWith('cc_movie_') ?? false) ||
          (_externalLiveActionItem?.id.startsWith('watch-movie/') ?? false) ||
          (_externalLiveActionItem?.detailSlug.contains('/movie/') ?? false) ||
          (_externalLiveActionItem?.detailSlug.contains('/watch-movie/') ?? false) ||
          (_episodes.length <= 1 && _currentAnime?.format == 'MOVIE');
      final rawEpNum = _currentEpisode?.number ?? 1;
      final matchedLaEp = _externalLiveActionEpisodes
          .where((e) => e.number == rawEpNum)
          .firstOrNull;
      final epIdMatch = RegExp(r'^s0*(\d+)_e0*(\d+)$').firstMatch(
        matchedLaEp?.id ?? _currentEpisode?.id ?? '',
      );
      final epNum = int.tryParse(epIdMatch?.group(2) ?? '') ?? (rawEpNum > 0 ? rawEpNum : 1);
      final seasonFromTitle = RegExp(
        r'\b(?:season|series|s)\s*(\d+)\b',
        caseSensitive: false,
      ).firstMatch(title);
      final seasonNum = int.tryParse(epIdMatch?.group(1) ?? seasonFromTitle?.group(1) ?? '') ?? 1;
      final year = _currentAnime?.seasonYear ?? int.tryParse(_externalLiveActionItem?.year ?? '');

      String? imdbId;
      String? tmdbId;
      final src = _externalLiveActionItem?.source;
      if (src == 'beta_cno' || src == 'cinecat') {
        tmdbId = _externalLiveActionItem!.detailSlug.isNotEmpty
            ? _externalLiveActionItem!.detailSlug
            : _externalLiveActionItem!.id;
        imdbId = await _liveActionService.fetchImdbIdForTmdb(
          tmdbId,
          isMovie: isMovie,
        );
        if (_disposed || reqId != _extractRequestId) return;
      } else if (_externalLiveActionItem?.id.startsWith('cc_') ?? false) {
        tmdbId = _externalLiveActionItem!.id;
      }

      final found = await _subtitleService.fetchMultiProviderSubtitles(
        title: title,
        season: seasonNum,
        episode: epNum,
        isMovie: isMovie,
        year: year,
        imdbId: imdbId,
        tmdbId: tmdbId,
      );
      if (_disposed || reqId != _extractRequestId) return;
      _openSubtitleTracks = found;
      _isLoadingOpenSubtitles = false;
      notifyListeners();

      final filtered = availableSubtitles;
      final selectedIsNonEnglish = _selectedSubtitleTrack != null &&
          !isEnglishSubtitleTrack(_selectedSubtitleTrack!);
      if (autoSelectIfEmpty &&
          filtered.isNotEmpty &&
          (_subtitles.isEmpty ||
              _selectedSubtitleTrack == null ||
              selectedIsNonEnglish ||
              (_subtitleProvider != 'all' && _subtitleProvider != 'builtin'))) {
        await _selectFirstWorkingEnglishTrack(filtered);
        if (_disposed) return;
      }
    } catch (_) {
      if (!_disposed && reqId == _extractRequestId) {
        _isLoadingOpenSubtitles = false;
        notifyListeners();
      }
    }
  }

  /// Automatically switch to the next available server in the list
  Future<bool> switchToNextServer() async {
    if (_servers.length <= 1) return false;
    final currentIndex = _servers.indexWhere(
      (s) => s.serverName == _currentServer?.serverName,
    );
    final nextIndex = (currentIndex + 1) % _servers.length;
    final nextServer = _servers[nextIndex];
    await switchServer(nextServer);
    return _currentStream != null;
  }

  /// Play next episode
  Future<void> playNextEpisode() async {
    final next = nextEpisode;
    if (next != null) {
      await selectEpisode(next);
    }
  }

  /// Play a locally downloaded episode offline without hitting scrapers.
  void playOfflineEpisode({
    required Anime anime,
    required int episodeNumber,
    required String localFilePath,
    String category = 'sub',
  }) {
    _currentAnime = anime;
    _currentCategory = category;
    _errorMessage = null;
    _alternateCategoryAvailable = null;
    _isLoadingEpisodes = false;
    _isLoadingStream = false;
    _subtitles = [];
    _currentSubtitleText = null;
    _buildDefaultServers();

    final ep = Episode(
      id: 'offline-$episodeNumber',
      number: episodeNumber,
      title: 'Episode $episodeNumber (Offline)',
    );
    _episodes = [ep];
    _currentEpisode = ep;
    _currentServer = HiAnimeServer(
      serverName: 'Offline Storage',
      category: category,
      embedUrl: 'offline_file',
    );
    _currentStream = StreamSource(
      serverName: 'Offline Storage',
      category: category,
      masterUrl: localFilePath,
      qualities: {'auto': localFilePath},
      subtitles: const [],
    );
    _activeVideoUrl = localFilePath;
    _loadAniSkip(anime.malId, episodeNumber);
    notifyListeners();
  }

  /// Fetch AniSkip OP/ED intervals non-blockingly and merge into the active stream.
  Future<void> _loadAniSkip(int? malId, int episodeNumber) async {
    if (_disposed || malId == null || _currentStream == null) return;
    final targetStreamUrl = _currentStream!.masterUrl;
    final intervals = await _aniSkipService.getSkipTimes(
      malId: malId,
      episodeNumber: episodeNumber,
    );
    if (_disposed ||
        intervals.isEmpty ||
        _currentStream == null ||
        _currentStream!.masterUrl != targetStreamUrl) {
      return;
    }

    final merged = List<SkipInterval>.from(_currentStream!.skipIntervals);
    for (final interval in intervals) {
      final hasSameType = merged.any((m) => m.type == interval.type);
      if (!hasSameType) {
        merged.add(interval);
      }
    }
    if (merged.length != _currentStream!.skipIntervals.length) {
      _currentStream = _currentStream!.copyWith(skipIntervals: merged);
      notifyListeners();
    }
  }
}
