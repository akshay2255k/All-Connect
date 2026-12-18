import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

class WindowsReleaseInfo {
  final String version;
  final String tagName;
  final String title;
  final String changelog;
  final String publishedAt;
  final String assetName;
  final String downloadUrl;
  final int assetSizeBytes;

  const WindowsReleaseInfo({
    required this.version,
    required this.tagName,
    required this.title,
    required this.changelog,
    required this.publishedAt,
    required this.assetName,
    required this.downloadUrl,
    required this.assetSizeBytes,
  });

  double get assetSizeMb => assetSizeBytes / (1024.0 * 1024.0);
}

enum WindowsUpdateStage {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  downloaded,
  error,
}

class WindowsUpdateService extends ChangeNotifier {
  // 1-line edit if repository changes later
  static const String githubOwner = 'akshay2255k';
  static const String githubRepo = 'All-Connect';
  static const String currentVersion = '1.1.2';

  /// Strips raw Markdown/HTML formatting so release notes look native inside Flutter UI.
  static String formatReleaseNotes(String raw) {
    final normalized = raw.replaceAll('\r\n', '\n').trim();
    if (normalized.isEmpty) {
      return 'Performance and stability improvements.';
    }
    final cleanedLines = <String>[];
    for (var line in normalized.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.startsWith('```')) {
        continue;
      }
      if (RegExp(r'^[-*_]{3,}$').hasMatch(trimmed)) {
        continue;
      }
      var out = line.replaceAll(RegExp(r'<[^>]*>'), '');
      out = out.replaceAllMapped(
        RegExp(r'\[([^\]]+)\]\(([^)]+)\)'),
        (m) => '${m.group(1)}',
      );
      final headingMatch = RegExp(r'^\s{0,3}#{1,6}\s+(.+)$').firstMatch(out);
      if (headingMatch != null) {
        out = headingMatch.group(1)!.trim();
        if (cleanedLines.isNotEmpty && cleanedLines.last.isNotEmpty) {
          cleanedLines.add('');
        }
      } else {
        out = out.replaceFirst(RegExp(r'^(\s{2,})[-*+]\s+'), '  • ');
        out = out.replaceFirst(RegExp(r'^[-*+]\s+'), '• ');
      }
      out = out
          .replaceAll('**', '')
          .replaceAll('__', '')
          .replaceAll('`', '')
          .replaceAll(RegExp(r'(?<!\S)\*(?!\s)'), '')
          .replaceAll('*', '');
      cleanedLines.add(out.trimRight());
    }
    var joined = cleanedLines.join('\n').trim();
    joined = joined.replaceAll(RegExp(r'\n{3,}'), '\n\n');
    return joined.isNotEmpty
        ? joined
        : 'Performance and stability improvements.';
  }

  static String get latestReleaseEndpoint =>
      'https://api.github.com/repos/$githubOwner/$githubRepo/releases/latest';

  WindowsUpdateStage _stage = WindowsUpdateStage.idle;
  WindowsReleaseInfo? _latestRelease;
  String _statusMessage = 'Click Check for Updates to check GitHub Releases.';
  String _downloadedFilePath = '';
  int _downloadedBytes = 0;
  int _totalBytes = 0;
  double _speedBytesPerSec = 0.0;
  bool _cancelRequested = false;
  HttpClient? _activeClient;

  WindowsUpdateStage get stage => _stage;
  WindowsReleaseInfo? get latestRelease => _latestRelease;
  String get statusMessage => _statusMessage;
  String get downloadedFilePath => _downloadedFilePath;
  int get downloadedBytes => _downloadedBytes;
  int get totalBytes => _totalBytes;
  double get speedBytesPerSec => _speedBytesPerSec;
  bool get hasUpdateAvailable =>
      _stage == WindowsUpdateStage.available ||
      _stage == WindowsUpdateStage.downloading ||
      _stage == WindowsUpdateStage.downloaded;

  double get progress {
    if (_totalBytes <= 0) return 0.0;
    return (_downloadedBytes / _totalBytes).clamp(0.0, 1.0);
  }

  static List<int> _parseSemver(String raw) {
    var clean = raw.trim();
    if (clean.startsWith('v') || clean.startsWith('V')) {
      clean = clean.substring(1);
    }
    clean = clean.split('+').first.split('-').first;
    final parts = clean.split('.');
    return List<int>.generate(
      3,
      (i) => i < parts.length ? (int.tryParse(parts[i].trim()) ?? 0) : 0,
    );
  }

  static bool isRemoteNewer(String remoteRaw, String currentRaw) {
    final remote = _parseSemver(remoteRaw);
    final current = _parseSemver(currentRaw);
    for (var i = 0; i < 3; i++) {
      if (remote[i] > current[i]) return true;
      if (remote[i] < current[i]) return false;
    }
    return false;
  }

  static String formatMb(int bytes) {
    final mb = bytes / (1024.0 * 1024.0);
    return '${mb.toStringAsFixed(1)} MB';
  }

  static String formatSpeed(double bytesPerSec) {
    final mbps = bytesPerSec / (1024.0 * 1024.0);
    if (mbps >= 0.1) {
      return '${mbps.toStringAsFixed(1)} MB/s';
    }
    final kbps = bytesPerSec / 1024.0;
    return '${kbps.toStringAsFixed(0)} KB/s';
  }

  Future<void> checkForUpdates() async {
    if (_stage == WindowsUpdateStage.checking ||
        _stage == WindowsUpdateStage.downloading) {
      return;
    }
    _stage = WindowsUpdateStage.checking;
    _statusMessage = 'Checking GitHub Releases for updates...';
    notifyListeners();

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse(latestReleaseEndpoint));
      req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      req.headers.set(HttpHeaders.userAgentHeader, 'AllConnect-Windows/$currentVersion');
      final resp = await req.close().timeout(const Duration(seconds: 12));
      final body = await resp.transform(utf8.decoder).join();

      if (resp.statusCode == 404) {
        _latestRelease = null;
        _stage = WindowsUpdateStage.upToDate;
        _statusMessage =
            'You\'re on the latest version ($currentVersion). No published releases yet.';
        notifyListeners();
        return;
      }

      if (resp.statusCode == 403 || resp.statusCode == 429) {
        _stage = WindowsUpdateStage.error;
        _statusMessage =
            'GitHub API rate limit reached. Please try again in a few minutes.';
        notifyListeners();
        return;
      }

      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        _stage = WindowsUpdateStage.error;
        _statusMessage = 'Update check failed (HTTP ${resp.statusCode}).';
        notifyListeners();
        return;
      }

      final jsonMap = jsonDecode(body);
      if (jsonMap is! Map) {
        _stage = WindowsUpdateStage.error;
        _statusMessage = 'Unexpected release response format.';
        notifyListeners();
        return;
      }

      final tag = (jsonMap['tag_name'] ?? '').toString().trim();
      final cleanVer = tag.startsWith('v') || tag.startsWith('V')
          ? tag.substring(1)
          : tag;
      final name = (jsonMap['name'] ?? tag).toString().trim();
      final notes = (jsonMap['body'] ?? '').toString().trim();
      final published = (jsonMap['published_at'] ?? '').toString().trim();

      final assets = (jsonMap['assets'] is List)
          ? (jsonMap['assets'] as List)
          : const [];
      Map? exeAsset;
      for (final a in assets) {
        if (a is Map) {
          final aName = (a['name'] ?? '').toString().toLowerCase();
          if (aName.endsWith('.exe')) {
            exeAsset = a;
            break;
          }
        }
      }

      final dlUrl = (exeAsset?['browser_download_url'] ?? '').toString().trim();
      final aName = (exeAsset?['name'] ?? 'AllConnect-Setup.exe').toString();
      final aSize = (exeAsset?['size'] is num)
          ? (exeAsset!['size'] as num).toInt()
          : 0;

      if (tag.isEmpty || !isRemoteNewer(tag, currentVersion)) {
        _latestRelease = null;
        _stage = WindowsUpdateStage.upToDate;
        _statusMessage = 'You\'re on the latest version ($currentVersion).';
        notifyListeners();
        return;
      }

      if (dlUrl.isEmpty) {
        _latestRelease = null;
        _stage = WindowsUpdateStage.upToDate;
        _statusMessage =
            'Release $tag found, but no Windows .exe installer asset is attached yet.';
        notifyListeners();
        return;
      }

      _latestRelease = WindowsReleaseInfo(
        version: cleanVer.isNotEmpty ? cleanVer : tag,
        tagName: tag,
        title: name.isNotEmpty ? name : 'All Connect $tag',
        changelog: formatReleaseNotes(notes),
        publishedAt: published,
        assetName: aName,
        downloadUrl: dlUrl,
        assetSizeBytes: aSize,
      );
      _downloadedFilePath = '';
      _downloadedBytes = 0;
      _totalBytes = aSize;
      _speedBytesPerSec = 0.0;
      _stage = WindowsUpdateStage.available;
      _statusMessage = 'Update ${_latestRelease!.version} is ready to download.';
      notifyListeners();
    } on SocketException {
      _stage = WindowsUpdateStage.error;
      _statusMessage = 'No internet connection. Check network and retry.';
      notifyListeners();
    } on TimeoutException {
      _stage = WindowsUpdateStage.error;
      _statusMessage = 'Update check timed out. Please retry.';
      notifyListeners();
    } catch (e) {
      _stage = WindowsUpdateStage.error;
      _statusMessage = 'Could not check updates: $e';
      notifyListeners();
    } finally {
      client.close(force: true);
    }
  }

  Future<void> downloadUpdate() async {
    final release = _latestRelease;
    if (release == null || release.downloadUrl.isEmpty) return;
    if (_stage == WindowsUpdateStage.downloading) return;

    _cancelRequested = false;
    _downloadedBytes = 0;
    _totalBytes = release.assetSizeBytes;
    _speedBytesPerSec = 0.0;
    _downloadedFilePath = '';
    _stage = WindowsUpdateStage.downloading;
    _statusMessage = 'Starting download...';
    notifyListeners();

    IOSink? sink;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    _activeClient = client;

    try {
      final tempBase = Platform.environment['TEMP'] ?? Directory.systemTemp.path;
      final updateDir = Directory('$tempBase${Platform.pathSeparator}AllConnectUpdates');
      if (!await updateDir.exists()) {
        await updateDir.create(recursive: true);
      }

      final safeName = release.assetName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      final outFile = File('${updateDir.path}${Platform.pathSeparator}$safeName');
      if (await outFile.exists()) {
        await outFile.delete();
      }

      final req = await client.getUrl(Uri.parse(release.downloadUrl));
      req.headers.set(HttpHeaders.userAgentHeader, 'AllConnect-Windows/$currentVersion');
      final resp = await req.close().timeout(const Duration(seconds: 20));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException('Download failed (HTTP ${resp.statusCode})');
      }

      if (resp.contentLength > 0) {
        _totalBytes = resp.contentLength;
      }

      sink = outFile.openWrite();
      var windowBytes = 0;
      var lastSampleTime = DateTime.now();

      await for (final chunk in resp) {
        if (_cancelRequested) {
          throw const _WinDownloadCancelled();
        }
        sink.add(chunk);
        _downloadedBytes += chunk.length;
        windowBytes += chunk.length;

        final now = DateTime.now();
        final elapsedMs = now.difference(lastSampleTime).inMilliseconds;
        if (elapsedMs >= 250) {
          _speedBytesPerSec = (windowBytes * 1000.0) / elapsedMs;
          windowBytes = 0;
          lastSampleTime = now;
          _statusMessage = 'Downloading ${release.version}...';
          notifyListeners();
        }
      }

      await sink.flush();
      await sink.close();
      sink = null;

      final size = await outFile.length();
      if (size <= 0) {
        throw const FileSystemException('Downloaded installer is empty');
      }

      _downloadedFilePath = outFile.path;
      _totalBytes = size;
      _downloadedBytes = size;
      _stage = WindowsUpdateStage.downloaded;
      _statusMessage = 'Download complete. Ready to install & restart.';
      notifyListeners();
    } on _WinDownloadCancelled {
      _stage = WindowsUpdateStage.available;
      _statusMessage = 'Download cancelled.';
      notifyListeners();
    } catch (e) {
      _stage = WindowsUpdateStage.error;
      _statusMessage = 'Download interrupted: $e';
      notifyListeners();
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      client.close(force: true);
      if (_activeClient == client) {
        _activeClient = null;
      }
    }
  }

  void cancelDownload() {
    _cancelRequested = true;
    try {
      _activeClient?.close(force: true);
    } catch (_) {}
  }

  Future<String?> installAndRestart() async {
    if (_downloadedFilePath.isEmpty) {
      return 'Download the installer first.';
    }
    final file = File(_downloadedFilePath);
    if (!await file.exists() || await file.length() <= 0) {
      return 'Installer file is missing. Please re-download.';
    }
    try {
      await Process.start(
        _downloadedFilePath,
        const [],
        mode: ProcessStartMode.detached,
        runInShell: true,
      );
      exit(0);
    } catch (e) {
      return 'Could not launch installer: $e';
    }
  }
}

class _WinDownloadCancelled implements Exception {
  const _WinDownloadCancelled();
}
