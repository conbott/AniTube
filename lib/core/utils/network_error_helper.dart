import 'dart:async';
import 'dart:io';
import 'package:http/http.dart' as http;

/// Classifies transport/DNS failures and formats user-facing error messages
/// without exposing raw exception or URI dumps in the UI.
class NetworkErrorHelper {
  NetworkErrorHelper._();

  static bool isConnectionError(Object error) {
    if (error is SocketException ||
        error is HandshakeException ||
        error is TimeoutException ||
        error is http.ClientException ||
        error is HttpException) {
      return true;
    }
    final lower = error.toString().toLowerCase();
    return lower.contains('clientexception') ||
        lower.contains('socketexception') ||
        lower.contains('handshakeexception') ||
        lower.contains('timeoutexception') ||
        lower.contains('connection closed before full header') ||
        lower.contains('connection reset') ||
        lower.contains('connection refused') ||
        lower.contains('failed host lookup') ||
        lower.contains('network is unreachable') ||
        lower.contains('software caused connection abort');
  }

  static String sourceDisplayName(String sourceId) {
    return switch (sourceId.trim().toLowerCase()) {
      'mangadex' => 'MangaDex',
      'mangakatana' => 'MangaKatana',
      'mangaball' => 'MangaBall',
      'xcomic' => 'XComic',
      'mgeko' => 'MGeko',
      'comix' => 'Comix.to',
      'novel' => 'Novels',
      'all' => 'Manga Sources',
      _ => 'MangaDex',
    };
  }

  static String friendlyConnectionMessage({
    required String sourceName,
    required bool isDohEnabled,
  }) {
    if (!isDohEnabled) {
      return 'Unable to connect to $sourceName. Please turn on DNS over HTTPS (1.1.1.1) in Settings and try again.';
    }
    return 'Could not reach $sourceName right now. Check your internet connection and try again.';
  }

  static String sanitizeErrorMessage({
    required String sourceName,
    required bool isConnectionError,
    required bool isDohEnabled,
    String? fallbackMessage,
  }) {
    if (isConnectionError) {
      return friendlyConnectionMessage(
        sourceName: sourceName,
        isDohEnabled: isDohEnabled,
      );
    }
    if (fallbackMessage != null && fallbackMessage.trim().isNotEmpty) {
      final lower = fallbackMessage.toLowerCase();
      if (!lower.contains('uri=') &&
          !lower.contains('clientexception') &&
          !lower.contains('socketexception')) {
        return fallbackMessage.trim();
      }
    }
    return 'Unable to load from $sourceName right now. Please try again.';
  }
}
