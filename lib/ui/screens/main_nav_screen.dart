import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/services/google_sync_service.dart';
import '../../core/services/update_check_service.dart';
import '../../providers/anime_provider.dart';
import '../../providers/bookmark_provider.dart';
import '../../providers/history_provider.dart';
import '../../providers/settings_provider.dart';
import '../widgets/update_dialog.dart';
import 'home_screen.dart';
import 'movies_screen.dart';
import 'live_action_screen.dart';
import 'manga_screen.dart';
import 'search_screen.dart';
import 'subscriptions_screen.dart';
import 'news_screen.dart';
import 'library_screen.dart';
import '../widgets/horizontal_fade_scroll_bar.dart';

class MainNavScreen extends StatefulWidget {
  final UpdateCheckService? updateCheckService;

  const MainNavScreen({
    super.key,
    this.updateCheckService,
  });

  @override
  State<MainNavScreen> createState() => _MainNavScreenState();
}

class _MainNavScreenState extends State<MainNavScreen> {
  int _currentIndex = 0;
  bool _initialSyncExecuted = false;
  bool _updateCheckExecuted = false;
  Timer? _periodicSyncTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_runInitialSyncThenStartTimer());
      unawaited(_runLaunchUpdateCheck());
    });
  }

  Future<void> _runLaunchUpdateCheck() async {
    if (_updateCheckExecuted || !mounted) return;
    _updateCheckExecuted = true;
    try {
      final service = widget.updateCheckService ??
          UpdateCheckService.debugOverride ??
          UpdateCheckService();
      final result = await service.checkForUpdates(force: false);
      if (!mounted) return;
      if (result.status == UpdateCheckStatus.updateAvailable &&
          result.update != null) {
        await showUpdateAvailableDialog(
          context,
          update: result.update!,
          service: service,
        );
      }
    } catch (_) {
      // Fail completely silently on launch checks.
    }
  }

  Future<void> _runInitialSyncThenStartTimer() async {
    if (_initialSyncExecuted || !mounted) return;
    _initialSyncExecuted = true;

    SettingsProvider? settings;
    BookmarkProvider? bookmarks;
    HistoryProvider? history;
    try {
      settings = Provider.of<SettingsProvider>(context, listen: false);
    } catch (_) {}
    try {
      bookmarks = Provider.of<BookmarkProvider>(context, listen: false);
    } catch (_) {}
    try {
      history = Provider.of<HistoryProvider>(context, listen: false);
    } catch (_) {}

    if (settings == null) return;
    settings.attachSyncProviders(bookmarks: bookmarks, history: history);

    if (settings.isGoogleSignedIn) {
      await settings.syncCloudBidirectional(
        force: true,
        bookmarkProvider: bookmarks,
        historyProvider: history,
      );
    }

    if (!mounted) return;
    _periodicSyncTimer?.cancel();
    _periodicSyncTimer = Timer.periodic(GoogleSyncService.autoSyncInterval, (_) {
      if (!mounted) return;
      if (!settings!.isGoogleSignedIn || settings.isSyncing) return;
      unawaited(
        settings.syncCloudBidirectional(
          force: true,
          bookmarkProvider: bookmarks,
          historyProvider: history,
        ),
      );
    });
  }

  @override
  void dispose() {
    _periodicSyncTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bookmarks = Provider.of<BookmarkProvider>(context);
    final animeProv = Provider.of<AnimeProvider>(context);
    final unreadSubs = bookmarks.countUnreadEpisodes(animeProv.recentEpisodes);

    final screens = [
      const HomeScreen(),
      MoviesScreen(isActive: _currentIndex == 1),
      const LiveActionScreen(),
      MangaScreen(isActive: _currentIndex == 3),
      const SearchScreen(),
      SubscriptionsScreen(
        isActive: _currentIndex == 5,
        onExploreTap: () {
          setState(() => _currentIndex = 0);
        },
      ),
      const NewsScreen(),
      const LibraryScreen(),
    ];

    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: screens,
      ),
      bottomNavigationBar: LayoutBuilder(
        builder: (context, constraints) {
          final isPortrait = constraints.maxWidth < 600;
          final navBg = isDark ? AppColors.darkBackground : AppColors.lightBackground;
          final selectedColor = isDark ? AppColors.lemonGreen : const Color(0xFF6B9400);
          final unselectedColor = isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted;

          if (!isPortrait) {
            return Container(
              decoration: BoxDecoration(
                color: navBg,
                border: Border(
                  top: BorderSide(
                    color: isDark ? AppColors.darkDivider : AppColors.lightDivider,
                    width: 0.8,
                  ),
                ),
              ),
              child: BottomNavigationBar(
                type: BottomNavigationBarType.fixed,
                backgroundColor: navBg,
                currentIndex: _currentIndex,
                onTap: (index) => setState(() => _currentIndex = index),
                selectedItemColor: selectedColor,
                unselectedItemColor: unselectedColor,
                selectedFontSize: 10.0,
                unselectedFontSize: 10.0,
                items: [
                  const BottomNavigationBarItem(
                    icon: Icon(Icons.home_outlined),
                    activeIcon: Icon(Icons.home),
                    label: 'Home',
                  ),
                  const BottomNavigationBarItem(
                    icon: Icon(Icons.movie_filter_outlined),
                    activeIcon: Icon(Icons.movie_filter_rounded),
                    label: 'Movies',
                  ),
                  const BottomNavigationBarItem(
                    icon: Icon(Icons.live_tv_outlined),
                    activeIcon: Icon(Icons.live_tv_rounded),
                    label: 'Live Action',
                  ),
                  const BottomNavigationBarItem(
                    icon: Icon(Icons.menu_book_outlined),
                    activeIcon: Icon(Icons.menu_book_rounded),
                    label: 'Manga/Novels',
                  ),
                  const BottomNavigationBarItem(
                    icon: Icon(Icons.search_outlined),
                    activeIcon: Icon(Icons.search),
                    label: 'Search',
                  ),
                  BottomNavigationBarItem(
                    icon: _subsIcon(Icons.subscriptions_outlined, unreadSubs),
                    activeIcon: _subsIcon(Icons.subscriptions, unreadSubs),
                    label: 'Subs',
                  ),
                  const BottomNavigationBarItem(
                    icon: Icon(Icons.newspaper_outlined),
                    activeIcon: Icon(Icons.newspaper_rounded),
                    label: 'News',
                  ),
                  const BottomNavigationBarItem(
                    icon: Icon(Icons.person_outline),
                    activeIcon: Icon(Icons.person),
                    label: 'You',
                  ),
                ],
              ),
            );
          }

          final navItems = [
            (icon: Icons.home_outlined, activeIcon: Icons.home, label: 'Home', badge: 0),
            (icon: Icons.movie_filter_outlined, activeIcon: Icons.movie_filter_rounded, label: 'Movies', badge: 0),
            (icon: Icons.live_tv_outlined, activeIcon: Icons.live_tv_rounded, label: 'Live Action', badge: 0),
            (icon: Icons.menu_book_outlined, activeIcon: Icons.menu_book_rounded, label: 'Manga/Novels', badge: 0),
            (icon: Icons.search_outlined, activeIcon: Icons.search, label: 'Search', badge: 0),
            (icon: Icons.subscriptions_outlined, activeIcon: Icons.subscriptions, label: 'Subs', badge: unreadSubs),
            (icon: Icons.newspaper_outlined, activeIcon: Icons.newspaper_rounded, label: 'News', badge: 0),
            (icon: Icons.person_outline, activeIcon: Icons.person, label: 'You', badge: 0),
          ];

          return Container(
            decoration: BoxDecoration(
              color: navBg,
              border: Border(
                top: BorderSide(
                  color: isDark ? AppColors.darkDivider : AppColors.lightDivider,
                  width: 0.8,
                ),
              ),
            ),
            child: SafeArea(
              top: false,
              child: SizedBox(
                height: 60,
                child: HorizontalFadeScrollBar(
                  fadeColor: navBg,
                  fadeWidth: 28,
                  builder: (context, controller) => SingleChildScrollView(
                    controller: controller,
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Row(
                      children: [
                        for (int i = 0; i < navItems.length; i++)
                          InkWell(
                            onTap: () => setState(() => _currentIndex = i),
                            borderRadius: BorderRadius.circular(10),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minWidth: 74, minHeight: 56),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (navItems[i].badge > 0)
                                      _subsIcon(
                                        _currentIndex == i ? navItems[i].activeIcon : navItems[i].icon,
                                        navItems[i].badge,
                                      )
                                    else
                                      Icon(
                                        _currentIndex == i ? navItems[i].activeIcon : navItems[i].icon,
                                        size: 22,
                                        color: _currentIndex == i ? selectedColor : unselectedColor,
                                      ),
                                    const SizedBox(height: 3),
                                    Text(
                                      navItems[i].label,
                                      maxLines: 1,
                                      softWrap: false,
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: _currentIndex == i ? FontWeight.bold : FontWeight.w500,
                                        color: _currentIndex == i ? selectedColor : unselectedColor,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _subsIcon(IconData icon, int unreadCount) {
    if (unreadCount <= 0) return Icon(icon);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Icon(icon),
        Positioned(
          right: -6,
          top: -4,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
            decoration: BoxDecoration(
              color: Colors.redAccent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              unreadCount > 9 ? '9+' : '$unreadCount',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 8.5,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
