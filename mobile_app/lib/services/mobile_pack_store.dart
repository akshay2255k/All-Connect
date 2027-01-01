import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

const String kRemoteCatalogUrl =
    'https://raw.githubusercontent.com/akshay2255k/All-Connect/main/packs/catalog.json';

class MobileMountSlots {
  static const String quickControls = 'quick_controls';
  static const String homeCards = 'home_cards';
  static const String settingsSection = 'settings_section';
  static const String toolsSheet = 'tools_sheet';
  static const String floatingTile = 'floating_tile';

  static const Set<String> all = {
    quickControls,
    homeCards,
    settingsSection,
    toolsSheet,
    floatingTile,
  };
}

class MobileMountEntry {
  final String id;
  final String packId;
  final String slot;
  final int order;
  final String type;
  final String nativeWidget;
  final String label;
  final String subtitle;
  final String icon;
  final String accentHex;
  final String animation;
  final Map<String, dynamic> action;
  final Map<String, dynamic> raw;

  const MobileMountEntry({
    required this.id,
    required this.packId,
    required this.slot,
    required this.order,
    required this.type,
    this.nativeWidget = '',
    this.label = '',
    this.subtitle = '',
    this.icon = 'extension',
    this.accentHex = '',
    this.animation = 'none',
    this.action = const {},
    this.raw = const {},
  });

  factory MobileMountEntry.fromMap(Map<dynamic, dynamic> map, {String? fallbackPackId}) {
    final normalized = <String, dynamic>{};
    map.forEach((k, v) => normalized[k.toString()] = v);
    final rawAction = normalized['action'];
    return MobileMountEntry(
      id: (normalized['id'] ?? '').toString(),
      packId: (normalized['pack_id'] ?? fallbackPackId ?? '').toString(),
      slot: (normalized['slot'] ?? '').toString(),
      order: (normalized['order'] as num?)?.toInt() ?? 100,
      type: (normalized['type'] ?? 'card').toString(),
      nativeWidget: (normalized['native_widget'] ?? '').toString(),
      label: (normalized['label'] ?? normalized['title'] ?? '').toString(),
      subtitle: (normalized['subtitle'] ?? '').toString(),
      icon: (normalized['icon'] ?? 'extension').toString(),
      accentHex: (normalized['accent'] ?? normalized['color'] ?? '').toString(),
      animation: (normalized['animation'] ?? 'none').toString(),
      action: rawAction is Map
          ? Map<String, dynamic>.from(rawAction)
          : const <String, dynamic>{},
      raw: normalized,
    );
  }
}

class MobileFeaturePack {
  final String id;
  final String name;
  final String version;
  final String description;
  final String whereToAccessMobile;
  final String iconName;
  final int catalogSizeBytes;
  final String downloadUrl;
  final String expectedSha256;
  final bool downloaded;
  final int installedSizeBytes;
  final bool updateAvailable;
  final List<MobileMountEntry> mobileMounts;

  const MobileFeaturePack({
    required this.id,
    required this.name,
    required this.version,
    required this.description,
    required this.whereToAccessMobile,
    required this.iconName,
    required this.catalogSizeBytes,
    required this.downloadUrl,
    required this.expectedSha256,
    required this.downloaded,
    required this.installedSizeBytes,
    this.updateAvailable = false,
    this.mobileMounts = const [],
  });

  IconData get icon {
    switch (iconName.trim().toLowerCase()) {
      case 'volume_up':
      case 'graphic_eq':
        return Icons.volume_up_rounded;
      case 'bolt':
        return Icons.bolt_rounded;
      case 'auto_awesome':
        return Icons.auto_awesome_rounded;
      case 'tune':
        return Icons.tune_rounded;
      case 'shield':
        return Icons.shield_rounded;
      default:
        return Icons.extension_rounded;
    }
  }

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
    bool? updateAvailable,
    List<MobileMountEntry>? mobileMounts,
  }) {
    return MobileFeaturePack(
      id: id,
      name: name,
      version: version,
      description: description,
      whereToAccessMobile: whereToAccessMobile,
      iconName: iconName,
      catalogSizeBytes: catalogSizeBytes,
      downloadUrl: downloadUrl,
      expectedSha256: expectedSha256,
      downloaded: downloaded ?? this.downloaded,
      installedSizeBytes: installedSizeBytes ?? this.installedSizeBytes,
      updateAvailable: updateAvailable ?? this.updateAvailable,
      mobileMounts: mobileMounts ?? this.mobileMounts,
    );
  }
}

class MobilePackStore {
  static const _storage = FlutterSecureStorage();
  static const _stateKey = 'additional_packs_state_v1';
  static const _channel = MethodChannel('all_connect/native');
  static final ValueNotifier<int> packStoreTick = ValueNotifier<int>(0);
  static final ValueNotifier<int> widgetStateTick = ValueNotifier<int>(0);

  static String _catalogSource = 'fallback';
  static String get catalogSource => _catalogSource;
  static DateTime? _lastCatalogFetch;
  static List<MobileFeaturePack>? _cachedCatalog;
  static final Map<String, dynamic> _widgetValues = {};

  static dynamic readValue(String key, dynamic fallback) =>
      _widgetValues.containsKey(key) ? _widgetValues[key] : fallback;

  static void writeValue(String key, dynamic value) {
    _widgetValues[key] = value;
    widgetStateTick.value++;
  }

  static final List<MobileFeaturePack> _fallbackCatalog = [
    const MobileFeaturePack(
      id: 'volume_booster',
      name: 'Volume Booster',
      version: '4.1.0',
      description:
          'Built-in AI Clarity & Bass engine! Boost your phone audio output cleanly up to 900% '
          'with 10-band Dynamic EQ, 4-band adaptive compression, vocal presence, punchy bass shelf, and brickwall anti-clipping.',
      whereToAccessMobile: 'Open Quick Controls on Home → tap Self Boost',
      iconName: 'volume_up',
      catalogSizeBytes: 113519,
      downloadUrl:
          'https://raw.githubusercontent.com/akshay2255k/All-Connect/main/packs/volume_booster/v4.1.0/volume_booster_pack.zip',
      expectedSha256:
          'f21c41a6908c71b4d131375ce159b86687ae698fd719ca8d609b6390c0aa761b',
      downloaded: false,
      installedSizeBytes: 0,
      mobileMounts: [
        MobileMountEntry(
          id: 'volume_booster_quick_controls',
          packId: 'volume_booster',
          slot: MobileMountSlots.quickControls,
          order: 50,
          type: 'native_widget',
          nativeWidget: 'self_boost_tile',
          label: 'Self Boost',
          subtitle: 'Phone audio boost & AI clarity',
          icon: 'graphic_eq',
          accentHex: '#00D2B8',
          animation: 'glow',
        ),
      ],
    ),
  ];

  static Future<Directory> _packsRoot() async {
    String basePath;
    try {
      final filesDir =
          await _channel.invokeMethod<String>('getPersistentDataDir');
      basePath = (filesDir != null && filesDir.isNotEmpty)
          ? filesDir
          : Directory.systemTemp.path;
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

  static bool _isSafeHttps(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || uri.scheme.toLowerCase() != 'https') return false;
    final host = uri.host.toLowerCase();
    final path = uri.path;
    return (host == 'raw.githubusercontent.com' || host == 'github.com') &&
        path.startsWith('/akshay2255k/All-Connect/');
  }

  static final RegExp _idRe = RegExp(r'^[a-z0-9_]{2,48}$');
  static final RegExp _shaRe = RegExp(r'^[a-f0-9]{64}$');

  static List<MobileFeaturePack> _parseCatalogPayload(dynamic decoded) {
    final rawList = decoded is Map ? decoded['packs'] : decoded;
    if (rawList is! List) return const [];
    final out = <MobileFeaturePack>[];
    final seen = <String>{};
    for (final item in rawList) {
      if (item is! Map) continue;
      final id = (item['id'] ?? '').toString().trim().toLowerCase();
      final name = (item['name'] ?? '').toString().trim();
      final version = (item['version'] ?? '').toString().trim();
      final dlUrl = (item['download_url'] ?? '').toString().trim();
      final sha = (item['sha256'] ?? '').toString().trim().toLowerCase();
      if (!_idRe.hasMatch(id) ||
          seen.contains(id) ||
          name.isEmpty ||
          version.isEmpty ||
          !_isSafeHttps(dlUrl) ||
          (sha.isNotEmpty && !_shaRe.hasMatch(sha))) {
        continue;
      }
      final platsRaw = item['platforms'];
      if (platsRaw is List && platsRaw.isNotEmpty) {
        final plats = platsRaw.map((e) => e.toString().toLowerCase()).toSet();
        if (!plats.contains('android') && !plats.contains('mobile') && !plats.contains('all')) {
          continue;
        }
      }
      final rawMounts = item['mobile_mounts'];
      final mounts = <MobileMountEntry>[];
      if (rawMounts is List) {
        for (final m in rawMounts) {
          if (m is Map) {
            final entry = MobileMountEntry.fromMap(m, fallbackPackId: id);
            if (MobileMountSlots.all.contains(entry.slot)) {
              mounts.add(entry);
            }
          }
        }
      }
      out.add(
        MobileFeaturePack(
          id: id,
          name: name,
          version: version,
          description: (item['description'] ?? '').toString(),
          whereToAccessMobile: (item['where_to_access_mobile'] ?? '').toString(),
          iconName: (item['icon'] ?? 'extension').toString(),
          catalogSizeBytes: ((item['catalog_size_bytes'] ?? item['size_bytes']) as num?)?.toInt() ?? 0,
          downloadUrl: dlUrl,
          expectedSha256: sha,
          downloaded: false,
          installedSizeBytes: 0,
          mobileMounts: mounts,
        ),
      );
      seen.add(id);
    }
    return out;
  }

  static Future<List<MobileFeaturePack>> refreshCatalog({
    bool force = false,
  }) async {
    final now = DateTime.now();
    if (!force &&
        _cachedCatalog != null &&
        _lastCatalogFetch != null &&
        now.difference(_lastCatalogFetch!).inSeconds < 300) {
      return _cachedCatalog!;
    }
    final root = await _packsRoot();
    final cacheFile = File('${root.path}/catalog_cache.json');

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(Uri.parse(kRemoteCatalogUrl));
      req.headers.set(HttpHeaders.userAgentHeader, 'AllConnect-Android-Packs/2.0');
      req.headers.set('Cache-Control', 'no-cache');
      final resp = await req.close().timeout(const Duration(seconds: 8));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final body = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 10));
        final decoded = jsonDecode(body);
        final parsed = _parseCatalogPayload(decoded);
        if (parsed.isNotEmpty) {
          _cachedCatalog = parsed;
          _catalogSource = 'remote';
          _lastCatalogFetch = now;
          try {
            await cacheFile.writeAsString(body);
          } catch (_) {}
          return parsed;
        }
      }
    } catch (_) {
    } finally {
      client.close(force: true);
    }

    try {
      if (await cacheFile.exists()) {
        final raw = await cacheFile.readAsString();
        final parsed = _parseCatalogPayload(jsonDecode(raw));
        if (parsed.isNotEmpty) {
          _cachedCatalog = parsed;
          _catalogSource = 'cache';
          _lastCatalogFetch = now;
          return parsed;
        }
      }
    } catch (_) {}

    _cachedCatalog = List.of(_fallbackCatalog);
    _catalogSource = 'fallback';
    // Do NOT set _lastCatalogFetch on offline fallback so the next load retries remote
    return _cachedCatalog!;
  }

  static Future<List<MobileFeaturePack>> loadPacks({
    bool refreshRemote = false,
  }) async {
    final catalog = await refreshCatalog(force: refreshRemote);
    final root = await _packsRoot();
    final state = await _readState();
    final out = <MobileFeaturePack>[];
    final catalogIds = <String>{};
    for (final item in catalog) {
      catalogIds.add(item.id);
      final packDir = Directory('${root.path}/${item.id}');
      final entry = state[item.id];
      final exists = await packDir.exists();
      final installedVer =
          (entry is Map ? entry['version']?.toString() : null) ?? '0.0.0';
      final isInstalled = entry is Map && entry['active'] == true && exists;
      final downloaded = isInstalled;
      final updateAvail = isInstalled && installedVer != item.version;
      final size = downloaded ? await _dirSize(packDir) : 0;

      // Merge any declarative ui_schema.json inside the installed pack directory.
      final mergedMounts = <MobileMountEntry>[];
      final seenIds = <String>{};
      if (downloaded) {
        final schemaFile = File('${packDir.path}/ui_schema.json');
        if (await schemaFile.exists()) {
          try {
            final raw = jsonDecode(await schemaFile.readAsString());
            final list = raw is Map
                ? (raw['mobile_mounts'] ?? raw['mounts'])
                : (raw is List ? raw : null);
            if (list is List) {
              for (var idx = 0; idx < list.length; idx++) {
                final m = list[idx];
                if (m is Map) {
                  var entryMount =
                      MobileMountEntry.fromMap(m, fallbackPackId: item.id);
                  if (entryMount.id.trim().isEmpty) {
                    entryMount = MobileMountEntry.fromMap(
                      {...Map<dynamic, dynamic>.from(m), 'id': '${item.id}_${entryMount.slot}_$idx'},
                      fallbackPackId: item.id,
                    );
                  }
                  if (MobileMountSlots.all.contains(entryMount.slot) &&
                      seenIds.add(entryMount.id)) {
                    mergedMounts.add(entryMount);
                  }
                }
              }
            }
          } catch (_) {}
        }
      }
      for (final m in item.mobileMounts) {
        if (seenIds.add(m.id)) mergedMounts.add(m);
      }
      mergedMounts.sort((a, b) => a.order.compareTo(b.order));

      out.add(
        item.copyWith(
          downloaded: downloaded,
          installedSizeBytes: size,
          updateAvailable: updateAvail,
          mobileMounts: mergedMounts,
        ),
      );
    }

    // Surface orphaned locally-installed packs removed from remote catalog so users can uninstall cleanly
    for (final kv in state.entries) {
      final pid = kv.key;
      if (catalogIds.contains(pid)) continue;
      final entry = kv.value;
      if (entry is Map && entry['active'] == true) {
        final packDir = Directory('${root.path}/$pid');
        if (await packDir.exists()) {
          final size = await _dirSize(packDir);
          out.add(
            MobileFeaturePack(
              id: pid,
              name: pid,
              version: (entry['version'] ?? '0.0.0').toString(),
              description: 'Locally installed pack (no longer listed in remote catalog).',
              whereToAccessMobile: '',
              iconName: 'extension',
              catalogSizeBytes: size,
              downloadUrl: '',
              expectedSha256: '',
              downloaded: true,
              installedSizeBytes: size,
              updateAvailable: false,
            ),
          );
        }
      }
    }
    return out;
  }

  static Future<List<MobileMountEntry>> getActiveMountsForSlot(
    String slot,
  ) async {
    final packs = await loadPacks();
    final out = <MobileMountEntry>[];
    for (final p in packs) {
      if (!p.downloaded) continue;
      for (final m in p.mobileMounts) {
        if (m.slot == slot) out.add(m);
      }
    }
    out.sort((a, b) => a.order.compareTo(b.order));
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
    if (!_shaRe.hasMatch(pack.expectedSha256.toLowerCase())) {
      throw const FormatException('Pack requires a valid 64-character SHA-256 checksum.');
    }
    if (!_isSafeHttps(pack.downloadUrl)) {
      throw const FormatException('Untrusted pack download URL.');
    }
    final root = await _packsRoot();
    final packDir = Directory('${root.path}/${pack.id}');
    final stageDir = Directory('${root.path}/.${pack.id}.staging');
    final tmpZip = File('${root.path}/.${pack.id}.tmp.zip');
    IOSink? sink;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..autoUncompress = false;
    try {
      onProgress?.call(0.05);
      final req = await client.getUrl(Uri.parse(pack.downloadUrl));
      req.headers.set(HttpHeaders.userAgentHeader, 'AllConnect-Android-Packs/2.0');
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
      if (actualSha != pack.expectedSha256.toLowerCase()) {
        throw const FormatException('Pack SHA-256 verification failed.');
      }

      if (await stageDir.exists()) {
        await stageDir.delete(recursive: true);
      }
      await stageDir.create(recursive: true);

      final extracted = await _channel.invokeMethod<bool>('extractZip', {
        'zipPath': tmpZip.path,
        'destDir': stageDir.path,
      });
      if (extracted != true) {
        throw const FileSystemException('Failed to extract downloaded pack.');
      }

      // Atomic replace: remove old dir only after extraction succeeded cleanly
      final backupDir = Directory('${root.path}/.${pack.id}.old');
      if (await backupDir.exists()) {
        await backupDir.delete(recursive: true);
      }
      if (await packDir.exists()) {
        await packDir.rename(backupDir.path);
      }
      try {
        await stageDir.rename(packDir.path);
      } catch (e) {
        if (await backupDir.exists() && !await packDir.exists()) {
          await backupDir.rename(packDir.path);
        }
        rethrow;
      }
      if (await backupDir.exists()) {
        try {
          await backupDir.delete(recursive: true);
        } catch (_) {}
      }

      onProgress?.call(1.0);
      final state = await _readState();
      state[pack.id] = {
        'active': true,
        'version': pack.version,
        'installed_at': DateTime.now().millisecondsSinceEpoch ~/ 1000,
        'source': 'cloud',
        'sha256_verified': true,
      };
      await _writeState(state);
      final size = await _dirSize(packDir);
      packStoreTick.value++;
      return pack.copyWith(
        downloaded: true,
        installedSizeBytes: size,
        updateAvailable: false,
      );
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await tmpZip.exists()) await tmpZip.delete();
      } catch (_) {}
      try {
        if (await stageDir.exists()) await stageDir.delete(recursive: true);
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
