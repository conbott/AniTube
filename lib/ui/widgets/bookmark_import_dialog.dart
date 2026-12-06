import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/services/bookmark_import_service.dart';
import '../../core/services/platform_window_service.dart';
import '../../providers/bookmark_provider.dart';

class BookmarkImportDialog extends StatefulWidget {
  final String defaultKind; // 'anime' or 'manga'
  final BookmarkImportService? importer;

  const BookmarkImportDialog({
    super.key,
    this.defaultKind = 'anime',
    this.importer,
  });

  @override
  State<BookmarkImportDialog> createState() => _BookmarkImportDialogState();
}

class _BookmarkImportDialogState extends State<BookmarkImportDialog> {
  static const int _largePasteThresholdBytes = 20 * 1024;
  static const Set<String> _supportedExtensions = {
    'html',
    'htm',
    'xml',
    'json',
    'txt',
    'opml',
    'csv',
  };

  late final BookmarkImportService _importer = widget.importer ?? BookmarkImportService();
  final TextEditingController _usernameCtrl = TextEditingController();
  final TextEditingController _rawCtrl = TextEditingController();

  int _modeIndex = 0; // 0 = AniList Username, 1 = File / HTML / XML / JSON
  bool _includeAnime = true;
  bool _includeManga = true;
  bool _isImporting = false;
  String? _statusMessage;
  bool _isError = false;
  String? _pendingFileContent;
  String? _pickedFileName;
  int? _pendingByteCount;
  String? _pendingSourceKind; // 'file' or 'paste'

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _rawCtrl.dispose();
    super.dispose();
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    final kb = bytes / 1024.0;
    if (kb < 1024.0) return '${kb.toStringAsFixed(kb >= 10 ? 0 : 1)} KB';
    return '${(kb / 1024.0).toStringAsFixed(1)} MB';
  }

  bool _looksSupported(String fileName, String content) {
    final dotIdx = fileName.lastIndexOf('.');
    final ext = dotIdx >= 0 ? fileName.substring(dotIdx + 1).toLowerCase() : '';
    if (_supportedExtensions.contains(ext)) return true;
    // If file is binary, reject cleanly.
    if (content.contains('\u0000')) return false;
    final trimmed = content.trim();
    if (trimmed.isEmpty) return false;
    return trimmed.contains('<a') ||
        trimmed.contains('<myanimelist') ||
        trimmed.contains('<series_title') ||
        trimmed.contains('<manga_title') ||
        trimmed.startsWith('{') ||
        trimmed.startsWith('[') ||
        ext.isEmpty;
  }

  void _clearPendingContent() {
    setState(() {
      _pendingFileContent = null;
      _pickedFileName = null;
      _pendingByteCount = null;
      _pendingSourceKind = null;
      _statusMessage = null;
      _isError = false;
    });
  }

  Future<void> _pickFile() async {
    try {
      final picked = await PlatformWindowService.pickBookmarkData();
      if (!mounted || picked == null) return;

      Uint8List? bytes = picked.bytes;
      if (bytes == null && picked.path != null && picked.path!.isNotEmpty) {
        bytes = await File(picked.path!).readAsBytes();
      }
      if (bytes == null) {
        if (!mounted) return;
        setState(() {
          _isError = true;
          _statusMessage = 'Could not read bytes from "${picked.name}".';
        });
        return;
      }

      final content = utf8.decode(bytes, allowMalformed: true).replaceFirst('\uFEFF', '');
      if (!mounted) return;

      if (content.trim().isEmpty) {
        setState(() {
          _isError = true;
          _statusMessage = 'Selected file "${picked.name}" is empty.';
        });
        return;
      }

      if (!_looksSupported(picked.name, content)) {
        setState(() {
          _isError = true;
          _statusMessage =
              'Unsupported file "${picked.name}". Choose a .html, .xml, .json, or .txt export.';
        });
        return;
      }

      setState(() {
        _rawCtrl.clear();
        _pendingFileContent = content;
        _pickedFileName = picked.name;
        _pendingByteCount = bytes!.length;
        _pendingSourceKind = 'file';
        _modeIndex = 1;
        _isError = false;
        _statusMessage =
            'Loaded ${picked.name} (${_formatBytes(bytes.length)}) — tap Import to append.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isError = true;
        _statusMessage = 'Could not open/read file: $e';
      });
    }
  }

  Future<void> _pasteFromClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted) return;
      final text = data?.text?.replaceFirst('\uFEFF', '') ?? '';
      if (text.trim().isEmpty) {
        setState(() {
          _isError = true;
          _statusMessage = 'Clipboard is empty or contains no plain text.';
        });
        return;
      }

      final byteCount = utf8.encode(text).length;
      if (byteCount > _largePasteThresholdBytes) {
        setState(() {
          _rawCtrl.clear();
          _pendingFileContent = text;
          _pickedFileName = null;
          _pendingByteCount = byteCount;
          _pendingSourceKind = 'paste';
          _modeIndex = 1;
          _isError = false;
          _statusMessage =
              'Pasted ${_formatBytes(byteCount)} — ready to import.';
        });
      } else {
        setState(() {
          _pendingFileContent = null;
          _pickedFileName = null;
          _pendingByteCount = null;
          _pendingSourceKind = null;
          _rawCtrl.text = text;
          _rawCtrl.selection = TextSelection.collapsed(offset: text.length);
          _modeIndex = 1;
          _isError = false;
          _statusMessage =
              'Pasted ${_formatBytes(byteCount)} — tap Import to append.';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isError = true;
        _statusMessage = 'Could not read clipboard: $e';
      });
    }
  }

  Future<void> _runImport() async {
    final bookmarks = Provider.of<BookmarkProvider>(context, listen: false);
    setState(() {
      _isImporting = true;
      _statusMessage = null;
      _isError = false;
    });

    try {
      BookmarkImportResult result;
      if (_modeIndex == 0) {
        final user = _usernameCtrl.text.trim();
        if (user.isEmpty) {
          setState(() {
            _isImporting = false;
            _statusMessage = 'Please enter an AniList username.';
            _isError = true;
          });
          return;
        }
        result = await _importer.importFromAniListUsername(
          user,
          includeAnime: _includeAnime,
          includeManga: _includeManga,
        );
      } else {
        final pending = _pendingFileContent?.trim() ?? '';
        final raw = pending.isNotEmpty ? pending : _rawCtrl.text.trim();
        if (raw.isEmpty) {
          setState(() {
            _isImporting = false;
            _statusMessage = 'Please choose a file, paste HTML/XML/JSON, or enter titles.';
            _isError = true;
          });
          return;
        }
        result = await _importer.importFromRawText(
          raw,
          defaultKind: widget.defaultKind,
        );
      }

      final addedAnime = await bookmarks.importAnimeBookmarks(result.animeList);
      final addedManga = await bookmarks.importMangaBookmarks(result.mangaList);

      if (!mounted) return;
      final summary =
          'Imported $addedAnime new anime & $addedManga new manga '
          '(${result.animeList.length} anime, ${result.mangaList.length} manga found'
          '${result.unmatchedCount > 0 ? ", ${result.unmatchedCount} skipped" : ""}).';
      setState(() {
        _isImporting = false;
        _isError = false;
        _statusMessage = summary;
      });
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(summary)),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isImporting = false;
        _isError = true;
        _statusMessage = 'Import failed: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isCompact = screenWidth < 600;

    return AlertDialog(
      backgroundColor: isDark ? AppColors.darkSurface : AppColors.lightSurface,
      insetPadding: isCompact
          ? const EdgeInsets.symmetric(horizontal: 14, vertical: 16)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
      actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      title: const Row(
        children: [
          Icon(Icons.download_for_offline_rounded, color: AppColors.lemonGreen),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'Import Bookmarks',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Append Anime & Manga bookmarks from MangaKatana HTML (bookmarks.html), AniList, MAL XML, JSON, or title lists. Existing bookmarks are never overwritten.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: isDark ? AppColors.darkTextSecondary : AppColors.lightTextSecondary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: ChoiceChip(
                            showCheckmark: false,
                            labelPadding: const EdgeInsets.symmetric(horizontal: 6),
                            label: const Center(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text('AniList', maxLines: 1),
                              ),
                            ),
                            selected: _modeIndex == 0,
                            selectedColor: AppColors.lemonGreen,
                            labelStyle: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: _modeIndex == 0 ? Colors.black : null,
                            ),
                            onSelected: _isImporting ? null : (_) => setState(() => _modeIndex = 0),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: ChoiceChip(
                            showCheckmark: false,
                            labelPadding: const EdgeInsets.symmetric(horizontal: 6),
                            label: const Center(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text('File / HTML', maxLines: 1),
                              ),
                            ),
                            selected: _modeIndex == 1,
                            selectedColor: AppColors.lemonGreen,
                            labelStyle: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: _modeIndex == 1 ? Colors.black : null,
                            ),
                            onSelected: _isImporting ? null : (_) => setState(() => _modeIndex = 1),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    if (_modeIndex == 0) ...[
                      TextField(
                        controller: _usernameCtrl,
                        enabled: !_isImporting,
                        decoration: InputDecoration(
                          labelText: 'Public AniList Username',
                          hintText: 'e.g. Josh, AnilistUser',
                          prefixIcon: const Icon(Icons.person_search, color: AppColors.lemonGreen),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 12,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Checkbox(
                                value: _includeAnime,
                                activeColor: AppColors.lemonGreen,
                                checkColor: Colors.black,
                                onChanged: _isImporting
                                    ? null
                                    : (v) => setState(() => _includeAnime = v ?? true),
                              ),
                              const Text('Anime List', style: TextStyle(fontSize: 13)),
                            ],
                          ),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Checkbox(
                                value: _includeManga,
                                activeColor: AppColors.lemonGreen,
                                checkColor: Colors.black,
                                onChanged: _isImporting
                                    ? null
                                    : (v) => setState(() => _includeManga = v ?? true),
                              ),
                              const Text('Manga List', style: TextStyle(fontSize: 13)),
                            ],
                          ),
                        ],
                      ),
                    ] else ...[
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _isImporting ? null : _pickFile,
                              icon: const Icon(
                                Icons.upload_file_rounded,
                                size: 17,
                                color: AppColors.lemonGreen,
                              ),
                              label: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  isCompact ? 'Choose File' : 'Choose .html / .xml / .json',
                                  maxLines: 1,
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: _isImporting ? null : _pasteFromClipboard,
                            icon: const Icon(
                              Icons.content_paste_rounded,
                              size: 16,
                              color: AppColors.lemonGreen,
                            ),
                            label: const Text(
                              'Paste',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ),
                      if (_pendingFileContent != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                          decoration: BoxDecoration(
                            color: AppColors.lemonGreen.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: AppColors.lemonGreen.withValues(alpha: 0.4),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                _pendingSourceKind == 'paste'
                                    ? Icons.content_paste_go_rounded
                                    : Icons.description_outlined,
                                size: 16,
                                color: AppColors.lemonGreen,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _pendingSourceKind == 'paste'
                                      ? 'Pasted ${_formatBytes(_pendingByteCount ?? 0)} — ready to import'
                                      : '${_pickedFileName ?? "File"} (${_formatBytes(_pendingByteCount ?? 0)}) — ready',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.lemonGreen,
                                  ),
                                ),
                              ),
                              InkWell(
                                onTap: _isImporting ? null : _clearPendingContent,
                                borderRadius: BorderRadius.circular(12),
                                child: const Padding(
                                  padding: EdgeInsets.all(2),
                                  child: Icon(Icons.close, size: 16, color: Colors.white70),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      TextField(
                        controller: _rawCtrl,
                        enabled: !_isImporting,
                        minLines: isCompact ? 3 : 4,
                        maxLines: isCompact ? 5 : 7,
                        keyboardType: TextInputType.multiline,
                        enableInteractiveSelection: true,
                        onChanged: (_) {
                          if (_pendingFileContent != null) {
                            setState(() {
                              _pendingFileContent = null;
                              _pickedFileName = null;
                              _pendingByteCount = null;
                              _pendingSourceKind = null;
                            });
                          }
                        },
                        style: const TextStyle(fontSize: 12),
                        decoration: InputDecoration(
                          hintText:
                              'Choose a bookmarks.html file above, tap Paste, or enter HTML (<a href="...">Title</a>), MAL XML, JSON, or one title per line:\n'
                              'Gintama\n'
                              'Vagabond',
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (_isImporting) ...[
              const SizedBox(height: 10),
              const Row(
                children: [
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppColors.lemonGreen,
                    ),
                  ),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Resolving & importing bookmarks...',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                ],
              ),
            ],
            if (_statusMessage != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: (_isError ? Colors.redAccent : AppColors.lemonGreen)
                      .withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: (_isError ? Colors.redAccent : AppColors.lemonGreen)
                        .withValues(alpha: 0.35),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      _isError ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
                      size: 16,
                      color: _isError ? Colors.redAccent : AppColors.lemonGreen,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _statusMessage!,
                        style: TextStyle(
                          fontSize: 12,
                          color: _isError ? Colors.redAccent : AppColors.lemonGreen,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isImporting ? null : () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        ElevatedButton.icon(
          onPressed: _isImporting ? null : _runImport,
          style: ElevatedButton.styleFrom(backgroundColor: AppColors.lemonGreen),
          icon: const Icon(Icons.download_done_rounded, color: Colors.black, size: 18),
          label: const Text(
            'Import',
            style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }
}
