import 'dart:convert';
import 'package:http/http.dart' as http;

/// Decodes an HTTP response body as UTF-8, ignoring missing/wrong charset
/// headers that cause `response.body` to fall back to Latin-1.
String decodeHttpBody(http.Response response) {
  return utf8.decode(response.bodyBytes, allowMalformed: true);
}

/// Maps the 27 Windows-1252 printable characters in byte range 0x80–0x9F back
/// to their original single-byte values.
const Map<int, int> _cp1252ToByte = {
  0x20AC: 0x80, // €
  0x201A: 0x82, // ‚
  0x0192: 0x83, // ƒ
  0x201E: 0x84, // „
  0x2026: 0x85, // …
  0x2020: 0x86, // †
  0x2021: 0x87, // ‡
  0x02C6: 0x88, // ˆ
  0x2030: 0x89, // ‰
  0x0160: 0x8A, // Š
  0x2039: 0x8B, // ‹
  0x0152: 0x8C, // Œ
  0x017D: 0x8E, // Ž
  0x2018: 0x91, // ‘
  0x2019: 0x92, // ’
  0x201C: 0x93, // “
  0x201D: 0x94, // ”
  0x2022: 0x95, // •
  0x2013: 0x96, // –
  0x2014: 0x97, // —
  0x02DC: 0x98, // ˜
  0x2122: 0x99, // ™
  0x0161: 0x9A, // š
  0x203A: 0x9B, // ›
  0x0153: 0x9C, // œ
  0x017E: 0x9E, // ž
  0x0178: 0x9F, // Ÿ
};

/// Fast check for common UTF-8-decoded-as-Latin-1 / Windows-1252 lead markers.
final RegExp _mojibakeMarker = RegExp(r'[ÃÂâðãäåæçèéêë]|[\u0080-\u009F]');

/// Matches common explicit mojibake sequences (including truncated trailing
/// byte artifacts like `â€` for right double quote in older stores).
const List<List<String>> _fallbackReplacements = [
  ['â€™', '’'],
  ['â€˜', '‘'],
  ['â€œ', '“'],
  ['â€\u009d', '”'],
  ['â€\u009D', '”'],
  ['â€"', '—'],
  ['â€”', '—'],
  ['â€“', '–'],
  ['â€¦', '…'],
  ['â€¢', '•'],
  ['â€', '”'],
  ['â˜†', '☆'],
  ['â˜…', '★'],
  ['â„¢', '™'],
  ['Â©', '©'],
  ['Â®', '®'],
  ['Â°', '°'],
  ['Â·', '·'],
  ['Â ', ' '],
  ['\u00C2\u00A0', ' '],
];

int? _codeUnitToCp1252Byte(int cu) {
  if (cu <= 0xFF) return cu;
  return _cp1252ToByte[cu];
}

/// Repairs common UTF-8-decoded-as-Latin-1 / Windows-1252 mojibake sequences
/// (e.g. `Frieren: Beyond Journeyâ€™s End` → `Frieren: Beyond Journey’s End`,
/// `Saintâ˜†Onii-san` → `Saint☆Onii-san`, `PokÃ©mon` → `Pokémon`).
///
/// Safe on already-valid UTF-8 strings (including CJK/kana/emoji and clean
/// punctuation), returning the input unchanged if no valid repair is found.
String repairMojibake(String text) {
  if (text.isEmpty || !_mojibakeMarker.hasMatch(text)) return text;

  // First try chunk-by-chunk reversible CP1252/Latin-1 -> UTF-8 decode.
  // Keeping ASCII/non-CP1252 runs untouched avoids corrupting mixed valid
  // Unicode strings (e.g. Japanese characters alongside one mojibake char).
  final out = StringBuffer();
  final units = text.runes.toList();
  int i = 0;
  bool changed = false;

  while (i < units.length) {
    final b0 = _codeUnitToCp1252Byte(units[i]);
    // Only attempt decode starting on a potential UTF-8 multi-byte lead byte (0xC2..0xF4).
    if (b0 != null && b0 >= 0xC2 && b0 <= 0xF4) {
      final expectedLen = b0 < 0xE0
          ? 2
          : (b0 < 0xF0 ? 3 : 4);
      if (i + expectedLen <= units.length) {
        final bytes = <int>[b0];
        bool validBytes = true;
        for (int k = 1; k < expectedLen; k++) {
          final bk = _codeUnitToCp1252Byte(units[i + k]);
          if (bk == null || bk < 0x80 || bk > 0xBF) {
            validBytes = false;
            break;
          }
          bytes.add(bk);
        }
        if (validBytes) {
          try {
            final decoded = utf8.decode(bytes, allowMalformed: false);
            if (decoded.isNotEmpty) {
              out.write(decoded);
              i += expectedLen;
              changed = true;
              continue;
            }
          } catch (_) {
            // Fall through and emit original rune.
          }
        }
      }
    }
    out.writeCharCode(units[i]);
    i++;
  }

  var result = changed ? out.toString() : text;

  // Apply explicit fallback replacements for known sequences that may have lost
  // a control byte during serialization (e.g. truncated `â€`).
  for (final pair in _fallbackReplacements) {
    if (result.contains(pair[0])) {
      result = result.replaceAll(pair[0], pair[1]);
    }
  }
  return result;
}
