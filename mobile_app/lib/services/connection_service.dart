import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpClient, Socket;
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'security_service.dart';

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
  bool _checkingClipboard = false;
  bool _isAppInForeground = true;
  bool _handlingNetworkSwitch = false;
  bool _syncingCallsData = false;
  bool _sendingScreenFrame = false;
  bool _sendingCameraFrame = false;
  bool _pendingRemoteDocScan = false;
  bool _laserSending = false;
  double? _pendingLaserNx;
  double? _pendingLaserNy;
  DateTime? _lastTouchHintAt;

  String? _deviceId;
  PairedPcInfo? _pairedPc;
  Uint8List? _sharedKeyBytes;
  ConnectionStatus _status = ConnectionStatus.offline;
  String _statusMessage = 'Not connected';
  String _connectionMode = 'local';
  Map<String, bool> _toggles = {};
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
  bool _laptopHighBatteryAlerted = false;
  bool _laptopLowBatteryAlerted = false;
  String _lastSyncedClipboardText = '';
  Uint8List? _lastSyncedClipboardImageBytes;
  String _lastSyncDirection = '';
  String _lastSentPhoneWallpaperSig = '';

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
  List<Map<String, String>> _vlcCinemaSubtitles = const [];
  double _vlcCinemaTimeSec = 0.0;
  double _vlcCinemaDurationSec = 0.0;
  int _vlcCinemaFileSize = 0;
  bool _vlcNeedsRestart = false;
  bool _unlockEnrolled = false;
  bool _pcLocked = false;
  bool _unlockPortReachable = false;
  bool _probingUnlockPort = false;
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
  List<Map<String, String>> get vlcCinemaSubtitles =>
      List.unmodifiable(_vlcCinemaSubtitles);
  double get vlcCinemaTimeSec => _vlcCinemaTimeSec;
  double get vlcCinemaDurationSec => _vlcCinemaDurationSec;
  int get vlcCinemaFileSize => _vlcCinemaFileSize;
  bool get vlcNeedsRestart => _vlcNeedsRestart;
  bool get unlockEnrolled => _unlockEnrolled;
  bool get pcLocked => _pcLocked;
  bool get unlockPortReachable => _unlockPortReachable;
  bool get shouldShowHomeUnlockButton =>
      _pairedPc != null && (isOnline ? _pcLocked : _unlockPortReachable);
  String get pcBtMac => _pcBtMac;
  String get pcBtName => _pcBtName;
  bool get pcBtBonded => _pcBtBonded;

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
    if (_initialized) {
      await _initCompleter?.future;
      return;
    }
    _initialized = true;
    final initComp = Completer<void>();
    _initCompleter = initComp;

    try {
      _nativeChannel.setMethodCallHandler(_handleNativeCall);
      _deviceId = await _security.getOrCreateDeviceId();
      await _loadTransferPrefs();
      await _syncNativeMasterState(_appServiceEnabled);
      _pairedPc = await _security.loadPairedPc();

      if (_pairedPc != null) {
        _sharedKeyBytes = base64Decode(_pairedPc!.sharedKeyB64);
      }

      if (!_appServiceEnabled) {
        _manualDisconnect = true;
        _status = ConnectionStatus.offline;
        _statusMessage = 'Powered OFF (All services stopped)';
        unawaited(_stopKeepAliveService());
        notifyListeners();
        return;
      }

      await _seedInitialClipboard();
      await _syncLastTransferState();
      await _consumePendingSharedLink();

      Future<void>.delayed(const Duration(seconds: 2), () {
        if (_appServiceEnabled) {
          unawaited(requestCompanionPermissions());
        }
      });

      if (_pairedPc != null) {
        notifyListeners();
        unawaited(
          _startKeepAliveService('Connecting to ${_pairedPc!.pcName}...'),
        );
        await connectToSavedPc();
      } else {
        notifyListeners();
      }
    } finally {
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
      _reconnectTimer?.cancel();
      _localProbeTimer?.cancel();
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

  Future<void> _sendPhoneTelemetry() async {
    if (!isOnline || !_appServiceEnabled) return;
    try {
      final raw = await _nativeChannel.invokeMethod<dynamic>(
        'getPhoneTelemetry',
      );
      if (raw is Map) {
        final payload = <String, dynamic>{'action': 'phone_telemetry'};
        raw.forEach((key, value) {
          payload[key.toString()] = value;
        });
        await _sendEncrypted(payload);
      }
    } catch (_) {}
  }

  Future<void> syncPhoneWallpaperNow({bool force = true}) async {
    await _sendPhoneWallpaper(force: force);
  }

  Future<void> _sendPhoneWallpaper({bool force = false}) async {
    if (!isOnline || !_appServiceEnabled || !getBgPref('bg_wallpaper_sync')) {
      return;
    }
    try {
      final b64 = await _nativeChannel.invokeMethod<String>(
        'getPhoneWallpaper',
      );
      if (b64 != null && b64.isNotEmpty) {
        final prefixLen = b64.length > 32 ? 32 : b64.length;
        final sig = '${b64.length}:${b64.substring(0, prefixLen)}';
        if (force || sig != _lastSentPhoneWallpaperSig) {
          _lastSentPhoneWallpaperSig = sig;
          await _sendEncrypted({
            'action': 'phone_wallpaper',
            'image_b64': b64,
          });
        }
      }
    } catch (_) {}
  }

  Future<void> _sendContactsAndCallLog() async {
    if (!isOnline || !_appServiceEnabled || _syncingCallsData) return;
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
        await _sendEncrypted({
          'action': 'phone_contacts',
          'items': contacts,
        });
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
        await _sendEncrypted({
          'action': 'phone_call_log',
          'items': logs,
        });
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

    if (command == 'start_screen_cast') {
      try {
        await _nativeChannel.invokeMethod<bool>('startScreenCast');
      } catch (_) {}
      return;
    }

    if (command == 'stop_screen_cast') {
      try {
        await _nativeChannel.invokeMethod<bool>('stopScreenCast');
      } catch (_) {}
      return;
    }

    if (command == 'sync_calls_data') {
      await _sendContactsAndCallLog();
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
      'number': (state['number'] ?? '').toString(),
      'name': (state['name'] ?? '').toString(),
      'audio_on_pc': state['audio_on_pc'] == true,
      'muted': state['muted'] == true,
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
      }
      if (res is Map && res['ok'] == false) {
        final msg = res['message']?.toString() ?? '';
        if (msg.isNotEmpty) {
          _emitFeedback(msg);
        }
      }
      final latestState =
          await _nativeChannel.invokeMethod<dynamic>('getCallState');
      if (latestState is Map) {
        await _sendCallStateUpdate(Map<String, dynamic>.from(latestState));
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
          _emitFeedback(
            'Enable "All Connect Remote Control" in Accessibility Settings for PC touch control',
          );
        }
      }
    } catch (_) {}
  }

  Future<void> _loadTransferPrefs() async {
    try {
      final appEnabledPref =
          await _prefsStorage.read(key: 'app_service_enabled');
      _appServiceEnabled = appEnabledPref != 'false';

      _globalWsUrl = _normalizeWsUrl(
        (await _prefsStorage.read(key: 'global_ws_url')) ?? '',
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
    if (pc == null || pc.ip.trim().isEmpty || isOnline) {
      if (_unlockPortReachable) {
        _unlockPortReachable = false;
        notifyListeners();
      }
      return;
    }
    _probingUnlockPort = true;
    Socket? sock;
    var reachable = false;
    try {
      sock = await Socket.connect(
        pc.ip.trim(),
        8769,
        timeout: const Duration(milliseconds: 900),
      );
      reachable = true;
    } catch (_) {
      reachable = false;
    } finally {
      try {
        sock?.destroy();
      } catch (_) {}
      _probingUnlockPort = false;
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
    if (!_appServiceEnabled || !getBgPref('bg_notif_otp')) {
      return;
    }
    if (!forceSend && !_notificationSyncEnabled) {
      return;
    }

    final appName = ((raw['appName'] as String?) ?? 'Phone').trim();
    final packageName = ((raw['packageName'] as String?) ?? '').trim();
    final notifKey = ((raw['notifKey'] as String?) ?? '').trim();
    final canReply = raw['canReply'] == true && notifKey.isNotEmpty;
    final title = ((raw['title'] as String?) ?? '').trim();
    final text = ((raw['text'] as String?) ?? '').trim();
    final otp = ((raw['otp'] as String?) ?? '').trim();
    final ts = (raw['ts'] as num?)?.toInt() ??
        (DateTime.now().millisecondsSinceEpoch ~/ 1000);

    if (title.isEmpty && text.isEmpty) {
      return;
    }

    final canSend = isOnline;
    if (canSend) {
      await _sendEncrypted({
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
      });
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
    _globalWsUrl = normalized;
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
      if (normalized.isNotEmpty && normalized != _globalWsUrl) {
        _globalWsUrl = normalized;
        await _prefsStorage.write(key: 'global_ws_url', value: _globalWsUrl);
        await _syncNativeTransferConfig();
        notifyListeners();
      }
    }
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
        now.difference(_lastFirebaseFetch!).inSeconds < 8) {
      return false;
    }
    _lastFirebaseFetch = now;

    HttpClient? client;
    try {
      final safePc = _safeFirebaseKey(pc.pcId);
      final safeDev = _safeFirebaseKey(devId);
      final uri = Uri.parse(
        '$_firebaseDbUrl/allconnect_sync/$safePc/$safeDev.json',
      );

      client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 5));
      final resp = await req.close().timeout(const Duration(seconds: 5));
      if (resp.statusCode != 200) {
        return false;
      }

      final body = await resp.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      if (decoded is! JsonMap) {
        return false;
      }
      final packet = decoded['packet'];
      if (packet is! JsonMap) {
        return false;
      }

      final payload = await _security.decryptPayload(
        aesKeyBytes: keyBytes,
        packet: packet,
        aadText: devId,
      );

      bool gotEndpoint = false;
      final newIp = (payload['local_ip'] as String?)?.trim() ?? '';
      final newPort = (payload['port'] as num?)?.toInt() ?? pc.port;
      final newGlobal = _normalizeWsUrl(
        (payload['global_ws_url'] as String?) ?? '',
      );

      if (newIp.isNotEmpty && (newIp != pc.ip || newPort != pc.port)) {
        _pairedPc = PairedPcInfo(
          pcId: pc.pcId,
          pcName: pc.pcName,
          ip: newIp,
          port: newPort,
          fingerprint: pc.fingerprint,
          sharedKeyB64: pc.sharedKeyB64,
        );
        await _security.savePairedPc(_pairedPc!);
        gotEndpoint = true;
      }

      if (newGlobal.isNotEmpty) {
        if (newGlobal != _globalWsUrl) {
          _globalWsUrl = newGlobal;
          await _prefsStorage.write(key: 'global_ws_url', value: _globalWsUrl);
        }
        gotEndpoint = true;
      }

      if (gotEndpoint) {
        await _syncNativeTransferConfig();
        notifyListeners();
      }
      return gotEndpoint;
    } catch (_) {
      return false;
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
        'localIp': pc.ip,
        'localPort': _transferPort,
        'globalWsUrl': _globalWsUrl,
        'globalHost': _globalHost,
        'globalPort': _globalPort,
        'deviceId': devId,
        'transferKey': _transferKeyB64,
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
    if (!_appServiceEnabled) {
      return null;
    }
    if (call.method == 'onScreenFrame') {
      final args = call.arguments;
      if (args is Map && isOnline && !_sendingScreenFrame) {
        final jpgB64 = (args['jpg_b64'] as String?) ?? '';
        final w = (args['w'] as num?)?.toInt() ?? 0;
        final h = (args['h'] as num?)?.toInt() ?? 0;
        if (jpgB64.isNotEmpty) {
          _sendingScreenFrame = true;
          try {
            await _sendEncrypted({
              'action': 'screen_frame',
              'jpg_b64': jpgB64,
              'w': w,
              'h': h,
            });
          } finally {
            _sendingScreenFrame = false;
          }
        }
      }
    } else if (call.method == 'onScreenCastStatus') {
      final args = call.arguments;
      if (args is Map && isOnline) {
        await _sendEncrypted({
          'action': 'screen_cast_status',
          'active': args['active'] == true,
          'w': (args['w'] as num?)?.toInt() ?? 0,
          'h': (args['h'] as num?)?.toInt() ?? 0,
          'message': (args['message'] ?? '').toString(),
        });
      }
    } else if (call.method == 'onCameraFrame') {
      final args = call.arguments;
      if (args is Map &&
          isOnline &&
          !_sendingCameraFrame &&
          _toggles['phone_camera'] != false) {
        final b64 = (args['frame_b64'] as String?) ?? '';
        final w = (args['w'] as num?)?.toInt() ?? 1280;
        final h = (args['h'] as num?)?.toInt() ?? 720;
        final orient = (args['sensor_orientation'] as num?)?.toInt() ?? 90;
        if (b64.isNotEmpty) {
          _sendingCameraFrame = true;
          try {
            await _sendEncrypted({
              'action': 'vcam_frame',
              'frame_b64': b64,
              'w': w,
              'h': h,
              'sensor_orientation': orient,
            });
          } finally {
            _sendingCameraFrame = false;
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
    } else if (call.method == 'onCallStateChanged') {
      final args = call.arguments;
      if (args is Map) {
        await _sendCallStateUpdate(Map<String, dynamic>.from(args));
      }
    } else if (call.method == 'onNetworkChanged') {
      unawaited(_handleNetworkSwitch());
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
    } else if (call.method == 'onBackgroundReconnectTick') {
      if (_initCompleter != null && !_initCompleter!.isCompleted) {
        await _initCompleter!.future;
      }
      if (!isOnline && _pairedPc != null) {
        unawaited(_probeUnlockPort8769());
      }
      if (_appServiceEnabled &&
          !_manualDisconnect &&
          _pairedPc != null &&
          !isOnline &&
          !_isConnecting) {
        unawaited(connectToSavedPc());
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

  Future<bool> _isLocalReachable(PairedPcInfo pc) async {
    if (pc.ip.isEmpty) return false;
    try {
      final probe = await Socket.connect(
        pc.ip,
        pc.port,
        timeout: const Duration(milliseconds: 900),
      );
      probe.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _handleNetworkSwitch() async {
    if (!_appServiceEnabled ||
        _handlingNetworkSwitch ||
        _manualDisconnect ||
        _pairedPc == null) {
      return;
    }
    if (_transferState.active) {
      return;
    }
    _handlingNetworkSwitch = true;

    try {
      final pc = _pairedPc!;
      if (!isOnline) {
        if (!_isConnecting) {
          _reconnectTimer?.cancel();
          unawaited(connectToSavedPc());
        }
        return;
      }

      final localOk = await _isLocalReachable(pc);

      if (_connectionMode == 'local' && !localOk) {
        _statusMessage = 'Switching to Global Cloud...';
        _closeSocketOnly(notify: true);
        unawaited(connectToSavedPc());
      } else if (_connectionMode == 'global' && localOk) {
        _statusMessage = 'Switching to Local Wi-Fi...';
        _closeSocketOnly(notify: false);
        unawaited(connectToSavedPc());
      } else if (_connectionMode == 'global' && !localOk) {
        final probeStart = DateTime.now();
        unawaited(_sendEncrypted({'action': 'heartbeat'}));
        Future<void>.delayed(const Duration(seconds: 3), () {
          if (_appServiceEnabled &&
              isOnline &&
              !_manualDisconnect &&
              _lastServerActivity.isBefore(probeStart)) {
            _statusMessage = 'Reconnecting Global Cloud...';
            _closeSocketOnly(notify: true);
            unawaited(connectToSavedPc());
          }
        });
      }
    } finally {
      _handlingNetworkSwitch = false;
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
      unawaited(_syncLastTransferState());
      if (_pairedPc != null && !_manualDisconnect && !isOnline) {
        _reconnectTimer?.cancel();
        unawaited(connectToSavedPc());
      } else if (isOnline) {
        unawaited(_handleNetworkSwitch());
        unawaited(_sendPhoneTelemetry());
        unawaited(
          _sendPhoneWallpaper(force: _lastSentPhoneWallpaperSig.isEmpty),
        );
        unawaited(_sendContactsAndCallLog());
        Future<void>.delayed(
          const Duration(milliseconds: 250),
          () => syncPhoneClipboardNow(),
        );
      }
    }
  }

  Future<void> sendAppToBackground() async {
    try {
      await _nativeChannel.invokeMethod<bool>('sendToBackground');
    } catch (_) {}
  }

  Future<PermissionStatusMap> getBackgroundPermissionsStatus() async {
    try {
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
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text ?? '';
      if (text.isNotEmpty) {
        _lastSyncedClipboardText = text;
      }
    } catch (_) {}
  }

  Future<bool> pairFromQrJson(
    String rawQr, {
    String phoneName = 'Appu Android',
  }) async {
    if (!_appServiceEnabled) {
      _appServiceEnabled = true;
      try {
        await _prefsStorage.write(key: 'app_service_enabled', value: 'true');
      } catch (_) {}
      await _syncNativeMasterState(true);
    }
    _manualDisconnect = false;
    _reconnectTimer?.cancel();
    try {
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

      if (qrGlobalUrl.isNotEmpty) {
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

      _deviceId ??= await _security.getOrCreateDeviceId();
      final myKeyPair = await _security.generatePairingKeyPair();
      final myPublicKeyB64 = await _security.extractPublicKeyB64(myKeyPair);
      final sharedKey = await _security.deriveSharedKey(
        myKeyPair: myKeyPair,
        pcPublicKeyB64: pcPublicKey,
        pairingTokenB64: token,
      );

      _pendingPairedPc = PairedPcInfo(
        pcId: pcId,
        pcName: pcName,
        ip: ip,
        port: port,
        fingerprint: fingerprint,
        sharedKeyB64: base64Encode(sharedKey),
      );
      _pendingSharedKey = sharedKey;

      unawaited(_startKeepAliveService('Pairing with $pcName...'));

      bool opened = await _openSocketUri(
        Uri.parse('ws://$ip:$port'),
        'Pairing with laptop (Local Wi-Fi)...',
        timeout: const Duration(seconds: 5),
      );
      _connectionMode = 'local';

      if (!opened && _globalWsUrl.isNotEmpty) {
        opened = await _openSocketUri(
          Uri.parse(_globalWsUrl),
          'Pairing via Global Cloud...',
          timeout: const Duration(seconds: 6),
        );
        _connectionMode = 'global';
      }

      if (!opened) {
        _clearPending();
        _status = ConnectionStatus.offline;
        _statusMessage =
            'Could not reach $ip:$port over Local Wi-Fi. Ensure both devices are on the same network.';
        notifyListeners();
        return false;
      }

      _handshakeCompleter = Completer<bool>();
      _channel?.sink.add(
        jsonEncode({
          'type': 'pair_request',
          'device_id': _deviceId,
          'device_name': phoneName,
          'public_key': myPublicKeyB64,
          'token': token,
        }),
      );

      return await _awaitHandshake();
    } catch (e) {
      _clearPending();
      _status = ConnectionStatus.offline;
      _statusMessage = 'QR pairing failed: $e';
      _closeSocketOnly(notify: true);
      return false;
    }
  }

  Future<bool> connectToSavedPc({bool userInitiated = false}) async {
    if (!_appServiceEnabled) {
      _status = ConnectionStatus.offline;
      _statusMessage = 'Powered OFF (All services stopped)';
      notifyListeners();
      if (userInitiated) {
        _emitFeedback('All Connect is turned OFF in Settings');
      }
      return false;
    }

    if (_pairedPc == null || _sharedKeyBytes == null) {
      _statusMessage = 'No paired laptop. Scan QR to connect.';
      notifyListeners();
      return false;
    }

    if (userInitiated) {
      _manualDisconnect = false;
    }

    if (_manualDisconnect || _isConnecting || isOnline) {
      return isOnline;
    }

    _isConnecting = true;
    _reconnectTimer?.cancel();
    _localProbeTimer?.cancel();

    try {
      _deviceId ??= await _security.getOrCreateDeviceId();
      var pc = _pairedPc!;

      unawaited(_startKeepAliveService('Connecting to ${pc.pcName}...'));

      final oldIp = pc.ip;
      final oldGlobal = _globalWsUrl;
      bool opened = await _openSocketUri(
        Uri.parse('ws://${pc.ip}:${pc.port}'),
        'Connecting to ${pc.pcName}...',
        timeout: const Duration(milliseconds: 2500),
      );
      String attemptedMode = 'local';

      if (!opened && _globalWsUrl.isNotEmpty) {
        opened = await _openSocketUri(
          Uri.parse(_globalWsUrl),
          'Connecting via Global Cloud...',
          timeout: const Duration(seconds: 5),
        );
        attemptedMode = 'global';
      }

      if (!opened && _firebaseDbUrl.isNotEmpty) {
        _status = ConnectionStatus.connecting;
        _statusMessage = 'Syncing latest cloud address...';
        notifyListeners();

        final fetched = await _fetchEndpointsFromFirebase(force: userInitiated);
        if (fetched && _pairedPc != null) {
          pc = _pairedPc!;
          if (pc.ip.isNotEmpty && pc.ip != oldIp) {
            opened = await _openSocketUri(
              Uri.parse('ws://${pc.ip}:${pc.port}'),
              'Connecting to ${pc.pcName}...',
              timeout: const Duration(milliseconds: 2500),
            );
            attemptedMode = 'local';
          }
          if (!opened &&
              _globalWsUrl.isNotEmpty &&
              _globalWsUrl != oldGlobal) {
            opened = await _openSocketUri(
              Uri.parse(_globalWsUrl),
              'Connecting via Global Cloud...',
              timeout: const Duration(seconds: 6),
            );
            attemptedMode = 'global';
          }
        }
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
      _channel?.sink.add(
        jsonEncode({
          'type': 'auth',
          'device_id': _deviceId,
          'packet': helloPacket,
        }),
      );
      final ok = await _awaitHandshake();
      if (!ok) {
        _scheduleAutoReconnect();
      }
      return ok;
    } catch (_) {
      _status = ConnectionStatus.offline;
      _statusMessage = 'Reconnecting...';
      _closeSocketOnly(notify: true);
      _scheduleAutoReconnect();
      return false;
    } finally {
      _isConnecting = false;
    }
  }

  void _startLocalReturnProbe() {
    _localProbeTimer?.cancel();
    if (!_appServiceEnabled || _connectionMode != 'global' || _pairedPc == null) {
      return;
    }
    _localProbeTimer = Timer.periodic(const Duration(seconds: 12), (_) async {
      if (!_appServiceEnabled ||
          _manualDisconnect ||
          !isOnline ||
          _connectionMode != 'global' ||
          _transferState.active ||
          _isConnecting) {
        return;
      }
      final pc = _pairedPc;
      if (pc == null) return;
      if (await _isLocalReachable(pc)) {
        _localProbeTimer?.cancel();
        _closeSocketOnly(notify: false);
        unawaited(connectToSavedPc());
      }
    });
  }

  void _scheduleAutoReconnect() {
    if (!_appServiceEnabled ||
        _manualDisconnect ||
        _pairedPc == null ||
        isOnline) {
      return;
    }
    _reconnectTimer?.cancel();
    unawaited(
      _updateKeepAliveNotification(
        'Reconnecting to ${_pairedPc!.pcName}...',
      ),
    );
    _reconnectTimer = Timer(const Duration(seconds: 2), () {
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

  Future<void> sendPowerCommand(String command) async {
    if (!isOnline) {
      return;
    }
    await _sendEncrypted({
      'action': 'power_control',
      'command': command,
    });
  }

  Future<void> sendMouseMove(int dx, int dy) async {
    if (!isOnline || (dx == 0 && dy == 0)) {
      return;
    }
    await _sendEncrypted({
      'action': 'mouse_move',
      'dx': dx,
      'dy': dy,
    });
  }

  Future<void> sendMouseClick(String button, {bool doubleClick = false}) async {
    if (!isOnline) {
      return;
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
    await _sendEncrypted({
      'action': 'mouse_scroll',
      'delta': delta,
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
    var url = match != null
        ? match.group(0)!.replaceAll(RegExp(r'[.,);\]>"\x27]+$'), '')
        : (!trimmed.contains(' ') && trimmed.contains('.')
            ? 'https://$trimmed'
            : '');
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

  Future<List<JsonMap>> fetchPcRoots() async {
    if (!isOnline || !_appServiceEnabled) return const [];
    final completer = Completer<List<JsonMap>>();
    _pcFsRootsCompleter = completer;
    await _sendEncrypted({'action': 'pc_fs_roots'});
    try {
      return await completer.future.timeout(const Duration(seconds: 8));
    } catch (_) {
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
    await _sendEncrypted({
      'action': 'pc_fs_download',
      'paths': paths,
    });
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

  Future<void> sendOcrResult(String text) async {
    if (!isOnline || !_appServiceEnabled) {
      _emitFeedback('Laptop is offline');
      return;
    }
    if (text.trim().isEmpty) return;
    await _sendEncrypted({
      'action': 'ocr_result',
      'text': text.trim(),
    });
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
        final nx = _pendingLaserNx!;
        final ny = _pendingLaserNy!;
        _pendingLaserNx = null;
        _pendingLaserNy = null;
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

      await _sendEncrypted({
        'action': 'enroll_unlock_device',
        'public_key_spki_b64': spkiB64,
        'device_name': _pairedPc?.pcName ?? 'Android Phone',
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

  Future<(bool, String)> unlockPcWithBiometrics() async {
    final pc = _pairedPc;
    final devId = _deviceId;
    if (pc == null || pc.ip.trim().isEmpty || devId == null || devId.isEmpty) {
      return (false, 'Pair with your PC on Local Wi-Fi first');
    }

    Socket? sock;
    try {
      sock = await Socket.connect(
        pc.ip.trim(),
        8769,
        timeout: const Duration(seconds: 4),
      );

      final lineIter = StreamIterator<String>(
        utf8.decoder.bind(sock).transform(const LineSplitter()),
      );

      sock.write('${jsonEncode({'type': 'unlock_hello', 'device_id': devId})}\n');
      await sock.flush();

      if (!await lineIter.moveNext().timeout(const Duration(seconds: 5))) {
        return (false, 'Unlock service closed connection');
      }
      final helloResp = jsonDecode(lineIter.current);
      if (helloResp is! Map) {
        return (false, 'Invalid unlock response from PC');
      }
      if (helloResp['type'] != 'challenge') {
        final errMsg =
            (helloResp['error'] ?? 'Could not get unlock challenge').toString();
        await _checkUnlockNotEnrolledError(errMsg);
        return (false, errMsg);
      }

      final nonceB64 = (helloResp['nonce_b64'] ?? '').toString();
      final pcId = (helloResp['pc_id'] ?? '').toString();
      final ts = (helloResp['ts'] as num?)?.toInt() ?? 0;
      if (nonceB64.isEmpty || pcId.isEmpty || ts == 0) {
        return (false, 'Malformed challenge from PC');
      }

      final nonceBytes = base64Decode(nonceB64);
      final metaBytes = utf8.encode('$pcId$devId$ts');
      final challengeBytes = Uint8List(nonceBytes.length + metaBytes.length)
        ..setRange(0, nonceBytes.length, nonceBytes)
        ..setRange(nonceBytes.length, nonceBytes.length + metaBytes.length, metaBytes);

      final signRes = await _nativeChannel.invokeMethod<dynamic>(
        'signUnlockChallenge',
        {'challenge': challengeBytes, 'pc_name': pc.pcName},
      );
      if (signRes is! Map || signRes['ok'] != true) {
        final errMsg =
            (signRes is Map ? signRes['error']?.toString() : null) ??
                'Fingerprint authentication cancelled';
        await _checkUnlockNotEnrolledError(errMsg);
        return (false, errMsg);
      }

      final sigB64 = (signRes['signature_b64'] ?? '').toString();
      sock.write('${jsonEncode({'type': 'unlock_proof', 'signature_b64': sigB64})}\n');
      await sock.flush();

      if (!await lineIter.moveNext().timeout(const Duration(seconds: 8))) {
        return (false, 'Timed out verifying unlock proof');
      }
      final finalResp = jsonDecode(lineIter.current);
      if (finalResp is Map && finalResp['ok'] == true) {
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
        if (changed) {
          notifyListeners();
        }
        _emitFeedback('Unlocked ${pc.pcName}!');
        return (true, 'Unlock signal sent to ${pc.pcName}!');
      }
      final errMsg = (finalResp is Map ? finalResp['error']?.toString() : null) ??
          'Unlock rejected by PC';
      await _checkUnlockNotEnrolledError(errMsg);
      return (false, errMsg);
    } on TimeoutException {
      return (false, 'Unlock Service (8769) unreachable on Local Wi-Fi');
    } catch (e) {
      return (false, 'Unlock connection failed: $e');
    } finally {
      try {
        sock?.destroy();
      } catch (_) {}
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
    }
    final payload = <String, dynamic>{
      'action': 'presentation_cmd',
      'cmd': cmd,
    };
    if (nx != null) payload['nx'] = nx;
    if (ny != null) payload['ny'] = ny;
    await _sendEncrypted(payload);
  }

  Future<void> unpair() async {
    _manualDisconnect = true;
    _reconnectTimer?.cancel();
    _localProbeTimer?.cancel();
    _closeSocketOnly(notify: false);
    await _stopKeepAliveService();
    await _security.clearPairedPc();
    await _prefsStorage.delete(key: 'global_ws_url');
    await _prefsStorage.delete(key: 'firebase_db_url');
    try {
      await _nativeChannel.invokeMethod<bool>('clearTransferConfig');
    } catch (_) {}
    _pairedPc = null;
    _sharedKeyBytes = null;
    _toggles = {};
    _laptopWallpaperBytes = null;
    _laptopBatteryPercent = null;
    _laptopIsCharging = false;
    _laptopHighBatteryAlerted = false;
    _laptopLowBatteryAlerted = false;
    _lastSyncedClipboardText = '';
    _lastSyncedClipboardImageBytes = null;
    _lastSyncDirection = '';
    _lastSentPhoneWallpaperSig = '';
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
    _reconnectTimer?.cancel();
    _localProbeTimer?.cancel();
    _statusMessage = 'Disconnected';
    _closeSocketOnly(notify: notify);
    unawaited(_stopKeepAliveService());
  }

  void _closeSocketOnly({bool notify = true}) {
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
    _finishHandshake(false);
    _status = ConnectionStatus.offline;
    _pcScreenActive = false;
    pcScreenFrameNotifier.value = null;
    _phoneCameraActive = false;
    _phoneCameraTorch = false;
    _vlcCinemaActive = false;
    _vlcCinemaState = 'stopped';
    _vlcCinemaTitle = '';
    _vlcCinemaStreamUrl = '';
    _vlcCinemaSubtitles = const [];
    _vlcCinemaTimeSec = 0.0;
    _vlcCinemaDurationSec = 0.0;
    _vlcCinemaFileSize = 0;
    _vlcNeedsRestart = false;
    unawaited(
      _nativeChannel.invokeMethod<bool>('stopScreenCast').catchError((_) => false),
    );
    unawaited(
      _nativeChannel.invokeMethod<bool>('stopPhoneCamera').catchError((_) => false),
    );
    if (notify) {
      notifyListeners();
    }
  }

  Future<bool> _openSocketUri(
    Uri uri,
    String message, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    _closeSocketOnly(notify: false);
    _status = ConnectionStatus.connecting;
    _statusMessage = message;
    notifyListeners();

    WebSocketChannel? channel;
    try {
      channel = WebSocketChannel.connect(uri);
      await channel.ready.timeout(timeout);
      _channel = channel;
      _lastServerActivity = DateTime.now();
      _subscription = channel.stream.listen(
        _onRawMessage,
        onError: (_) {
          if (_appServiceEnabled) {
            _statusMessage = 'Reconnecting...';
          }
          _closeSocketOnly(notify: true);
          _scheduleAutoReconnect();
        },
        onDone: () {
          if (_appServiceEnabled && !_manualDisconnect) {
            _statusMessage = 'Reconnecting...';
          }
          _closeSocketOnly(notify: true);
          _scheduleAutoReconnect();
        },
      );
      return true;
    } catch (_) {
      try {
        await channel?.sink.close().timeout(const Duration(milliseconds: 400));
      } catch (_) {}
      _status = ConnectionStatus.offline;
      _statusMessage = !_appServiceEnabled
          ? 'Powered OFF (All services stopped)'
          : (_manualDisconnect
              ? 'Disconnected'
              : 'Waiting for laptop (auto-reconnecting)...');
      notifyListeners();
      return false;
    }
  }

  Future<bool> _awaitHandshake() async {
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
    final decoded = jsonDecode(raw);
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
      await _security.savePairedPc(_pendingPairedPc!);
      _pairedPc = _pendingPairedPc;
      _sharedKeyBytes = _pendingSharedKey;
      _clearPending();
      _applyToggles(welcome['toggles']);
      _applyLaptopBattery(welcome['laptop_battery']);
      unawaited(_applyPcBluetoothFromHandshake(welcome));
      _connectionMode = (welcome['mode'] as String?) ?? _connectionMode;
      await _applyTransferHandshake(welcome);
      _status = ConnectionStatus.online;
      _lastServerActivity = DateTime.now();
      _lastSentPhoneWallpaperSig = '';
      final modeLabel =
          _connectionMode == 'global' ? 'Global Cloud' : 'Local Wi-Fi';
      _statusMessage = '${_pairedPc!.pcName} online ($modeLabel)';
      _startHeartbeat();
      _startClipboardWatcher();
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
    } catch (_) {
      _statusMessage = 'Encryption verification failed';
      _clearPending();
      _finishHandshake(false);
      _closeSocketOnly(notify: true);
    }
  }

  Future<void> _handleAuthResponse(JsonMap msg) async {
    if (msg['ok'] != true) {
      _statusMessage = (msg['message'] as String?) ?? 'Reconnect failed';
      _finishHandshake(false);
      _closeSocketOnly(notify: true);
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
      _applyToggles(ack['toggles']);
      _applyLaptopBattery(ack['laptop_battery']);
      unawaited(_applyPcBluetoothFromHandshake(ack));
      _connectionMode = (ack['mode'] as String?) ?? _connectionMode;
      await _applyTransferHandshake(ack);
      _status = ConnectionStatus.online;
      _lastServerActivity = DateTime.now();
      _lastSentPhoneWallpaperSig = '';
      final modeLabel =
          _connectionMode == 'global' ? 'Global Cloud' : 'Local Wi-Fi';
      _statusMessage = '${_pairedPc!.pcName} online ($modeLabel)';
      _startHeartbeat();
      _startClipboardWatcher();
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
        final nextMode = (payload['mode'] as String?) ?? _connectionMode;
        if (nextMode != _connectionMode) {
          _connectionMode = nextMode;
          if (_connectionMode == 'global') {
            _startLocalReturnProbe();
          } else {
            _localProbeTimer?.cancel();
          }
        }
        _applyLaptopBattery(payload['laptop_battery']);
        if (payload.containsKey('pc_locked')) {
          _pcLocked = payload['pc_locked'] == true;
        }
        unawaited(_applyGlobalUrl(payload['global_ws_url']));
        unawaited(_applyFirebaseUrl(payload['firebase_db_url']));
        _status = ConnectionStatus.online;
        notifyListeners();
      } else if (action == 'phone_fs_request') {
        unawaited(_handlePhoneFsRequest(payload));
      } else if (action == 'sms_request') {
        unawaited(_handleSmsRequest(payload));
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
        unawaited(unpair());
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
        final isLocal = _connectionMode == 'local';
        final toggleOn = _toggles['vlc_cinema_mode'] != false;
        _vlcNeedsRestart = payload['needs_vlc_restart'] == true;
        if (payload.containsKey('pc_locked')) {
          _pcLocked = payload['pc_locked'] == true;
        }
        if (!isLocal || !toggleOn || !rawActive) {
          _vlcCinemaActive = false;
          _vlcCinemaState = 'stopped';
          _vlcCinemaTitle = '';
          _vlcCinemaStreamUrl = '';
          _vlcCinemaSubtitles = const [];
          _vlcCinemaTimeSec = 0.0;
          _vlcCinemaDurationSec = 0.0;
          _vlcCinemaFileSize = 0;
        } else {
          _vlcCinemaActive = true;
          _vlcCinemaState = (payload['state'] ?? 'playing').toString();
          _vlcCinemaTitle = (payload['title'] ?? 'VLC Video').toString();
          _vlcCinemaStreamUrl = (payload['stream_url'] ?? '').toString();
          final rawSubs = payload['subtitles'];
          final subs = <Map<String, String>>[];
          if (rawSubs is List) {
            for (final s in rawSubs) {
              if (s is Map) {
                final name = (s['name'] ?? '').toString();
                final url = (s['url'] ?? '').toString();
                if (url.isNotEmpty) {
                  subs.add({'name': name.isEmpty ? 'Subtitle' : name, 'url': url});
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
      } else if (action == 'control_ack') {
        final silent = payload['silent'] == true;
        final message = payload['message'] as String?;
        if (!silent && message != null && message.isNotEmpty) {
          _emitFeedback(message);
        }
      } else if (action == 'error') {
        final err = (payload['message'] as String?) ?? 'Server error';
        _statusMessage = err;
        _emitFeedback(err);
        notifyListeners();
      }
    } catch (_) {
      // Ignore tampered or unreadable packets
    }
  }

  Future<void> _sendEncrypted(JsonMap data) async {
    if (!_appServiceEnabled ||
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
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!_appServiceEnabled || !isOnline) {
        return;
      }
      final idleSec = DateTime.now().difference(_lastServerActivity).inSeconds;
      if (idleSec >= 9) {
        _statusMessage = 'Switching network...';
        _closeSocketOnly(notify: true);
        unawaited(connectToSavedPc());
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

  void _applyLaptopBattery(Object? raw) {
    if (raw is! Map) return;
    final bat = raw['battery_percent'];
    final pct = bat is num ? bat.round() : null;
    final charging = raw['is_charging'] == true;
    _laptopBatteryPercent = pct;
    _laptopIsCharging = charging;

    if (pct == null || !_appServiceEnabled || _toggles['battery_alerts'] == false) {
      return;
    }

    final pcLabel = _pairedPc?.pcName ?? 'Laptop';
    if (charging) {
      _laptopLowBatteryAlerted = false;
      if (pct >= 95) {
        if (!_laptopHighBatteryAlerted) {
          _laptopHighBatteryAlerted = true;
          _showLocalBatteryAlert(
            '$pcLabel Charged ($pct%)',
            'Laptop battery is full — you can unplug the charger.',
          );
        }
      } else if (pct < 88) {
        _laptopHighBatteryAlerted = false;
      }
    } else {
      _laptopHighBatteryAlerted = false;
      if (pct > 0 && pct <= 20) {
        if (!_laptopLowBatteryAlerted) {
          _laptopLowBatteryAlerted = true;
          _showLocalBatteryAlert(
            '$pcLabel Battery Low ($pct%)',
            'Laptop battery is running low — plug in the charger soon.',
          );
        }
      } else if (pct > 25) {
        _laptopLowBatteryAlerted = false;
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
      });
      final resp = <String, dynamic>{
        'action': 'sms_response',
        'req_id': reqId,
      };
      if (res is Map) {
        res.forEach((k, v) {
          resp[k.toString()] = v;
        });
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
