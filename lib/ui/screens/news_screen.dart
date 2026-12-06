import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/news_item.dart';
import '../../core/services/news_service.dart';
import '../../providers/settings_provider.dart';
import '../widgets/horizontal_fade_scroll_bar.dart';

class NewsScreen extends StatefulWidget {
  final NewsService? service;

  const NewsScreen({super.key, this.service});

  @override
  State<NewsScreen> createState() => _NewsScreenState();
}

class _NewsScreenState extends State<NewsScreen> {
  late final NewsService _service;
  bool _isLoading = true;
  String? _error;
  List<NewsItem> _allNews = [];
  String _selectedCategory = 'All';
  bool _includeNsfw = false;
  bool _didInit = false;

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? NewsService();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    SettingsProvider? settings;
    try {
      settings = Provider.of<SettingsProvider>(context);
    } catch (_) {
      settings = null;
    }
    final nextNsfw = settings?.showNsfw ?? _includeNsfw;
    if (!_didInit) {
      _didInit = true;
      _includeNsfw = nextNsfw;
      _loadNews();
    } else if (nextNsfw != _includeNsfw) {
      _includeNsfw = nextNsfw;
      _loadNews();
    }
  }

  Future<void> _loadNews() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final items = await _service.fetchLatestNews(includeNsfw: _includeNsfw);
      if (!mounted) return;
      setState(() {
        _allNews = items;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Failed to fetch news: $e';
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final categories = <String>{
      'All',
      ..._allNews.map((n) => n.category).where((c) => c.isNotEmpty),
    }.toList();

    final filtered = _selectedCategory == 'All'
        ? _allNews
        : _allNews.where((n) => n.category.toLowerCase() == _selectedCategory.toLowerCase()).toList();

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(
                children: [
                  const Icon(Icons.newspaper_rounded, color: AppColors.lemonGreen, size: 24),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Anime News',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        letterSpacing: -0.4,
                      ),
                    ),
                  ),
                  InkWell(
                    onTap: () {
                      final next = !_includeNsfw;
                      try {
                        Provider.of<SettingsProvider>(context, listen: false)
                            .toggleShowNsfw(next);
                      } catch (_) {
                        setState(() => _includeNsfw = next);
                        _loadNews();
                      }
                    },
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: _includeNsfw
                            ? Colors.redAccent.withValues(alpha: 0.18)
                            : (isDark ? AppColors.darkCard : AppColors.lightCard),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: _includeNsfw
                              ? Colors.redAccent
                              : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
                        ),
                      ),
                      child: Text(
                        _includeNsfw ? '18+ ON' : 'Safe',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: _includeNsfw ? Colors.redAccent : Colors.grey,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    icon: const Icon(Icons.refresh_rounded),
                    tooltip: 'Refresh News',
                    onPressed: _loadNews,
                  ),
                ],
              ),
            ),

            if (categories.length > 1)
              SizedBox(
                height: 40,
                child: HorizontalFadeScrollBar(
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: categories.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (context, index) {
                      final cat = categories[index];
                      final sel = _selectedCategory == cat;
                      return InkWell(
                        onTap: () => setState(() => _selectedCategory = cat),
                        borderRadius: BorderRadius.circular(18),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 40),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(
                            color: sel
                                ? AppColors.lemonGreen
                                : (isDark ? AppColors.darkCard : AppColors.lightCard),
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: sel
                                  ? AppColors.lemonGreen
                                  : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
                            ),
                          ),
                          child: Center(
                            child: Text(
                              cat,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: sel ? Colors.black : (isDark ? Colors.white : Colors.black),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),

            const SizedBox(height: 8),

            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator(color: AppColors.lemonGreen))
                  : _error != null
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(_error!, style: const TextStyle(color: Colors.redAccent)),
                              const SizedBox(height: 10),
                              ElevatedButton(
                                onPressed: _loadNews,
                                style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
                                child: const Text('Retry', style: TextStyle(color: Colors.black)),
                              ),
                            ],
                          ),
                        )
                      : filtered.isEmpty
                          ? const Center(
                              child: Text('No news articles available.', style: TextStyle(color: Colors.grey)),
                            )
                          : RefreshIndicator(
                              color: AppColors.lemonGreen,
                              onRefresh: _loadNews,
                              child: ListView.separated(
                                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                                itemCount: filtered.length,
                                separatorBuilder: (_, _) => const SizedBox(height: 10),
                                itemBuilder: (context, index) {
                                  final item = filtered[index];
                                  return _buildNewsCard(item, isDark);
                                },
                              ),
                            ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNewsCard(NewsItem item, bool isDark) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _showArticleSheet(item, isDark),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 118,
                  height: 76,
                  child: item.thumbnailUrl != null && item.thumbnailUrl!.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: item.thumbnailUrl!,
                          fit: BoxFit.cover,
                          memCacheWidth: 420,
                          httpHeaders: const {
                            'User-Agent':
                                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
                            'Referer': 'https://www.animenewsnetwork.com/',
                          },
                          errorWidget: (_, _, _) => _newsPlaceholder(),
                        )
                      : _newsPlaceholder(),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppColors.lemonGreen,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            item.category.toUpperCase(),
                            style: const TextStyle(
                              color: Colors.black,
                              fontSize: 9,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            item.pubDate,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 10.5, color: Colors.grey),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold, height: 1.25),
                    ),
                    if (item.summary.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        item.summary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _newsPlaceholder() {
    return Container(
      color: AppColors.darkCard,
      child: const Center(
        child: Icon(Icons.article_outlined, color: AppColors.lemonGreen, size: 26),
      ),
    );
  }

  void _showArticleSheet(NewsItem item, bool isDark) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? const Color(0xFF161616) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (item.thumbnailUrl != null && item.thumbnailUrl!.isNotEmpty) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: SizedBox(
                      width: double.infinity,
                      height: 160,
                      child: CachedNetworkImage(imageUrl: item.thumbnailUrl!, fit: BoxFit.cover),
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                Text(
                  item.title,
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                Text(
                  '${item.category} • ${item.pubDate}',
                  style: const TextStyle(fontSize: 12, color: AppColors.lemonGreen),
                ),
                const SizedBox(height: 12),
                Text(
                  item.summary.isNotEmpty ? item.summary : 'Tap below to copy the full Anime News Network article link.',
                  style: const TextStyle(fontSize: 13.5, height: 1.45),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    ElevatedButton.icon(
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        await Clipboard.setData(ClipboardData(text: item.link));
                        if (ctx.mounted) {
                          Navigator.pop(ctx);
                          messenger.showSnackBar(
                            const SnackBar(content: Text('Article URL copied to clipboard!')),
                          );
                        }
                      },
                      icon: const Icon(Icons.copy_rounded, size: 16, color: Colors.black),
                      label: const Text(
                        'Copy Article Link',
                        style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
                      ),
                      style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
                    ),
                    const SizedBox(width: 10),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Close'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
