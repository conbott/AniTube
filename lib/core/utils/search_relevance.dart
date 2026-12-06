/// Strict, shared query relevance filter and scorer used across Anime, Movies,
/// Live Action, Manga, and Light Novels searches so unrelated catalog noise
/// (e.g. partial substring collisions like `"one"` inside `"IZ*ONE"` when searching
/// `"one piece"`) never pollutes search results.
class SearchRelevanceHelper {
  static const Set<String> _stopWords = {
    'the',
    'a',
    'an',
    'of',
    'in',
    'on',
    'to',
    'and',
    'or',
    'for',
    'at',
    'by',
  };

  static String normalizeCompact(String input) =>
      input.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  static List<String> _tokenize(String query) {
    final raw = query
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    if (raw.length <= 1) return raw;
    final significant = raw.where((t) => !_stopWords.contains(t)).toList();
    return significant.isNotEmpty ? significant : raw;
  }

  static bool _hasWordOrStrongTokenMatch(String candidateLower, String token) {
    if (token.length <= 2) {
      return RegExp('\\b${RegExp.escape(token)}\\b').hasMatch(candidateLower);
    }
    if (token.length == 3) {
      // Avoid `"one"` matching `"iz*one"` mid-word: require word start or full compact match
      return RegExp('(?:^|[^a-z0-9])${RegExp.escape(token)}')
          .hasMatch(candidateLower);
    }
    return candidateLower.contains(token);
  }

  /// Returns a relevance score `>= 0` (`0` = irrelevant / should be excluded).
  static int scoreCandidate(String query, Iterable<String> candidateTitles) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return 10;

    final qCompact = normalizeCompact(trimmed);
    final tokens = _tokenize(trimmed);
    if (qCompact.isEmpty && tokens.isEmpty) return 10;

    int best = 0;
    for (final rawTitle in candidateTitles) {
      final t = rawTitle.trim();
      if (t.isEmpty) continue;
      final tLower = t.toLowerCase();
      final tNoYear = tLower.replaceAll(RegExp(r'\(\d{4}\)'), '').trim();
      final tCompact = normalizeCompact(tNoYear);

      if (qCompact.isNotEmpty) {
        if (tCompact == qCompact) {
          return 120;
        }
        if (tCompact.startsWith(qCompact)) {
          if (best < 105) best = 105;
        } else if (qCompact.length >= 4 && tCompact.contains(qCompact)) {
          // Verify word boundary when compact query matches inside another word
          final phrasePattern = RegExp(
            '(?:^|[^a-z0-9])${RegExp.escape(trimmed.toLowerCase())}',
          );
          final score = phrasePattern.hasMatch(tLower) ? 95 : 85;
          if (best < score) best = score;
        }
      }

      if (tokens.isNotEmpty) {
        final matchedTokens = tokens
            .where((tok) => _hasWordOrStrongTokenMatch(tLower, tok))
            .length;
        if (matchedTokens == tokens.length) {
          if (best < 80) best = 80;
        } else if (tokens.length >= 3 && matchedTokens >= tokens.length - 1) {
          // For long multi-word queries (e.g. 3+ words), allow missing 1 minor token
          final score = 45 + matchedTokens * 5;
          if (best < score) best = score;
        } else if (tokens.length == 2 &&
            qCompact.length >= 7 &&
            tCompact.contains(tokens.first) &&
            tCompact.contains(tokens.last) &&
            tokens.every((tok) => tok.length >= 3)) {
          if (best < 65) best = 65;
        }
      }
    }
    return best;
  }

  /// Filters out unrelated results and sorts exact/prefix matches to the top.
  static List<T> filterAndRank<T>(
    List<T> items,
    String query,
    Iterable<String> Function(T item) titlesOf, {
    int Function(T item)? extraBoost,
    Iterable<String> extraQueries = const [],
  }) {
    final q = query.trim();
    if (q.isEmpty || items.isEmpty) return items;

    final queries = <String>[
      q,
      for (final alt in extraQueries)
        if (alt.trim().isNotEmpty && alt.trim() != q) alt.trim(),
    ];

    final scored = <({T item, int score, int idx})>[];
    for (int i = 0; i < items.length; i++) {
      final item = items[i];
      final candidateTitles = titlesOf(item).toList();
      int baseScore = 0;
      for (final variant in queries) {
        final s = scoreCandidate(variant, candidateTitles);
        if (s > baseScore) baseScore = s;
      }
      if (baseScore <= 0) continue;
      final boost = extraBoost != null ? extraBoost(item) : 0;
      scored.add((item: item, score: baseScore + boost, idx: i));
    }

    scored.sort((a, b) {
      final cmp = b.score.compareTo(a.score);
      return cmp != 0 ? cmp : a.idx.compareTo(b.idx);
    });
    return scored.map((e) => e.item).toList();
  }
}
