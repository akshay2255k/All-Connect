import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/connection_service.dart';
import '../theme/mobile_glass_theme.dart';

class PcFileBrowserScreen extends StatefulWidget {
  final ConnectionService connection;

  const PcFileBrowserScreen({super.key, required this.connection});

  @override
  State<PcFileBrowserScreen> createState() => _PcFileBrowserScreenState();
}

class _PcFileBrowserScreenState extends State<PcFileBrowserScreen> {
  List<JsonMap> _roots = const [];
  List<JsonMap> _entries = const [];
  String _currentPath = '';
  String _parentPath = '';
  String _searchQuery = '';
  String _errorMsg = '';
  bool _loading = true;
  int _dirGen = 0;
  final Map<String, Uint8List> _thumbs = {};
  final Set<String> _thumbFetching = {};
  int _thumbFailStreak = 0;
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadInitial();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadInitial() async {
    setState(() {
      _loading = true;
      _errorMsg = '';
    });
    final roots = await widget.connection.fetchPcRoots();
    if (!mounted) return;
    setState(() => _roots = roots);

    final startPath = roots.isNotEmpty
        ? (roots.first['path'] ?? '').toString()
        : '';
    await _openDirectory(startPath);
  }

  Future<void> _openDirectory(String path) async {
    final gen = ++_dirGen;
    setState(() {
      _loading = true;
      _errorMsg = '';
    });
    final res = await widget.connection.listPcDirectory(path);
    if (!mounted || gen != _dirGen) return;
    if (res['ok'] == true) {
      final rawEntries = res['entries'];
      final parsed = <JsonMap>[];
      if (rawEntries is List) {
        for (final e in rawEntries) {
          if (e is Map) parsed.add(Map<String, dynamic>.from(e));
        }
      }
      setState(() {
        _currentPath = (res['current_path'] ?? path).toString();
        _parentPath = (res['parent_path'] ?? '').toString();
        _entries = parsed;
        _loading = false;
      });
      unawaited(_prefetchFolderThumbs(parsed, gen));
    } else {
      setState(() {
        _errorMsg = (res['message'] ?? 'Could not open folder').toString();
        _loading = false;
      });
    }
  }

  bool _isImageFile(JsonMap item) {
    if (item['is_dir'] == true) return false;
    if (item['is_image'] == true) return true;
    final lower = (item['name'] ?? '').toString().toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.bmp') ||
        lower.endsWith('.heic');
  }

  Future<void> _prefetchFolderThumbs(List<JsonMap> entries, int gen) async {
    _thumbFailStreak = 0;
    for (final item in entries) {
      if (!mounted || gen != _dirGen) return;
      if (!_isImageFile(item)) continue;
      if (_thumbFailStreak >= 3) return;
      final path = (item['path'] ?? '').toString();
      if (path.isEmpty ||
          _thumbs.containsKey(path) ||
          _thumbFetching.contains(path)) {
        continue;
      }
      _thumbFetching.add(path);
      final bytes = await widget.connection.fetchPcThumbBytes(path, maxPx: 180);
      _thumbFetching.remove(path);
      if (!mounted || gen != _dirGen) return;
      if (bytes != null) {
        _thumbFailStreak = 0;
        setState(() {
          if (_thumbs.length >= 80) {
            _thumbs.remove(_thumbs.keys.first);
          }
          _thumbs[path] = bytes;
        });
      } else {
        _thumbFailStreak++;
      }
    }
  }

  void _ensureVisibleThumb(JsonMap item) {
    if (!_isImageFile(item) || _thumbFailStreak >= 3) return;
    final path = (item['path'] ?? '').toString();
    if (path.isEmpty ||
        _thumbs.containsKey(path) ||
        _thumbFetching.contains(path)) {
      return;
    }
    final gen = _dirGen;
    _thumbFetching.add(path);
    unawaited(
      widget.connection.fetchPcThumbBytes(path, maxPx: 180).then((bytes) {
        _thumbFetching.remove(path);
        if (!mounted || gen != _dirGen) return;
        if (bytes != null) {
          _thumbFailStreak = 0;
          setState(() {
            if (_thumbs.length >= 80) {
              _thumbs.remove(_thumbs.keys.first);
            }
            _thumbs[path] = bytes;
          });
        } else {
          _thumbFailStreak++;
        }
      }),
    );
  }

  Future<void> _showImagePreview(String path, String name, int size) async {
    final previewFut = widget.connection.fetchPcThumbBytes(path, maxPx: 960);
    showDialog<void>(
      context: context,
      builder: (ctx) => FutureBuilder<Uint8List?>(
        future: previewFut,
        builder: (c, snap) {
          final bytes = snap.data ?? _thumbs[path];
          final bp = MobileGlassPalette.of(c);
          return Dialog(
            backgroundColor: bp.isDark ? const Color(0xFF0F172A) : Colors.white,
            insetPadding: const EdgeInsets.all(16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14.5,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      constraints: const BoxConstraints(maxHeight: 380),
                      color: Colors.black,
                      child: bytes != null
                          ? InteractiveViewer(
                              child: Image.memory(bytes, fit: BoxFit.contain),
                            )
                          : (snap.connectionState == ConnectionState.done
                              ? const SizedBox(
                                  height: 220,
                                  child: Center(
                                    child: Text(
                                      'Preview unavailable',
                                      style: TextStyle(color: Colors.white70, fontSize: 13),
                                    ),
                                  ),
                                )
                              : const SizedBox(
                                  height: 220,
                                  child: Center(
                                    child: CircularProgressIndicator(
                                      color: Color(0xFF00D2B8),
                                    ),
                                  ),
                                )),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        _formatSize(size),
                        style: TextStyle(
                          fontSize: 12,
                          color: bp.textSecondary,
                        ),
                      ),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF00D2B8),
                          foregroundColor: const Color(0xFF07111A),
                        ),
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          widget.connection.downloadPcFiles([path]);
                        },
                        icon: const Icon(Icons.download_rounded, size: 18),
                        label: const Text('Save to Phone'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  IconData _fileIcon(String name, bool isDir) {
    if (isDir) return Icons.folder_rounded;
    final lower = name.toLowerCase();
    if (lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp')) {
      return Icons.image_rounded;
    }
    if (lower.endsWith('.mp4') ||
        lower.endsWith('.mkv') ||
        lower.endsWith('.mov')) {
      return Icons.movie_rounded;
    }
    if (lower.endsWith('.pdf')) return Icons.picture_as_pdf_rounded;
    if (lower.endsWith('.zip') || lower.endsWith('.rar')) {
      return Icons.folder_zip_rounded;
    }
    if (lower.endsWith('.dart') ||
        lower.endsWith('.py') ||
        lower.endsWith('.js') ||
        lower.endsWith('.json')) {
      return Icons.code_rounded;
    }
    return Icons.insert_drive_file_rounded;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.connection,
      builder: (context, _) {
        final transfer = widget.connection.transferState;
        final visible = _entries.where((e) {
          if (_searchQuery.isEmpty) return true;
          final n = (e['name'] ?? '').toString().toLowerCase();
          return n.contains(_searchQuery);
        }).toList();

        final p = MobileGlassPalette.of(context);
        return LiquidGlassScaffold(
          appBar: LiquidGlassAppBar(
            title: 'Remote PC File Browser',
            actions: [
              if (_parentPath.isNotEmpty)
                IconButton(
                  tooltip: 'Up one folder',
                  onPressed: () => _openDirectory(_parentPath),
                  icon: Icon(Icons.arrow_upward_rounded, color: p.textPrimary),
                ),
              IconButton(
                tooltip: 'Refresh',
                onPressed: () => _openDirectory(_currentPath),
                icon: Icon(Icons.refresh_rounded, color: p.textPrimary),
              ),
            ],
          ),
          body: Column(
            children: [
              if (_roots.isNotEmpty)
                SizedBox(
                  height: 44,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    scrollDirection: Axis.horizontal,
                    itemCount: _roots.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (ctx, i) {
                      final root = _roots[i];
                      final rPath = (root['path'] ?? '').toString();
                      final active = _currentPath.toLowerCase() ==
                          rPath.toLowerCase();
                      return ActionChip(
                        backgroundColor: active
                            ? p.primary.withValues(alpha: 0.2)
                            : p.glassFill,
                        side: BorderSide(
                          color: active ? p.primary : p.glassBorder,
                        ),
                        label: Text(
                          (root['name'] ?? '').toString(),
                          style: TextStyle(
                            fontSize: 12,
                            color: active ? p.primary : p.textSecondary,
                          ),
                        ),
                        onPressed: () => _openDirectory(rPath),
                      );
                    },
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_currentPath.isNotEmpty)
                      Text(
                        _currentPath,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: p.textSecondary,
                        ),
                      ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _searchCtrl,
                      style: TextStyle(color: p.textPrimary),
                      onChanged: (v) =>
                          setState(() => _searchQuery = v.trim().toLowerCase()),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'Search files in this folder...',
                        prefixIcon: const Icon(Icons.search_rounded, size: 18),
                        filled: true,
                        fillColor: p.glassFill,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: p.glassBorder),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: p.glassBorder),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (transfer.active)
                LiquidGlassCard(
                  margin: const EdgeInsets.fromLTRB(14, 4, 14, 8),
                  padding: const EdgeInsets.all(12),
                  borderRadius: 14,
                  borderOverride: p.primary.withValues(alpha: 0.45),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${transfer.fileName} • ${transfer.percent}% (${transfer.speedMBps.toStringAsFixed(1)} MB/s)',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      LinearProgressIndicator(
                        value: (transfer.percent / 100.0).clamp(0.0, 1.0),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: _loading
                    ? Center(
                        child: CircularProgressIndicator(color: p.primary),
                      )
                    : _errorMsg.isNotEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    _errorMsg,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: p.textSecondary),
                                  ),
                                  const SizedBox(height: 12),
                                  FilledButton.icon(
                                    onPressed: () => _openDirectory(_currentPath),
                                    icon: const Icon(Icons.refresh_rounded, size: 18),
                                    label: const Text('Retry'),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : visible.isEmpty
                            ? Center(
                                child: Text(
                                  'Folder is empty',
                                  style: TextStyle(color: p.textSecondary),
                                ),
                              )
                            : ListView.separated(
                                padding:
                                    const EdgeInsets.fromLTRB(14, 4, 14, 24),
                                itemCount: visible.length,
                                separatorBuilder: (_, _) =>
                                    const SizedBox(height: 6),
                                itemBuilder: (ctx, idx) {
                                  final item = visible[idx];
                                  final name =
                                      (item['name'] ?? '').toString();
                                  final path =
                                      (item['path'] ?? '').toString();
                                  final isDir = item['is_dir'] == true;
                                  final size =
                                      (item['size'] as num?)?.toInt() ?? 0;
                                  if (!isDir && _thumbs[path] == null) {
                                    _ensureVisibleThumb(item);
                                  }

                                  return LiquidGlassCard(
                                    padding: EdgeInsets.zero,
                                    enableBlur: false,
                                    borderRadius: 14,
                                    child: ListTile(
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                      leading: _thumbs[path] != null
                                          ? ClipRRect(
                                              borderRadius: BorderRadius.circular(8),
                                              child: Image.memory(
                                                _thumbs[path]!,
                                                width: 42,
                                                height: 42,
                                                fit: BoxFit.cover,
                                              ),
                                            )
                                          : Icon(
                                              _fileIcon(name, isDir),
                                              color: isDir
                                                  ? const Color(0xFFF59E0B)
                                                  : p.primary,
                                            ),
                                      title: Text(
                                        name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600,
                                          color: p.textPrimary,
                                        ),
                                      ),
                                      subtitle: Text(
                                        isDir ? 'Folder' : _formatSize(size),
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: p.textSecondary,
                                        ),
                                      ),
                                      trailing: isDir
                                          ? Icon(
                                              Icons.chevron_right_rounded,
                                              color: p.textSecondary,
                                            )
                                          : IconButton(
                                              tooltip: 'Download to Phone',
                                              icon: Icon(
                                                Icons.download_rounded,
                                                color: p.primary,
                                              ),
                                              onPressed: () {
                                                widget.connection
                                                    .downloadPcFiles([path]);
                                              },
                                            ),
                                      onTap: isDir
                                          ? () => _openDirectory(path)
                                          : (_isImageFile(item)
                                              ? () => _showImagePreview(path, name, size)
                                              : () => widget.connection
                                                  .downloadPcFiles([path])),
                                    ),
                                  );
                                },
                              ),
              ),
            ],
          ),
        );
      },
    );
  }
}
