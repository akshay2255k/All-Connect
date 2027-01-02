import 'dart:async';
import 'dart:convert';
import '../theme/mobile_glass_theme.dart';
import 'dart:io' show CompressionOptions, HttpClient, HttpHeaders, Socket, WebSocket;
import 'package:cryptography/cryptography.dart' show Sha256;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'security_service.dart';
import 'update_service.dart';

typedef JsonMap = Map<String, dynamic>;
typedef PermissionStatusMap = Map<String, dynamic>;

enum ConnectionStatus { offline, connecting, online }

class SyncedNotificationItem {
  final String appName;
  final String packageName;
  final String title;
  final String text;
  final String otp;
  final int ts;
  final bool sentToPc;

  const SyncedNotificationItem({
    required this.appName,
    required this.packageName,
    required this.title,
    required this.text,
    required this.otp,
    required this.ts,
    required this.sentToPc,
  });
}

class TransferProgressState {
  final bool active;
  final String direction;
  final String batchId;
  final String status;
  final String fileName;
  final int currentIndex;
  final int totalFiles;
  final int batchBytesSent;
  final int batchTotalBytes;
  final double speedMBps;
  final double speedMbps;
  final double peakSpeedMBps;
  final double peakSpeedMbps;
  final int elapsedSec;
  final int percent;
  final String mode;
  final String message;

  const TransferProgressState({
    this.active = false,
    this.direction = 'send',
    this.batchId = '',
    this.status = 'idle',
    this.fileName = '',
    this.currentIndex = 0,
    this.totalFiles = 0,
    this.batchBytesSent = 0,
    this.batchTotalBytes = 0,
    this.speedMBps = 0.0,
    this.speedMbps = 0.0,
    this.peakSpeedMBps = 0.0,
    this.peakSpeedMbps = 0.0,
    this.elapsedSec = 0,
    this.percent = 0,
    this.mode = '',
    this.message = '',
  });

  factory TransferProgressState.fromMap(Map<dynamic, dynamic> raw) {
    final mbs = (raw['speedMBps'] as num?)?.toDouble() ?? 0.0;
    final mbps = (raw['speedMbps'] as num?)?.toDouble() ?? (mbs * 8.0);
    final peakMBs = (raw['peakSpeedMBps'] as num?)?.toDouble() ?? mbs;
    final peakMbps =
        (raw['peakSpeedMbps'] as num?)?.toDouble() ?? (peakMBs * 8.0);

    return TransferProgressState(
      active: raw['active'] == true,
      direction: (raw['direction'] as String?) ?? 'send',
      batchId: (raw['batchId'] as String?) ?? '',
      status: (raw['status'] as String?) ?? 'idle',
      fileName: (raw['fileName'] as String?) ?? '',
      currentIndex: (raw['currentIndex'] as num?)?.toInt() ?? 0,
      totalFiles: (raw['totalFiles'] as num?)?.toInt() ?? 0,
      batchBytesSent: (raw['batchBytesSent'] as num?)?.toInt() ?? 0,
      batchTotalBytes: (raw['batchTotalBytes'] as num?)?.toInt() ?? 0,
      speedMBps: mbs,
      speedMbps: mbps,
      peakSpeedMBps: peakMBs,
      peakSpeedMbps: peakMbps,
      elapsedSec: (raw['elapsedSec'] as num?)?.toInt() ?? 0,
      percent: (raw['percent'] as num?)?.toInt() ?? 0,
      mode: (raw['mode'] as String?) ?? '',
      message: (raw['message'] as String?) ?? '',
    );
  }

  TransferProgressState withPeak(double peakMBs, double peakMbps) {
    return TransferProgressState(
      active: active,
      direction: direction,
      batchId: batchId,
      status: status,
      fileName: fileName,
      currentIndex: currentIndex,
      totalFiles: totalFiles,
      batchBytesSent: batchBytesSent,
      batchTotalBytes: batchTotalBytes,
      speedMBps: speedMBps,
      speedMbps: speedMbps,
      peakSpeedMBps: peakMBs,
      peakSpeedMbps: peakMbps,
      elapsedSec: elapsedSec,
      percent: percent,
      mode: mode,
      message: message,
    );
  }
}

class ConnectionService extends ChangeNotifier {
  ConnectionService._internal();
  static final ConnectionService instance = ConnectionService._internal();
  factory ConnectionService() => instance;

  static const int _maxClipboardChars = 200000;
  static const String _defaultFirebaseDbUrl =
      'https://all-connect2255-default-rtdb.asia-southeast1.firebasedatabase.app';
  static const MethodChannel _nativeChannel =
      MethodChannel('all_connect/native');

  final SecurityService _security = SecurityService();
  final FlutterSecureStorage _prefsStorage = const FlutterSecureStorage();
  final StreamController<String> _feedbackController =
      StreamController<String>.broadcast();
  final StreamController<JsonMap> _docCaptureController =
      StreamController<JsonMap>.broadcast();
  final StreamController<String> _presentationKeyController =
      StreamController<String>.broadcast();

  bool _initialized = false;
  bool _appServiceEnabled = true;
  bool _manualDisconnect = false;
  bool _isConnecting = false;
  DateTime? _connectingStartedAt;
  bool _checkingClipboard = false;
  bool _isAppInForeground =
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool _handlingNetworkSwitch = false;
  DateTime? _networkSwitchStartedAt;
  bool _syncingCallsData = false;
  DateTime? _lastContactsSyncAt;
  Map<String, dynamic>? _latestScreenArgs;
  bool _screenSendLoopRunning = false;
  int _screenSlowStreak = 0;
  Uint8List? _latestWebcamBytes;
  int _latestWebcamOrient = 0;
  bool _webcamSendLoopRunning = false;
  int _webcamSlowStreak = 0;
  WebSocket? _mirrorSocket;
  StreamSubscription<dynamic>? _mirrorSub;
  WebSocket? _webcamSocket;
  StreamSubscription<dynamic>? _webcamSub;
  int _webcamStreamOrient = -1;
  DateTime? _webcamCloudCooldownUntil;
  int _webcamInFlight = 0;
  final List<DateTime> _webcamSendTimes = <DateTime>[];
  WebSocket? _phoneScreenSocket;
  StreamSubscription<dynamic>? _phoneScreenSub;
  int _phoneScreenInFlight = 0;
  final List<DateTime> _phoneScreenSendTimes = <DateTime>[];
  int _phoneScreenStreamW = 0;
  int _phoneScreenStreamH = 0;
  bool _pendingRemoteDocScan = false;
  bool _laserSending = false;
  double? _pendingLaserNx;
  double? _pendingLaserNy;
  DateTime? _lastLaserSentAt;
  int _pendingMouseDx = 0;
  int _pendingMouseDy = 0;
  Timer? _mouseCoalesceTimer;
  int _pendingScrollDelta = 0;
  Timer? _scrollCoalesceTimer;
  DateTime? _lastTouchHintAt;

  String? _deviceId;
  PairedPcInfo? _pairedPc;
  Uint8List? _sharedKeyBytes;
  ConnectionStatus _status = ConnectionStatus.offline;
  String _statusMessage = 'Not connected';
  String _connectionMode = 'local';
  Map<String, bool> _toggles = {};
  Map<String, dynamic> _deviceCapabilities = {};
  Map<String, dynamic> get deviceCapabilities =>
      Map<String, dynamic>.unmodifiable(_deviceCapabilities);
  final Map<String, bool> _bgPrefs = {
    'bg_wallpaper_sync': true,
    'bg_persistent_notif': true,
    'bg_battery_unrestricted': true,
    'bg_overlay_copy': true,
    'bg_auto_copy': true,
    'bg_remote_touch': true,
    'bg_notif_otp': true,
    'bg_dnd_control': true,
  };

  Uint8List? _laptopWallpaperBytes;
  int? _laptopBatteryPercent;
  bool _laptopIsCharging = false;
  final Set<int> _laptopFiredChargeThresholds = {};
  final Set<int> _laptopFiredDischargeThresholds = {};
  bool? _laptopLastChargingState;
  bool _laptopBatterySeeded = false;
  int _lastServerLaptopAlertTs = 0;

  // Performance controller & Adaptive AI sync state
  bool _performanceAuto = true;
  String _manualPerformanceMode = 'balanced';
  String _effectivePerformanceMode = 'balanced';
  Map<String, dynamic> _adaptiveAiSummary = {};
  Map<String, dynamic> _phoneAiState = {};
  bool _vlcFullscreenHibernate = false;
  bool _laptopBatteryStandby = false;
  bool _gameModeSuspended = false;
  String _gameModePackage = '';
  String _lastSyncedClipboardText = '';
  Uint8List? _lastSyncedClipboardImageBytes;
  String _lastSyncDirection = '';
  String _lastSentPhoneWallpaperSig = '';
  String _lastSentContactsSha = '';
  String _lastSentCallLogSha = '';

  static Future<String> _sha256Hex(List<int> bytes) async {
    final hash = await Sha256().hash(bytes);
    final sb = StringBuffer();
    for (final b in hash.bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  Completer<List<JsonMap>>? _pcFsRootsCompleter;
  final Map<String, Completer<JsonMap>> _pcFsListCompleters = {};
  final Map<String, Completer<JsonMap>> _pcFsThumbCompleters = {};

  bool _notificationSyncEnabled = true;
  bool _autoCopyOtpEnabled = true;
  final List<SyncedNotificationItem> _recentNotifications = [];

  final ValueNotifier<Uint8List?> pcScreenFrameNotifier =
      ValueNotifier<Uint8List?>(null);
  final ValueNotifier<Offset> presentationLaserNotifier =
      ValueNotifier<Offset>(const Offset(0.5, 0.5));
  bool _pcScreenActive = false;
  int _pcScreenWidth = 1280;
  int _pcScreenHeight = 720;
  String _pcScreenStatusMessage = '';
  bool _phoneCameraActive = false;
  String _phoneCameraLens = 'back';
  bool _phoneCameraTorch = false;
  String _phoneCameraMessage = '';
  bool _vlcCinemaActive = false;
  String _vlcCinemaState = 'stopped';
  String _vlcCinemaTitle = '';
  String _vlcCinemaStreamUrl = '';
  String _vlcCinemaCloudStreamUrl = '';
  List<Map<String, String>> _vlcCinemaSubtitles = const [];
  double _vlcCinemaTimeSec = 0.0;
  double _vlcCinemaDurationSec = 0.0;
  int _vlcCinemaFileSize = 0;
  bool _vlcNeedsRestart = false;
  String _vlcCinemaMediaId = '';
  String _scopedCinemaToken = '';
  String _scopedCinemaMediaId = '';
  String _scopedCinemaBaseUrl = '';
  DateTime? _scopedCinemaExpiresAt;
  bool _unlockEnrolled = false;
  bool _pcLocked = false;
  bool _unlockPortReachable = false;
  bool _probingUnlockPort = false;
  String _activeLanIp = '';
  String _bootUnlockUrl = '';
  bool _bootMode = false;
  int _reconnectAttempts = 0;
  DateTime? _rateLimitedUntil;
  String _activeNetworkTransport = '';
  String? _queuedNetworkTransport;
  int _connectGen = 0;
  Completer<(bool, String)>? _powerAckCompleter;
  HttpClient? _firebaseSseClient;
  StreamSubscription<String>? _firebaseSseSub;
  Timer? _firebaseSseReconnectTimer;
  Timer? _bootPollTimer;
  String _pcBtMac = '';
  String _pcBtName = '';
  bool _pcBtBonded = false;
  Completer<JsonMap>? _unlockEnrollCompleter;
  String? _queuedSharedLink;

  int _transferPort = 8766;
  String _transferKeyB64 = '';
  String _globalWsUrl = '';
  String _firebaseDbUrl = '';
  String _globalHost = '';
  int _globalPort = 8766;
  TransferProgressState _transferState = const TransferProgressState();

  DateTime _lastServerActivity = DateTime.now();
  DateTime? _lastFirebaseFetch;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  Timer? _heartbeatTimer;
  Timer? _clipboardTimer;
  Timer? _reconnectTimer;
  Timer? _localProbeTimer;

  Completer<bool>? _handshakeCompleter;
  PairedPcInfo? _pendingPairedPc;
  Uint8List? _pendingSharedKey;

  Stream<String> get feedbackStream => _feedbackController.stream;
  Stream<JsonMap> get docCaptureStream => _docCaptureController.stream;
  Stream<String> get presentationKeyStream => _presentationKeyController.stream;
  bool get appServiceEnabled => _appServiceEnabled;
  String? get deviceId => _deviceId;
  PairedPcInfo? get pairedPc => _pairedPc;
  ConnectionStatus get status => _status;
  bool get isOnline => _status == ConnectionStatus.online;
  String get statusMessage => _statusMessage;
  String get connectionMode => _connectionMode;
  Map<String, bool> get toggles => Map.unmodifiable(_toggles);

  Uint8List? get laptopWallpaperBytes => _laptopWallpaperBytes;
  int? get batteryPercent => _laptopBatteryPercent;
  bool get isCharging => _laptopIsCharging;
  bool get performanceAuto => _performanceAuto;
  String get manualPerformanceMode => _manualPerformanceMode;
  String get effectivePerformanceMode => _effectivePerformanceMode;
  Map<String, dynamic> get adaptiveAiSummary =>
      Map<String, dynamic>.unmodifiable(_adaptiveAiSummary);
  Map<String, dynamic> get phoneAiState =>
      Map<String, dynamic>.unmodifiable(_phoneAiState);
  bool get vlcFullscreenHibernate => _vlcFullscreenHibernate;
  bool get laptopBatteryStandby => _laptopBatteryStandby;
  bool get gameModeSuspended => _gameModeSuspended;
  String get gameModePackage => _gameModePackage;

  Future<Map<String, dynamic>> refreshPhoneAiState() async {
    try {
      final raw = await _nativeChannel.invokeMethod<dynamic>('getPhoneAiState');
      if (raw is Map) {
        final next = <String, dynamic>{};
        raw.forEach((k, v) => next[k.toString()] = v);
        _phoneAiState = next;
        notifyListeners();
      }
    } catch (_) {}
    return _phoneAiState;
  }

  Future<void> setPhoneAiOption(String key, bool enabled) async {
    try {
      final raw = await _nativeChannel.invokeMethod<dynamic>('setPhoneAiOption', {
        'key': key,
        'enabled': enabled,
      });
      if (raw is Map) {
        final next = <String, dynamic>{};
        raw.forEach((k, v) => next[k.toString()] = v);
        _phoneAiState = next;
        notifyListeners();
        unawaited(_sendPhoneTelemetry());
      }
    } catch (_) {}
  }
  String get pcClipboardText => _lastSyncedClipboardText;
  Uint8List? get pcClipboardImageBytes => _lastSyncedClipboardImageBytes;
  bool getBgPref(String key) => _bgPrefs[key] ?? true;
  String get lastSyncDirection => _lastSyncDirection;

  bool get notificationSyncEnabled => _notificationSyncEnabled;
  bool get autoCopyOtpEnabled => _autoCopyOtpEnabled;
  List<SyncedNotificationItem> get recentNotifications =>
      List.unmodifiable(_recentNotifications);

  String get globalWsUrl => _globalWsUrl;
  String get firebaseDbUrl => _firebaseDbUrl;
  String get globalHost => _globalHost;
  int get globalPort => _globalPort;
  TransferProgressState get transferState => _transferState;
  bool get pcScreenActive => _pcScreenActive;
  int get pcScreenWidth => _pcScreenWidth;
  int get pcScreenHeight => _pcScreenHeight;
  String get pcScreenStatusMessage => _pcScreenStatusMessage;
  bool get phoneCameraActive => _phoneCameraActive;
  String get phoneCameraLens => _phoneCameraLens;
  bool get phoneCameraTorch => _phoneCameraTorch;
  String get phoneCameraMessage => _phoneCameraMessage;
  bool get vlcCinemaActive => _vlcCinemaActive;
  String get vlcCinemaState => _vlcCinemaState;
  String get vlcCinemaTitle => _vlcCinemaTitle;
  String get vlcCinemaStreamUrl => _vlcCinemaStreamUrl;
  String get vlcCinemaCloudStreamUrl => _vlcCinemaCloudStreamUrl;
  String get activeVlcCinemaStreamUrl {
    if (_connectionMode == 'global' && _vlcCinemaCloudStreamUrl.isNotEmpty) {
      return _vlcCinemaCloudStreamUrl;
    }
    return _vlcCinemaStreamUrl.isNotEmpty
        ? _vlcCinemaStreamUrl
        : _vlcCinemaCloudStreamUrl;
  }

  List<Map<String, String>> get vlcCinemaSubtitles =>
      List.unmodifiable(_vlcCinemaSubtitles);
  double get vlcCinemaTimeSec => _vlcCinemaTimeSec;
  double get vlcCinemaDurationSec => _vlcCinemaDurationSec;
  int get vlcCinemaFileSize => _vlcCinemaFileSize;
  bool get vlcNeedsRestart => _vlcNeedsRestart;
  String get vlcCinemaMediaId => _vlcCinemaMediaId;
  bool get unlockEnrolled => _unlockEnrolled;
  bool get pcLocked => _pcLocked;
  bool get unlockPortReachable => _unlockPortReachable;
  String get bootUnlockUrl => _bootUnlockUrl;
  bool get bootMode => _bootMode;
  bool get bootUnlockReady =>
      _pairedPc != null &&
      !isOnline &&
      (_bootMode || _bootUnlockUrl.isNotEmpty || _unlockPortReachable);
  bool get shouldShowHomeUnlockButton =>
      _pairedPc != null &&
      (isOnline ? _pcLocked : (_bootMode || _bootUnlockUrl.isNotEmpty || _unlockPortReachable));
  String get activeHttpBaseUrl {
    if (_connectionMode == 'global' && _globalWsUrl.isNotEmpty) {
      return _httpsBaseFromWsUrl(_globalWsUrl);
    }
    final ip = _activeLanIp.isNotEmpty ? _activeLanIp : (_pairedPc?.ip ?? '');
    final port = _pairedPc?.port ?? 8765;
    if (ip.isEmpty) {
      return _httpsBaseFromWsUrl(_globalWsUrl);
    }
    return 'http://$ip:$port';
  }
  String get pcBtMac => _pcBtMac;
  String get pcBtName => _pcBtName;
  bool get pcBtBonded => _pcBtBonded;

  static const Set<String> _reservedCfHosts = {
    'api.trycloudflare.com',
    'www.trycloudflare.com',
    'dash.trycloudflare.com',
    'status.trycloudflare.com',
    'update.trycloudflare.com',
    'argotunnel.com',
  };

  bool _isValidGlobalWsUrl(String url) {
    final normalized = _normalizeWsUrl(url);
    if (normalized.isEmpty) return false;
    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.host.isEmpty) return false;
    final host = uri.host.toLowerCase();
    if (_reservedCfHosts.contains(host) || host.endsWith('.argotunnel.com')) {
      return false;
    }
    if (host.endsWith('.trycloudflare.com')) {
      final sub = host.substring(0, host.length - '.trycloudflare.com'.length);
      if (sub.isEmpty || sub.contains('.') || !sub.contains('-')) {
        return false;
      }
    }
    return true;
  }

  String _normalizeWsUrl(String raw) {
    var clean = raw.trim();
    if (clean.isEmpty) return '';
    while (clean.endsWith('/')) {
      clean = clean.substring(0, clean.length - 1);
    }
    if (clean.toLowerCase().startsWith('https://')) {
      clean = 'wss://${clean.substring(8)}';
    } else if (clean.toLowerCase().startsWith('http://')) {
      clean = 'ws://${clean.substring(7)}';
    } else if (!clean.toLowerCase().startsWith('wss://') &&
        !clean.toLowerCase().startsWith('ws://')) {
      clean = 'wss://$clean';
    }
    return clean;
  }

  String _normalizeFirebaseUrl(String raw) {
    var clean = raw.trim();
    if (clean.isEmpty) return '';
    while (clean.endsWith('/')) {
      clean = clean.substring(0, clean.length - 1);
    }
    if (!clean.toLowerCase().startsWith('https://') &&
        !clean.toLowerCase().startsWith('http://')) {
      clean = 'https://$clean';
    }
    return clean;
  }

  String _safeFirebaseKey(String raw) {
    return raw.trim().replaceAll(RegExp(r'[.$#\[\]/]'), '_');
  }

  Future<void> _syncNativeMasterState(bool enabled) async {
    try {
      await _nativeChannel.invokeMethod<bool>(
        'setMasterPowerState',
        {'enabled': enabled},
      );
    } catch (_) {}
  }

  Completer<void>? _initCompleter;

  Future<void> init() async {
    // Always wire the native bridge immediately so headless startups never miss ticks.
    _nativeChannel.setMethodCallHandler(_handleNativeCall);
    if (_initialized) {
      await _initCompleter?.future;
      return;
    }
    _initialized = true;
    final initComp = Completer<void>();
    _initCompleter = initComp;
    var transientFailure = false;

    try {
      _deviceId = await _security.getOrCreateDeviceId();
      await _loadTransferPrefs();
      unawaited(refreshDeviceCapabilities());
      await _syncNativeMasterState(_appServiceEnabled);
      try {
        _pairedPc = await _security.loadPairedPc();
      } catch (_) {
        // Early background boot can hit transient Keystore locks — allow retry next tick!
        transientFailure = true;
      }

      if (_pairedPc != null) {
        _sharedKeyBytes = base64Decode(_pairedPc!.sharedKeyB64);
        _activeLanIp = _pairedPc!.ip;
      }

      if (!_appServiceEnabled) {
        _manualDisconnect = true;
        _status = ConnectionStatus.offline;
        _statusMessage = 'Powered OFF (All services stopped)';
        unawaited(_stopKeepAliveService());
        notifyListeners();
        return;
      }

      unawaited(_seedInitialClipboard());
      await _syncLastTransferState();
      await _consumePendingSharedLink();

      if (_pairedPc != null) {
        notifyListeners();
        try {
          final t = await _nativeChannel.invokeMethod<String>(
            'getActiveNetworkTransport',
          );
          if (t != null && t.trim().isNotEmpty) {
            _activeNetworkTransport = t.trim().toLowerCase();
          }
        } catch (_) {}
        unawaited(
          _startKeepAliveService('Connecting to ${_pairedPc!.pcName}...'),
        );
        _startFirebaseDeviceWatch();
        await connectToSavedPc();
      } else {
        notifyListeners();
      }
    } catch (_) {
      transientFailure = true;
    } finally {
      if (transientFailure) {
        _initialized = false;
      }
      if (!initComp.isCompleted) {
        initComp.complete();
      }
    }
  }

  /// When Master Power is OFF, stops all background services and shuts down the app.
  Future<void> setAppServiceEnabled(bool enabled) async {
    if (_appServiceEnabled == enabled) {
      return;
    }
    _appServiceEnabled = enabled;
    try {
      await _prefsStorage.write(
        key: 'app_service_enabled',
        value: enabled.toString(),
      );
    } catch (_) {}

    if (!enabled) {
      _manualDisconnect = true;
      _connectGen++;
      _isConnecting = false;
      _connectingStartedAt = null;
      _reconnectTimer?.cancel();
      _localProbeTimer?.cancel();
      _bootPollTimer?.cancel();
      _stopFirebaseDeviceWatch();
      _statusMessage = 'Shutting down All Connect...';
      _closeSocketOnly(notify: false);
      notifyListeners();

      // Allow brief window for socket close packet to reach PC
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await _syncNativeMasterState(false);
      await _stopKeepAliveService();

      try {
        await _nativeChannel.invokeMethod<bool>('fullShutdownApp');
      } catch (_) {}
    } else {
      _manualDisconnect = false;
      await _syncNativeMasterState(true);
      await _seedInitialClipboard();
      if (_pairedPc != null && _sharedKeyBytes != null) {
        _statusMessage = 'Connecting to ${_pairedPc!.pcName}...';
        notifyListeners();
        _startFirebaseDeviceWatch();
        unawaited(
          _startKeepAliveService('Connecting to ${_pairedPc!.pcName}...'),
        );
        unawaited(connectToSavedPc(userInitiated: true));
      } else {
        _statusMessage = 'Ready to pair';
        notifyListeners();
      }
      _emitFeedback('All Connect turned ON');
    }
  }

  Future<void> requestCompanionPermissions() async {
    try {
      await _nativeChannel.invokeMethod<bool>('requestCompanionPermissions');
    } catch (_) {}
  }

  Future<void> openAllFilesAccessSettings() async {
    try {
      await _nativeChannel.invokeMethod<bool>('openAllFilesAccessSettings');
    } catch (_) {}
  }

  Future<void> openDndSettings() async {
    try {
      await _nativeChannel.invokeMethod<bool>('openDndSettings');
    } catch (_) {}
  }

  Map<String, dynamic> get phoneFeatureVisibility {
    final raw = _deviceCapabilities['phone_feature_visibility'];
    if (raw is Map) {
      return raw.map((k, v) => MapEntry(k.toString(), v));
    }
    return const {};
  }

  bool isPhoneFeatureVisible(String key, {bool fallback = true}) {
    final vis = phoneFeatureVisibility;
    if (!vis.containsKey(key)) return fallback;
    return vis[key] == true;
  }

  bool _capsSemanticallyEqual(Map<String, dynamic> a, Map<String, dynamic> b) {
    if (a.length != b.length) return false;
    try {
      return jsonEncode(a) == jsonEncode(b);
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>> refreshDeviceCapabilities() async {
    try {
      final raw = await _nativeChannel.invokeMethod<dynamic>('getDeviceCapabilities');
      if (raw is Map) {
        final next = <String, dynamic>{};
        raw.forEach((k, v) {
          next[k.toString()] = v;
        });
        final vis = next['phone_feature_visibility'];
        if (vis is Map && vis.containsKey('heavy_glass_blur')) {
          MobileGlassPerf.blurEnabled = vis['heavy_glass_blur'] == true;
        }
        if (!_capsSemanticallyEqual(_deviceCapabilities, next)) {
          _deviceCapabilities = next;
          notifyListeners();
        }
        return _deviceCapabilities;
      }
    } catch (_) {}
    return _deviceCapabilities;
  }

  Future<void> _sendPhoneTelemetry() async {
    if (!isOnline || !_appServiceEnabled) return;
    try {
      final caps = _deviceCapabilities;
      final raw = await _nativeChannel.invokeMethod<dynamic>(
        'getPhoneTelemetry',
      );
      if (raw is Map) {
        final payload = <String, dynamic>{'action': 'phone_telemetry'};
        raw.forEach((key, value) {
          payload[key.toString()] = value;
        });
        if (raw['phone_ai'] is Map) {
          final aiNext = <String, dynamic>{};
          (raw['phone_ai'] as Map).forEach((k, v) => aiNext[k.toString()] = v);
          _phoneAiState = aiNext;
          payload['phone_ai'] = aiNext;
          payload['phone_game_mode'] = aiNext['phone_game_mode'] == true;
        }
        if (caps.isNotEmpty) {
          payload['capabilities'] = caps;
        }
        try {
          final perms = await getPermissionsStatus();
          if (perms.isNotEmpty) {
            payload['permissions'] = perms;
          }
        } catch (_) {}
        await _sendEncrypted(payload);
      }
    } catch (_) {}
  }

  Future<void> syncPhoneWallpaperNow({bool force = true}) async {
    await _sendPhoneWallpaper(force: force);
  }

  Future<void> _sendPhoneWallpaper({bool force = false}) async {
    if (!isOnline ||
        !_appServiceEnabled ||
        _gameModeSuspended ||
        !getBgPref('bg_wallpaper_sync')) {
      return;
    }
    if (!force &&
        (_vlcFullscreenHibernate ||
            _laptopBatteryStandby ||
            _phoneAiState['phone_game_mode'] == true ||
            _phoneAiState['pocket_power_saver_active'] == true)) {
      return;
    }
    try {
      final b64 = await _nativeChannel.invokeMethod<String>(
        'getPhoneWallpaper',
      );
      if (b64 != null && b64.isNotEmpty) {
        final sig = await _sha256Hex(utf8.encode(b64));
        if (force || sig != _lastSentPhoneWallpaperSig) {
          await _sendEncrypted({
            'action': 'phone_wallpaper',
            'image_b64': b64,
            if (force) 'force': true,
          });
          _lastSentPhoneWallpaperSig = sig;
        }
      }
    } catch (_) {}
  }

  Future<void> _sendContactsAndCallLog({bool force = false}) async {
    if (!isOnline ||
        !_appServiceEnabled ||
        _gameModeSuspended ||
        _syncingCallsData) {
      return;
    }
    if (!force && (_vlcFullscreenHibernate || _laptopBatteryStandby)) {
      return;
    }
    _syncingCallsData = true;
    try {
      final rawContacts = await _nativeChannel.invokeMethod<dynamic>(
        'getPhoneContacts',
      );
      if (rawContacts is List) {
        final contacts = <JsonMap>[];
        for (final entry in rawContacts) {
          if (entry is Map) {
            contacts.add({
              'name': (entry['name'] ?? '').toString(),
              'number': (entry['number'] ?? '').toString(),
            });
          }
        }
        final cSha = await _sha256Hex(utf8.encode(jsonEncode(contacts)));
        if (force || cSha != _lastSentContactsSha) {
          await _sendEncrypted({
            'action': 'phone_contacts',
            'items': contacts,
            if (force) 'force': true,
          });
          _lastSentContactsSha = cSha;
        }
      }

      final rawLogs = await _nativeChannel.invokeMethod<dynamic>(
        'getPhoneCallLog',
      );
      if (rawLogs is List) {
        final logs = <JsonMap>[];
        for (final entry in rawLogs) {
          if (entry is Map) {
            logs.add({
              'name': (entry['name'] ?? '').toString(),
              'number': (entry['number'] ?? '').toString(),
              'type': (entry['type'] ?? 'other').toString(),
              'ts': (entry['ts'] is num) ? (entry['ts'] as num).toInt() : 0,
              'duration': (entry['duration'] is num)
                  ? (entry['duration'] as num).toInt()
                  : 0,
            });
          }
        }
        final lSha = await _sha256Hex(utf8.encode(jsonEncode(logs)));
        if (force || lSha != _lastSentCallLogSha) {
          await _sendEncrypted({
            'action': 'phone_call_log',
            'items': logs,
            if (force) 'force': true,
          });
          _lastSentCallLogSha = lSha;
        }
      }
    } catch (_) {
    } finally {
      _syncingCallsData = false;
    }
  }

  Future<void> _handleNotificationReplyFromPc(JsonMap payload) async {
    if (!_appServiceEnabled) return;
    final notifKey = ((payload['notif_key'] as String?) ?? '').trim();
    final replyText = ((payload['reply_text'] as String?) ?? '').trim();
    if (notifKey.isEmpty || replyText.isEmpty) return;

    try {
      final res = await _nativeChannel.invokeMethod<dynamic>(
        'replyToNotification',
        {
          'notifKey': notifKey,
          'replyText': replyText,
        },
      );
      if (res is Map && res['ok'] == true) {
        _emitFeedback('Replied from PC');
      } else if (res is Map && res['message'] is String) {
        _emitFeedback(res['message'] as String);
      }
    } catch (_) {}
  }

  Future<void> _handlePhoneControlFromPc(JsonMap payload) async {
    if (!_appServiceEnabled) return;
    final command = (payload['command'] as String?) ?? '';
    if (command.isEmpty) return;

    if (command == 'set_mirror_quality') {
      final tier = (payload['tier'] ?? 'auto').toString();
      try {
        await _nativeChannel.invokeMethod<dynamic>('setMirrorQuality', {
          'tier': tier,
        });
      } catch (_) {}
      return;
    }

    if (command == 'start_screen_cast') {
      try {
        await _nativeChannel.invokeMethod<bool>('startScreenCast', {
          'pc_name': _pairedPc?.pcName ?? 'Windows PC',
        });
      } catch (_) {}
      return;
    }

    if (command == 'stop_screen_cast') {
      _latestScreenArgs = null;
      unawaited(_closePhoneScreenSocket());
      try {
        await _nativeChannel.invokeMethod<bool>('stopScreenCast');
      } catch (_) {}
      return;
    }

    if (command == 'sync_calls_data') {
      await _sendContactsAndCallLog(force: payload['force'] == true);
      return;
    }

    if (command == 'toggle_wifi' ||
        command == 'toggle_bluetooth' ||
        command == 'toggle_hotspot') {
      final kind = command.substring('toggle_'.length);
      try {
        final raw = await _nativeChannel.invokeMethod<dynamic>(
          'toggleQuickSetting',
          {'kind': kind},
        );
        final res = raw is Map ? Map<String, dynamic>.from(raw) : const {};
        final ok = res['ok'] == true;
        final msg = (res['message'] as String?) ??
            (ok ? 'Toggled $kind' : 'Could not toggle $kind');
        await _sendEncrypted({
          'action': 'control_ack',
          'ok': ok,
          'silent': false,
          'message': msg,
        });
        unawaited(_sendPhoneTelemetry());
        Future<void>.delayed(const Duration(milliseconds: 1200), () {
          if (isOnline && _appServiceEnabled) {
            unawaited(_sendPhoneTelemetry());
          }
        });
      } catch (e) {
        await _sendEncrypted({
          'action': 'control_ack',
          'ok': false,
          'silent': false,
          'message': 'Toggle $kind failed: $e',
        });
      }
      return;
    }

    try {
      final args = <String, dynamic>{'command': command};
      for (final k in const ['enabled', 'muted', 'ring', 'number', 'to_pc']) {
        if (payload.containsKey(k)) {
          args[k] = payload[k];
        }
      }
      final res = await _nativeChannel.invokeMethod<dynamic>(
        'executePhoneControl',
        args,
      );
      if (res is Map && res['ok'] == false) {
        final msg = res['message'] as String?;
        if (msg != null && msg.isNotEmpty) {
          _emitFeedback(msg);
        }
      }
    } catch (_) {}

    await _sendPhoneTelemetry();
    if (command == 'place_call' || command == 'end_call') {
      Future<void>.delayed(const Duration(seconds: 3), () {
        unawaited(_sendContactsAndCallLog());
      });
    }
  }

  Future<void> _sendCallStateUpdate(JsonMap state) async {
    if (!_appServiceEnabled || !isOnline) return;
    await _sendEncrypted({
      'action': 'call_state_update',
      'state': (state['state'] ?? 'idle').toString(),
      'direction': (state['direction'] ?? 'incoming').toString(),
      'phase': (state['phase'] ?? 'idle').toString(),
      'number': (state['number'] ?? '').toString(),
      'name': (state['name'] ?? '').toString(),
      'audio_on_pc': state['audio_on_pc'] == true,
      'muted': state['muted'] == true,
      'speaker_on': state['speaker_on'] == true,
      'mute_supported': state['mute_supported'] != false,
      'speaker_supported': state['speaker_supported'] != false,
      'ts': (state['ts'] is num)
          ? (state['ts'] as num).toInt()
          : (DateTime.now().millisecondsSinceEpoch ~/ 1000),
    });
  }

  Future<void> _handleCallControlFromPc(JsonMap payload) async {
    if (!_appServiceEnabled) return;
    final cmd = (payload['cmd'] ?? '').toString().trim().toLowerCase();
    if (cmd.isEmpty) return;

    try {
      dynamic res;
      if (cmd == 'answer_on_pc') {
        res = await _nativeChannel.invokeMethod<dynamic>('answerCallOnPc');
      } else if (cmd == 'decline' || cmd == 'end_call') {
        res = await _nativeChannel.invokeMethod<dynamic>('declineCall');
      } else if (cmd == 'transfer_to_phone') {
        res = await _nativeChannel.invokeMethod<dynamic>(
          'setCallAudioRoute',
          {'toPc': false},
        );
      } else if (cmd == 'switch_to_pc') {
        res = await _nativeChannel.invokeMethod<dynamic>(
          'setCallAudioRoute',
          {'toPc': true},
        );
      } else if (cmd == 'set_mute') {
        res = await _nativeChannel.invokeMethod<dynamic>(
          'setCallMute',
          {'muted': payload['muted'] == true},
        );
      } else if (cmd == 'set_speaker') {
        res = await _nativeChannel.invokeMethod<dynamic>(
          'setCallSpeaker',
          {'speakerOn': payload['speaker_on'] == true},
        );
      }
      if (res is Map && res['ok'] == false) {
        final msg = res['message']?.toString() ?? '';
        if (msg.isNotEmpty) {
          _emitFeedback(msg);
          unawaited(_sendEncrypted({'action': 'control_ack', 'ok': false, 'message': msg}));
        }
      }
      if (cmd != 'answer_on_pc') {
        final latestState =
            await _nativeChannel.invokeMethod<dynamic>('getCallState');
        if (latestState is Map) {
          await _sendCallStateUpdate(Map<String, dynamic>.from(latestState));
        }
      }
    } catch (_) {}

    await _sendPhoneTelemetry();
    if (cmd == 'decline' || cmd == 'end_call') {
      Future<void>.delayed(const Duration(seconds: 3), () {
        unawaited(_sendContactsAndCallLog());
      });
    }
  }

  Future<void> _handleRemoteScreenInputFromPc(JsonMap payload) async {
    if (!_appServiceEnabled) return;
    try {
      final args = <String, dynamic>{};
      for (final k in const [
        'cmd',
        'x',
        'y',
        'x1',
        'y1',
        'x2',
        'y2',
        'ms',
        'key',
        'text',
      ]) {
        if (payload.containsKey(k)) {
          args[k] = payload[k];
        }
      }
      final ok = await _nativeChannel.invokeMethod<bool>(
        'handleRemoteScreenInput',
        args,
      );
      if (ok != true) {
        final now = DateTime.now();
        if (_lastTouchHintAt == null ||
            now.difference(_lastTouchHintAt!).inSeconds >= 8) {
          _lastTouchHintAt = now;
          final remoteState = _deviceCapabilities['accessibility_remote_state']?.toString();
          final hint = remoteState == 'not_working'
              ? 'All Connect Remote Control is stuck in Android Accessibility — toggle it OFF then ON again.'
              : 'Enable "All Connect Remote Control" in Phone Accessibility Settings for PC touch & nav';
          _emitFeedback(hint);
          if (isOnline) {
            unawaited(
              _sendEncrypted({
                'action': 'screen_cast_status',
                'active': true,
                'w': _phoneScreenStreamW,
                'h': _phoneScreenStreamH,
                'message': hint,
              }),
            );
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _loadTransferPrefs() async {
    try {
      final appEnabledPref =
          await _prefsStorage.read(key: 'app_service_enabled');
      _appServiceEnabled = appEnabledPref != 'false';

      final rawSavedGlobal = _normalizeWsUrl(
        (await _prefsStorage.read(key: 'global_ws_url')) ?? '',
      );
      if (rawSavedGlobal.isNotEmpty && _isValidGlobalWsUrl(rawSavedGlobal)) {
        _globalWsUrl = rawSavedGlobal;
      } else {
        _globalWsUrl = '';
        if (rawSavedGlobal.isNotEmpty) {
          await _prefsStorage.delete(key: 'global_ws_url');
        }
      }
      _bootUnlockUrl = _normalizeHttpBaseUrl(
        (await _prefsStorage.read(key: 'boot_unlock_url')) ?? '',
      );
      final savedFb = (await _prefsStorage.read(key: 'firebase_db_url')) ?? '';
      _firebaseDbUrl = _normalizeFirebaseUrl(
        savedFb.isNotEmpty ? savedFb : _defaultFirebaseDbUrl,
      );
      _globalHost = (await _prefsStorage.read(key: 'global_host')) ?? '';
      final gp = await _prefsStorage.read(key: 'global_port');
      _globalPort = int.tryParse(gp ?? '8766') ?? 8766;
      _transferKeyB64 = (await _prefsStorage.read(key: 'transfer_key')) ?? '';
      final tp = await _prefsStorage.read(key: 'transfer_port');
      _transferPort = int.tryParse(tp ?? '8766') ?? 8766;

      final notifPref =
          await _prefsStorage.read(key: 'notification_sync_enabled');
      _notificationSyncEnabled = notifPref != 'false';
      final otpPref = await _prefsStorage.read(key: 'auto_copy_otp_enabled');
      _autoCopyOtpEnabled = otpPref != 'false';
      final enrolledPref =
          await _prefsStorage.read(key: 'biometric_unlock_enrolled');
      _unlockEnrolled = enrolledPref == 'true';

      final perfAutoPref = await _prefsStorage.read(key: 'performance_auto');
      _performanceAuto = perfAutoPref != 'false';
      final perfModePref =
          ((await _prefsStorage.read(key: 'performance_mode')) ?? 'balanced')
              .trim()
              .toLowerCase();
      if (perfModePref == 'quiet' ||
          perfModePref == 'balanced' ||
          perfModePref == 'performance') {
        _manualPerformanceMode = perfModePref;
      }
      _effectivePerformanceMode =
          _performanceAuto ? 'balanced' : _manualPerformanceMode;

      final savedTogglesRaw = await _prefsStorage.read(key: 'cached_toggles');
      if (savedTogglesRaw != null && savedTogglesRaw.isNotEmpty) {
        final decoded = jsonDecode(savedTogglesRaw);
        if (decoded is Map) {
          final restored = <String, bool>{};
          decoded.forEach((k, v) {
            restored[k.toString()] = v == true;
          });
          _toggles = restored;
        }
      }

      try {
        final nativeBg = await _nativeChannel.invokeMethod<dynamic>('getBgPrefs');
        if (nativeBg is Map) {
          nativeBg.forEach((k, v) {
            _bgPrefs[k.toString()] = v == true;
          });
        }
      } catch (_) {}

      for (final k in _bgPrefs.keys.toList()) {
        final saved = await _prefsStorage.read(key: 'pref_$k');
        if (saved != null) {
          final val = saved != 'false';
          _bgPrefs[k] = val;
          try {
            await _nativeChannel.invokeMethod<bool>(
              'setBgPref',
              {'key': k, 'enabled': val},
            );
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  Future<void> setBgPref(String key, bool enabled) async {
    _bgPrefs[key] = enabled;
    notifyListeners();
    try {
      await _prefsStorage.write(key: 'pref_$key', value: enabled.toString());
    } catch (_) {}
    try {
      await _nativeChannel.invokeMethod<bool>(
        'setBgPref',
        {'key': key, 'enabled': enabled},
      );
    } catch (_) {}
    if (key == 'bg_wallpaper_sync' && enabled && isOnline && _appServiceEnabled) {
      unawaited(_sendPhoneWallpaper(force: true));
    }
  }

  Future<void> setNotificationSyncEnabled(bool enabled) async {
    _notificationSyncEnabled = enabled;
    await _prefsStorage.write(
      key: 'notification_sync_enabled',
      value: enabled.toString(),
    );
    notifyListeners();
  }

  Future<void> setAutoCopyOtpEnabled(bool enabled) async {
    _autoCopyOtpEnabled = enabled;
    await _prefsStorage.write(
      key: 'auto_copy_otp_enabled',
      value: enabled.toString(),
    );
    notifyListeners();
  }

  Future<void> openNotificationListenerSettings() async {
    try {
      await _nativeChannel.invokeMethod<bool>(
        'openNotificationListenerSettings',
      );
    } catch (_) {}
  }

  Future<Map<String, dynamic>> disableAllConnectAccessibility() async {
    try {
      final res = await _nativeChannel.invokeMethod<dynamic>('disableAllConnectAccessibility');
      if (res is Map) {
        return Map<String, dynamic>.from(res);
      }
    } catch (_) {}
    return <String, dynamic>{'ok': false, 'remaining': 2};
  }

  Future<Map<String, dynamic>> getPermissionsStatus() async {
    try {
      final res = await _nativeChannel.invokeMethod<dynamic>('getPermissionsStatus');
      if (res is Map) {
        return Map<String, dynamic>.from(res);
      }
    } catch (_) {}
    return <String, dynamic>{};
  }

  Future<void> openPermissionSetting(String methodName) async {
    try {
      await _nativeChannel.invokeMethod<dynamic>(methodName);
    } catch (_) {}
  }

  Future<bool> openExternalUrl(String url) async {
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

  Future<(bool, String)> pairPcBluetooth() async {
    try {
      final res = await _nativeChannel.invokeMethod<dynamic>(
        'pairPcBluetooth',
        {'mac': _pcBtMac, 'name': _pcBtName},
      );
      if (res is Map) {
        final ok = res['ok'] == true;
        final bonded = res['bonded'] == true;
        final msg = (res['message'] ?? '').toString();
        if (bonded && !_pcBtBonded) {
          _pcBtBonded = true;
          notifyListeners();
        }
        return (ok, msg.isNotEmpty ? msg : 'Bluetooth pairing started');
      }
    } catch (e) {
      return (false, 'Bluetooth error: $e');
    }
    return (false, 'Could not start Bluetooth pairing');
  }

  Future<void> _applyPcBluetoothFromHandshake(JsonMap payload) async {
    final mac = (payload['pc_bt_mac'] ?? '').toString().trim();
    final name = (payload['pc_bt_name'] ?? '').toString().trim();
    if (mac.isEmpty && name.isEmpty) return;
    _pcBtMac = mac;
    _pcBtName = name;
    try {
      final bonded = await _nativeChannel.invokeMethod<bool>(
        'savePcBluetoothInfo',
        {'mac': mac, 'name': name},
      );
      _pcBtBonded = bonded == true;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _probeUnlockPort8769() async {
    if (_probingUnlockPort) return;
    final pc = _pairedPc;
    if (pc == null || isOnline) {
      if (_unlockPortReachable) {
        _unlockPortReachable = false;
        notifyListeners();
      }
      return;
    }
    final ips = _candidateLanIps(pc);
    if (ips.isEmpty) return;
    _probingUnlockPort = true;
    var reachable = false;
    var mainPortAliveIp = '';
    try {
      for (final ip in ips.take(4)) {
        final ok = await _probeHttpHealthUrl('http://$ip:8769/health');
        if (ok) {
          reachable = true;
          final mainOk = await _probeHttpHealthUrl(
            'http://$ip:${pc.port}/health',
            expectedPcId: pc.pcId,
            timeout: const Duration(milliseconds: 900),
          );
          if (mainOk) {
            mainPortAliveIp = ip;
          }
          break;
        }
      }
    } finally {
      _probingUnlockPort = false;
    }
    if (mainPortAliveIp.isNotEmpty &&
        !isOnline &&
        _appServiceEnabled &&
        !_manualDisconnect) {
      _activeLanIp = mainPortAliveIp;
      _bootMode = false;
      unawaited(connectToSavedPc(supersede: true));
    }
    if (reachable != _unlockPortReachable) {
      _unlockPortReachable = reachable;
      notifyListeners();
    }
  }

  Future<void> sendTestOtpNotification() async {
    if (!_appServiceEnabled) {
      _emitFeedback('Turn ON All Connect in Settings first');
      return;
    }
    if (!isOnline) {
      _emitFeedback('Connect to your laptop first');
      return;
    }
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    const testOtp = '482916';
    await _handleIncomingPhoneNotification({
      'appName': 'All Connect Test',
      'packageName': 'com.appu.allconnect.test',
      'title': 'Bank Security Alert',
      'text': 'Your verification OTP is $testOtp. Valid for 5 minutes.',
      'otp': testOtp,
      'ts': nowSec,
    }, forceSend: true);
    _emitFeedback('Test OTP $testOtp sent to laptop!');
  }

  void clearRecentNotifications() {
    _recentNotifications.clear();
    notifyListeners();
  }

  Future<void> _handleIncomingPhoneNotification(
    Map<dynamic, dynamic> raw, {
    bool forceSend = false,
  }) async {
    if (!_appServiceEnabled ||
        _gameModeSuspended ||
        !getBgPref('bg_notif_otp')) {
      return;
    }
    if (!forceSend &&
        (!_notificationSyncEnabled || _toggles['notifications_sync'] == false)) {
      return;
    }

    final appName = ((raw['appName'] as String?) ?? 'Phone').trim();
    final packageName = ((raw['packageName'] as String?) ?? '').trim();
    final notifKey = ((raw['notifKey'] as String?) ?? '').trim();
    final canReply = raw['canReply'] == true && notifKey.isNotEmpty;
    final title = ((raw['title'] as String?) ?? '').trim();
    final text = ((raw['text'] as String?) ?? '').trim();
    final otp = ((raw['otp'] as String?) ?? '').trim();
    final iconB64 = ((raw['iconB64'] as String?) ?? '').trim();
    final ts = (raw['ts'] as num?)?.toInt() ??
        (DateTime.now().millisecondsSinceEpoch ~/ 1000);

    if (title.isEmpty && text.isEmpty) {
      return;
    }

    final canSend = isOnline;
    if (canSend) {
      final msg = <String, dynamic>{
        'action': 'phone_notification',
        'app_name': appName,
        'package_name': packageName,
        'notif_key': notifKey,
        'can_reply': canReply,
        'title': title,
        'text': text,
        'otp': otp,
        'auto_copy_otp': _autoCopyOtpEnabled,
        'ts': ts,
      };
      if (iconB64.isNotEmpty) {
        msg['icon_b64'] = iconB64;
      }
      await _sendEncrypted(msg);
    }

    _recentNotifications.insert(
      0,
      SyncedNotificationItem(
        appName: appName,
        packageName: packageName,
        title: title,
        text: text,
        otp: otp,
        ts: ts,
        sentToPc: canSend,
      ),
    );
    if (_recentNotifications.length > 30) {
      _recentNotifications.removeLast();
    }
    notifyListeners();
  }

  Future<void> _syncLastTransferState() async {
    try {
      final raw = await _nativeChannel.invokeMethod<dynamic>(
        'getLastTransferState',
      );
      if (raw is Map) {
        _transferState = TransferProgressState.fromMap(raw);
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> setGlobalWsUrl(String rawUrl) async {
    final normalized = _normalizeWsUrl(rawUrl);
    _globalWsUrl =
        normalized.isNotEmpty && _isValidGlobalWsUrl(normalized) ? normalized : '';
    await _prefsStorage.write(key: 'global_ws_url', value: _globalWsUrl);
    await _syncNativeTransferConfig();
    notifyListeners();

    if (_appServiceEnabled &&
        _pairedPc != null &&
        !isOnline &&
        _globalWsUrl.isNotEmpty) {
      unawaited(connectToSavedPc(userInitiated: true));
    }
  }

  Future<void> setGlobalTransferEndpoint(String host, int port) async {
    _globalHost = host.trim();
    _globalPort = port > 0 && port <= 65535 ? port : 8766;
    await _prefsStorage.write(key: 'global_host', value: _globalHost);
    await _prefsStorage.write(
      key: 'global_port',
      value: _globalPort.toString(),
    );
    await _syncNativeTransferConfig();
    notifyListeners();
  }

  Future<void> _applyGlobalUrl(Object? raw) async {
    if (raw is String && raw.trim().isNotEmpty) {
      final normalized = _normalizeWsUrl(raw);
      if (normalized.isNotEmpty &&
          _isValidGlobalWsUrl(normalized) &&
          normalized != _globalWsUrl) {
        _globalWsUrl = normalized;
        await _prefsStorage.write(key: 'global_ws_url', value: _globalWsUrl);
        await _syncNativeTransferConfig();
        notifyListeners();
      }
    }
  }

  String _httpsBaseFromWsUrl(String rawWs) {
    final clean = _normalizeWsUrl(rawWs);
    if (clean.isEmpty) return '';
    if (clean.startsWith('wss://')) return 'https://${clean.substring(6)}';
    if (clean.startsWith('ws://')) return 'http://${clean.substring(5)}';
    if (clean.startsWith('https://') || clean.startsWith('http://')) {
      return clean;
    }
    return '';
  }

  String _normalizeHttpBaseUrl(String raw) {
    var clean = raw.trim();
    while (clean.endsWith('/')) {
      clean = clean.substring(0, clean.length - 1);
    }
    if (clean.isEmpty) return '';
    if (clean.toLowerCase().startsWith('wss://')) {
      return 'https://${clean.substring(6)}';
    }
    if (clean.toLowerCase().startsWith('ws://')) {
      return 'http://${clean.substring(5)}';
    }
    if (!clean.toLowerCase().startsWith('https://') &&
        !clean.toLowerCase().startsWith('http://')) {
      return 'https://$clean';
    }
    return clean;
  }

  String _wsWithPath(String rawWsUrl, String suffixPath) {
    final norm = _normalizeWsUrl(rawWsUrl);
    if (norm.isEmpty) return '';
    final cleanSuffix =
        suffixPath.startsWith('/') ? suffixPath : '/$suffixPath';
    if (norm.endsWith(cleanSuffix)) return norm;
    return '$norm$cleanSuffix';
  }

  List<String> _candidateLanIps(PairedPcInfo pc) {
    final out = <String>[];
    void addIp(String ip) {
      final t = ip.trim();
      if (t.isNotEmpty && !out.contains(t)) {
        out.add(t);
      }
    }

    addIp(_activeLanIp);
    addIp(pc.ip);
    for (final ip in pc.localIps) {
      addIp(ip);
    }
    return out;
  }

  Future<bool> _probeHttpHealthUrl(
    String urlStr, {
    String? expectedPcId,
    Duration timeout = const Duration(milliseconds: 1200),
    List<HttpClient>? activeClients,
  }) async {
    HttpClient? client;
    try {
      client = HttpClient()..connectionTimeout = timeout;
      activeClients?.add(client);
      final req = await client.getUrl(Uri.parse(urlStr)).timeout(timeout);
      final resp = await req.close().timeout(timeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return false;
      }
      final body = await resp.transform(utf8.decoder).join().timeout(timeout);
      final decoded = jsonDecode(body);
      if (decoded is! Map || decoded['ok'] != true) {
        return false;
      }
      final remotePcId = (decoded['pc_id'] ?? '').toString().trim();
      if (expectedPcId != null &&
          expectedPcId.isNotEmpty &&
          remotePcId.isNotEmpty &&
          remotePcId != expectedPcId) {
        return false;
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      if (client != null) {
        activeClients?.remove(client);
        client.close(force: true);
      }
    }
  }

  Future<String?> _raceLocalHealth(
    PairedPcInfo pc, {
    Duration timeout = const Duration(milliseconds: 1500),
  }) async {
    final candidates = _candidateLanIps(pc);
    if (candidates.isEmpty) return null;
    final completer = Completer<String?>();
    final activeClients = <HttpClient>[];
    var remaining = candidates.length;

    void closeLosingProbes() {
      for (final c in List<HttpClient>.from(activeClients)) {
        try {
          c.close(force: true);
        } catch (_) {}
      }
      activeClients.clear();
    }

    for (final ip in candidates) {
      unawaited(
        _probeHttpHealthUrl(
          'http://$ip:${pc.port}/health',
          expectedPcId: pc.pcId,
          timeout: timeout,
          activeClients: activeClients,
        ).then((ok) {
          if (ok && !completer.isCompleted) {
            completer.complete(ip);
            closeLosingProbes();
          } else {
            remaining--;
            if (remaining <= 0 && !completer.isCompleted) {
              completer.complete(null);
            }
          }
        }),
      );
    }

    try {
      return await completer.future.timeout(
        timeout + const Duration(milliseconds: 250),
        onTimeout: () => null,
      );
    } finally {
      closeLosingProbes();
    }
  }

  Future<String?> _raceUnlockLanHealth(
    List<String> candidates, {
    Duration timeout = const Duration(milliseconds: 900),
  }) async {
    if (candidates.isEmpty) return null;
    final completer = Completer<String?>();
    var remaining = candidates.length;

    for (final ip in candidates) {
      unawaited(
        _probeHttpHealthUrl(
          'http://$ip:8769/health',
          timeout: timeout,
        ).then((ok) {
          if (ok && !completer.isCompleted) {
            completer.complete(ip);
          } else {
            remaining--;
            if (remaining <= 0 && !completer.isCompleted) {
              completer.complete(null);
            }
          }
        }),
      );
    }

    return completer.future.timeout(
      timeout,
      onTimeout: () => null,
    );
  }

  Future<bool> _applyDeviceGatewayMetadata(
    JsonMap data, {
    bool triggerConnectIfBootEnded = false,
  }) async {
    final pc = _pairedPc;
    if (pc == null) return false;
    var updated = false;
    final prevBoot = _bootMode;

    final rawIps = data['local_ips'];
    final nextIps = <String>[];
    if (rawIps is List) {
      for (final item in rawIps) {
        final s = item.toString().trim();
        if (s.isNotEmpty && !nextIps.contains(s)) nextIps.add(s);
      }
    }
    final newPort =
        (data['port'] is num && (data['port'] as num).toInt() > 0)
            ? (data['port'] as num).toInt()
            : pc.port;
    final primaryIp = nextIps.isNotEmpty ? nextIps.first : pc.ip;
    final ipsDiffer = nextIps.isNotEmpty &&
        (nextIps.length != pc.localIps.length ||
            !listEquals(nextIps, pc.localIps) ||
            primaryIp != pc.ip ||
            newPort != pc.port);
    if (ipsDiffer) {
      if (_activeLanIp.isNotEmpty && !nextIps.contains(_activeLanIp)) {
        _activeLanIp = primaryIp;
      }
      _pairedPc = PairedPcInfo(
        pcId: pc.pcId,
        pcName: (data['pc_name'] ?? pc.pcName).toString(),
        ip: primaryIp,
        localIps: nextIps,
        port: newPort,
        fingerprint: pc.fingerprint,
        sharedKeyB64: pc.sharedKeyB64,
      );
      await _security.savePairedPc(_pairedPc!);
      updated = true;
    }

    var globalUrlChanged = false;
    final rawGlobal = (data['global_url'] ?? '').toString().trim();
    if (rawGlobal.isNotEmpty) {
      final normG = _normalizeWsUrl(rawGlobal);
      if (normG.isNotEmpty &&
          _isValidGlobalWsUrl(normG) &&
          normG != _globalWsUrl) {
        _globalWsUrl = normG;
        await _prefsStorage.write(key: 'global_ws_url', value: _globalWsUrl);
        updated = true;
        globalUrlChanged = true;
      }
    }

    if (data.containsKey('boot_unlock_url')) {
      final normBoot =
          _normalizeHttpBaseUrl((data['boot_unlock_url'] ?? '').toString());
      if (normBoot != _bootUnlockUrl) {
        _bootUnlockUrl = normBoot;
        await _prefsStorage.write(
          key: 'boot_unlock_url',
          value: _bootUnlockUrl,
        );
        updated = true;
      }
    }

    if (data.containsKey('boot_mode')) {
      final bm = data['boot_mode'] == true;
      if (bm != _bootMode) {
        _bootMode = bm;
        updated = true;
      }
    }

    if (data.containsKey('pc_locked')) {
      final locked = data['pc_locked'] == true;
      if (locked != _pcLocked) {
        _pcLocked = locked;
        updated = true;
      }
    }

    if (updated) {
      await _syncNativeTransferConfig();
      notifyListeners();
    }

    if ((globalUrlChanged ||
            ipsDiffer ||
            (triggerConnectIfBootEnded && prevBoot && !_bootMode)) &&
        !isOnline &&
        !_isConnecting &&
        !_manualDisconnect &&
        _appServiceEnabled) {
      _reconnectTimer?.cancel();
      _reconnectAttempts = 0;
      unawaited(connectToSavedPc());
    }
    return updated;
  }

  void _startFirebaseDeviceWatch() {
    _stopFirebaseDeviceWatch();
    final pc = _pairedPc;
    if (!_appServiceEnabled ||
        !_isAppInForeground ||
        pc == null ||
        pc.pcId.isEmpty ||
        _firebaseDbUrl.isEmpty) {
      return;
    }

    final safePc = _safeFirebaseKey(pc.pcId);
    final uri = Uri.parse('$_firebaseDbUrl/devices/$safePc.json');
    unawaited(() async {
      HttpClient? client;
      try {
        client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
        _firebaseSseClient = client;
        final req = await client.getUrl(uri).timeout(const Duration(seconds: 6));
        req.headers.set('Accept', 'text/event-stream');
        final resp = await req.close().timeout(const Duration(seconds: 8));
        if (resp.statusCode != 200 || !identical(_firebaseSseClient, client)) {
          client.close(force: true);
          if (identical(_firebaseSseClient, client)) {
            _scheduleFirebaseWatchRestart();
          }
          return;
        }
        String eventName = '';
        _firebaseSseSub =
            resp.transform(utf8.decoder).transform(const LineSplitter()).listen(
          (line) {
            if (line.startsWith('event:')) {
              eventName = line.substring(6).trim();
            } else if (line.startsWith('data:')) {
              final currentEvent = eventName;
              eventName = '';
              final rawJson = line.substring(5).trim();
              if (rawJson.isEmpty || rawJson == 'null') return;
              if (currentEvent != 'put' && currentEvent != 'patch') return;
              try {
                final outer = jsonDecode(rawJson);
                if (outer is! Map) return;
                final path = (outer['path'] ?? '/').toString();
                final d = outer['data'];
                if (path == '/' && d is Map) {
                  unawaited(
                    _applyDeviceGatewayMetadata(
                      Map<String, dynamic>.from(d),
                      triggerConnectIfBootEnded: true,
                    ),
                  );
                } else if (path.startsWith('/') && path.length > 1) {
                  final parts = path
                      .substring(1)
                      .split('/')
                      .where((s) => s.isNotEmpty)
                      .toList();
                  if (parts.length > 1) {
                    unawaited(_fetchEndpointsFromFirebase(force: true));
                  } else if (parts.isNotEmpty) {
                    unawaited(
                      _applyDeviceGatewayMetadata(
                        {parts.first: d},
                        triggerConnectIfBootEnded: true,
                      ),
                    );
                  }
                }
              } catch (_) {}
            }
          },
          onError: (_) => _scheduleFirebaseWatchRestart(),
          onDone: () => _scheduleFirebaseWatchRestart(),
          cancelOnError: true,
        );
      } catch (_) {
        client?.close(force: true);
        _scheduleFirebaseWatchRestart();
      }
    }());
  }

  void _scheduleFirebaseWatchRestart() {
    _firebaseSseReconnectTimer?.cancel();
    if (!_appServiceEnabled ||
        _manualDisconnect ||
        !_isAppInForeground ||
        _pairedPc == null) {
      return;
    }
    _firebaseSseReconnectTimer = Timer(const Duration(seconds: 5), () {
      _startFirebaseDeviceWatch();
    });
  }

  void _stopFirebaseDeviceWatch() {
    _firebaseSseReconnectTimer?.cancel();
    _firebaseSseReconnectTimer = null;
    _firebaseSseSub?.cancel();
    _firebaseSseSub = null;
    try {
      _firebaseSseClient?.close(force: true);
    } catch (_) {}
    _firebaseSseClient = null;
  }

  Future<void> _applyFirebaseUrl(Object? raw) async {
    if (raw is String && raw.trim().isNotEmpty) {
      final normalized = _normalizeFirebaseUrl(raw);
      if (normalized.isNotEmpty && normalized != _firebaseDbUrl) {
        _firebaseDbUrl = normalized;
        await _prefsStorage.write(
          key: 'firebase_db_url',
          value: _firebaseDbUrl,
        );
        notifyListeners();
      }
    }
  }

  Future<bool> _fetchEndpointsFromFirebase({bool force = false}) async {
    final pc = _pairedPc;
    final keyBytes = _sharedKeyBytes;
    final devId = _deviceId;
    if (_firebaseDbUrl.isEmpty ||
        pc == null ||
        keyBytes == null ||
        devId == null) {
      return false;
    }

    final now = DateTime.now();
    if (!force &&
        _lastFirebaseFetch != null &&
        now.difference(_lastFirebaseFetch!).inSeconds < 5) {
      return false;
    }
    _lastFirebaseFetch = now;

    HttpClient? client;
    var gotEndpoint = false;
    try {
      final safePc = _safeFirebaseKey(pc.pcId);
      final safeDev = _safeFirebaseKey(devId);
      client = HttpClient()..connectionTimeout = const Duration(seconds: 5);

      // 1. Primary Stage 1 multi-user gateway metadata (/devices/<pc_id>.json)
      try {
        final devUri = Uri.parse('$_firebaseDbUrl/devices/$safePc.json');
        final reqGw = await client.getUrl(devUri).timeout(const Duration(seconds: 4));
        final respGw = await reqGw.close().timeout(const Duration(seconds: 4));
        if (respGw.statusCode == 200) {
          final rawGw = await respGw
              .transform(utf8.decoder)
              .join()
              .timeout(const Duration(seconds: 4));
          final decGw = jsonDecode(rawGw);
          if (decGw is Map) {
            gotEndpoint = await _applyDeviceGatewayMetadata(
                  Map<String, dynamic>.from(decGw),
                ) ||
                decGw['local_ips'] != null ||
                (decGw['global_url'] ?? '').toString().isNotEmpty ||
                (decGw['boot_unlock_url'] ?? '').toString().isNotEmpty;
          }
        }
      } catch (_) {}

      // 2. Legacy encrypted sync node fallback (only if newer devices node did not return data)
      if (!gotEndpoint) {
        try {
        final uri = Uri.parse(
          '$_firebaseDbUrl/allconnect_sync/$safePc/$safeDev.json',
        );
        final req = await client.getUrl(uri).timeout(const Duration(seconds: 4));
        final resp = await req.close().timeout(const Duration(seconds: 4));
        if (resp.statusCode == 200) {
          final body = await resp
              .transform(utf8.decoder)
              .join()
              .timeout(const Duration(seconds: 4));
          final decoded = jsonDecode(body);
          if (decoded is JsonMap && decoded['packet'] is JsonMap) {
            final payload = await _security.decryptPayload(
              aesKeyBytes: keyBytes,
              packet: decoded['packet'] as JsonMap,
              aadText: devId,
            );
            final newIp = (payload['local_ip'] as String?)?.trim() ?? '';
            final newPort = (payload['port'] as num?)?.toInt() ?? pc.port;
            final newGlobal = _normalizeWsUrl(
              (payload['global_ws_url'] as String?) ?? '',
            );
            final curPc = _pairedPc ?? pc;
            if (newIp.isNotEmpty && (newIp != curPc.ip || newPort != curPc.port)) {
              final mergedIps = <String>[newIp, ...curPc.localIps]
                  .where((e) => e.trim().isNotEmpty)
                  .toSet()
                  .toList();
              _pairedPc = PairedPcInfo(
                pcId: curPc.pcId,
                pcName: curPc.pcName,
                ip: newIp,
                localIps: mergedIps,
                port: newPort,
                fingerprint: curPc.fingerprint,
                sharedKeyB64: curPc.sharedKeyB64,
              );
              await _security.savePairedPc(_pairedPc!);
              gotEndpoint = true;
            }
            if (newGlobal.isNotEmpty &&
                _isValidGlobalWsUrl(newGlobal) &&
                newGlobal != _globalWsUrl) {
              _globalWsUrl = newGlobal;
              await _prefsStorage.write(
                key: 'global_ws_url',
                value: _globalWsUrl,
              );
              gotEndpoint = true;
            }
          }
        }
      } catch (_) {}
      }

      if (gotEndpoint) {
        await _syncNativeTransferConfig();
        notifyListeners();
      }
      return gotEndpoint;
    } catch (_) {
      return gotEndpoint;
    } finally {
      client?.close(force: true);
    }
  }

  Future<void> _syncNativeTransferConfig() async {
    final pc = _pairedPc;
    final devId = _deviceId;
    if (pc == null || devId == null || _transferKeyB64.isEmpty) {
      return;
    }
    try {
      await _nativeChannel.invokeMethod<bool>('saveTransferConfig', {
        'localIp': _activeLanIp.isNotEmpty ? _activeLanIp : pc.ip,
        'localPort': _transferPort,
        'globalWsUrl': _globalWsUrl,
        'globalHost': _globalHost,
        'globalPort': _globalPort,
        'deviceId': devId,
        'transferKey': _transferKeyB64,
        'sharedKey': pc.sharedKeyB64,
        'activeHttpBase': activeHttpBaseUrl,
        'connectionMode': _connectionMode,
        'pcName': pc.pcName,
      });
    } catch (_) {}
  }

  Future<void> _applyTransferHandshake(JsonMap payload) async {
    final tPort = payload['transfer_port'];
    final tKey = payload['transfer_key'];
    bool changed = false;

    if (tPort is num && tPort.toInt() > 0) {
      _transferPort = tPort.toInt();
      await _prefsStorage.write(
        key: 'transfer_port',
        value: _transferPort.toString(),
      );
      changed = true;
    }
    if (tKey is String && tKey.isNotEmpty) {
      _transferKeyB64 = tKey;
      await _prefsStorage.write(key: 'transfer_key', value: _transferKeyB64);
      changed = true;
    }
    await _applyGlobalUrl(payload['global_ws_url']);
    await _applyFirebaseUrl(payload['firebase_db_url']);
    if (changed || _transferKeyB64.isNotEmpty) {
      await _syncNativeTransferConfig();
    }
  }

  Future<void> pickAndSendFiles() async {
    if (!_appServiceEnabled) {
      _emitFeedback('Turn ON All Connect in Settings first');
      return;
    }
    await _syncNativeTransferConfig();
    try {
      await _nativeChannel.invokeMethod<bool>('pickAndSendFiles');
    } catch (_) {}
  }

  Future<void> cancelTransfer() async {
    try {
      await _nativeChannel.invokeMethod<bool>('cancelTransfer');
    } catch (_) {}
  }

  Future<void> _receiveFilesFromPc(
    String batchId, {
    String targetDir = '',
  }) async {
    if (!_appServiceEnabled) return;
    await _syncNativeTransferConfig();
    try {
      await _nativeChannel.invokeMethod<bool>('receiveFilesFromPc', {
        'batchId': batchId,
        if (targetDir.isNotEmpty) 'targetDir': targetDir,
      });
    } catch (_) {}
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onInstallUpdateResult') {
      final args = call.arguments;
      if (args is Map) {
        UpdateService.handleNativeInstallResult(
          args['ok'] == true,
          (args['message'] ?? '').toString(),
        );
      }
      return null;
    }
    if (!_appServiceEnabled) {
      final rawArgs = call.arguments;
      final isClearEvent = rawArgs is Map &&
          (rawArgs['active'] == false || rawArgs['status'] == 'completed' || rawArgs['status'] == 'error');
      if (!isClearEvent ||
          (call.method != 'onScreenCastStatus' &&
              call.method != 'onCameraStatus' &&
              call.method != 'onTransferProgress')) {
        return null;
      }
    }
    if (call.method == 'onScreenFrame') {
      final args = call.arguments;
      if (args is Map && isOnline && _appServiceEnabled) {
        _latestScreenArgs = Map<String, dynamic>.from(args);
        if (!_screenSendLoopRunning) {
          unawaited(_flushScreenFrames());
        }
      }
    } else if (call.method == 'onScreenCastStatus') {
      final args = call.arguments;
      if (args is Map) {
        final active = args['active'] == true;
        if (!active) {
          _latestScreenArgs = null;
          unawaited(_closePhoneScreenSocket());
        }
        if (isOnline) {
          await _sendEncrypted({
            'action': 'screen_cast_status',
            'active': active,
            'w': (args['w'] as num?)?.toInt() ?? 0,
            'h': (args['h'] as num?)?.toInt() ?? 0,
            'message': (args['message'] ?? '').toString(),
          });
        }
      }
    } else if (call.method == 'onCameraFrame') {
      final args = call.arguments;
      if (args is Map &&
          isOnline &&
          _appServiceEnabled &&
          _toggles['phone_camera'] != false) {
        final rawBytes = args['frame_bytes'];
        Uint8List? bytes;
        if (rawBytes is Uint8List && rawBytes.isNotEmpty) {
          bytes = rawBytes;
        } else {
          final b64 = (args['frame_b64'] as String?) ?? '';
          if (b64.isNotEmpty) {
            bytes = base64Decode(b64);
          }
        }
        if (bytes != null && bytes.isNotEmpty) {
          _latestWebcamBytes = bytes;
          _latestWebcamOrient = (args['sensor_orientation'] as num?)?.toInt() ?? 90;
          if (!_webcamSendLoopRunning) {
            unawaited(_flushWebcamFrames());
          }
        }
      }
    } else if (call.method == 'onCameraStatus') {
      final args = call.arguments;
      if (args is Map) {
        _phoneCameraActive = args['active'] == true;
        final lens = (args['lens'] as String?) ?? _phoneCameraLens;
        if (lens == 'front' || lens == 'back') {
          _phoneCameraLens = lens;
        }
        _phoneCameraTorch = args['torch'] == true;
        _phoneCameraMessage = (args['message'] ?? '').toString();
        if (!_phoneCameraActive) {
          _latestWebcamBytes = null;
          unawaited(_closeWebcamSocket());
        }
        notifyListeners();
        if (!_phoneCameraActive &&
            _phoneCameraMessage.toLowerCase().contains('permission')) {
          _emitFeedback(_phoneCameraMessage);
        }
        if (isOnline) {
          await _sendEncrypted({
            'action': 'vcam_status',
            'active': _phoneCameraActive,
            'lens': _phoneCameraLens,
            'torch': _phoneCameraTorch,
            'message': _phoneCameraMessage,
          });
        }
      }
    } else if (call.method == 'onCameraRequestRejected') {
      final args = call.arguments;
      if (args is Map) {
        final kind = (args['kind'] as String?) ?? 'vcam';
        final reason = (args['reason'] as String?) ?? 'Camera access rejected on phone';
        if (kind == 'vcam') {
          _phoneCameraActive = false;
          _phoneCameraTorch = false;
          _phoneCameraMessage = 'Rejected on Phone';
        } else if (kind == 'doc_scan') {
          _pendingRemoteDocScan = false;
        }
        notifyListeners();
        _emitFeedback('Camera request rejected');
        if (isOnline) {
          await _sendEncrypted({
            'action': 'camera_request_rejected',
            'kind': kind,
            'reason': reason,
          });
        }
      }
    } else if (call.method == 'onPhoneAiStateChanged') {
      final args = call.arguments;
      if (args is Map) {
        final next = <String, dynamic>{};
        args.forEach((k, v) => next[k.toString()] = v);
        _phoneAiState = next;
        notifyListeners();
        if (isOnline && _appServiceEnabled) {
          unawaited(_sendEncrypted({
            'action': 'phone_telemetry',
            'phone_ai': next,
            'phone_game_mode': next['phone_game_mode'] == true,
            if (next['battery_percent'] is num && (next['battery_percent'] as num) > 0)
              'battery_percent': (next['battery_percent'] as num).toInt(),
            if (next['is_charging'] is bool) 'is_charging': next['is_charging'],
            if (next['battery_temp_c'] is num && (next['battery_temp_c'] as num) > 0)
              'battery_temp_c': (next['battery_temp_c'] as num).toDouble(),
          }));
        }
      }
    } else if (call.method == 'onPhoneAiBatteryShutdown') {
      final args = call.arguments;
      final pct = args is Map ? ((args['battery_percent'] as num?)?.toInt() ?? 15) : 15;
      final msg = args is Map
          ? (args['message'] ?? 'Phone battery hit $pct% — All Connect shutting down automatically to save battery').toString()
          : 'Phone battery hit $pct% — All Connect shutting down automatically to save battery';
      if (isOnline) {
        await _sendEncrypted({
          'action': 'phone_battery_auto_shutdown',
          'battery_percent': pct,
          'message': msg,
        });
      }
      _appServiceEnabled = false;
      _manualDisconnect = true;
      _connectGen++;
      _isConnecting = false;
      _connectingStartedAt = null;
      _reconnectTimer?.cancel();
      _localProbeTimer?.cancel();
      _bootPollTimer?.cancel();
      _stopFirebaseDeviceWatch();
      _statusMessage = 'Auto-OFF at $pct% battery (turn ON when charged)';
      try {
        await _prefsStorage.write(key: 'app_service_enabled', value: 'false');
      } catch (_) {}
      _closeSocketOnly(notify: true);
      await _syncNativeMasterState(false);
      await _stopKeepAliveService();
    } else if (call.method == 'onSmartChargingSyncReady') {
      if (isOnline && _appServiceEnabled && getBgPref('bg_wallpaper_sync')) {
        unawaited(_sendPhoneWallpaper(force: false));
      }
    } else if (call.method == 'onNativeClipboardImage') {
      final args = call.arguments;
      if (args is Map &&
          isOnline &&
          getBgPref('bg_auto_copy') &&
          _toggles['clipboard_sync'] == true) {
        final b64 = (args['image_b64'] as String?) ?? '';
        if (b64.isNotEmpty) {
          try {
            _lastSyncedClipboardImageBytes = base64Decode(b64);
          } catch (_) {}
          _lastSyncDirection = 'Phone -> PC (Image)';
          notifyListeners();
          await _sendEncrypted({
            'action': 'clipboard_image_push',
            'image_b64': b64,
            'auto': true,
            if (args['source'] != null) 'source': args['source'].toString(),
          });
        }
      }
    } else if (call.method == 'onSharedLink') {
      final args = call.arguments;
      if (args is Map) {
        final url = (args['url'] as String?) ?? '';
        if (url.isNotEmpty) {
          unawaited(sendLinkHandoff(url));
        }
      }
    } else if (call.method == 'onNativeClipboard') {
      final args = call.arguments;
      if (args is Map) {
        final text = (args['text'] as String?) ?? '';
        await _handleNativeBackgroundClipboard(text);
      }
    } else if (call.method == 'onPhoneNotification') {
      final args = call.arguments;
      if (args is Map) {
        await _handleIncomingPhoneNotification(args);
      }
    } else if (call.method == 'onPhoneNotificationRemoved') {
      final args = call.arguments;
      if (args is Map && isOnline && _notificationSyncEnabled) {
        final notifKey = ((args['notifKey'] as String?) ?? '').trim();
        if (notifKey.isNotEmpty) {
          unawaited(_sendEncrypted({
            'action': 'phone_notification_removed',
            'notif_key': notifKey,
          }));
        }
      }
    } else if (call.method == 'onCallStateChanged') {
      final args = call.arguments;
      if (args is Map) {
        await _sendCallStateUpdate(Map<String, dynamic>.from(args));
      }
    } else if (call.method == 'onPhoneMediaState') {
      final args = call.arguments;
      if (args is Map && isOnline && _toggles['media_volume_control'] != false) {
        unawaited(_pushPhoneMediaState(Map<String, dynamic>.from(args)));
      }
    } else if (call.method == 'onNetworkChanged') {
      var transport = '';
      final args = call.arguments;
      if (args is Map) {
        transport = (args['transport'] ?? '').toString().trim().toLowerCase();
      }
      unawaited(_handleNetworkSwitch(transport: transport));
    } else if (call.method == 'onBluetoothStateChanged') {
      final args = call.arguments;
      if (args is Map) {
        final connected = args['connected'] == true;
        final bonded = args['bonded'] == true;
        if (bonded != _pcBtBonded) {
          _pcBtBonded = bonded;
          notifyListeners();
        }
        if (isOnline) {
          unawaited(_sendEncrypted({
            'action': 'bt_state_update',
            'connected': connected,
            'bonded': bonded,
            'pc_bt_mac': (args['pc_bt_mac'] ?? _pcBtMac).toString(),
            'phone_bt_mac': (args['phone_bt_mac'] ?? '').toString(),
            'phone_bt_name': (args['phone_bt_name'] ?? '').toString(),
          }));
        }
      }
    } else if (call.method == 'onPhoneGameModeFullStop') {
      final args = call.arguments;
      final pkg = (args is Map ? (args['package'] ?? '') : '').toString();
      _gameModeSuspended = true;
      _gameModePackage = pkg;
      _phoneAiState = {
        ..._phoneAiState,
        'game_mode_suspended': true,
        'phone_game_mode': true,
        if (pkg.isNotEmpty) 'game_package': pkg,
      };
      if (isOnline) {
        try {
          await _sendEncrypted({
            'action': 'phone_game_mode_suspended',
            'suspended': true,
            'package': pkg,
          }).timeout(const Duration(milliseconds: 300));
        } catch (_) {}
      }
      _reconnectTimer?.cancel();
      _stopFirebaseDeviceWatch();
      _closeSocketOnly(notify: false, stopActiveMedia: true);
      _statusMessage = 'Paused for Game Mode';
      notifyListeners();
    } else if (call.method == 'onPhoneGameModeResumed') {
      _gameModeSuspended = false;
      _gameModePackage = '';
      _phoneAiState = {
        ..._phoneAiState,
        'game_mode_suspended': false,
        'phone_game_mode': false,
      };
      notifyListeners();
      if (_appServiceEnabled && !_manualDisconnect && _pairedPc != null) {
        _startFirebaseDeviceWatch();
        unawaited(connectToSavedPc(supersede: true));
      }
    } else if (call.method == 'onBackgroundReconnectTick') {
      if (_gameModeSuspended) {
        return;
      }
      if (!_initialized) {
        await init();
      }
      if (_initCompleter != null && !_initCompleter!.isCompleted) {
        await _initCompleter!.future;
      }
      _recoverStuckLocks();
      if (!isOnline && _pairedPc != null) {
        unawaited(_probeUnlockPort8769());
      }
      if (!_appServiceEnabled || _manualDisconnect || _pairedPc == null) {
        return null;
      }
      if (!isOnline) {
        if (!_isConnecting) {
          unawaited(() async {
            final ok = await connectToSavedPc();
            if (!ok) {
              final refreshed = await _fetchEndpointsFromFirebase(force: false);
              if (refreshed) {
                await connectToSavedPc();
              }
            }
            if (isOnline && _pairedPc != null) {
              final label = _connectionMode == 'global' ? 'Cloud' : 'LAN';
              await _updateKeepAliveNotification(
                'Connected to ${_pairedPc!.pcName} • $label',
              );
            }
          }());
        }
      } else {
        final idleSec = DateTime.now().difference(_lastServerActivity).inSeconds;
        if (idleSec >= 18) {
          final probeStart = DateTime.now();
          final capturedChannel = _channel;
          unawaited(_sendEncrypted({'action': 'heartbeat'}));
          Future<void>.delayed(const Duration(milliseconds: 5000), () {
            if (!identical(_channel, capturedChannel)) return;
            if (_appServiceEnabled &&
                !_manualDisconnect &&
                isOnline &&
                _lastServerActivity.isBefore(probeStart)) {
              _statusMessage = 'Connection stalled — reconnecting...';
              _closeSocketOnly(notify: true);
              unawaited(connectToSavedPc(supersede: true));
            }
          });
        }
      }
    } else if (call.method == 'onTransferProgress') {
      final args = call.arguments;
      if (args is Map) {
        final parsed = TransferProgressState.fromMap(args);
        double peakMBs = parsed.peakSpeedMBps;
        if (parsed.batchId == _transferState.batchId &&
            _transferState.peakSpeedMBps > peakMBs) {
          peakMBs = _transferState.peakSpeedMBps;
        }
        if (parsed.speedMBps > peakMBs) {
          peakMBs = parsed.speedMBps;
        }
        final next = parsed.withPeak(peakMBs, peakMBs * 8.0);
        final prevStatus = _transferState.status;
        _transferState = next;
        notifyListeners();
        if (next.status == 'completed' && prevStatus != 'completed') {
          _emitFeedback(next.message);
        } else if (next.status == 'error' && prevStatus != 'error') {
          _emitFeedback(next.message);
        }
      }
    } else if (call.method == 'onDocCaptureResult') {
      final args = call.arguments;
      if (args is Map) {
        final mapped = Map<String, dynamic>.from(args);
        final mode = (mapped['mode'] as String?) ?? 'scan_image';
        final wasRemote = _pendingRemoteDocScan || mapped['from_remote'] == true;
        _pendingRemoteDocScan = false;
        _docCaptureController.add(mapped);
        if (wasRemote &&
            (mode == 'scan_image' || mode == 'scan_pdf' || mode == 'snap_photo')) {
          if (mapped['ok'] == true) {
            unawaited(
              sendDocScanResult(
                mode: mode,
                filename: (mapped['filename'] as String?) ?? 'scan.jpg',
                dataB64: (mapped['data_b64'] as String?) ?? '',
                previewB64: (mapped['preview_b64'] as String?) ?? '',
                copyClipboard: true,
              ),
            );
          } else {
            _emitFeedback((mapped['message'] as String?) ?? 'Scan cancelled');
          }
        }
      }
    } else if (call.method == 'onPresentationVolumeKey') {
      final args = call.arguments;
      if (args is Map && isOnline) {
        final dir = (args['dir'] as String?) ?? 'next';
        _presentationKeyController.add(dir);
        unawaited(sendPresentationCmd(dir));
      }
    } else if (call.method == 'onPresentationLaser') {
      final args = call.arguments;
      if (args is Map && isOnline) {
        final nx = (args['nx'] as num?)?.toDouble() ?? 0.5;
        final ny = (args['ny'] as num?)?.toDouble() ?? 0.5;
        presentationLaserNotifier.value = Offset(nx, ny);
        _queueLaserMove(nx, ny);
      }
    }
    return null;
  }

  Future<WebSocket?> _ensurePhoneScreenBinarySocket(int w, int h) async {
    final cur = _phoneScreenSocket;
    if (cur != null && cur.readyState == WebSocket.open) {
      if ((w > 0 && h > 0) &&
          (w != _phoneScreenStreamW || h != _phoneScreenStreamH)) {
        _phoneScreenStreamW = w;
        _phoneScreenStreamH = h;
        try {
          cur.add(jsonEncode({'type': 'screen_meta', 'w': w, 'h': h}));
        } catch (_) {}
      }
      return cur;
    }
    String targetWsBase = '';
    if (_connectionMode == 'global') {
      targetWsBase = _globalWsUrl;
    } else {
      final ip = _activeLanIp.isNotEmpty ? _activeLanIp : (_pairedPc?.ip ?? '');
      final port = _pairedPc?.port ?? 8765;
      if (ip.isNotEmpty) {
        targetWsBase = 'ws://$ip:$port';
      }
    }
    if (targetWsBase.isEmpty ||
        _deviceId == null ||
        _sharedKeyBytes == null) {
      return null;
    }
    try {
      final hmacHeaders = await _security.buildHmacHeaders(
        method: 'GET',
        pathOnly: '/stream/phone_screen',
        deviceId: _deviceId!,
        sharedKeyBytes: _sharedKeyBytes!,
      );
      final q = {
        'device_id': hmacHeaders['X-AC-Device']!,
        'ts': hmacHeaders['X-AC-Ts']!,
        'nonce': hmacHeaders['X-AC-Nonce']!,
        'sig': hmacHeaders['X-AC-Sig']!,
        'w': w.toString(),
        'h': h.toString(),
      };
      final baseWs = _wsWithPath(targetWsBase, '/stream/phone_screen');
      final uri = Uri.parse(baseWs).replace(queryParameters: q);
      final sock = await WebSocket.connect(
        uri.toString(),
        headers: hmacHeaders,
        compression: CompressionOptions.compressionOff,
      ).timeout(const Duration(seconds: 6));
      sock.pingInterval = const Duration(seconds: 15);
      _phoneScreenSocket = sock;
      _phoneScreenStreamW = w;
      _phoneScreenStreamH = h;
      _phoneScreenInFlight = 0;
      _phoneScreenSendTimes.clear();
      _phoneScreenSub?.cancel();
      _phoneScreenSub = sock.listen(
        (data) {
          if (data == 'a') {
            if (_phoneScreenInFlight > 0) _phoneScreenInFlight--;
            if (_phoneScreenSendTimes.isNotEmpty) {
              final sentAt = _phoneScreenSendTimes.removeAt(0);
              final rttMs = DateTime.now().difference(sentAt).inMilliseconds;
              _recordScreenCastLatency(rttMs);
            }
            if (_latestScreenArgs != null && !_screenSendLoopRunning) {
              unawaited(_flushScreenFrames());
            }
          }
        },
        onDone: () {
          unawaited(_closePhoneScreenSocket());
        },
        onError: (_) {
          unawaited(_closePhoneScreenSocket());
        },
        cancelOnError: true,
      );
      return sock;
    } catch (_) {
      await _closePhoneScreenSocket();
      return null;
    }
  }

  Future<void> _closePhoneScreenSocket() async {
    final sub = _phoneScreenSub;
    _phoneScreenSub = null;
    final s = _phoneScreenSocket;
    _phoneScreenSocket = null;
    _phoneScreenStreamW = 0;
    _phoneScreenStreamH = 0;
    _phoneScreenInFlight = 0;
    _phoneScreenSendTimes.clear();
    _screenSlowStreak = 0;
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
    if (s != null) {
      try {
        await s.close().timeout(const Duration(milliseconds: 300));
      } catch (_) {}
    }
  }

  void _recordScreenCastLatency(int elapsedMs) {
    if (_connectionMode != 'global') return;
    if (elapsedMs > 220) {
      _screenSlowStreak++;
      if (_screenSlowStreak == 3) {
        unawaited(
          _nativeChannel.invokeMethod<bool>('setAdaptiveStreamQuality', {
            'kind': 'screen',
            'slow': true,
          }).catchError((_) => false),
        );
      }
    } else if (elapsedMs < 95 && _screenSlowStreak > 0) {
      _screenSlowStreak = 0;
      unawaited(
        _nativeChannel.invokeMethod<bool>('setAdaptiveStreamQuality', {
          'kind': 'screen',
          'slow': false,
        }).catchError((_) => false),
      );
    }
  }

  Future<void> _flushScreenFrames() async {
    if (_screenSendLoopRunning) return;
    _screenSendLoopRunning = true;
    try {
      while (_latestScreenArgs != null && isOnline && _appServiceEnabled) {
        final peekArgs = _latestScreenArgs!;
        final rawBytes = peekArgs['jpg_bytes'];
        Uint8List? jpgBytes;
        String jpgB64 = (peekArgs['jpg_b64'] as String?) ?? '';
        if (rawBytes is Uint8List && rawBytes.isNotEmpty) {
          jpgBytes = rawBytes;
        }
        final w = (peekArgs['w'] as num?)?.toInt() ?? 0;
        final h = (peekArgs['h'] as num?)?.toInt() ?? 0;

        final hasWsBase = _connectionMode == 'global'
            ? _globalWsUrl.isNotEmpty
            : (_activeLanIp.isNotEmpty || (_pairedPc?.ip.isNotEmpty ?? false));
        if (hasWsBase && (jpgBytes != null || jpgB64.isNotEmpty)) {
          if (_phoneScreenInFlight >= 2) {
            if (_phoneScreenSendTimes.isNotEmpty &&
                DateTime.now()
                        .difference(_phoneScreenSendTimes.first)
                        .inMilliseconds >
                    2500) {
              await _closePhoneScreenSocket();
            } else {
              break;
            }
          }
          _latestScreenArgs = null;
          final bytesToSend = jpgBytes ?? base64Decode(jpgB64);
          final sock = await _ensurePhoneScreenBinarySocket(w, h);
          if (sock != null && sock.readyState == WebSocket.open) {
            try {
              _phoneScreenInFlight++;
              _phoneScreenSendTimes.add(DateTime.now());
              sock.add(bytesToSend);
              continue;
            } catch (_) {
              await _closePhoneScreenSocket();
            }
          }
          final b64Fallback =
              jpgB64.isNotEmpty ? jpgB64 : base64Encode(bytesToSend);
          final sw = Stopwatch()..start();
          await _sendEncrypted({
            'action': 'screen_frame',
            'jpg_b64': b64Fallback,
            'w': w,
            'h': h,
          });
          sw.stop();
          _recordScreenCastLatency(sw.elapsedMilliseconds);
          continue;
        }

        _latestScreenArgs = null;
        if (jpgB64.isEmpty && jpgBytes != null && jpgBytes.isNotEmpty) {
          jpgB64 = base64Encode(jpgBytes);
        }
        if (jpgB64.isEmpty) continue;
        final sw = Stopwatch()..start();
        await _sendEncrypted({
          'action': 'screen_frame',
          'jpg_b64': jpgB64,
          'w': w,
          'h': h,
        });
        sw.stop();
        _recordScreenCastLatency(sw.elapsedMilliseconds);
      }
    } finally {
      _screenSendLoopRunning = false;
    }
  }

  Future<WebSocket?> _ensureWebcamBinarySocket(int orient) async {
    final cur = _webcamSocket;
    if (cur != null && cur.readyState == WebSocket.open) {
      if (orient != _webcamStreamOrient) {
        _webcamStreamOrient = orient;
        try {
          cur.add(jsonEncode({'sensor_orientation': orient}));
        } catch (_) {}
      }
      return cur;
    }
    if (_connectionMode != 'global' ||
        _globalWsUrl.isEmpty ||
        _deviceId == null ||
        _sharedKeyBytes == null) {
      return null;
    }
    final cooldown = _webcamCloudCooldownUntil;
    if (cooldown != null && DateTime.now().isBefore(cooldown)) {
      return null;
    }
    try {
      final hmacHeaders = await _security.buildHmacHeaders(
        method: 'GET',
        pathOnly: '/stream/webcam',
        deviceId: _deviceId!,
        sharedKeyBytes: _sharedKeyBytes!,
      );
      final q = {
        'orient': orient.toString(),
      };
      final baseWs = _wsWithPath(_globalWsUrl, '/stream/webcam');
      final uri = Uri.parse(baseWs).replace(queryParameters: q);
      final sock = await WebSocket.connect(
        uri.toString(),
        headers: hmacHeaders,
        compression: CompressionOptions.compressionOff,
      ).timeout(const Duration(seconds: 6));
      _webcamCloudCooldownUntil = null;
      sock.pingInterval = const Duration(seconds: 15);
      _webcamSocket = sock;
      _webcamStreamOrient = orient;
      _webcamInFlight = 0;
      _webcamSendTimes.clear();
      _webcamSub?.cancel();
      _webcamSub = sock.listen(
        (data) {
          if (data == 'a') {
            if (_webcamInFlight > 0) _webcamInFlight--;
            if (_webcamSendTimes.isNotEmpty) {
              final sentAt = _webcamSendTimes.removeAt(0);
              final rttMs = DateTime.now().difference(sentAt).inMilliseconds;
              if (rttMs > 220) {
                _webcamSlowStreak++;
                if (_webcamSlowStreak >= 3) {
                  unawaited(
                    _nativeChannel.invokeMethod<bool>('setAdaptiveStreamQuality', {
                      'kind': 'webcam',
                      'slow': true,
                    }).catchError((_) => false),
                  );
                }
              } else if (rttMs < 95 && _webcamSlowStreak > 0) {
                _webcamSlowStreak = 0;
                unawaited(
                  _nativeChannel.invokeMethod<bool>('setAdaptiveStreamQuality', {
                    'kind': 'webcam',
                    'slow': false,
                  }).catchError((_) => false),
                );
              }
            }
            if (_latestWebcamBytes != null && !_webcamSendLoopRunning) {
              unawaited(_flushWebcamFrames());
            }
          }
        },
        onDone: () {
          unawaited(_closeWebcamSocket());
        },
        onError: (_) {
          unawaited(_closeWebcamSocket());
        },
        cancelOnError: true,
      );
      return sock;
    } catch (_) {
      _webcamCloudCooldownUntil =
          DateTime.now().add(const Duration(seconds: 10));
      await _closeWebcamSocket();
      return null;
    }
  }

  Future<void> _closeWebcamSocket() async {
    final sub = _webcamSub;
    _webcamSub = null;
    final s = _webcamSocket;
    _webcamSocket = null;
    _webcamStreamOrient = -1;
    _webcamInFlight = 0;
    _webcamSendTimes.clear();
    _webcamSlowStreak = 0;
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
    if (s != null) {
      try {
        await s.close().timeout(const Duration(milliseconds: 300));
      } catch (_) {}
    }
  }

  Future<void> _flushWebcamFrames() async {
    if (_webcamSendLoopRunning) return;
    _webcamSendLoopRunning = true;
    try {
      while (_latestWebcamBytes != null &&
          isOnline &&
          _appServiceEnabled &&
          _toggles['phone_camera'] != false) {
        if (_connectionMode == 'global' && _globalWsUrl.isNotEmpty) {
          if (_webcamInFlight >= 2) {
            if (_webcamSendTimes.isNotEmpty &&
                DateTime.now().difference(_webcamSendTimes.first).inMilliseconds >
                    2500) {
              await _closeWebcamSocket();
            } else {
              break;
            }
          }
          final bytes = _latestWebcamBytes!;
          final orient = _latestWebcamOrient;
          _latestWebcamBytes = null;
          final sock = await _ensureWebcamBinarySocket(orient);
          if (sock != null && sock.readyState == WebSocket.open) {
            try {
              _webcamInFlight++;
              _webcamSendTimes.add(DateTime.now());
              sock.add(bytes);
            } catch (_) {
              await _closeWebcamSocket();
            }
          } else {
            final sw = Stopwatch()..start();
            await _sendEncrypted({
              'action': 'vcam_frame',
              'frame_b64': base64Encode(bytes),
              'w': 1280,
              'h': 720,
              'sensor_orientation': orient,
            });
            sw.stop();
            _recordLegacyWebcamLatency(sw.elapsedMilliseconds);
          }
        } else {
          final bytes = _latestWebcamBytes!;
          final orient = _latestWebcamOrient;
          _latestWebcamBytes = null;
          final sw = Stopwatch()..start();
          await _sendEncrypted({
            'action': 'vcam_frame',
            'frame_b64': base64Encode(bytes),
            'w': 1280,
            'h': 720,
            'sensor_orientation': orient,
          });
          sw.stop();
          _recordLegacyWebcamLatency(sw.elapsedMilliseconds);
        }
      }
    } finally {
      _webcamSendLoopRunning = false;
    }
  }

  void _recordLegacyWebcamLatency(int elapsedMs) {
    if (elapsedMs > 180) {
      _webcamSlowStreak++;
      if (_webcamSlowStreak == 3) {
        unawaited(
          _nativeChannel.invokeMethod<bool>('setAdaptiveStreamQuality', {
            'kind': 'webcam',
            'slow': true,
          }).catchError((_) => false),
        );
      }
    } else if (elapsedMs < 75 && _webcamSlowStreak > 0) {
      _webcamSlowStreak = 0;
      unawaited(
        _nativeChannel.invokeMethod<bool>('setAdaptiveStreamQuality', {
          'kind': 'webcam',
          'slow': false,
        }).catchError((_) => false),
      );
    }
  }

  Future<bool> _isLocalReachable(PairedPcInfo pc) async {
    final hit = await _raceLocalHealth(
      pc,
      timeout: const Duration(milliseconds: 1200),
    );
    if (hit != null) {
      _activeLanIp = hit;
      return true;
    }
    return false;
  }

  void _recoverStuckLocks() {
    final now = DateTime.now();
    if (_isConnecting &&
        _connectingStartedAt != null &&
        now.difference(_connectingStartedAt!).inSeconds >= 30) {
      _isConnecting = false;
      _connectingStartedAt = null;
      _connectGen++;
      _closeSocketOnly(notify: false, stopActiveMedia: false);
      _finishHandshake(false);
    }
    if (_handlingNetworkSwitch &&
        _networkSwitchStartedAt != null &&
        now.difference(_networkSwitchStartedAt!).inSeconds >= 30) {
      _handlingNetworkSwitch = false;
      _networkSwitchStartedAt = null;
    }
  }

  Future<void> _handleNetworkSwitch({String transport = ''}) async {
    _recoverStuckLocks();
    final cleanTransport = transport.trim().toLowerCase();
    if (cleanTransport.isNotEmpty) {
      _activeNetworkTransport = cleanTransport;
    }
    if (!_appServiceEnabled || _manualDisconnect || _pairedPc == null) {
      return;
    }
    if (_handlingNetworkSwitch) {
      if (cleanTransport.isNotEmpty || _queuedNetworkTransport == null) {
        _queuedNetworkTransport = cleanTransport;
      }
      return;
    }
    if (_transferState.active && isOnline) {
      if (cleanTransport.isNotEmpty || _queuedNetworkTransport == null) {
        _queuedNetworkTransport = cleanTransport;
      }
      return;
    }
    _handlingNetworkSwitch = true;
    _networkSwitchStartedAt = DateTime.now();
    _reconnectAttempts = 0;

    try {
      final pc = _pairedPc!;
      if (cleanTransport == 'none') {
        _connectGen++;
        _isConnecting = false;
        _connectingStartedAt = null;
        if (!isOnline) {
          _statusMessage = 'Waiting for network...';
          notifyListeners();
          _scheduleAutoReconnect();
        }
        return;
      }

      if (!isOnline) {
        _reconnectTimer?.cancel();
        unawaited(connectToSavedPc(supersede: true));
        return;
      }

      if (cleanTransport == 'cellular') {
        if (_connectionMode == 'local') {
          final hotspotLanIp = await _raceLocalHealth(
            pc,
            timeout: const Duration(milliseconds: 750),
          );
          if (hotspotLanIp != null) {
            _activeLanIp = hotspotLanIp;
            return;
          }
          _statusMessage = 'Switching to Global Cloud...';
          _closeSocketOnly(notify: true);
          unawaited(connectToSavedPc(supersede: true));
          return;
        }
        final probeStart = DateTime.now();
        final capturedChannel = _channel;
        unawaited(_sendEncrypted({'action': 'heartbeat'}));
        Future<void>.delayed(const Duration(milliseconds: 5000), () {
          if (!identical(_channel, capturedChannel)) return;
          if (_appServiceEnabled &&
              isOnline &&
              !_manualDisconnect &&
              _lastServerActivity.isBefore(probeStart)) {
            _statusMessage = 'Reconnecting Global Cloud...';
            _closeSocketOnly(notify: true);
            unawaited(connectToSavedPc(supersede: true));
          }
        });
        return;
      }

      final localOk = await _isLocalReachable(pc);

      if (_connectionMode == 'local' && !localOk) {
        final probeStart = DateTime.now();
        final capturedChannel = _channel;
        unawaited(_sendEncrypted({'action': 'heartbeat'}));
        Future<void>.delayed(const Duration(milliseconds: 5000), () async {
          if (!identical(_channel, capturedChannel)) return;
          if (_appServiceEnabled &&
              isOnline &&
              _connectionMode == 'local' &&
              !_manualDisconnect &&
              _lastServerActivity.isBefore(probeStart)) {
            final recheckOk = await _isLocalReachable(pc);
            if (!identical(_channel, capturedChannel)) return;
            if (!recheckOk &&
                _appServiceEnabled &&
                isOnline &&
                _connectionMode == 'local' &&
                !_manualDisconnect) {
              _statusMessage = 'Switching to Global Cloud...';
              _closeSocketOnly(notify: true);
              unawaited(connectToSavedPc(supersede: true));
            }
          }
        });
      } else if (_connectionMode == 'global' && localOk) {
        _statusMessage = 'Switching to Local Wi-Fi...';
        _closeSocketOnly(notify: false);
        unawaited(connectToSavedPc(supersede: true));
      } else if (_connectionMode == 'global' && !localOk) {
        final probeStart = DateTime.now();
        final capturedChannel = _channel;
        unawaited(_sendEncrypted({'action': 'heartbeat'}));
        Future<void>.delayed(const Duration(milliseconds: 5000), () {
          if (!identical(_channel, capturedChannel)) return;
          if (_appServiceEnabled &&
              isOnline &&
              !_manualDisconnect &&
              _lastServerActivity.isBefore(probeStart)) {
            _statusMessage = 'Reconnecting Global Cloud...';
            _closeSocketOnly(notify: true);
            unawaited(connectToSavedPc(supersede: true));
          }
        });
      }
    } finally {
      _handlingNetworkSwitch = false;
      _networkSwitchStartedAt = null;
      final queued = _queuedNetworkTransport;
      _queuedNetworkTransport = null;
      if (queued != null) {
        unawaited(_handleNetworkSwitch(transport: queued));
      }
    }
  }

  Future<void> _handleNativeBackgroundClipboard(String text) async {
    if (!_appServiceEnabled ||
        !isOnline ||
        !getBgPref('bg_auto_copy') ||
        _toggles['clipboard_sync'] != true) {
      return;
    }
    if (text.isEmpty || text.length > _maxClipboardChars) {
      return;
    }
    if (text == _lastSyncedClipboardText) {
      return;
    }

    _lastSyncedClipboardText = text;
    _lastSyncDirection = 'Phone -> PC';
    notifyListeners();

    await _sendEncrypted({
      'action': 'clipboard_push',
      'text': text,
      'auto': true,
    });
  }

  void handleAppLifecycleState(AppLifecycleState state) {
    _isAppInForeground = state == AppLifecycleState.resumed;
    if (_isAppInForeground) {
      if (!_appServiceEnabled) {
        return;
      }
      _startFirebaseDeviceWatch();
      unawaited(refreshDeviceCapabilities());
      unawaited(_syncLastTransferState());
      if (_pairedPc != null && !_manualDisconnect && !isOnline) {
        _recoverStuckLocks();
        _reconnectTimer?.cancel();
        _reconnectAttempts = 0;
        unawaited(() async {
          try {
            await _fetchEndpointsFromFirebase(force: true)
                .timeout(const Duration(seconds: 2));
          } catch (_) {}
          if (_appServiceEnabled && !_manualDisconnect && !isOnline) {
            await connectToSavedPc(supersede: true);
          }
        }());
      } else if (isOnline) {
        _recoverStuckLocks();
        final probeStart = DateTime.now();
        final capturedChannel = _channel;
        unawaited(_sendEncrypted({'action': 'heartbeat'}));
        Future<void>.delayed(const Duration(milliseconds: 5000), () {
          if (!identical(_channel, capturedChannel)) return;
          if (_appServiceEnabled &&
              !_manualDisconnect &&
              isOnline &&
              _lastServerActivity.isBefore(probeStart)) {
            _statusMessage = 'Resuming connection...';
            _closeSocketOnly(notify: true);
            unawaited(connectToSavedPc(supersede: true));
          }
        });
        unawaited(_handleNetworkSwitch());
        unawaited(_sendPhoneTelemetry());
        unawaited(
          _sendPhoneWallpaper(force: _lastSentPhoneWallpaperSig.isEmpty),
        );
        final lastSyncAt = _lastContactsSyncAt;
        if (lastSyncAt == null ||
            DateTime.now().difference(lastSyncAt).inMinutes >= 5) {
          _lastContactsSyncAt = DateTime.now();
          unawaited(_sendContactsAndCallLog());
        }
        Future<void>.delayed(
          const Duration(milliseconds: 250),
          () => syncPhoneClipboardNow(),
        );
      }
    } else {
      _stopFirebaseDeviceWatch();
    }
  }

  Future<void> sendAppToBackground() async {
    try {
      await _nativeChannel.invokeMethod<bool>('sendToBackground');
    } catch (_) {}
  }

  Future<PermissionStatusMap> getBackgroundPermissionsStatus() async {
    try {
      unawaited(refreshDeviceCapabilities());
      final raw = await _nativeChannel.invokeMethod<dynamic>(
        'getPermissionsStatus',
      );
      if (raw is Map) {
        final result = <String, dynamic>{};
        raw.forEach((key, value) {
          result[key.toString()] = value;
        });
        return result;
      }
    } catch (_) {}
    return <String, dynamic>{};
  }

  Future<void> requestNotificationPermission() async {
    try {
      await _nativeChannel.invokeMethod<bool>('requestNotificationPermission');
    } catch (_) {}
  }

  Future<void> openNotificationSettings() async {
    try {
      await _nativeChannel.invokeMethod<bool>('openNotificationSettings');
    } catch (_) {}
  }

  Future<void> requestBatteryExemption() async {
    try {
      await _nativeChannel.invokeMethod<bool>('requestBatteryExemption');
    } catch (_) {}
  }

  Future<void> openBatterySettings() async {
    try {
      await _nativeChannel.invokeMethod<bool>('openBatterySettings');
    } catch (_) {}
  }

  Future<void> openOverlaySettings() async {
    try {
      await _nativeChannel.invokeMethod<bool>('openOverlaySettings');
    } catch (_) {}
  }

  Future<void> openAccessibilitySettings() async {
    try {
      await _nativeChannel.invokeMethod<bool>('openAccessibilitySettings');
    } catch (_) {}
  }

  Future<void> _startKeepAliveService(String statusText) async {
    if (!_appServiceEnabled) return;
    try {
      await _nativeChannel.invokeMethod<bool>(
        'startService',
        {'status': statusText},
      );
    } catch (_) {}
  }

  Future<void> _updateKeepAliveNotification(String statusText) async {
    if (!_appServiceEnabled) return;
    try {
      await _nativeChannel.invokeMethod<bool>(
        'updateNotification',
        {'status': statusText},
      );
    } catch (_) {}
  }

  Future<void> _stopKeepAliveService() async {
    try {
      await _nativeChannel.invokeMethod<bool>('stopService');
    } catch (_) {}
  }

  Future<void> _writeClipboardNative(String text) async {
    try {
      final ok = await _nativeChannel.invokeMethod<bool>(
        'setClipboardText',
        {'text': text},
      );
      if (ok == true) {
        return;
      }
    } catch (_) {}
    await Clipboard.setData(ClipboardData(text: text));
  }

  Future<void> _seedInitialClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain)
          .timeout(const Duration(milliseconds: 800));
      final text = data?.text ?? '';
      if (text.isNotEmpty) {
        _lastSyncedClipboardText = text;
      }
    } catch (_) {}
  }

  Future<bool> pairFromQrJson(
    String rawQr, {
    String? phoneName,
  }) async {
    if (!_appServiceEnabled) {
      _appServiceEnabled = true;
      try {
        await _prefsStorage.write(key: 'app_service_enabled', value: 'true');
      } catch (_) {}
      await _syncNativeMasterState(true);
    }
    _manualDisconnect = false;
    _connectGen++;
    _isConnecting = true;
    _connectingStartedAt = DateTime.now();
    final pairGen = _connectGen;
    _reconnectTimer?.cancel();
    try {
      String resolvedPhoneName = (phoneName ?? '').trim();
      if (resolvedPhoneName.isEmpty) {
        try {
          final nativeName = await _nativeChannel.invokeMethod<String>('getDeviceName');
          if (nativeName != null && nativeName.trim().isNotEmpty) {
            resolvedPhoneName = nativeName.trim();
          }
        } catch (_) {}
      }
      if (resolvedPhoneName.isEmpty) {
        resolvedPhoneName = (_deviceCapabilities['device_name'] ?? '').toString().trim();
      }
      if (resolvedPhoneName.isEmpty) {
        resolvedPhoneName = 'Android Phone';
      }
      if (pairGen != _connectGen) return false;

      final decoded = jsonDecode(rawQr);
      if (decoded is! JsonMap || decoded['app'] != 'AllConnect') {
        _statusMessage = 'Invalid All Connect QR code';
        notifyListeners();
        return false;
      }

      final pcId = (decoded['pc_id'] ?? '').toString();
      final pcName =
          (decoded['pc_name'] ?? decoded['name'] ?? 'Windows PC').toString();
      final pcPublicKey = (decoded['pc_public_key'] ?? '').toString();
      final fingerprint = (decoded['fingerprint'] ?? '').toString();
      final ip =
          (decoded['ip'] ?? decoded['local_ip'] ?? decoded['host'] ?? '')
              .toString()
              .trim();
      final qrLocalIps = <String>[];
      if (decoded['local_ips'] is List) {
        for (final item in decoded['local_ips'] as List) {
          final s = item.toString().trim();
          if (s.isNotEmpty && !qrLocalIps.contains(s)) qrLocalIps.add(s);
        }
      }
      if (ip.isNotEmpty && !qrLocalIps.contains(ip)) {
        qrLocalIps.insert(0, ip);
      }
      final port = decoded['port'] is num ? (decoded['port'] as num).toInt() : 8765;
      final token =
          (decoded['token'] ?? decoded['pairing_token'] ?? decoded['secret'] ?? '')
              .toString();
      final qrGlobalUrl = _normalizeWsUrl(
        (decoded['global_ws_url'] ??
                decoded['global_url'] ??
                decoded['cloud_url'] ??
                '')
            .toString(),
      );
      final qrFirebaseUrl = _normalizeFirebaseUrl(
        (decoded['firebase_db_url'] ?? '').toString(),
      );

      if (pcId.isEmpty || pcPublicKey.isEmpty || ip.isEmpty || token.isEmpty) {
        _statusMessage = 'Incomplete All Connect QR code';
        notifyListeners();
        return false;
      }

      if (qrGlobalUrl.isNotEmpty && _isValidGlobalWsUrl(qrGlobalUrl)) {
        _globalWsUrl = qrGlobalUrl;
        await _prefsStorage.write(key: 'global_ws_url', value: _globalWsUrl);
      }
      if (qrFirebaseUrl.isNotEmpty) {
        _firebaseDbUrl = qrFirebaseUrl;
        await _prefsStorage.write(
          key: 'firebase_db_url',
          value: _firebaseDbUrl,
        );
      }
      _bootMode = false;
      _bootUnlockUrl = '';
      await _prefsStorage.delete(key: 'boot_unlock_url');

      _deviceId ??= await _security.getOrCreateDeviceId();
      final myKeyPair = await _security.generatePairingKeyPair();
      final myPublicKeyB64 = await _security.extractPublicKeyB64(myKeyPair);
      final sharedKey = await _security.deriveSharedKey(
        myKeyPair: myKeyPair,
        pcPublicKeyB64: pcPublicKey,
        pairingTokenB64: token,
      );
      if (pairGen != _connectGen) return false;

      _pendingPairedPc = PairedPcInfo(
        pcId: pcId,
        pcName: pcName,
        ip: ip,
        localIps: qrLocalIps,
        port: port,
        fingerprint: fingerprint,
        sharedKeyB64: base64Encode(sharedKey),
      );
      _activeLanIp = ip;
      _pendingSharedKey = sharedKey;

      unawaited(_startKeepAliveService('Pairing with $pcName...'));

      bool opened = false;
      String pairedIp = ip;
      for (final candidateIp in qrLocalIps) {
        opened = await _openSocketUri(
          Uri.parse('ws://$candidateIp:$port/ws'),
          'Pairing with laptop (Local Wi-Fi)...',
          expectedGen: pairGen,
          timeout: const Duration(seconds: 4),
        );
        if (pairGen != _connectGen) return false;
        if (opened) {
          pairedIp = candidateIp;
          _activeLanIp = candidateIp;
          _connectionMode = 'local';
          break;
        }
      }

      if (!opened && _globalWsUrl.isNotEmpty) {
        opened = await _openSocketUri(
          Uri.parse(_wsWithPath(_globalWsUrl, '/ws')),
          'Pairing via Global Cloud...',
          expectedGen: pairGen,
          timeout: const Duration(seconds: 6),
        );
        if (pairGen != _connectGen) return false;
        _connectionMode = 'global';
      }

      if (!opened) {
        _clearPending();
        _status = ConnectionStatus.offline;
        _statusMessage =
            'Could not reach $pairedIp:$port over Local Wi-Fi. Ensure both devices are on the same network.';
        notifyListeners();
        return false;
      }

      _handshakeCompleter = Completer<bool>();
      _channel?.sink.add(
        jsonEncode({
          'type': 'pair_request',
          'device_id': _deviceId,
          'device_name': resolvedPhoneName,
          'public_key': myPublicKeyB64,
          'token': token,
        }),
      );

      return await _awaitHandshake();
    } catch (e) {
      if (pairGen != _connectGen) return false;
      _clearPending();
      _status = ConnectionStatus.offline;
      _statusMessage = 'QR pairing failed: $e';
      _closeSocketOnly(notify: true);
      return false;
    } finally {
      if (pairGen == _connectGen) {
        _isConnecting = false;
        _connectingStartedAt = null;
      }
    }
  }

  Future<bool> connectToSavedPc({
    bool userInitiated = false,
    bool supersede = false,
  }) async {
    if (!_appServiceEnabled) {
      _status = ConnectionStatus.offline;
      _statusMessage = 'Powered OFF (All services stopped)';
      notifyListeners();
      if (userInitiated) {
        _emitFeedback('All Connect is turned OFF in Settings');
      }
      return false;
    }

    if (_gameModeSuspended) {
      return false;
    }
    if (_pairedPc == null || _sharedKeyBytes == null) {
      _statusMessage = 'No paired laptop. Scan QR to connect.';
      notifyListeners();
      return false;
    }

    if (userInitiated) {
      _manualDisconnect = false;
      _reconnectAttempts = 0;
      supersede = true;
    }

    _recoverStuckLocks();
    if (_manualDisconnect || isOnline) {
      return isOnline;
    }
    if (_isConnecting && !supersede) {
      return false;
    }

    final myGen = ++_connectGen;
    _isConnecting = true;
    _connectingStartedAt = DateTime.now();
    _reconnectTimer?.cancel();
    _localProbeTimer?.cancel();

    try {
      _deviceId ??= await _security.getOrCreateDeviceId();
      var pc = _pairedPc!;

      unawaited(_updateKeepAliveNotification('Connecting to ${pc.pcName}...'));

      try {
        final t = await _nativeChannel.invokeMethod<String>('getActiveNetworkTransport');
        if (t != null && t.trim().isNotEmpty) {
          _activeNetworkTransport = t.trim().toLowerCase();
        }
      } catch (_) {}

      bool opened = false;
      String attemptedMode = 'local';
      final lanProbeTimeout = _activeNetworkTransport == 'cellular'
          ? const Duration(milliseconds: 750)
          : const Duration(milliseconds: 1500);

      final winningLanIp = await _raceLocalHealth(
        pc,
        timeout: lanProbeTimeout,
      );
      if (myGen != _connectGen) return false;
      if (winningLanIp != null) {
        _activeLanIp = winningLanIp;
        opened = await _openSocketUri(
          Uri.parse('ws://$winningLanIp:${pc.port}/ws'),
          'Connecting via Local LAN...',
          expectedGen: myGen,
          timeout: const Duration(milliseconds: 2200),
        );
        if (myGen != _connectGen) return false;
        attemptedMode = 'local';
      }

      if (!opened && _globalWsUrl.isNotEmpty && _isValidGlobalWsUrl(_globalWsUrl)) {
        opened = await _openSocketUri(
          Uri.parse(_wsWithPath(_globalWsUrl, '/ws')),
          'Connecting via Global Cloud...',
          expectedGen: myGen,
          timeout: const Duration(milliseconds: 6000),
        );
        if (myGen != _connectGen) return false;
        attemptedMode = 'global';
      }

      if (!opened && _firebaseDbUrl.isNotEmpty) {
        _status = ConnectionStatus.connecting;
        _statusMessage = 'Syncing latest cloud address...';
        notifyListeners();

        final fetched = await _fetchEndpointsFromFirebase(force: true);
        if (myGen != _connectGen) return false;
        if (fetched && _pairedPc != null) {
          pc = _pairedPc!;
          final newLanIp = await _raceLocalHealth(
            pc,
            timeout: lanProbeTimeout,
          );
          if (myGen != _connectGen) return false;
          if (newLanIp != null) {
            _activeLanIp = newLanIp;
            opened = await _openSocketUri(
              Uri.parse('ws://$newLanIp:${pc.port}/ws'),
              'Connecting via Local LAN...',
              expectedGen: myGen,
              timeout: const Duration(milliseconds: 2200),
            );
            if (myGen != _connectGen) return false;
            attemptedMode = 'local';
          }
          if (!opened && _globalWsUrl.isNotEmpty && _isValidGlobalWsUrl(_globalWsUrl)) {
            opened = await _openSocketUri(
              Uri.parse(_wsWithPath(_globalWsUrl, '/ws')),
              'Connecting via Global Cloud...',
              expectedGen: myGen,
              timeout: const Duration(milliseconds: 6000),
            );
            if (myGen != _connectGen) return false;
            attemptedMode = 'global';
          }
        }
      }

      if (myGen != _connectGen) {
        return false;
      }

      if (!opened) {
        unawaited(_probeUnlockPort8769());
        _scheduleAutoReconnect();
        return false;
      }

      _connectionMode = attemptedMode;
      _handshakeCompleter = Completer<bool>();
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final helloPacket = await _security.encryptPayload(
        aesKeyBytes: _sharedKeyBytes!,
        data: {'action': 'hello', 'ts': nowSec},
        aadText: _deviceId!,
      );
      if (myGen != _connectGen) {
        return false;
      }
      _channel?.sink.add(
        jsonEncode({
          'type': 'auth',
          'device_id': _deviceId,
          'packet': helloPacket,
        }),
      );
      var ok = await _awaitHandshake();
      if (myGen != _connectGen) {
        return false;
      }
      // If LAN auth handshake failed, immediately try Global Cloud before waiting for retry
      final stillRateLimited = _rateLimitedUntil != null &&
          DateTime.now().isBefore(_rateLimitedUntil!);
      if (!ok &&
          !stillRateLimited &&
          attemptedMode == 'local' &&
          _globalWsUrl.isNotEmpty &&
          _isValidGlobalWsUrl(_globalWsUrl) &&
          _appServiceEnabled &&
          !_manualDisconnect) {
        final cloudOpened = await _openSocketUri(
          Uri.parse(_wsWithPath(_globalWsUrl, '/ws')),
          'Fallback to Global Cloud...',
          expectedGen: myGen,
          timeout: const Duration(milliseconds: 6000),
        );
        if (myGen != _connectGen) return false;
        if (cloudOpened) {
          _connectionMode = 'global';
          _handshakeCompleter = Completer<bool>();
          final fbPacket = await _security.encryptPayload(
            aesKeyBytes: _sharedKeyBytes!,
            data: {
              'action': 'hello',
              'ts': DateTime.now().millisecondsSinceEpoch ~/ 1000,
            },
            aadText: _deviceId!,
          );
          if (myGen != _connectGen) return false;
          _channel?.sink.add(
            jsonEncode({
              'type': 'auth',
              'device_id': _deviceId,
              'packet': fbPacket,
            }),
          );
          ok = await _awaitHandshake();
          if (myGen != _connectGen) return false;
        }
      }
      if (!ok &&
          attemptedMode == 'global' &&
          _firebaseDbUrl.isNotEmpty &&
          _appServiceEnabled &&
          !_manualDisconnect &&
          (_rateLimitedUntil == null ||
              !DateTime.now().isBefore(_rateLimitedUntil!))) {
        final prevCloud = _globalWsUrl;
        final fetched = await _fetchEndpointsFromFirebase(force: true);
        if (myGen != _connectGen) return false;
        if (fetched &&
            _globalWsUrl.isNotEmpty &&
            _globalWsUrl != prevCloud &&
            _isValidGlobalWsUrl(_globalWsUrl)) {
          final retryOpened = await _openSocketUri(
            Uri.parse(_wsWithPath(_globalWsUrl, '/ws')),
            'Retrying updated Global Cloud...',
            expectedGen: myGen,
            timeout: const Duration(milliseconds: 6000),
          );
          if (myGen != _connectGen) return false;
          if (retryOpened) {
            _connectionMode = 'global';
            _handshakeCompleter = Completer<bool>();
            final retryPacket = await _security.encryptPayload(
              aesKeyBytes: _sharedKeyBytes!,
              data: {
                'action': 'hello',
                'ts': DateTime.now().millisecondsSinceEpoch ~/ 1000,
              },
              aadText: _deviceId!,
            );
            if (myGen != _connectGen) return false;
            _channel?.sink.add(
              jsonEncode({
                'type': 'auth',
                'device_id': _deviceId,
                'packet': retryPacket,
              }),
            );
            ok = await _awaitHandshake();
            if (myGen != _connectGen) return false;
          }
        }
      }
      if (!ok && (_reconnectTimer == null || !_reconnectTimer!.isActive)) {
        _scheduleAutoReconnect();
      }
      return ok;
    } catch (_) {
      if (myGen != _connectGen) {
        return false;
      }
      _status = ConnectionStatus.offline;
      _statusMessage = 'Reconnecting...';
      _closeSocketOnly(notify: true);
      _scheduleAutoReconnect();
      return false;
    } finally {
      if (myGen == _connectGen) {
        _isConnecting = false;
        _connectingStartedAt = null;
      }
    }
  }

  void _startLocalReturnProbe() {
    _localProbeTimer?.cancel();
    if (!_appServiceEnabled || _connectionMode != 'global' || _pairedPc == null) {
      return;
    }
    final probeInterval = _activeNetworkTransport == 'cellular'
        ? const Duration(seconds: 15)
        : const Duration(seconds: 6);
    _localProbeTimer = Timer.periodic(probeInterval, (_) async {
      if (!_appServiceEnabled ||
          _manualDisconnect ||
          !isOnline ||
          _connectionMode != 'global' ||
          _transferState.active ||
          _vlcCinemaActive ||
          _phoneCameraActive ||
          _pcScreenActive ||
          _isConnecting) {
        return;
      }
      final pc = _pairedPc;
      if (pc == null) return;
      final timeout = _activeNetworkTransport == 'cellular'
          ? const Duration(milliseconds: 750)
          : const Duration(milliseconds: 1200);
      if (await _raceLocalHealth(pc, timeout: timeout) != null) {
        _localProbeTimer?.cancel();
        _closeSocketOnly(notify: false, stopActiveMedia: false);
        unawaited(connectToSavedPc(supersede: true));
      }
    });
  }

  void _scheduleAutoReconnect() {
    if (!_appServiceEnabled ||
        _gameModeSuspended ||
        _manualDisconnect ||
        _pairedPc == null ||
        isOnline) {
      return;
    }
    _reconnectTimer?.cancel();
    unawaited(
      _updateKeepAliveNotification(
        _bootMode
            ? '${_pairedPc!.pcName} at Login Screen'
            : 'Reconnecting to ${_pairedPc!.pcName}...',
      ),
    );
    const backoffSeconds = [2, 4, 8, 15];
    var delaySec = backoffSeconds[_reconnectAttempts.clamp(0, backoffSeconds.length - 1)];
    if (_reconnectAttempts < backoffSeconds.length - 1) {
      _reconnectAttempts++;
    }
    final rlUntil = _rateLimitedUntil;
    if (rlUntil != null) {
      final rem = rlUntil.difference(DateTime.now()).inSeconds;
      if (rem > 0) {
        delaySec = rem.clamp(delaySec, 60);
      } else {
        _rateLimitedUntil = null;
      }
    }
    _reconnectTimer = Timer(Duration(seconds: delaySec), () {
      _recoverStuckLocks();
      if (_appServiceEnabled &&
          !_manualDisconnect &&
          !isOnline &&
          _pairedPc != null) {
        unawaited(connectToSavedPc());
      }
    });
  }

  Future<void> setFeatureToggle(String feature, bool enabled) async {
    if (!isOnline) {
      return;
    }
    _toggles[feature] = enabled;
    notifyListeners();
    if (feature == 'clipboard_sync' && enabled) {
      await _seedInitialClipboard();
    }
    await _sendEncrypted({
      'action': 'set_toggle',
      'feature': feature,
      'enabled': enabled,
    });
  }

  Future<void> refreshSettings() async {
    if (!isOnline) {
      return;
    }
    await _sendEncrypted({'action': 'get_settings'});
  }

  Future<void> refreshWallpaper() async {
    if (!isOnline) {
      return;
    }
    await _sendEncrypted({'action': 'get_wallpaper'});
  }

  Future<void> syncPhoneClipboardNow({bool force = false}) async {
    if (!_appServiceEnabled ||
        _checkingClipboard ||
        !isOnline ||
        !_isAppInForeground) {
      return;
    }
    if (_toggles['clipboard_sync'] != true || !getBgPref('bg_auto_copy')) {
      return;
    }

    _checkingClipboard = true;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text ?? '';
      if (text.isEmpty || text.length > _maxClipboardChars) {
        return;
      }
      if (!force && text == _lastSyncedClipboardText) {
        return;
      }

      _lastSyncedClipboardText = text;
      _lastSyncDirection = 'Phone -> PC';
      notifyListeners();

      await _sendEncrypted({
        'action': 'clipboard_push',
        'text': text,
        'auto': !force,
      });
    } catch (_) {
    } finally {
      _checkingClipboard = false;
    }
  }

  Future<void> pushClipboardToPc(String text) async {
    if (!isOnline || text.isEmpty) {
      return;
    }
    _lastSyncedClipboardText = text;
    _lastSyncDirection = 'Phone -> PC';
    notifyListeners();
    await _sendEncrypted({
      'action': 'clipboard_push',
      'text': text,
      'auto': false,
    });
  }

  Future<void> pullClipboardFromPc() async {
    if (!isOnline) {
      return;
    }
    await _sendEncrypted({'action': 'clipboard_pull'});
  }

  Future<void> sendMediaCommand(String command) async {
    if (!isOnline) {
      return;
    }
    await _sendEncrypted({
      'action': 'media_control',
      'command': command,
    });
  }

  Future<(bool, String)> sendPowerCommand(String command) async {
    if (!isOnline) {
      return (false, 'Laptop is offline');
    }
    if (!_appServiceEnabled) {
      return (false, 'All Connect service is turned off');
    }
    if (_toggles['power_lock_control'] == false) {
      return (false, 'Power & Lock Control is disabled in Settings');
    }
    final prev = _powerAckCompleter;
    if (prev != null && !prev.isCompleted) {
      prev.complete((false, 'Superseded by newer power command'));
    }
    final completer = Completer<(bool, String)>();
    _powerAckCompleter = completer;
    await _sendEncrypted({
      'action': 'power_control',
      'command': command,
    });
    try {
      return await completer.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () => (false, 'No response from laptop for "$command"'),
      );
    } finally {
      if (identical(_powerAckCompleter, completer)) {
        _powerAckCompleter = null;
      }
    }
  }

  Future<void> sendMouseMove(int dx, int dy) async {
    if (!isOnline || (dx == 0 && dy == 0)) {
      return;
    }
    _pendingMouseDx += dx;
    _pendingMouseDy += dy;
    _mouseCoalesceTimer ??= Timer(const Duration(milliseconds: 22), () {
      _mouseCoalesceTimer = null;
      final outDx = _pendingMouseDx;
      final outDy = _pendingMouseDy;
      _pendingMouseDx = 0;
      _pendingMouseDy = 0;
      if (isOnline && (outDx != 0 || outDy != 0)) {
        unawaited(
          _sendEncrypted({
            'action': 'mouse_move',
            'dx': outDx,
            'dy': outDy,
          }),
        );
      }
    });
  }

  Future<void> sendMouseClick(String button, {bool doubleClick = false}) async {
    if (!isOnline) {
      return;
    }
    if (_pendingMouseDx != 0 || _pendingMouseDy != 0) {
      _mouseCoalesceTimer?.cancel();
      _mouseCoalesceTimer = null;
      final outDx = _pendingMouseDx;
      final outDy = _pendingMouseDy;
      _pendingMouseDx = 0;
      _pendingMouseDy = 0;
      await _sendEncrypted({'action': 'mouse_move', 'dx': outDx, 'dy': outDy});
    }
    await _sendEncrypted({
      'action': 'mouse_click',
      'button': button,
      'double': doubleClick,
    });
  }

  Future<void> sendMouseButton(String button, String state) async {
    if (!isOnline) {
      return;
    }
    if (_pendingMouseDx != 0 || _pendingMouseDy != 0) {
      _mouseCoalesceTimer?.cancel();
      _mouseCoalesceTimer = null;
      final outDx = _pendingMouseDx;
      final outDy = _pendingMouseDy;
      _pendingMouseDx = 0;
      _pendingMouseDy = 0;
      await _sendEncrypted({'action': 'mouse_move', 'dx': outDx, 'dy': outDy});
    }
    await _sendEncrypted({
      'action': 'mouse_button',
      'button': button,
      'state': state,
    });
  }

  Future<void> sendMouseScroll(int delta) async {
    if (!isOnline || delta == 0) {
      return;
    }
    _pendingScrollDelta += delta;
    _scrollCoalesceTimer ??= Timer(const Duration(milliseconds: 22), () {
      _scrollCoalesceTimer = null;
      final outDelta = _pendingScrollDelta;
      _pendingScrollDelta = 0;
      if (isOnline && outDelta != 0) {
        unawaited(
          _sendEncrypted({
            'action': 'mouse_scroll',
            'delta': outDelta,
          }),
        );
      }
    });
  }

  Future<void> sendKeyboardText(String text) async {
    if (!isOnline || text.isEmpty) {
      return;
    }
    await _sendEncrypted({
      'action': 'keyboard_text',
      'text': text,
    });
  }

  Future<void> sendKeyboardKey(String key) async {
    if (!isOnline || key.isEmpty) {
      return;
    }
    await _sendEncrypted({
      'action': 'keyboard_key',
      'key': key,
    });
  }

  Future<void> _consumePendingSharedLink() async {
    if (!_appServiceEnabled) return;
    try {
      final pending = await _nativeChannel.invokeMethod<String>(
        'consumePendingSharedLink',
      );
      if (pending != null && pending.trim().isNotEmpty) {
        await sendLinkHandoff(pending);
      }
    } catch (_) {}
  }

  Future<void> _flushQueuedLinkHandoff() async {
    final queued = _queuedSharedLink;
    if (queued != null && queued.isNotEmpty) {
      _queuedSharedLink = null;
      await sendLinkHandoff(queued);
    }
    await _consumePendingSharedLink();
  }

  Future<bool> sendLinkHandoff(
    String rawText, {
    int positionSec = 0,
  }) async {
    if (!_appServiceEnabled) {
      _emitFeedback('Turn ON All Connect in Settings first');
      return false;
    }

    final trimmed = rawText.trim();
    if (trimmed.isEmpty) return false;

    final match = RegExp(r'https?://[^\s<>"\x27]+', caseSensitive: false)
        .firstMatch(trimmed);
    var url = '';
    if (match != null) {
      url = match.group(0)!.replaceAll(RegExp(r'[.,);\]>"\x27]+$'), '');
    } else if (!trimmed.contains(' ') &&
        RegExp(r'^(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}(?:/[^\s]*)?$')
            .hasMatch(trimmed)) {
      url = 'https://$trimmed';
    }
    if (url.isEmpty) {
      _emitFeedback('Please enter or share a valid link');
      return false;
    }

    if (!isOnline) {
      _queuedSharedLink = url;
      _emitFeedback('Link queued — opening on PC once connected');
      if (_pairedPc != null && !_isConnecting && !_manualDisconnect) {
        unawaited(connectToSavedPc(userInitiated: true));
      }
      return false;
    }

    if (_toggles['link_handoff'] == false) {
      _emitFeedback('Link Handoff is OFF in Settings');
      return false;
    }

    await _sendEncrypted({
      'action': 'link_handoff',
      'url': url,
      if (positionSec > 0) 'position_sec': positionSec,
    });
    return true;
  }

  Future<void> _closeMirrorSocket() async {
    await _mirrorSub?.cancel();
    _mirrorSub = null;
    final sock = _mirrorSocket;
    _mirrorSocket = null;
    if (sock != null) {
      try {
        await sock.close().timeout(const Duration(milliseconds: 300));
      } catch (_) {}
    }
  }

  Future<void> _startBinaryMirrorStream() async {
    await _closeMirrorSocket();
    final key = _sharedKeyBytes;
    final devId = _deviceId;
    if (_globalWsUrl.isEmpty || key == null || devId == null) return;
    try {
      final hmacHeaders = await _security.buildHmacHeaders(
        method: 'GET',
        pathOnly: '/stream/mirror',
        deviceId: devId,
        sharedKeyBytes: key,
      );
      final uri = Uri.parse(_wsWithPath(_globalWsUrl, '/stream/mirror'));
      final sock = await WebSocket.connect(
        uri.toString(),
        headers: hmacHeaders,
        compression: CompressionOptions.compressionOff,
      ).timeout(const Duration(seconds: 7));
      sock.pingInterval = const Duration(seconds: 15);
      _mirrorSocket = sock;
      _pcScreenActive = true;
      _pcScreenStatusMessage = 'Live (Cloud Binary)';
      notifyListeners();

      _mirrorSub = sock.listen(
        (data) {
          if (data is String) {
            try {
              final decoded = jsonDecode(data);
              if (decoded is Map && decoded['type'] == 'mirror_meta') {
                final w = (decoded['w'] as num?)?.toInt() ?? 0;
                final h = (decoded['h'] as num?)?.toInt() ?? 0;
                if (w > 0 && h > 0) {
                  _pcScreenWidth = w;
                  _pcScreenHeight = h;
                  notifyListeners();
                }
              }
            } catch (_) {}
          } else if (data is List<int> && data.isNotEmpty) {
            final wasActive = _pcScreenActive;
            _pcScreenActive = true;
            pcScreenFrameNotifier.value =
                data is Uint8List ? data : Uint8List.fromList(data);
            try {
              _mirrorSocket?.add('a');
            } catch (_) {}
            if (!wasActive) {
              notifyListeners();
            }
          }
        },
        onError: (_) {
          _pcScreenActive = false;
          _pcScreenStatusMessage = 'Mirror stream interrupted';
          notifyListeners();
        },
        onDone: () {
          if (_mirrorSocket != null) {
            _mirrorSocket = null;
            _pcScreenActive = false;
            _pcScreenStatusMessage = 'Mirror stream disconnected';
            notifyListeners();
          }
        },
      );
    } catch (_) {
      _pcScreenStatusMessage = 'Mirror connection failed — retrying via WS';
      await _sendEncrypted({
        'action': 'pc_screen_start',
        'max_width': 1024,
        'quality': 52,
      });
    }
  }

  Future<void> startPcScreenStream({
    int maxWidth = 1280,
    int quality = 60,
  }) async {
    if (!_appServiceEnabled) {
      _emitFeedback('Turn ON All Connect in Settings first');
      return;
    }
    if (!isOnline) {
      _pcScreenActive = false;
      _pcScreenStatusMessage = 'Laptop is offline';
      notifyListeners();
      return;
    }
    if (_toggles['remote_pc_on_phone'] == false) {
      _pcScreenActive = false;
      _pcScreenStatusMessage = 'PC Screen on Phone is OFF in Settings';
      notifyListeners();
      return;
    }
    if (_connectionMode == 'global' && _globalWsUrl.isNotEmpty) {
      _pcScreenStatusMessage = 'Starting Cloud 5G mirror stream...';
      notifyListeners();
      await _startBinaryMirrorStream();
      return;
    }
    await _closeMirrorSocket();
    _pcScreenStatusMessage = 'Starting PC screen stream...';
    notifyListeners();
    await _sendEncrypted({
      'action': 'pc_screen_start',
      'max_width': maxWidth,
      'quality': quality,
    });
  }

  Future<void> stopPcScreenStream() async {
    _pcScreenActive = false;
    pcScreenFrameNotifier.value = null;
    notifyListeners();
    await _closeMirrorSocket();
    if (isOnline) {
      await _sendEncrypted({'action': 'pc_screen_stop'});
    }
  }

  Future<void> sendPcScreenInput(JsonMap payload) async {
    if (!isOnline || !_appServiceEnabled) return;
    await _sendEncrypted({
      'action': 'pc_screen_input',
      ...payload,
    });
  }

  Future<(int, JsonMap?)> _signedHttpJson({
    required String baseUrl,
    required String method,
    required String pathOnly,
    Map<String, String>? query,
    JsonMap? body,
    Duration timeout = const Duration(seconds: 7),
  }) async {
    final key = _sharedKeyBytes;
    final devId = _deviceId;
    if (baseUrl.isEmpty || key == null || devId == null || devId.isEmpty) {
      return (0, null);
    }
    final cleanBase = _normalizeHttpBaseUrl(baseUrl);
    final cleanPath = pathOnly.startsWith('/') ? pathOnly : '/$pathOnly';
    HttpClient? client;
    try {
      final hmacHdrs = await _security.buildHmacHeaders(
        method: method,
        pathOnly: cleanPath,
        deviceId: devId,
        sharedKeyBytes: key,
      );
      var uri = Uri.parse('$cleanBase$cleanPath');
      if (query != null && query.isNotEmpty) {
        uri = uri.replace(queryParameters: query);
      }
      client = HttpClient()..connectionTimeout = timeout;
      final req = await client.openUrl(method.toUpperCase(), uri).timeout(timeout);
      hmacHdrs.forEach(req.headers.set);
      if (body != null) {
        final rawBody = utf8.encode(jsonEncode(body));
        req.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
        req.contentLength = rawBody.length;
        req.add(rawBody);
      }
      final resp = await req.close().timeout(timeout);
      final rawText =
          await resp.transform(utf8.decoder).join().timeout(timeout);
      JsonMap? decodedMap;
      if (rawText.trim().isNotEmpty) {
        try {
          final parsed = jsonDecode(rawText);
          if (parsed is Map) decodedMap = Map<String, dynamic>.from(parsed);
        } catch (_) {}
      }
      return (resp.statusCode, decodedMap);
    } catch (_) {
      return (0, null);
    } finally {
      client?.close(force: true);
    }
  }

  Future<List<JsonMap>> fetchPcRoots() async {
    if (!isOnline || !_appServiceEnabled) return const [];
    final base = activeHttpBaseUrl;
    if (_connectionMode == 'global' && base.isNotEmpty) {
      final (st, data) = await _signedHttpJson(
        baseUrl: base,
        method: 'GET',
        pathOnly: '/files/roots',
      );
      if (st == 200 && data != null && data['ok'] == true) {
        final raw = data['roots'];
        if (raw is List) {
          return raw
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      }
    }

    final completer = Completer<List<JsonMap>>();
    _pcFsRootsCompleter = completer;
    await _sendEncrypted({'action': 'pc_fs_roots'});
    try {
      return await completer.future.timeout(const Duration(seconds: 8));
    } catch (_) {
      if (base.isNotEmpty) {
        final (st, data) = await _signedHttpJson(
          baseUrl: base,
          method: 'GET',
          pathOnly: '/files/roots',
        );
        if (st == 200 && data != null && data['roots'] is List) {
          return (data['roots'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      }
      return const [];
    } finally {
      if (identical(_pcFsRootsCompleter, completer)) {
        _pcFsRootsCompleter = null;
      }
    }
  }

  Future<JsonMap> listPcDirectory(String path) async {
    if (!isOnline || !_appServiceEnabled) {
      return {'ok': false, 'message': 'Laptop is offline'};
    }
    final base = activeHttpBaseUrl;
    if (_connectionMode == 'global' && base.isNotEmpty) {
      final (st, data) = await _signedHttpJson(
        baseUrl: base,
        method: 'GET',
        pathOnly: '/files/list',
        query: path.isNotEmpty ? {'path': path} : null,
      );
      if (data != null && (st == 200 || data['ok'] == true)) {
        return data;
      }
    }

    final reqId = 'pcfs-${DateTime.now().microsecondsSinceEpoch}';
    final completer = Completer<JsonMap>();
    _pcFsListCompleters[reqId] = completer;
    await _sendEncrypted({
      'action': 'pc_fs_list',
      'req_id': reqId,
      'path': path,
    });
    try {
      return await completer.future.timeout(const Duration(seconds: 10));
    } catch (_) {
      if (base.isNotEmpty) {
        final (st, data) = await _signedHttpJson(
          baseUrl: base,
          method: 'GET',
          pathOnly: '/files/list',
          query: path.isNotEmpty ? {'path': path} : null,
        );
        if (data != null && st == 200) return data;
      }
      return {'ok': false, 'message': 'Request timed out'};
    } finally {
      _pcFsListCompleters.remove(reqId);
    }
  }

  Future<Uint8List?> fetchPcThumbBytes(String path, {int maxPx = 220}) async {
    if (!isOnline || !_appServiceEnabled || path.isEmpty) return null;
    final reqId = 'pcthumb-${DateTime.now().microsecondsSinceEpoch}';
    final completer = Completer<JsonMap>();
    _pcFsThumbCompleters[reqId] = completer;
    await _sendEncrypted({
      'action': 'pc_fs_thumb',
      'req_id': reqId,
      'path': path,
      'max_px': maxPx,
    });
    try {
      final res = await completer.future.timeout(const Duration(seconds: 8));
      if (res['ok'] == true) {
        final b64 = (res['image_b64'] as String?) ?? '';
        if (b64.isNotEmpty) {
          return base64Decode(b64);
        }
      }
    } catch (_) {
    } finally {
      _pcFsThumbCompleters.remove(reqId);
    }
    return null;
  }

  Future<void> downloadPcFiles(List<String> paths) async {
    if (!isOnline || !_appServiceEnabled || paths.isEmpty) return;
    if (_toggles['file_sharing'] == false) {
      _emitFeedback('File Sharing is OFF in Settings');
      return;
    }
    await _syncNativeTransferConfig();
    final base = activeHttpBaseUrl;
    if (_connectionMode == 'global') {
      if (base.isEmpty || _deviceId == null || _pairedPc == null) {
        _emitFeedback('Cloud download unavailable right now');
        return;
      }
      try {
        final started = await _nativeChannel.invokeMethod<bool>(
          'downloadFilesHttp',
          {
            'paths': paths,
            'baseUrl': base,
            'deviceId': _deviceId,
            'sharedKey': _pairedPc!.sharedKeyB64,
            'pcName': _pairedPc!.pcName,
          },
        );
        if (started == true) return;
        _emitFeedback('Could not start Cloud download. Try again.');
        return;
      } catch (e) {
        _emitFeedback('Cloud download failed: $e');
        return;
      }
    }
    await _sendEncrypted({
      'action': 'pc_fs_download',
      'paths': paths,
    });
  }

  Future<({String streamUrl, List<Map<String, String>> subtitles})>
      resolveSignedCinemaMedia({bool forceRefresh = false}) async {
    final fallbackUrl = activeVlcCinemaStreamUrl;
    final fallbackSubs = List<Map<String, String>>.from(_vlcCinemaSubtitles);
    if (_connectionMode == 'local' && _vlcCinemaStreamUrl.isNotEmpty) {
      String rewriteLanHost(String rawUrl) {
        if (_activeLanIp.isEmpty || rawUrl.isEmpty) return rawUrl;
        final parsed = Uri.tryParse(rawUrl);
        if (parsed == null || parsed.host.isEmpty) return rawUrl;
        if (parsed.host == _activeLanIp) return rawUrl;
        return parsed.replace(host: _activeLanIp).toString();
      }

      final directUrl = rewriteLanHost(_vlcCinemaStreamUrl);
      final directUri = Uri.tryParse(directUrl);
      final host = (directUri?.host ?? '').trim();
      final port =
          (directUri != null && directUri.port > 0) ? directUri.port : 8768;

      if (host.isNotEmpty) {
        var port8768Ok = false;
        Socket? probe;
        try {
          probe = await Socket.connect(
            host,
            port,
            timeout: const Duration(milliseconds: 400),
          );
          port8768Ok = true;
        } catch (_) {
          port8768Ok = false;
        } finally {
          try {
            probe?.destroy();
          } catch (_) {}
        }

        if (port8768Ok) {
          final rewrittenSubs = fallbackSubs
              .map((s) => {
                    'name': s['name'] ?? 'Subtitle',
                    'url': rewriteLanHost(s['url'] ?? ''),
                  })
              .toList();
          return (streamUrl: directUrl, subtitles: rewrittenSubs);
        }
      }
    }
    final base = activeHttpBaseUrl;
    final mediaId = _vlcCinemaMediaId;

    if (!isOnline ||
        base.isEmpty ||
        mediaId.isEmpty ||
        _sharedKeyBytes == null ||
        _deviceId == null) {
      return (streamUrl: fallbackUrl, subtitles: fallbackSubs);
    }

    String tok = '';
    final exp = _scopedCinemaExpiresAt;
    if (!forceRefresh &&
        _scopedCinemaToken.isNotEmpty &&
        _scopedCinemaMediaId == mediaId &&
        _scopedCinemaBaseUrl == base &&
        exp != null &&
        exp.isAfter(DateTime.now().add(const Duration(seconds: 90)))) {
      tok = _scopedCinemaToken;
    } else {
      final (st, data) = await _signedHttpJson(
        baseUrl: base,
        method: 'POST',
        pathOnly: '/auth/token',
        body: {
          'scope': 'cinema',
          'target': mediaId,
          'ttl': 14400,
        },
        timeout: const Duration(seconds: 6),
      );
      if (st == 200 && data != null && data['ok'] == true) {
        final minted = (data['token'] ?? '').toString().trim();
        final ttl = (data['expires_in'] as num?)?.toInt() ?? 14400;
        if (minted.isNotEmpty) {
          tok = minted;
          _scopedCinemaToken = minted;
          _scopedCinemaMediaId = mediaId;
          _scopedCinemaBaseUrl = base;
          _scopedCinemaExpiresAt = DateTime.now().add(Duration(seconds: ttl));
        }
      }
    }

    if (tok.isEmpty) {
      return (streamUrl: fallbackUrl, subtitles: fallbackSubs);
    }

    final cleanBase = _normalizeHttpBaseUrl(base);
    final qTok = Uri.encodeQueryComponent(tok);
    final streamUrl = '$cleanBase/cinema/stream/$mediaId?token=$qTok';
    final signedSubs = <Map<String, String>>[];
    for (var i = 0; i < _vlcCinemaSubtitles.length; i++) {
      final orig = _vlcCinemaSubtitles[i];
      signedSubs.add({
        'name': orig['name'] ?? 'Subtitle ${i + 1}',
        'url': '$cleanBase/cinema/sub/$i?token=$qTok',
      });
    }
    return (streamUrl: streamUrl, subtitles: signedSubs);
  }

  Future<void> runMacro(
    String macroType,
    String value, {
    String label = '',
  }) async {
    if (!isOnline || !_appServiceEnabled) {
      _emitFeedback('Laptop is offline');
      return;
    }
    if (_toggles['macro_deck'] == false) {
      _emitFeedback('Macro Deck is OFF in Settings');
      return;
    }
    await _sendEncrypted({
      'action': 'macro_run',
      'macro_type': macroType,
      'value': value,
      'label': label,
    });
  }

  Future<void> sendKeyboardShortcut(List<String> keys) async {
    if (!isOnline || keys.isEmpty) {
      return;
    }
    await _sendEncrypted({
      'action': 'keyboard_shortcut',
      'keys': keys,
    });
  }

  Future<bool> startDocCapture(String mode) async {
    try {
      final ok = await _nativeChannel.invokeMethod<bool>(
        'startDocCapture',
        {'mode': mode},
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> sendDocScanResult({
    required String mode,
    required String filename,
    required String dataB64,
    String previewB64 = '',
    bool copyClipboard = true,
  }) async {
    if (!isOnline || !_appServiceEnabled) {
      _emitFeedback('Laptop is offline');
      return;
    }
    if (dataB64.isEmpty) return;
    await _sendEncrypted({
      'action': 'doc_scan_result',
      'mode': mode,
      'filename': filename,
      'data_b64': dataB64,
      'preview_b64': previewB64,
      'copy_clipboard': copyClipboard,
    });
  }

  Future<bool> sendOcrResult(String text) async {
    if (!isOnline || !_appServiceEnabled) {
      _emitFeedback('Laptop is offline');
      return false;
    }
    if (text.trim().isEmpty) return false;
    try {
      await _sendEncrypted({
        'action': 'ocr_result',
        'text': text.trim(),
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<String> setPresentationMode({
    required bool active,
    bool laser = false,
    bool recenter = false,
    bool useSensor = true,
  }) async {
    if (!active || !laser) {
      _pendingLaserNx = null;
      _pendingLaserNy = null;
    }
    try {
      final mode = await _nativeChannel.invokeMethod<dynamic>('setPresentationMode', {
        'active': active,
        'laser': laser,
        'recenter': recenter,
        'useSensor': useSensor,
      });
      return mode?.toString() ?? 'gyro';
    } catch (_) {
      return 'none';
    }
  }

  Future<void> nudgePresentationLaser(double dx, double dy) async {
    if (!isOnline || !_appServiceEnabled) return;
    try {
      await _nativeChannel.invokeMethod<bool>('nudgePresentationLaser', {
        'dx': dx,
        'dy': dy,
      });
    } catch (_) {}
  }

  void _queueLaserMove(double nx, double ny) {
    if (!isOnline || !_appServiceEnabled) return;
    _pendingLaserNx = nx;
    _pendingLaserNy = ny;
    if (_laserSending) return;
    unawaited(_flushLaserMoves());
  }

  Future<void> _flushLaserMoves() async {
    _laserSending = true;
    try {
      while (_pendingLaserNx != null &&
          _pendingLaserNy != null &&
          isOnline &&
          _appServiceEnabled) {
        final lastSent = _lastLaserSentAt;
        if (lastSent != null) {
          final elapsedMs = DateTime.now().difference(lastSent).inMilliseconds;
          if (elapsedMs < 22) {
            await Future<void>.delayed(Duration(milliseconds: 22 - elapsedMs));
          }
        }
        if (_pendingLaserNx == null ||
            _pendingLaserNy == null ||
            !isOnline ||
            !_appServiceEnabled) {
          break;
        }
        final nx = _pendingLaserNx!;
        final ny = _pendingLaserNy!;
        _pendingLaserNx = null;
        _pendingLaserNy = null;
        _lastLaserSentAt = DateTime.now();
        await _sendEncrypted({
          'action': 'presentation_cmd',
          'cmd': 'laser_move',
          'nx': nx,
          'ny': ny,
        });
      }
    } finally {
      _laserSending = false;
    }
  }

  Future<void> sendVlcCinemaCommand(String cmd, {num? val}) async {
    if (!isOnline || !_appServiceEnabled) return;
    final payload = <String, dynamic>{
      'action': 'vlc_cinema_control',
      'cmd': cmd,
    };
    if (val != null) payload['val'] = val;
    await _sendEncrypted(payload);
  }

  Future<void> attachVlcCinema() => sendVlcCinemaCommand('attach');

  Future<void> detachVlcCinema() => sendVlcCinemaCommand('detach');

  Future<void> lockPcScreenOff() async {
    await sendVlcCinemaCommand('lock_pc');
  }

  Future<void> _checkUnlockNotEnrolledError(String errMsg) async {
    final lower = errMsg.toLowerCase();
    if (lower.contains('not enrolled') ||
        lower.contains('invalidated') ||
        lower.contains('enroll')) {
      if (_unlockEnrolled) {
        _unlockEnrolled = false;
        await _prefsStorage.write(
          key: 'biometric_unlock_enrolled',
          value: 'false',
        );
        notifyListeners();
      }
    }
  }

  Future<JsonMap> enrollBiometricUnlock({bool reset = false}) async {
    if (!isOnline || _pairedPc == null) {
      return {'ok': false, 'message': 'Connect to your laptop first'};
    }
    try {
      final keyRes = await _nativeChannel.invokeMethod<dynamic>(
        'enrollBiometricUnlockKey',
        {'reset': reset},
      );
      if (keyRes is! Map || keyRes['ok'] != true) {
        return {
          'ok': false,
          'message': (keyRes is Map ? keyRes['error']?.toString() : null) ??
              'Could not generate Android Keystore key',
        };
      }
      final spkiB64 = (keyRes['public_key_spki_b64'] ?? '').toString();
      if (spkiB64.isEmpty) {
        return {'ok': false, 'message': 'Empty ECDSA public key'};
      }

      if (_unlockEnrollCompleter != null && !_unlockEnrollCompleter!.isCompleted) {
        _unlockEnrollCompleter!.complete({'ok': false, 'message': 'Superseded'});
      }
      final comp = Completer<JsonMap>();
      _unlockEnrollCompleter = comp;

      final mfg = (_deviceCapabilities['manufacturer'] ?? '').toString().trim();
      final mdl = (_deviceCapabilities['model'] ?? '').toString().trim();
      final combinedName = [mfg, mdl].where((s) => s.isNotEmpty).join(' ').trim();
      final phoneDevName = combinedName.isNotEmpty
          ? combinedName
          : (_deviceCapabilities['device_model'] ??
                  _deviceCapabilities['device_name'] ??
                  '')
              .toString()
              .trim();
      await _sendEncrypted({
        'action': 'enroll_unlock_device',
        'public_key_spki_b64': spkiB64,
        'device_name': phoneDevName.isNotEmpty ? phoneDevName : 'Android Phone',
      });

      return await comp.future.timeout(
        const Duration(seconds: 60),
        onTimeout: () => {
          'ok': false,
          'message': 'Timed out waiting for PC confirmation',
        },
      );
    } catch (e) {
      return {'ok': false, 'message': 'Enrollment failed: $e'};
    }
  }

  void _startBootUnlockReconnectPoll() {
    _bootPollTimer?.cancel();
    var ticks = 0;
    _bootPollTimer = Timer.periodic(const Duration(milliseconds: 1600), (timer) {
      ticks++;
      if (!_appServiceEnabled || isOnline || _manualDisconnect || ticks > 12) {
        timer.cancel();
        if (identical(_bootPollTimer, timer)) _bootPollTimer = null;
        return;
      }
      _reconnectAttempts = 0;
      unawaited(connectToSavedPc());
    });
  }

  Future<(bool, String)> unlockPcWithBiometrics() async {
    final pc = _pairedPc;
    final devId = _deviceId;
    final keyBytes = _sharedKeyBytes;
    if (pc == null || devId == null || devId.isEmpty || keyBytes == null) {
      return (false, 'Pair with your PC first');
    }

    if (!isOnline && _firebaseDbUrl.isNotEmpty) {
      await _fetchEndpointsFromFirebase(force: true);
    }

    final activePc = _pairedPc ?? pc;
    final lanIps = _candidateLanIps(activePc);
    final candidateBases = <String>[];
    void addBase(String b) {
      final norm = _normalizeHttpBaseUrl(b);
      if (norm.isNotEmpty && !candidateBases.contains(norm)) {
        candidateBases.add(norm);
      }
    }

    if (isOnline && _connectionMode == 'local') {
      for (final ip in lanIps) {
        addBase('http://$ip:${activePc.port}');
      }
      for (final ip in lanIps) {
        addBase('http://$ip:8769');
      }
      addBase(_httpsBaseFromWsUrl(_globalWsUrl));
    } else if (isOnline && _connectionMode == 'global') {
      addBase(_httpsBaseFromWsUrl(_globalWsUrl));
      if (_bootUnlockUrl.isNotEmpty) addBase(_bootUnlockUrl);
    } else {
      final winningLanIp = await _raceUnlockLanHealth(
        lanIps,
        timeout: const Duration(milliseconds: 900),
      );
      if (winningLanIp != null) {
        addBase('http://$winningLanIp:8769');
      }
      if (_bootUnlockUrl.isNotEmpty) {
        addBase(_bootUnlockUrl);
      }
      if (winningLanIp != null) {
        addBase('http://$winningLanIp:${activePc.port}');
      }
      addBase(_httpsBaseFromWsUrl(_globalWsUrl));
    }

    final hasEcdsaKey = await _nativeChannel
        .invokeMethod<bool>('hasBiometricUnlockKey')
        .catchError((_) => false);

    String lastError = 'Unlock service unreachable';
    bool anyCandidateResponded = false;
    bool hmacBiometricVerified = false;

    for (final base in candidateBases) {
      final isLocalUrl = base.startsWith('http://');
      final probeTimeout =
          isLocalUrl ? const Duration(seconds: 2) : const Duration(seconds: 6);

      bool candidateResponded = false;
      bool allowHmacFallback = hasEcdsaKey != true;
      JsonMap? helloData;
      if (hasEcdsaKey == true) {
        final (stHello, dataHello) = await _signedHttpJson(
          baseUrl: base,
          method: 'POST',
          pathOnly: '/unlock',
          body: {'mode': 'ecdsa_hello', 'device_id': devId},
          timeout: probeTimeout,
        );
        if (stHello == 0) {
          continue;
        }
        candidateResponded = true;
        anyCandidateResponded = true;
        if (stHello == 200 &&
            dataHello != null &&
            dataHello['ok'] == true &&
            (dataHello['nonce_b64'] ?? '').toString().isNotEmpty) {
          helloData = dataHello;
        } else {
          final errStr = (dataHello?['error'] ?? '').toString();
          final errLower = errStr.toLowerCase();
          if (stHello == 403 && errLower.contains('disabled')) {
            return (false, errStr);
          }
          if (stHello == 429) {
            return (false, errStr.isNotEmpty ? errStr : 'Rate limited. Try shortly.');
          }
          if (stHello == 401 || stHello == 503 || stHello >= 500) {
            lastError =
                errStr.isNotEmpty ? errStr : 'Unlock service error (HTTP $stHello)';
            continue;
          }
          if (stHello == 403 ||
              errLower.contains('not enrolled') ||
              errLower.contains('unknown unlock') ||
              errLower.contains('enroll')) {
            allowHmacFallback = true;
          } else {
            lastError =
                errStr.isNotEmpty ? errStr : 'Unlock challenge rejected (HTTP $stHello)';
            continue;
          }
        }
      }

      if (helloData != null) {
        final nonceB64 = (helloData['nonce_b64'] ?? '').toString();
        final pcId = (helloData['pc_id'] ?? '').toString();
        final ts = (helloData['ts'] as num?)?.toInt() ?? 0;
        final chId = (helloData['challenge_id'] ?? '').toString();
        final Uint8List nonceBytes;
        try {
          nonceBytes = base64Decode(nonceB64);
        } catch (_) {
          lastError = 'Invalid unlock challenge nonce';
          continue;
        }
        final metaBytes = utf8.encode('$pcId$devId$ts');
        final challengeBytes = Uint8List(nonceBytes.length + metaBytes.length)
          ..setRange(0, nonceBytes.length, nonceBytes)
          ..setRange(nonceBytes.length, nonceBytes.length + metaBytes.length, metaBytes);

        final signRes = await _nativeChannel.invokeMethod<dynamic>(
          'signUnlockChallenge',
          {'challenge': challengeBytes, 'pc_name': activePc.pcName},
        );
        if (signRes is! Map || signRes['ok'] != true) {
          final errMsg =
              (signRes is Map ? signRes['error']?.toString() : null) ??
                  'Fingerprint authentication cancelled';
          await _checkUnlockNotEnrolledError(errMsg);
          final lower = errMsg.toLowerCase();
          final shouldFallbackToHmac = lower.contains('strong biometric') ||
              lower.contains('hardware unavailable') ||
              lower.contains('not enrolled') ||
              lower.contains('invalidated');
          if (!shouldFallbackToHmac) {
            return (false, errMsg);
          }
          allowHmacFallback = true;
        } else {
          final sigB64 = (signRes['signature_b64'] ?? '').toString();
          final (stProof, dataProof) = await _signedHttpJson(
            baseUrl: base,
            method: 'POST',
            pathOnly: '/unlock',
            body: {
              'mode': 'ecdsa_proof',
              'challenge_id': chId,
              'signature_b64': sigB64,
              'device_id': devId,
            },
            timeout: const Duration(seconds: 9),
          );
          if (stProof == 200 && dataProof?['ok'] == true) {
            await _onUnlockSucceeded(pc.pcName, wasOffline: !isOnline);
            return (true, 'Unlock signal sent to ${pc.pcName}!');
          }
          final errMsg = (dataProof?['error'] ?? 'Unlock rejected').toString();
          await _checkUnlockNotEnrolledError(errMsg);
          if (stProof == 0 || stProof >= 500 || stProof == 404) {
            lastError = errMsg;
            continue;
          }
          return (false, errMsg);
        }
      }

      if (!allowHmacFallback) {
        continue;
      }

      final healthOk = await _probeHttpHealthUrl(
        '$base/health',
        timeout: probeTimeout,
      );
      if (!healthOk) {
        continue;
      }
      if (!candidateResponded) {
        candidateResponded = true;
        anyCandidateResponded = true;
      }

      if (!hmacBiometricVerified) {
        final promptRes = await _nativeChannel.invokeMethod<dynamic>(
          'verifyBiometricPrompt',
          {
            'pc_name': activePc.pcName,
            'subtitle': !isOnline && bootUnlockReady
                ? 'Verify fingerprint to Boot Unlock Windows'
                : 'Verify fingerprint to unlock ${activePc.pcName}',
          },
        );
        if (promptRes is! Map || promptRes['ok'] != true) {
          final errMsg =
              (promptRes is Map ? promptRes['error']?.toString() : null) ??
                  'Fingerprint authentication cancelled';
          return (false, errMsg);
        }
        hmacBiometricVerified = true;
      }

      final (stUnlock, dataUnlock) = await _signedHttpJson(
        baseUrl: base,
        method: 'POST',
        pathOnly: '/unlock',
        body: {'mode': 'hmac_unlock', 'device_id': devId},
        timeout: const Duration(seconds: 9),
      );
      if (stUnlock == 200 && dataUnlock?['ok'] == true) {
        await _onUnlockSucceeded(pc.pcName, wasOffline: !isOnline);
        return (true, 'Unlock signal sent to ${pc.pcName}!');
      }
      lastError =
          (dataUnlock?['error'] ?? 'Unlock rejected (HTTP $stUnlock)').toString();
      if (stUnlock == 0 ||
          stUnlock >= 500 ||
          stUnlock == 404 ||
          lastError.toLowerCase().contains('unavailable')) {
        continue;
      }
      return (false, lastError);
    }

    if (lanIps.isNotEmpty && !anyCandidateResponded) {
      for (final ip in lanIps.take(4)) {
        Socket? sock;
        StreamIterator<String>? lineIter;
        try {
          sock = await Socket.connect(
            ip,
            8769,
            timeout: const Duration(seconds: 2),
          );
          lineIter = StreamIterator<String>(
            utf8.decoder.bind(sock).transform(const LineSplitter()),
          );
          sock.write('${jsonEncode({'type': 'unlock_hello', 'device_id': devId})}\n');
          await sock.flush();
          if (await lineIter.moveNext().timeout(const Duration(seconds: 4))) {
            final helloResp = jsonDecode(lineIter.current);
            if (helloResp is Map && helloResp['type'] == 'challenge') {
              final nonceB64 = (helloResp['nonce_b64'] ?? '').toString();
              final pcId = (helloResp['pc_id'] ?? '').toString();
              final ts = (helloResp['ts'] as num?)?.toInt() ?? 0;
              final Uint8List nonceBytes;
              try {
                nonceBytes = base64Decode(nonceB64);
              } catch (_) {
                lastError = 'Invalid unlock challenge nonce';
                continue;
              }
              final metaBytes = utf8.encode('$pcId$devId$ts');
              final challengeBytes =
                  Uint8List(nonceBytes.length + metaBytes.length)
                    ..setRange(0, nonceBytes.length, nonceBytes)
                    ..setRange(
                      nonceBytes.length,
                      nonceBytes.length + metaBytes.length,
                      metaBytes,
                    );
              final signRes = await _nativeChannel.invokeMethod<dynamic>(
                'signUnlockChallenge',
                {'challenge': challengeBytes, 'pc_name': activePc.pcName},
              );
              if (signRes is Map && signRes['ok'] == true) {
                final sigB64 = (signRes['signature_b64'] ?? '').toString();
                sock.write('${jsonEncode({'type': 'unlock_proof', 'signature_b64': sigB64})}\n');
                await sock.flush();
                if (await lineIter.moveNext().timeout(const Duration(seconds: 7))) {
                  final fin = jsonDecode(lineIter.current);
                  if (fin is Map && fin['ok'] == true) {
                    await _onUnlockSucceeded(activePc.pcName, wasOffline: !isOnline);
                    return (true, 'Unlock signal sent to ${activePc.pcName}!');
                  }
                  if (fin is Map && (fin['error'] ?? '').toString().isNotEmpty) {
                    lastError = fin['error'].toString();
                    return (false, lastError);
                  }
                }
              } else {
                final errMsg =
                    (signRes is Map ? signRes['error']?.toString() : null) ??
                        'Fingerprint authentication cancelled';
                return (false, errMsg);
              }
            }
          }
        } catch (_) {
        } finally {
          try {
            await lineIter?.cancel();
          } catch (_) {}
          try {
            sock?.destroy();
          } catch (_) {}
        }
      }
    }

    return (false, lastError);
  }

  Future<void> _onUnlockSucceeded(
    String pcName, {
    required bool wasOffline,
  }) async {
    var changed = false;
    if (!_unlockEnrolled) {
      _unlockEnrolled = true;
      await _prefsStorage.write(
        key: 'biometric_unlock_enrolled',
        value: 'true',
      );
      changed = true;
    }
    if (_pcLocked) {
      _pcLocked = false;
      changed = true;
    }
    if (_bootMode) {
      _bootMode = false;
      changed = true;
    }
    if (changed) {
      notifyListeners();
    }
    _emitFeedback('Unlocked $pcName!');
    if (wasOffline) {
      _startBootUnlockReconnectPoll();
    }
  }

  Future<void> sendPresentationCmd(
    String cmd, {
    double? nx,
    double? ny,
  }) async {
    if (!isOnline || !_appServiceEnabled) return;
    if (cmd == 'laser_hide') {
      _pendingLaserNx = null;
      _pendingLaserNy = null;
      var waits = 0;
      while (_laserSending && waits < 10) {
        await Future<void>.delayed(const Duration(milliseconds: 12));
        waits++;
      }
    }
    final payload = <String, dynamic>{
      'action': 'presentation_cmd',
      'cmd': cmd,
    };
    if (nx != null) payload['nx'] = nx;
    if (ny != null) payload['ny'] = ny;
    await _sendEncrypted(payload);
  }

  Future<void> unpair({bool notifyPc = true}) async {
    if (notifyPc && isOnline) {
      try {
        await _sendEncrypted({'action': 'phone_unpaired'});
        await Future<void>.delayed(const Duration(milliseconds: 80));
      } catch (_) {}
    }
    _manualDisconnect = true;
    _connectGen++;
    _isConnecting = false;
    _connectingStartedAt = null;
    _reconnectTimer?.cancel();
    _localProbeTimer?.cancel();
    _bootPollTimer?.cancel();
    _stopFirebaseDeviceWatch();
    _closeSocketOnly(notify: false);
    await _stopKeepAliveService();
    await _security.clearPairedPc();
    await _prefsStorage.delete(key: 'global_ws_url');
    await _prefsStorage.delete(key: 'global_host');
    await _prefsStorage.delete(key: 'global_port');
    await _prefsStorage.delete(key: 'transfer_port');
    await _prefsStorage.delete(key: 'boot_unlock_url');
    await _prefsStorage.delete(key: 'firebase_db_url');
    await _prefsStorage.delete(key: 'biometric_unlock_enrolled');
    await _prefsStorage.delete(key: 'transfer_key');
    await _prefsStorage.delete(key: 'cached_toggles');
    await _prefsStorage.delete(key: 'pc_bt_mac');
    await _prefsStorage.delete(key: 'pc_bt_name');
    try {
      await _nativeChannel.invokeMethod<bool>('clearTransferConfig');
    } catch (_) {}
    _pairedPc = null;
    _sharedKeyBytes = null;
    _activeLanIp = '';
    _globalHost = '';
    _bootUnlockUrl = '';
    _bootMode = false;
    _unlockEnrolled = false;
    _pcBtMac = '';
    _pcBtName = '';
    _pcBtBonded = false;
    _deviceCapabilities = const {};
    _scopedCinemaToken = '';
    _scopedCinemaMediaId = '';
    _toggles = {};
    _adaptiveAiSummary = {};
    _phoneAiState = {};
    _queuedSharedLink = null;
    _laptopWallpaperBytes = null;
    _laptopBatteryPercent = null;
    _laptopIsCharging = false;
    _laptopFiredChargeThresholds.clear();
    _laptopFiredDischargeThresholds.clear();
    _laptopLastChargingState = null;
    _laptopBatterySeeded = false;
    _lastSyncedClipboardText = '';
    _lastSyncedClipboardImageBytes = null;
    _lastSyncDirection = '';
    _lastSentPhoneWallpaperSig = '';
    _lastSentContactsSha = '';
    _lastSentCallLogSha = '';
    _lastContactsSyncAt = null;
    _transferKeyB64 = '';
    _globalWsUrl = '';
    _firebaseDbUrl = _defaultFirebaseDbUrl;
    _recentNotifications.clear();
    _transferState = const TransferProgressState();
    _statusMessage = 'Unpaired';
    notifyListeners();
  }

  void disconnect({bool notify = true}) {
    _manualDisconnect = true;
    _connectGen++;
    _isConnecting = false;
    _connectingStartedAt = null;
    _reconnectTimer?.cancel();
    _localProbeTimer?.cancel();
    _bootPollTimer?.cancel();
    _stopFirebaseDeviceWatch();
    _statusMessage = 'Disconnected';
    _closeSocketOnly(notify: notify);
    unawaited(_stopKeepAliveService());
  }

  void _closeSocketOnly({bool notify = true, bool stopActiveMedia = false}) {
    final pendingPower = _powerAckCompleter;
    _powerAckCompleter = null;
    if (pendingPower != null && !pendingPower.isCompleted) {
      pendingPower.complete((
        false,
        'Connection closed before power acknowledgement',
      ));
    }
    final pendingRoots = _pcFsRootsCompleter;
    _pcFsRootsCompleter = null;
    if (pendingRoots != null && !pendingRoots.isCompleted) {
      pendingRoots.complete(const []);
    }
    for (final c in _pcFsListCompleters.values) {
      if (!c.isCompleted) {
        c.complete({'ok': false, 'items': const [], 'error': 'Connection closed'});
      }
    }
    _pcFsListCompleters.clear();
    for (final c in _pcFsThumbCompleters.values) {
      if (!c.isCompleted) {
        c.complete({'ok': false, 'error': 'Connection closed'});
      }
    }
    _pcFsThumbCompleters.clear();
    final pendingEnroll = _unlockEnrollCompleter;
    _unlockEnrollCompleter = null;
    if (pendingEnroll != null && !pendingEnroll.isCompleted) {
      pendingEnroll.complete({'ok': false, 'message': 'Connection closed'});
    }
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _clipboardTimer?.cancel();
    _clipboardTimer = null;
    _localProbeTimer?.cancel();
    _localProbeTimer = null;
    _subscription?.cancel();
    _subscription = null;
    _channel?.sink.close();
    _channel = null;
    unawaited(_closeMirrorSocket());
    unawaited(_closeWebcamSocket());
    unawaited(_closePhoneScreenSocket());
    _mouseCoalesceTimer?.cancel();
    _mouseCoalesceTimer = null;
    _pendingMouseDx = 0;
    _pendingMouseDy = 0;
    _scrollCoalesceTimer?.cancel();
    _scrollCoalesceTimer = null;
    _pendingScrollDelta = 0;
    _latestScreenArgs = null;
    _latestWebcamBytes = null;
    _finishHandshake(false);
    _status = ConnectionStatus.offline;
    _pcScreenActive = false;
    pcScreenFrameNotifier.value = null;
    _phoneCameraActive = false;
    _phoneCameraTorch = false;
    _vlcCinemaActive = false;
    _vlcCinemaState = 'stopped';
    _vlcCinemaTitle = '';
    _vlcCinemaMediaId = '';
    _vlcCinemaStreamUrl = '';
    _vlcCinemaCloudStreamUrl = '';
    _vlcCinemaSubtitles = const [];
    _vlcCinemaTimeSec = 0.0;
    _vlcCinemaDurationSec = 0.0;
    _vlcCinemaFileSize = 0;
    _vlcNeedsRestart = false;
    if (stopActiveMedia) {
      unawaited(
        _nativeChannel.invokeMethod<bool>('stopScreenCast').catchError((_) => false),
      );
      unawaited(
        _nativeChannel.invokeMethod<bool>('stopPhoneCamera').catchError((_) => false),
      );
    }
    if (notify) {
      notifyListeners();
    }
  }

  Future<bool> _openSocketUri(
    Uri uri,
    String message, {
    required int expectedGen,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    _closeSocketOnly(notify: false);
    _status = ConnectionStatus.connecting;
    _statusMessage = message;
    notifyListeners();

    WebSocketChannel? channel;
    var timedOut = false;
    try {
      final connectFut = WebSocket.connect(
        uri.toString(),
        compression: CompressionOptions.compressionOff,
      );
      unawaited(
        connectFut.then((ws) {
          if (timedOut || expectedGen != _connectGen) {
            try {
              ws.close();
            } catch (_) {}
          }
        }).catchError((_) {}),
      );
      final rawWs = await connectFut.timeout(
        timeout,
        onTimeout: () {
          timedOut = true;
          throw TimeoutException('WebSocket connect timed out');
        },
      );
      if (expectedGen != _connectGen) {
        try {
          await rawWs.close();
        } catch (_) {}
        return false;
      }
      rawWs.pingInterval = const Duration(seconds: 15);
      channel = IOWebSocketChannel(rawWs);
      _channel = channel;
      _lastServerActivity = DateTime.now();
      _subscription = channel.stream.listen(
        _onRawMessage,
        onError: (_) {
          if (!identical(_channel, channel)) return;
          if (_appServiceEnabled) {
            _statusMessage = 'Reconnecting...';
          }
          _closeSocketOnly(notify: true, stopActiveMedia: false);
          _scheduleAutoReconnect();
        },
        onDone: () {
          if (!identical(_channel, channel)) return;
          if (_appServiceEnabled && !_manualDisconnect) {
            _statusMessage = 'Reconnecting...';
          }
          _closeSocketOnly(notify: true, stopActiveMedia: false);
          _scheduleAutoReconnect();
        },
      );
      return true;
    } catch (_) {
      try {
        await channel?.sink.close().timeout(const Duration(milliseconds: 400));
      } catch (_) {}
      if (expectedGen == _connectGen) {
        _status = ConnectionStatus.offline;
        _statusMessage = !_appServiceEnabled
            ? 'Powered OFF (All services stopped)'
            : (_manualDisconnect
                ? 'Disconnected'
                : 'Waiting for laptop (auto-reconnecting)...');
        notifyListeners();
      }
      return false;
    }
  }

  Future<bool> _awaitHandshake() async {
    if (_channel == null || _handshakeCompleter == null) {
      _clearPending();
      return false;
    }
    try {
      final ok = await _handshakeCompleter!.future.timeout(
        const Duration(seconds: 7),
      );
      return ok;
    } catch (_) {
      _clearPending();
      _statusMessage = 'Connection timed out';
      _closeSocketOnly(notify: true);
      return false;
    }
  }

  Future<void> _onRawMessage(dynamic raw) async {
    _lastServerActivity = DateTime.now();
    if (!_appServiceEnabled || raw is! String) {
      return;
    }
    dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! JsonMap) {
      return;
    }

    final type = decoded['type'] as String?;

    if (type == 'pair_response') {
      await _handlePairResponse(decoded);
      return;
    }

    if (type == 'auth_response') {
      await _handleAuthResponse(decoded);
      return;
    }

    if (type == 'encrypted') {
      await _handleEncryptedMessage(decoded);
      return;
    }

    if (type == 'error') {
      _statusMessage = (decoded['message'] as String?) ?? 'Server error';
      notifyListeners();
    }
  }

  Future<void> _handlePairResponse(JsonMap msg) async {
    if (msg['ok'] != true) {
      _statusMessage = (msg['message'] as String?) ?? 'Pairing failed';
      _clearPending();
      _finishHandshake(false);
      _closeSocketOnly(notify: true);
      return;
    }

    final packet = msg['packet'];
    if (packet is! JsonMap ||
        _pendingPairedPc == null ||
        _pendingSharedKey == null ||
        _deviceId == null) {
      _clearPending();
      _finishHandshake(false);
      _closeSocketOnly(notify: true);
      return;
    }

    try {
      final welcome = await _security.decryptPayload(
        aesKeyBytes: _pendingSharedKey!,
        packet: packet,
        aadText: _deviceId!,
      );
      if (welcome['server_time'] is num) {
        _security.updateServerTime((welcome['server_time'] as num).toInt());
      }
      var initialPc = _pendingPairedPc!;
      if (welcome['local_ips'] is List) {
        final mergedIps = <String>[];
        for (final item in welcome['local_ips'] as List) {
          final s = item.toString().trim();
          if (s.isNotEmpty && !mergedIps.contains(s)) mergedIps.add(s);
        }
        for (final s in initialPc.localIps) {
          if (s.isNotEmpty && !mergedIps.contains(s)) mergedIps.add(s);
        }
        initialPc = PairedPcInfo(
          pcId: initialPc.pcId,
          pcName: (welcome['pc_name'] ?? initialPc.pcName).toString(),
          ip: mergedIps.contains(initialPc.ip)
              ? initialPc.ip
              : (mergedIps.isNotEmpty ? mergedIps.first : initialPc.ip),
          localIps: mergedIps,
          port: initialPc.port,
          fingerprint: initialPc.fingerprint,
          sharedKeyB64: initialPc.sharedKeyB64,
        );
      }
      await _security.savePairedPc(initialPc);
      _pairedPc = initialPc;
      _sharedKeyBytes = _pendingSharedKey;
      _clearPending();
      _applyToggles(welcome['toggles']);
      _applyLaptopBattery(welcome['laptop_battery']);
      _applyAdaptiveAiSync(welcome['adaptive_ai']);
      if (welcome.containsKey('pc_locked')) {
        _pcLocked = welcome['pc_locked'] == true;
      }
      unawaited(_applyPcBluetoothFromHandshake(welcome));
      _connectionMode = (welcome['mode'] as String?) ?? _connectionMode;
      await _applyTransferHandshake(welcome);
      _status = ConnectionStatus.online;
      _reconnectAttempts = 0;
      _rateLimitedUntil = null;
      _bootMode = false;
      _lastServerActivity = DateTime.now();
      _lastSentPhoneWallpaperSig = '';
      unawaited(
        _nativeChannel.invokeMethod<bool>('clearSentIconCache').catchError((_) => false),
      );
      final modeLabel =
          _connectionMode == 'global' ? 'Cloud • Encrypted' : 'LAN • Encrypted';
      _statusMessage = '${_pairedPc!.pcName} online ($modeLabel)';
      _startHeartbeat();
      _startClipboardWatcher();
      _startFirebaseDeviceWatch();
      if (_connectionMode == 'global') {
        _startLocalReturnProbe();
      }
      unawaited(
        _updateKeepAliveNotification(
          'Connected to ${_pairedPc!.pcName} • $modeLabel',
        ),
      );
      notifyListeners();
      _finishHandshake(true);
      unawaited(refreshWallpaper());
      unawaited(_sendPhoneTelemetry());
      unawaited(_sendPhoneWallpaper(force: true));
      unawaited(_sendContactsAndCallLog());
      unawaited(_flushQueuedLinkHandoff());
      unawaited(_pushCurrentPhoneMediaState());
    } catch (_) {
      _statusMessage = 'Encryption verification failed';
      _clearPending();
      _finishHandshake(false);
      _closeSocketOnly(notify: true);
    }
  }

  Future<void> _handleAuthResponse(JsonMap msg) async {
    if (msg['ok'] != true) {
      final errMsg = (msg['message'] as String?) ?? 'Reconnect failed';
      _statusMessage = errMsg;
      _finishHandshake(false);
      _closeSocketOnly(notify: true, stopActiveMedia: false);
      if (errMsg.toLowerCase().contains('unauthorized device')) {
        _manualDisconnect = true;
        _reconnectTimer?.cancel();
        _reconnectTimer = null;
        _rateLimitedUntil = null;
        _stopFirebaseDeviceWatch();
        unawaited(_stopKeepAliveService());
        _lastContactsSyncAt = null;
        _lastSentContactsSha = '';
        _lastSentCallLogSha = '';
        _adaptiveAiSummary = {};
        _phoneAiState = {};
        _queuedSharedLink = null;
        unawaited(_prefsStorage.delete(key: 'global_host'));
        unawaited(_prefsStorage.delete(key: 'global_port'));
        unawaited(_prefsStorage.delete(key: 'transfer_port'));
        unawaited(_prefsStorage.delete(key: 'pc_bt_mac'));
        unawaited(_prefsStorage.delete(key: 'pc_bt_name'));
        _statusMessage = 'Unpaired on PC — Scan QR to reconnect';
        notifyListeners();
        return;
      }
      final retryMatch = RegExp(r'Retry in (\d+)s', caseSensitive: false).firstMatch(errMsg);
      if (retryMatch != null) {
        final sec = (int.tryParse(retryMatch.group(1)!) ?? 5).clamp(2, 60);
        _rateLimitedUntil = DateTime.now().add(Duration(seconds: sec));
        _reconnectTimer?.cancel();
        _reconnectTimer = Timer(Duration(seconds: sec), () {
          _rateLimitedUntil = null;
          if (_appServiceEnabled && !_manualDisconnect && !isOnline && _pairedPc != null) {
            unawaited(connectToSavedPc(supersede: true));
          }
        });
      }
      return;
    }

    final packet = msg['packet'];
    if (packet is! JsonMap ||
        _sharedKeyBytes == null ||
        _deviceId == null) {
      _finishHandshake(false);
      _closeSocketOnly(notify: true);
      return;
    }

    try {
      final ack = await _security.decryptPayload(
        aesKeyBytes: _sharedKeyBytes!,
        packet: packet,
        aadText: _deviceId!,
      );
      if (ack['server_time'] is num) {
        _security.updateServerTime((ack['server_time'] as num).toInt());
      }
      _applyToggles(ack['toggles']);
      _applyLaptopBattery(ack['laptop_battery']);
      _applyAdaptiveAiSync(ack['adaptive_ai']);
      if (ack.containsKey('pc_locked')) {
        _pcLocked = ack['pc_locked'] == true;
      }
      unawaited(_applyPcBluetoothFromHandshake(ack));
      if (ack['local_ips'] is List) {
        unawaited(_applyDeviceGatewayMetadata({
          'local_ips': ack['local_ips'],
          'pc_name': ack['pc_name'],
        }));
      }
      _connectionMode = (ack['mode'] as String?) ?? _connectionMode;
      await _applyTransferHandshake(ack);
      _status = ConnectionStatus.online;
      _reconnectAttempts = 0;
      _rateLimitedUntil = null;
      _bootMode = false;
      _lastServerActivity = DateTime.now();
      _lastSentPhoneWallpaperSig = '';
      unawaited(
        _nativeChannel.invokeMethod<bool>('clearSentIconCache').catchError((_) => false),
      );
      final modeLabel =
          _connectionMode == 'global' ? 'Cloud • Encrypted' : 'LAN • Encrypted';
      _statusMessage = '${_pairedPc!.pcName} online ($modeLabel)';
      _startHeartbeat();
      _startClipboardWatcher();
      _startFirebaseDeviceWatch();
      if (_connectionMode == 'global') {
        _startLocalReturnProbe();
      }
      unawaited(
        _updateKeepAliveNotification(
          'Connected to ${_pairedPc!.pcName} • $modeLabel',
        ),
      );
      notifyListeners();
      _finishHandshake(true);
      unawaited(refreshWallpaper());
      unawaited(_sendPhoneTelemetry());
      unawaited(_sendPhoneWallpaper(force: true));
      unawaited(_sendContactsAndCallLog());
      unawaited(_flushQueuedLinkHandoff());
      unawaited(_pushCurrentPhoneMediaState());
    } catch (_) {
      _statusMessage = 'Security check failed';
      _finishHandshake(false);
      _closeSocketOnly(notify: true);
    }
  }

  Future<void> _handleEncryptedMessage(JsonMap msg) async {
    final packet = msg['packet'];
    if (packet is! JsonMap ||
        _sharedKeyBytes == null ||
        _deviceId == null) {
      return;
    }

    try {
      final payload = await _security.decryptPayload(
        aesKeyBytes: _sharedKeyBytes!,
        packet: packet,
        aadText: _deviceId!,
      );
      final action = payload['action'] as String?;

      if (action == 'heartbeat_ack') {
        if (payload['server_time'] is num) {
          _security.updateServerTime((payload['server_time'] as num).toInt());
        }
        var changed = false;
        final nextMode = (payload['mode'] as String?) ?? _connectionMode;
        if (nextMode != _connectionMode) {
          final prevMode = _connectionMode;
          _connectionMode = nextMode;
          changed = true;
          if (_connectionMode == 'global') {
            _startLocalReturnProbe();
          } else {
            _localProbeTimer?.cancel();
            if (prevMode == 'global') {
              _latestWebcamBytes = null;
              _latestScreenArgs = null;
              unawaited(_closeWebcamSocket());
              unawaited(_closePhoneScreenSocket());
            }
          }
        }
        final prevBatt = _laptopBatteryPercent;
        final prevChg = _laptopIsCharging;
        _applyLaptopBattery(payload['laptop_battery']);
        if (prevBatt != _laptopBatteryPercent || prevChg != _laptopIsCharging) {
          changed = true;
        }
        if (payload['adaptive_ai'] is Map) {
          if (_applyAdaptiveAiSync(payload['adaptive_ai'])) {
            changed = true;
          }
        }
        if (payload.containsKey('pc_locked')) {
          final nextLocked = payload['pc_locked'] == true;
          if (nextLocked != _pcLocked) {
            _pcLocked = nextLocked;
            changed = true;
          }
        }
        if (payload['local_ips'] is List) {
          unawaited(_applyDeviceGatewayMetadata({
            'local_ips': payload['local_ips'],
            'pc_name': payload['pc_name'],
          }));
        }
        unawaited(_applyGlobalUrl(payload['global_ws_url']));
        unawaited(_applyFirebaseUrl(payload['firebase_db_url']));
        if (_status != ConnectionStatus.online) {
          _status = ConnectionStatus.online;
          changed = true;
        }
        if (changed) {
          notifyListeners();
        }
      } else if (action == 'phone_fs_request') {
        unawaited(_handlePhoneFsRequest(payload));
      } else if (action == 'sms_request') {
        unawaited(_handleSmsRequest(payload));
      } else if (action == 'media_request') {
        unawaited(_handleMediaRequest(payload));
      } else if (action == 'apps_request') {
        unawaited(_handleAppsRequest(payload));
      } else if (action == 'phone_universal_input') {
        await _handleUniversalInputFromPc(payload);
      } else if (action == 'start_doc_scan') {
        final mode = (payload['mode'] as String?) ?? 'scan_image';
        final pcName =
            (payload['pc_name'] as String?) ?? _pairedPc?.pcName ?? 'Windows PC';
        final reason =
            (payload['reason'] as String?) ?? 'Quick Scan / Snap (Ctrl+Alt+C)';
        _pendingRemoteDocScan = true;
        unawaited(
          _nativeChannel.invokeMethod<bool>('requestRemoteDocScanApproval', {
            'mode': mode,
            'pc_name': pcName,
            'reason': reason,
          }).catchError((_) => false),
        );
      } else if (action == 'pc_fs_roots_data') {
        final comp = _pcFsRootsCompleter;
        if (comp != null && !comp.isCompleted) {
          final rawRoots = payload['roots'];
          final list = <JsonMap>[];
          if (rawRoots is List) {
            for (final r in rawRoots) {
              if (r is Map) {
                list.add(Map<String, dynamic>.from(r));
              }
            }
          }
          comp.complete(list);
        }
      } else if (action == 'pc_fs_list_data') {
        final reqId = (payload['req_id'] as String?) ?? '';
        final comp = _pcFsListCompleters.remove(reqId);
        if (comp != null && !comp.isCompleted) {
          comp.complete(payload);
        }
      } else if (action == 'pc_fs_thumb_data') {
        final reqId = (payload['req_id'] as String?) ?? '';
        final comp = _pcFsThumbCompleters.remove(reqId);
        if (comp != null && !comp.isCompleted) {
          comp.complete(payload);
        }
      } else if (action == 'clipboard_image_update') {
        if (_toggles['clipboard_sync'] == true) {
          final b64 = (payload['image_b64'] as String?) ?? '';
          if (b64.isNotEmpty) {
            final ok = await _nativeChannel.invokeMethod<bool>(
              'setClipboardImage',
              {'image_b64': b64},
            );
            if (ok == true) {
              try {
                _lastSyncedClipboardImageBytes = base64Decode(b64);
              } catch (_) {}
              _lastSyncDirection = 'PC -> Phone (Image)';
              notifyListeners();
              _emitFeedback('Image synced from PC clipboard');
            }
          }
        }
      } else if (action == 'notification_reply') {
        await _handleNotificationReplyFromPc(payload);
      } else if (action == 'notification_dismiss') {
        final notifKey = (payload['notif_key'] as String?)?.trim() ?? '';
        if (notifKey.isNotEmpty) {
          unawaited(
            _nativeChannel
                .invokeMethod<bool>('dismissNotification', {'notifKey': notifKey})
                .catchError((_) => false),
          );
        }
      } else if (action == 'pc_screen_status') {
        _pcScreenActive = payload['active'] == true;
        final w = (payload['w'] as num?)?.toInt() ?? 0;
        final h = (payload['h'] as num?)?.toInt() ?? 0;
        if (w > 0 && h > 0) {
          _pcScreenWidth = w;
          _pcScreenHeight = h;
        }
        _pcScreenStatusMessage =
            (payload['message'] as String?) ?? (_pcScreenActive ? 'Live' : '');
        if (!_pcScreenActive) {
          pcScreenFrameNotifier.value = null;
        }
        notifyListeners();
      } else if (action == 'pc_screen_frame') {
        final b64 = payload['jpg_b64'];
        if (b64 is String && b64.isNotEmpty) {
          final w = (payload['w'] as num?)?.toInt() ?? 0;
          final h = (payload['h'] as num?)?.toInt() ?? 0;
          final dimsChanged =
              w > 0 && h > 0 && (w != _pcScreenWidth || h != _pcScreenHeight);
          if (w > 0 && h > 0) {
            _pcScreenWidth = w;
            _pcScreenHeight = h;
          }
          final wasActive = _pcScreenActive;
          _pcScreenActive = true;
          pcScreenFrameNotifier.value = base64Decode(b64);
          if (!wasActive || dimsChanged) {
            notifyListeners();
          }
          final seq = (payload['seq'] as num?)?.toInt() ?? 0;
          if (seq > 0) {
            unawaited(_sendEncrypted({'action': 'pc_screen_ack', 'seq': seq}));
          }
        }
      } else if (action == 'phone_control') {
        await _handlePhoneControlFromPc(payload);
      } else if (action == 'unpaired') {
        unawaited(unpair(notifyPc: false));
      } else if (action == 'trigger_bt_connect') {
        await _applyPcBluetoothFromHandshake(payload);
        final (_, msg) = await pairPcBluetooth();
        if (msg.isNotEmpty) {
          _feedbackController.add(msg);
        }
        unawaited(_sendPhoneTelemetry());
      } else if (action == 'call_control') {
        await _handleCallControlFromPc(payload);
      } else if (action == 'request_biometric_enroll') {
        unawaited(enrollBiometricUnlock());
      } else if (action == 'vcam_control') {
        final cmd = (payload['cmd'] as String?) ?? '';
        final lens = (payload['lens'] as String?) ?? _phoneCameraLens;
        final torch = payload['torch'] == true;
        final pcName =
            (payload['pc_name'] as String?) ?? _pairedPc?.pcName ?? 'Windows PC';
        final reason =
            (payload['reason'] as String?) ?? 'Windows Virtual Camera';
        if (cmd == 'stop' || _toggles['phone_camera'] == false || !_appServiceEnabled) {
          _phoneCameraActive = false;
          _phoneCameraTorch = false;
          _latestWebcamBytes = null;
          unawaited(_closeWebcamSocket());
          notifyListeners();
          await _nativeChannel.invokeMethod<bool>('stopPhoneCamera').catchError((_) => false);
        } else if (cmd == 'start') {
          if (lens == 'front' || lens == 'back') _phoneCameraLens = lens;
          _phoneCameraTorch = torch;
          notifyListeners();
          await _nativeChannel.invokeMethod<bool>('requestPhoneCameraWithApproval', {
            'lens': _phoneCameraLens,
            'torch': _phoneCameraTorch,
            'pc_name': pcName,
            'reason': reason,
          }).catchError((_) => false);
        } else if (cmd == 'update') {
          if (lens == 'front' || lens == 'back') _phoneCameraLens = lens;
          _phoneCameraTorch = torch;
          notifyListeners();
          await _nativeChannel.invokeMethod<bool>('updatePhoneCamera', {
            'lens': _phoneCameraLens,
            'torch': _phoneCameraTorch,
          }).catchError((_) => false);
        }
      } else if (action == 'phone_screen_input') {
        await _handleRemoteScreenInputFromPc(payload);
      } else if (action == 'enroll_unlock_result') {
        final ok = payload['ok'] == true;
        if (ok) {
          _unlockEnrolled = true;
          unawaited(
            _prefsStorage.write(
              key: 'biometric_unlock_enrolled',
              value: 'true',
            ),
          );
          notifyListeners();
        }
        final comp = _unlockEnrollCompleter;
        if (comp != null && !comp.isCompleted) {
          comp.complete(payload);
        }
      } else if (action == 'vlc_cinema_state') {
        final rawActive = payload['active'] == true;
        final isGlobal = _connectionMode == 'global';
        final toggleOn = _toggles['vlc_cinema_mode'] != false;
        _vlcNeedsRestart = payload['needs_vlc_restart'] == true;
        if (payload.containsKey('pc_locked')) {
          _pcLocked = payload['pc_locked'] == true;
        }
        if (payload['local_ips'] is List) {
          unawaited(_applyDeviceGatewayMetadata({
            'local_ips': payload['local_ips'],
            'pc_name': payload['pc_name'],
          }));
        }
        if (!toggleOn || !rawActive) {
          _vlcCinemaActive = false;
          _vlcCinemaState = 'stopped';
          _vlcCinemaTitle = '';
          _vlcCinemaMediaId = '';
          _vlcCinemaStreamUrl = '';
          _vlcCinemaCloudStreamUrl = '';
          _vlcCinemaSubtitles = const [];
          _vlcCinemaTimeSec = 0.0;
          _vlcCinemaDurationSec = 0.0;
          _vlcCinemaFileSize = 0;
        } else {
          _vlcCinemaActive = true;
          _vlcCinemaState = (payload['state'] ?? 'playing').toString();
          _vlcCinemaTitle = (payload['title'] ?? 'VLC Video').toString();
          _vlcCinemaMediaId = (payload['media_id'] ?? 'active').toString();
          final lanUrl = (payload['stream_url'] ?? '').toString();
          var cloudUrl = (payload['cloud_stream_url'] ?? '').toString();
          final relPath = (payload['stream_path'] ?? '').toString();
          if (cloudUrl.isEmpty && relPath.isNotEmpty && _globalWsUrl.isNotEmpty) {
            final base = _httpsBaseFromWsUrl(_globalWsUrl);
            if (base.isNotEmpty) cloudUrl = '$base$relPath';
          }
          _vlcCinemaStreamUrl = lanUrl;
          _vlcCinemaCloudStreamUrl = cloudUrl;
          final rawSubs = payload['subtitles'];
          final subs = <Map<String, String>>[];
          final cloudBase = _httpsBaseFromWsUrl(_globalWsUrl);
          if (rawSubs is List) {
            for (final s in rawSubs) {
              if (s is Map) {
                final name = (s['name'] ?? '').toString();
                final lanSubUrl = (s['url'] ?? '').toString();
                var cloudSubUrl = (s['cloud_url'] ?? '').toString();
                final subPath = (s['path'] ?? '').toString();
                if (cloudSubUrl.isEmpty &&
                    subPath.isNotEmpty &&
                    cloudBase.isNotEmpty) {
                  cloudSubUrl = '$cloudBase$subPath';
                }
                final chosenUrl = isGlobal && cloudSubUrl.isNotEmpty
                    ? cloudSubUrl
                    : (lanSubUrl.isNotEmpty ? lanSubUrl : cloudSubUrl);
                if (chosenUrl.isNotEmpty) {
                  subs.add({
                    'name': name.isEmpty ? 'Subtitle' : name,
                    'url': chosenUrl,
                  });
                }
              }
            }
          }
          _vlcCinemaSubtitles = subs;
          _vlcCinemaTimeSec = (payload['time_sec'] as num?)?.toDouble() ?? 0.0;
          _vlcCinemaDurationSec =
              (payload['duration_sec'] as num?)?.toDouble() ?? 0.0;
          _vlcCinemaFileSize = (payload['file_size'] as num?)?.toInt() ?? 0;
        }
        notifyListeners();
      } else if (action == 'global_url_update') {
        await _applyGlobalUrl(payload['global_ws_url']);
        await _applyFirebaseUrl(payload['firebase_db_url']);
      } else if (action == 'wallpaper_data') {
        final b64 = payload['image_b64'];
        if (b64 is String && b64.isNotEmpty) {
          _laptopWallpaperBytes = base64Decode(b64);
          notifyListeners();
        }
      } else if (action == 'settings_state') {
        _applyToggles(payload['toggles']);
        notifyListeners();
      } else if (action == 'incoming_file_batch') {
        if (_toggles['file_sharing'] == true) {
          final batchId = (payload['batch_id'] as String?) ?? '';
          final targetDir = (payload['target_dir'] as String?) ?? '';
          if (batchId.isNotEmpty) {
            unawaited(_receiveFilesFromPc(batchId, targetDir: targetDir));
          }
        }
      } else if (action == 'clipboard_sync_update') {
        if (_toggles['clipboard_sync'] == true) {
          final text = (payload['text'] as String?) ?? '';
          if (text.isNotEmpty && text != _lastSyncedClipboardText) {
            _lastSyncedClipboardText = text;
            _lastSyncDirection = 'PC -> Phone';
            await _writeClipboardNative(text);
            notifyListeners();
            _emitFeedback('Clipboard synced from PC');
          }
        }
      } else if (action == 'open_url') {
        final url = (payload['url'] as String?)?.trim() ?? '';
        if (url.isNotEmpty) {
          final opened = await openExternalUrl(url);
          if (!opened) {
            await _writeClipboardNative(url);
            _emitFeedback('Link copied from PC: $url');
          } else {
            _emitFeedback('Opened link from PC');
          }
        }
      } else if (action == 'clipboard_data') {
        if (payload['ok'] == true) {
          final text = (payload['text'] as String?) ?? '';
          if (text.isNotEmpty) {
            _lastSyncedClipboardText = text;
            _lastSyncDirection = 'PC -> Phone';
            await _writeClipboardNative(text);
            notifyListeners();
            _emitFeedback('Copied PC clipboard to phone');
          } else {
            _emitFeedback('PC clipboard is empty');
          }
        } else {
          _emitFeedback(
            (payload['message'] as String?) ?? 'Clipboard pull failed',
          );
        }
      } else if (action == 'adaptive_ai_sync') {
        if (_applyAdaptiveAiSync(payload['adaptive_ai'])) {
          notifyListeners();
        }
      } else if (action == 'ai_mode_sync') {
        final vlcHib = payload['vlc_fullscreen_hibernate'] == true;
        final laptopSb = payload['laptop_battery_standby'] == true;
        final changed = vlcHib != _vlcFullscreenHibernate ||
            laptopSb != _laptopBatteryStandby;
        _vlcFullscreenHibernate = vlcHib;
        _laptopBatteryStandby = laptopSb;
        if (changed) {
          notifyListeners();
        }
      } else if (action == 'laptop_battery_standby') {
        final pct = (payload['battery_percent'] as num?)?.toInt();
        final active = payload['active'] != false;
        _laptopBatteryStandby = active;
        if (active) {
          _statusMessage = pct != null
              ? 'Laptop in $pct% Battery Standby (auto-resumes at 21%)'
              : 'Laptop in Battery Standby (auto-resumes at 21%)';
          _reconnectTimer?.cancel();
          _reconnectTimer = Timer(const Duration(seconds: 30), () {
            if (_appServiceEnabled &&
                !_gameModeSuspended &&
                !_manualDisconnect &&
                !isOnline) {
              unawaited(connectToSavedPc());
            }
          });
        }
        notifyListeners();
      } else if (action == 'laptop_battery_alert') {
        if (_appServiceEnabled && _toggles['battery_alerts'] != false) {
          _lastServerLaptopAlertTs = DateTime.now().millisecondsSinceEpoch;
          final th = (payload['threshold'] as num?)?.toInt();
          if (th != null) {
            if (payload['is_charging'] == true) {
              _laptopFiredChargeThresholds.add(th);
            } else {
              _laptopFiredDischargeThresholds.add(th);
            }
          }
          _showLocalBatteryAlert(
            (payload['title'] ?? 'Laptop Battery Alert').toString(),
            (payload['body'] ?? '').toString(),
          );
        }
      } else if (action == 'pc_lock_state') {
        final locked = payload['pc_locked'] == true;
        if (locked != _pcLocked) {
          _pcLocked = locked;
          notifyListeners();
        }
      } else if (action == 'control_ack') {
        final ok = payload['ok'] == true;
        final silent = payload['silent'] == true;
        final message = (payload['message'] as String?) ?? '';
        final forAction = (payload['for_action'] ?? '').toString();
        final powerComp = _powerAckCompleter;
        var resolvedPower = false;
        if (powerComp != null &&
            !powerComp.isCompleted &&
            forAction == 'power_control') {
          resolvedPower = true;
          powerComp.complete((
            ok,
            message.isNotEmpty
                ? message
                : (ok ? 'Command completed' : 'Command failed'),
          ));
        }
        if (!silent && !resolvedPower && message.isNotEmpty) {
          _emitFeedback(message);
        }
      } else if (action == 'error') {
        final err = (payload['message'] as String?) ?? 'Server error';
        _emitFeedback(err);
        if (!isOnline) {
          _statusMessage = err;
          notifyListeners();
        }
      }
    } catch (_) {
      // Ignore tampered or unreadable packets
    }
  }

  Future<void> _sendEncrypted(JsonMap data) async {
    if (!_appServiceEnabled ||
        !isOnline ||
        _channel == null ||
        _sharedKeyBytes == null ||
        _deviceId == null) {
      return;
    }
    try {
      final packet = await _security.encryptPayload(
        aesKeyBytes: _sharedKeyBytes!,
        data: data,
        aadText: _deviceId!,
      );
      _channel?.sink.add(jsonEncode({'type': 'encrypted', 'packet': packet}));
    } catch (_) {
      _closeSocketOnly(notify: true);
      _scheduleAutoReconnect();
    }
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (!_appServiceEnabled || !isOnline) {
        return;
      }
      final idleSec = DateTime.now().difference(_lastServerActivity).inSeconds;
      if (idleSec >= 25) {
        _statusMessage = 'Reconnecting...';
        _closeSocketOnly(notify: true, stopActiveMedia: false);
        unawaited(connectToSavedPc(supersede: true));
        return;
      }
      _sendEncrypted({'action': 'heartbeat'});
      unawaited(_sendPhoneTelemetry());
    });
  }

  void _startClipboardWatcher() {
    _clipboardTimer?.cancel();
    _clipboardTimer = Timer.periodic(const Duration(milliseconds: 1200), (_) {
      if (_appServiceEnabled && isOnline && _isAppInForeground) {
        unawaited(syncPhoneClipboardNow());
      }
    });
  }

  void _emitFeedback(String message) {
    if (!_feedbackController.isClosed) {
      _feedbackController.add(message);
    }
  }

  void _applyToggles(Object? raw) {
    if (raw is Map) {
      final updated = <String, bool>{};
      raw.forEach((key, value) {
        updated[key.toString()] = value == true;
      });
      _toggles = updated;
      unawaited(
        _prefsStorage
            .write(key: 'cached_toggles', value: jsonEncode(updated))
            .catchError((_) {}),
      );
    }
  }

  bool _applyAdaptiveAiSync(Object? raw) {
    if (raw is! Map) return false;
    final next = <String, dynamic>{};
    raw.forEach((k, v) => next[k.toString()] = v);
    var changed = false;
    try {
      if (jsonEncode(_adaptiveAiSummary) != jsonEncode(next)) {
        changed = true;
      }
    } catch (_) {
      changed = true;
    }
    _adaptiveAiSummary = next;
    final autoVal = next['auto'];
    if (autoVal is bool && autoVal != _performanceAuto) {
      _performanceAuto = autoVal;
      unawaited(_prefsStorage.write(key: 'performance_auto', value: '$autoVal'));
      changed = true;
    }
    final manVal = (next['manual_mode'] ?? '').toString().trim().toLowerCase();
    if ((manVal == 'quiet' || manVal == 'balanced' || manVal == 'performance') &&
        manVal != _manualPerformanceMode) {
      _manualPerformanceMode = manVal;
      unawaited(_prefsStorage.write(key: 'performance_mode', value: manVal));
      changed = true;
    }
    final effVal =
        (next['effective_mode'] ?? '').toString().trim().toLowerCase();
    final nextEff = (effVal == 'quiet' || effVal == 'balanced' || effVal == 'performance')
        ? effVal
        : (!_performanceAuto ? _manualPerformanceMode : _effectivePerformanceMode);
    if (nextEff != _effectivePerformanceMode) {
      _effectivePerformanceMode = nextEff;
      changed = true;
      unawaited(_applyLocalPerformanceBudget());
    }
    return changed;
  }

  Future<void> _applyLocalPerformanceBudget() async {
    try {
      final mode = _effectivePerformanceMode;
      final quality = mode == 'quiet' ? 58 : (mode == 'performance' ? 84 : 72);
      final maxWidth = mode == 'quiet' ? 720 : (mode == 'performance' ? 1280 : 1024);
      await _nativeChannel.invokeMethod<bool>('setAdaptiveStreamQuality', {
        'kind': 'screen',
        'quality': quality,
        'maxDim': maxWidth,
        'maxWidth': maxWidth,
      });
      await _nativeChannel.invokeMethod<bool>('setPhonePerformanceMode', {
        'mode': mode,
      });
    } catch (_) {}
  }

  Future<void> setPerformanceMode({bool? auto, String? mode}) async {
    if (auto != null) {
      _performanceAuto = auto;
      await _prefsStorage.write(key: 'performance_auto', value: '$auto');
    }
    if (mode != null) {
      final clean = mode.trim().toLowerCase();
      if (clean == 'quiet' || clean == 'balanced' || clean == 'performance') {
        _manualPerformanceMode = clean;
        await _prefsStorage.write(key: 'performance_mode', value: clean);
        if (auto == null) {
          _performanceAuto = false;
          await _prefsStorage.write(key: 'performance_auto', value: 'false');
        }
      }
    }
    _effectivePerformanceMode = _performanceAuto
        ? ((_adaptiveAiSummary['effective_mode'] ?? _manualPerformanceMode).toString())
        : _manualPerformanceMode;
    unawaited(_applyLocalPerformanceBudget());
    notifyListeners();
    if (isOnline) {
      await _sendEncrypted({
        'action': 'set_performance_mode',
        'auto': _performanceAuto,
        'mode': _manualPerformanceMode,
      });
    }
  }

  Future<void> sendPluginAction(
    String packId,
    String op,
    Map<String, dynamic> params,
  ) async {
    if (!isOnline) {
      _emitFeedback('Connect to your laptop to run $op');
      return;
    }
    await _sendEncrypted({
      'action': 'plugin_action',
      'pack_id': packId,
      'op': op,
      ...params,
    });
  }

  void _applyLaptopBattery(Object? raw) {
    if (raw is! Map) return;
    final bat = raw['battery_percent'];
    final pct = bat is num ? bat.round() : null;
    final charging = raw['is_charging'] == true;
    _laptopBatteryPercent = pct;
    _laptopIsCharging = charging;

    if (pct == null ||
        pct <= 0 ||
        !_appServiceEnabled ||
        _toggles['battery_alerts'] == false) {
      return;
    }

    // If server already delivered a real-time alert in the last 12s, avoid duplicate local alert.
    if (DateTime.now().millisecondsSinceEpoch - _lastServerLaptopAlertTs < 12000) {
      return;
    }

    if (!_laptopBatterySeeded) {
      _laptopBatterySeeded = true;
      _laptopLastChargingState = charging;
      if (charging) {
        const chargeThresholds = [70, 80, 90, 100];
        for (final th in chargeThresholds) {
          if (pct >= th) _laptopFiredChargeThresholds.add(th);
        }
      } else if (pct <= 20) {
        _laptopFiredDischargeThresholds.add(20);
      }
      return;
    }

    if (_laptopLastChargingState != null && _laptopLastChargingState != charging) {
      if (charging) {
        _laptopFiredDischargeThresholds.clear();
      } else {
        _laptopFiredChargeThresholds.clear();
      }
    }
    _laptopLastChargingState = charging;

    final pcLabel = _pairedPc?.pcName ?? 'Laptop';
    if (charging) {
      const chargeThresholds = [70, 80, 90, 100];
      _laptopFiredChargeThresholds.removeWhere((th) => pct <= (th - 3));
      final crossed = chargeThresholds
          .where((th) => pct >= th && !_laptopFiredChargeThresholds.contains(th))
          .toList();
      if (crossed.isNotEmpty) {
        for (final th in crossed) {
          _laptopFiredChargeThresholds.add(th);
        }
        final th = crossed.last;
        _showLocalBatteryAlert(
          th >= 100
              ? '$pcLabel Fully Charged (100%)'
              : '$pcLabel Reached $th%',
          th >= 100
              ? 'Laptop fully charged (100%) — unplug charger to protect battery health.'
              : 'Laptop reached $th% — unplug to protect battery health.',
        );
      }
    } else {
      const dischargeThresholds = [20];
      _laptopFiredDischargeThresholds.removeWhere((th) => pct >= (th + 3));
      final crossed = dischargeThresholds
          .where((th) => pct <= th && !_laptopFiredDischargeThresholds.contains(th))
          .toList();
      if (crossed.isNotEmpty) {
        for (final th in crossed) {
          _laptopFiredDischargeThresholds.add(th);
        }
        _showLocalBatteryAlert(
          '$pcLabel Battery Low ($pct%)',
          'Laptop battery low ($pct%) — plug in charger.',
        );
      }
    }
  }

  void _showLocalBatteryAlert(String title, String body) {
    _emitFeedback('$title: $body');
    unawaited(
      _nativeChannel.invokeMethod<bool>('showBatteryAlert', {
        'title': title,
        'body': body,
      }).catchError((_) => false),
    );
  }

  Future<void> _handlePhoneFsRequest(JsonMap payload) async {
    final reqId = (payload['req_id'] as String?) ?? '';
    final op = (payload['op'] as String?) ?? '';
    if (reqId.isEmpty || op.isEmpty) return;

    try {
      final rawPaths = payload['paths'];
      final paths = rawPaths is List
          ? rawPaths.map((e) => e.toString()).toList()
          : <String>[];
      final res = await _nativeChannel.invokeMethod<dynamic>('phoneFsOperation', {
        'op': op,
        'path': (payload['path'] as String?) ?? '',
        'paths': paths,
      });
      final resp = <String, dynamic>{
        'action': 'phone_fs_response',
        'req_id': reqId,
      };
      if (res is Map) {
        res.forEach((k, v) {
          resp[k.toString()] = v;
        });
      } else {
        resp['ok'] = false;
        resp['message'] = 'Storage helper unavailable';
      }
      await _sendEncrypted(resp);
    } catch (e) {
      await _sendEncrypted({
        'action': 'phone_fs_response',
        'req_id': reqId,
        'ok': false,
        'message': e.toString(),
      });
    }
  }

  Future<void> _pushPhoneMediaState(JsonMap state) async {
    if (!isOnline || _toggles['media_volume_control'] == false) return;
    final payload = Map<String, dynamic>.from(state);
    payload['action'] = 'phone_media_state';
    await _sendEncrypted(payload);
  }

  Future<void> _pushCurrentPhoneMediaState() async {
    if (!isOnline || _toggles['media_volume_control'] == false) return;
    try {
      final res = await _nativeChannel.invokeMethod<dynamic>('mediaOperation', {
        'op': 'get_state',
      });
      if (res is Map) {
        await _pushPhoneMediaState(Map<String, dynamic>.from(res));
      }
    } catch (_) {}
  }

  Future<void> _handleMediaRequest(JsonMap payload) async {
    final reqId = (payload['req_id'] as String?) ?? '';
    final op = (payload['op'] as String?) ?? 'get_state';
    try {
      final res = await _nativeChannel.invokeMethod<dynamic>('mediaOperation', {
        'op': op,
        'command': (payload['command'] as String?) ?? '',
        'stream': (payload['stream'] as String?) ?? 'media',
        'percent': (payload['percent'] as num?)?.toInt() ?? 50,
        'mode': (payload['mode'] as String?) ?? 'normal',
      });
      final resp = <String, dynamic>{
        'action': 'media_response',
        'req_id': reqId,
      };
      if (res is Map) {
        res.forEach((k, v) {
          resp[k.toString()] = v;
        });
      } else {
        resp['ok'] = false;
        resp['message'] = 'Media helper unavailable';
      }
      if (reqId.isNotEmpty) {
        await _sendEncrypted(resp);
      } else if (resp['ok'] == true) {
        await _pushPhoneMediaState(resp);
      }
    } catch (e) {
      if (reqId.isNotEmpty) {
        await _sendEncrypted({
          'action': 'media_response',
          'req_id': reqId,
          'ok': false,
          'message': e.toString(),
        });
      }
    }
  }

  Future<void> _handleSmsRequest(JsonMap payload) async {
    final reqId = (payload['req_id'] as String?) ?? '';
    final op = (payload['op'] as String?) ?? '';
    if (reqId.isEmpty || op.isEmpty) return;

    try {
      final res = await _nativeChannel.invokeMethod<dynamic>('smsOperation', {
        'op': op,
        'query': (payload['query'] as String?) ?? '',
        'thread_id': (payload['thread_id'] as String?) ?? '',
        'address': (payload['address'] as String?) ?? '',
        'body': (payload['body'] as String?) ?? '',
        'image_b64': (payload['image_b64'] as String?) ?? '',
        'image_mime': (payload['image_mime'] as String?) ?? 'image/jpeg',
      });
      final resp = <String, dynamic>{
        'action': 'sms_response',
        'req_id': reqId,
      };
      if (res is Map) {
        res.forEach((k, v) {
          resp[k.toString()] = v;
        });
        if (res['permission_missing'] == true) {
          _emitFeedback(
            (res['message'] as String?) ??
                'Grant SMS permission on phone to sync Messages',
          );
        }
      } else {
        resp['ok'] = false;
        resp['message'] = 'SMS helper unavailable';
      }
      await _sendEncrypted(resp);
    } catch (e) {
      await _sendEncrypted({
        'action': 'sms_response',
        'req_id': reqId,
        'ok': false,
        'message': e.toString(),
      });
    }
  }

  Future<void> _handleAppsRequest(JsonMap payload) async {
    final reqId = (payload['req_id'] as String?) ?? '';
    final op = (payload['op'] as String?) ?? '';
    if (reqId.isEmpty || op.isEmpty) return;

    try {
      final res = await _nativeChannel.invokeMethod<dynamic>('appsOperation', {
        'op': op,
        'package': (payload['package'] as String?) ?? '',
        'refresh': payload['refresh'] == true,
      });
      final resp = <String, dynamic>{
        'action': 'apps_response',
        'req_id': reqId,
      };
      if (res is Map) {
        res.forEach((k, v) {
          resp[k.toString()] = v;
        });
      } else {
        resp['ok'] = false;
        resp['message'] = 'Apps helper unavailable';
      }
      await _sendEncrypted(resp);
    } catch (e) {
      await _sendEncrypted({
        'action': 'apps_response',
        'req_id': reqId,
        'ok': false,
        'message': e.toString(),
      });
    }
  }

  Future<void> _handleUniversalInputFromPc(JsonMap payload) async {
    if (!_appServiceEnabled || _toggles['universal_input'] == false) return;
    try {
      final ok = await _nativeChannel.invokeMethod<bool>(
        'handleUniversalInput',
        Map<String, dynamic>.from(payload),
      );
      if (ok != true && getBgPref('bg_remote_touch')) {
        final now = DateTime.now();
        if (_lastTouchHintAt == null ||
            now.difference(_lastTouchHintAt!).inSeconds >= 8) {
          _lastTouchHintAt = now;
          _emitFeedback(
            'Enable "All Connect Remote Control" in Android Accessibility for Universal Control',
          );
        }
      }
    } catch (_) {}
  }

  void _clearPending() {
    _pendingPairedPc = null;
    _pendingSharedKey = null;
  }

  void _finishHandshake(bool result) {
    final completer = _handshakeCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete(result);
    }
    _handshakeCompleter = null;
  }
}
