import 'dart:convert';
import 'dart:io';

/// Resolves an OAuth 2.0 Desktop client configuration for standard browser
/// Google "Choose an account" sign-in (`prompt=select_account`), checking:
/// 1. `--dart-define=GOOGLE_CLIENT_ID=...` / `--dart-define=GOOGLE_CLIENT_SECRET=...`
/// 2. Saved clientId on the user's profile
/// 3. Local `google_oauth.json` beside the app executable or current directory
///
/// Security note: `GOOGLE_CLIENT_SECRET` is strictly optional for non-confidential
/// Google Desktop ("Installed") OAuth clients (which rely on PKCE) and must never
/// hold a confidential Web or server client secret in distributed binaries.
class GoogleOAuthConfigHelper {
  static const String _envClientId = String.fromEnvironment('GOOGLE_CLIENT_ID');
  static const String _envClientSecret = String.fromEnvironment('GOOGLE_CLIENT_SECRET');

  static ({String clientId, String? clientSecret})? discover({
    String? savedClientId,
  }) {
    if (_envClientId.trim().isNotEmpty) {
      return (
        clientId: _envClientId.trim(),
        clientSecret: _envClientSecret.trim().isNotEmpty ? _envClientSecret.trim() : null,
      );
    }

    if (savedClientId != null && savedClientId.trim().isNotEmpty) {
      return (clientId: savedClientId.trim(), clientSecret: null);
    }

    final candidates = <String>[
      'google_oauth.json',
      '${Directory.current.path}${Platform.pathSeparator}google_oauth.json',
    ];
    try {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      candidates.add('$exeDir${Platform.pathSeparator}google_oauth.json');
    } catch (_) {}

    for (final path in candidates) {
      final parsed = parseCredentialsFile(path);
      if (parsed != null) return parsed;
    }
    return null;
  }

  static ({String clientId, String? clientSecret})? parseCredentialsFile(String filePath) {
    try {
      final f = File(filePath);
      if (!f.existsSync()) return null;
      return parseCredentialsJson(f.readAsStringSync());
    } catch (_) {
      return null;
    }
  }

  static ({String clientId, String? clientSecret})? parseCredentialsJson(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return null;
      final root = (decoded['installed'] as Map<String, dynamic>?) ??
          (decoded['web'] as Map<String, dynamic>?) ??
          decoded;
      final cid = (root['client_id'] ?? root['clientId'] ?? '').toString().trim();
      final secret = (root['client_secret'] ?? root['clientSecret'] ?? '').toString().trim();
      if (cid.isEmpty) return null;
      return (clientId: cid, clientSecret: secret.isNotEmpty ? secret : null);
    } catch (_) {
      return null;
    }
  }
}
