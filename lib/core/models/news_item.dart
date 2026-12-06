class NewsItem {
  final String id;
  final String title;
  final String link;
  final String summary;
  final String category;
  final String pubDate;
  final String? thumbnailUrl;

  const NewsItem({
    required this.id,
    required this.title,
    required this.link,
    required this.summary,
    required this.category,
    required this.pubDate,
    this.thumbnailUrl,
  });
}
