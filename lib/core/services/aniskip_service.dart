import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/stream_source.dart';

class AniSkipService {
  static const String _endpoint = 'https://api.aniskip.com/v2/skip-times';
  final http.Client _client;

  AniSkipService({http.Client? client}) : _client = client ?? http.Client();

  /// Fetch OP/ED skip timestamps from AniSkip API by MyAnimeList ID & episode number
  Future<List<SkipInterval>> getSkipTimes({
    required int malId,
    required int episodeNumber,
  }) async {
    try {
      final uri = Uri.parse(
        '$_endpoint/$malId/$episodeNumber?types=op&types=ed&episodeLength=0',
      );
      final res = await _client.get(uri).timeout(const Duration(seconds: 5));
      if (res.statusCode != 200) return [];

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      if (data['found'] != true) return [];

      final results = data['results'] as List<dynamic>? ?? [];
      final intervals = <SkipInterval>[];
      for (final item in results) {
        if (item is! Map<String, dynamic>) continue;
        final skipType = (item['skipType'] as String? ?? '').toLowerCase();
        final interval = item['interval'] as Map<String, dynamic>?;
        if (interval == null) continue;
        final start = (interval['startTime'] as num?)?.toDouble() ?? 0.0;
        final end = (interval['endTime'] as num?)?.toDouble() ?? 0.0;
        if (end > start && (skipType == 'op' || skipType == 'ed')) {
          intervals.add(SkipInterval(
            startSec: start,
            endSec: end,
            type: skipType,
          ));
        }
      }
      return intervals;
    } catch (_) {
      return [];
    }
  }
}
