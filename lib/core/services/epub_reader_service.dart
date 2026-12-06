import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:html/dom.dart' as dom;

enum NovelBlockType { text, heading, image, divider }

/// Single ordered reading unit inside a Light Novel chapter (text paragraph,
/// heading, horizontal divider, or inline illustration).
class NovelContentBlock {
  final NovelBlockType type;
  final String? text;
  final String? imageUrl;
  final Uint8List? imageBytes;
  final Map<String, String> headers;

  const NovelContentBlock._({
    required this.type,
    this.text,
    this.imageUrl,
    this.imageBytes,
    this.headers = const {},
  });

  const NovelContentBlock.text(String text)
      : this._(type: NovelBlockType.text, text: text);

  const NovelContentBlock.heading(String text)
      : this._(type: NovelBlockType.heading, text: text);

  const NovelContentBlock.divider()
      : this._(type: NovelBlockType.divider);

  const NovelContentBlock.image({
    String? imageUrl,
    Uint8List? imageBytes,
    Map<String, String> headers = const {},
  }) : this._(
          type: NovelBlockType.image,
          imageUrl: imageUrl,
          imageBytes: imageBytes,
          headers: headers,
        );

  bool get isImage =>
      type == NovelBlockType.image &&
      ((imageBytes != null && imageBytes!.isNotEmpty) ||
          (imageUrl != null && imageUrl!.isNotEmpty));
}

class EpubChapterSection {
  final String title;
  final List<String> paragraphs;
  final List<NovelContentBlock> blocks;

  const EpubChapterSection({
    required this.title,
    required this.paragraphs,
    this.blocks = const [],
  });

  List<NovelContentBlock> get effectiveBlocks => blocks.isNotEmpty
      ? blocks
      : paragraphs.map(NovelContentBlock.text).toList(growable: false);
}

/// Pure-Dart EPUB archive parser extracting ordered spine chapters and clean
/// reading paragraphs from `.epub` downloads (e.g. Bunkobon & Cyrisia).
class EpubReaderService {
  EpubReaderService._();

  static List<EpubChapterSection> parseEpubBytes(Uint8List bytes) {
    if (bytes.isEmpty) return const [];
    final archive = ZipDecoder().decodeBytes(bytes, verify: false);
    final filesByPath = <String, ArchiveFile>{};
    for (final f in archive) {
      if (f.isFile) {
        filesByPath[_normPath(f.name)] = f;
      }
    }

    // 1. Locate OPF rootfile path from META-INF/container.xml
    String? opfPath;
    final containerFile = filesByPath['meta-inf/container.xml'];
    if (containerFile != null) {
      final xml = _decodeUtf8(containerFile.content);
      final match = RegExp(r'''full-path\s*=\s*["']([^"']+)["']''', caseSensitive: false)
          .firstMatch(xml);
      if (match != null) {
        opfPath = _normPath(match.group(1)!);
      }
    }
    opfPath ??= filesByPath.keys.firstWhere(
      (p) => p.endsWith('.opf'),
      orElse: () => '',
    );

    final opfDir = opfPath.contains('/')
        ? opfPath.substring(0, opfPath.lastIndexOf('/') + 1)
        : '';

    final spineHrefs = <String>[];
    final tocTitlesByHref = <String, String>{};

    if (opfPath.isNotEmpty && filesByPath.containsKey(opfPath)) {
      final opfXml = _decodeUtf8(filesByPath[opfPath]!.content);
      final manifestById = <String, ({String href, String mediaType})>{};
      String? ncxHref;
      String? navHref;

      for (final m in RegExp(r'<item\s+([^>]+)/?>', caseSensitive: false).allMatches(opfXml)) {
        final attrs = m.group(1)!;
        final id = _attr(attrs, 'id');
        final href = _attr(attrs, 'href');
        final mt = _attr(attrs, 'media-type') ?? '';
        final props = _attr(attrs, 'properties') ?? '';
        if (id != null && href != null) {
          final full = _normPath('$opfDir${Uri.decodeFull(href)}');
          manifestById[id] = (href: full, mediaType: mt);
          if (mt.contains('dtbncx') || full.endsWith('.ncx')) ncxHref = full;
          if (props.contains('nav')) navHref = full;
        }
      }

      if (ncxHref != null && filesByPath.containsKey(ncxHref)) {
        final ncxDir = ncxHref.contains('/')
            ? ncxHref.substring(0, ncxHref.lastIndexOf('/') + 1)
            : '';
        final ncxXml = _decodeUtf8(filesByPath[ncxHref]!.content);
        final navPointReg = RegExp(
          r'<navPoint[\s\S]*?<text>([\s\S]*?)</text>[\s\S]*?<content\s+[^>]*src\s*=\s*["\x27]([^"\x27#]+)',
          caseSensitive: false,
        );
        for (final np in navPointReg.allMatches(ncxXml)) {
          final label = _cleanInline(np.group(1) ?? '');
          final rawSrc = Uri.decodeFull(np.group(2) ?? '').split('#').first;
          final key = _normPath('$ncxDir$rawSrc');
          if (label.isNotEmpty && !tocTitlesByHref.containsKey(key)) {
            tocTitlesByHref[key] = label;
          }
        }
      }

      if (navHref != null && filesByPath.containsKey(navHref)) {
        final navDir = navHref.contains('/')
            ? navHref.substring(0, navHref.lastIndexOf('/') + 1)
            : '';
        final doc = html_parser.parse(_decodeUtf8(filesByPath[navHref]!.content));
        for (final a in doc.querySelectorAll('a[href]')) {
          final rawHref = Uri.decodeFull(a.attributes['href'] ?? '').split('#').first;
          final label = a.text.trim();
          if (rawHref.isNotEmpty && label.isNotEmpty) {
            final key = _normPath('$navDir$rawHref');
            tocTitlesByHref.putIfAbsent(key, () => label);
          }
        }
      }

      for (final m in RegExp(r'<itemref\s+([^>]+)/?>', caseSensitive: false).allMatches(opfXml)) {
        final idref = _attr(m.group(1)!, 'idref');
        final item = idref != null ? manifestById[idref] : null;
        if (item != null &&
            (item.mediaType.contains('html') ||
                item.href.endsWith('.xhtml') ||
                item.href.endsWith('.html') ||
                item.href.endsWith('.htm'))) {
          spineHrefs.add(item.href);
        }
      }
    }

    if (spineHrefs.isEmpty) {
      final fallback = filesByPath.keys
          .where((p) => p.endsWith('.xhtml') || p.endsWith('.html') || p.endsWith('.htm'))
          .toList()
        ..sort();
      spineHrefs.addAll(fallback);
    }

    final sections = <EpubChapterSection>[];
    for (int i = 0; i < spineHrefs.length; i++) {
      final path = spineHrefs[i];
      final file = filesByPath[path];
      if (file == null) continue;
      final lowerPath = path.toLowerCase();
      if (lowerPath.contains('toc.') || lowerPath.endsWith('nav.xhtml')) continue;

      final sectionDir = path.contains('/')
          ? path.substring(0, path.lastIndexOf('/') + 1)
          : '';
      final html = _decodeUtf8(file.content);
      final parsed = extractContentFromHtml(
        html,
        epubImageLoader: (rawSrc) => _loadEpubImageBytes(
          rawSrc,
          sectionDir: sectionDir,
          filesByPath: filesByPath,
        ),
      );
      if (parsed.blocks.isEmpty) continue;

      final title = tocTitlesByHref[path] ??
          parsed.heading ??
          (parsed.paragraphs.isEmpty && parsed.blocks.any((b) => b.isImage)
              ? 'Illustration ${sections.length + 1}'
              : 'Section ${sections.length + 1}');

      sections.add(EpubChapterSection(
        title: title,
        paragraphs: parsed.paragraphs,
        blocks: parsed.blocks,
      ));
    }

    return sections;
  }

  static Uint8List? _loadEpubImageBytes(
    String rawSrc, {
    required String sectionDir,
    required Map<String, ArchiveFile> filesByPath,
  }) {
    final trimmed = rawSrc.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('data:image/')) {
      final comma = trimmed.indexOf(',');
      if (comma > 0 && trimmed.substring(0, comma).contains('base64')) {
        try {
          return base64Decode(trimmed.substring(comma + 1).trim());
        } catch (_) {
          return null;
        }
      }
      return null;
    }

    final cleanRef = Uri.decodeFull(trimmed).split('#').first.split('?').first;
    final candidates = <String>[
      _normPath('$sectionDir$cleanRef'),
      _normPath(cleanRef),
    ];
    for (final key in candidates) {
      final f = filesByPath[key];
      if (f != null && f.content.isNotEmpty) {
        return Uint8List.fromList(f.content);
      }
    }

    final baseName = _normPath(cleanRef).split('/').last;
    if (baseName.isNotEmpty) {
      for (final entry in filesByPath.entries) {
        if (entry.key.endsWith('/$baseName') && entry.value.content.isNotEmpty) {
          return Uint8List.fromList(entry.value.content);
        }
      }
    }
    return null;
  }

  /// Extracts ordered reading blocks (text, headings, dividers, and inline
  /// illustrations) from either an EPUB XHTML document or web novel HTML.
  static ({String? heading, List<String> paragraphs, List<NovelContentBlock> blocks})
      extractContentFromHtml(
    String html, {
    String? baseUrl,
    Uint8List? Function(String rawSrc)? epubImageLoader,
    Map<String, String> imageHeaders = const {},
  }) {
    final doc = html_parser.parse(html);
    for (final s in doc.querySelectorAll('script, style, nav')) {
      s.remove();
    }

    String? heading;
    for (final hSel in const ['h1', 'h2', 'h3', '.chapter-title', 'title']) {
      final hEl = doc.querySelector(hSel);
      final txt = hEl?.text.trim() ?? '';
      if (txt.isNotEmpty && txt.length < 140) {
        heading = txt;
        break;
      }
    }

    final blocks = <NovelContentBlock>[];
    final paragraphs = <String>[];
    final body = doc.body ?? doc.documentElement;
    if (body != null) {
      _walkDomBlocks(
        body,
        blocks: blocks,
        paragraphs: paragraphs,
        baseUri: baseUrl != null ? Uri.tryParse(baseUrl) : null,
        epubImageLoader: epubImageLoader,
        imageHeaders: imageHeaders,
      );
    }
    return (heading: heading, paragraphs: paragraphs, blocks: blocks);
  }

  static ({String? heading, List<String> paragraphs}) extractParagraphsFromHtml(String html) {
    final res = extractContentFromHtml(html);
    return (heading: res.heading, paragraphs: res.paragraphs);
  }

  static void _walkDomBlocks(
    dom.Element root, {
    required List<NovelContentBlock> blocks,
    required List<String> paragraphs,
    Uri? baseUri,
    Uint8List? Function(String rawSrc)? epubImageLoader,
    Map<String, String> imageHeaders = const {},
  }) {
    const textBlockTags = {'h1', 'h2', 'h3', 'h4', 'p', 'blockquote', 'li'};

    void addTextBlock(String raw, {bool isHeading = false}) {
      final t = raw.replaceAll(RegExp(r'[ \t\r\n]+'), ' ').trim();
      if (t.isEmpty) return;
      if (paragraphs.isNotEmpty && paragraphs.last == t) return;
      paragraphs.add(t);
      blocks.add(isHeading ? NovelContentBlock.heading(t) : NovelContentBlock.text(t));
    }

    void tryAddImageElement(dom.Element el) {
      final rawSrc = _extractImageRef(el);
      if (rawSrc.isEmpty || _isLikelyUiIcon(el, rawSrc)) return;

      if (epubImageLoader != null) {
        final bytes = epubImageLoader(rawSrc);
        if (bytes != null && bytes.isNotEmpty) {
          blocks.add(NovelContentBlock.image(imageBytes: bytes));
        }
        return;
      }

      if (baseUri != null || rawSrc.startsWith('http')) {
        final resolved = rawSrc.startsWith('http')
            ? rawSrc
            : baseUri!.resolve(rawSrc).toString();
        if (resolved.startsWith('http')) {
          final alreadyAdded = blocks.isNotEmpty &&
              blocks.last.type == NovelBlockType.image &&
              blocks.last.imageUrl == resolved;
          if (!alreadyAdded) {
            blocks.add(NovelContentBlock.image(
              imageUrl: resolved,
              headers: imageHeaders,
            ));
          }
        }
      }
    }

    void walk(dom.Node node) {
      if (node is! dom.Element) return;
      final tag = (node.localName ?? '').toLowerCase();

      if (tag == 'img' || tag == 'image') {
        tryAddImageElement(node);
        return;
      }
      if (tag == 'hr') {
        if (blocks.isNotEmpty && blocks.last.type != NovelBlockType.divider) {
          blocks.add(const NovelContentBlock.divider());
        }
        return;
      }

      final isDivParagraph = tag == 'div' &&
          node.classes.contains('paragraph') &&
          node.querySelector('p, h1, h2, h3, blockquote') == null;

      if (textBlockTags.contains(tag) || isDivParagraph) {
        for (final img in node.querySelectorAll('img, image')) {
          tryAddImageElement(img);
        }
        final isHeading = tag == 'h1' || tag == 'h2' || tag == 'h3' || tag == 'h4';
        addTextBlock(node.text, isHeading: isHeading);
        return;
      }

      for (final child in node.nodes) {
        walk(child);
      }
    }

    for (final child in root.nodes) {
      walk(child);
    }

    if (blocks.isEmpty) {
      final raw = root.text.trim();
      for (final line in raw.split(RegExp(r'\r?\n\s*\r?\n+'))) {
        addTextBlock(line);
      }
    }
  }

  static String _extractImageRef(dom.Element el) {
    const preferredKeys = ['src', 'data-src', 'data-lazy-src', 'xlink:href', 'href'];
    for (final wanted in preferredKeys) {
      for (final entry in el.attributes.entries) {
        final keyStr = entry.key.toString().toLowerCase();
        final attrName = entry.key is dom.AttributeName
            ? (entry.key as dom.AttributeName).name.toLowerCase()
            : keyStr;
        if (keyStr == wanted ||
            attrName == wanted ||
            (wanted == 'xlink:href' && (keyStr.endsWith(':href') || attrName == 'href'))) {
          final v = entry.value.trim();
          if (v.isNotEmpty) return v;
        }
      }
    }
    return '';
  }

  static bool _isLikelyUiIcon(dom.Element el, String rawSrc) {
    final lower = rawSrc.toLowerCase();
    if (lower.startsWith('data:image/svg') || lower.endsWith('.svg')) {
      return el.localName?.toLowerCase() == 'img';
    }
    if (lower.contains('/_next/static/') ||
        lower.contains('favicon') ||
        lower.contains('avatar') ||
        lower.contains('emoji') ||
        lower.contains('dark%20mode') ||
        lower.contains('dark mode')) {
      return true;
    }
    final meta = '${el.className} ${el.id} ${el.attributes['alt'] ?? ''}'.toLowerCase();
    if (meta.contains('icon') || meta.contains('logo') || meta.contains('avatar')) {
      return true;
    }
    final w = int.tryParse(el.attributes['width'] ?? '');
    final h = int.tryParse(el.attributes['height'] ?? '');
    if ((w != null && w <= 40) || (h != null && h <= 40)) {
      return true;
    }
    return false;
  }

  static String _decodeUtf8(dynamic raw) {
    if (raw is List<int>) {
      return utf8.decode(raw, allowMalformed: true);
    }
    return raw?.toString() ?? '';
  }

  static String _normPath(String path) {
    final segments = <String>[];
    for (final seg in path.replaceAll('\\', '/').toLowerCase().split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (segments.isNotEmpty) segments.removeLast();
      } else {
        segments.add(seg);
      }
    }
    return segments.join('/');
  }

  static String? _attr(String attrs, String name) {
    final m = RegExp(
      '$name\\s*=\\s*["\']([^"\']*)["\']',
      caseSensitive: false,
    ).firstMatch(attrs);
    return m?.group(1)?.trim();
  }

  static String _cleanInline(String s) {
    return s.replaceAll(RegExp(r'<[^>]*>'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}
