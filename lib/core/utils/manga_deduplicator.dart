import '../models/manga.dart';

/// Shared title normalization, alias clustering, cross-source deduplication,
/// and author matching utilities for Manga & Light Novels.
class MangaDeduplicator {
  MangaDeduplicator._();

  static final RegExp _bracketedQualifierRx =
      RegExp(r'\s*(?:\([^)]*\)|\[[^\]]*\])');
  static final RegExp _nonAlphaNumUnicodeRx =
      RegExp(r'[^\p{L}\p{N}]', unicode: true);

  /// Strips bracketed/parenthetical edition suffixes like `(Official)`,
  /// `(Colored)`, `(Digital)`, `[Digital]`, and collapses extra whitespace.
  static String cleanDisplayTitle(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final stripped = trimmed
        .replaceAll(_bracketedQualifierRx, ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return stripped.isNotEmpty ? stripped : trimmed;
  }

  static String _foldDiacritics(String input) {
    return input
        .replaceAll(RegExp(r'[āáàâä]'), 'a')
        .replaceAll(RegExp(r'[ēéèêë]'), 'e')
        .replaceAll(RegExp(r'[īíìîï]'), 'i')
        .replaceAll(RegExp(r'[ōóòôö]'), 'o')
        .replaceAll(RegExp(r'[ūúùûü]'), 'u')
        .replaceAll(RegExp(r'[×✕]'), ' ');
  }

  /// Aggressive canonical key preserving Unicode letters/digits while stripping
  /// bracketed suffixes, standalone crossover `x` markers, diacritics, romaji
  /// long-vowel digraphs (`ou` -> `o`, `oo` -> `o`, `uu` -> `u`), punctuation, and whitespace.
  static String normalizeTitle(String raw) {
    final cleaned = _foldDiacritics(cleanDisplayTitle(raw).toLowerCase())
        .replaceAll(RegExp(r'(?:^|\s)x(?=\s|$)'), ' ')
        .trim();
    if (cleaned.isEmpty) return '';
    final normalized = cleaned.replaceAll(_nonAlphaNumUnicodeRx, '');
    return normalized
        .replaceAll('ou', 'o')
        .replaceAll('oo', 'o')
        .replaceAll('uu', 'u');
  }

  /// Extracts all normalized alias keys from [item]'s primary title and [altTitles].
  static Set<String> aliasKeysFor(MangaSummary item) {
    final keys = <String>{};
    void addRaw(String raw) {
      final k = normalizeTitle(raw);
      if (k.length >= 2) {
        keys.add(k);
      }
    }

    addRaw(item.title);
    for (final alt in item.altTitles) {
      addRaw(alt);
    }
    if (keys.isEmpty) {
      final fallback = normalizeTitle(item.title);
      if (fallback.isNotEmpty) keys.add(fallback);
    }
    return keys;
  }

  /// Extracts numeric chapter count from [item.latestChapter] when available.
  static double extractChapterCount(MangaSummary item) {
    final raw = item.latestChapter.trim();
    if (raw.isEmpty) return 0.0;

    final chTotal =
        RegExp(r'(\d+(?:\.\d+)?)\s*chapters?\b', caseSensitive: false)
            .firstMatch(raw);
    if (chTotal != null) {
      return double.tryParse(chTotal.group(1)!) ?? 0.0;
    }

    final chPrefix = RegExp(
      r'(?:ch(?:apter)?\.?\s*|#)(\d+(?:\.\d+)?)',
      caseSensitive: false,
    ).firstMatch(raw);
    if (chPrefix != null) {
      return double.tryParse(chPrefix.group(1)!) ?? 0.0;
    }

    final plainNum = RegExp(r'^(\d+(?:\.\d+)?)$').firstMatch(raw);
    if (plainNum != null) {
      return double.tryParse(plainNum.group(1)!) ?? 0.0;
    }
    return 0.0;
  }

  static int _sourcePriority(String source) => switch (source) {
        'mangakatana' => 60,
        'mangadex' => 58,
        'mangaball' => 42,
        'mgeko' => 36,
        'comix' => 32,
        'anilist_author' => 24,
        'xcomic' => 10,
        _ => 20,
      };

  static bool _hasCleanCover(MangaSummary item) {
    final c = item.coverImage.trim().toLowerCase();
    if (!c.startsWith('http')) return false;
    if (c.contains('blank.gif') || c.contains('placeholder')) return false;
    return true;
  }

  static int _candidateRankScore(MangaSummary item) {
    final chCount = extractChapterCount(item);
    int score = (chCount * 100).round();

    if (item.source == 'mangakatana' || item.source == 'mangadex') {
      score += 200;
    } else if (item.source == 'xcomic' && chCount <= 2) {
      // Sparse XComic stubs (e.g. 1 chapter) should yield to rich entries.
      score -= 300;
    }

    score += _sourcePriority(item.source);
    if (_hasCleanCover(item)) {
      score += 120;
      if (item.coverImage.contains('uploads.mangadex.org') ||
          item.coverImage.contains('anilist.co')) {
        score += 20;
      }
    }
    return score;
  }

  /// Folds Latin diacritics and common Japanese romanization variants
  /// (`shi/si`, `chi/ti`, `tsu/tu`, `fu/hu`, `ji/zi`, `ou/oo->o`, `uu->u`, etc.).
  static String foldAuthorRomanization(String input) {
    final lower = _foldDiacritics(input.toLowerCase())
        .replaceAll(RegExp(r'[ñ]'), 'n')
        .replaceAll(RegExp(r'[ç]'), 'c');
    // Fold long vowels before digraph consonant folds so e.g. `shou` -> `syo`
    // and `shuu` -> `syu` stay consistent with `syo` / `syu`.
    return lower
        .replaceAll('ou', 'o')
        .replaceAll('oo', 'o')
        .replaceAll('uu', 'u')
        .replaceAll('sha', 'sya')
        .replaceAll('shu', 'syu')
        .replaceAll('sho', 'syo')
        .replaceAll('cha', 'tya')
        .replaceAll('chu', 'tyu')
        .replaceAll('cho', 'tyo')
        .replaceAll('shi', 'si')
        .replaceAll('chi', 'ti')
        .replaceAll('tsu', 'tu')
        .replaceAll('fu', 'hu')
        .replaceAll('ji', 'zi');
  }

  /// Normalizes author names across spacing, punctuation, bracketed qualifiers,
  /// and romanization differences (e.g. `"StanLee"` vs `"Stan Lee"`,
  /// `"Nishio Ishin"` vs `"NISIOISIN"` vs `"Nisio Isin"`).
  static String normalizeAuthor(String raw) {
    final cleaned = cleanDisplayTitle(raw);
    return foldAuthorRomanization(cleaned).replaceAll(_nonAlphaNumUnicodeRx, '');
  }

  static List<String> _tokenizeAuthor(String raw) {
    final cleaned = cleanDisplayTitle(raw)
        .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}')
        .replaceAll(RegExp(r"['’`]+"), '');
    return foldAuthorRomanization(cleaned)
        .split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))
        .where((t) => t.isNotEmpty)
        .toList();
  }

  static bool _canPartitionIntoTokens(String joined, List<String> remainingTokens) {
    if (remainingTokens.isEmpty) return joined.isEmpty;
    for (int i = 0; i < remainingTokens.length; i++) {
      final tok = remainingTokens[i];
      if (joined.startsWith(tok)) {
        final next = List<String>.from(remainingTokens)..removeAt(i);
        if (_canPartitionIntoTokens(joined.substring(tok.length), next)) {
          return true;
        }
      }
    }
    return false;
  }

  /// Returns true when any alias in [aliases] matches any candidate in [candidates]
  /// under romanization folding, punctuation/space insensitivity, and token-order
  /// agnostic comparison.
  static bool authorMatchesAnyAlias(
    Iterable<String> aliases,
    Iterable<String> candidates,
  ) {
    final candidateList = candidates.toList();
    if (candidateList.isEmpty) return false;

    for (final rawAlias in aliases) {
      final aNorm = normalizeAuthor(rawAlias);
      if (aNorm.isEmpty) continue;
      final aTokens = _tokenizeAuthor(rawAlias).where((t) => t.length >= 2).toSet();

      for (final rawCandidate in candidateList) {
        final cNorm = normalizeAuthor(rawCandidate);
        if (cNorm.isEmpty) continue;
        if (cNorm == aNorm) return true;

        if (aNorm.length >= 6 &&
            (cNorm.contains(aNorm) || (cNorm.length >= 6 && aNorm.contains(cNorm)))) {
          return true;
        }

        final cTokens =
            _tokenizeAuthor(rawCandidate).where((t) => t.length >= 2).toSet();

        if (aTokens.length >= 2 &&
            cTokens.length >= 2 &&
            (cTokens.containsAll(aTokens) || aTokens.containsAll(cTokens))) {
          return true;
        }

        // Match joined single-token forms (e.g. "NISIOISIN") against reversed
        // multi-token forms (e.g. "Ishin Nishio").
        if (aTokens.length == 1 &&
            cTokens.length >= 2 &&
            cTokens.length <= 4 &&
            aNorm.length == cTokens.fold<int>(0, (s, t) => s + t.length) &&
            _canPartitionIntoTokens(aNorm, cTokens.toList())) {
          return true;
        }
        if (cTokens.length == 1 &&
            aTokens.length >= 2 &&
            aTokens.length <= 4 &&
            cNorm.length == aTokens.fold<int>(0, (s, t) => s + t.length) &&
            _canPartitionIntoTokens(cNorm, aTokens.toList())) {
          return true;
        }
      }
    }
    return false;
  }

  static bool authorMatchesQuery(String query, Iterable<String> candidates) =>
      authorMatchesAnyAlias([query], candidates);

  static bool _authorsCompatible(MangaSummary a, MangaSummary b) {
    if (a.authors.isEmpty || b.authors.isEmpty) return true;
    for (final authorA in a.authors) {
      if (authorMatchesQuery(authorA, b.authors)) return true;
    }
    return false;
  }

  /// Merges cross-source duplicates sharing an AniList ID, MAL ID, or any
  /// normalized title/alt-title alias into a single [MangaSummary] retaining
  /// the richest metadata, highest chapter count, cleanest cover, and all
  /// matched [sourceIds] / [sourceUrls].
  static List<MangaSummary> mergeAndDedupe(List<MangaSummary> items) {
    if (items.length <= 1) return items;

    final n = items.length;
    final parent = List<int>.generate(n, (i) => i);

    int find(int x) {
      while (parent[x] != x) {
        parent[x] = parent[parent[x]];
        x = parent[x];
      }
      return x;
    }

    void union(int a, int b) {
      final ra = find(a);
      final rb = find(b);
      if (ra != rb) {
        if (ra < rb) {
          parent[rb] = ra;
        } else {
          parent[ra] = rb;
        }
      }
    }

    final byAnilist = <int, int>{};
    final byMal = <int, int>{};
    final byAlias = <String, List<int>>{};

    for (int i = 0; i < n; i++) {
      final item = items[i];
      if (item.anilistId != null && item.anilistId! > 0) {
        final prev = byAnilist[item.anilistId!];
        if (prev != null) {
          union(prev, i);
        } else {
          byAnilist[item.anilistId!] = i;
        }
      }
      if (item.malId != null && item.malId! > 0) {
        final prev = byMal[item.malId!];
        if (prev != null) {
          union(prev, i);
        } else {
          byMal[item.malId!] = i;
        }
      }

      final aliases = aliasKeysFor(item);
      for (final alias in aliases) {
        final bucket = byAlias.putIfAbsent(alias, () => []);
        for (final prevIdx in bucket) {
          final prev = items[prevIdx];
          // For very short titles (< 6 chars), require author agreement when both have authors.
          if (alias.length < 6 && !_authorsCompatible(prev, item)) {
            continue;
          }
          union(prevIdx, i);
        }
        bucket.add(i);
      }
    }

    final clusters = <int, List<MangaSummary>>{};
    for (int i = 0; i < n; i++) {
      clusters.putIfAbsent(find(i), () => []).add(items[i]);
    }

    final merged = <MangaSummary>[];
    for (final cluster in clusters.values) {
      if (cluster.length == 1) {
        final single = cluster.first;
        merged.add(single.copyWith(
          sourceIds: single.effectiveSourceIds,
          sourceUrls: single.effectiveSourceUrls,
        ));
        continue;
      }

      MangaSummary winner = cluster.first;
      int winnerScore = _candidateRankScore(winner);
      for (final candidate in cluster.skip(1)) {
        final s = _candidateRankScore(candidate);
        if (s > winnerScore) {
          winnerScore = s;
          winner = candidate;
        }
      }

      // Cleanest cover across the cluster
      String bestCover = _hasCleanCover(winner) ? winner.coverImage : '';
      if (bestCover.isEmpty) {
        for (final c in cluster) {
          if (_hasCleanCover(c)) {
            bestCover = c.coverImage;
            break;
          }
        }
      }

      // Highest chapter label across the cluster
      String bestLatestCh = winner.latestChapter;
      String bestLatestChUrl = winner.latestChapterUrl;
      double bestChCount = extractChapterCount(winner);
      for (final c in cluster) {
        final cnt = extractChapterCount(c);
        if (cnt > bestChCount || (bestLatestCh.isEmpty && c.latestChapter.isNotEmpty)) {
          bestChCount = cnt;
          bestLatestCh = c.latestChapter;
          if (c.latestChapterUrl.isNotEmpty) {
            bestLatestChUrl = c.latestChapterUrl;
          }
        }
      }

      // Union altTitles, authors, IDs, and sourceIds/sourceUrls
      final winnerTitleNorm = normalizeTitle(winner.title);
      final altSet = <String>{};
      final altSeenNorm = <String>{};
      void addAlt(String raw) {
        final t = raw.trim();
        if (t.isEmpty) return;
        final norm = normalizeTitle(t);
        if (norm == winnerTitleNorm && t.toLowerCase() == winner.title.toLowerCase()) {
          return;
        }
        if (altSeenNorm.add(t.toLowerCase())) {
          altSet.add(t);
        }
      }

      for (final c in cluster) {
        if (c.title.toLowerCase() != winner.title.toLowerCase()) {
          addAlt(c.title);
        }
        for (final a in c.altTitles) {
          addAlt(a);
        }
      }

      final authorList = <String>[];
      final seenAuthors = <String>{};
      for (final c in [winner, ...cluster]) {
        for (final a in c.authors) {
          final clean = a.trim();
          if (clean.isNotEmpty && seenAuthors.add(clean.toLowerCase())) {
            authorList.add(clean);
          }
        }
      }

      final sourceIds = <String, String>{};
      final sourceUrls = <String, String>{};
      int? alId = winner.anilistId;
      int? malId = winner.malId;
      double? rating = winner.rating;
      double? malScore = winner.malScore;

      for (final c in cluster) {
        sourceIds.addAll(c.effectiveSourceIds);
        sourceUrls.addAll(c.effectiveSourceUrls);
        alId ??= c.anilistId;
        malId ??= c.malId;
        rating ??= c.rating;
        malScore ??= c.malScore;
      }

      merged.add(winner.copyWith(
        coverImage: bestCover,
        latestChapter: bestLatestCh,
        latestChapterUrl: bestLatestChUrl,
        altTitles: altSet.toList(),
        authors: authorList,
        anilistId: alId,
        malId: malId,
        rating: rating,
        malScore: malScore,
        sourceIds: sourceIds,
        sourceUrls: sourceUrls,
      ));
    }

    return merged;
  }
}
