import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class AppReleaseInfo {
  final String version;
  final String tagName;
  final String title;
  final String changelog;
  final String publishedAt;
  final String assetName;
  final String downloadUrl;
  final int assetSizeBytes;
  final String checksumUrl;

  const AppReleaseInfo({
    required this.version,
    required this.tagName,
    required this.title,
    required this.changelog,
    required this.publishedAt,
    required this.assetName,
    required this.downloadUrl,
    required this.assetSizeBytes,
    this.checksumUrl = '',
  });

  double get assetSizeMb => assetSizeBytes / (1024.0 * 1024.0);
}

enum UpdateStage {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  downloaded,
  error,
}

class UpdateService extends ChangeNotifier {
  // 1-line edit if repository changes later
  static const String githubOwner = 'akshay2255k';
  static const String githubRepo = 'All-Connect';
  static const String currentVersion = '1.3.9';
  static const int _minApkBytes = 5 * 1024 * 1024;
  static final Set<UpdateService> _instances = <UpdateService>{};
  static final UpdateService instance = UpdateService._internal();

  UpdateService._internal() {
    _instances.add(this);
  }

  factory UpdateService() => instance;

  @override
  void dispose() {
    // Shared singleton is kept alive across screen navigations so background
    // APK downloads never get disposed mid-flight.
    if (identical(this, instance)) return;
    _instances.remove(this);
    super.dispose();
  }

  static void handleNativeInstallResult(bool ok, String message) {
    for (final inst in List<UpdateService>.from(_instances)) {
      inst._onNativeInstallResult(ok, message);
    }
  }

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
      // Remove HTML tags
      var out = line.replaceAll(RegExp(r'<[^>]*>'), '');
      // Convert [label](url) links into readable text
      out = out.replaceAllMapped(
        RegExp(r'\[([^\]]+)\]\(([^)]+)\)'),
        (m) => '${m.group(1)}',
      );
      // Clean Markdown headings (#, ##, ### ...)
      final headingMatch = RegExp(r'^\s{0,3}#{1,6}\s+(.+)$').firstMatch(out);
      if (headingMatch != null) {
        out = headingMatch.group(1)!.trim();
        if (cleanedLines.isNotEmpty && cleanedLines.last.isNotEmpty) {
          cleanedLines.add('');
        }
      } else {
        // Normalize list bullets (- / * / +) to native • bullets
        out = out.replaceFirst(RegExp(r'^(\s{2,})[-*+]\s+'), '  • ');
        out = out.replaceFirst(RegExp(r'^[-*+]\s+'), '• ');
      }
      // Strip bold/italic/code-span markers and stray markdown chars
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

  static const MethodChannel _nativeChannel = MethodChannel('all_connect/native');

  UpdateStage _stage = UpdateStage.idle;
  AppReleaseInfo? _latestRelease;
  String _statusMessage = 'Tap Check for Updates to look for a new release.';
  String _downloadedFilePath = '';
  String _verifiedApkPath = '';
  String _verifiedSha256 = '';
  int _downloadedBytes = 0;
  int _totalBytes = 0;
  double _speedBytesPerSec = 0.0;
  bool _cancelRequested = false;
  bool _isInstalling = false;
  HttpClient? _activeClient;

  UpdateStage get stage => _stage;
  AppReleaseInfo? get latestRelease => _latestRelease;
  String get statusMessage => _statusMessage;
  String get downloadedFilePath => _downloadedFilePath;
  int get downloadedBytes => _downloadedBytes;
  int get totalBytes => _totalBytes;
  double get speedBytesPerSec => _speedBytesPerSec;
  bool get isInstalling => _isInstalling;
  bool get hasUpdateAvailable =>
      _stage == UpdateStage.available ||
      _stage == UpdateStage.downloading ||
      _stage == UpdateStage.downloaded;

  void clearStaleInstallingState() {
    if (_isInstalling) {
      _isInstalling = false;
      notifyListeners();
    }
  }

  void _onNativeInstallResult(bool ok, String message) {
    _isInstalling = false;
    if (message.isNotEmpty) {
      _statusMessage = message;
    } else if (!ok) {
      _statusMessage = 'Installation did not complete. Tap Install Update to retry.';
    }
    notifyListeners();
  }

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

  Future<void> checkForUpdates({bool silent = false}) async {
    if (_stage == UpdateStage.checking || _stage == UpdateStage.downloading) {
      return;
    }
    final wasDownloaded = _stage == UpdateStage.downloaded && _downloadedFilePath.isNotEmpty;
    final prevStatus = _statusMessage;
    _verifiedApkPath = '';
    _verifiedSha256 = '';
    _stage = UpdateStage.checking;
    if (!silent) {
      _statusMessage = 'Checking GitHub Releases for updates...';
    }
    notifyListeners();

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse(latestReleaseEndpoint));
      req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      req.headers.set(HttpHeaders.userAgentHeader, 'AllConnect-Android/$currentVersion');
      final resp = await req.close().timeout(const Duration(seconds: 12));
      final body = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 12));

      if (resp.statusCode == 404) {
        _latestRelease = null;
        _stage = UpdateStage.upToDate;
        _statusMessage =
            'You\'re on the latest version ($currentVersion). No published releases yet.';
        notifyListeners();
        return;
      }

      if (resp.statusCode == 403 || resp.statusCode == 429) {
        _stage = UpdateStage.error;
        _statusMessage =
            'GitHub API rate limit reached. Please try again in a few minutes.';
        notifyListeners();
        return;
      }

      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        _stage = UpdateStage.error;
        _statusMessage = 'Update check failed (HTTP ${resp.statusCode}).';
        notifyListeners();
        return;
      }

      final jsonMap = jsonDecode(body);
      if (jsonMap is! Map) {
        _stage = UpdateStage.error;
        _statusMessage = 'Unexpected release response format.';
        notifyListeners();
        return;
      }

      if (jsonMap['draft'] == true || jsonMap['prerelease'] == true) {
        _latestRelease = null;
        _stage = UpdateStage.upToDate;
        _statusMessage = 'You\'re on the latest stable version ($currentVersion).';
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
      Map? apkAsset;
      String sumsUrl = '';
      for (final a in assets) {
        if (a is Map) {
          final aName = (a['name'] ?? '').toString().trim();
          final lower = aName.toLowerCase();
          if (lower.endsWith('.apk') && apkAsset == null) {
            apkAsset = a;
          } else if (lower == 'sha256sums.txt') {
            sumsUrl = (a['browser_download_url'] ?? '').toString().trim();
          }
        }
      }

      final dlUrl = (apkAsset?['browser_download_url'] ?? '').toString().trim();
      final aName = (apkAsset?['name'] ?? 'AllConnect-update.apk').toString();
      final aSize = (apkAsset?['size'] is num)
          ? (apkAsset!['size'] as num).toInt()
          : 0;

      if (tag.isEmpty || !isRemoteNewer(tag, currentVersion)) {
        _latestRelease = null;
        _stage = UpdateStage.upToDate;
        _statusMessage = 'You\'re on the latest version ($currentVersion).';
        notifyListeners();
        return;
      }

      if (dlUrl.isEmpty) {
        _latestRelease = null;
        _stage = UpdateStage.upToDate;
        _statusMessage =
            'Release $tag found, but no Android APK asset is attached yet.';
        notifyListeners();
        return;
      }

      _latestRelease = AppReleaseInfo(
        version: cleanVer.isNotEmpty ? cleanVer : tag,
        tagName: tag,
        title: name.isNotEmpty ? name : 'All Connect $tag',
        changelog: formatReleaseNotes(notes),
        publishedAt: published,
        assetName: aName,
        downloadUrl: dlUrl,
        assetSizeBytes: aSize,
        checksumUrl: sumsUrl,
      );
      _downloadedFilePath = '';
      _downloadedBytes = 0;
      _totalBytes = aSize;
      _speedBytesPerSec = 0.0;
      _stage = UpdateStage.available;
      _statusMessage = 'Update ${_latestRelease!.version} is ready to download.';
      notifyListeners();
    } on SocketException {
      if (wasDownloaded) {
        _stage = UpdateStage.downloaded;
        _statusMessage = prevStatus;
      } else {
        _stage = UpdateStage.error;
        _statusMessage = 'No internet connection. Connect to Wi-Fi or mobile data and retry.';
      }
      notifyListeners();
    } on TimeoutException {
      if (wasDownloaded) {
        _stage = UpdateStage.downloaded;
        _statusMessage = prevStatus;
      } else {
        _stage = UpdateStage.error;
        _statusMessage = 'Update check timed out. Please retry.';
      }
      notifyListeners();
    } catch (e) {
      if (wasDownloaded) {
        _stage = UpdateStage.downloaded;
        _statusMessage = prevStatus;
      } else {
        _stage = UpdateStage.error;
        _statusMessage = 'Could not check updates: $e';
      }
      notifyListeners();
    } finally {
      client.close(force: true);
    }
  }

  static String? parseExpectedSha256(String sumsBody, String assetName) {
    final clean = sumsBody.replaceFirst('\uFEFF', '').replaceAll('\r\n', '\n');
    final target = assetName.trim().toLowerCase();
    for (final line in clean.split('\n')) {
      final match = RegExp(
        r'^\s*([0-9a-fA-F]{64})\s+\*?(.+?)\s*$',
      ).firstMatch(line);
      if (match == null) continue;
      final filePart = match.group(2)!.trim().split(RegExp(r'[/\\]')).last.toLowerCase();
      if (filePart == target) {
        return match.group(1)!.toLowerCase();
      }
    }
    return null;
  }

  static Future<bool> _hasZipMagicHeader(File file) async {
    final raf = await file.open();
    try {
      final hdr = await raf.read(4);
      return hdr.length == 4 &&
          hdr[0] == 0x50 &&
          hdr[1] == 0x4B &&
          hdr[2] == 0x03 &&
          hdr[3] == 0x04;
    } finally {
      await raf.close();
    }
  }

  static Future<String> _computeFileSha256(File file) async {
    final sink = Sha256().newHashSink();
    await for (final chunk in file.openRead()) {
      sink.add(chunk);
    }
    sink.close();
    final hash = await sink.hash();
    return hash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<String?> _fetchExpectedSha256(AppReleaseInfo release) async {
    if (release.checksumUrl.isEmpty) return null;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse(release.checksumUrl));
      req.headers.set(HttpHeaders.userAgentHeader, 'AllConnect-Android/$currentVersion');
      final resp = await req.close().timeout(const Duration(seconds: 12));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException('Checksum download failed (HTTP ${resp.statusCode})');
      }
      final body = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 12));
      return parseExpectedSha256(body, release.assetName);
    } finally {
      client.close(force: true);
    }
  }

  Future<void> downloadUpdate() async {
    final release = _latestRelease;
    if (release == null || release.downloadUrl.isEmpty) return;
    if (_stage == UpdateStage.downloading || _isInstalling) return;

    _cancelRequested = false;
    _downloadedBytes = 0;
    _totalBytes = release.assetSizeBytes;
    _speedBytesPerSec = 0.0;
    _downloadedFilePath = '';
    _verifiedApkPath = '';
    _verifiedSha256 = '';
    _stage = UpdateStage.downloading;
    _statusMessage = 'Starting download...';
    notifyListeners();

    IOSink? sink;
    File? partFile;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..autoUncompress = false;
    _activeClient = client;

    try {
      final dirPath =
          await _nativeChannel.invokeMethod<String>('getUpdateDownloadDir') ??
              Directory.systemTemp.path;
      final updateDir = Directory(dirPath);
      if (!await updateDir.exists()) {
        await updateDir.create(recursive: true);
      }

      var safeName = release.assetName
          .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')
          .replaceAll('..', '_');
      if (!safeName.toLowerCase().endsWith('.apk')) {
        safeName = '$safeName.apk';
      }
      final outFile = File('${updateDir.path}/$safeName');
      partFile = File('${outFile.path}.part');

      final req = await client.getUrl(Uri.parse(release.downloadUrl));
      req.headers.set(HttpHeaders.userAgentHeader, 'AllConnect-Android/$currentVersion');
      final resp = await req.close().timeout(const Duration(seconds: 20));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException('Download failed (HTTP ${resp.statusCode})');
      }

      // Only clean stale files AFTER confirming the new download succeeded (2xx)
      await for (final entity in updateDir.list(followLinks: false)) {
        if (entity is File && entity.path != outFile.path && entity.path != partFile.path) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }

      if (resp.contentLength > 0) {
        _totalBytes = resp.contentLength;
      }

      final hashSink = Sha256().newHashSink();
      sink = partFile.openWrite();
      var windowBytes = 0;
      var lastSampleTime = DateTime.now();

      await for (final chunk in resp.timeout(const Duration(seconds: 30))) {
        if (_cancelRequested) {
          throw const _DownloadCancelled();
        }
        sink.add(chunk);
        hashSink.add(chunk);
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
      hashSink.close();

      final size = await partFile.length();
      if (size <= _minApkBytes) {
        throw FileSystemException(
          'Downloaded APK is incomplete (${formatMb(size)}). Please retry.',
        );
      }
      if (_totalBytes > 0 && size != _totalBytes) {
        throw FileSystemException(
          'Download truncated ($size of $_totalBytes bytes). Please retry.',
        );
      }
      if (!await _hasZipMagicHeader(partFile)) {
        throw const FormatException(
          'Downloaded file is not a valid APK package. Please retry.',
        );
      }

      if (release.checksumUrl.isNotEmpty) {
        _statusMessage = 'Verifying APK SHA-256 checksum...';
        notifyListeners();
        final expectedSha = await _fetchExpectedSha256(release);
        if (expectedSha == null) {
          throw const FormatException(
            'Could not find APK checksum in SHA256SUMS.txt. Please retry.',
          );
        }
        final digest = await hashSink.hash();
        final actualSha = digest.bytes
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join();
        if (actualSha != expectedSha) {
          throw const FormatException(
            'APK SHA-256 verification failed (corrupted download). Please retry.',
          );
        }
        _verifiedApkPath = outFile.path;
        _verifiedSha256 = actualSha;
      }

      final shaVerified = release.checksumUrl.isNotEmpty && _verifiedSha256.isNotEmpty;
      if (await outFile.exists()) {
        await outFile.delete();
      }
      await partFile.rename(outFile.path);
      partFile = null;

      _downloadedFilePath = outFile.path;
      _totalBytes = size;
      _downloadedBytes = size;
      _stage = UpdateStage.downloaded;
      _statusMessage = shaVerified
          ? 'Download & SHA-256 verified. Ready to install.'
          : 'Download complete (no SHA-256 checksum provided). Ready to install.';
      notifyListeners();
    } on _DownloadCancelled {
      try {
        await sink?.close();
        sink = null;
        if (partFile != null && await partFile.exists()) {
          await partFile.delete();
        }
      } catch (_) {}
      _stage = UpdateStage.available;
      _statusMessage = 'Download cancelled.';
      notifyListeners();
    } catch (e) {
      try {
        await sink?.close();
        sink = null;
        if (partFile != null && await partFile.exists()) {
          await partFile.delete();
        }
      } catch (_) {}
      _stage = UpdateStage.error;
      _statusMessage = 'Download verification failed: $e';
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

  Future<bool> canInstallPackages() async {
    try {
      final ok = await _nativeChannel.invokeMethod<bool>('canInstallPackages');
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> openInstallUnknownAppsSettings() async {
    try {
      await _nativeChannel.invokeMethod<bool>('openInstallUnknownAppsSettings');
    } catch (_) {}
  }

  Future<(bool, String)> installDownloadedUpdate() async {
    if (_downloadedFilePath.isEmpty) {
      return (false, 'Download the update APK first.');
    }
    if (_isInstalling) {
      return (false, 'Installer is already starting...');
    }
    final apkFile = File(_downloadedFilePath);
    if (!await apkFile.exists() ||
        await apkFile.length() <= _minApkBytes ||
        !await _hasZipMagicHeader(apkFile)) {
      _stage = UpdateStage.error;
      _statusMessage = 'Downloaded APK is invalid or missing. Tap Retry Download.';
      notifyListeners();
      return (false, _statusMessage);
    }

    final release = _latestRelease;
    if (release != null &&
        release.checksumUrl.isNotEmpty &&
        (_verifiedApkPath != apkFile.path || _verifiedSha256.isEmpty)) {
      try {
        final expectedSha = await _fetchExpectedSha256(release);
        if (expectedSha == null) {
          _stage = UpdateStage.error;
          _statusMessage = 'Could not verify APK checksum. Tap Retry Download.';
          notifyListeners();
          return (false, _statusMessage);
        }
        final actualSha = await _computeFileSha256(apkFile);
        if (actualSha != expectedSha) {
          _stage = UpdateStage.error;
          _statusMessage = 'APK checksum mismatch. Tap Retry Download.';
          notifyListeners();
          return (false, _statusMessage);
        }
        _verifiedApkPath = apkFile.path;
        _verifiedSha256 = actualSha;
      } catch (e) {
        _stage = UpdateStage.error;
        _statusMessage = 'Checksum verification failed: $e';
        notifyListeners();
        return (false, _statusMessage);
      }
    }

    final allowed = await canInstallPackages();
    if (!allowed) {
      await openInstallUnknownAppsSettings();
      const msg =
          'Allow "Install unknown apps" for All Connect, then tap Install Update again.';
      _statusMessage = msg;
      notifyListeners();
      return (false, msg);
    }

    _isInstalling = true;
    _statusMessage = 'Preparing Android package installer...';
    notifyListeners();
    try {
      final res = await _nativeChannel
          .invokeMethod<dynamic>('installApk', {'filePath': _downloadedFilePath})
          .timeout(const Duration(seconds: 18));
      if (res is Map && res['ok'] == true) {
        final msg = res['message']?.toString() ?? 'Launching Android package installer...';
        _statusMessage = msg;
        return (true, msg);
      }
      final msg = (res is Map ? res['message']?.toString() : null) ??
          'Could not launch package installer';
      _statusMessage = msg;
      return (false, msg);
    } on TimeoutException {
      const msg = 'Package installer timed out. Tap Install Update to retry.';
      _statusMessage = msg;
      return (false, msg);
    } catch (e) {
      final msg = 'Install failed: $e';
      _statusMessage = msg;
      return (false, msg);
    } finally {
      _isInstalling = false;
      notifyListeners();
    }
  }

  Future<bool> openDownloadInBrowser() async {
    final dl = _latestRelease?.downloadUrl.trim() ?? '';
    final url = dl.isNotEmpty
        ? dl
        : 'https://github.com/$githubOwner/$githubRepo/releases/latest';
    try {
      final ok = await _nativeChannel.invokeMethod<bool>(
        'openExternalUrl',
        {'url': url},
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }
}

class _DownloadCancelled implements Exception {
  const _DownloadCancelled();
}
