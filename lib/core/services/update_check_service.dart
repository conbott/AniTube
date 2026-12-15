import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum UpdateCheckStatus {
  updateAvailable,
  upToDate,
  skippedByCooldown,
  skippedVersion,
  error,
}

class ReleaseUpdateInfo {
  final String tagName;
  final String version;
  final String currentVersion;
  final String htmlUrl;
  final String releaseNotes;
  final String? releaseName;
  final DateTime? publishedAt;

  const ReleaseUpdateInfo({
    required this.tagName,
    required this.version,
    required this.currentVersion,
    required this.htmlUrl,
    required this.releaseNotes,
    this.releaseName,
    this.publishedAt,
  });
}

class UpdateCheckResult {
  final UpdateCheckStatus status;
  final ReleaseUpdateInfo? update;
  final String currentVersion;
  final String? errorMessage;

  const UpdateCheckResult({
    required this.status,
    required this.currentVersion,
    this.update,
    this.errorMessage,
  });
}

/// Checks GitHub Releases for newer AniTube versions using ETag caching,
/// 6-hour launch cooldown, skipped-version persistence, and numeric SemVer comparison.
class UpdateCheckService {
  static const String latestReleaseEndpoint =
      'https://api.github.com/repos/conbott/AniTube/releases/latest';
  static const Duration launchCooldown = Duration(hours: 6);

  static const String keyLastCheckMs = 'anitube_update_last_check_ms';
  static const String keyEtag = 'anitube_update_etag';
  static const String keyCachedJson = 'anitube_update_cached_json';
  static const String keySkippedVersion = 'anitube_update_skipped_version';

  final http.Client _client;
  final SharedPreferences? _prefsOverride;
  final Future<String> Function()? _versionReader;
  final DateTime Function() _clock;
  final Duration _timeout;

  static UpdateCheckService? debugOverride;

  UpdateCheckService({
    http.Client? client,
    SharedPreferences? prefs,
    Future<String> Function()? versionReader,
    DateTime Function()? clock,
    Duration timeout = const Duration(seconds: 8),
  })  : _client = client ?? http.Client(),
        _prefsOverride = prefs,
        _versionReader = versionReader,
        _clock = clock ?? DateTime.now,
        _timeout = timeout;

  /// Strips leading `v`/`V` and `+build` metadata, returning e.g. `1.0.10`.
  static String normalizeVersion(String raw) {
    var v = raw.trim();
    v = v.replaceFirst(RegExp(r'^[vV]+'), '');
    final plusIdx = v.indexOf('+');
    if (plusIdx >= 0) {
      v = v.substring(0, plusIdx);
    }
    return v.trim();
  }

  /// Parses `major.minor.patch` numeric components and optional pre-release tag.
  static ({List<int> numbers, String? prerelease}) parseSemVer(String raw) {
    final normalized = normalizeVersion(raw);
    if (normalized.isEmpty) {
      return (numbers: const [0, 0, 0], prerelease: null);
    }
    final dashIdx = normalized.indexOf('-');
    final core = dashIdx >= 0 ? normalized.substring(0, dashIdx) : normalized;
    final pre = dashIdx >= 0 && dashIdx + 1 < normalized.length
        ? normalized.substring(dashIdx + 1).trim()
        : null;

    final parts = core.split('.');
    final nums = <int>[];
    for (final p in parts) {
      final m = RegExp(r'^(\d+)').firstMatch(p.trim());
      nums.add(m != null ? (int.tryParse(m.group(1)!) ?? 0) : 0);
    }
    while (nums.length < 3) {
      nums.add(0);
    }
    return (numbers: nums, prerelease: (pre != null && pre.isNotEmpty) ? pre : null);
  }

  /// Returns negative if [a] < [b], 0 if equal, positive if [a] > [b].
  static int compareVersions(String a, String b) {
    final pa = parseSemVer(a);
    final pb = parseSemVer(b);
    final len = pa.numbers.length > pb.numbers.length
        ? pa.numbers.length
        : pb.numbers.length;

    for (int i = 0; i < len; i++) {
      final av = i < pa.numbers.length ? pa.numbers[i] : 0;
      final bv = i < pb.numbers.length ? pb.numbers[i] : 0;
      if (av != bv) return av.compareTo(bv);
    }

    // Standard SemVer: pre-release < stable release
    if (pa.prerelease == null && pb.prerelease != null) return 1;
    if (pa.prerelease != null && pb.prerelease == null) return -1;
    if (pa.prerelease != null && pb.prerelease != null) {
      return pa.prerelease!.compareTo(pb.prerelease!);
    }
    return 0;
  }

  /// Returns `true` strictly when [latest] is newer than [current].
  static bool isNewerVersion(String latest, String current) {
    final normLatest = normalizeVersion(latest);
    final normCurrent = normalizeVersion(current);
    if (normLatest.isEmpty || normCurrent.isEmpty) return false;
    return compareVersions(normLatest, normCurrent) > 0;
  }

  Future<SharedPreferences> _getPrefs() async {
    return _prefsOverride ?? await SharedPreferences.getInstance();
  }

  /// Reads the installed app version dynamically from `package_info_plus`
  /// (or injected [versionReader] in tests).
  Future<String> getInstalledVersion() async {
    if (_versionReader != null) {
      return normalizeVersion(await _versionReader());
    }
    final info = await PackageInfo.fromPlatform();
    return normalizeVersion(info.version);
  }

  Future<String?> getSkippedVersion() async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(keySkippedVersion);
    if (raw == null || raw.trim().isEmpty) return null;
    return normalizeVersion(raw);
  }

  Future<void> skipVersion(String tagOrVersion) async {
    final norm = normalizeVersion(tagOrVersion);
    if (norm.isEmpty) return;
    final prefs = await _getPrefs();
    await prefs.setString(keySkippedVersion, norm);
  }

  Future<void> clearSkippedVersion() async {
    final prefs = await _getPrefs();
    await prefs.remove(keySkippedVersion);
  }

  /// Checks GitHub Releases for an update.
  ///
  /// When [force] is `false` (automatic launch check):
  /// - Respects the 6-hour cooldown in `SharedPreferences`.
  /// - Suppresses releases matching the skipped version tag.
  ///
  /// When [force] is `true` (manual "Check for Updates"):
  /// - Bypasses both the cooldown and skipped-version flag.
  Future<UpdateCheckResult> checkForUpdates({bool force = false}) async {
    String currentVersion = '';
    try {
      currentVersion = await getInstalledVersion();
    } catch (e) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: '',
        errorMessage: 'Failed to read installed version: $e',
      );
    }

    if (currentVersion.isEmpty) {
      return const UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: '',
        errorMessage: 'Installed version is empty.',
      );
    }

    try {
      final prefs = await _getPrefs();
      final nowUtc = _clock().toUtc();

      if (!force) {
        final lastMs = prefs.getInt(keyLastCheckMs);
        if (lastMs != null) {
          final lastCheck = DateTime.fromMillisecondsSinceEpoch(lastMs, isUtc: true);
          final elapsed = nowUtc.difference(lastCheck);
          if (elapsed < launchCooldown && !elapsed.isNegative) {
            return UpdateCheckResult(
              status: UpdateCheckStatus.skippedByCooldown,
              currentVersion: currentVersion,
            );
          }
        }
      }

      final headers = <String, String>{
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'AniTube',
      };
      final cachedEtag = prefs.getString(keyEtag);
      if (cachedEtag != null && cachedEtag.trim().isNotEmpty) {
        headers['If-None-Match'] = cachedEtag.trim();
      }

      final response = await _client
          .get(Uri.parse(latestReleaseEndpoint), headers: headers)
          .timeout(_timeout);

      if (response.statusCode == 304) {
        await prefs.setInt(keyLastCheckMs, nowUtc.millisecondsSinceEpoch);
        final cachedRaw = prefs.getString(keyCachedJson);
        if (cachedRaw != null && cachedRaw.trim().isNotEmpty) {
          return await _evaluatePayload(
            rawJson: cachedRaw,
            currentVersion: currentVersion,
            prefs: prefs,
            force: force,
          );
        }
        return UpdateCheckResult(
          status: UpdateCheckStatus.upToDate,
          currentVersion: currentVersion,
        );
      }

      if (response.statusCode == 200) {
        await prefs.setInt(keyLastCheckMs, nowUtc.millisecondsSinceEpoch);
        final etag = _headerIgnoreCase(response.headers, 'etag');
        if (etag != null && etag.trim().isNotEmpty) {
          await prefs.setString(keyEtag, etag.trim());
        }
        await prefs.setString(keyCachedJson, response.body);

        return await _evaluatePayload(
          rawJson: response.body,
          currentVersion: currentVersion,
          prefs: prefs,
          force: force,
        );
      }

      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: currentVersion,
        errorMessage: 'HTTP ${response.statusCode}',
      );
    } catch (e) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: currentVersion,
        errorMessage: e.toString(),
      );
    }
  }

  Future<UpdateCheckResult> _evaluatePayload({
    required String rawJson,
    required String currentVersion,
    required SharedPreferences prefs,
    required bool force,
  }) async {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.error,
          currentVersion: currentVersion,
          errorMessage: 'Invalid release JSON payload.',
        );
      }

      final tagName = (decoded['tag_name'] ?? '').toString().trim();
      final htmlUrl = (decoded['html_url'] ?? '').toString().trim();
      final body = (decoded['body'] ?? '').toString();
      final releaseName = (decoded['name'] as String?)?.trim();
      final publishedRaw = decoded['published_at'] as String?;

      if (tagName.isEmpty || htmlUrl.isEmpty) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.error,
          currentVersion: currentVersion,
          errorMessage: 'Missing tag_name or html_url in release response.',
        );
      }

      final latestVersion = normalizeVersion(tagName);
      if (!isNewerVersion(tagName, currentVersion)) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.upToDate,
          currentVersion: currentVersion,
        );
      }

      if (!force) {
        final skippedRaw = prefs.getString(keySkippedVersion);
        if (skippedRaw != null && normalizeVersion(skippedRaw) == latestVersion) {
          return UpdateCheckResult(
            status: UpdateCheckStatus.skippedVersion,
            currentVersion: currentVersion,
          );
        }
      }

      return UpdateCheckResult(
        status: UpdateCheckStatus.updateAvailable,
        currentVersion: currentVersion,
        update: ReleaseUpdateInfo(
          tagName: tagName,
          version: latestVersion,
          currentVersion: currentVersion,
          htmlUrl: htmlUrl,
          releaseNotes: body,
          releaseName: releaseName,
          publishedAt: publishedRaw != null ? DateTime.tryParse(publishedRaw) : null,
        ),
      );
    } catch (e) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        currentVersion: currentVersion,
        errorMessage: e.toString(),
      );
    }
  }

  static String? _headerIgnoreCase(Map<String, String> headers, String key) {
    final target = key.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == target) return entry.value;
    }
    return null;
  }
}
