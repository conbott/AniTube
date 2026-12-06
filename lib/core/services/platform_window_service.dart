import 'package:flutter/services.dart';

class PickedBookmarkFile {
  final String name;
  final Uint8List? bytes;
  final String? path;

  const PickedBookmarkFile({
    required this.name,
    this.bytes,
    this.path,
  });
}

/// Native platform bridge for borderless fullscreen, display/sleep wake-lock, and file picking.
class PlatformWindowService {
  static const MethodChannel _channel = MethodChannel('anitube/window');

  static Future<void> setFullscreen(bool fullscreen) async {
    try {
      await _channel.invokeMethod<void>('setFullscreen', {'fullscreen': fullscreen});
    } catch (_) {}
  }

  static Future<void> setPreventSleep(bool preventSleep) async {
    try {
      await _channel.invokeMethod<void>('setPreventSleep', {'prevent': preventSleep});
    } catch (_) {}
  }

  static Future<String?> pickImageFile() async {
    try {
      return await _channel.invokeMethod<String>('pickImageFile');
    } catch (_) {
      return null;
    }
  }

  static Future<PickedBookmarkFile?> pickBookmarkData() async {
    try {
      final result = await _channel.invokeMethod<dynamic>('pickBookmarkFile');
      if (result == null) return null;
      if (result is Map) {
        final rawBytes = result['bytes'];
        final bytes = rawBytes is Uint8List
            ? rawBytes
            : (rawBytes is List ? Uint8List.fromList(rawBytes.cast<int>()) : null);
        final rawName = (result['name'] as String?)?.trim();
        final rawPath = (result['path'] as String?)?.trim();
        final fallbackName = (rawPath != null && rawPath.isNotEmpty)
            ? rawPath.split(RegExp(r'[\\/]')).last
            : 'bookmarks.html';
        return PickedBookmarkFile(
          name: (rawName != null && rawName.isNotEmpty) ? rawName : fallbackName,
          bytes: bytes,
          path: (rawPath != null && rawPath.isNotEmpty) ? rawPath : null,
        );
      }
      if (result is String && result.trim().isNotEmpty) {
        final trimmed = result.trim();
        return PickedBookmarkFile(
          name: trimmed.split(RegExp(r'[\\/]')).last,
          path: trimmed,
        );
      }
      return null;
    } on PlatformException catch (e) {
      throw Exception(e.message ?? e.code);
    } on MissingPluginException {
      throw Exception('File picker is not supported on this platform.');
    }
  }

  static Future<String?> pickBookmarkFile() async {
    try {
      final picked = await pickBookmarkData();
      return picked?.path;
    } catch (_) {
      return null;
    }
  }
}
