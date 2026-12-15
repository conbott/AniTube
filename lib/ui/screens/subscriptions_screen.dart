import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/anime.dart';
import '../../providers/anime_provider.dart';
import '../../providers/bookmark_provider.dart';
import '../widgets/anime_card.dart';
import '../widgets/bookmark_import_dialog.dart';
import '../widgets/episode_thumb_card.dart';
import '../widgets/horizontal_fade_scroll_bar.dart';
import 'player_screen.dart';

class SubscriptionsScreen extends StatefulWidget {
  final VoidCallback onExploreTap;
  final bool isActive;

  const SubscriptionsScreen({
    super.key,
    required this.onExploreTap,
    this.isActive = true,
  });

  @override
  State<SubscriptionsScreen> createState() => _SubscriptionsScreenState();
}

class _SubscriptionsScreenState extends State<SubscriptionsScreen> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  String _searchQuery = '';
  String _lastSubKey = '';

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(covariant SubscriptionsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) {
      _syncIfActive();
    }
  }

  void _syncIfActive() {
    if (!widget.isActive) return;
    final bookmarks = Provider.of<BookmarkProvider>(context, listen: false);
    final animeProv = Provider.of<AnimeProvider>(context, listen: false);
    final ids = bookmarks.bookmarks.map((a) => a.id).where((id) => id > 0).toList()..sort();
    final key = '${ids.join(",")}_${animeProv.includeNsfw}';
    if (key != _lastSubKey) {
      _lastSubKey = key;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          animeProv.fetchSubscribedEpisodes(ids);
        }
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    Provider.of<BookmarkProvider>(context);
    _syncIfActive();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 380) {
      Provider.of<AnimeProvider>(context, listen: false).loadMoreSubscribedEpisodes();
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _clearSearch() {
    setState(() {
      _searchController.clear();
      _searchQuery = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final bookmarks = Provider.of<BookmarkProvider>(context);
    final animeProv = Provider.of<AnimeProvider>(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final allBookmarks = animeProv.includeNsfw
        ? bookmarks.bookmarks
        : bookmarks.bookmarks.where((a) => !a.isNsfwContent).toList();
    final subscribedIds = allBookmarks.map((a) => a.id).toSet();

    final query = _searchQuery.trim().toLowerCase();
    final filteredBookmarks = query.isEmpty
        ? allBookmarks
        : allBookmarks.where((a) {
            final t1 = a.title.toLowerCase();
            final t2 = a.englishTitle.toLowerCase();
            final t3 = a.displayTitle.toLowerCase();
            return t1.contains(query) || t2.contains(query) || t3.contains(query);
          }).toList();

    // Chronological aired episodes across ALL subscribed anime (paginated infinitely)
    final sourceEpisodes = animeProv.subscribedEpisodes.isNotEmpty
        ? animeProv.subscribedEpisodes
        : animeProv.recentEpisodes
            .where((ep) => subscribedIds.contains(ep.anime.id))
            .toList();

    final subRecentEpisodes = sourceEpisodes.where((ep) {
      if (!subscribedIds.contains(ep.anime.id)) return false;
      if (!animeProv.includeNsfw && ep.anime.isNsfwContent) return false;
      if (query.isEmpty) return true;
      return ep.anime.displayTitle.toLowerCase().contains(query) ||
          ep.anime.title.toLowerCase().contains(query);
    }).toList();

    final unreadCount = bookmarks.countUnreadEpisodes(sourceEpisodes);
    final width = MediaQuery.of(context).size.width;
    final isPortrait = width < 600;
    final thumbCols = width > 1150 ? 4 : (width > 760 ? 3 : (width > 460 ? 2 : 1));

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Subscriptions',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (allBookmarks.isNotEmpty)
            IconButton(
              tooltip: unreadCount > 0
                  ? '$unreadCount new episode(s) aired — tap to mark seen'
                  : 'All caught up on new episodes',
              onPressed: () {
                bookmarks.markAllEpisodesSeen(sourceEpisodes);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      unreadCount > 0
                          ? 'Marked $unreadCount new episode alert(s) as read'
                          : 'No unread episode notifications',
                    ),
                    duration: const Duration(seconds: 2),
                  ),
                );
              },
              icon: Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(
                    unreadCount > 0
                        ? Icons.notifications_active_rounded
                        : Icons.notifications_none_rounded,
                    color: unreadCount > 0 ? AppColors.lemonGreen : null,
                  ),
                  if (unreadCount > 0)
                    Positioned(
                      right: -4,
                      top: -4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: Colors.redAccent,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '$unreadCount',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          IconButton(
            tooltip: 'Import Bookmarks (AniList / MAL / Text)',
            icon: const Icon(Icons.download_for_offline_outlined, color: AppColors.lemonGreen),
            onPressed: () {
              showDialog(
                context: context,
                builder: (_) => const BookmarkImportDialog(defaultKind: 'anime'),
              );
            },
          ),
          if (!isPortrait && allBookmarks.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 14),
              child: Center(
                child: Text(
                  query.isEmpty
                      ? '${allBookmarks.length} Series'
                      : '${filteredBookmarks.length} of ${allBookmarks.length}',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                  ),
                ),
              ),
            ),
        ],
      ),
      body: allBookmarks.isEmpty
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.video_library_outlined,
                    size: 64,
                    color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'No Subscriptions Yet',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Subscribe to your favorite anime to track\nnew episodes and alerts.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                    ),
                  ),
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 12,
                    runSpacing: 10,
                    alignment: WrapAlignment.center,
                    children: [
                      ElevatedButton.icon(
                        onPressed: widget.onExploreTap,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.lemonGreen,
                          foregroundColor: Colors.black,
                          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                        ),
                        icon: const Icon(Icons.explore),
                        label: const Text(
                          'Explore Trending',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: () {
                          showDialog(
                            context: context,
                            builder: (_) => const BookmarkImportDialog(defaultKind: 'anime'),
                          );
                        },
                        icon: const Icon(Icons.download_for_offline_outlined, color: AppColors.lemonGreen),
                        label: const Text('Import List'),
                      ),
                    ],
                  ),
                ],
              ),
            )
          : RefreshIndicator(
              color: AppColors.lemonGreen,
              onRefresh: () => animeProv.fetchSubscribedEpisodes(
                subscribedIds.toList(),
                refresh: true,
              ),
              child: CustomScrollView(
                controller: _scrollController,
                slivers: [
                // Search Bar
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                    child: TextField(
                      controller: _searchController,
                      onChanged: (val) => setState(() => _searchQuery = val),
                      decoration: InputDecoration(
                        hintText: 'Search subscriptions & episodes...',
                        hintStyle: TextStyle(
                          fontSize: 13,
                          color: isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted,
                        ),
                        prefixIcon: const Icon(Icons.search, size: 20, color: AppColors.lemonGreen),
                        suffixIcon: _searchQuery.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear, size: 18),
                                onPressed: _clearSearch,
                              )
                            : null,
                        filled: true,
                        fillColor: isDark ? AppColors.darkCard : AppColors.lightCard,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(
                            color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(
                            color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: AppColors.lemonGreen, width: 1.5),
                        ),
                      ),
                    ),
                  ),
                ),

                // Top Row: Subscribed Anime Series (horizontal strip when search empty or grid below)
                if (filteredBookmarks.isNotEmpty) ...[
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child: Row(
                        children: [
                          const Text(
                            'Subscribed Series',
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                          ),
                          if (isPortrait) ...[
                            const Spacer(),
                            Text(
                              query.isEmpty
                                  ? '${allBookmarks.length} Series'
                                  : '${filteredBookmarks.length} of ${allBookmarks.length}',
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark
                                    ? AppColors.darkTextSecondary
                                    : AppColors.lightTextSecondary,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 235,
                      child: HorizontalFadeScrollBar(
                        child: ListView.separated(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          scrollDirection: Axis.horizontal,
                          itemCount: filteredBookmarks.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 12),
                          itemBuilder: (context, index) {
                            final anime = filteredBookmarks[index];
                            return AnimeCard(
                              anime: anime,
                              width: 130,
                              onTap: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => PlayerScreen(anime: anime),
                                  ),
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ],

                // Episodes from Subscribed Series (Chronological + Infinite Scroll)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                    child: Row(
                      children: [
                        const Text(
                          'Subscribed Episodes',
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                        ),
                        if (unreadCount > 0) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppColors.lemonGreen,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '$unreadCount NEW',
                              style: const TextStyle(
                                color: Colors.black,
                                fontSize: 10,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ],
                        const Spacer(),
                        InkWell(
                          onTap: () => animeProv.fetchSubscribedEpisodes(
                            subscribedIds.toList(),
                            descending: !animeProv.subEpsDescending,
                            refresh: true,
                          ),
                          borderRadius: BorderRadius.circular(14),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: isDark ? AppColors.darkCard : AppColors.lightCard,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  animeProv.subEpsDescending
                                      ? Icons.arrow_downward_rounded
                                      : Icons.arrow_upward_rounded,
                                  size: 13,
                                  color: AppColors.lemonGreen,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  animeProv.subEpsDescending ? 'Newest First' : 'Oldest First',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                if (animeProv.isLoadingSubEps && subRecentEpisodes.isEmpty)
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: 28),
                      child: Center(
                        child: CircularProgressIndicator(color: AppColors.lemonGreen),
                      ),
                    ),
                  )
                else if (subRecentEpisodes.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      child: Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: isDark ? AppColors.darkCard : AppColors.lightCard,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
                          ),
                        ),
                        child: Text(
                          filteredBookmarks.isEmpty
                              ? 'No subscriptions matching "$_searchQuery".'
                              : 'No aired episode schedules found for your subscribed shows.',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                          ),
                        ),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: thumbCols,
                        childAspectRatio: 1.24,
                        crossAxisSpacing: 14,
                        mainAxisSpacing: 14,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (context, index) {
                          final item = subRecentEpisodes[index];
                          final isNew = bookmarks.isEpisodeUnseen(item);
                          return _buildSubEpisodeCard(context, item, isNew, bookmarks);
                        },
                        childCount: subRecentEpisodes.length,
                      ),
                    ),
                  ),

                if (animeProv.isLoadingMoreSubEps)
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: 16),
                      child: Center(
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          color: AppColors.lemonGreen,
                        ),
                      ),
                    ),
                  ),

                // Empty Search Fallback Action
                if (filteredBookmarks.isEmpty && _searchQuery.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Center(
                      child: TextButton.icon(
                        onPressed: _clearSearch,
                        icon: const Icon(Icons.clear, size: 16, color: AppColors.lemonGreen),
                        label: const Text('Clear filter', style: TextStyle(color: AppColors.lemonGreen)),
                      ),
                    ),
                  ),

                const SliverToBoxAdapter(child: SizedBox(height: 24)),
              ],
            ),
          ),
    );
  }

  Widget _buildSubEpisodeCard(
    BuildContext context,
    AiringEpisodeItem item,
    bool isNew,
    BookmarkProvider bookmarks,
  ) {
    return EpisodeThumbCard(
      item: item,
      isNew: isNew,
      onTap: () {
        bookmarks.markEpisodeSeen(item.anime.id, item.episode);
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => PlayerScreen(
              anime: item.anime,
              initialEpisodeNumber: item.episode,
            ),
          ),
        );
      },
    );
  }
}
