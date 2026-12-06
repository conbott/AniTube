import 'dart:async';
import 'dart:io' show File, FileMode, Platform;
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';
import 'package:fvp/fvp.dart' as fvp;
import 'package:cached_network_image/cached_network_image.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/anime.dart';
import '../../core/models/episode.dart';
import '../../core/models/stream_source.dart';
import '../../core/services/mal_score_service.dart';
import '../../core/services/platform_window_service.dart';
import '../../providers/player_provider.dart';
import '../../providers/history_provider.dart';
import '../../providers/bookmark_provider.dart';
import '../../providers/settings_provider.dart';
import '../../providers/download_provider.dart';
import '../widgets/horizontal_fade_scroll_bar.dart';

void _logPlayer(String msg) {
  try {
    File('startup_error.log').writeAsStringSync('[Player] $msg\n', mode: FileMode.append);
  } catch (_) {}
}

class PlayerScreen extends StatefulWidget {
  final Anime anime;
  final int initialEpisodeNumber;
  final String? offlineFilePath;
  @visibleForTesting
  final VideoPlayerController? debugController;

  const PlayerScreen({
    super.key,
    required this.anime,
    this.initialEpisodeNumber = 1,
    this.offlineFilePath,
    this.debugController,
  });

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  final GlobalKey _videoSurfaceKey = GlobalKey();
  VideoPlayerController? _controller;
  bool _showControls = true;
  Timer? _hideTimer;
  Timer? _historyTimer;
  Timer? _stallTimer;
  Duration _lastStallPos = Duration.zero;
  bool _isStalledBuffering = false;
  bool _isFullscreen = false;
  bool _fullscreenZoomCrop = false;
  Duration _savedPosition = Duration.zero;
  String? _loadedUrl;
  int? _loadedEpisodeNumber;
  int? _currentAnimeId;
  String? _initErrorUrl;
  String? _initErrorText;
  final Set<String> _autoFailedOverUrls = {};
  final ScrollController _episodeScrollController = ScrollController();
  final TextEditingController _episodeSearchController = TextEditingController();
  int _selectedMainTab = 1; // 0: OVERVIEW, 1: EPISODES, 2: SEASONS (Animo Fanz style)
  bool _isDescending = false;
  bool _isEpisodeListView = true; // Default to YouTube/Animo Fanz thumbnail list view
  String _episodeSearchQuery = '';
  int? _selectedSeasonFilter;
  int _selectedRelationTab = 0;
  bool _descExpanded = true;
  bool _detailsExpanded = true;
  bool _genresExpanded = true;
  bool _relationsExpanded = true;
  bool _charactersExpanded = true;
  String _vaLanguage = 'JP'; // 'JP' or 'EN'
  DateTime? _lastWatchTick;
  Color _subtitleColor = Colors.white; // Default crisp white, customizable in player settings
  double _subtitleFontSize = 30.0; // High legibility default (30px)
  int _subtitleBgStyle = 0; // 0: Text outline shadow (KotoPlay style), 1: Semi-transparent box, 2: Solid black
  double _currentVolume = 1.0;
  double _previousVolume = 1.0;
  double _volumeBoost = 1.0;
  double _playbackSpeed = 1.0;
  final FocusNode _playerFocusNode = FocusNode();
  Timer? _osdTimer;
  String? _keyboardOsdText;
  bool _lastIsPlaying = false;
  bool _lastIsBuffering = false;
  bool _lastHasError = false;
  bool _lastIsInitialized = false;
  bool _completedTriggered = false;
  PlayerProvider? _playerProvider;
  HistoryProvider? _historyProvider;
  SettingsProvider? _settingsProvider;

  @override
  void initState() {
    super.initState();
    _currentAnimeId = widget.anime.id;
    if (widget.debugController != null) {
      _controller = widget.debugController;
      return;
    }
    // Synchronously stop previous anime playback so it NEVER auto-plays when opening a new anime
    final player = Provider.of<PlayerProvider>(context, listen: false);
    if (player.currentAnime?.id != widget.anime.id) {
      player.stop();
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final settings = _settingsProvider ?? Provider.of<SettingsProvider>(context, listen: false);
      final history = _historyProvider ?? Provider.of<HistoryProvider>(context, listen: false);
      final historyItem = history.getHistoryForAnime(widget.anime.id);

      int epToPlay = widget.initialEpisodeNumber;
      if (historyItem != null && historyItem.episodeNumber > 0) {
        if (!historyItem.isCompleted) {
          if (widget.initialEpisodeNumber == 1 ||
              widget.initialEpisodeNumber == historyItem.episodeNumber) {
            epToPlay = historyItem.episodeNumber;
            _savedPosition = historyItem.positionMs > 3000
                ? Duration(milliseconds: historyItem.positionMs)
                : Duration.zero;
          }
        } else if (widget.initialEpisodeNumber == 1 && historyItem.episodeNumber > 1) {
          epToPlay = historyItem.episodeNumber;
          _savedPosition = Duration.zero;
        }
      }

      if (widget.offlineFilePath != null && File(widget.offlineFilePath!).existsSync()) {
        player.playOfflineEpisode(
          anime: widget.anime,
          episodeNumber: epToPlay,
          localFilePath: widget.offlineFilePath!,
          category: settings.defaultCategory,
        );
        return;
      }

      player.loadAnime(
        widget.anime,
        targetEpisodeNumber: epToPlay,
        preferredCategory: settings.defaultCategory,
        preferredQuality: settings.defaultQuality,
        preferredServer: settings.defaultProvider,
        preferredSubtitleProvider: settings.defaultSubtitleProvider,
        autoPlay: false, // Do not auto-play on opening anime
      );
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _playerProvider = Provider.of<PlayerProvider>(context, listen: false);
    _historyProvider = Provider.of<HistoryProvider>(context, listen: false);
    _settingsProvider = Provider.of<SettingsProvider>(context, listen: false);
  }

  void _startHideTimer() {
    _hideTimer?.cancel();
    if (!mounted) return;
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _controller != null && _controller!.value.isPlaying) {
        setState(() => _showControls = false);
      }
    });
  }

  void _setupController(String url, Map<String, String> headers) {
    // Ensure Referer & User-Agent are NEVER empty, preventing 403 Forbidden
    final effectiveHeaders = Map<String, String>.from(headers);
    if (!effectiveHeaders.containsKey('Referer') || effectiveHeaders['Referer']!.isEmpty) {
      if (url.contains('megaplay') || url.contains('akirax') || url.contains('buzz')) {
        effectiveHeaders['Referer'] = 'https://megaplay.buzz/';
      } else if (url.contains('dramahot') || url.contains('zoko') || url.contains('drama1')) {
        effectiveHeaders['Referer'] = 'https://zokoanime.video/';
      } else if (url.contains('megacloud') || url.contains('vidstream') || url.contains('hianime')) {
        effectiveHeaders['Referer'] = 'https://megacloud.tv/';
      } else {
        effectiveHeaders['Referer'] = 'https://zokoanime.video/';
      }
    }
    if (!effectiveHeaders.containsKey('User-Agent') || effectiveHeaders['User-Agent']!.isEmpty) {
      effectiveHeaders['User-Agent'] =
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';
    }

    _logPlayer('Setting up controller for URL: $url with headers: $effectiveHeaders');
    _controller?.dispose();
    final isLocalFile = url.startsWith('file://') || File(url).existsSync();
    if (isLocalFile) {
      final localPath = url.startsWith('file://') ? Uri.parse(url).toFilePath() : url;
      _controller = VideoPlayerController.file(File(localPath));
    } else {
      _controller = VideoPlayerController.networkUrl(
        Uri.parse(url),
        httpHeaders: effectiveHeaders,
      );
    }

    _initErrorUrl = null;
    _initErrorText = null;
    _controller!.initialize().timeout(const Duration(seconds: 24)).then((_) async {
      _logPlayer('Controller initialized successfully! Duration: ${_controller?.value.duration}');
      if (!mounted) return;
      try {
        // Low 300ms min-buffer prevents frequent buffering stalls while pre-caching up to 45s ahead
        _controller!.setBufferRange(min: 300, max: 45000, drop: false);
      } catch (_) {}
      setState(() {
        _isStalledBuffering = false;
        _initErrorUrl = null;
        _initErrorText = null;
        _lastStallPos = Duration.zero;
        _lastIsInitialized = true;
        _lastIsPlaying = true;
        _completedTriggered = false;
      });
      final targetResume = _savedPosition;
      _savedPosition = Duration.zero;
      await _controller!.play();
      if (targetResume > const Duration(seconds: 3) &&
          targetResume < _controller!.value.duration) {
        await _controller!.seekTo(targetResume);
        // fvp/mdk occasionally resets to 0ms as packet demuxing starts; verify & re-seek
        Future.delayed(const Duration(milliseconds: 380), () {
          if (!mounted || _controller == null || !_controller!.value.isInitialized) return;
          if (_controller!.value.position < targetResume - const Duration(seconds: 4)) {
            _controller!.seekTo(targetResume);
          }
        });
        final mins = targetResume.inMinutes;
        final secs = (targetResume.inSeconds % 60).toString().padLeft(2, '0');
        _showKeyboardOsd('Resumed at $mins:$secs');
      }
      _startHideTimer();
      _startHistoryTracking();
      _startStallDetector();
    }).catchError((err) async {
      _logPlayer('Controller initialization error or timeout: $err');
      debugPrint('Video player init error: $err');
      if (!mounted) return;
      final player = Provider.of<PlayerProvider>(context, listen: false);
      if (player.activeVideoUrl == url &&
          player.servers.length > 1 &&
          _autoFailedOverUrls.add(url)) {
        final switched = await player.switchToNextServer();
        if (switched || !mounted) return;
      }
      if (!mounted) return;
      setState(() {
        _isStalledBuffering = false;
        _initErrorUrl = url;
        _initErrorText = 'Mirror timed out or could not load stream.';
      });
    });

    _controller!.addListener(() {
      if (!mounted || _controller == null) return;
      final val = _controller!.value;
      bool needsDiscreteRebuild = false;

      if (val.isInitialized) {
        if (val.position != _lastStallPos && _isStalledBuffering) {
          _isStalledBuffering = false;
          needsDiscreteRebuild = true;
        }
        final player = Provider.of<PlayerProvider>(context, listen: false);
        player.updatePosition(val.position);
      }

      if (val.isPlaying != _lastIsPlaying ||
          val.isBuffering != _lastIsBuffering ||
          val.hasError != _lastHasError ||
          val.isInitialized != _lastIsInitialized) {
        if (val.isPlaying != _lastIsPlaying) {
          PlatformWindowService.setPreventSleep(val.isPlaying);
          if (val.isPlaying) {
            _lastWatchTick = DateTime.now();
          } else {
            _lastWatchTick = null;
          }
        }
        _lastIsPlaying = val.isPlaying;
        _lastIsBuffering = val.isBuffering;
        _lastHasError = val.hasError;
        _lastIsInitialized = val.isInitialized;
        needsDiscreteRebuild = true;
      }

      if (needsDiscreteRebuild) {
        setState(() {});
      }

      if (val.hasError) {
        PlatformWindowService.setPreventSleep(false);
        _logPlayer('Controller listener reported error: ${val.errorDescription}');
        _initErrorUrl = url;
        _initErrorText = val.errorDescription ?? 'Failed to decode video stream';
      }

      // Auto-next episode once when playback completes
      if (!_completedTriggered &&
          val.isInitialized &&
          val.duration > Duration.zero &&
          val.position >= val.duration) {
        _completedTriggered = true;
        final settings = Provider.of<SettingsProvider>(context, listen: false);
        if (settings.autoPlayNext) {
          final player = Provider.of<PlayerProvider>(context, listen: false);
          if (player.hasNextEpisode) {
            player.playNextEpisode();
          }
        }
      }
    });
  }

  void _startStallDetector() {
    _stallTimer?.cancel();
    _stallTimer = Timer.periodic(const Duration(milliseconds: 2500), (_) {
      if (!mounted || _controller == null || !_controller!.value.isInitialized) {
        return;
      }
      final val = _controller!.value;
      final hasBufferedAhead = val.buffered.any(
        (range) => range.end > val.position + const Duration(milliseconds: 900),
      );
      if (val.isPlaying &&
          val.duration > Duration.zero &&
          val.position < val.duration &&
          !hasBufferedAhead) {
        if (val.position == _lastStallPos) {
          if (!_isStalledBuffering) {
            setState(() => _isStalledBuffering = true);
          }
        } else {
          _lastStallPos = val.position;
          if (_isStalledBuffering) {
            setState(() => _isStalledBuffering = false);
          }
        }
      } else if (_isStalledBuffering) {
        setState(() => _isStalledBuffering = false);
      }
    });
  }

  void _saveCurrentHistoryNow() {
    final controller = _controller;
    final player = _playerProvider;
    final history = _historyProvider;
    if (!mounted ||
        controller == null ||
        !controller.value.isInitialized ||
        player == null ||
        history == null) {
      return;
    }
    final activeAnime = player.currentAnime ?? widget.anime;
    final pos = controller.value.position.inMilliseconds;
    final dur = controller.value.duration.inMilliseconds;

    if (pos > 3000 && dur > 0 && player.currentEpisode != null) {
      history.updateProgress(
        animeId: activeAnime.id,
        malId: activeAnime.malId,
        animeTitle: activeAnime.displayTitle,
        animeCover: activeAnime.coverImage,
        episodeNumber: player.currentEpisode!.number,
        episodeId: player.currentEpisode!.id,
        totalEpisodes: player.episodes.length,
        positionMs: pos,
        durationMs: dur,
        category: player.currentCategory,
        mediaSlug: activeAnime.hianimeSlug,
        mediaFormat: activeAnime.format,
      );
    }
  }

  void _startHistoryTracking() {
    _historyTimer?.cancel();
    _lastWatchTick = _controller?.value.isPlaying == true ? DateTime.now() : null;
    _historyTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _saveCurrentHistoryNow();
      if (!mounted || _controller == null || !_controller!.value.isPlaying) {
        _lastWatchTick = null;
        return;
      }
      final now = DateTime.now();
      if (_lastWatchTick != null) {
        final delta = now.difference(_lastWatchTick!).inSeconds;
        if (delta > 0 && delta <= 15) {
          _historyProvider?.addWatchTime(delta);
        }
      }
      _lastWatchTick = now;
    });
  }

  void _toggleFullscreen() {
    setState(() {
      _isFullscreen = !_isFullscreen;
      PlatformWindowService.setFullscreen(_isFullscreen);
      if (_isFullscreen) {
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      } else {
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
        if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
          SystemChrome.setPreferredOrientations(const [
            DeviceOrientation.portraitUp,
          ]);
        } else {
          SystemChrome.setPreferredOrientations(const [
            DeviceOrientation.portraitUp,
          ]);
        }
      }
    });
  }

  @override
  void deactivate() {
    _saveCurrentHistoryNow();
    PlatformWindowService.setPreventSleep(false);
    if (widget.debugController == null) {
      _controller?.pause();
    }
    super.deactivate();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _hideTimer = null;
    _historyTimer?.cancel();
    _historyTimer = null;
    _stallTimer?.cancel();
    _stallTimer = null;
    _osdTimer?.cancel();
    _osdTimer = null;

    _saveCurrentHistoryNow();
    PlatformWindowService.setPreventSleep(false);
    if (_isFullscreen) {
      PlatformWindowService.setFullscreen(false);
    }
    if (widget.debugController == null) {
      _controller?.pause();
      _controller?.dispose();
    }
    _playerFocusNode.dispose();
    _episodeScrollController.dispose();
    _episodeSearchController.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    super.dispose();
  }

  void _showKeyboardOsd(String text) {
    _osdTimer?.cancel();
    if (!mounted) return;
    setState(() => _keyboardOsdText = text);
    _osdTimer = Timer(const Duration(milliseconds: 950), () {
      if (mounted) {
        setState(() => _keyboardOsdText = null);
      }
    });
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }

    // Never intercept typing inside TextFields (e.g. Ep # search)
    if (FocusManager.instance.primaryFocus?.context?.widget is EditableText) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    final isRepeat = event is KeyRepeatEvent;
    final player = Provider.of<PlayerProvider>(context, listen: false);
    final controller = _controller;
    final isInitialized = controller != null && controller.value.isInitialized;
    final isShift = HardwareKeyboard.instance.isShiftPressed;

    if (key == LogicalKeyboardKey.escape && _isFullscreen) {
      if (!isRepeat) _toggleFullscreen();
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.keyF || key == LogicalKeyboardKey.f11) && !isRepeat) {
      _toggleFullscreen();
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.keyK) && !isRepeat && isInitialized) {
      if (controller.value.isPlaying) {
        controller.pause();
        _showKeyboardOsd('Paused');
      } else {
        controller.play();
        _startHideTimer();
        _showKeyboardOsd('Playing');
      }
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.keyL) && isInitialized) {
      final stepSec = isShift ? 30 : 10;
      final dur = controller.value.duration;
      var target = controller.value.position + Duration(seconds: stepSec);
      if (dur > Duration.zero && target > dur) target = dur;
      controller.seekTo(target);
      _showKeyboardOsd('+${stepSec}s');
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.keyJ) && isInitialized) {
      final stepSec = isShift ? 30 : 10;
      var target = controller.value.position - Duration(seconds: stepSec);
      if (target < Duration.zero) target = Duration.zero;
      controller.seekTo(target);
      _showKeyboardOsd('-${stepSec}s');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp && isInitialized) {
      final nextVol = (_currentVolume + 0.1).clamp(0.0, 1.0);
      controller.setVolume((nextVol * _volumeBoost).clamp(0.0, 1.0));
      _currentVolume = nextVol;
      _showKeyboardOsd('Volume ${(_currentVolume * 100).round()}%');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown && isInitialized) {
      final nextVol = (_currentVolume - 0.1).clamp(0.0, 1.0);
      controller.setVolume((nextVol * _volumeBoost).clamp(0.0, 1.0));
      _currentVolume = nextVol;
      _showKeyboardOsd('Volume ${(_currentVolume * 100).round()}%');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM && !isRepeat && isInitialized) {
      if (_currentVolume > 0) {
        _previousVolume = _currentVolume;
        _currentVolume = 0.0;
        controller.setVolume(0.0);
        _showKeyboardOsd('Muted');
      } else {
        _currentVolume = _previousVolume > 0 ? _previousVolume : 1.0;
        controller.setVolume((_currentVolume * _volumeBoost).clamp(0.0, 1.0));
        _showKeyboardOsd('Volume ${(_currentVolume * 100).round()}%');
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyC && !isRepeat) {
      player.toggleSubtitles();
      _showKeyboardOsd(player.subtitlesEnabled ? 'Subtitles ON' : 'Subtitles OFF');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyS && !isRepeat && isInitialized) {
      final activeSkip = player.getActiveSkip(controller.value.position);
      if (activeSkip != null) {
        controller.seekTo(Duration(milliseconds: (activeSkip.endSec * 1000).round()));
        _showKeyboardOsd(activeSkip.buttonLabel);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.keyN && !isRepeat && player.hasNextEpisode) {
      player.playNextEpisode();
      _showKeyboardOsd('Next Episode');
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final player = Provider.of<PlayerProvider>(context);
    final anime = player.currentAnime ?? widget.anime;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // If the active anime switched (e.g. user selected another season/series in SEASONS tab), reset controller
    if (player.currentAnime != null && player.currentAnime!.id != _currentAnimeId) {
      _currentAnimeId = player.currentAnime!.id;
      _loadedUrl = null;
      _loadedEpisodeNumber = null;
      _savedPosition = Duration.zero;
      _controller?.pause();
      _controller?.dispose();
      _controller = null;
    }

    // React to stream URL changes safely whenever a new stream is extracted or cleared (e.g. server switch)
    final videoUrl = player.activeVideoUrl;
    if ((videoUrl == null || videoUrl.isEmpty) && _loadedUrl != null) {
      _loadedUrl = null;
      _controller?.pause();
    } else if (player.currentAnime != null &&
        videoUrl != null &&
        videoUrl.isNotEmpty &&
        videoUrl != _loadedUrl) {
      final newEpNum = player.currentEpisode?.number;
      final isSameEpisode = _loadedEpisodeNumber != null &&
          newEpNum != null &&
          _loadedEpisodeNumber == newEpNum;
      _loadedUrl = videoUrl;
      _loadedEpisodeNumber = newEpNum;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (isSameEpisode &&
            _controller != null &&
            _controller!.value.isInitialized) {
          _savedPosition = _controller!.value.position;
        } else if (!isSameEpisode) {
          final history = Provider.of<HistoryProvider>(context, listen: false);
          final hItem = history.getHistoryForAnime(anime.id);
          if (hItem != null &&
              !hItem.isCompleted &&
              newEpNum != null &&
              hItem.episodeNumber == newEpNum &&
              hItem.positionMs > 3000) {
            _savedPosition = Duration(milliseconds: hItem.positionMs);
          } else {
            _savedPosition = Duration.zero;
          }
        }
        _setupController(
          videoUrl,
          player.currentStream?.headers ?? {},
        );
      });
    }

    if (_isFullscreen) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop && _isFullscreen) {
            _toggleFullscreen();
          }
        },
        child: Focus(
          focusNode: _playerFocusNode,
          autofocus: true,
          onKeyEvent: _handleKeyEvent,
          child: Scaffold(
            backgroundColor: Colors.black,
            body: _buildVideoView(player),
          ),
        ),
      );
    }

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, result) {
        _controller?.pause();
        _playerProvider?.stop();
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
        SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
      },
      child: Focus(
        focusNode: _playerFocusNode,
        autofocus: true,
        onKeyEvent: _handleKeyEvent,
        child: Scaffold(
        backgroundColor: isDark ? AppColors.darkBackground : AppColors.lightBackground,
        appBar: AppBar(
          title: Text(
            anime.displayTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 16),
          ),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () {
              _controller?.pause();
              Provider.of<PlayerProvider>(context, listen: false).stop();
              Navigator.pop(context);
            },
          ),
        ),
        body: LayoutBuilder(
          builder: (context, constraints) {
            return Column(
              children: [
                // 16:9 YouTube-style Player Container with strictly bounded height & zero overflow
                Builder(
                  builder: (context) {
                    final maxAvailableW = constraints.maxWidth;
                    final maxH = (constraints.maxHeight * 0.45).clamp(140.0, 480.0);
                    final targetW = maxH * 16 / 9;
                    final playerW = targetW > maxAvailableW ? maxAvailableW : (targetW < 240.0 ? (maxAvailableW < 240.0 ? maxAvailableW : 240.0) : targetW);
                    final playerH = (playerW * 9 / 16).clamp(0.0, constraints.maxHeight * 0.5);
                    return Center(
                      child: SizedBox(
                        width: playerW,
                        height: playerH,
                        child: ClipRect(child: _buildVideoView(player)),
                      ),
                    );
                  },
                ),

                // Scrollable Meta, Tabs & Active Content below the player
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildAnimeMetaSection(player),
                        const SizedBox(height: 12),
                        // Animo Fanz Style 3 Tabs (OVERVIEW | EPISODES | SEASONS)
                        Container(
                          decoration: BoxDecoration(
                            color: isDark ? AppColors.darkCard : AppColors.lightCard,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                            ),
                          ),
                          child: Row(
                            children: [
                              _buildNavTab(0, 'OVERVIEW'),
                              _buildNavTab(1, 'EPISODES'),
                              _buildNavTab(2, 'SEASONS'),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        _buildSelectedTabContent(player, anime),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
      ),
    );
  }

  Widget _buildNavTab(int index, String label) {
    final isSelected = _selectedMainTab == index;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _selectedMainTab = index),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            color: isSelected ? AppColors.lemonGreen : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: isSelected ? Colors.black : Colors.grey,
              letterSpacing: 0.5,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSelectedTabContent(PlayerProvider player, Anime anime) {
    switch (_selectedMainTab) {
      case 0:
        return _buildSynopsisSection(anime);
      case 1:
        return _buildEpisodePickerSection(player);
      case 2:
        return _buildSeasonsSection(player);
      default:
        return _buildEpisodePickerSection(player);
    }
  }

  Widget _buildVideoView(PlayerProvider player) {
    final activeAnime = player.currentAnime ?? widget.anime;
    if (activeAnime.isUpcoming) {
      return Container(
        color: const Color(0xFF141414),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.amber.withValues(alpha: 0.15),
                    ),
                    child: const Icon(
                      Icons.calendar_month_rounded,
                      color: Colors.amberAccent,
                      size: 40,
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'This movie is not yet released',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    activeAnime.releaseDateLabel != null
                        ? 'Scheduled for release: ${activeAnime.releaseDateLabel}.'
                        : 'Release date has not been officially confirmed yet.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: const Text(
                      'Streaming links will appear here once released',
                      style: TextStyle(color: Colors.white54, fontSize: 11),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (player.isLoadingStream || player.isLoadingEpisodes) {
      return Container(
        color: Colors.black,
        child: const Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(color: AppColors.lemonGreen),
                SizedBox(height: 12),
                Text(
                  'Extracting stream...',
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (player.errorMessage != null) {
      return Container(
        color: Colors.black,
        padding: const EdgeInsets.all(16),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, color: Colors.redAccent, size: 40),
                const SizedBox(height: 8),
                Text(
                  player.errorMessage!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    if (player.alternateCategoryAvailable != null)
                      ElevatedButton.icon(
                        onPressed: () {
                          _loadedUrl = null;
                          player.setCategory(player.alternateCategoryAvailable!);
                        },
                        icon: const Icon(Icons.audiotrack_rounded, color: Colors.black, size: 18),
                        label: Text(
                          'Switch to ${player.alternateCategoryAvailable!.toUpperCase()}',
                          style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
                        ),
                        style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
                      ),
                    ElevatedButton.icon(
                      onPressed: () {
                        _loadedUrl = null;
                        if (player.currentEpisode != null) {
                          player.selectEpisode(player.currentEpisode!);
                        }
                      },
                      icon: Icon(
                        Icons.refresh,
                        color: player.alternateCategoryAvailable != null ? Colors.white : Colors.black,
                      ),
                      label: Text(
                        'Retry',
                        style: TextStyle(
                          color: player.alternateCategoryAvailable != null ? Colors.white : Colors.black,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: player.alternateCategoryAvailable != null
                            ? Colors.white24
                            : AppColors.lemonGreen,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    // When stream has not been started yet (No auto-play on open)
    if (widget.debugController == null &&
        (player.currentStream == null || player.activeVideoUrl == null)) {
      return _buildPlayPreview(player);
    }

    final hasInitFailure = (_controller != null && _controller!.value.hasError) ||
        (_initErrorUrl == player.activeVideoUrl && _initErrorText != null);
    if (hasInitFailure) {
      final errDesc = _controller?.value.errorDescription ??
          _initErrorText ??
          'Failed to decode video stream';
      return Container(
        color: Colors.black,
        padding: const EdgeInsets.all(16),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, color: Colors.redAccent, size: 40),
              const SizedBox(height: 8),
              Text(
                'Stream playback error:\n$errDesc',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  ElevatedButton.icon(
                    onPressed: () {
                      _loadedUrl = null;
                      _initErrorUrl = null;
                      _initErrorText = null;
                      _autoFailedOverUrls.clear();
                      if (player.currentEpisode != null) {
                        player.selectEpisode(player.currentEpisode!);
                      }
                    },
                    icon: const Icon(Icons.refresh, color: Colors.black),
                    label: const Text('Retry', style: TextStyle(color: Colors.black)),
                    style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
                  ),
                  if (player.servers.length > 1)
                    OutlinedButton.icon(
                      onPressed: () => _showSettingsModal(player),
                      icon: const Icon(Icons.dns_rounded, size: 15, color: AppColors.lemonGreen),
                      label: const Text('Switch Server', style: TextStyle(color: Colors.white)),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: AppColors.lemonGreen.withValues(alpha: 0.6)),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    if (_controller == null || !_controller!.value.isInitialized) {
      return Container(
        color: Colors.black,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 32,
                  height: 32,
                  child: CircularProgressIndicator(color: AppColors.lemonGreen, strokeWidth: 3),
                ),
                const SizedBox(height: 12),
                Text(
                  'Connecting to ${player.currentServer?.serverName ?? "Server"}...',
                  style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                const Text(
                  'If this mirror takes too long, you can switch servers below',
                  style: TextStyle(color: Colors.white54, fontSize: 11),
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => _showSettingsModal(player),
                      icon: const Icon(Icons.dns_rounded, size: 15, color: AppColors.lemonGreen),
                      label: const Text('Switch Server', style: TextStyle(color: Colors.white, fontSize: 12)),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: AppColors.lemonGreen.withValues(alpha: 0.6)),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton.icon(
                      onPressed: () {
                        _loadedUrl = null;
                        _initErrorUrl = null;
                        _initErrorText = null;
                        _autoFailedOverUrls.clear();
                        if (player.currentEpisode != null) {
                          player.selectEpisode(player.currentEpisode!);
                        }
                      },
                      icon: const Icon(Icons.refresh, size: 15, color: Colors.white70),
                      label: const Text('Retry', style: TextStyle(color: Colors.white70, fontSize: 12)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    final rawSize = _controller!.value.size;
    final safeW = (rawSize.width.isFinite && !rawSize.width.isNaN && rawSize.width > 0)
        ? rawSize.width
        : 1600.0;
    final safeH = (rawSize.height.isFinite && !rawSize.height.isNaN && rawSize.height > 0)
        ? rawSize.height
        : 900.0;
    final videoSurface = RepaintBoundary(
      child: VideoPlayer(
        _controller!,
        key: _videoSurfaceKey,
      ),
    );

    return GestureDetector(
      onTap: () {
        _playerFocusNode.requestFocus();
        setState(() {
          _showControls = !_showControls;
          if (_showControls) _startHideTimer();
        });
      },
      child: Stack(
        fit: StackFit.expand,
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: ColoredBox(
              color: Colors.black,
              child: FittedBox(
                fit: (_isFullscreen && _fullscreenZoomCrop) ? BoxFit.cover : BoxFit.contain,
                clipBehavior: Clip.hardEdge,
                child: SizedBox(
                  width: safeW,
                  height: safeH,
                  child: videoSurface,
                ),
              ),
            ),
          ),
          // Live Buffering Spinner Overlay whenever stream stalls or buffers mid-playback
          if (_controller!.value.isBuffering || _isStalledBuffering)
            Positioned.fill(
              child: Center(
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: AppColors.lemonGreen.withValues(alpha: 0.35),
                        width: 1,
                      ),
                    ),
                    child: const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 34,
                          height: 34,
                          child: CircularProgressIndicator(
                            color: AppColors.lemonGreen,
                            strokeWidth: 3,
                          ),
                        ),
                        SizedBox(height: 8),
                        Text(
                          'Buffering...',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          // Subtitles Overlay (Crisp white/yellow with customizable outline and background)
          if (player.currentSubtitleText != null && player.currentSubtitleText!.isNotEmpty)
            Positioned(
              bottom: _showControls ? 56 : 22,
              left: 20,
              right: 20,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  decoration: BoxDecoration(
                    color: _subtitleBgStyle == 0
                        ? Colors.transparent
                        : (_subtitleBgStyle == 1
                            ? Colors.black.withValues(alpha: 0.75)
                            : Colors.black),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    player.currentSubtitleText!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: _subtitleColor,
                      fontSize: _subtitleFontSize,
                      fontWeight: FontWeight.bold,
                      shadows: [
                        const Shadow(offset: Offset(-1.5, -1.5), blurRadius: 2, color: Colors.black),
                        const Shadow(offset: Offset(1.5, -1.5), blurRadius: 2, color: Colors.black),
                        const Shadow(offset: Offset(1.5, 1.5), blurRadius: 2, color: Colors.black),
                        const Shadow(offset: Offset(-1.5, 1.5), blurRadius: 2, color: Colors.black),
                        const Shadow(offset: Offset(0, 0), blurRadius: 8, color: Colors.black),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (_showControls)
            Positioned.fill(
              child: _buildPlayerControlsOverlay(player),
            ),
          // Floating Skip Intro / Skip Outro button (ValueListenable avoids full-screen rebuilds)
          if (_controller != null)
            Positioned.fill(
              child: ValueListenableBuilder<VideoPlayerValue>(
                valueListenable: _controller!,
                builder: (context, val, _) {
                  if (!val.isInitialized) return const SizedBox.shrink();
                  final activeSkip = player.getActiveSkip(val.position);
                  if (activeSkip == null) return const SizedBox.shrink();
                  return Align(
                    alignment: Alignment.bottomRight,
                    child: Padding(
                      padding: EdgeInsets.only(bottom: _showControls ? 62 : 22, right: 16),
                      child: ElevatedButton.icon(
                        onPressed: () {
                          final target = Duration(milliseconds: (activeSkip.endSec * 1000).round());
                          _controller!.seekTo(target);
                        },
                        icon: const Icon(Icons.fast_forward_rounded, size: 18, color: Colors.black),
                        label: Text(
                          activeSkip.buttonLabel,
                          style: const TextStyle(
                            color: Colors.black,
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.lemonGreen,
                          foregroundColor: Colors.black,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(22),
                          ),
                          elevation: 6,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          // Brief Windows keyboard shortcut feedback badge
          if (_keyboardOsdText != null)
            Positioned(
              top: 24,
              left: 0,
              right: 0,
              child: Center(
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.78),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: AppColors.lemonGreen.withValues(alpha: 0.5),
                      ),
                    ),
                    child: Text(
                      _keyboardOsdText!,
                      style: const TextStyle(
                        color: AppColors.lemonGreen,
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPlayPreview(PlayerProvider player) {
    final anime = player.currentAnime ?? widget.anime;
    final epNum = player.currentEpisode?.number ?? 1;
    final bgImage = anime.bannerImage ?? anime.coverImage;

    return Stack(
      fit: StackFit.expand,
      children: [
        // Background anime art
        if (bgImage.isNotEmpty)
          CachedNetworkImage(
            imageUrl: bgImage,
            fit: BoxFit.cover,
            errorWidget: (context, url, error) => Container(color: Colors.black),
          )
        else
          Container(color: Colors.black),

        // Dark gradient overlay
        Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.black.withValues(alpha: 0.35),
                Colors.black.withValues(alpha: 0.85),
              ],
            ),
          ),
        ),

        // Big Play Episode Button in center
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                onTap: () {
                  final ep = player.currentEpisode ??
                      (player.episodes.isNotEmpty ? player.episodes.first : null);
                  if (ep != null) {
                    player.selectEpisode(ep);
                  }
                },
                borderRadius: BorderRadius.circular(40),
                child: Container(
                  width: 68,
                  height: 68,
                  decoration: BoxDecoration(
                    color: AppColors.lemonGreen,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.lemonGreen.withValues(alpha: 0.45),
                        blurRadius: 20,
                        spreadRadius: 3,
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.play_arrow_rounded,
                    color: Colors.black,
                    size: 44,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Play Episode $epNum',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  shadows: [
                    Shadow(blurRadius: 8, color: Colors.black),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Click to start stream or select an episode below',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                  shadows: [
                    Shadow(blurRadius: 6, color: Colors.black),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPlayerControlsOverlay(PlayerProvider player) {
    final position = _controller?.value.position ?? Duration.zero;
    final duration = _controller?.value.duration ?? Duration.zero;
    final isPlaying = _controller?.value.isPlaying ?? false;

    return Container(
      color: Colors.black.withValues(alpha: 0.55),
      child: SafeArea(
        top: _isFullscreen,
        bottom: _isFullscreen,
        left: _isFullscreen,
        right: _isFullscreen,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final boxWidth = constraints.maxWidth;
            final isCompactHeight = constraints.maxHeight < 200;
            final isCompactBox = boxWidth < 600;
            final topBarMaxW = math.max(0.0, boxWidth - 24);
            final hasEpisode = player.currentEpisode != null;
            final showTitleWithActions = hasEpisode && boxWidth >= 340;
            final actionsMaxW = showTitleWithActions
                ? math.max(0.0, topBarMaxW - 88)
                : topBarMaxW;

            final topActionsRow = Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Server Quick-Switch Pill
                InkWell(
                  onTap: () => _showServerPickerModal(player),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.flash_on_rounded, color: AppColors.lemonGreen, size: 12),
                        const SizedBox(width: 4),
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: isCompactBox ? 76 : 140),
                          child: Text(
                            player.currentServer?.serverName ?? 'Server',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                // Quality indicator
                InkWell(
                  onTap: () => _showQualityModal(player),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      player.selectedQuality.toUpperCase(),
                      style: const TextStyle(
                        color: AppColors.lemonGreen,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                // Subtitles (CC) & Provider / Language selector button
                IconButton(
                  visualDensity: isCompactBox ? VisualDensity.compact : VisualDensity.standard,
                  padding: isCompactBox ? const EdgeInsets.all(6) : const EdgeInsets.all(8),
                  constraints: isCompactBox ? const BoxConstraints(minWidth: 36, minHeight: 36) : null,
                  icon: Icon(
                    player.subtitlesEnabled ? Icons.closed_caption : Icons.closed_caption_disabled,
                    color: player.subtitlesEnabled ? AppColors.lemonGreen : Colors.white60,
                    size: 22,
                  ),
                  tooltip: 'Audio & Subtitles (CC)',
                  onPressed: () {
                    _showAudioSubtitlesSheet(player);
                    _startHideTimer();
                  },
                ),
                // Settings button (Gear icon)
                IconButton(
                  visualDensity: isCompactBox ? VisualDensity.compact : VisualDensity.standard,
                  padding: isCompactBox ? const EdgeInsets.all(6) : const EdgeInsets.all(8),
                  constraints: isCompactBox ? const BoxConstraints(minWidth: 36, minHeight: 36) : null,
                  icon: const Icon(Icons.settings_outlined, color: Colors.white, size: 22),
                  tooltip: 'Player Settings',
                  onPressed: () {
                    _showSettingsModal(player);
                  },
                ),
                if (_isFullscreen)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.all(6),
                    constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                    icon: Icon(
                      _fullscreenZoomCrop ? Icons.fit_screen_rounded : Icons.zoom_out_map_rounded,
                      color: _fullscreenZoomCrop ? AppColors.lemonGreen : Colors.white,
                      size: 21,
                    ),
                    tooltip: _fullscreenZoomCrop ? 'Fit to Screen' : 'Zoom / Fill Screen',
                    onPressed: () {
                      setState(() => _fullscreenZoomCrop = !_fullscreenZoomCrop);
                      _showKeyboardOsd(_fullscreenZoomCrop ? 'Zoom: Fill' : 'Zoom: Fit');
                      _startHideTimer();
                    },
                  ),
                IconButton(
                  visualDensity: isCompactBox ? VisualDensity.compact : VisualDensity.standard,
                  padding: isCompactBox ? const EdgeInsets.all(6) : const EdgeInsets.all(8),
                  constraints: isCompactBox ? const BoxConstraints(minWidth: 36, minHeight: 36) : null,
                  icon: Icon(
                    _isFullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
                    color: Colors.white,
                  ),
                  onPressed: _toggleFullscreen,
                ),
              ],
            );

            return Stack(
              children: [
                // Top Bar (Quality, Sub/Dub info, Fit/Zoom & Fullscreen toggle)
                Positioned(
                  top: 8,
                  left: 12,
                  right: 12,
                  child: Row(
                    children: [
                      if (showTitleWithActions)
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: Text(
                              'EP ${player.currentEpisode!.number}: ${player.currentEpisode!.title}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        )
                      else
                        const Spacer(),
                      ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: actionsMaxW),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: topActionsRow,
                        ),
                      ),
                    ],
                  ),
                ),

                // Center: Play / Pause / Seek 10s
                Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          icon: Icon(
                            Icons.replay_10,
                            color: Colors.white,
                            size: isCompactHeight ? 24 : 36,
                          ),
                          onPressed: () {
                            final target = position - const Duration(seconds: 10);
                            _controller?.seekTo(target > Duration.zero ? target : Duration.zero);
                            _startHideTimer();
                          },
                        ),
                        SizedBox(width: isCompactHeight ? 12 : 24),
                        IconButton(
                          icon: Icon(
                            isPlaying ? Icons.pause_circle_filled : Icons.play_circle_filled,
                            color: AppColors.lemonGreen,
                            size: isCompactHeight ? 38 : 56,
                          ),
                          onPressed: () {
                            setState(() {
                              if (isPlaying) {
                                _controller?.pause();
                              } else {
                                _controller?.play();
                                _startHideTimer();
                              }
                            });
                          },
                        ),
                        SizedBox(width: isCompactHeight ? 12 : 24),
                        IconButton(
                          icon: Icon(
                            Icons.forward_10,
                            color: Colors.white,
                            size: isCompactHeight ? 24 : 36,
                          ),
                          onPressed: () {
                            final target = position + const Duration(seconds: 10);
                            if (target < duration) {
                              _controller?.seekTo(target);
                            }
                            _startHideTimer();
                          },
                        ),
                      ],
                    ),
                  ),
                ),

                // Bottom Bar: Scoped ValueListenableBuilder prevents 60fps whole-page rebuilds
                Positioned(
                  bottom: 4,
                  left: 12,
                  right: 12,
                  child: _controller == null
                      ? const SizedBox.shrink()
                      : ValueListenableBuilder<VideoPlayerValue>(
                          valueListenable: _controller!,
                          builder: (context, val, _) {
                            final pos = val.position;
                            final dur = val.duration;
                            final totalMs = dur.inMilliseconds.toDouble();
                            final maxDuration = math.max(1.0, totalMs);
                            final posMs = pos.inMilliseconds.toDouble().clamp(0.0, maxDuration);
                            double rawBufferedEndMs = 0.0;
                            for (final range in val.buffered) {
                              final endMs = range.end.inMilliseconds.toDouble();
                              if (endMs > rawBufferedEndMs) rawBufferedEndMs = endMs;
                            }
                            final bufferedEndMs = (dur.inMilliseconds > 0 ? rawBufferedEndMs : 0.0)
                                .clamp(0.0, maxDuration);

                            return Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    activeTrackColor: AppColors.lemonGreen,
                                    secondaryActiveTrackColor: Colors.white.withValues(alpha: 0.45),
                                    inactiveTrackColor: Colors.white24,
                                    thumbColor: AppColors.lemonGreen,
                                    trackHeight: 3,
                                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
                                  ),
                                  child: Slider(
                                    value: posMs,
                                    secondaryTrackValue: bufferedEndMs,
                                    max: maxDuration,
                                    onChanged: (v) {
                                      _startHideTimer();
                                      _controller?.seekTo(Duration(milliseconds: v.round()));
                                    },
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 8),
                                  child: Row(
                                    children: [
                                      ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth: math.max(40.0, (boxWidth - 40) * 0.55),
                                        ),
                                        child: Text(
                                          '${_formatDuration(pos)} / ${_formatDuration(dur)}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(color: Colors.white70, fontSize: 11),
                                        ),
                                      ),
                                      if (boxWidth >= 560) ...[
                                        const SizedBox(width: 8),
                                        const Expanded(
                                          child: Text(
                                            'Space Play • ←/→ Seek • ↑/↓ Vol • F Full',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            textAlign: TextAlign.end,
                                            style: TextStyle(color: Colors.white38, fontSize: 10),
                                          ),
                                        ),
                                      ] else
                                        const Spacer(),
                                      if (player.hasNextEpisode) ...[
                                        const SizedBox(width: 12),
                                        InkWell(
                                          onTap: () => player.playNextEpisode(),
                                          child: const Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                'Next Ep',
                                                style: TextStyle(
                                                  color: AppColors.lemonGreen,
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                              Icon(Icons.skip_next, color: AppColors.lemonGreen, size: 16),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildAnimeMetaSection(PlayerProvider player) {
    final anime = player.currentAnime ?? widget.anime;
    final bookmarks = Provider.of<BookmarkProvider>(context);
    final isBookmarked = bookmarks.isBookmarked(anime.id);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          anime.displayTitle,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
            letterSpacing: -0.3,
          ),
        ),
        if (anime.isUpcoming) ...[
          Container(
            margin: const EdgeInsets.symmetric(vertical: 8),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.amber.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.amber.withValues(alpha: 0.4)),
            ),
            child: Row(
              children: [
                const Icon(Icons.info_outline, color: Colors.amberAccent, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'This movie is not yet released',
                        style: TextStyle(
                          color: Colors.amberAccent,
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Expected release: ${anime.seasonYear != null ? anime.seasonYear.toString() : "To be announced"}. Official streams will appear here once released.',
                        style: const TextStyle(color: Colors.white70, fontSize: 11),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 6),
        Row(
          children: [
            if (anime.isUpcoming) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: Colors.amber.withValues(alpha: 0.4)),
                ),
                child: const Text(
                  'UPCOMING',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: Colors.amberAccent,
                  ),
                ),
              ),
              const SizedBox(width: 12),
            ] else if (anime.averageScore > 0) ...[
              ListenableBuilder(
                listenable: MalScoreService.instance,
                builder: (_, _) {
                  String ratingSource = 'all';
                  try {
                    ratingSource = Provider.of<SettingsProvider>(context).ratingSource;
                  } catch (_) {}
                  if (ratingSource == 'kitsu' &&
                      MalScoreService.instance.getCachedKitsuScore('anime', anime.displayTitle) == null) {
                    MalScoreService.instance.fetchKitsuScore(kind: 'anime', title: anime.displayTitle);
                  }
                  final mal = anime.malScore ??
                      MalScoreService.instance.getCachedAnimeScore(anime.malId);
                  final kt = MalScoreService.instance.getCachedKitsuScore('anime', anime.displayTitle);

                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if ((anime.externalScoreSource != null &&
                              anime.externalScoreSource!.isNotEmpty) ||
                          (anime.hianimeSlug?.startsWith('live_action::') ?? false)) ...[
                        const Icon(Icons.star, size: 15, color: AppColors.scoreBadge),
                        const SizedBox(width: 4),
                        Text(
                          '${anime.externalScoreSource?.isNotEmpty == true ? anime.externalScoreSource! : 'IMDb'} ${anime.scoreFormatted}',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                        ),
                      ] else ...[
                        if (ratingSource == 'all' || ratingSource == 'anilist') ...[
                          const Icon(Icons.star, size: 15, color: AppColors.scoreBadge),
                          const SizedBox(width: 4),
                          Text(
                            'AL ${anime.scoreFormatted}',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                          ),
                        ],
                        if ((ratingSource == 'all' || ratingSource == 'mal') &&
                            mal != null &&
                            mal > 0) ...[
                          if (ratingSource == 'all') const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: Colors.blueAccent.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: Colors.lightBlueAccent.withValues(alpha: 0.4),
                              ),
                            ),
                            child: Text(
                              'MAL ${mal.toStringAsFixed(2)}',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 11,
                                color: Colors.lightBlueAccent,
                              ),
                            ),
                          ),
                        ],
                        if (ratingSource == 'kitsu') ...[
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: Colors.orangeAccent.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: Colors.orangeAccent.withValues(alpha: 0.4),
                              ),
                            ),
                            child: Text(
                              kt != null && kt > 0 ? 'Kitsu ${kt.toStringAsFixed(1)}' : 'Kitsu N/A',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 11,
                                color: Colors.orangeAccent,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ],
                  );
                },
              ),
              const SizedBox(width: 12),
            ],
            Text(
              anime.format,
              style: TextStyle(
                fontSize: 12,
                color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
              ),
            ),
            const SizedBox(width: 12),
            if (anime.seasonYear != null)
              Text(
                '${anime.seasonYear}',
                style: TextStyle(
                  fontSize: 12,
                  color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        // Action Bar (Sub/Dub Switcher, Bookmark, Server Switcher)
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            // Sub / Dub toggle
            Container(
              decoration: BoxDecoration(
                color: isDark ? AppColors.darkCard : AppColors.lightCard,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildCategoryButton(player, 'sub', 'SUB'),
                  _buildCategoryButton(player, 'dub', 'DUB'),
                ],
              ),
            ),

            // Bookmark / Subscribe Button
            InkWell(
              onTap: () => bookmarks.toggleBookmark(anime),
              borderRadius: BorderRadius.circular(20),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: isBookmarked
                      ? AppColors.lemonGreen
                      : (isDark ? AppColors.darkCard : AppColors.lightCard),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: isBookmarked
                        ? AppColors.lemonGreen
                        : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isBookmarked ? Icons.check : Icons.add,
                      size: 16,
                      color: isBookmarked ? Colors.black : (isDark ? Colors.white : Colors.black),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      isBookmarked ? 'Subscribed' : 'Subscribe',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: isBookmarked
                            ? Colors.black
                            : (isDark ? Colors.white : Colors.black),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Server Switcher Button
            InkWell(
              onTap: () => _showServerPickerModal(player),
              borderRadius: BorderRadius.circular(20),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: isDark ? AppColors.darkCard : AppColors.lightCard,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.dns_rounded, size: 14, color: AppColors.lemonGreen),
                    const SizedBox(width: 6),
                    Text(
                      player.currentServer?.serverName ?? 'Server',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: isDark ? Colors.white : Colors.black,
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Offline Episode Download Chip
            Builder(
              builder: (context) {
                final downloadProv = Provider.of<DownloadProvider>(context);
                final currentEp = player.currentEpisode;
                final epNum = currentEp?.number ?? widget.initialEpisodeNumber;
                final downloaded = downloadProv.getDownloaded(anime.id, epNum);
                final progress = downloadProv.progressFor(anime.id, epNum);

                return InkWell(
                  onTap: () async {
                    if (progress != null) {
                      downloadProv.cancelDownload(anime.id, epNum);
                      return;
                    }
                    if (downloaded != null) {
                      final shouldDelete = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('Offline Episode'),
                          content: Text(
                            'Episode $epNum is downloaded locally (${(downloaded.fileSizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB). Delete offline copy?',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(ctx, false),
                              child: const Text('Keep'),
                            ),
                            TextButton(
                              onPressed: () => Navigator.pop(ctx, true),
                              child: const Text('Delete', style: TextStyle(color: Colors.redAccent)),
                            ),
                          ],
                        ),
                      );
                      if (shouldDelete == true) {
                        await downloadProv.deleteDownload(anime.id, epNum);
                      }
                      return;
                    }

                    if (player.activeVideoUrl == null && currentEp != null) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Fetching Ep $epNum stream for download...')),
                      );
                      await player.selectEpisode(currentEp);
                    }
                    final streamUrl = player.activeVideoUrl;
                    final streamHeaders = player.currentStream?.headers ?? const <String, String>{};
                    if (streamUrl == null || streamUrl.isEmpty) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Stream unavailable to download. Try another server.')),
                        );
                      }
                      return;
                    }
                    if (File(streamUrl).existsSync()) return;

                    final ok = await downloadProv.downloadEpisode(
                      anime: anime,
                      episodeNumber: epNum,
                      streamUrl: streamUrl,
                      headers: streamHeaders,
                      episodeTitle: currentEp?.title ?? 'Episode $epNum',
                      quality: player.selectedQuality,
                      category: player.currentCategory,
                    );
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            ok
                                ? 'Downloaded Ep $epNum for offline playback!'
                                : 'Download failed: ${downloadProv.lastError ?? "Unknown error"}',
                          ),
                        ),
                      );
                    }
                  },
                  borderRadius: BorderRadius.circular(20),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: downloaded != null
                          ? AppColors.lemonGreen.withValues(alpha: 0.18)
                          : (isDark ? AppColors.darkCard : AppColors.lightCard),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: downloaded != null
                            ? AppColors.lemonGreen
                            : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (progress != null) ...[
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              value: progress > 0 ? progress : null,
                              strokeWidth: 2,
                              color: AppColors.lemonGreen,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${(progress * 100).round()}% • Cancel',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: isDark ? Colors.white : Colors.black,
                            ),
                          ),
                        ] else if (downloaded != null) ...[
                          const Icon(Icons.download_done_rounded, size: 15, color: AppColors.lemonGreen),
                          const SizedBox(width: 5),
                          const Text(
                            'Offline',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: AppColors.lemonGreen,
                            ),
                          ),
                        ] else ...[
                          Icon(
                            Icons.download_rounded,
                            size: 15,
                            color: isDark ? Colors.white : Colors.black,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            'Download',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: isDark ? Colors.white : Colors.black,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildCategoryButton(PlayerProvider player, String category, String label) {
    final isSelected = player.currentCategory == category;
    return GestureDetector(
      onTap: () => player.setCategory(category),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: isSelected ? AppColors.lemonGreen : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.bold,
            color: isSelected ? Colors.black : Colors.grey,
          ),
        ),
      ),
    );
  }

  Widget _buildSeasonsSection(PlayerProvider player) {
    final anime = player.currentAnime ?? widget.anime;
    final allClean = anime.cleanRelations;
    if (allClean.isEmpty) return const SizedBox.shrink();

    final isLiveAction =
        (anime.hianimeSlug?.startsWith('live_action::') ?? false) ||
            (anime.hianimeSlug?.startsWith('nsfw_video::') ?? false);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final tvList = anime.tvSeasons;
    final movieList = anime.movieRelations;
    final specialList = anime.specialRelations;

    final tabs = <Map<String, dynamic>>[
      {'title': 'All', 'count': allClean.length, 'list': allClean},
      if (tvList.isNotEmpty) {'title': 'Seasons', 'count': tvList.length, 'list': tvList},
      if (movieList.isNotEmpty) {'title': 'Movies', 'count': movieList.length, 'list': movieList},
      if (specialList.isNotEmpty) {'title': 'Specials', 'count': specialList.length, 'list': specialList},
    ];

    if (_selectedRelationTab >= tabs.length) {
      _selectedRelationTab = 0;
    }
    final currentList = tabs[_selectedRelationTab]['list'] as List<AnimeRelation>;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.auto_awesome_motion_rounded, size: 18, color: AppColors.lemonGreen),
            const SizedBox(width: 8),
            Text(
              isLiveAction ? 'SEASONS' : 'RELATED SEASONS & SERIES',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        // Category Filter Tabs (All, TV, Movies, OVA & Specials)
        SizedBox(
          height: 36,
          child: HorizontalFadeScrollBar(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: tabs.length,
              separatorBuilder: (c, i) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final tab = tabs[index];
                final isSelected = _selectedRelationTab == index;
                return InkWell(
                  onTap: () => setState(() => _selectedRelationTab = index),
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? AppColors.lemonGreen
                          : (isDark ? AppColors.darkCard : AppColors.lightCard),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: isSelected
                            ? AppColors.lemonGreen
                            : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
                      ),
                    ),
                    child: Center(
                      child: Text(
                        '${tab['title']} (${tab['count']})',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                          color: isSelected
                              ? Colors.black
                              : (isDark ? Colors.white : Colors.black),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        const SizedBox(height: 12),
        // Horizontal list of rich poster cards
        SizedBox(
          height: 185,
          child: HorizontalFadeScrollBar(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
            itemCount: currentList.length,
            separatorBuilder: (c, i) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final rel = currentList[index];
              return InkWell(
                onTap: () {
                  if (isLiveAction) {
                    final sMatch = RegExp(r'(\d+)').firstMatch(rel.relationType) ??
                        RegExp(r'(\d+)').firstMatch(rel.title);
                    final sNum = int.tryParse(sMatch?.group(1) ?? '') ??
                        (rel.id > 0 ? rel.id : index + 1);
                    setState(() {
                      _selectedSeasonFilter = sNum;
                      _selectedMainTab = 1; // Switch to EPISODES filtered to selected season
                      _episodeSearchQuery = '';
                      _episodeSearchController.clear();
                    });
                    if (_episodeScrollController.hasClients) {
                      _episodeScrollController.jumpTo(0);
                    }
                    return;
                  }

                  _saveCurrentHistoryNow();
                  _controller?.pause();
                  _controller?.dispose();
                  _controller = null;
                  _loadedUrl = null;

                  final interimAnime = Anime(
                    id: rel.id,
                    malId: rel.malId,
                    title: rel.title,
                    englishTitle: rel.title,
                    nativeTitle: '',
                    coverImage: rel.coverImage ?? '',
                    bannerImage: rel.coverImage,
                    description: '',
                    format: rel.format,
                    status: rel.status,
                    episodes: rel.episodes,
                    seasonYear: rel.seasonYear,
                    averageScore: rel.averageScore,
                    genres: [],
                    studios: [],
                  );

                  player.loadAnime(interimAnime, autoPlay: false);

                  setState(() {
                    _selectedSeasonFilter = null;
                    _selectedMainTab = 1; // Auto switch to EPISODES tab for the chosen season
                    _episodeSearchQuery = '';
                    _episodeSearchController.clear();
                  });

                  if (_episodeScrollController.hasClients) {
                    _episodeScrollController.jumpTo(0);
                  }
                },
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 105,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Stack(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: SizedBox(
                              width: 105,
                              height: 140,
                              child: (rel.coverImage != null && rel.coverImage!.isNotEmpty)
                                  ? CachedNetworkImage(
                                      imageUrl: rel.coverImage!,
                                      fit: BoxFit.cover,
                                      memCacheWidth: 320,
                                      placeholder: (c, url) => Container(
                                        color: isDark ? AppColors.darkCard : AppColors.lightCard,
                                      ),
                                      errorWidget: (c, url, err) => Container(
                                        color: isDark ? AppColors.darkCard : AppColors.lightCard,
                                        child: const Icon(Icons.broken_image, size: 24),
                                      ),
                                    )
                                  : Container(
                                      color: isDark ? AppColors.darkCard : AppColors.lightCard,
                                      child: const Icon(Icons.movie_outlined, size: 28),
                                    ),
                            ),
                          ),
                          // Format badge
                          Positioned(
                            bottom: 6,
                            left: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                              decoration: BoxDecoration(
                                color: AppColors.lemonGreen,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                rel.format,
                                style: const TextStyle(
                                  color: Colors.black,
                                  fontSize: 9,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ),
                          // Year badge
                          if (rel.seasonYear != null)
                            Positioned(
                              top: 6,
                              right: 6,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.black87,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  '${rel.seasonYear}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 9,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        rel.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          height: 1.15,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          ),
        ),
        const SizedBox(height: 16),
      ],
    );
  }

  Widget _buildEpisodePickerSection(PlayerProvider player) {
    final activeAnime = player.currentAnime ?? widget.anime;
    if (activeAnime.isUpcoming) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Theme.of(context).brightness == Brightness.dark
              ? AppColors.darkCard
              : AppColors.lightCard,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          'This ${activeAnime.format.toLowerCase()} has not been released yet. Episodes will appear once available.',
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.grey, fontSize: 13),
        ),
      );
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final episodes = List<Episode>.from(player.episodes);

    // Apply Sort Order (Ascending vs Descending)
    if (_isDescending) {
      episodes.sort((a, b) => b.number.compareTo(a.number));
    } else {
      episodes.sort((a, b) => a.number.compareTo(b.number));
    }

    int? episodeSeason(Episode ep) {
      final m = RegExp(r'^S0*(\d+)E\d+', caseSensitive: false).firstMatch(ep.title);
      return m != null ? int.tryParse(m.group(1) ?? '') : null;
    }

    final availableSeasons = episodes
        .map(episodeSeason)
        .whereType<int>()
        .toSet()
        .toList()
      ..sort();
    final activeSeasonFilter =
        (_selectedSeasonFilter != null && availableSeasons.contains(_selectedSeasonFilter))
            ? _selectedSeasonFilter
            : null;

    // Apply Season + Episode Number Search Filter
    final query = _episodeSearchQuery.trim();
    final filteredEpisodes = episodes.where((e) {
      if (activeSeasonFilter != null && episodeSeason(e) != activeSeasonFilter) {
        return false;
      }
      if (query.isNotEmpty &&
          !e.number.toString().contains(query) &&
          !e.title.toLowerCase().contains(query.toLowerCase())) {
        return false;
      }
      return true;
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Animo Fanz Controls Bar (Sort order on left, Ep Search on right)
        Builder(
          builder: (context) {
            final isPortrait = MediaQuery.sizeOf(context).width < 600;
            final sortButton = InkWell(
              onTap: () {
                setState(() {
                  _isDescending = !_isDescending;
                });
              },
              borderRadius: BorderRadius.circular(8),
              child: Container(
                height: 38,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: isDark ? AppColors.darkCard : AppColors.lightCard,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _isDescending
                          ? Icons.arrow_downward_rounded
                          : Icons.arrow_upward_rounded,
                      size: 14,
                      color: AppColors.lemonGreen,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      _isDescending ? 'Descending' : 'Ascending',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: isDark ? Colors.white : Colors.black,
                      ),
                    ),
                  ],
                ),
              ),
            );
            final totalBadge = Text(
              '(${player.episodes.length} Total)',
              style: TextStyle(
                fontSize: 12,
                color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
              ),
            );
            final epSearchBox = Container(
              width: isPortrait ? 116 : 130,
              height: 38,
              decoration: BoxDecoration(
                color: isDark ? AppColors.darkCard : AppColors.lightCard,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                ),
              ),
              child: TextField(
                controller: _episodeSearchController,
                keyboardType: TextInputType.number,
                style: const TextStyle(fontSize: 12),
                decoration: InputDecoration(
                  hintText: 'Ep #',
                  hintStyle: TextStyle(
                    fontSize: 12,
                    color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                  ),
                  prefixIcon: const Icon(Icons.search, size: 16),
                  suffixIcon: _episodeSearchQuery.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear, size: 14),
                          onPressed: () {
                            _episodeSearchController.clear();
                            setState(() => _episodeSearchQuery = '');
                          },
                        )
                      : null,
                  isDense: true,
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 9),
                ),
                onChanged: (val) {
                  setState(() => _episodeSearchQuery = val);
                },
              ),
            );
            final viewToggleBtn = IconButton(
              icon: Icon(
                _isEpisodeListView ? Icons.grid_view_rounded : Icons.view_agenda_rounded,
                size: 20,
                color: _isEpisodeListView ? AppColors.lemonGreen : null,
              ),
              tooltip: _isEpisodeListView ? 'Switch to Grid View' : 'Switch to Detailed List View',
              onPressed: () => setState(() => _isEpisodeListView = !_isEpisodeListView),
            );
            final expandSheetBtn = IconButton(
              icon: const Icon(Icons.open_in_full_rounded, size: 18),
              tooltip: 'Expand Episodes Sheet',
              onPressed: () => _showEpisodeGridModal(context, player),
            );

            if (isPortrait) {
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  sortButton,
                  totalBadge,
                  epSearchBox,
                  viewToggleBtn,
                  expandSheetBtn,
                ],
              );
            }

            return Row(
              children: [
                sortButton,
                const SizedBox(width: 8),
                totalBadge,
                const Spacer(),
                epSearchBox,
                const SizedBox(width: 8),
                viewToggleBtn,
                expandSheetBtn,
              ],
            );
          },
        ),

        const SizedBox(height: 12),

        if (availableSeasons.length > 1) ...[
          SizedBox(
            height: 40,
            child: HorizontalFadeScrollBar(
              child: ListView(
                scrollDirection: Axis.horizontal,
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: const Text('All Seasons', style: TextStyle(fontSize: 11.5)),
                    selected: activeSeasonFilter == null,
                    selectedColor: AppColors.lemonGreen,
                    labelStyle: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: activeSeasonFilter == null
                          ? Colors.black
                          : (isDark ? Colors.white : Colors.black),
                    ),
                    onSelected: (_) => setState(() => _selectedSeasonFilter = null),
                  ),
                ),
                ...availableSeasons.map((s) {
                  final sel = activeSeasonFilter == s;
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text('Season $s', style: const TextStyle(fontSize: 11.5)),
                      selected: sel,
                      selectedColor: AppColors.lemonGreen,
                      labelStyle: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: sel ? Colors.black : (isDark ? Colors.white : Colors.black),
                      ),
                      onSelected: (_) => setState(() => _selectedSeasonFilter = sel ? null : s),
                    ),
                  );
                }),
              ],
            ),
            ),
          ),
          const SizedBox(height: 10),
        ],

        // Quick Episode Selector Carousel with < and > Buttons
        Row(
          children: [
            IconButton(
              icon: const Icon(Icons.chevron_left, size: 22),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 40),
              tooltip: 'Scroll left',
              onPressed: () {
                if (_episodeScrollController.hasClients) {
                  final target = (_episodeScrollController.offset - 260)
                      .clamp(0.0, _episodeScrollController.position.maxScrollExtent);
                  _episodeScrollController.animateTo(
                    target,
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeOut,
                  );
                }
              },
            ),
            Expanded(
              child: SizedBox(
                height: 40,
                child: HorizontalFadeScrollBar(
                  controller: _episodeScrollController,
                  child: ListView.separated(
                    controller: _episodeScrollController,
                    scrollDirection: Axis.horizontal,
                    itemCount: filteredEpisodes.length,
                    separatorBuilder: (context, index) => const SizedBox(width: 8),
                    itemBuilder: (context, index) {
                      final ep = filteredEpisodes[index];
                      final isCurrent = player.currentEpisode?.number == ep.number;
                      return InkWell(
                        onTap: () => player.selectEpisode(ep),
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isCurrent
                                ? AppColors.lemonGreen
                                : (isDark ? AppColors.darkCard : AppColors.lightCard),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: isCurrent
                                  ? AppColors.lemonGreen
                                  : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
                            ),
                          ),
                          child: Text(
                            'Ep ${ep.number}',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: isCurrent
                                  ? Colors.black
                                  : (isDark ? Colors.white : Colors.black),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.chevron_right, size: 22),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 40),
              tooltip: 'Scroll right',
              onPressed: () {
                if (_episodeScrollController.hasClients) {
                  final target = (_episodeScrollController.offset + 260)
                      .clamp(0.0, _episodeScrollController.position.maxScrollExtent);
                  _episodeScrollController.animateTo(
                    target,
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeOut,
                  );
                }
              },
            ),
          ],
        ),

        const SizedBox(height: 14),

        // Episodes Display (Animo Fanz List View or Compact Grid View)
        if (filteredEpisodes.isEmpty)
          Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'No episode matching "$_episodeSearchQuery"',
                style: const TextStyle(color: Colors.grey),
              ),
            ),
          )
        else if (_isEpisodeListView)
          // Animo Fanz Detailed Episode List View (Image 10 reference)
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: filteredEpisodes.length,
            separatorBuilder: (context, index) => const SizedBox(height: 10),
            itemBuilder: (context, i) {
              final ep = filteredEpisodes[i];
              final isCurrent = player.currentEpisode?.number == ep.number;
              final anime = player.currentAnime ?? widget.anime;
              final thumb = (ep.thumbnail != null && ep.thumbnail!.isNotEmpty)
                  ? ep.thumbnail!
                  : anime.coverImage;
              final durLabel = ep.runtimeMinutes != null && ep.runtimeMinutes! > 0
                  ? '${ep.runtimeMinutes}:00'
                  : (anime.duration != null && anime.duration! > 0 ? '${anime.duration}:00' : '');

              return InkWell(
                onTap: () => player.selectEpisode(ep),
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: isCurrent
                        ? AppColors.lemonGreen.withValues(alpha: 0.12)
                        : (isDark ? AppColors.darkCard : AppColors.lightCard),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: isCurrent
                          ? AppColors.lemonGreen
                          : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
                    ),
                  ),
                  child: Row(
                    children: [
                      // YouTube/Animo Fanz 16:9 Episode Thumbnail with S01 EpX & Duration badges
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Stack(
                          children: [
                            SizedBox(
                              width: 140,
                              height: 80,
                              child: thumb.isNotEmpty
                                  ? CachedNetworkImage(
                                      imageUrl: thumb,
                                      fit: BoxFit.cover,
                                      memCacheWidth: 420,
                                      errorWidget: (_, _, _) => Container(color: Colors.black54),
                                    )
                                  : Container(color: Colors.black54),
                            ),
                            // Gradient shadow
                            Positioned.fill(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                      Colors.transparent,
                                      Colors.black.withValues(alpha: 0.85),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            // Ep number badge
                            Positioned(
                              bottom: 4,
                              left: 6,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.7),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  'S01 Ep ${ep.number}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                            // Duration badge
                            if (durLabel.isNotEmpty)
                              Positioned(
                                bottom: 4,
                                right: 6,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.78),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    durLabel,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            // Play icon when current
                            if (isCurrent)
                              const Positioned.fill(
                                child: Center(
                                  child: Icon(
                                    Icons.play_circle_fill,
                                    color: AppColors.lemonGreen,
                                    size: 30,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),

                      // Episode Metadata (SUB/FILLER badge, Title, Series, Air Date)
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                  decoration: BoxDecoration(
                                    color: AppColors.lemonGreen,
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                  child: const Text(
                                    'SUB',
                                    style: TextStyle(
                                      color: Colors.black,
                                      fontSize: 9,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                if (ep.isFiller) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                    decoration: BoxDecoration(
                                      color: Colors.orangeAccent,
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                    child: const Text(
                                      'FILLER',
                                      style: TextStyle(
                                        color: Colors.black,
                                        fontSize: 9,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ],
                                const Spacer(),
                                if (ep.airDate != null && ep.airDate!.isNotEmpty)
                                  Text(
                                    ep.airDate!,
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            Text(
                              ep.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.bold,
                                color: isCurrent ? AppColors.lemonGreen : null,
                                height: 1.2,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              anime.displayTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),

                      // Play arrow or active indicator
                      Icon(
                        isCurrent ? Icons.volume_up_rounded : Icons.play_arrow_rounded,
                        color: isCurrent ? AppColors.lemonGreen : Colors.grey,
                        size: 22,
                      ),
                    ],
                  ),
                ),
              );
            },
          )
        else
          // Compact Number Grid View
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 75,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.1,
            ),
            itemCount: filteredEpisodes.length,
            itemBuilder: (context, i) {
              final ep = filteredEpisodes[i];
              final isCurrent = player.currentEpisode?.number == ep.number;
              return InkWell(
                onTap: () => player.selectEpisode(ep),
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: isCurrent
                        ? AppColors.lemonGreen
                        : (ep.isFiller
                            ? Colors.orangeAccent.withValues(alpha: 0.12)
                            : (isDark ? AppColors.darkCard : AppColors.lightCard)),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: isCurrent
                          ? AppColors.lemonGreen
                          : (ep.isFiller
                              ? Colors.orangeAccent.withValues(alpha: 0.6)
                              : (isDark ? AppColors.darkBorder : AppColors.lightBorder)),
                    ),
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Text(
                        '${ep.number}',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: isCurrent
                              ? Colors.black
                              : (isDark ? Colors.white : Colors.black),
                        ),
                      ),
                      if (ep.isFiller)
                        Positioned(
                          top: 3,
                          right: 4,
                          child: Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: isCurrent ? Colors.black : Colors.orangeAccent,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  void _showEpisodeGridModal(BuildContext context, PlayerProvider player) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final episodes = List<Episode>.from(player.episodes);
    if (_isDescending) {
      episodes.sort((a, b) => b.number.compareTo(a.number));
    } else {
      episodes.sort((a, b) => a.number.compareTo(b.number));
    }
    final query = _episodeSearchQuery.trim();
    final modalEpisodes = query.isEmpty
        ? episodes
        : episodes.where((e) => e.number.toString().contains(query)).toList();

    showModalBottomSheet(
      context: context,
      backgroundColor: isDark ? AppColors.darkBackground : AppColors.lightBackground,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        return DraggableScrollableSheet(
          initialChildSize: 0.65,
          minChildSize: 0.4,
          maxChildSize: 0.9,
          expand: false,
          builder: (context, scrollCtrl) {
            return Column(
              children: [
                Container(
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'All Episodes (${modalEpisodes.length})',
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: GridView.builder(
                    controller: scrollCtrl,
                    padding: const EdgeInsets.all(16),
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 75,
                      mainAxisSpacing: 10,
                      crossAxisSpacing: 10,
                      childAspectRatio: 1.1,
                    ),
                    itemCount: modalEpisodes.length,
                    itemBuilder: (context, i) {
                      final ep = modalEpisodes[i];
                      final isCurrent = player.currentEpisode?.number == ep.number;
                      return InkWell(
                        onTap: () {
                          Navigator.pop(ctx);
                          player.selectEpisode(ep);
                          if (_episodeScrollController.hasClients) {
                            final target = (i * 64.0).clamp(
                              0.0,
                              _episodeScrollController.position.maxScrollExtent,
                            );
                            _episodeScrollController.animateTo(
                              target,
                              duration: const Duration(milliseconds: 300),
                              curve: Curves.easeOut,
                            );
                          }
                        },
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isCurrent
                                ? AppColors.lemonGreen
                                : (isDark ? AppColors.darkCard : AppColors.lightCard),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: isCurrent
                                  ? AppColors.lemonGreen
                                  : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
                            ),
                          ),
                          child: Text(
                            '${ep.number}',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: isCurrent
                                  ? Colors.black
                                  : (isDark ? Colors.white : Colors.black),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildCollapsibleHeader({
    required IconData icon,
    required String title,
    required bool isExpanded,
    required VoidCallback onTap,
    required bool isDark,
    String? badge,
    Widget? trailing,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: isDark ? AppColors.darkCard : AppColors.lightCard,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
          ),
        ),
        child: Row(
          children: [
            Icon(
              isExpanded ? Icons.arrow_drop_down_rounded : Icons.arrow_right_rounded,
              color: AppColors.lemonGreen,
              size: 22,
            ),
            const SizedBox(width: 4),
            Icon(icon, size: 16, color: AppColors.lemonGreen),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.4,
                ),
              ),
            ),
            if (trailing != null) ...[
              trailing,
              const SizedBox(width: 8),
            ],
            if (badge != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.lemonGreen.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  badge,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: AppColors.lemonGreen,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDetailTile(String label, String value, bool isDark) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF141414) : AppColors.lightCard,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }

  Widget _buildSynopsisSection(Anime anime) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cleanRels = anime.cleanRelations;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 1. Description (AllManga style collapsible)
        _buildCollapsibleHeader(
          icon: Icons.description_outlined,
          title: 'DESCRIPTION',
          isExpanded: _descExpanded,
          onTap: () => setState(() => _descExpanded = !_descExpanded),
          isDark: isDark,
        ),
        if (_descExpanded)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 10, 4, 12),
            child: Text(
              anime.description.isNotEmpty
                  ? anime.description
                  : 'No description available.',
              style: TextStyle(
                fontSize: 13,
                height: 1.45,
                color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
              ),
            ),
          )
        else
          const SizedBox(height: 10),

        // 2. Metadata & Scores Grid (AllManga / MAL style)
        _buildCollapsibleHeader(
          icon: Icons.info_outline_rounded,
          title: 'DETAILS & SCORES',
          isExpanded: _detailsExpanded,
          onTap: () => setState(() => _detailsExpanded = !_detailsExpanded),
          isDark: isDark,
          badge: anime.averageScore > 0 ? '${anime.scoreFormatted} / 10' : null,
        ),
        if (_detailsExpanded)
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 12),
            child: Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                SizedBox(
                  width: 170,
                  child: _buildDetailTile('Type', anime.format, isDark),
                ),
                SizedBox(
                  width: 170,
                  child: _buildDetailTile('Status', anime.status.replaceAll('_', ' '), isDark),
                ),
                if (anime.countryOfOrigin != null && anime.countryOfOrigin!.isNotEmpty)
                  SizedBox(
                    width: 170,
                    child: _buildDetailTile('Country', anime.countryOfOrigin!, isDark),
                  ),
                if (anime.season != null || anime.seasonYear != null)
                  SizedBox(
                    width: 170,
                    child: _buildDetailTile(
                      'Season',
                      '${anime.season ?? ''} ${anime.seasonYear ?? ''}'.trim(),
                      isDark,
                    ),
                  ),
                SizedBox(
                  width: 170,
                  child: _buildDetailTile(
                    'Episodes',
                    anime.episodes != null ? '${anime.episodes} Episodes' : 'Ongoing',
                    isDark,
                  ),
                ),
                if (anime.duration != null && anime.duration! > 0)
                  SizedBox(
                    width: 170,
                    child: _buildDetailTile('Duration', '${anime.duration} min / ep', isDark),
                  ),
                if (anime.studios.isNotEmpty)
                  SizedBox(
                    width: 170,
                    child: _buildDetailTile('Studios', anime.studios.join(', '), isDark),
                  ),
                if (anime.releaseDateLabel != null)
                  SizedBox(
                    width: 170,
                    child: _buildDetailTile('Release Date', anime.releaseDateLabel!, isDark),
                  ),
                SizedBox(
                  width: 170,
                  child: _buildDetailTile(
                    (anime.externalScoreSource != null &&
                            anime.externalScoreSource!.isNotEmpty) ||
                        (anime.hianimeSlug?.startsWith('live_action::') ?? false)
                        ? '${anime.externalScoreSource?.isNotEmpty == true ? anime.externalScoreSource! : 'IMDb'} Score'
                        : 'AniList Score',
                    anime.averageScore > 0
                        ? (anime.externalScoreSource != null ||
                                (anime.hianimeSlug?.startsWith('live_action::') ?? false)
                            ? '★ ${anime.scoreFormatted} / 10'
                            : '${anime.averageScore.round()}% (${anime.scoreFormatted})')
                        : 'N/A',
                    isDark,
                  ),
                ),
                ListenableBuilder(
                  listenable: MalScoreService.instance,
                  builder: (_, _) {
                    final mal = anime.malScore ??
                        MalScoreService.instance.getCachedAnimeScore(anime.malId);
                    if (mal == null || mal <= 0) return const SizedBox.shrink();
                    return SizedBox(
                      width: 170,
                      child: _buildDetailTile(
                        'MAL Score',
                        '★ ${mal.toStringAsFixed(2)} / 10',
                        isDark,
                      ),
                    );
                  },
                ),
                if (anime.malId != null)
                  SizedBox(
                    width: 170,
                    child: _buildDetailTile('MyAnimeList ID', 'MAL #${anime.malId}', isDark),
                  ),
              ],
            ),
          )
        else
          const SizedBox(height: 10),

        // 3. Genres & Tags (Collapsible)
        if (anime.genres.isNotEmpty || anime.tags.isNotEmpty) ...[
          _buildCollapsibleHeader(
            icon: Icons.local_offer_outlined,
            title: 'GENRES & TAGS',
            isExpanded: _genresExpanded,
            onTap: () => setState(() => _genresExpanded = !_genresExpanded),
            isDark: isDark,
            badge: '${anime.genres.length + anime.tags.length}',
          ),
          if (_genresExpanded)
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (anime.genres.isNotEmpty)
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: anime.genres.map((g) {
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: AppColors.lemonGreen.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: AppColors.lemonGreen.withValues(alpha: 0.4),
                            ),
                          ),
                          child: Text(
                            g.toUpperCase(),
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                              color: AppColors.lemonGreen,
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  if (anime.tags.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: anime.tags.take(16).map((tag) {
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: isDark ? AppColors.chipBackgroundDark : AppColors.chipBackgroundLight,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(tag, style: const TextStyle(fontSize: 11)),
                        );
                      }).toList(),
                    ),
                  ],
                ],
              ),
            )
          else
            const SizedBox(height: 10),
        ],

        // 4. Related Shows (AllManga style collapsible)
        if (cleanRels.isNotEmpty) ...[
          _buildCollapsibleHeader(
            icon: Icons.live_tv_rounded,
            title: 'RELATED SHOWS & SEASONS',
            isExpanded: _relationsExpanded,
            onTap: () => setState(() => _relationsExpanded = !_relationsExpanded),
            isDark: isDark,
            badge: '${cleanRels.length}',
          ),
          if (_relationsExpanded)
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: cleanRels.take(12).map((rel) {
                  return InkWell(
                    onTap: () {
                      setState(() => _selectedMainTab = 2);
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(
                        color: isDark ? const Color(0xFF161616) : AppColors.lightCard,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                        ),
                      ),
                      child: Text(
                        '${rel.relationType.replaceAll('_', ' ')}: ${rel.title} (${rel.format})',
                        style: const TextStyle(fontSize: 11.5, color: AppColors.lemonGreen),
                      ),
                    ),
                  );
                }).toList(),
              ),
            )
          else
            const SizedBox(height: 10),
        ],

        // 5. Characters / Actors (AllManga style collapsible)
        if (anime.characters.isNotEmpty) ...[
          Builder(
            builder: (context) {
              final hasAnyVa = anime.characters.any((c) => c.voiceActors.isNotEmpty);
              final hasEnglishVa = anime.characters.any((c) => c.englishVoiceActor != null);
              final isPortrait = MediaQuery.sizeOf(context).width < 600;
              final cardWidth = isPortrait ? 232.0 : 250.0;
              final listHeight = hasAnyVa ? 128.0 : 100.0;

              Widget? vaToggle;
              if (hasEnglishVa) {
                vaToggle = Container(
                  decoration: BoxDecoration(
                    color: isDark ? Colors.black26 : Colors.black.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: ['JP', 'EN'].map((lang) {
                      final active = _vaLanguage == lang;
                      return GestureDetector(
                        onTap: () => setState(() => _vaLanguage = lang),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: active ? AppColors.lemonGreen : Colors.transparent,
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Text(
                            lang,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: active
                                  ? Colors.black
                                  : (isDark ? Colors.white70 : Colors.black54),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                );
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildCollapsibleHeader(
                    icon: Icons.people_outline_rounded,
                    title: (anime.hianimeSlug?.startsWith('live_action::') ?? false)
                        ? 'CAST & CHARACTERS'
                        : 'CHARACTERS',
                    isExpanded: _charactersExpanded,
                    onTap: () => setState(() => _charactersExpanded = !_charactersExpanded),
                    isDark: isDark,
                    badge: '${anime.characters.length}',
                    trailing: vaToggle,
                  ),
                  if (_charactersExpanded)
                    Padding(
                      padding: const EdgeInsets.only(top: 10, bottom: 8),
                      child: SizedBox(
                        height: listHeight,
                        child: HorizontalFadeScrollBar(
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: anime.characters.length,
                            separatorBuilder: (_, _) => const SizedBox(width: 10),
                            itemBuilder: (context, index) {
                              final ch = anime.characters[index];
                              final va = _vaLanguage == 'EN'
                                  ? (ch.englishVoiceActor ?? ch.primaryVoiceActor)
                                  : (ch.japaneseVoiceActor ?? ch.primaryVoiceActor);
                              final altEnVa = _vaLanguage == 'JP' ? ch.englishVoiceActor : null;
                              return Container(
                                width: cardWidth,
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: isDark ? const Color(0xFF161616) : AppColors.lightCard,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                                  ),
                                ),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Row(
                                      children: [
                                        CircleAvatar(
                                          radius: hasAnyVa ? 24 : 28,
                                          backgroundColor: Colors.grey.shade800,
                                          backgroundImage:
                                              ch.imageUrl != null && ch.imageUrl!.isNotEmpty
                                                  ? CachedNetworkImageProvider(ch.imageUrl!)
                                                  : null,
                                          child: ch.imageUrl == null || ch.imageUrl!.isEmpty
                                              ? const Icon(Icons.person, color: Colors.grey)
                                              : null,
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Column(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                ch.name,
                                                maxLines: hasAnyVa ? 1 : 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              Container(
                                                padding: const EdgeInsets.symmetric(
                                                    horizontal: 6, vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: ch.role.toUpperCase() == 'MAIN'
                                                      ? AppColors.lemonGreen
                                                      : Colors.grey.withValues(alpha: 0.25),
                                                  borderRadius: BorderRadius.circular(4),
                                                ),
                                                child: Text(
                                                  ch.role,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 9.5,
                                                    fontWeight: FontWeight.bold,
                                                    color: ch.role.toUpperCase() == 'MAIN'
                                                        ? Colors.black
                                                        : Colors.white70,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (va != null) ...[
                                      const SizedBox(height: 7),
                                      Container(
                                        height: 1,
                                        color: (isDark
                                                ? AppColors.darkBorder
                                                : AppColors.lightBorder)
                                            .withValues(alpha: 0.6),
                                      ),
                                      const SizedBox(height: 6),
                                      Row(
                                        children: [
                                          CircleAvatar(
                                            radius: 12,
                                            backgroundColor: Colors.grey.shade800,
                                            backgroundImage:
                                                va.imageUrl != null && va.imageUrl!.isNotEmpty
                                                    ? CachedNetworkImageProvider(va.imageUrl!)
                                                    : null,
                                            child: va.imageUrl == null || va.imageUrl!.isEmpty
                                                ? const Icon(Icons.mic_none,
                                                    size: 13, color: Colors.grey)
                                                : null,
                                          ),
                                          const SizedBox(width: 6),
                                          if (va.shortLanguageCode.isNotEmpty) ...[
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                  horizontal: 4, vertical: 1),
                                              decoration: BoxDecoration(
                                                color: AppColors.lemonGreen.withValues(alpha: 0.16),
                                                borderRadius: BorderRadius.circular(3),
                                              ),
                                              child: Text(
                                                va.shortLanguageCode,
                                                style: const TextStyle(
                                                  fontSize: 8.5,
                                                  fontWeight: FontWeight.bold,
                                                  color: AppColors.lemonGreen,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 5),
                                          ],
                                          Expanded(
                                            child: Text(
                                              va.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: isDark
                                                    ? AppColors.darkTextSecondary
                                                    : AppColors.lightTextSecondary,
                                              ),
                                            ),
                                          ),
                                          if (altEnVa != null) ...[
                                            const SizedBox(width: 4),
                                            Tooltip(
                                              message: 'EN: ${altEnVa.name}',
                                              child: Text(
                                                '+EN',
                                                style: TextStyle(
                                                  fontSize: 9,
                                                  fontWeight: FontWeight.bold,
                                                  color: isDark
                                                      ? AppColors.darkTextMuted
                                                      : AppColors.lightTextMuted,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ],
    );
  }

  void _showServerPickerModal(PlayerProvider player) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? const Color(0xFF161616) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        final maxH = MediaQuery.of(ctx).size.height * 0.85;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxH),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.dns_rounded, color: AppColors.lemonGreen, size: 22),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Select Streaming Server',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'If current stream buffers or lags, switch to an alternative server mirror:',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  const Divider(height: 24),
                  ...player.servers.map((s) {
                    final isCurrent = player.currentServer?.serverName == s.serverName &&
                        player.currentServer?.category == s.category;
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        isCurrent ? Icons.check_circle : Icons.radio_button_unchecked,
                        color: isCurrent ? AppColors.lemonGreen : Colors.grey,
                      ),
                      title: Text(
                        s.serverName,
                        style: TextStyle(
                          fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
                          color: isCurrent ? AppColors.lemonGreen : (isDark ? Colors.white : Colors.black),
                        ),
                      ),
                      subtitle: Text(
                        'Category: ${s.category.toUpperCase()} • Direct High-Speed CDN',
                        style: const TextStyle(fontSize: 11, color: Colors.grey),
                      ),
                      trailing: isCurrent
                          ? Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: AppColors.lemonGreen.withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Text(
                                'ACTIVE',
                                style: TextStyle(color: AppColors.lemonGreen, fontSize: 10, fontWeight: FontWeight.bold),
                              ),
                            )
                          : null,
                      onTap: () {
                        Navigator.pop(ctx);
                        player.switchServer(s);
                      },
                    );
                  }),
                  const SizedBox(height: 12),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _showQualityModal(PlayerProvider player) {
    _showSettingsModal(player);
  }

  void _showSettingsModal(PlayerProvider player) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? const Color(0xFF161616) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            final speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
            final qualities = ['auto', '1080p', '720p', '480p', '360p'];

            return DraggableScrollableSheet(
              initialChildSize: 0.72,
              minChildSize: 0.45,
              maxChildSize: 0.92,
              expand: false,
              builder: (context, scrollCtrl) {
                return ListView(
                  controller: scrollCtrl,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  children: [
                    // Sheet Handle
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: Colors.grey.withValues(alpha: 0.35),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    // Header
                    Row(
                      children: [
                        const Icon(Icons.tune_rounded, color: AppColors.lemonGreen, size: 22),
                        const SizedBox(width: 8),
                        const Text(
                          'Player Settings',
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.close, size: 20),
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                    const Divider(height: 20),

                    // 1. Streaming Server Selection
                    if (player.servers.isNotEmpty) ...[
                      const Text(
                        'Streaming Server',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Colors.grey),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: player.servers.map((s) {
                          final isCurrent = player.currentServer?.serverName == s.serverName &&
                              player.currentServer?.category == s.category;
                          return ChoiceChip(
                            label: Text('${s.serverName} (${s.category.toUpperCase()})'),
                            selected: isCurrent,
                            selectedColor: AppColors.lemonGreen,
                            labelStyle: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: isCurrent ? Colors.black : (isDark ? Colors.white : Colors.black),
                            ),
                            onSelected: (selected) {
                              if (selected) {
                                Navigator.pop(ctx);
                                player.switchServer(s);
                              }
                            },
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 18),
                    ],

                    // 2. Video Quality
                    const Text(
                      'Video Quality',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Colors.grey),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: qualities.map((q) {
                        final isSel = player.selectedQuality == q;
                        return ChoiceChip(
                          label: Text(q.toUpperCase()),
                          selected: isSel,
                          selectedColor: AppColors.lemonGreen,
                          labelStyle: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: isSel ? Colors.black : (isDark ? Colors.white : Colors.black),
                          ),
                          onSelected: (selected) {
                            if (selected) {
                              player.setQuality(q);
                              setModalState(() {});
                            }
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 18),

                    // 3. Playback Speed
                    const Text(
                      'Playback Speed',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Colors.grey),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: speeds.map((sp) {
                        final isSel = _playbackSpeed == sp;
                        return ChoiceChip(
                          label: Text(sp == 1.0 ? 'Normal (1x)' : '${sp}x'),
                          selected: isSel,
                          selectedColor: AppColors.lemonGreen,
                          labelStyle: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: isSel ? Colors.black : (isDark ? Colors.white : Colors.black),
                          ),
                          onSelected: (selected) {
                            if (selected) {
                              _controller?.setPlaybackSpeed(sp);
                              setState(() => _playbackSpeed = sp);
                              setModalState(() {});
                            }
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 18),

                    // 4. Volume Adjustment & Volume Boost
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Volume',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Colors.grey),
                        ),
                        Text(
                          '${(_currentVolume * 100).toInt()}%',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        Icon(
                          _currentVolume == 0 ? Icons.volume_off : Icons.volume_up,
                          size: 20,
                          color: AppColors.lemonGreen,
                        ),
                        Expanded(
                          child: Slider(
                            value: _currentVolume,
                            min: 0.0,
                            max: 1.0,
                            activeColor: AppColors.lemonGreen,
                            inactiveColor: Colors.grey.withValues(alpha: 0.3),
                            onChanged: (val) {
                              _controller?.setVolume((val * _volumeBoost).clamp(0.0, 1.0));
                              setState(() => _currentVolume = val);
                              setModalState(() {});
                            },
                          ),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        const Text('Volume Boost: ', style: TextStyle(fontSize: 12, color: Colors.grey)),
                        const SizedBox(width: 8),
                        ...[1.0, 1.25, 1.5].map((b) {
                          final isSel = _volumeBoost == b;
                          return Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              label: Text(b == 1.0 ? 'Off' : '${((b - 1.0) * 100).toInt()}%+'),
                              selected: isSel,
                              selectedColor: AppColors.lemonGreen,
                              labelStyle: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: isSel ? Colors.black : (isDark ? Colors.white : Colors.black),
                              ),
                              onSelected: (selected) {
                                if (selected) {
                                  _controller?.setVolume((_currentVolume * b).clamp(0.0, 1.0));
                                  setState(() => _volumeBoost = b);
                                  setModalState(() {});
                                }
                              },
                            ),
                          );
                        }),
                      ],
                    ),
                    const SizedBox(height: 18),

                    // 5. Subtitle Provider, Language & Customization
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Subtitles (CC)',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Colors.grey),
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextButton.icon(
                              onPressed: () {
                                Navigator.pop(ctx);
                                _showSearchSubtitlesDialog(player);
                              },
                              icon: const Icon(Icons.search, size: 15),
                              label: const Text('Search Subtitles', style: TextStyle(fontSize: 12)),
                            ),
                            TextButton.icon(
                              onPressed: () {
                                Navigator.pop(ctx);
                                _showAudioSubtitlesSheet(player);
                              },
                              icon: const Icon(Icons.subtitles_outlined, size: 15),
                              label: const Text('Languages', style: TextStyle(fontSize: 12)),
                            ),
                            Switch(
                              value: player.subtitlesEnabled,
                              activeThumbColor: AppColors.lemonGreen,
                              onChanged: (val) {
                                player.toggleSubtitles();
                                setModalState(() {});
                                setState(() {});
                              },
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const Text('Subtitle Provider', style: TextStyle(fontSize: 12, color: Colors.grey)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _subtitleProviders.map((p) {
                        final id = p['id']!;
                        final isSel = player.subtitleProvider == id;
                        return ChoiceChip(
                          label: Text(p['label']!),
                          selected: isSel,
                          selectedColor: AppColors.lemonGreen,
                          labelStyle: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: isSel ? Colors.black : (isDark ? Colors.white : Colors.black),
                          ),
                          onSelected: (selected) async {
                            if (selected) {
                              await player.setSubtitleProvider(id);
                              if (ctx.mounted) setModalState(() {});
                              if (mounted) setState(() {});
                            }
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 10),
                    const SizedBox(height: 4),

                    // Subtitle Color
                    const Text('Subtitle Color', style: TextStyle(fontSize: 12, color: Colors.grey)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        {'label': 'Pure White', 'color': Colors.white},
                        {'label': 'Classic Yellow', 'color': const Color(0xFFFFE600)},
                        {'label': 'Soft Cyan', 'color': const Color(0xFF00E5FF)},
                        {'label': 'Lemon Green', 'color': AppColors.lemonGreen},
                      ].map((c) {
                        final col = c['color'] as Color;
                        final isSel = _subtitleColor.toARGB32() == col.toARGB32();
                        return ChoiceChip(
                          avatar: CircleAvatar(backgroundColor: col, radius: 7),
                          label: Text(c['label'] as String),
                          selected: isSel,
                          selectedColor: AppColors.lemonGreen,
                          labelStyle: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: isSel ? Colors.black : (isDark ? Colors.white : Colors.black),
                          ),
                          onSelected: (selected) {
                            if (selected) {
                              setState(() => _subtitleColor = col);
                              setModalState(() {});
                            }
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),

                    // Subtitle Font Size
                    const Text('Subtitle Size', style: TextStyle(fontSize: 12, color: Colors.grey)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        {'label': 'Compact (22px)', 'size': 22.0},
                        {'label': 'Normal (30px)', 'size': 30.0},
                        {'label': 'Large (38px)', 'size': 38.0},
                        {'label': 'Huge (46px)', 'size': 46.0},
                        {'label': 'Maximum (54px)', 'size': 54.0},
                      ].map((s) {
                        final sz = s['size'] as double;
                        final isSel = _subtitleFontSize == sz;
                        return ChoiceChip(
                          label: Text(s['label'] as String),
                          selected: isSel,
                          selectedColor: AppColors.lemonGreen,
                          labelStyle: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: isSel ? Colors.black : (isDark ? Colors.white : Colors.black),
                          ),
                          onSelected: (selected) {
                            if (selected) {
                              setState(() => _subtitleFontSize = sz);
                              setModalState(() {});
                            }
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),

                    // Subtitle Background Style
                    const Text('Subtitle Box Style', style: TextStyle(fontSize: 12, color: Colors.grey)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        {'label': 'Clean Outline (Koto)', 'style': 0},
                        {'label': 'Semi-transparent Pill', 'style': 1},
                        {'label': 'Solid Black Box', 'style': 2},
                      ].map((b) {
                        final st = b['style'] as int;
                        final isSel = _subtitleBgStyle == st;
                        return ChoiceChip(
                          label: Text(b['label'] as String),
                          selected: isSel,
                          selectedColor: AppColors.lemonGreen,
                          labelStyle: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: isSel ? Colors.black : (isDark ? Colors.white : Colors.black),
                          ),
                          onSelected: (selected) {
                            if (selected) {
                              setState(() => _subtitleBgStyle = st);
                              setModalState(() {});
                            }
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 14),

                    // Live Subtitle Preview Box
                    const Text('Live Preview', style: TextStyle(fontSize: 12, color: Colors.grey)),
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
                      decoration: BoxDecoration(
                        color: Colors.black87,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.grey.withValues(alpha: 0.2)),
                      ),
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                          decoration: BoxDecoration(
                            color: _subtitleBgStyle == 0
                                ? Colors.transparent
                                : (_subtitleBgStyle == 1
                                    ? Colors.black.withValues(alpha: 0.75)
                                    : Colors.black),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            "We're here live at the press conference.",
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: _subtitleColor,
                              fontSize: _subtitleFontSize,
                              fontWeight: FontWeight.bold,
                              shadows: [
                                const Shadow(offset: Offset(-1.5, -1.5), blurRadius: 2, color: Colors.black),
                                const Shadow(offset: Offset(1.5, -1.5), blurRadius: 2, color: Colors.black),
                                const Shadow(offset: Offset(1.5, 1.5), blurRadius: 2, color: Colors.black),
                                const Shadow(offset: Offset(-1.5, 1.5), blurRadius: 2, color: Colors.black),
                                const Shadow(offset: Offset(0, 0), blurRadius: 8, color: Colors.black),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  void _showAudioSubtitlesSheet(PlayerProvider player) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: isDark ? AppColors.darkCard : Colors.white,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) {
        return Consumer<PlayerProvider>(
          builder: (ctx, p, _) {
            final tracks = p.availableSubtitles;
            final offsetSec = (p.subtitleOffsetMs / 1000.0).toStringAsFixed(1);
            return DraggableScrollableSheet(
              initialChildSize: 0.62,
              minChildSize: 0.4,
              maxChildSize: 0.88,
              expand: false,
              builder: (_, scrollCtrl) {
                return ListView(
                  controller: scrollCtrl,
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: Colors.grey.withValues(alpha: 0.4),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        const Icon(Icons.subtitles, color: AppColors.lemonGreen, size: 20),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Audio & Subtitles',
                            style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                          ),
                        ),
                        if (p.isLoadingOpenSubtitles)
                          const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppColors.lemonGreen,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // Subtitle Provider selector
                    const Text(
                      'Subtitle Provider',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.grey),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _subtitleProviders.map((item) {
                        final id = item['id']!;
                        final selected = p.subtitleProvider == id;
                        return ChoiceChip(
                          label: Text(item['label']!),
                          selected: selected,
                          selectedColor: AppColors.lemonGreen,
                          labelStyle: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: selected ? Colors.black : (isDark ? Colors.white : Colors.black87),
                          ),
                          onSelected: (val) {
                            if (val) p.setSubtitleProvider(id);
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),

                    // Quick Actions: Search Subtitles + Customize appearance + Sync to audio
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        ActionChip(
                          avatar: const Icon(Icons.search, size: 16, color: AppColors.lemonGreen),
                          label: const Text('Search Subtitles', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _showSearchSubtitlesDialog(p);
                          },
                        ),
                        ActionChip(
                          avatar: const Icon(Icons.palette_outlined, size: 16),
                          label: const Text('Customize appearance', style: TextStyle(fontSize: 12)),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _showSettingsModal(p);
                          },
                        ),
                        ActionChip(
                          label: const Text('-10s', style: TextStyle(fontSize: 12)),
                          onPressed: () => p.setSubtitleOffsetMs(p.subtitleOffsetMs - 10000),
                        ),
                        ActionChip(
                          label: const Text('-5s', style: TextStyle(fontSize: 12)),
                          onPressed: () => p.setSubtitleOffsetMs(p.subtitleOffsetMs - 5000),
                        ),
                        ActionChip(
                          avatar: const Icon(Icons.replay_5, size: 16),
                          label: const Text('-0.5s', style: TextStyle(fontSize: 12)),
                          onPressed: () => p.setSubtitleOffsetMs(p.subtitleOffsetMs - 500),
                        ),
                        ActionChip(
                          avatar: const Icon(Icons.av_timer, size: 16),
                          label: Text(
                            p.subtitleOffsetMs == 0 ? 'Sync: 0.0s' : 'Sync: ${p.subtitleOffsetMs > 0 ? '+' : ''}${offsetSec}s',
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                          ),
                          onPressed: () => p.setSubtitleOffsetMs(0),
                        ),
                        ActionChip(
                          avatar: const Icon(Icons.forward_5, size: 16),
                          label: const Text('+0.5s', style: TextStyle(fontSize: 12)),
                          onPressed: () => p.setSubtitleOffsetMs(p.subtitleOffsetMs + 500),
                        ),
                        ActionChip(
                          label: const Text('+5s', style: TextStyle(fontSize: 12)),
                          onPressed: () => p.setSubtitleOffsetMs(p.subtitleOffsetMs + 5000),
                        ),
                        ActionChip(
                          label: const Text('+10s', style: TextStyle(fontSize: 12)),
                          onPressed: () => p.setSubtitleOffsetMs(p.subtitleOffsetMs + 10000),
                        ),
                      ],
                    ),
                    const Divider(height: 22),

                    // Language / Track list
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        !p.subtitlesEnabled ? Icons.check : Icons.subtitles_off_outlined,
                        color: !p.subtitlesEnabled ? AppColors.lemonGreen : Colors.grey,
                        size: 20,
                      ),
                      title: Text(
                        'Off',
                        style: TextStyle(
                          fontWeight: !p.subtitlesEnabled ? FontWeight.bold : FontWeight.normal,
                          color: !p.subtitlesEnabled ? AppColors.lemonGreen : null,
                        ),
                      ),
                      onTap: () {
                        p.toggleSubtitles(false);
                        Navigator.pop(ctx);
                      },
                    ),
                    if (tracks.isEmpty && !p.isLoadingOpenSubtitles)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          'No subtitles found for this stream/provider yet.',
                          style: TextStyle(fontSize: 12, color: Colors.grey),
                        ),
                      ),
                    ...tracks.map((t) {
                      final isSelected = p.subtitlesEnabled &&
                          p.selectedSubtitleTrack?.file == t.file;
                      final badgeText = _subtitleBadgeLabel(t.provider);
                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          isSelected ? Icons.check : Icons.translate,
                          color: isSelected ? AppColors.lemonGreen : Colors.grey,
                          size: 19,
                        ),
                        title: Text(
                          t.label,
                          style: TextStyle(
                            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                            color: isSelected ? AppColors.lemonGreen : null,
                          ),
                        ),
                        trailing: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.grey.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            badgeText,
                            style: const TextStyle(fontSize: 10, color: Colors.grey),
                          ),
                        ),
                        onTap: () async {
                          await p.selectSubtitleTrack(t);
                          if (ctx.mounted) Navigator.pop(ctx);
                        },
                      );
                    }),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  static const List<Map<String, String>> _subtitleProviders = [
    {'id': 'all', 'label': 'All Sources'},
    {'id': 'builtin', 'label': 'Built-in Server'},
    {'id': 'cno', 'label': 'Beta.cno'},
    {'id': 'gestdown', 'label': 'Gestdown'},
    {'id': 'cc_edatribe', 'label': 'Anime CC'},
    {'id': 'subsource', 'label': 'SubSource'},
    {'id': 'opensubtitles', 'label': 'OpenSubtitles v3'},
    {'id': 'opensubtitles_rest', 'label': 'OpenSubtitles Archive'},
    {'id': 'yify', 'label': 'YIFY / YTS'},
  ];

  static String _subtitleBadgeLabel(String provider) => switch (provider) {
        'cno' => 'Beta.cno',
        'gestdown' => 'Gestdown',
        'cc_edatribe' => 'Anime CC',
        'subsource' => 'SubSource',
        'opensubtitles' => 'OS v3',
        'opensubtitles_rest' => 'OS Rest',
        'yify' => 'YIFY',
        'subdl' => 'SubDL',
        _ => 'Server',
      };

  Future<void> _showSearchSubtitlesDialog(PlayerProvider player) async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final rawTitle = player.currentAnime?.title ?? '';
    final cleanDefaultTitle = rawTitle
        .replaceAll(RegExp(r'\(\d{4}\)$'), '')
        .trim();
    final epNum = player.currentEpisode?.number ?? 1;
    final epId = player.currentEpisode?.id ?? '';
    final sMatch = RegExp(r'^s0*(\d+)_e0*(\d+)$').firstMatch(epId);
    final defaultSeason = int.tryParse(sMatch?.group(1) ?? '') ?? 1;
    final defaultEp = int.tryParse(sMatch?.group(2) ?? '') ?? epNum;
    bool isMovie = player.episodes.length <= 1 &&
        (player.currentAnime?.format.toUpperCase() == 'MOVIE');

    final queryCtrl = TextEditingController(text: cleanDefaultTitle);
    final seasonCtrl = TextEditingController(text: '$defaultSeason');
    final epCtrl = TextEditingController(text: '$defaultEp');

    List<SubtitleTrack> results = [];
    bool searching = false;
    bool hasSearched = false;
    bool triggeredInitial = false;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: isDark ? AppColors.darkCard : Colors.white,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            Future<void> runSearch() async {
              final q = queryCtrl.text.trim();
              if (q.isEmpty) return;
              setSheetState(() {
                searching = true;
                hasSearched = true;
              });
              final sNum = int.tryParse(seasonCtrl.text.trim()) ?? 1;
              final eNum = int.tryParse(epCtrl.text.trim()) ?? 1;
              final found = await player.searchSubtitlesManually(
                query: q,
                season: isMovie ? null : sNum,
                episode: isMovie ? null : eNum,
                isMovie: isMovie,
              );
              if (ctx.mounted) {
                setSheetState(() {
                  results = found;
                  searching = false;
                });
              }
            }

            if (!triggeredInitial && cleanDefaultTitle.isNotEmpty) {
              triggeredInitial = true;
              Future.microtask(runSearch);
            }

            return Padding(
              padding: EdgeInsets.only(
                left: 18,
                right: 18,
                top: 14,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 18,
              ),
              child: SizedBox(
                height: MediaQuery.of(ctx).size.height * 0.72,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: Colors.grey.withValues(alpha: 0.4),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Icon(Icons.subtitles, color: AppColors.lemonGreen, size: 20),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Search Subtitles (SubSearch)',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close, size: 20),
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: queryCtrl,
                            textInputAction: TextInputAction.search,
                            onSubmitted: (_) => runSearch(),
                            decoration: InputDecoration(
                              hintText: 'Title (e.g. Squid Game, Attack on Titan)',
                              isDense: true,
                              filled: true,
                              fillColor: isDark ? Colors.black26 : Colors.grey.shade100,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton.icon(
                          onPressed: searching ? null : runSearch,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.lemonGreen,
                            foregroundColor: Colors.black,
                          ),
                          icon: const Icon(Icons.search, size: 17),
                          label: const Text('Search', style: TextStyle(fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        ChoiceChip(
                          label: const Text('Series / Anime'),
                          selected: !isMovie,
                          selectedColor: AppColors.lemonGreen,
                          labelStyle: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.bold,
                            color: !isMovie ? Colors.black : (isDark ? Colors.white : Colors.black87),
                          ),
                          onSelected: (_) => setSheetState(() => isMovie = false),
                        ),
                        const SizedBox(width: 8),
                        ChoiceChip(
                          label: const Text('Movie'),
                          selected: isMovie,
                          selectedColor: AppColors.lemonGreen,
                          labelStyle: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.bold,
                            color: isMovie ? Colors.black : (isDark ? Colors.white : Colors.black87),
                          ),
                          onSelected: (_) => setSheetState(() => isMovie = true),
                        ),
                        if (!isMovie) ...[
                          const Spacer(),
                          SizedBox(
                            width: 58,
                            child: TextField(
                              controller: seasonCtrl,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(labelText: 'S', isDense: true),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 58,
                            child: TextField(
                              controller: epCtrl,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(labelText: 'Ep', isDense: true),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const Divider(height: 18),
                    Expanded(
                      child: searching
                          ? const Center(
                              child: CircularProgressIndicator(color: AppColors.lemonGreen),
                            )
                          : (hasSearched && results.isEmpty)
                              ? Builder(
                                  builder: (_) {
                                    final builtIns = player.availableSubtitles
                                        .where((t) => t.provider == 'builtin')
                                        .map((t) => t.label)
                                        .toList();
                                    return Center(
                                      child: Text(
                                        'No subtitles found across Beta.cno, Gestdown, Anime CC, SubSource, OpenSubtitles, or YIFY.\nTry shortening the title or adjusting Season/Episode.'
                                        '${builtIns.isNotEmpty ? '\n\nBuilt-in stream tracks available in CC: ${builtIns.join(', ')}' : ''}',
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(fontSize: 12.5, color: Colors.grey),
                                      ),
                                    );
                                  },
                                )
                              : ListView.builder(
                                  itemCount: results.length,
                                  itemBuilder: (_, idx) {
                                    final t = results[idx];
                                    final badge = _subtitleBadgeLabel(t.provider);
                                    return ListTile(
                                      dense: true,
                                      contentPadding: EdgeInsets.zero,
                                      leading: const Icon(Icons.subtitles_outlined, color: AppColors.lemonGreen, size: 19),
                                      title: Text(
                                        t.label,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 13),
                                      ),
                                      trailing: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: Colors.grey.withValues(alpha: 0.18),
                                          borderRadius: BorderRadius.circular(5),
                                        ),
                                        child: Text(badge, style: const TextStyle(fontSize: 10, color: Colors.grey)),
                                      ),
                                      onTap: () async {
                                        await player.selectSubtitleTrack(t);
                                        if (ctx.mounted) Navigator.pop(ctx);
                                      },
                                    );
                                  },
                                ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );

    queryCtrl.dispose();
    seasonCtrl.dispose();
    epCtrl.dispose();
  }

  String _formatDuration(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}
