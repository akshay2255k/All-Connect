import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../theme/mobile_glass_theme.dart';

class MobileFeaturePack {
  final String id;
  final String name;
  final String version;
  final String description;
  final String whereToAccessMobile;
  final IconData icon;
  final int catalogSizeBytes;
  final String downloadUrl;
  final String expectedSha256;
  final bool downloaded;
  final int installedSizeBytes;

  const MobileFeaturePack({
    required this.id,
    required this.name,
    required this.version,
    required this.description,
    required this.whereToAccessMobile,
    required this.icon,
    required this.catalogSizeBytes,
    required this.downloadUrl,
    required this.expectedSha256,
    required this.downloaded,
    required this.installedSizeBytes,
  });

  String get sizeLabel {
    final bytes = downloaded && installedSizeBytes > 0
        ? installedSizeBytes
        : catalogSizeBytes;
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  MobileFeaturePack copyWith({
    bool? downloaded,
    int? installedSizeBytes,
  }) {
    return MobileFeaturePack(
      id: id,
      name: name,
      version: version,
      description: description,
      whereToAccessMobile: whereToAccessMobile,
      icon: icon,
      catalogSizeBytes: catalogSizeBytes,
      downloadUrl: downloadUrl,
      expectedSha256: expectedSha256,
      downloaded: downloaded ?? this.downloaded,
      installedSizeBytes: installedSizeBytes ?? this.installedSizeBytes,
    );
  }
}

class MobilePackStore {
  static const _storage = FlutterSecureStorage();
  static const _stateKey = 'additional_packs_state_v1';
  static const _channel = MethodChannel('all_connect/native');
  static final ValueNotifier<int> packStoreTick = ValueNotifier<int>(0);

  static const List<MobileFeaturePack> _catalog = [
    MobileFeaturePack(
      id: 'volume_booster',
      name: 'Volume Booster',
      version: '4.1.0',
      description:
          'Built-in AI Clarity Ultra engine! Boost your phone audio output cleanly up to 500% '
          'with 10-band Dynamic EQ, 4-band adaptive compression, vocal presence, and brickwall anti-clipping.',
      whereToAccessMobile: 'Open Media & Volume → scroll to Self Boost at the bottom',
      icon: Icons.volume_up_rounded,
      catalogSizeBytes: 113519,
      downloadUrl:
          'https://raw.githubusercontent.com/akshay2255k/All-Connect/main/packs/volume_booster/v4.1.0/volume_booster_pack.zip',
      expectedSha256:
          'f21c41a6908c71b4d131375ce159b86687ae698fd719ca8d609b6390c0aa761b',
      downloaded: false,
      installedSizeBytes: 0,
    ),
  ];

  static Future<Directory> _packsRoot() async {
    String basePath;
    try {
      final filesDir =
          await _channel.invokeMethod<String>('getPersistentDataDir');
      if (filesDir != null && filesDir.isNotEmpty) {
        basePath = filesDir;
      } else {
        basePath = Directory.systemTemp.path;
      }
    } catch (_) {
      basePath = Directory.systemTemp.path;
    }
    final root = Directory('$basePath/additional_packs');
    if (!await root.exists()) {
      await root.create(recursive: true);
    }
    return root;
  }

  static Future<int> _dirSize(Directory dir) async {
    if (!await dir.exists()) return 0;
    var total = 0;
    await for (final e in dir.list(recursive: true, followLinks: false)) {
      if (e is File) {
        try {
          total += await e.length();
        } catch (_) {}
      }
    }
    return total;
  }

  static Future<Map<String, dynamic>> _readState() async {
    try {
      final raw = await _storage.read(key: _stateKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
      }
    } catch (_) {}
    return <String, dynamic>{};
  }

  static Future<void> _writeState(Map<String, dynamic> state) async {
    await _storage.write(key: _stateKey, value: jsonEncode(state));
  }

  static Future<List<MobileFeaturePack>> loadPacks() async {
    final root = await _packsRoot();
    final state = await _readState();
    final out = <MobileFeaturePack>[];
    for (final item in _catalog) {
      final packDir = Directory('${root.path}/${item.id}');
      final entry = state[item.id];
      final exists = await packDir.exists();
      final installedVer = (entry is Map ? entry['version']?.toString() : null) ?? '0.0.0';
      // Auto-upgrade guard: prompt 1-tap upgrade when older v1.0.0 pack is installed.
      final downloaded = entry is Map &&
          entry['active'] == true &&
          exists &&
          installedVer == item.version;
      final size = downloaded ? await _dirSize(packDir) : 0;
      out.add(item.copyWith(downloaded: downloaded, installedSizeBytes: size));
    }
    return out;
  }

  static Future<bool> isPackInstalled(String packId) async {
    final packs = await loadPacks();
    return packs.any((p) => p.id == packId && p.downloaded);
  }

  static Future<MobileFeaturePack> installPack(
    MobileFeaturePack pack, {
    void Function(double progress)? onProgress,
  }) async {
    final root = await _packsRoot();
    final packDir = Directory('${root.path}/${pack.id}');
    final tmpZip = File('${root.path}/.${pack.id}.tmp.zip');
    IOSink? sink;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      onProgress?.call(0.05);
      final req = await client.getUrl(Uri.parse(pack.downloadUrl));
      req.headers.set(HttpHeaders.userAgentHeader, 'AllConnect-Android-Packs/1.0');
      final resp = await req.close().timeout(const Duration(seconds: 20));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException('Cloud download failed (HTTP ${resp.statusCode})');
      }
      final expectedTotal =
          resp.contentLength > 0 ? resp.contentLength : pack.catalogSizeBytes;

      if (await tmpZip.exists()) await tmpZip.delete();
      sink = tmpZip.openWrite();
      final hashSink = Sha256().newHashSink();
      var received = 0;

      await for (final chunk in resp.timeout(const Duration(seconds: 25))) {
        sink.add(chunk);
        hashSink.add(chunk);
        received += chunk.length;
        if (expectedTotal > 0) {
          onProgress?.call((received / expectedTotal).clamp(0.05, 0.90));
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      hashSink.close();

      if (received <= 0) {
        throw const FormatException('Downloaded pack archive is empty.');
      }
      final digest = await hashSink.hash();
      final actualSha =
          digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      if (pack.expectedSha256.isNotEmpty &&
          actualSha != pack.expectedSha256.toLowerCase()) {
        throw const FormatException('Pack SHA-256 verification failed.');
      }

      if (await packDir.exists()) {
        await packDir.delete(recursive: true);
      }
      await packDir.create(recursive: true);

      final extracted = await _channel.invokeMethod<bool>('extractZip', {
        'zipPath': tmpZip.path,
        'destDir': packDir.path,
      });
      if (extracted != true) {
        throw const FileSystemException('Failed to extract downloaded pack.');
      }

      onProgress?.call(1.0);
      final state = await _readState();
      state[pack.id] = {
        'active': true,
        'version': pack.version,
        'installed_at': DateTime.now().millisecondsSinceEpoch ~/ 1000,
        'source': 'cloud',
      };
      await _writeState(state);
      final size = await _dirSize(packDir);
      packStoreTick.value++;
      return pack.copyWith(downloaded: true, installedSizeBytes: size);
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await tmpZip.exists()) await tmpZip.delete();
      } catch (_) {}
      client.close(force: true);
    }
  }

  static Future<(MobileFeaturePack, int)> uninstallPack(
    MobileFeaturePack pack,
  ) async {
    if (pack.id == 'volume_booster') {
      try {
        await _channel.invokeMethod<bool>('resetVolumeBooster');
      } catch (_) {}
    }
    final root = await _packsRoot();
    final packDir = Directory('${root.path}/${pack.id}');
    final freed = await _dirSize(packDir);
    if (await packDir.exists()) {
      await packDir.delete(recursive: true);
    }
    final state = await _readState();
    state.remove(pack.id);
    await _writeState(state);
    packStoreTick.value++;
    return (pack.copyWith(downloaded: false, installedSizeBytes: 0), freed);
  }
}

class AdditionalFeaturesScreen extends StatefulWidget {
  const AdditionalFeaturesScreen({super.key});

  @override
  State<AdditionalFeaturesScreen> createState() =>
      _AdditionalFeaturesScreenState();
}

class _AdditionalFeaturesScreenState extends State<AdditionalFeaturesScreen> {
  List<MobileFeaturePack> _packs = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final packs = await MobilePackStore.loadPacks();
    if (!mounted) return;
    setState(() {
      _packs = packs;
      _loading = false;
    });
  }

  Future<void> _openDetail(MobileFeaturePack pack) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _FeaturePackDetailScreen(initialPack: pack),
      ),
    );
    if (mounted) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    final available = _packs.where((item) => !item.downloaded).toList();
    final downloaded = _packs.where((item) => item.downloaded).toList();

    return LiquidGlassScaffold(
      appBar: const LiquidGlassAppBar(title: 'Additional Features'),
      body: _loading
          ? Center(child: CircularProgressIndicator(color: p.primary))
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                _SectionTitle(
                  label: 'Available Features',
                  count: available.length,
                  accent: p.primary,
                ),
                const SizedBox(height: 10),
                if (available.isEmpty)
                  LiquidGlassCard(
                    padding: const EdgeInsets.all(16),
                    borderRadius: 16,
                    child: Text(
                      'All available feature packs are downloaded.',
                      style: TextStyle(fontSize: 12.5, color: p.textSecondary),
                    ),
                  )
                else
                  ...available.map(
                    (pack) => Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _MobilePackTile(
                        pack: pack,
                        onTap: () => _openDetail(pack),
                      ),
                    ),
                  ),
                const SizedBox(height: 20),
                _SectionTitle(
                  label: 'Downloaded Features',
                  count: downloaded.length,
                  accent: p.onlineColor,
                ),
                const SizedBox(height: 10),
                if (downloaded.isEmpty)
                  LiquidGlassCard(
                    padding: const EdgeInsets.all(16),
                    borderRadius: 16,
                    child: Text(
                      'No downloaded feature packs yet. Tap a feature above to inspect and download.',
                      style: TextStyle(fontSize: 12.5, color: p.textSecondary),
                    ),
                  )
                else
                  ...downloaded.map(
                    (pack) => Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _MobilePackTile(
                        pack: pack,
                        onTap: () => _openDetail(pack),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String label;
  final int count;
  final Color accent;

  const _SectionTitle({
    required this.label,
    required this.count,
    required this.accent,
  });

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w800,
            color: p.textPrimary,
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            '$count',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: accent,
            ),
          ),
        ),
      ],
    );
  }
}

class _MobilePackTile extends StatelessWidget {
  final MobileFeaturePack pack;
  final VoidCallback onTap;

  const _MobilePackTile({
    required this.pack,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    final accent = pack.downloaded ? p.onlineColor : p.primary;
    return LiquidGlassCard(
      padding: const EdgeInsets.all(14),
      borderRadius: 16,
      borderOverride: accent.withValues(alpha: pack.downloaded ? 0.45 : 0.30),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(pack.icon, color: accent, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    pack.name,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'v${pack.version} • ${pack.sizeLabel} • ${pack.downloaded ? "Active" : "Available"}',
                    style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: p.textSecondary),
          ],
        ),
      ),
    );
  }
}

class _FeaturePackDetailScreen extends StatefulWidget {
  final MobileFeaturePack initialPack;
  const _FeaturePackDetailScreen({required this.initialPack});

  @override
  State<_FeaturePackDetailScreen> createState() =>
      _FeaturePackDetailScreenState();
}

class _FeaturePackDetailScreenState extends State<_FeaturePackDetailScreen> {
  late MobileFeaturePack _pack;
  bool _busy = false;
  double _progress = 0.0;
  String? _statusMessage;
  bool _statusSuccess = true;

  @override
  void initState() {
    super.initState();
    _pack = widget.initialPack;
  }

  Future<void> _download() async {
    setState(() {
      _busy = true;
      _progress = 0.05;
      _statusMessage = null;
    });
    try {
      final updated = await MobilePackStore.installPack(
        _pack,
        onProgress: (prog) {
          if (mounted) {
            setState(() => _progress = prog);
          }
        },
      );
      if (!mounted) return;
      setState(() {
        _pack = updated;
        _progress = 1.0;
        _busy = false;
        _statusSuccess = true;
        _statusMessage = 'Download Successful!';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _progress = 0.0;
        _statusSuccess = false;
        _statusMessage = 'Download failed: $e';
      });
    }
  }

  Future<void> _uninstall() async {
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    try {
      final (updated, freed) = await MobilePackStore.uninstallPack(_pack);
      if (!mounted) return;
      final freedLabel = freed < 1024
          ? '$freed B'
          : '${(freed / 1024).toStringAsFixed(1)} KB';
      setState(() {
        _pack = updated;
        _progress = 0.0;
        _busy = false;
        _statusSuccess = true;
        _statusMessage = '${_pack.name} uninstalled ($freedLabel freed).';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _statusSuccess = false;
        _statusMessage = 'Uninstall failed: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    final pct = (_progress * 100).round();

    return LiquidGlassScaffold(
      appBar: LiquidGlassAppBar(title: _pack.name),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          LiquidGlassCard(
            padding: const EdgeInsets.all(18),
            borderRadius: 18,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: p.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(_pack.icon, color: p.primary, size: 28),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _pack.name,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: p.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'Version ${_pack.version} • Size ${_pack.sizeLabel}',
                            style: TextStyle(
                              fontSize: 12,
                              color: p.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  _pack.description,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.45,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: p.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: p.primary.withValues(alpha: 0.4)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.place_outlined, size: 16, color: p.primary),
                          const SizedBox(width: 6),
                          Text(
                            'Where to Access',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: p.primary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        _pack.whereToAccessMobile,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_statusMessage != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: (_statusSuccess ? p.onlineColor : p.danger)
                          .withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: (_statusSuccess ? p.onlineColor : p.danger)
                            .withValues(alpha: 0.45),
                      ),
                    ),
                    child: Text(
                      _statusMessage!,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: _statusSuccess ? p.onlineColor : p.danger,
                      ),
                    ),
                  ),
                ],
                if (_busy && !_pack.downloaded) ...[
                  const SizedBox(height: 14),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: _progress,
                      minHeight: 8,
                      color: p.primary,
                      backgroundColor: p.glassBorder,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Downloading... $pct%',
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  ),
                ],
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: _pack.downloaded
                      ? OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: p.danger,
                            side: BorderSide(
                              color: p.danger.withValues(alpha: 0.55),
                            ),
                          ),
                          onPressed: _busy ? null : _uninstall,
                          icon: const Icon(Icons.delete_outline_rounded),
                          label: Text(
                            _busy ? 'Uninstalling...' : 'Uninstall',
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                        )
                      : FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: p.primary,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: _busy ? null : _download,
                          icon: const Icon(Icons.download_rounded),
                          label: Text(
                            _busy ? 'Downloading... $pct%' : 'Download',
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
