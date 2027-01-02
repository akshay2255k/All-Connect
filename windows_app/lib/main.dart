import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'about_view.dart';
import 'additional_features_view.dart';
import 'dynamic_packs/dynamic_pack_models.dart';
import 'dynamic_packs/dynamic_pack_store.dart';
import 'dynamic_packs/dynamic_slot_host.dart';
import 'system_setup_cards.dart';
import 'theme/windows_glass_theme.dart';
import 'update_service.dart';
import 'widgets/glass_widgets.dart';
import 'widgets/onboarding_wizard.dart';
import 'widgets/settings_detail_dialogs.dart';

typedef JsonMap = Map<String, dynamic>;

void main(List<String> args) {
  String? initialDesktopUri;
  for (final arg in args) {
    final lower = arg.trim().toLowerCase();
    if (lower.startsWith('tel:') || lower.startsWith('callto:')) {
      initialDesktopUri = arg.trim();
      break;
    }
  }
  runApp(AllConnectWindowsApp(initialDesktopUri: initialDesktopUri));
}

class AllConnectWindowsApp extends StatefulWidget {
  final String? initialDesktopUri;

  const AllConnectWindowsApp({super.key, this.initialDesktopUri});

  @override
  State<AllConnectWindowsApp> createState() => _AllConnectWindowsAppState();
}

class _AllConnectWindowsAppState extends State<AllConnectWindowsApp> {
  final WindowsThemeController _themeController = WindowsThemeController();

  @override
  void initState() {
    super.initState();
    unawaited(_themeController.load());
  }

  @override
  void dispose() {
    _themeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _themeController,
      builder: (context, _) {
        final glassTheme = _themeController.theme;
        final scheme = glassTheme.toColorScheme();
        final themeData = ThemeData(
          useMaterial3: true,
          colorScheme: scheme,
          scaffoldBackgroundColor: glassTheme.baseBg,
          fontFamily: 'Segoe UI',
          dialogTheme: DialogThemeData(
            backgroundColor: glassTheme.glassFillStrong,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(color: glassTheme.glassBorder),
            ),
          ),
        );

        return MaterialApp(
          title: 'All Connect',
          debugShowCheckedModeBanner: false,
          themeMode: glassTheme.isLight ? ThemeMode.light : ThemeMode.dark,
          theme: themeData,
          darkTheme: themeData,
          home: PhoneLinkWorkspace(
            themeController: _themeController,
            initialDesktopUri: widget.initialDesktopUri,
          ),
        );
      },
    );
  }
}

class PhoneNotificationEntry {
  final String id;
  final String appName;
  final String packageName;
  final String iconPath;
  final String notifKey;
  final bool canReply;
  final String title;
  final String text;
  final String otp;
  final int ts;

  const PhoneNotificationEntry({
    required this.id,
    required this.appName,
    this.packageName = '',
    this.iconPath = '',
    required this.notifKey,
    required this.canReply,
    required this.title,
    required this.text,
    required this.otp,
    required this.ts,
  });

  factory PhoneNotificationEntry.fromMap(Map<dynamic, dynamic> map) {
    final key = (map['notif_key'] ?? '').toString();
    return PhoneNotificationEntry(
      id: (map['id'] ?? '').toString(),
      appName: (map['app_name'] ?? 'Phone').toString(),
      packageName: (map['package_name'] ?? '').toString(),
      iconPath: (map['icon_path'] ?? '').toString(),
      notifKey: key,
      canReply: map['can_reply'] == true && key.trim().isNotEmpty,
      title: (map['title'] ?? '').toString(),
      text: (map['text'] ?? '').toString(),
      otp: (map['otp'] ?? '').toString(),
      ts: (map['ts'] is num) ? (map['ts'] as num).toInt() : 0,
    );
  }
}

class PhoneContactEntry {
  final String name;
  final String number;

  const PhoneContactEntry({
    required this.name,
    required this.number,
  });

  factory PhoneContactEntry.fromMap(Map<dynamic, dynamic> map) {
    return PhoneContactEntry(
      name: (map['name'] ?? '').toString(),
      number: (map['number'] ?? '').toString(),
    );
  }
}

class CallLogEntry {
  final String name;
  final String number;
  final String type;
  final int ts;
  final int duration;

  const CallLogEntry({
    required this.name,
    required this.number,
    required this.type,
    required this.ts,
    required this.duration,
  });

  factory CallLogEntry.fromMap(Map<dynamic, dynamic> map) {
    return CallLogEntry(
      name: (map['name'] ?? '').toString(),
      number: (map['number'] ?? '').toString(),
      type: (map['type'] ?? 'other').toString(),
      ts: (map['ts'] is num) ? (map['ts'] as num).toInt() : 0,
      duration: (map['duration'] is num) ? (map['duration'] as num).toInt() : 0,
    );
  }
}

class PhoneLinkWorkspace extends StatefulWidget {
  final WindowsThemeController themeController;
  final String? initialDesktopUri;

  const PhoneLinkWorkspace({
    super.key,
    required this.themeController,
    this.initialDesktopUri,
  });

  @override
  State<PhoneLinkWorkspace> createState() => _PhoneLinkWorkspaceState();
}

class _PhoneLinkWorkspaceState extends State<PhoneLinkWorkspace>
    with WidgetsBindingObserver {
  static const String _ipcHost = '127.0.0.1';
  static const int _ipcPort = 8767;
  static const String _screenViewerUrl = 'ws://127.0.0.1:8765/screen_viewer';
  static const MethodChannel _desktopUriChannel =
      MethodChannel('all_connect/desktop_uri');

  bool _windowHidden = false;
  String _lastStatusSignature = '';
  Map<String, dynamic> _pcFeatureVisibility = const {};

  int _selectedTab = 0;
  String _notifFilter = 'all';
  int _callsSubTab = 0; // 0 = Recent Calls, 1 = Contacts

  Timer? _pollTimer;
  Timer? _callsPollTimer;
  Timer? _clockTimer;
  bool _polling = false;
  bool _pollingCalls = false;
  DateTime _now = DateTime.now();

  // Connection State
  bool _serverOnline = false;
  bool _phoneConnected = false;
  String _connectionMode = 'offline';
  String _pcName = Platform.localHostname;
  String _phoneName = 'Android Phone';
  DateTime? _lastEngineLaunchAttempt;
  int _consecutivePollFailures = 0;
  String _wallpaperHash = '';
  bool _hasPairedDevices = false;
  bool _btOnboardingVerified = false;
  bool _initialStatusReceived = false;
  bool _globalReady = false;
  int _gatewayVersion = 0;
  String _pcId = '';
  String _globalTunnelHealth = 'unavailable';
  bool _bootUnlockReady = false;
  String _securityMode = 'LAN Strict HMAC';
  String _localIp = '--';
  bool _btConnected = false;
  String _pcBtMac = '';
  String _pcBtName = '';
  String _phoneBtMac = '';
  String _phoneBtName = '';
  Map<String, dynamic> _phoneCapabilities = const {};

  // Live Phone Telemetry
  Uint8List? _phoneWallpaperBytes;
  int _batteryPercent = 0;
  bool _isCharging = false;
  bool _wifiConnected = false;
  bool _bluetoothConnected = false;
  bool _hotspotEnabled = false;
  bool _btCallAudioReady = false;
  Map<String, dynamic> _hfpStatus = const {};
  Map<String, dynamic> _callControlsVisibility = const {};
  bool _callSpeakerOn = false;
  int _networkBars = 0;
  String _networkLabel = '';

  // Quick Phone Controls
  bool _dndEnabled = false;
  bool _isMuted = false;
  bool _isRinging = false;
  bool _audioOnLaptop = false;

  // Live Screen Cast State
  WebSocket? _screenSocket;
  StreamSubscription<dynamic>? _screenSub;
  bool _connectingScreenSocket = false;
  bool _screenCastActive = false;
  Uint8List? _screenFrameBytes;
  int _screenWidth = 480;
  int _screenHeight = 1040;
  String _screenStatusHint = '';
  Offset? _pointerDownPos;
  DateTime? _pointerDownTime;
  DateTime _lastScrollSent = DateTime.fromMillisecondsSinceEpoch(0);
  final TextEditingController _remoteTextController = TextEditingController();

  // Data Lists
  List<PhoneNotificationEntry> _notifications = const [];
  List<PhoneContactEntry> _contacts = const [];
  List<CallLogEntry> _callLog = const [];
  final Map<String, TextEditingController> _replyControllers = {};
  final Set<String> _sendingReplyIds = {};
  final Map<String, String> _replyStatusHints = {};

  // Dialer & Search Controllers
  final TextEditingController _dialController = TextEditingController();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _dialFocusNode = FocusNode();
  String _searchQuery = '';
  String _activeCallNumber = '';
  String _activeCallName = '';
  bool _inCall = false;

  // Dynamic Call Bar State (strictly synced with active_call)
  String _callState = 'idle'; // idle | ringing | active
  String _callName = '';
  String _callNumber = '';
  bool _callAudioOnPc = false;
  bool _callMuted = false;
  String _callOutputDevice = '';
  String _callInputDevice = '';
  int _callStartedTs = 0;
  bool _callActionBusy = false;
  Timer? _callDurationTimer;
  List<JsonMap> _callAudioOutputOptions = const [];
  String _selectedCallAudioOut = 'auto';

  // Phone Media & Volume Control State
  bool _mediaVolumeToggleEnabled = true;
  bool _phoneMediaHasSession = false;
  bool _phoneMediaPlaying = false;
  String _phoneMediaTitle = '';
  String _phoneMediaArtist = '';
  String _phoneMediaApp = '';
  bool _phoneMediaNotifAccess = false;
  double _mediaVolumePct = 50;
  double _ringVolumePct = 70;
  String _ringerMode = 'normal';
  bool _draggingMediaSlider = false;
  bool _draggingRingSlider = false;
  bool _mediaBusy = false;
  Timer? _mediaVolDebounce;
  Timer? _ringVolDebounce;
  bool _mmsSupported = false;
  bool _companionPanelEnabled = true;
  bool _companionPanelOpen = false;
  Map<String, dynamic> _adaptiveProfile = const {};
  Map<String, dynamic> _phoneStateMap = const {};
  Map<String, dynamic> _phonePermissionsMap = const {};
  String _mirrorQualityTier = 'auto';
  double _mirrorLiveFps = 0.0;
  double _mirrorLiveBitrateMbps = 0.0;
  bool _perfAuto = true;
  String _perfManualMode = 'balanced';
  String _perfEffectiveMode = 'balanced';
  int _pcSelfBoostPct = 100;
  bool _pcSelfBoostEnabled = true;
  String _mmsImageB64 = '';
  Uint8List? _mmsImageBytes;
  String _mmsImageMime = 'image/jpeg';
  String _mmsImageName = '';
  final Map<String, Uint8List> _mmsMediaCache = {};
  final Map<String, bool> _iconFileExistsCache = {};
  final Set<String> _pullingPhonePaths = {};
  DateTime? _onboardingGraceUntil;
  bool _openingAppWindow = false;
  bool _offlineHotspotBusy = false;
  bool _vlcFullscreenHibernate = false;
  bool _laptopBatteryStandby = false;
  bool _phoneGameModeSuspended = false;
  int _pollTickCount = 0;
  int _smsListGen = 0;
  int _smsThreadGen = 0;
  final ScrollController _smsThreadScrollCtrl = ScrollController();
  final ValueNotifier<int> _mediaUiTick = ValueNotifier<int>(0);
  final ValueNotifier<int> _packsUiTick = ValueNotifier<int>(0);

  String _safeInitial(String s, {String fallback = '?'}) {
    final trimmed = s.trim();
    if (trimmed.isEmpty) return fallback;
    final firstRune = trimmed.runes.first;
    return String.fromCharCode(firstRune).toUpperCase();
  }

  Uint8List? _decodeMmsMediaCached(String b64) {
    if (b64.isEmpty) return null;
    final sig = '${b64.length}:${b64.hashCode}';
    final cached = _mmsMediaCache.remove(sig);
    if (cached != null) {
      _mmsMediaCache[sig] = cached;
      return cached;
    }
    try {
      final bytes = base64Decode(b64);
      if (_mmsMediaCache.length >= 30) {
        _mmsMediaCache.remove(_mmsMediaCache.keys.first);
      }
      _mmsMediaCache[sig] = bytes;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  final WindowsUpdateService _updateService = WindowsUpdateService();

  // Wireless Phone Storage Explorer State
  List<JsonMap> _phoneFsShortcuts = const [];
  List<JsonMap> _phoneFsEntries = const [];
  final Map<String, Uint8List> _phoneFsThumbs = {};
  int _phoneFsGen = 0;
  String _phoneFsPath = '';
  String _phoneFsParent = '';
  String _phoneFsError = '';
  bool _phoneFsLoading = false;
  final TextEditingController _phoneFsSearchCtrl = TextEditingController();
  String _phoneFsSearch = '';

  // Universal Control + Phase 2/3 State
  bool _universalInputActive = false;
  bool _proximityAutoLockEnabled = false;
  bool _universalInputToggleEnabled = true;
  bool _smsSyncToggleEnabled = true;
  bool _phoneCameraToggleEnabled = true;
  bool _vlcCinemaToggleEnabled = true;
  bool _vlcCinemaActive = false;
  bool _vlcNeedsRestart = false;
  String _vlcCinemaTitle = '';
  bool _remoteUnlockToggleEnabled = false;
  bool _remoteUnlockVaultReady = false;
  bool _vcamDllRegistered = false;
  bool _vcamReady = false;
  bool _vcamStreamActive = false;
  String _vcamLens = 'back';
  bool _vcamTorch = false;
  int _vcamRotation = 0;
  String _vcamLastError = '';

  // Full SMS / Messages Inbox State
  List<JsonMap> _smsThreads = const [];
  List<JsonMap> _smsMessages = const [];
  String _selectedSmsThreadId = '';
  String _selectedSmsAddress = '';
  String _selectedSmsName = '';
  bool _smsLoading = false;
  bool _smsThreadLoading = false;
  bool _smsSending = false;
  String _smsError = '';
  final TextEditingController _smsSearchCtrl = TextEditingController();
  final TextEditingController _smsReplyCtrl = TextEditingController();

  // Phone App Launcher State
  List<JsonMap> _phoneApps = const [];
  final Map<String, Uint8List> _phoneAppIcons = {};
  Set<String> _favoriteAppPackages = {};
  bool _appsLoading = false;
  String _appsError = '';
  final TextEditingController _appsSearchCtrl = TextEditingController();
  String _appsSearch = '';

  void _handleIncomingDesktopUri(String raw) {
    final trimmed = raw.trim();
    final lower = trimmed.toLowerCase();
    String body;
    if (lower.startsWith('tel:')) {
      body = trimmed.substring(4);
    } else if (lower.startsWith('callto:')) {
      body = trimmed.substring(7);
    } else {
      return;
    }
    if (body.startsWith('//')) {
      body = body.substring(2);
    }
    try {
      body = Uri.decodeComponent(body);
    } catch (_) {}
    final cleaned = body.replaceAll(RegExp(r'[^+0-9*#()\- ]'), '').trim();
    if (cleaned.isEmpty || !mounted) return;
    setState(() => _selectedTab = 1);
    _dialController.text = cleaned;
    _dialController.selection =
        TextSelection.collapsed(offset: cleaned.length);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _dialFocusNode.requestFocus();
    });
    _showBanner('Ready to call $cleaned');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final hidden = state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive;
    if (hidden != _windowHidden) {
      _windowHidden = hidden;
      if (!hidden && mounted) {
        unawaited(_pollServer());
        unawaited(_pollCallsData());
      }
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _desktopUriChannel.setMethodCallHandler((call) async {
      if (call.method == 'onDesktopUri') {
        final uri = call.arguments?.toString() ?? '';
        if (uri.isNotEmpty) {
          _handleIncomingDesktopUri(uri);
        }
      }
      return null;
    });
    final initialUri = (widget.initialDesktopUri ?? '').trim();
    if (initialUri.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _handleIncomingDesktopUri(initialUri);
      });
    }
    unawaited(_ensurePcEngineRunning());
    unawaited(DynamicPackStore.instance.refreshFromIpc(_sendIpc));
    unawaited(_refreshPcSelfBoostBadge());
    _pollServer();
    _pollCallsData();
    _ensureScreenViewerSocket();
    _pollTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) {
        _pollTickCount++;
        if (_windowHidden) {
          // Throttle hidden/tray polling down to every 12s to save laptop battery
          if (_pollTickCount % 6 == 0) _pollServer();
          return;
        }
        if (_vlcFullscreenHibernate ||
            _laptopBatteryStandby ||
            _phoneGameModeSuspended) {
          // Minimal 10s polling while hibernating, in 20% Battery Standby, or phone game full-stop
          if (_pollTickCount % 5 == 0) _pollServer();
          return;
        }
        _pollServer();
      },
    );
    _callsPollTimer = Timer.periodic(
      const Duration(seconds: 8),
      (_) {
        if (!_windowHidden) _pollCallsData();
      },
    );
    _clockTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) {
        if (mounted && !_windowHidden) {
          setState(() => _now = DateTime.now());
        }
      },
    );
    _searchController.addListener(() {
      if (mounted) {
        setState(
          () => _searchQuery = _searchController.text.trim().toLowerCase(),
        );
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _desktopUriChannel.setMethodCallHandler(null);
    _pollTimer?.cancel();
    _callsPollTimer?.cancel();
    _clockTimer?.cancel();
    _callDurationTimer?.cancel();
    _mediaVolDebounce?.cancel();
    _ringVolDebounce?.cancel();
    _mediaUiTick.dispose();
    _packsUiTick.dispose();
    _updateService.dispose();
    _closeScreenViewerSocket();
    for (final c in _replyControllers.values) {
      c.dispose();
    }
    _replyControllers.clear();
    _remoteTextController.dispose();
    _dialController.dispose();
    _searchController.dispose();
    _dialFocusNode.dispose();
    _phoneFsSearchCtrl.dispose();
    _smsSearchCtrl.dispose();
    _smsReplyCtrl.dispose();
    _smsThreadScrollCtrl.dispose();
    _appsSearchCtrl.dispose();
    super.dispose();
  }

  // ==================== SCREEN STREAM WEBSOCKET ====================

  Future<void> _ensureScreenViewerSocket() async {
    if (_screenSocket != null || _connectingScreenSocket) return;
    _connectingScreenSocket = true;
    try {
      final ws = await WebSocket.connect(_screenViewerUrl)
          .timeout(const Duration(seconds: 2));
      if (!mounted) {
        await ws.close();
        return;
      }
      _screenSocket = ws;
      _screenSub = ws.listen(
        _onScreenViewerMessage,
        onError: (_) => _closeScreenViewerSocket(),
        onDone: _closeScreenViewerSocket,
      );
    } catch (_) {
      _closeScreenViewerSocket();
    } finally {
      _connectingScreenSocket = false;
    }
  }

  void _closeScreenViewerSocket() {
    _screenSub?.cancel();
    _screenSub = null;
    try {
      _screenSocket?.close();
    } catch (_) {}
    _screenSocket = null;
  }

  void _onScreenViewerMessage(dynamic data) {
    if (!mounted) return;
    if (data is List<int>) {
      final bytes = data is Uint8List ? data : Uint8List.fromList(data);
      setState(() {
        _screenFrameBytes = bytes;
        _screenCastActive = true;
      });
      return;
    }
    if (data is String) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map && decoded['type'] == 'screen_state') {
          final active = decoded['active'] == true;
          final w = (decoded['w'] is num) ? (decoded['w'] as num).toInt() : 0;
          final h = (decoded['h'] is num) ? (decoded['h'] as num).toInt() : 0;
          final msg = (decoded['message'] ?? '').toString().trim();
          setState(() {
            _screenCastActive = active;
            if (w > 0 && h > 0) {
              _screenWidth = w;
              _screenHeight = h;
            }
            if (!active) {
              _screenFrameBytes = null;
            }
            if (msg.isNotEmpty) {
              _screenStatusHint = msg;
            }
          });
          if (msg.isNotEmpty && !active) {
            _showBanner(msg);
          }
        }
      } catch (_) {}
    }
  }

  void _sendScreenCmd(JsonMap payload) {
    final ws = _screenSocket;
    if (ws != null) {
      try {
        ws.add(jsonEncode(payload));
        return;
      } catch (_) {
        _closeScreenViewerSocket();
      }
    }
    unawaited(_ensureScreenViewerSocket());
  }

  Future<void> _startScreenMirror() async {
    if (!_phoneConnected) {
      _showBanner('Connect your phone first');
      return;
    }
    await _ensureScreenViewerSocket();
    setState(() {
      _screenStatusHint = 'Tap "Start now" on your phone screen prompt...';
    });
    _showBanner('Approve screen capture prompt on your phone');
    if (_screenSocket != null) {
      _sendScreenCmd({'cmd': 'start'});
    } else {
      await _sendPhoneControl('start_screen_cast');
    }
  }

  Future<void> _stopScreenMirror() async {
    if (_screenSocket != null) {
      _sendScreenCmd({'cmd': 'stop'});
    } else {
      await _sendPhoneControl('stop_screen_cast');
    }
    if (!mounted) return;
    setState(() {
      _screenCastActive = false;
      _screenFrameBytes = null;
      _screenStatusHint = 'Screen mirror stopped';
    });
  }

  void _sendNavKey(String key) {
    if (!_screenCastActive) return;
    _sendScreenCmd({'cmd': 'nav', 'key': key});
  }

  void _sendRemoteText([String? overrideText]) {
    if (!_screenCastActive) return;
    final txt = overrideText ?? _remoteTextController.text;
    if (txt.isEmpty) return;
    _sendScreenCmd({'cmd': 'text', 'text': txt});
    if (overrideText == null) {
      _remoteTextController.clear();
    }
  }

  Rect _computeContainedImageRect(Size containerSize) {
    if (_screenWidth <= 0 || _screenHeight <= 0) {
      return Offset.zero & containerSize;
    }
    final imgAspect = _screenWidth / _screenHeight;
    final boxAspect = containerSize.width / containerSize.height;
    if (boxAspect > imgAspect) {
      final h = containerSize.height;
      final w = h * imgAspect;
      return Rect.fromLTWH((containerSize.width - w) * 0.5, 0, w, h);
    } else {
      final w = containerSize.width;
      final h = w / imgAspect;
      return Rect.fromLTWH(0, (containerSize.height - h) * 0.5, w, h);
    }
  }

  void _handleScreenPointerUp(Offset endPos, Size stageSize) {
    final startPos = _pointerDownPos;
    final startTime = _pointerDownTime;
    _pointerDownPos = null;
    _pointerDownTime = null;
    if (!_screenCastActive || startPos == null || startTime == null) return;
    if (stageSize.width <= 0 || stageSize.height <= 0) return;

    final imgRect = _computeContainedImageRect(stageSize);
    if (imgRect.width <= 1 || imgRect.height <= 1) return;

    final dist = (endPos - startPos).distance;
    if (dist < 10.0) {
      if (!imgRect.contains(endPos)) return;
      final nx = ((endPos.dx - imgRect.left) / imgRect.width).clamp(0.0, 1.0);
      final ny = ((endPos.dy - imgRect.top) / imgRect.height).clamp(0.0, 1.0);
      _sendScreenCmd({'cmd': 'tap', 'x': nx, 'y': ny});
    } else {
      if (!imgRect.contains(startPos) && !imgRect.contains(endPos)) return;
      final nx1 = ((startPos.dx - imgRect.left) / imgRect.width).clamp(0.0, 1.0);
      final ny1 = ((startPos.dy - imgRect.top) / imgRect.height).clamp(0.0, 1.0);
      final nx2 = ((endPos.dx - imgRect.left) / imgRect.width).clamp(0.0, 1.0);
      final ny2 = ((endPos.dy - imgRect.top) / imgRect.height).clamp(0.0, 1.0);
      final ms = DateTime.now()
          .difference(startTime)
          .inMilliseconds
          .clamp(90, 900);
      _sendScreenCmd({
        'cmd': 'swipe',
        'x1': nx1,
        'y1': ny1,
        'x2': nx2,
        'y2': ny2,
        'ms': ms,
      });
    }
  }

  void _handleScreenWheel(PointerScrollEvent event) {
    if (!_screenCastActive) return;
    final now = DateTime.now();
    if (now.difference(_lastScrollSent).inMilliseconds < 150) return;
    _lastScrollSent = now;

    final dy = event.scrollDelta.dy;
    if (dy.abs() < 1.0) return;
    final scrollDown = dy > 0;
    _sendScreenCmd({
      'cmd': 'swipe',
      'x1': 0.5,
      'y1': scrollDown ? 0.68 : 0.32,
      'x2': 0.5,
      'y2': scrollDown ? 0.32 : 0.68,
      'ms': 180,
    });
  }

  // ==================== IPC POLLING ====================

  Future<void> _ensurePcEngineRunning() async {
    final now = DateTime.now();
    if (_lastEngineLaunchAttempt != null &&
        now.difference(_lastEngineLaunchAttempt!).inSeconds < 15) {
      return;
    }
    _lastEngineLaunchAttempt = now;
    try {
      final probe = await Socket.connect(
        _ipcHost,
        8765,
        timeout: const Duration(milliseconds: 550),
      );
      await probe.close();
      return;
    } catch (_) {}

    // Locate bundled pc_engine or dev pc_engine relative to executable
    var dir = File(Platform.resolvedExecutable).parent;
    for (var i = 0; i < 7; i++) {
      final prodEngineExe = File('${dir.path}\\engine\\AllConnectEngine.exe');
      if (await prodEngineExe.exists()) {
        try {
          await Process.start(
            prodEngineExe.path,
            const ['--mode', 'server'],
            workingDirectory: prodEngineExe.parent.path,
            mode: ProcessStartMode.detached,
          );
        } catch (_) {}
        return;
      }
      final legacyBundledExe = File('${dir.path}\\pc_engine\\AllConnectEngine.exe');
      if (await legacyBundledExe.exists()) {
        try {
          await Process.start(
            legacyBundledExe.path,
            const ['--mode', 'server'],
            workingDirectory: legacyBundledExe.parent.path,
            mode: ProcessStartMode.detached,
          );
        } catch (_) {}
        return;
      }
      final devPyw = File('${dir.path}\\pc_engine\\venv\\Scripts\\pythonw.exe');
      final devServer = File('${dir.path}\\pc_engine\\server.py');
      if (await devPyw.exists() && await devServer.exists()) {
        try {
          await Process.start(
            devPyw.path,
            [devServer.path],
            workingDirectory: devServer.parent.path,
            mode: ProcessStartMode.detached,
          );
        } catch (_) {}
        return;
      }
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }
  }

  Future<dynamic> _sendIpc(
    JsonMap payload, {
    Duration timeout = const Duration(milliseconds: 4000),
  }) async {
    Socket? socket;
    try {
      socket = await Socket.connect(_ipcHost, _ipcPort, timeout: timeout);
      socket.write('${jsonEncode(payload)}\n');
      await socket.flush();

      final rawBytes = BytesBuilder(copy: false);
      await for (final chunk in socket.timeout(timeout)) {
        rawBytes.add(chunk);
        if (chunk.contains(0x0A)) {
          break;
        }
      }
      final text = utf8.decode(rawBytes.takeBytes(), allowMalformed: true);
      final line = text.trim().split('\n').first.trim();
      if (line.isEmpty) {
        return {'ok': false, 'message': 'Empty response from server'};
      }
      final decoded = jsonDecode(line);
      if (decoded is Map) {
        return decoded;
      }
      return {'ok': false, 'message': 'Invalid response format'};
    } catch (_) {
      return {'ok': false, 'message': 'Could not reach background engine'};
    } finally {
      try {
        await socket?.close();
      } catch (_) {}
    }
  }

  Future<void> _pollServer() async {
    if (_polling) return;
    _polling = true;
    try {
      var status = await _sendIpc({'action': 'get_status', 'omit_wallpaper': true});
      if (!mounted) return;

      if (status is! Map || status['ok'] != true) {
        _consecutivePollFailures++;
        if (_consecutivePollFailures >= 3) {
          unawaited(_ensurePcEngineRunning());
          if (_serverOnline) {
            setState(() {
              _serverOnline = false;
              _phoneConnected = false;
              _connectionMode = 'offline';
              _callState = 'idle';
              _callName = '';
              _callNumber = '';
              _callAudioOnPc = false;
              _callMuted = false;
              _callOutputDevice = '';
              _callInputDevice = '';
              _callStartedTs = 0;
            });
            _syncCallDurationTimer();
          }
        }
        return;
      }
      _consecutivePollFailures = 0;

      if (_screenSocket == null) {
        unawaited(_ensureScreenViewerSocket());
      }

      var phoneState = (status['phone_state'] as Map?) ?? const {};
      final nextWpHash = (phoneState['wallpaper_hash'] ?? '').toString();
      if (nextWpHash.isNotEmpty && nextWpHash != _wallpaperHash) {
        final fullStatus = await _sendIpc({'action': 'get_status'});
        if (!mounted) return;
        if (fullStatus is Map && fullStatus['ok'] == true) {
          status = fullStatus;
          phoneState = (status['phone_state'] as Map?) ?? const {};
        }
      }
      final devices = (status['connected_devices'] as List?) ?? const [];
      final notifsResp = await _sendIpc({'action': 'get_notifications'});
      if (!mounted) return;

      Uint8List? nextWallpaper = _phoneWallpaperBytes;
      final wpB64 = phoneState['wallpaper_b64'];
      if (wpB64 is String && wpB64.isNotEmpty) {
        try {
          nextWallpaper = base64Decode(wpB64);
          _wallpaperHash = nextWpHash;
        } catch (_) {}
      } else if (nextWpHash.isEmpty && _wallpaperHash.isNotEmpty) {
        _wallpaperHash = '';
        nextWallpaper = null;
      }

      final rawNotifs =
          (notifsResp is Map && notifsResp['notifications'] is List)
              ? (notifsResp['notifications'] as List)
              : const [];
      final parsedNotifs = rawNotifs
          .whereType()
          .map((e) => PhoneNotificationEntry.fromMap(e))
          .toList();

      final rawPcVis = status['pc_feature_visibility'] is Map
          ? Map<String, dynamic>.from(status['pc_feature_visibility'] as Map)
          : (status['adaptive_profile'] is Map &&
                  (status['adaptive_profile'] as Map)['pc_feature_visibility'] is Map
              ? Map<String, dynamic>.from(
                  (status['adaptive_profile'] as Map)['pc_feature_visibility'] as Map,
                )
              : _pcFeatureVisibility);
      WindowsGlassPerf.blurEnabled = rawPcVis['heavy_glass_blur'] != false;

      // Diff incoming status before calling setState() to avoid redundant 2s rebuilds
      final phoneNoWp = Map<String, dynamic>.from(phoneState)..remove('wallpaper_b64');
      final notifSig = parsedNotifs.map((n) => '${n.id}:${n.ts}:${n.text.length}').join(',');
      final sig = jsonEncode({
        'conn': status['connection_mode'],
        'devs': devices,
        'paired': status['has_paired_devices'],
        'bt': status['bt_connected'],
        'hfp': status['hfp_status'],
        'bto': status['bt_onboarding_verified'],
        'ip': status['local_ip'],
        'gurl': status['global_ws_url'],
        'gh': status['global_tunnel_health'],
        'bu': status['boot_unlock_ready'],
        'sec': status['security_mode'],
        'ph': phoneNoWp,
        'tg': status['toggles'],
        'ac': status['active_call'],
        'mq': status['mirror_quality_tier'],
        'fps': status['mirror_live_fps'],
        'mbps': status['mirror_live_bitrate_mbps'],
        'cp': status['companion_panel_open'],
        'vis': rawPcVis,
        'wp': nextWpHash,
        'nf': notifSig,
        'ap': (status['adaptive_profile'] is Map)
            ? (status['adaptive_profile'] as Map)['updated_at']
            : null,
      });
      if (_initialStatusReceived && _serverOnline && sig == _lastStatusSignature) {
        return;
      }
      _lastStatusSignature = sig;

      setState(() {
        _pcFeatureVisibility = rawPcVis;
        if (_selectedTab == 1 && rawPcVis['calls_tab'] == false) {
          _selectedTab = 0;
        } else if (_selectedTab == 4 && rawPcVis['sms_tab'] == false) {
          _selectedTab = 0;
        }
        _serverOnline = true;
        _initialStatusReceived = true;
        _hasPairedDevices =
            status['has_paired_devices'] == true || devices.isNotEmpty;
        _btOnboardingVerified = status['bt_onboarding_verified'] == true;
        _btConnected = status['bt_connected'] == true;
        _pcBtMac = (status['pc_bt_mac'] ?? '').toString();
        _pcBtName = (status['pc_bt_name'] ?? '').toString();
        final rawCaps = phoneState['capabilities'];
        if (rawCaps is Map) {
          _phoneCapabilities = rawCaps.map((k, v) => MapEntry(k.toString(), v));
        } else if (!_hasPairedDevices) {
          _phoneCapabilities = const {};
        }
        _phoneBtMac = (status['phone_bt_mac'] ?? '').toString();
        _phoneBtName = (status['phone_bt_name'] ?? '').toString();
        _vlcFullscreenHibernate = status['vlc_fullscreen_hibernate'] == true;
        _laptopBatteryStandby = status['laptop_battery_standby'] == true;
        _phoneGameModeSuspended = status['phone_game_mode_suspended'] == true;
        _globalReady =
            (status['global_ws_url'] ?? '').toString().trim().isNotEmpty;
        _gatewayVersion = (status['gateway_version'] as num?)?.toInt() ?? 0;
        _pcId = (status['pc_id'] ?? '').toString().trim();
        _globalTunnelHealth =
            (status['global_tunnel_health'] ?? (_globalReady ? 'connected' : 'unavailable'))
                .toString();
        _bootUnlockReady = status['boot_unlock_ready'] == true;
        _securityMode =
            (status['security_mode'] ?? 'LAN Strict HMAC').toString();
        final prevPhoneConnected = _phoneConnected;
        _phoneConnected = devices.isNotEmpty;
        if (prevPhoneConnected != _phoneConnected) {
          _mediaUiTick.value++;
        }
        if (!_phoneConnected) {
          _batteryPercent = 0;
          _isCharging = false;
          _wifiConnected = false;
          _bluetoothConnected = false;
          _hotspotEnabled = false;
          _networkBars = 0;
          _networkLabel = '';
        }
        _connectionMode = (status['connection_mode'] ?? 'offline').toString();
        _pcName = (status['pc_name'] ?? _pcName).toString();
        _localIp = (status['local_ip'] ?? '--').toString();

        if (phoneState['phone_name'] != null) {
          _phoneName = phoneState['phone_name'].toString();
        }
        if (phoneState['battery_percent'] is num) {
          _batteryPercent =
              (phoneState['battery_percent'] as num).round().clamp(0, 100);
        }
        if (phoneState['is_charging'] is bool) {
          _isCharging = phoneState['is_charging'] as bool;
        }
        if (phoneState['wifi_connected'] is bool) {
          _wifiConnected = phoneState['wifi_connected'] as bool;
        }
        if (phoneState['bluetooth_connected'] is bool) {
          _bluetoothConnected = phoneState['bluetooth_connected'] as bool;
        }
        if (phoneState['hotspot_enabled'] is bool) {
          _hotspotEnabled = phoneState['hotspot_enabled'] as bool;
        }
        if (status['hfp_status'] is Map) {
          _hfpStatus = Map<String, dynamic>.from(status['hfp_status'] as Map);
        }
        if (status['call_controls_visibility'] is Map) {
          _callControlsVisibility = Map<String, dynamic>.from(
            status['call_controls_visibility'] as Map,
          );
        }
        if (phoneState['bt_call_audio_ready'] is bool) {
          _btCallAudioReady = phoneState['bt_call_audio_ready'] as bool;
        }
        if (phoneState['network_bars'] is num) {
          _networkBars =
              (phoneState['network_bars'] as num).toInt().clamp(0, 4);
        }
        if (phoneState['network_type'] != null) {
          _networkLabel = phoneState['network_type'].toString();
        }
        if (phoneState['dnd_enabled'] is bool) {
          _dndEnabled = phoneState['dnd_enabled'] as bool;
        }
        if (phoneState['is_muted'] is bool) {
          _isMuted = phoneState['is_muted'] as bool;
        }
        if (phoneState['is_ringing'] is bool) {
          _isRinging = phoneState['is_ringing'] as bool;
        }
        if (phoneState['audio_on_pc'] is bool) {
          _audioOnLaptop = phoneState['audio_on_pc'] as bool;
        }
        if (phoneState['universal_input_active'] is bool) {
          _universalInputActive = phoneState['universal_input_active'] as bool;
        }
        final toggles = status['toggles'];
        if (toggles is Map) {
          if (toggles['proximity_auto_lock'] is bool) {
            _proximityAutoLockEnabled =
                toggles['proximity_auto_lock'] as bool;
          }
          if (toggles['universal_input'] is bool) {
            _universalInputToggleEnabled = toggles['universal_input'] as bool;
          }
          if (toggles['sms_sync'] is bool) {
            _smsSyncToggleEnabled = toggles['sms_sync'] as bool;
          }
          if (toggles['phone_camera'] is bool) {
            _phoneCameraToggleEnabled = toggles['phone_camera'] as bool;
          }
          if (toggles['vlc_cinema_mode'] is bool) {
            _vlcCinemaToggleEnabled = toggles['vlc_cinema_mode'] as bool;
          }
          if (toggles['remote_pc_unlock'] is bool) {
            _remoteUnlockToggleEnabled = toggles['remote_pc_unlock'] as bool;
          }
          if (toggles['companion_side_panel'] is bool) {
            _companionPanelEnabled = toggles['companion_side_panel'] as bool;
          }
          if (toggles['media_volume_control'] is bool) {
            _mediaVolumeToggleEnabled = toggles['media_volume_control'] as bool;
          }
        }
        final mediaMap = status['phone_media_state'];
        if (mediaMap is Map) {
          final nextHas = mediaMap['has_session'] == true;
          final nextPlaying = mediaMap['is_playing'] == true;
          final nextTitle = (mediaMap['title'] ?? '').toString();
          final nextArtist = (mediaMap['artist'] ?? '').toString();
          final nextApp = (mediaMap['app_name'] ?? '').toString();
          final nextNotif = mediaMap['notification_access'] == true;
          final nextRinger = (mediaMap['ringer_mode'] ?? _ringerMode).toString();
          final nextMediaVol = (!_draggingMediaSlider && mediaMap['media_volume'] is num)
              ? (mediaMap['media_volume'] as num).toDouble().clamp(0.0, 100.0)
              : _mediaVolumePct;
          final nextRingVol = (!_draggingRingSlider && mediaMap['ring_volume'] is num)
              ? (mediaMap['ring_volume'] as num).toDouble().clamp(0.0, 100.0)
              : _ringVolumePct;

          final mediaChanged = nextHas != _phoneMediaHasSession ||
              nextPlaying != _phoneMediaPlaying ||
              nextTitle != _phoneMediaTitle ||
              nextArtist != _phoneMediaArtist ||
              nextApp != _phoneMediaApp ||
              nextNotif != _phoneMediaNotifAccess ||
              nextRinger != _ringerMode ||
              (nextMediaVol - _mediaVolumePct).abs() > 0.1 ||
              (nextRingVol - _ringVolumePct).abs() > 0.1;

          _phoneMediaHasSession = nextHas;
          _phoneMediaPlaying = nextPlaying;
          _phoneMediaTitle = nextTitle;
          _phoneMediaArtist = nextArtist;
          _phoneMediaApp = nextApp;
          _phoneMediaNotifAccess = nextNotif;
          _ringerMode = nextRinger;
          _mediaVolumePct = nextMediaVol;
          _ringVolumePct = nextRingVol;
          if (mediaChanged) {
            _mediaUiTick.value++;
          }
        }
        final unlockStatus = status['unlock_status'];
        if (unlockStatus is Map) {
          _remoteUnlockVaultReady = unlockStatus['vault_ready'] == true;
        }
        final vlcStatus = status['vlc_cinema'];
        if (vlcStatus is Map) {
          _vlcCinemaActive = vlcStatus['active'] == true;
          _vlcNeedsRestart = vlcStatus['needs_vlc_restart'] == true;
          _vlcCinemaTitle = (vlcStatus['title'] ?? '').toString();
        }
        final vcamStatus = status['vcam_status'];
        if (vcamStatus is Map) {
          _vcamDllRegistered = vcamStatus['dll_registered'] == true;
          _vcamReady = vcamStatus['vcam_ready'] == true;
          _vcamStreamActive = vcamStatus['stream_active'] == true;
          final lens = vcamStatus['lens']?.toString();
          if (lens == 'front' || lens == 'back') _vcamLens = lens!;
          _vcamTorch = vcamStatus['torch'] == true;
          if (vcamStatus['rotation'] is num) {
            _vcamRotation = (vcamStatus['rotation'] as num).toInt() % 360;
          }
          final nextErr = (vcamStatus['last_error'] ?? '').toString();
          if (nextErr == 'Rejected on Phone' && _vcamLastError != 'Rejected on Phone') {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                _showBanner('Camera Request Rejected on Phone');
              }
            });
          }
          _vcamLastError = nextErr;
        }
        if (phoneState['screen_cast_active'] is bool) {
          final srvCast = phoneState['screen_cast_active'] as bool;
          if (!srvCast && _screenCastActive) {
            _screenCastActive = false;
            _screenFrameBytes = null;
          }
        }
        final caps = phoneState['capabilities'];
        if (caps is Map) {
          _mmsSupported = caps['mms_supported'] == true;
        }
        if (status['adaptive_profile'] is Map) {
          _adaptiveProfile = Map<String, dynamic>.from(
            status['adaptive_profile'] as Map,
          );
          final perf = _adaptiveProfile['performance'];
          if (perf is Map) {
            _perfAuto = perf['auto'] != false;
            final mm = (perf['manual_mode'] ?? 'balanced').toString().toLowerCase();
            if (mm == 'quiet' || mm == 'balanced' || mm == 'performance') {
              _perfManualMode = mm;
            }
            final em = (perf['effective_mode'] ?? _perfManualMode).toString().toLowerCase();
            if (em == 'quiet' || em == 'balanced' || em == 'performance') {
              _perfEffectiveMode = em;
            }
          }
        }
        _phoneStateMap = Map<String, dynamic>.from(phoneState);
        if (phoneState['permissions'] is Map) {
          _phonePermissionsMap = Map<String, dynamic>.from(
            phoneState['permissions'] as Map,
          );
        }
        if (status['mirror_quality_tier'] is String) {
          _mirrorQualityTier = status['mirror_quality_tier'].toString();
        }
        if (status['mirror_live_fps'] is num) {
          _mirrorLiveFps = (status['mirror_live_fps'] as num).toDouble();
        }
        if (status['mirror_live_bitrate_mbps'] is num) {
          _mirrorLiveBitrateMbps =
              (status['mirror_live_bitrate_mbps'] as num).toDouble();
        }
        _companionPanelOpen = status['companion_panel_open'] == true;

        final callMap = status['active_call'];
        if (callMap is Map) {
          final nextState =
              (callMap['state'] ?? 'idle').toString().trim().toLowerCase();
          _callState = (nextState == 'ringing' || nextState == 'active')
              ? nextState
              : 'idle';
          _callName = (callMap['name'] ?? '').toString();
          _callNumber = (callMap['number'] ?? '').toString();
          _callAudioOnPc = callMap['audio_on_pc'] == true;
          _callMuted = callMap['muted'] == true;
          _callSpeakerOn = callMap['speaker_on'] == true;
          _callOutputDevice = (callMap['output_device'] ?? '').toString();
          _callInputDevice = (callMap['input_device'] ?? '').toString();
          _callStartedTs = (callMap['started_ts'] is num)
              ? (callMap['started_ts'] as num).toInt()
              : 0;
          _inCall = _callState == 'active';
          if (_inCall) {
            if (_callNumber.isNotEmpty) _activeCallNumber = _callNumber;
            if (_callName.isNotEmpty) _activeCallName = _callName;
          } else if (_callState == 'idle') {
            _activeCallNumber = '';
            _activeCallName = '';
          }
        }

        _phoneWallpaperBytes = nextWallpaper;
        _notifications = parsedNotifs;
        final activeKeys = parsedNotifs
            .map((n) => n.id.isNotEmpty ? n.id : n.notifKey)
            .where((k) => k.isNotEmpty)
            .toSet();
        final staleKeys = _replyControllers.keys
            .where((k) => !activeKeys.contains(k))
            .toList(growable: false);
        for (final k in staleKeys) {
          _replyControllers.remove(k)?.dispose();
        }
      });
      _syncCallDurationTimer();
    } finally {
      _polling = false;
    }
  }

  Future<void> _pollCallsData() async {
    if (_pollingCalls) return;
    _pollingCalls = true;
    try {
      final resp = await _sendIpc(
        {'action': 'get_calls_data'},
        timeout: const Duration(seconds: 4),
      );
      if (!mounted || resp is! Map || resp['ok'] != true) return;

      final rawContacts = (resp['contacts'] as List?) ?? const [];
      final rawLogs = (resp['call_log'] as List?) ?? const [];

      final parsedContacts = rawContacts
          .whereType()
          .map((e) => PhoneContactEntry.fromMap(e))
          .toList();
      final parsedLogs = rawLogs
          .whereType()
          .map((e) => CallLogEntry.fromMap(e))
          .toList();

      setState(() {
        _contacts = parsedContacts;
        _callLog = parsedLogs;
        if (resp['bt_call_audio_ready'] is bool) {
          _btCallAudioReady = resp['bt_call_audio_ready'] as bool;
        }
      });
    } finally {
      _pollingCalls = false;
    }
  }

  Future<void> _requestFreshCallsSync() async {
    _showBanner('Syncing contacts & recent calls from phone...');
    await _sendIpc({'action': 'refresh_calls_data'});
    await Future<void>.delayed(const Duration(seconds: 2));
    await _pollCallsData();
  }

  void _showBanner(String message) {
    if (!mounted) return;
    final cs = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            message,
            style: TextStyle(color: cs.onInverseSurface, fontSize: 12.5),
          ),
          backgroundColor: cs.inverseSurface,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          width: 420,
          duration: const Duration(seconds: 3),
        ),
      );
  }

  Future<dynamic> _sendPhoneControl(
    String command, {
    JsonMap? extra,
    int timeoutSec = 5,
  }) async {
    final payload = <String, dynamic>{
      'action': 'phone_control',
      'command': command,
    };
    if (extra != null) {
      payload.addAll(extra);
    }
    return _sendIpc(payload, timeout: Duration(seconds: timeoutSec));
  }

  Future<void> _toggleDnd() async {
    final next = !_dndEnabled;
    final resp = await _sendPhoneControl('set_dnd', extra: {'enabled': next});
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      setState(() {
        _dndEnabled = next;
        if (next) _isMuted = true;
      });
      _showBanner(next ? 'Do Not Disturb ON (Mute enabled)' : 'Do Not Disturb disabled');
    } else {
      final msg =
          (resp is Map ? resp['message'] : null) ?? 'Could not change DND';
      _showBanner(msg.toString());
    }
  }

  Future<void> _toggleMute() async {
    final next = !_isMuted;
    final resp = await _sendPhoneControl('set_mute', extra: {'muted': next});
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      setState(() => _isMuted = next);
      _showBanner(next ? 'Phone muted' : 'Phone unmuted');
    } else {
      final msg =
          (resp is Map ? resp['message'] : null) ?? 'Could not change mute';
      _showBanner(msg.toString());
    }
  }

  Future<void> _toggleRingPhone() async {
    final next = !_isRinging;
    final resp = await _sendPhoneControl('ring_phone', extra: {'ring': next});
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      setState(() => _isRinging = next);
      _showBanner(
        next
            ? 'Ringing phone at maximum volume (bypasses Silent & DND)'
            : 'Stopped ringing phone',
      );
    } else {
      final msg =
          (resp is Map ? resp['message'] : null) ?? 'Could not ring phone';
      _showBanner(msg.toString());
    }
  }

  Future<void> _toggleAudioRoute() async {
    if (_callState == 'active') {
      await _sendCallAction(_callAudioOnPc ? 'transfer_to_phone' : 'switch_to_pc');
      return;
    }
    final next = !_audioOnLaptop;
    _showBanner(
      next
          ? 'Routing media audio to This PC...'
          : 'Returning media audio to Phone...',
    );
    final resp = await _sendPhoneControl(
      'transfer_audio',
      extra: {'to_pc': next},
      timeoutSec: 10,
    );
    if (!mounted) return;
    final activeNow = resp is Map && resp['audio_on_pc'] == true;
    setState(() => _audioOnLaptop = activeNow);
    final msg = (resp is Map ? resp['message'] : null) ??
        (activeNow ? 'Media audio active on This PC' : 'Media audio back on Phone');
    _showBanner(msg.toString());
  }

  Future<void> _clearAllNotifications() async {
    await _sendIpc({'action': 'clear_notifications'});
    if (!mounted) return;
    for (final c in _replyControllers.values) {
      c.dispose();
    }
    _replyControllers.clear();
    _sendingReplyIds.clear();
    _replyStatusHints.clear();
    setState(() => _notifications = const []);
    _showBanner('All notifications cleared');
  }

  Future<void> _dismissNotification(PhoneNotificationEntry item) async {
    final entryKey = item.id.isNotEmpty ? item.id : item.notifKey;
    _replyControllers.remove(entryKey)?.dispose();
    _sendingReplyIds.remove(entryKey);
    _replyStatusHints.remove(entryKey);
    setState(() {
      _notifications = _notifications
          .where((n) =>
              !(item.id.isNotEmpty && n.id == item.id) &&
              !(item.notifKey.isNotEmpty && n.notifKey == item.notifKey))
          .toList(growable: false);
    });
    await _sendIpc({
      'action': 'dismiss_notification',
      'notif_key': item.notifKey,
      'id': item.id,
    });
  }

  TextEditingController _replyControllerFor(String entryKey) {
    return _replyControllers.putIfAbsent(
      entryKey,
      () => TextEditingController(),
    );
  }

  Future<void> _sendNotificationReply(PhoneNotificationEntry item) async {
    final entryKey = item.id.isNotEmpty ? item.id : item.notifKey;
    if (!item.canReply || _sendingReplyIds.contains(entryKey)) return;
    final controller = _replyControllerFor(entryKey);
    final replyText = controller.text.trim();
    if (replyText.isEmpty) {
      _showBanner('Type a reply message first');
      return;
    }

    setState(() {
      _sendingReplyIds.add(entryKey);
      _replyStatusHints.remove(entryKey);
    });

    final resp = await _sendIpc({
      'action': 'reply_notification',
      'notif_key': item.notifKey,
      'reply_text': replyText,
    }, timeout: const Duration(seconds: 8));

    if (!mounted) return;
    final ok = resp is Map && resp['ok'] == true;
    final msg = (resp is Map ? resp['message'] : null)?.toString() ??
        (ok ? 'Reply sent!' : 'Could not send reply');

    setState(() {
      _sendingReplyIds.remove(entryKey);
      if (ok) {
        controller.clear();
        _replyStatusHints[entryKey] = 'Reply sent to ${item.appName}';
      } else {
        _replyStatusHints[entryKey] = msg;
      }
    });
    _showBanner(ok ? 'Reply sent to ${item.appName}' : msg);
  }

  Future<void> _placeCallTo(String rawNumber, {String displayName = ''}) async {
    final number = rawNumber.trim();
    if (number.isEmpty) {
      _showBanner('Type or select a phone number first');
      return;
    }
    _dialController.value = TextEditingValue(
      text: number,
      selection: TextSelection.collapsed(offset: number.length),
    );
    final resp = await _sendPhoneControl(
      'place_call',
      extra: {'number': number},
    );
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      final hfpReady = _btCallAudioReady && _hfpStatus['restricted'] != true;
      setState(() {
        _inCall = true;
        _callAudioOnPc = hfpReady;
        _activeCallNumber = number;
        _activeCallName = displayName.trim();
      });
      final label = displayName.isNotEmpty ? displayName : number;
      _showBanner(
        hfpReady
            ? 'Calling $label (Audio: ${_callOutputDevice.isNotEmpty ? _callOutputDevice : "Laptop / BT Headset"})'
            : 'Calling $label (PC HFP audio restricted — audio stays on phone)',
      );
    } else {
      final msg = (resp is Map ? resp['message'] : null) ?? 'Call failed';
      _showBanner(msg.toString());
    }
  }

  Future<void> _endBluetoothCall() async {
    await _sendCallAction('end_call');
    if (!mounted) return;
    setState(() {
      _inCall = false;
      _callState = 'idle';
      _activeCallNumber = '';
      _activeCallName = '';
    });
    _syncCallDurationTimer();
    _showBanner('Call ended');
    Future<void>.delayed(const Duration(seconds: 3), () {
      if (mounted) _pollCallsData();
    });
  }

  void _syncCallDurationTimer() {
    if (_callState == 'active') {
      _callDurationTimer ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) {
          if (mounted && _callState == 'active') {
            setState(() {});
          }
        },
      );
    } else {
      _callDurationTimer?.cancel();
      _callDurationTimer = null;
    }
  }

  Future<void> _sendCallAction(String command) async {
    if (_callActionBusy && command != 'end_call') return;
    setState(() => _callActionBusy = true);
    try {
      final resp = await _sendIpc(
        {'action': 'call_action', 'command': command},
        timeout: const Duration(seconds: 12),
      );
      if (!mounted) return;
      if (resp is Map) {
        final msg = (resp['message'] ?? '').toString().trim();
        if (msg.isNotEmpty) {
          _showBanner(msg);
        }
        final updated = resp['active_call'];
        if (updated is Map) {
          setState(() {
            _callAudioOnPc = updated['audio_on_pc'] == true;
            _callOutputDevice = (updated['output_device'] ?? '').toString();
            _callInputDevice = (updated['input_device'] ?? '').toString();
          });
        }
        if (command == 'toggle_mute' && resp['muted'] is bool) {
          setState(() => _callMuted = resp['muted'] == true);
        } else if (command == 'decline' || command == 'end_call') {
          setState(() {
            _callState = 'idle';
            _inCall = false;
          });
          _syncCallDurationTimer();
        }
      }
      unawaited(_pollServer());
    } finally {
      if (mounted) {
        setState(() => _callActionBusy = false);
      }
    }
  }

  Future<void> _refreshCallAudioDevices() async {
    final resp = await _sendIpc(
      {'action': 'get_call_audio_devices'},
      timeout: const Duration(seconds: 4),
    );
    if (!mounted || resp is! Map || resp['ok'] != true) return;
    final raw = (resp['outputs'] as List?) ?? const [];
    setState(() {
      _callAudioOutputOptions = raw
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      _selectedCallAudioOut =
          (resp['selected_output'] ?? 'auto').toString();
      final outLbl = (resp['active_output_label'] ?? '').toString();
      if (outLbl.isNotEmpty) {
        _callOutputDevice = outLbl;
      }
    });
  }

  final Map<String, DateTime> _lastToggleAtByCmd = {};

  void _sendDebouncedPhoneToggle(String cmd) {
    if (!_phoneConnected) return;
    final now = DateTime.now();
    final prev = _lastToggleAtByCmd[cmd];
    if (prev != null && now.difference(prev).inMilliseconds < 1500) {
      return;
    }
    _lastToggleAtByCmd[cmd] = now;
    unawaited(_sendPhoneControl(cmd));
  }

  Future<void> _selectCallAudioDevice(String choice) async {
    if (choice == '__phone__') {
      await _sendCallAction('transfer_to_phone');
      return;
    }
    final resp = await _sendIpc(
      {
        'action': 'set_call_audio_device',
        'output_name': choice,
        'input_name': choice == 'auto' ? 'auto' : '',
      },
      timeout: const Duration(seconds: 5),
    );
    if (!mounted) return;
    setState(() {
      _selectedCallAudioOut = choice;
      if (resp is Map && resp['ok'] == true) {
        final outDev = (resp['output_device'] ?? '').toString();
        if (outDev.isNotEmpty) _callOutputDevice = outDev;
        final inDev = (resp['input_device'] ?? '').toString();
        if (inDev.isNotEmpty) _callInputDevice = inDev;
      }
    });
    if (!_callAudioOnPc) {
      await _sendCallAction('switch_to_pc');
    } else if (resp is Map && resp['ok'] == true) {
      _showBanner('Audio routed to ${_callOutputDevice.isNotEmpty ? _callOutputDevice : choice}');
    }
  }

  void _applyPhoneMediaResponse(dynamic resp) {
    if (!mounted || resp is! Map) return;
    final stateMap = resp['state'] is Map ? resp['state'] as Map : resp;
    setState(() {
      if (stateMap.containsKey('has_session')) {
        _phoneMediaHasSession = stateMap['has_session'] == true;
      }
      if (stateMap.containsKey('is_playing')) {
        _phoneMediaPlaying = stateMap['is_playing'] == true;
      }
      if (stateMap['title'] != null) {
        _phoneMediaTitle = stateMap['title'].toString();
      }
      if (stateMap['artist'] != null) {
        _phoneMediaArtist = stateMap['artist'].toString();
      }
      if (stateMap['app_name'] != null) {
        _phoneMediaApp = stateMap['app_name'].toString();
      }
      if (stateMap.containsKey('notification_access')) {
        _phoneMediaNotifAccess = stateMap['notification_access'] == true;
      }
      if (stateMap['ringer_mode'] != null) {
        _ringerMode = stateMap['ringer_mode'].toString();
      }
      if (!_draggingMediaSlider && stateMap['media_volume'] is num) {
        _mediaVolumePct =
            (stateMap['media_volume'] as num).toDouble().clamp(0, 100);
      }
      if (!_draggingRingSlider && stateMap['ring_volume'] is num) {
        _ringVolumePct =
            (stateMap['ring_volume'] as num).toDouble().clamp(0, 100);
      }
      _mediaUiTick.value++;
    });
  }

  Future<void> _sendPhoneMediaControl(String command) async {
    if (!_phoneConnected) return;
    final isSkip = command == 'next' || command == 'prev' || command == 'previous';
    if (!isSkip && _mediaBusy) return;
    if (!isSkip) setState(() => _mediaBusy = true);
    try {
      final resp = await _sendIpc(
        {'action': 'phone_media_control', 'command': command},
        timeout: const Duration(seconds: 7),
      );
      if (!mounted) return;
      if (resp is Map && resp['ok'] == true) {
        _applyPhoneMediaResponse(resp);
      } else {
        final msg = (resp is Map ? resp['message']?.toString() : null) ??
            'Media control failed';
        _showBanner(msg);
      }
    } finally {
      if (!isSkip && mounted) setState(() => _mediaBusy = false);
    }
  }

  void _setPhoneVolume(String stream, int pct, {bool immediate = false}) {
    if (!_phoneConnected) return;
    if (stream == 'ring') {
      _ringVolDebounce?.cancel();
    } else {
      _mediaVolDebounce?.cancel();
    }
    Future<void> run() async {
      final resp = await _sendIpc(
        {'action': 'phone_volume_set', 'stream': stream, 'percent': pct},
        timeout: const Duration(seconds: 7),
      );
      if (!mounted) return;
      if (resp is Map && resp['ok'] == true) {
        _applyPhoneMediaResponse(resp);
      } else {
        final msg = (resp is Map ? resp['message']?.toString() : null) ?? '';
        if (msg.isNotEmpty) _showBanner(msg);
      }
    }
    if (immediate) {
      unawaited(run());
    } else {
      final timer = Timer(const Duration(milliseconds: 90), () {
        unawaited(run());
      });
      if (stream == 'ring') {
        _ringVolDebounce = timer;
      } else {
        _mediaVolDebounce = timer;
      }
    }
  }

  Future<void> _togglePhoneMuteMedia() async {
    if (!_phoneConnected) return;
    final resp = await _sendIpc(
      {'action': 'phone_volume_set', 'toggle_mute': true},
      timeout: const Duration(seconds: 7),
    );
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      _applyPhoneMediaResponse(resp);
    } else {
      final msg = (resp is Map ? resp['message']?.toString() : null) ??
          'Mute toggle failed';
      _showBanner(msg);
    }
  }

  Future<void> _setPhoneRingerMode(String mode) async {
    if (!_phoneConnected) return;
    final prev = _ringerMode;
    setState(() => _ringerMode = mode);
    final resp = await _sendIpc(
      {'action': 'phone_ringer_mode', 'mode': mode},
      timeout: const Duration(seconds: 7),
    );
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      _applyPhoneMediaResponse(resp);
    } else {
      setState(() => _ringerMode = prev);
      final msg = (resp is Map ? resp['message']?.toString() : null) ??
          'Could not switch ringer mode';
      _showBanner(msg);
    }
  }

  Future<void> _showMediaVolumeDialog() async {
    unawaited(
      _sendIpc(
        {'action': 'get_phone_media_state'},
        timeout: const Duration(seconds: 6),
      ).then(_applyPhoneMediaResponse),
    );
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        return Dialog(
          backgroundColor: Colors.transparent,
          child: SizedBox(
            width: 460,
            child: StatefulBuilder(
              builder: (_, setDlgState) => GlassContainer(
                theme: widget.themeController.theme,
                strong: true,
                borderRadius: 20,
                padding: const EdgeInsets.all(16),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 620),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Text(
                              'Phone Media & Volume',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                color: cs.onSurface,
                              ),
                            ),
                            const Spacer(),
                            IconButton(
                              icon: const Icon(Icons.close_rounded, size: 18),
                              onPressed: () => Navigator.of(ctx).pop(),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ValueListenableBuilder<int>(
                          valueListenable: _mediaUiTick,
                          builder: (_, _, _) => _buildPhoneMediaVolumeCard(
                            cs,
                            isDark,
                            onLocalChange: () => setDlgState(() {}),
                          ),
                        ),
                        DynamicSlotHost(
                          slot: WindowsMountSlots.mediaPopup,
                          sendIpc: _sendIpc,
                          onBanner: _showBanner,
                          axis: Axis.vertical,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    _draggingMediaSlider = false;
    _draggingRingSlider = false;
  }

  Future<void> _refreshPcSelfBoostBadge() async {
    final resp = await _sendIpc({'action': 'get_volume_booster_state'});
    if (!mounted || resp is! Map || resp['ok'] != true) return;
    setState(() {
      _pcSelfBoostEnabled = resp['enabled'] != false;
      _pcSelfBoostPct =
          ((resp['boost_percent'] as num?)?.toInt() ?? 100).clamp(100, 900);
    });
  }

  Future<void> _showSelfBoostDialog() async {
    final cs = Theme.of(context).colorScheme;
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return Dialog(
          backgroundColor: Colors.transparent,
          child: SizedBox(
            width: 460,
            child: GlassContainer(
              theme: widget.themeController.theme,
              strong: true,
              borderRadius: 20,
              padding: const EdgeInsets.all(16),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.graphic_eq_rounded, size: 18),
                        const SizedBox(width: 8),
                        Text(
                          'Self Boost',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: cs.onSurface,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () => Navigator.of(ctx).pop(),
                        ),
                      ],
                    ),
                    WindowsSelfVolumeBoostCard(
                      packsTick: _packsUiTick,
                      sendIpc: _sendIpc,
                      onBanner: _showBanner,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
    await _refreshPcSelfBoostBadge();
  }

  Future<void> _setPerformanceMode({bool? auto, String? mode}) async {
    final resp = await _sendIpc({
      'action': 'set_performance_mode',
      if (auto != null) 'auto': auto,
      if (mode != null) 'mode': mode,
    });
    if (!mounted || resp is! Map || resp['ok'] != true) return;
    setState(() {
      if (resp['profile'] is Map) {
        _adaptiveProfile = Map<String, dynamic>.from(resp['profile'] as Map);
      }
      if (resp['performance'] is Map) {
        final perf = resp['performance'] as Map;
        _perfAuto = perf['auto'] != false;
        _perfManualMode = (perf['manual_mode'] ?? _perfManualMode).toString();
        _perfEffectiveMode = (perf['effective_mode'] ?? _perfManualMode).toString();
      }
    });
  }

  String _formatCallDuration() {
    if (_callStartedTs <= 0) return '00:00';
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final diff = (nowSec - _callStartedTs).clamp(0, 86400);
    final hrs = diff ~/ 3600;
    final mins = (diff % 3600) ~/ 60;
    final secs = diff % 60;
    final mm = mins.toString().padLeft(2, '0');
    final ss = secs.toString().padLeft(2, '0');
    if (hrs > 0) {
      return '${hrs.toString().padLeft(2, '0')}:$mm:$ss';
    }
    return '$mm:$ss';
  }

  void _insertDigit(String digit) {
    final text = _dialController.text;
    final sel = _dialController.selection;
    final start = sel.isValid ? sel.start : text.length;
    final end = sel.isValid ? sel.end : text.length;
    final nextText = text.replaceRange(start, end, digit);
    _dialController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: start + digit.length),
    );
    _dialFocusNode.requestFocus();
  }

  void _backspaceDigit() {
    final text = _dialController.text;
    if (text.isEmpty) return;
    final sel = _dialController.selection;
    final start = sel.isValid ? sel.start : text.length;
    final end = sel.isValid ? sel.end : text.length;
    if (start != end) {
      final nextText = text.replaceRange(start, end, '');
      _dialController.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: start),
      );
    } else if (start > 0) {
      final nextText = text.replaceRange(start - 1, start, '');
      _dialController.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: start - 1),
      );
    }
    _dialFocusNode.requestFocus();
  }

  void _selectTab(int idx) {
    setState(() => _selectedTab = idx);
    if (idx == 1) {
      _pollCallsData();
      Future<void>.delayed(const Duration(milliseconds: 120), () {
        if (mounted && FocusScope.of(context).focusedChild == null) {
          _dialFocusNode.requestFocus();
        }
      });
    } else if (idx == 2) {
      unawaited(_ensureScreenViewerSocket());
    } else if (idx == 3) {
      unawaited(_loadPhoneDirectory(_phoneFsPath));
    } else if (idx == 4) {
      unawaited(_loadSmsThreads());
    } else if (idx == 5) {
      unawaited(_loadPhoneApps());
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final glassTheme = widget.themeController.theme;

    if (!_initialStatusReceived) {
      final splashTheme =
          WindowsGlassThemeData.forPreset(AppThemePreset.obsidianMinimal);
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: AuroraBackground(
          theme: splashTheme,
          child: Center(
            child: GlassContainer(
              theme: splashTheme,
              strong: true,
              borderRadius: 22,
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 26),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Image.asset(
                      'assets/logo.png',
                      width: 52,
                      height: 52,
                      fit: BoxFit.contain,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'All Connect',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: splashTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: splashTheme.primary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Starting All Connect...',
                    style: TextStyle(
                      fontSize: 12,
                      color: splashTheme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final pcProf = _adaptiveProfile['pc'];
    final hasPcBluetooth =
        pcProf is! Map || pcProf['has_pc_bluetooth'] != false;
    final inOnboardingGrace = _onboardingGraceUntil != null &&
        DateTime.now().isBefore(_onboardingGraceUntil!);
    if (!inOnboardingGrace &&
        (!_hasPairedDevices || (hasPcBluetooth && !_btOnboardingVerified))) {
      return OnboardingWizard(
        sendIpc: _sendIpc,
        pcName: _pcName,
        localIp: _localIp,
        globalReady: _globalReady,
        bluetoothReady: _bluetoothConnected || _btCallAudioReady || _btConnected,
        phoneConnected: _phoneConnected,
        connectedPhoneName: _phoneName,
        btConnected: _btConnected || _btCallAudioReady,
        pcBtMac: _pcBtMac,
        pcBtName: _pcBtName,
        phoneBtMac: _phoneBtMac,
        phoneBtName: _phoneBtName,
        btOnboardingVerified: _btOnboardingVerified,
        onCompleted: () {
          setState(() {
            _hasPairedDevices = true;
            _btOnboardingVerified = true;
            _onboardingGraceUntil =
                DateTime.now().add(const Duration(seconds: 6));
          });
        },
      );
    }

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: AuroraBackground(
        theme: glassTheme,
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 240),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          child: KeyedSubtree(
            key: ValueKey(glassTheme.preset),
            child: _buildThemedLayout(glassTheme, cs, isDark),
          ),
        ),
      ),
    );
  }

  Widget _buildThemedLayout(
    WindowsGlassThemeData glassTheme,
    ColorScheme cs,
    bool isDark,
  ) {
    switch (glassTheme.layout) {
      case WindowsLayoutStructure.topNavLeftPhone:
        // 1. Nebula Glass: Top pill nav + Left phone + Right content
        return Column(
          children: [
            _buildTopCommandBar(cs, isDark, glassTheme: glassTheme),
            _buildActiveCallBar(cs, isDark),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 340,
                      child: _buildCompanionSidebar(
                        cs,
                        isDark,
                        glassTheme: glassTheme,
                      ),
                    ),
                    const SizedBox(width: 18),
                    Expanded(
                      child: _buildWorkspaceContainer(
                        cs,
                        isDark,
                        glassTheme: glassTheme,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );

      case WindowsLayoutStructure.leftRailRightPhone:
        // 2. Crystal Frost: Left slim vertical frosted nav rail + Center content + Right phone
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 204,
                child: _buildLeftNavRail(glassTheme, cs, isDark),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  children: [
                    _buildActiveCallBar(cs, isDark),
                    Expanded(
                      child: _buildWorkspaceContainer(
                        cs,
                        isDark,
                        glassTheme: glassTheme,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              SizedBox(
                width: 332,
                child: _buildCompanionSidebar(
                  cs,
                  isDark,
                  glassTheme: glassTheme,
                ),
              ),
            ],
          ),
        );

      case WindowsLayoutStructure.topStripBottomDock:
        // 3. Cyber Neon: Top horizontal status + quick strip + compact phone left + center canvas + bottom macOS dock
        return Column(
          children: [
            _buildCompactTopStripHeader(glassTheme, cs, isDark),
            _buildActiveCallBar(cs, isDark),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 256,
                      child: _buildCompanionSidebar(
                        cs,
                        isDark,
                        glassTheme: glassTheme,
                        includeQuickControls: false,
                        includeWebcam: false,
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: _buildWorkspaceContainer(
                        cs,
                        isDark,
                        glassTheme: glassTheme,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
              child: Center(
                child: _buildBottomFloatingDock(glassTheme, cs, isDark),
              ),
            ),
          ],
        );

      case WindowsLayoutStructure.rightCommandCenter:
        // 4. Aurora Emerald: Top compact bar + Left content w/ integrated tab strip + Right command center
        return Column(
          children: [
            _buildTopCommandBar(
              cs,
              isDark,
              glassTheme: glassTheme,
              showNav: false,
            ),
            _buildActiveCallBar(cs, isDark),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: _buildWorkspaceContainer(
                        cs,
                        isDark,
                        glassTheme: glassTheme,
                        headerNav: _buildNavigationPill(
                          cs,
                          isDark,
                          glassTheme: glassTheme,
                        ),
                      ),
                    ),
                    const SizedBox(width: 18),
                    SizedBox(
                      width: 344,
                      child: _buildCompanionSidebar(
                        cs,
                        isDark,
                        glassTheme: glassTheme,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );

      case WindowsLayoutStructure.bentoDeck:
        // 5. Sunset Velvet: Split top Bento bar + Left phone/webcam + Right content
        return Column(
          children: [
            _buildBentoTopDeck(glassTheme, cs, isDark),
            _buildActiveCallBar(cs, isDark),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 18),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 312,
                      child: _buildCompanionSidebar(
                        cs,
                        isDark,
                        glassTheme: glassTheme,
                        includeQuickControls: false,
                        includeWebcam: true,
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: _buildWorkspaceContainer(
                        cs,
                        isDark,
                        glassTheme: glassTheme,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );

      case WindowsLayoutStructure.studioBottomStrip:
        // 6. Obsidian Minimal: Top nav + Middle (compact phone + wide content) + Full-width bottom command strip
        return Column(
          children: [
            _buildTopCommandBar(cs, isDark, glassTheme: glassTheme),
            _buildActiveCallBar(cs, isDark),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 268,
                      child: _buildCompanionSidebar(
                        cs,
                        isDark,
                        glassTheme: glassTheme,
                        includeQuickControls: false,
                        includeWebcam: false,
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: _buildWorkspaceContainer(
                        cs,
                        isDark,
                        glassTheme: glassTheme,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
              child: _buildBottomStudioStrip(glassTheme, cs, isDark),
            ),
          ],
        );
    }
  }

  // ==================== TOP BAR ====================

  Widget _buildActiveCallBar(ColorScheme cs, bool isDark) {
    // STRICT VISIBILITY RULE: completely hidden unless ringing or active
    if (_callState != 'ringing' && _callState != 'active') {
      return const SizedBox.shrink();
    }

    final isRinging = _callState == 'ringing';
    final callerTitle = _callName.isNotEmpty
        ? _callName
        : (_callNumber.isNotEmpty
            ? _callNumber
            : (isRinging ? 'Incoming Call' : 'Active Call'));
    final callerSub =
        (_callNumber.isNotEmpty && _callNumber != callerTitle) ? _callNumber : '';

    String routeBadgeLabel;
    IconData routeBadgeIcon;
    Color routeBadgeColor;
    if (!_callAudioOnPc) {
      routeBadgeLabel = 'Phone Earpiece';
      routeBadgeIcon = Icons.phone_android_rounded;
      routeBadgeColor = const Color(0xFF60A5FA);
    } else if (_callOutputDevice.toLowerCase().contains('bt headset')) {
      routeBadgeLabel = 'Bluetooth Headset • ${_callOutputDevice.replaceFirst('BT Headset: ', '')}';
      routeBadgeIcon = Icons.bluetooth_audio_rounded;
      routeBadgeColor = const Color(0xFF00D2B8);
    } else if (_callOutputDevice.toLowerCase().contains('headset')) {
      routeBadgeLabel = _callOutputDevice;
      routeBadgeIcon = Icons.headset_mic_rounded;
      routeBadgeColor = const Color(0xFF00D2B8);
    } else {
      routeBadgeLabel = 'Laptop Mic & Speaker';
      routeBadgeIcon = Icons.computer_rounded;
      routeBadgeColor = const Color(0xFF22C55E);
    }

    final accentColor =
        isRinging ? const Color(0xFF00D2B8) : const Color(0xFF22C55E);

    return Container(
      margin: const EdgeInsets.fromLTRB(20, 10, 20, 0),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: accentColor.withValues(alpha: 0.55),
          width: 1.3,
        ),
        boxShadow: [
          BoxShadow(
            color: accentColor.withValues(alpha: isDark ? 0.14 : 0.08),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: accentColor.withValues(alpha: 0.16),
              shape: BoxShape.circle,
              border: Border.all(color: accentColor.withValues(alpha: 0.5)),
            ),
            child: Icon(
              isRinging ? Icons.ring_volume_rounded : Icons.call_rounded,
              color: accentColor,
              size: 19,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: accentColor.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        isRinging ? 'INCOMING CALL' : 'ACTIVE CALL',
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.6,
                          color: accentColor,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        callerTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                    if (!isRinging) ...[
                      const SizedBox(width: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          _formatCallDuration(),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            color: cs.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    if (callerSub.isNotEmpty) ...[
                      Text(
                        callerSub,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      if (!isRinging) const SizedBox(width: 10),
                    ],
                    if (!isRinging && _callControlsVisibility['pc_audio_route_available'] == true)
                      PopupMenuButton<String>(
                        tooltip: _callInputDevice.isNotEmpty
                            ? 'Output: $routeBadgeLabel\nMic: $_callInputDevice\nClick to switch device'
                            : 'Select call audio device',
                        onOpened: () => unawaited(_refreshCallAudioDevices()),
                        onSelected: (val) => unawaited(_selectCallAudioDevice(val)),
                        itemBuilder: (_) {
                          final items = <PopupMenuEntry<String>>[
                            PopupMenuItem<String>(
                              value: 'auto',
                              child: Row(
                                children: [
                                  Icon(
                                    _selectedCallAudioOut == 'auto' && _callAudioOnPc
                                        ? Icons.check_circle_rounded
                                        : Icons.headset_mic_rounded,
                                    size: 16,
                                    color: routeBadgeColor,
                                  ),
                                  const SizedBox(width: 8),
                                  const Expanded(
                                    child: Text(
                                      'Auto (Active BT Headset / Default)',
                                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ];
                          for (final opt in _callAudioOutputOptions) {
                            final rawName = (opt['name'] ?? '').toString();
                            final lbl = (opt['label'] ?? rawName).toString();
                            final isBt = opt['is_bt'] == true;
                            items.add(
                              PopupMenuItem<String>(
                                value: rawName,
                                child: Row(
                                  children: [
                                    Icon(
                                      isBt
                                          ? Icons.bluetooth_audio_rounded
                                          : Icons.volume_up_rounded,
                                      size: 16,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        '$lbl ($rawName)',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }
                          items.add(const PopupMenuDivider());
                          items.add(
                            const PopupMenuItem<String>(
                              value: '__phone__',
                              child: Row(
                                children: [
                                  Icon(Icons.phone_android_rounded, size: 16),
                                  SizedBox(width: 8),
                                  Text(
                                    'Phone Earpiece',
                                    style: TextStyle(fontSize: 12.5),
                                  ),
                                ],
                              ),
                            ),
                          );
                          return items;
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: routeBadgeColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: routeBadgeColor.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(routeBadgeIcon, size: 12.5, color: routeBadgeColor),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  'Audio: $routeBadgeLabel',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: routeBadgeColor,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 3),
                              Icon(
                                Icons.arrow_drop_down_rounded,
                                size: 14,
                                color: routeBadgeColor,
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (isRinging) ...[
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF16A34A),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(11),
                ),
              ),
              onPressed: _callActionBusy ? null : () => _sendCallAction('answer_on_pc'),
              icon: const Icon(Icons.call_rounded, size: 16),
              label: const Text(
                'Answer (Laptop)',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFDC2626),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(11),
                ),
              ),
              onPressed: _callActionBusy ? null : () => _sendCallAction('decline'),
              icon: const Icon(Icons.call_end_rounded, size: 16),
              label: const Text(
                'Decline',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: cs.onSurfaceVariant,
                side: BorderSide(color: cs.outlineVariant),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(11),
                ),
              ),
              onPressed: _callActionBusy ? null : () => _sendCallAction('ignore'),
              child: const Text(
                'Ignore',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
          ] else ...[
            if (_callControlsVisibility['show_audio_route_toggle'] == true ||
                _callControlsVisibility['pc_audio_route_available'] == true) ...[
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: _callAudioOnPc
                      ? const Color(0xFF60A5FA)
                      : const Color(0xFF00D2B8),
                  side: BorderSide(
                    color: (_callAudioOnPc
                            ? const Color(0xFF60A5FA)
                            : const Color(0xFF00D2B8))
                        .withValues(alpha: 0.55),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11),
                  ),
                ),
                onPressed: _callActionBusy
                    ? null
                    : () => _sendCallAction(
                          _callAudioOnPc ? 'transfer_to_phone' : 'switch_to_pc',
                        ),
                icon: Icon(
                  _callAudioOnPc
                      ? Icons.phone_forwarded_rounded
                      : Icons.headset_rounded,
                  size: 16,
                ),
                label: Text(
                  _callAudioOnPc ? 'Transfer to Phone' : 'Switch to Laptop',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 8),
            ],
            if (_callControlsVisibility['show_mute'] != false) ...[
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: _callMuted
                      ? const Color(0xFFF59E0B).withValues(alpha: 0.16)
                      : null,
                  foregroundColor:
                      _callMuted ? const Color(0xFFF59E0B) : cs.onSurface,
                  side: BorderSide(
                    color: _callMuted
                        ? const Color(0xFFF59E0B)
                        : cs.outlineVariant,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11),
                  ),
                ),
                onPressed: _callActionBusy ? null : () => _sendCallAction('toggle_mute'),
                icon: Icon(
                  _callMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
                  size: 16,
                ),
                label: Text(
                  _callMuted ? 'Unmute' : 'Mute',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 8),
            ],
            if (_callControlsVisibility['show_speaker_loud'] != false) ...[
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: _callSpeakerOn
                      ? const Color(0xFF00D2B8).withValues(alpha: 0.16)
                      : null,
                  foregroundColor:
                      _callSpeakerOn ? const Color(0xFF00D2B8) : cs.onSurface,
                  side: BorderSide(
                    color: _callSpeakerOn
                        ? const Color(0xFF00D2B8)
                        : cs.outlineVariant,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11),
                  ),
                ),
                onPressed: _callActionBusy ? null : () => _sendCallAction('toggle_speaker'),
                icon: Icon(
                  _callSpeakerOn
                      ? Icons.volume_up_rounded
                      : Icons.volume_down_rounded,
                  size: 16,
                ),
                label: Text(
                  _callSpeakerOn ? 'Speaker ON' : 'Speaker',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 8),
            ],
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFDC2626),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(11),
                ),
              ),
              onPressed: _callActionBusy ? null : () => _sendCallAction('end_call'),
              icon: const Icon(Icons.call_end_rounded, size: 16),
              label: const Text(
                'End Call',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ==================== TOP BAR ====================

  Widget _buildStatusBadge(WindowsGlassThemeData glassTheme) {
    final statusColor = _phoneConnected
        ? (_connectionMode == 'global'
            ? const Color(0xFF8B5CF6)
            : glassTheme.success)
        : (_serverOnline ? glassTheme.warning : glassTheme.danger);

    final statusLabel = _phoneConnected
        ? (_connectionMode == 'global' ? 'Cloud • TLS+HMAC' : 'LAN • HMAC')
        : (_serverOnline ? 'Gateway v${_gatewayVersion >= 2 ? _gatewayVersion : 1}' : 'Engine Offline');

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: statusColor.withValues(alpha: glassTheme.isLight ? 0.14 : 0.16),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: statusColor.withValues(alpha: 0.45),
        ),
        boxShadow: [
          if (_phoneConnected)
            BoxShadow(
              color: statusColor.withValues(alpha: 0.25),
              blurRadius: 12,
            ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: statusColor,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: statusColor.withValues(alpha: 0.7),
                  blurRadius: 6,
                ),
              ],
            ),
          ),
          const SizedBox(width: 7),
          Text(
            statusLabel,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: statusColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsIconButton(WindowsGlassThemeData glassTheme) {
    final selected = _selectedTab == 6;
    return AnimatedGlassButton(
      theme: glassTheme,
      primary: selected,
      padding: const EdgeInsets.all(9),
      borderRadius: 11,
      onPressed: () => setState(() => _selectedTab = 6),
      child: Icon(
        selected ? Icons.settings_rounded : Icons.settings_outlined,
        size: 18,
      ),
    );
  }

  Widget _buildBrandHeader(WindowsGlassThemeData glassTheme) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(9),
          child: Image.asset(
            'assets/logo.png',
            width: 34,
            height: 34,
            fit: BoxFit.contain,
          ),
        ),
        const SizedBox(width: 11),
        Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'All Connect',
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
                color: glassTheme.textPrimary,
              ),
            ),
            Text(
              _pcName,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: glassTheme.textSecondary,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildTopCommandBar(
    ColorScheme cs,
    bool isDark, {
    required WindowsGlassThemeData glassTheme,
    bool showNav = true,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
      child: GlassContainer(
        theme: glassTheme,
        strong: true,
        borderRadius: 18,
        height: 60,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: Row(
          children: [
            _buildBrandHeader(glassTheme),
            const SizedBox(width: 14),
            if (showNav)
              Expanded(
                child: Center(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: _buildNavigationPill(
                      cs,
                      isDark,
                      glassTheme: glassTheme,
                    ),
                  ),
                ),
              )
            else
              const Spacer(),
            const SizedBox(width: 12),
            _buildStatusBadge(glassTheme),
            const SizedBox(width: 10),
            _buildSettingsIconButton(glassTheme),
          ],
        ),
      ),
    );
  }

  static const _navItems = [
    (0, Icons.notifications_none_rounded, Icons.notifications_rounded, 'Notifications'),
    (1, Icons.call_outlined, Icons.call_rounded, 'Calls'),
    (2, Icons.smartphone_outlined, Icons.smartphone_rounded, 'Phone Screen'),
    (3, Icons.folder_outlined, Icons.folder_rounded, 'Phone Files'),
    (4, Icons.sms_outlined, Icons.sms_rounded, 'Messages'),
    (5, Icons.apps_outlined, Icons.apps_rounded, 'Apps'),
    (7, Icons.extension_outlined, Icons.extension_rounded, 'Additional'),
  ];

  Widget _buildNavigationPill(
    ColorScheme cs,
    bool isDark, {
    required WindowsGlassThemeData glassTheme,
    bool compact = false,
    bool includeSettings = false,
  }) {
    final items = [
      ..._navItems.where((it) {
        if (it.$1 == 1 && _pcFeatureVisibility['calls_tab'] == false) return false;
        if (it.$1 == 4 && _pcFeatureVisibility['sms_tab'] == false) return false;
        return true;
      }),
      if (includeSettings)
        (6, Icons.settings_outlined, Icons.settings_rounded, 'Settings'),
    ];
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: glassTheme.navPillFill,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: glassTheme.glassBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: items.map((item) {
          final selected = _selectedTab == item.$1;
          final badge = item.$1 == 0 ? _notifications.length : 0;
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: GlassNavPill(
              theme: glassTheme,
              icon: selected ? item.$3 : item.$2,
              label: item.$4,
              selected: selected,
              badgeCount: badge,
              compact: compact,
              onTap: () => _selectTab(item.$1),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildLeftNavRail(
    WindowsGlassThemeData glassTheme,
    ColorScheme cs,
    bool isDark,
  ) {
    return GlassContainer(
      theme: glassTheme,
      strong: true,
      borderRadius: 22,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildBrandHeader(glassTheme),
          const SizedBox(height: 14),
          _buildStatusBadge(glassTheme),
          const SizedBox(height: 18),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: _navItems.map((item) {
                  final selected = _selectedTab == item.$1;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: GlassNavPill(
                      theme: glassTheme,
                      icon: selected ? item.$3 : item.$2,
                      label: item.$4,
                      selected: selected,
                      badgeCount: item.$1 == 0 ? _notifications.length : 0,
                      verticalRail: true,
                      onTap: () => _selectTab(item.$1),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
          const Divider(height: 18),
          GlassNavPill(
            theme: glassTheme,
            icon: _selectedTab == 6
                ? Icons.settings_rounded
                : Icons.settings_outlined,
            label: 'Settings',
            selected: _selectedTab == 6,
            verticalRail: true,
            onTap: () => setState(() => _selectedTab = 6),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactTopStripHeader(
    WindowsGlassThemeData glassTheme,
    ColorScheme cs,
    bool isDark,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
      child: GlassContainer(
        theme: glassTheme,
        strong: true,
        borderRadius: 18,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            _buildBrandHeader(glassTheme),
            const SizedBox(width: 14),
            _buildStatusBadge(glassTheme),
            const SizedBox(width: 14),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: _buildQuickControlsStrip(glassTheme, cs, isDark),
              ),
            ),
            const SizedBox(width: 10),
            _buildSettingsIconButton(glassTheme),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomFloatingDock(
    WindowsGlassThemeData glassTheme,
    ColorScheme cs,
    bool isDark,
  ) {
    return GlassContainer(
      theme: glassTheme,
      strong: true,
      borderRadius: 20,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: _buildNavigationPill(
          cs,
          isDark,
          glassTheme: glassTheme,
          includeSettings: true,
        ),
      ),
    );
  }

  Widget _buildBentoTopDeck(
    WindowsGlassThemeData glassTheme,
    ColorScheme cs,
    bool isDark,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
      child: Row(
        children: [
          Expanded(
            flex: 5,
            child: GlassContainer(
              theme: glassTheme,
              strong: true,
              borderRadius: 18,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                children: [
                  _buildBrandHeader(glassTheme),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: _buildNavigationPill(
                        cs,
                        isDark,
                        glassTheme: glassTheme,
                        compact: true,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 6,
            child: GlassContainer(
              theme: glassTheme,
              strong: true,
              borderRadius: 18,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: _buildQuickControlsStrip(
                        glassTheme,
                        cs,
                        isDark,
                        includeWebcam: false,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  _buildStatusBadge(glassTheme),
                  const SizedBox(width: 8),
                  _buildSettingsIconButton(glassTheme),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomStudioStrip(
    WindowsGlassThemeData glassTheme,
    ColorScheme cs,
    bool isDark,
  ) {
    return GlassContainer(
      theme: glassTheme,
      strong: true,
      borderRadius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: _buildQuickControlsStrip(glassTheme, cs, isDark),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickControlsStrip(
    WindowsGlassThemeData glassTheme,
    ColorScheme cs,
    bool isDark, {
    bool includeWebcam = true,
  }) {
    Widget chip({
      required IconData icon,
      required String label,
      required bool active,
      required Color accent,
      required VoidCallback onTap,
    }) {
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: AnimatedGlassButton(
          theme: glassTheme,
          primary: active,
          accentColor: accent,
          borderRadius: 11,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          onPressed: onTap,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15),
              const SizedBox(width: 6),
              Text(label, style: const TextStyle(fontSize: 11.5)),
            ],
          ),
        ),
      );
    }

    final liveVcam =
        _vcamStreamActive && _phoneConnected && _phoneCameraToggleEnabled;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        chip(
          icon: _dndEnabled
              ? Icons.do_not_disturb_on_rounded
              : Icons.do_not_disturb_off_outlined,
          label: 'DND',
          active: _dndEnabled,
          accent: const Color(0xFF8B5CF6),
          onTap: _toggleDnd,
        ),
        chip(
          icon: _isMuted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
          label: _isMuted ? 'Unmute' : 'Mute',
          active: _isMuted,
          accent: const Color(0xFFEF4444),
          onTap: _toggleMute,
        ),
        chip(
          icon: _isRinging
              ? Icons.notifications_active_rounded
              : Icons.ring_volume_outlined,
          label: _isRinging ? 'Stop Ring' : 'Ring',
          active: _isRinging,
          accent: const Color(0xFFF59E0B),
          onTap: _toggleRingPhone,
        ),
        chip(
          icon: _audioOnLaptop
              ? Icons.laptop_windows_rounded
              : Icons.speaker_phone_rounded,
          label: _audioOnLaptop ? 'Audio: PC' : 'Audio: Phone',
          active: _audioOnLaptop,
          accent: glassTheme.primary,
          onTap: _toggleAudioRoute,
        ),
        chip(
          icon: Icons.keyboard_alt_rounded,
          label: 'Input (Ctrl+Alt+P)',
          active: _universalInputActive,
          accent: const Color(0xFF06B6D4),
          onTap: _toggleUniversalInput,
        ),
        chip(
          icon: Icons.document_scanner_rounded,
          label: 'Scan (Ctrl+Alt+C)',
          active: false,
          accent: const Color(0xFF10B981),
          onTap: _showDocScanChooser,
        ),
        chip(
          icon: _phoneMediaPlaying
              ? Icons.music_note_rounded
              : Icons.tune_rounded,
          label: 'Media',
          active: _phoneMediaPlaying,
          accent: glassTheme.primary,
          onTap: _showMediaVolumeDialog,
        ),
        DynamicSlotHost(
          slot: WindowsMountSlots.bottomBar,
          sendIpc: _sendIpc,
          onBanner: _showBanner,
          nativeBuilders: {
            'self_volume_boost_button': (ctx, entry) {
              final active = _pcSelfBoostEnabled && _pcSelfBoostPct > 100;
              return chip(
                icon: Icons.graphic_eq_rounded,
                label: active
                    ? '${entry.label.isNotEmpty ? entry.label : "Self Boost"} ($_pcSelfBoostPct%)'
                    : (entry.label.isNotEmpty ? entry.label : 'Self Boost'),
                active: active,
                accent: const Color(0xFF00D2B8),
                onTap: _showSelfBoostDialog,
              );
            },
          },
        ),
        if (includeWebcam) ...[
          Container(
            width: 1,
            height: 24,
            margin: const EdgeInsets.symmetric(horizontal: 6),
            color: glassTheme.glassBorder,
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
            decoration: BoxDecoration(
              color: glassTheme.primary.withValues(
                alpha: glassTheme.isLight ? 0.10 : 0.12,
              ),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: glassTheme.primary.withValues(alpha: 0.42),
                width: 1.05,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.videocam_rounded,
                  size: 15,
                  color: glassTheme.primary,
                ),
                const SizedBox(width: 6),
                chip(
                  icon: Icons.cameraswitch_rounded,
                  label: _vcamLens == 'front' ? 'Cam: Front' : 'Cam: Back',
                  active: liveVcam,
                  accent: const Color(0xFF00D2B8),
                  onTap: _phoneCameraToggleEnabled
                      ? () => _updateVcamControl(
                            lens: _vcamLens == 'back' ? 'front' : 'back',
                            torch: false,
                          )
                      : () {},
                ),
                chip(
                  icon: _vcamTorch
                      ? Icons.flash_on_rounded
                      : Icons.flash_off_rounded,
                  label: 'Flash',
                  active: _vcamTorch,
                  accent: const Color(0xFFF59E0B),
                  onTap: (_phoneCameraToggleEnabled && _vcamLens == 'back')
                      ? () => _updateVcamControl(torch: !_vcamTorch)
                      : () {},
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 2),
                  child: AnimatedGlassButton(
                    theme: glassTheme,
                    primary: _vcamRotation != 0,
                    accentColor: glassTheme.secondary,
                    borderRadius: 11,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 7,
                    ),
                    onPressed: _phoneCameraToggleEnabled
                        ? () => _updateVcamControl(
                              rotation: (_vcamRotation + 90) % 360,
                            )
                        : () {},
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.rotate_right_rounded, size: 15),
                        const SizedBox(width: 6),
                        Text(
                          '$_vcamRotation°',
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  // ==================== LEFT COMPANION SIDEBAR ====================

  Widget _buildCompanionSidebar(
    ColorScheme cs,
    bool isDark, {
    required WindowsGlassThemeData glassTheme,
    bool includeQuickControls = true,
    bool includeWebcam = true,
  }) {
    return GlassContainer(
      theme: glassTheme,
      strong: true,
      borderRadius: 22,
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Row(
            children: [
              Tooltip(
                message: 'Companion Side Panel: ${_companionPanelEnabled ? (_companionPanelOpen ? "ON • Open" : "ON") : "OFF"} (Ctrl+Alt+A)',
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () async {
                    final next = !_companionPanelEnabled;
                    setState(() => _companionPanelEnabled = next);
                    await _sendIpc({
                      'action': 'set_toggle',
                      'feature': 'companion_side_panel',
                      'enabled': next,
                    });
                    if (mounted) {
                      _showBanner(
                        next
                            ? 'Companion Side Panel ON (Ctrl+Alt+A)'
                            : 'Companion Side Panel OFF (Ctrl+Alt+A blocked)',
                      );
                    }
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: _companionPanelEnabled
                          ? cs.primary.withValues(alpha: 0.16)
                          : cs.surfaceContainer,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: _companionPanelEnabled
                            ? cs.primary.withValues(alpha: 0.65)
                            : cs.outlineVariant.withValues(alpha: 0.5),
                      ),
                    ),
                    child: Icon(
                      Icons.phone_android_rounded,
                      size: 19,
                      color: _companionPanelEnabled
                          ? cs.primary
                          : cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _phoneName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _phoneConnected
                          ? 'Encrypted Link Active'
                          : 'Waiting for your phone...',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 12),

          Container(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              borderRadius: BorderRadius.circular(13),
              border: Border.all(
                color: cs.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
            child: Row(
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: _phoneConnected
                      ? () => _sendDebouncedPhoneToggle('toggle_bluetooth')
                      : null,
                  child: _buildTelemetryIcon(
                    icon: _bluetoothConnected
                        ? Icons.bluetooth_connected_rounded
                        : Icons.bluetooth_disabled_rounded,
                    active: _bluetoothConnected,
                    activeColor: const Color(0xFF3B82F6),
                    tooltip: !_phoneConnected
                        ? 'Connect phone to toggle Bluetooth'
                        : (_bluetoothConnected
                            ? 'Bluetooth ON (Click to toggle)'
                            : 'Bluetooth OFF (Click to toggle)'),
                    cs: cs,
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: _phoneConnected
                      ? () => _sendDebouncedPhoneToggle('toggle_wifi')
                      : null,
                  child: AnimatedScale(
                    scale: _wifiConnected ? 1.06 : 1.0,
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutBack,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: _wifiConnected
                            ? const Color(0xFF3B82F6).withValues(alpha: 0.16)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: _buildTelemetryIcon(
                        icon: _wifiConnected
                            ? Icons.wifi_rounded
                            : Icons.wifi_off_rounded,
                        active: _wifiConnected,
                        activeColor: const Color(0xFF3B82F6),
                        tooltip: !_phoneConnected
                            ? 'Connect phone to toggle Wi-Fi'
                            : (_wifiConnected
                                ? 'Wi-Fi ON (Click to toggle)'
                                : 'Wi-Fi Off (Click to toggle)'),
                        cs: cs,
                      ),
                    ),
                  ),
                ),
                if (_phoneConnected || _btConnected) ...[
                  const SizedBox(width: 8),
                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () async {
                      if (_phoneConnected) {
                        _sendDebouncedPhoneToggle('toggle_hotspot');
                      } else {
                        if (_offlineHotspotBusy) return;
                        setState(() => _offlineHotspotBusy = true);
                        try {
                          final resp = await _sendIpc({'action': 'offline_bt_hotspot'});
                          if (!mounted) return;
                          if (resp is Map && resp['message'] != null) {
                            _showBanner(resp['message'].toString());
                          }
                        } finally {
                          if (mounted) setState(() => _offlineHotspotBusy = false);
                        }
                      }
                    },
                    child: _buildTelemetryIcon(
                      icon: Icons.wifi_tethering_rounded,
                      active: _hotspotEnabled,
                      activeColor: const Color(0xFFF59E0B),
                      tooltip: _phoneConnected
                          ? (_hotspotEnabled
                              ? 'Hotspot ON (Click to turn OFF)'
                              : 'Hotspot OFF (Click to turn ON)')
                          : 'Bluetooth Instant Hotspot (Click to enable phone hotspot)',
                      cs: cs,
                    ),
                  ),
                ],
                const SizedBox(width: 12),
                _buildSignalBars(cs),
                if (_networkLabel.isNotEmpty) ...[
                  const SizedBox(width: 5),
                  Text(
                    _networkLabel,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: cs.onSurface,
                    ),
                  ),
                ],
                const Spacer(),
                _buildBatteryPill(cs),
              ],
            ),
          ),

          const SizedBox(height: 16),

          Expanded(
            child: Center(
              child: AspectRatio(
                aspectRatio: 9 / 17.8,
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(30),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: isDark
                          ? const [
                              Color(0xFF475569),
                              Color(0xFF1E293B),
                              Color(0xFF334155),
                            ]
                          : const [
                              Color(0xFF94A3B8),
                              Color(0xFFCBD5E1),
                              Color(0xFF64748B),
                            ],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: cs.primary.withValues(alpha: isDark ? 0.14 : 0.08),
                        blurRadius: 28,
                        spreadRadius: -4,
                        offset: const Offset(0, 12),
                      ),
                      BoxShadow(
                        color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.16),
                        blurRadius: 18,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(27),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (_screenFrameBytes != null)
                          Image.memory(
                            _screenFrameBytes!,
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) => const SizedBox.shrink(),
                          )
                        else if (_phoneWallpaperBytes != null)
                          Image.memory(
                            _phoneWallpaperBytes!,
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) => const SizedBox.shrink(),
                          )
                        else
                          const DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  Color(0xFF0A192F),
                                  Color(0xFF0D3B4C),
                                  Color(0xFF14535E),
                                  Color(0xFF1E1B4B),
                                ],
                              ),
                            ),
                          ),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.black.withValues(alpha: 0.42),
                                Colors.transparent,
                                Colors.black.withValues(alpha: 0.65),
                              ],
                            ),
                          ),
                        ),
                        Align(
                          alignment: Alignment.topCenter,
                          child: Container(
                            margin: const EdgeInsets.only(top: 10),
                            width: 11,
                            height: 11,
                            decoration: BoxDecoration(
                              color: Colors.black,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.18),
                                width: 1,
                              ),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 24, 12, 12),
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              return FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.center,
                                child: SizedBox(
                                  width: constraints.maxWidth > 40
                                      ? constraints.maxWidth
                                      : 180,
                                  height: constraints.maxHeight > 220
                                      ? constraints.maxHeight
                                      : 220,
                                  child: Column(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      if (_screenFrameBytes == null)
                                        Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              _formattedClock(),
                                              style: const TextStyle(
                                                fontSize: 30,
                                                fontWeight: FontWeight.w200,
                                                color: Colors.white,
                                                letterSpacing: 1.2,
                                                height: 1.0,
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              _formattedDate(),
                                              style: TextStyle(
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.w600,
                                                color: Colors.white
                                                    .withValues(alpha: 0.8),
                                                letterSpacing: 0.4,
                                              ),
                                            ),
                                            if (_dndEnabled ||
                                                _isMuted ||
                                                _isRinging) ...[
                                              const SizedBox(height: 8),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 9,
                                                  vertical: 3.5,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: Colors.black
                                                      .withValues(alpha: 0.55),
                                                  borderRadius:
                                                      BorderRadius.circular(20),
                                                  border: Border.all(
                                                    color: Colors.white
                                                        .withValues(alpha: 0.18),
                                                  ),
                                                ),
                                                child: Row(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    Icon(
                                                      _isRinging
                                                          ? Icons
                                                              .notifications_active_rounded
                                                          : (_dndEnabled
                                                              ? Icons
                                                                  .do_not_disturb_on_rounded
                                                              : Icons
                                                                  .volume_off_rounded),
                                                      size: 11,
                                                      color: _isRinging
                                                          ? const Color(
                                                              0xFFF59E0B)
                                                          : (_dndEnabled
                                                              ? const Color(
                                                                  0xFFA78BFA)
                                                              : const Color(
                                                                  0xFFF87171)),
                                                    ),
                                                    const SizedBox(width: 5),
                                                    Text(
                                                      _isRinging
                                                          ? 'Ringing'
                                                          : (_dndEnabled
                                                              ? 'DND On'
                                                              : 'Muted'),
                                                      style: const TextStyle(
                                                        fontSize: 10,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color: Colors.white,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ],
                                        )
                                      else
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 9,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.black
                                                .withValues(alpha: 0.6),
                                            borderRadius:
                                                BorderRadius.circular(20),
                                          ),
                                          child: const Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.fiber_manual_record_rounded,
                                                size: 9,
                                                color: Color(0xFF22C55E),
                                              ),
                                              SizedBox(width: 4),
                                              Text(
                                                'LIVE',
                                                style: TextStyle(
                                                  fontSize: 9.5,
                                                  fontWeight: FontWeight.w800,
                                                  color: Colors.white,
                                                  letterSpacing: 0.8,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      InkWell(
                                        borderRadius: BorderRadius.circular(20),
                                        onTap: () {
                                          setState(() => _selectedTab = 2);
                                          if (_phoneConnected &&
                                              !_screenCastActive) {
                                            unawaited(_startScreenMirror());
                                          }
                                        },
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 7,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.black
                                                .withValues(alpha: 0.58),
                                            borderRadius:
                                                BorderRadius.circular(20),
                                            border: Border.all(
                                              color: Colors.white
                                                  .withValues(alpha: 0.24),
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              const Icon(
                                                Icons.cast_connected_rounded,
                                                size: 13,
                                                color: Colors.white,
                                              ),
                                              const SizedBox(width: 6),
                                              Text(
                                                _screenCastActive
                                                    ? 'Control Screen'
                                                    : 'Mirror Screen',
                                                style: const TextStyle(
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.w700,
                                                  color: Colors.white,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),

          if (includeQuickControls) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: _buildControlDeckTile(
                    cs: cs,
                    isDark: isDark,
                    icon: _dndEnabled
                        ? Icons.do_not_disturb_on_rounded
                        : Icons.do_not_disturb_off_outlined,
                    title: 'Do Not Disturb',
                    subtitle: _dndEnabled ? 'Active' : 'Off',
                    active: _dndEnabled,
                    accent: const Color(0xFF8B5CF6),
                    onTap: _toggleDnd,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _buildControlDeckTile(
                    cs: cs,
                    isDark: isDark,
                    icon: _isMuted
                        ? Icons.volume_off_rounded
                        : Icons.volume_up_rounded,
                    title: _isMuted ? 'Unmute' : 'Mute',
                    subtitle: _isMuted ? 'Silent' : 'Sound On',
                    active: _isMuted,
                    accent: const Color(0xFFEF4444),
                    onTap: _toggleMute,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _buildControlDeckTile(
                    cs: cs,
                    isDark: isDark,
                    icon: _isRinging
                        ? Icons.notifications_active_rounded
                        : Icons.ring_volume_outlined,
                    title: _isRinging ? 'Stop Ring' : 'Ring Phone',
                    subtitle: _isRinging ? 'Full Volume' : 'Find Device',
                    active: _isRinging,
                    accent: const Color(0xFFF59E0B),
                    onTap: _toggleRingPhone,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _buildControlDeckTile(
                    cs: cs,
                    isDark: isDark,
                    icon: _audioOnLaptop
                        ? Icons.laptop_windows_rounded
                        : Icons.speaker_phone_rounded,
                    title: 'Audio Route',
                    subtitle: _audioOnLaptop ? 'On Laptop' : 'On Phone',
                    active: _audioOnLaptop,
                    accent: cs.primary,
                    onTap: _toggleAudioRoute,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _buildControlDeckTile(
                    cs: cs,
                    isDark: isDark,
                    icon: Icons.keyboard_alt_rounded,
                    title: 'Universal Input',
                    subtitle: _universalInputActive
                        ? 'Active (Phone)'
                        : 'Ctrl+Alt+P',
                    active: _universalInputActive,
                    accent: const Color(0xFF06B6D4),
                    onTap: _toggleUniversalInput,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _buildControlDeckTile(
                    cs: cs,
                    isDark: isDark,
                    icon: Icons.document_scanner_rounded,
                    title: 'Scan / Snap',
                    subtitle: 'Ctrl+Alt+C',
                    active: false,
                    accent: const Color(0xFF10B981),
                    onTap: _showDocScanChooser,
                  ),
                ),
              ],
            ),
          ],
          if (includeWebcam) ...[
            const SizedBox(height: 10),
            _buildVcamCompanionCard(cs, isDark),
          ],
        ],
      ),
    );
  }

  Widget _buildVcamCompanionCard(ColorScheme cs, bool isDark) {
    final live = _vcamStreamActive && _phoneConnected && _phoneCameraToggleEnabled;
    final rejected = _vcamLastError == 'Rejected on Phone';
    final badgeColor = !_vcamDllRegistered
        ? const Color(0xFFF59E0B)
        : (rejected
            ? const Color(0xFFEF4444)
            : (live
                ? const Color(0xFF10B981)
                : (_vcamReady ? const Color(0xFF0EA5E9) : cs.onSurfaceVariant)));
    final subtitleText = !_phoneCameraToggleEnabled
        ? 'Disabled on Phone App'
        : (!_vcamDllRegistered
            ? 'Register Virtual Camera in Settings > System Setup'
            : (rejected
                ? 'Rejected on Phone'
                : (live
                    ? 'LIVE (${_vcamLens.toUpperCase()}) • $_vcamRotation°'
                    : (_vcamReady
                        ? 'Ready in Camera, Meet & Zoom'
                        : 'Initializing Windows VCam...'))));

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withValues(alpha: 0.04) : Colors.white,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: live
              ? const Color(0xFF10B981).withValues(alpha: 0.45)
              : cs.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.videocam_rounded, size: 16, color: badgeColor),
              const SizedBox(width: 7),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Phone Webcam',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    Text(
                      subtitleText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: badgeColor,
                      ),
                    ),
                  ],
                ),
              ),
              if (live)
                InkWell(
                  onTap: _stopVcam,
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0xFFEF4444).withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Text(
                      'Stop',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFFEF4444),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _buildVcamChip(
                  cs: cs,
                  icon: Icons.cameraswitch_rounded,
                  label: _vcamLens == 'front' ? 'Front' : 'Back',
                  active: false,
                  onTap: _phoneCameraToggleEnabled
                      ? () => _updateVcamControl(
                            lens: _vcamLens == 'back' ? 'front' : 'back',
                            torch: false,
                          )
                      : null,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _buildVcamChip(
                  cs: cs,
                  icon: _vcamTorch ? Icons.flash_on_rounded : Icons.flash_off_rounded,
                  label: 'Flash',
                  active: _vcamTorch,
                  onTap: (_phoneCameraToggleEnabled && _vcamLens == 'back')
                      ? () => _updateVcamControl(torch: !_vcamTorch)
                      : null,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _buildVcamChip(
                  cs: cs,
                  icon: Icons.rotate_right_rounded,
                  label: '$_vcamRotation°',
                  active: _vcamRotation != 0,
                  onTap: _phoneCameraToggleEnabled
                      ? () => _updateVcamControl(rotation: (_vcamRotation + 90) % 360)
                      : null,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildVcamChip({
    required ColorScheme cs,
    required IconData icon,
    required String label,
    required bool active,
    VoidCallback? onTap,
  }) {
    final disabled = onTap == null;
    final fg = disabled
        ? cs.onSurfaceVariant.withValues(alpha: 0.45)
        : (active ? const Color(0xFF0EA5E9) : cs.onSurface);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 6),
        decoration: BoxDecoration(
          color: active
              ? const Color(0xFF0EA5E9).withValues(alpha: 0.14)
              : cs.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 13, color: fg),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTelemetryIcon({
    required IconData icon,
    required bool active,
    required Color activeColor,
    required String tooltip,
    required ColorScheme cs,
  }) {
    return Tooltip(
      message: tooltip,
      child: Icon(
        icon,
        size: 16,
        color: active ? activeColor : cs.onSurfaceVariant.withValues(alpha: 0.45),
      ),
    );
  }

  Widget _buildSignalBars(ColorScheme cs) {
    return Tooltip(
      message: 'Signal: $_networkBars/4 $_networkLabel',
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: List.generate(4, (index) {
          final filled = index < _networkBars;
          return Container(
            width: 3,
            height: 5.0 + (index * 2.7),
            margin: const EdgeInsets.only(right: 1.8),
            decoration: BoxDecoration(
              color: filled
                  ? cs.onSurface
                  : cs.onSurfaceVariant.withValues(alpha: 0.25),
              borderRadius: BorderRadius.circular(1.5),
            ),
          );
        }),
      ),
    );
  }

  Widget _buildBatteryPill(ColorScheme cs) {
    final low = _batteryPercent > 0 && _batteryPercent <= 20;
    final batColor = low
        ? const Color(0xFFEF4444)
        : (_isCharging ? const Color(0xFF22C55E) : cs.onSurface);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          _isCharging
              ? Icons.battery_charging_full_rounded
              : (low ? Icons.battery_alert_rounded : Icons.battery_std_rounded),
          size: 16,
          color: batColor,
        ),
        const SizedBox(width: 2),
        Text(
          (!_phoneConnected || _batteryPercent <= 0) ? '--%' : '$_batteryPercent%',
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w800,
            color: batColor,
          ),
        ),
      ],
    );
  }

  Widget _buildControlDeckTile({
    required ColorScheme cs,
    required bool isDark,
    required IconData icon,
    required String title,
    required String subtitle,
    required bool active,
    required Color accent,
    required VoidCallback onTap,
  }) {
    final glassTheme = widget.themeController.theme;
    return GlassCard(
      theme: glassTheme,
      active: active,
      accentColor: accent,
      borderRadius: 14,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
      onTap: onTap,
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: active
                  ? accent.withValues(alpha: 0.22)
                  : glassTheme.navPillFill,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(
              icon,
              size: 16,
              color: active ? accent : glassTheme.textSecondary,
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: active ? accent : glassTheme.textPrimary,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    color: glassTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formattedClock() {
    final hh = _now.hour.toString().padLeft(2, '0');
    final mm = _now.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  String _formattedDate() {
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final d = days[(_now.weekday - 1).clamp(0, 6)];
    final m = months[(_now.month - 1).clamp(0, 11)];
    return '$d, $m ${_now.day}';
  }

  // ==================== RIGHT WORKSPACE ====================

  Widget _buildWorkspaceContainer(
    ColorScheme cs,
    bool isDark, {
    required WindowsGlassThemeData glassTheme,
    Widget? headerNav,
  }) {
    final tabWidget = switch (_selectedTab) {
      0 => _buildNotificationsWorkspace(cs, isDark),
      1 => _buildCallsWorkspace(cs, isDark),
      2 => _buildPhoneScreenWorkspace(cs, isDark),
      3 => _buildPhoneFilesWorkspace(cs, isDark),
      4 => _buildMessagesWorkspace(cs, isDark),
      5 => _buildAppsWorkspace(cs, isDark),
      7 => AdditionalFeaturesView(
        key: const ValueKey('additional_features_tab'),
        sendIpc: _sendIpc,
        onBanner: _showBanner,
        onPacksChanged: () {
          _packsUiTick.value++;
          unawaited(DynamicPackStore.instance.refreshFromIpc(_sendIpc));
          unawaited(_refreshPcSelfBoostBadge());
        },
      ),
      _ => _buildSettingsWorkspace(cs, isDark),
    };

    return GlassContainer(
      theme: glassTheme,
      strong: true,
      borderRadius: 22,
      padding: const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (headerNav != null) ...[
            Center(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: headerNav,
              ),
            ),
            const SizedBox(height: 16),
          ],
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) {
                final slide = Tween<Offset>(
                  begin: const Offset(0, 0.025),
                  end: Offset.zero,
                ).animate(animation);
                return FadeTransition(
                  opacity: animation,
                  child: SlideTransition(position: slide, child: child),
                );
              },
              child: KeyedSubtree(
                key: ValueKey(_selectedTab),
                child: tabWidget,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // -------------------- TAB 0: NOTIFICATIONS --------------------

  List<PhoneNotificationEntry> _filteredNotifications() {
    if (_notifFilter == 'all') return _notifications;
    return _notifications.where((item) {
      final app = item.appName.toLowerCase();
      switch (_notifFilter) {
        case 'otp':
          return item.otp.isNotEmpty;
        case 'whatsapp':
          return app.contains('whatsapp');
        case 'instagram':
          return app.contains('instagram');
        case 'messages':
          return app.contains('message') || app.contains('sms');
        default:
          return true;
      }
    }).toList();
  }

  Color _appBadgeColor(String appName, bool hasOtp, ColorScheme cs) {
    if (hasOtp) return const Color(0xFFF59E0B);
    final low = appName.toLowerCase();
    if (low.contains('whatsapp')) return const Color(0xFF22C55E);
    if (low.contains('instagram')) return const Color(0xFFEC4899);
    if (low.contains('message') || low.contains('sms')) {
      return const Color(0xFF3B82F6);
    }
    return cs.primary;
  }

  IconData _appBadgeIcon(String appName, bool hasOtp) {
    if (hasOtp) return Icons.password_rounded;
    final low = appName.toLowerCase();
    if (low.contains('whatsapp')) return Icons.chat_rounded;
    if (low.contains('instagram')) return Icons.camera_alt_rounded;
    if (low.contains('message') || low.contains('sms')) {
      return Icons.sms_rounded;
    }
    return Icons.notifications_rounded;
  }

  Widget _buildPhoneMediaVolumeCard(
    ColorScheme cs,
    bool isDark, {
    VoidCallback? onLocalChange,
  }) {
    final glassTheme = widget.themeController.theme;
    final enabled = _phoneConnected && _mediaVolumeToggleEnabled;
    final hasTrack = _phoneMediaTitle.trim().isNotEmpty;
    final trackTitle = hasTrack
        ? _phoneMediaTitle
        : (_phoneMediaPlaying ? 'Playing on Phone' : 'No active media');
    final trackSub = hasTrack
        ? [
            if (_phoneMediaArtist.isNotEmpty) _phoneMediaArtist,
            if (_phoneMediaApp.isNotEmpty) _phoneMediaApp,
          ].join(' • ')
        : (_phoneMediaHasSession && _phoneMediaApp.isNotEmpty
            ? _phoneMediaApp
            : (_phoneConnected
                ? (_phoneMediaNotifAccess
                    ? 'Start Spotify, YouTube, or music on phone'
                    : 'Enable Notification Access on phone for track metadata')
                : 'Connect phone to control media & volume'));
    final monoFill = isDark
        ? Colors.white.withValues(alpha: 0.045)
        : Colors.black.withValues(alpha: 0.035);
    final monoBorder = glassTheme.glassBorder;

    Widget ringerPill(String mode, String label, IconData icon) {
      final selected = _ringerMode == mode;
      return InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: enabled
            ? () {
                onLocalChange?.call();
                unawaited(_setPhoneRingerMode(mode));
              }
            : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            color: selected
                ? cs.onSurface.withValues(alpha: isDark ? 0.16 : 0.12)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected
                  ? cs.onSurface.withValues(alpha: 0.45)
                  : monoBorder,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 13,
                color: selected ? cs.onSurface : cs.onSurfaceVariant,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? cs.onSurface : cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: monoFill,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: monoBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: cs.onSurface.withValues(alpha: isDark ? 0.10 : 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: monoBorder),
                ),
                child: Icon(
                  _phoneMediaPlaying
                      ? Icons.equalizer_rounded
                      : Icons.music_note_rounded,
                  size: 17,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      trackTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    Text(
                      trackSub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Previous Track',
                onPressed: enabled
                    ? () => unawaited(_sendPhoneMediaControl('previous'))
                    : null,
                icon: const Icon(Icons.skip_previous_rounded, size: 20),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor:
                      cs.onSurface.withValues(alpha: isDark ? 0.16 : 0.88),
                  foregroundColor: isDark ? Colors.white : Colors.white,
                  minimumSize: const Size(38, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: enabled
                    ? () => unawaited(_sendPhoneMediaControl('play_pause'))
                    : null,
                child: Icon(
                  _phoneMediaPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  size: 19,
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Next Track',
                onPressed: enabled
                    ? () => unawaited(_sendPhoneMediaControl('next'))
                    : null,
                icon: const Icon(Icons.skip_next_rounded, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(Icons.volume_up_rounded, size: 15, color: cs.onSurfaceVariant),
              const SizedBox(width: 6),
              SizedBox(
                width: 42,
                child: Text(
                  'Media',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 6),
                    overlayShape:
                        const RoundSliderOverlayShape(overlayRadius: 12),
                    activeTrackColor: cs.onSurface.withValues(alpha: 0.82),
                    inactiveTrackColor: cs.onSurface.withValues(alpha: 0.16),
                    thumbColor: cs.onSurface,
                  ),
                  child: Slider(
                    value: _mediaVolumePct.clamp(0, 100),
                    min: 0,
                    max: 100,
                    onChanged: enabled
                        ? (v) {
                            setState(() {
                              _draggingMediaSlider = true;
                              _mediaVolumePct = v;
                            });
                            onLocalChange?.call();
                            _setPhoneVolume('media', v.round());
                          }
                        : null,
                    onChangeEnd: enabled
                        ? (v) {
                            setState(() => _draggingMediaSlider = false);
                            onLocalChange?.call();
                            _setPhoneVolume('media', v.round(), immediate: true);
                          }
                        : null,
                  ),
                ),
              ),
              SizedBox(
                width: 34,
                child: Text(
                  '${_mediaVolumePct.round()}%',
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Icon(Icons.notifications_rounded, size: 15, color: cs.onSurfaceVariant),
              const SizedBox(width: 4),
              SizedBox(
                width: 34,
                child: Text(
                  'Ring',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 6),
                    overlayShape:
                        const RoundSliderOverlayShape(overlayRadius: 12),
                    activeTrackColor: cs.onSurface.withValues(alpha: 0.72),
                    inactiveTrackColor: cs.onSurface.withValues(alpha: 0.16),
                    thumbColor: cs.onSurface,
                  ),
                  child: Slider(
                    value: _ringVolumePct.clamp(0, 100),
                    min: 0,
                    max: 100,
                    onChanged: enabled
                        ? (v) {
                            setState(() {
                              _draggingRingSlider = true;
                              _ringVolumePct = v;
                            });
                            onLocalChange?.call();
                            _setPhoneVolume('ring', v.round());
                          }
                        : null,
                    onChangeEnd: enabled
                        ? (v) {
                            setState(() => _draggingRingSlider = false);
                            onLocalChange?.call();
                            _setPhoneVolume('ring', v.round(), immediate: true);
                          }
                        : null,
                  ),
                ),
              ),
              SizedBox(
                width: 34,
                child: Text(
                  '${_ringVolumePct.round()}%',
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: enabled
                    ? () {
                        onLocalChange?.call();
                        unawaited(_togglePhoneMuteMedia());
                      }
                    : null,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  decoration: BoxDecoration(
                    color: _mediaVolumePct == 0
                        ? const Color(0xFFEF4444).withValues(alpha: 0.16)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: monoBorder),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _mediaVolumePct == 0
                            ? Icons.volume_off_rounded
                            : Icons.volume_mute_rounded,
                        size: 13,
                        color: cs.onSurface,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _mediaVolumePct == 0 ? 'Unmute' : 'Mute',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: cs.onSurface,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              ringerPill('normal', 'Normal', Icons.notifications_active_rounded),
              ringerPill('vibrate', 'Vibrate', Icons.vibration_rounded),
              ringerPill('silent', 'Silent', Icons.notifications_off_rounded),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildNotificationsWorkspace(ColorScheme cs, bool isDark) {
    final visible = _filteredNotifications();
    const filters = [
      ('all', 'All'),
      ('otp', 'OTP Codes'),
      ('whatsapp', 'WhatsApp'),
      ('instagram', 'Instagram'),
      ('messages', 'Messages'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Notifications',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Live alerts from WhatsApp, Instagram, Messages & auto-copied OTPs',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ],
            ),
            const Spacer(),
            if (_notifications.isNotEmpty)
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: _clearAllNotifications,
                icon: const Icon(Icons.clear_all_rounded, size: 17),
                label: const Text('Clear all'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: filters.map((f) {
            final active = _notifFilter == f.$1;
            return InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => setState(() => _notifFilter = f.$1),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                padding:
                    const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
                decoration: BoxDecoration(
                  color: active
                      ? cs.primary.withValues(alpha: isDark ? 0.18 : 0.12)
                      : cs.surfaceContainer,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: active
                        ? cs.primary.withValues(alpha: 0.55)
                        : cs.outlineVariant.withValues(alpha: 0.4),
                  ),
                ),
                child: Text(
                  f.$2,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                    color: active ? cs.primary : cs.onSurfaceVariant,
                  ),
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 16),
        Expanded(
          child: visible.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 66,
                        height: 66,
                        decoration: BoxDecoration(
                          color: cs.surfaceContainer,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.notifications_none_rounded,
                          size: 32,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'All caught up',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Incoming messages and OTPs will appear here instantly.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                )
              : ListView.separated(
                  itemCount: visible.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final item = visible[index];
                    final hasOtp = item.otp.isNotEmpty;
                    final badgeColor = _appBadgeColor(item.appName, hasOtp, cs);
                    final timeStr = item.ts > 0 ? _formatEpoch(item.ts) : '';

                    return Container(
                      padding: const EdgeInsets.all(15),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(15),
                        border: Border.all(
                          color: hasOtp
                              ? const Color(0xFFF59E0B).withValues(alpha: 0.55)
                              : cs.outlineVariant.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: badgeColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(11),
                            ),
                            child: (item.iconPath.isNotEmpty &&
                                    _iconFileExistsCache.putIfAbsent(
                                      item.iconPath,
                                      () => File(item.iconPath).existsSync(),
                                    ))
                                ? ClipRRect(
                                    borderRadius: BorderRadius.circular(11),
                                    child: Image.file(
                                      File(item.iconPath),
                                      width: 38,
                                      height: 38,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, _, _) => Icon(
                                        _appBadgeIcon(item.appName, hasOtp),
                                        size: 18,
                                        color: badgeColor,
                                      ),
                                    ),
                                  )
                                : Icon(
                                    _appBadgeIcon(item.appName, hasOtp),
                                    size: 18,
                                    color: badgeColor,
                                  ),
                          ),
                          const SizedBox(width: 13),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Text(
                                      hasOtp
                                          ? '${item.appName} • OTP Detected'
                                          : item.appName,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: badgeColor,
                                        fontFamilyFallback: const [
                                          'Segoe UI',
                                          'Nirmala UI',
                                          'Segoe UI Emoji',
                                          'Segoe UI Symbol',
                                        ],
                                      ),
                                    ),
                                    const Spacer(),
                                    Text(
                                      timeStr,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Tooltip(
                                      message: 'Dismiss notification',
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(8),
                                        onTap: () =>
                                            _dismissNotification(item),
                                        child: Padding(
                                          padding: const EdgeInsets.all(3),
                                          child: Icon(
                                            Icons.close_rounded,
                                            size: 15,
                                            color: cs.onSurfaceVariant
                                                .withValues(alpha: 0.78),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                if (item.title.isNotEmpty) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    item.title,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: cs.onSurface,
                                      fontFamilyFallback: const [
                                        'Segoe UI',
                                        'Nirmala UI',
                                        'Segoe UI Emoji',
                                        'Segoe UI Symbol',
                                      ],
                                    ),
                                  ),
                                ],
                                if (item.text.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    item.text,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: cs.onSurfaceVariant,
                                      fontFamilyFallback: const [
                                        'Segoe UI',
                                        'Nirmala UI',
                                        'Segoe UI Emoji',
                                        'Segoe UI Symbol',
                                      ],
                                    ),
                                  ),
                                ],
                                if (hasOtp) ...[
                                  const SizedBox(height: 10),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 7,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFF59E0B)
                                          .withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Row(
                                      children: [
                                        Text(
                                          'OTP: ${item.otp}',
                                          style: const TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w800,
                                            letterSpacing: 1.0,
                                            color: Color(0xFFF59E0B),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          'Auto-copied',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: cs.onSurfaceVariant,
                                          ),
                                        ),
                                        const Spacer(),
                                        FilledButton.tonalIcon(
                                          onPressed: () {
                                            Clipboard.setData(
                                              ClipboardData(text: item.otp),
                                            );
                                            _showBanner(
                                              'Copied OTP ${item.otp} to clipboard',
                                            );
                                          },
                                          icon: const Icon(
                                            Icons.copy_rounded,
                                            size: 14,
                                          ),
                                          label: const Text('Copy'),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                if (item.canReply) ...[
                                  const SizedBox(height: 10),
                                  Builder(
                                    builder: (context) {
                                      final entryKey = item.id.isNotEmpty
                                          ? item.id
                                          : item.notifKey;
                                      final replyController =
                                          _replyControllerFor(entryKey);
                                      final isSending =
                                          _sendingReplyIds.contains(item.id);
                                      final hintMsg =
                                          _replyStatusHints[item.id];
                                      return Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Expanded(
                                                child: TextField(
                                                  controller: replyController,
                                                  enabled: _phoneConnected &&
                                                      !isSending,
                                                  style: TextStyle(
                                                    fontSize: 12.5,
                                                    color: cs.onSurface,
                                                    fontFamilyFallback: const [
                                                      'Segoe UI',
                                                      'Nirmala UI',
                                                      'Segoe UI Emoji',
                                                      'Segoe UI Symbol',
                                                    ],
                                                  ),
                                                  decoration: InputDecoration(
                                                    isDense: true,
                                                    filled: true,
                                                    fillColor: cs
                                                        .surfaceContainerLowest,
                                                    hintText: _phoneConnected
                                                        ? 'Reply to ${item.title.isNotEmpty ? item.title : item.appName}...'
                                                        : 'Phone offline — reconnect to reply',
                                                    hintStyle: TextStyle(
                                                      fontSize: 12,
                                                      color: cs.onSurfaceVariant
                                                          .withValues(
                                                              alpha: 0.7),
                                                    ),
                                                    contentPadding:
                                                        const EdgeInsets
                                                            .symmetric(
                                                      horizontal: 12,
                                                      vertical: 9,
                                                    ),
                                                    border: OutlineInputBorder(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              10),
                                                      borderSide: BorderSide(
                                                        color: cs.outlineVariant
                                                            .withValues(
                                                                alpha: 0.5),
                                                      ),
                                                    ),
                                                    enabledBorder:
                                                        OutlineInputBorder(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              10),
                                                      borderSide: BorderSide(
                                                        color: cs.outlineVariant
                                                            .withValues(
                                                                alpha: 0.45),
                                                      ),
                                                    ),
                                                  ),
                                                  onSubmitted: (_) =>
                                                      _sendNotificationReply(
                                                          item),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              FilledButton.tonalIcon(
                                                onPressed: (_phoneConnected &&
                                                        !isSending)
                                                    ? () =>
                                                        _sendNotificationReply(
                                                            item)
                                                    : null,
                                                icon: isSending
                                                    ? const SizedBox(
                                                        width: 13,
                                                        height: 13,
                                                        child:
                                                            CircularProgressIndicator(
                                                          strokeWidth: 2,
                                                        ),
                                                      )
                                                    : const Icon(
                                                        Icons.send_rounded,
                                                        size: 15,
                                                      ),
                                                label: const Text('Reply'),
                                              ),
                                            ],
                                          ),
                                          if (hintMsg != null &&
                                              hintMsg.isNotEmpty) ...[
                                            const SizedBox(height: 5),
                                            Text(
                                              hintMsg,
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                                color: cs.primary,
                                              ),
                                            ),
                                          ],
                                        ],
                                      );
                                    },
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  // -------------------- TAB 1: CALLS --------------------

  Widget _buildCallsWorkspace(ColorScheme cs, bool isDark) {
    final filteredLogs = _callLog.where((entry) {
      if (_searchQuery.isEmpty) return true;
      return entry.name.toLowerCase().contains(_searchQuery) ||
          entry.number.toLowerCase().contains(_searchQuery);
    }).toList();

    final filteredContacts = _contacts.where((entry) {
      if (_searchQuery.isEmpty) return true;
      return entry.name.toLowerCase().contains(_searchQuery) ||
          entry.number.toLowerCase().contains(_searchQuery);
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Calls',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Use your laptop keyboard to dial, search contacts, or call back recents',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ],
            ),
            const Spacer(),
            Builder(
              builder: (context) {
                final hfpCode = (_hfpStatus['status_code'] ?? '').toString();
                final isReady = hfpCode == 'native_hfp_ready' ||
                    _btCallAudioReady ||
                    _hfpStatus['native_win_hfp_active'] == true;
                final pillColor = isReady
                    ? const Color(0xFF22C55E)
                    : (hfpCode == 'phone_link_conflict'
                        ? const Color(0xFFF59E0B)
                        : const Color(0xFF94A3B8));
                final pillLabel = isReady
                    ? (_hfpStatus['native_win_hfp_active'] == true
                        ? 'Native Win11 HFP Ready'
                        : 'BT Call Mic Ready')
                    : ((_hfpStatus['label'] ?? '').toString().isNotEmpty
                        ? _hfpStatus['label'].toString()
                        : (hfpCode == 'windows_hfp_restricted'
                            ? 'Audio on Phone (Win11 Restricted)'
                            : (hfpCode == 'phone_link_conflict'
                                ? 'Audio on Phone (Phone Link Active)'
                                : (hfpCode == 'bt_not_paired'
                                    ? 'BT Phone Audio Not Paired'
                                    : 'Audio on Phone'))));
                final rawMsg = (_hfpStatus['message'] ?? '').toString();
                final plNote = _hfpStatus['phone_link_running'] == true &&
                        hfpCode == 'windows_hfp_restricted' &&
                        !rawMsg.toLowerCase().contains('phone link')
                    ? '\nNote: Microsoft Phone Link is also running in background.'
                    : '';
                final tip = isReady
                    ? 'Call audio & microphone are routed through Windows Bluetooth Hands-Free'
                    : (rawMsg.isNotEmpty
                        ? '$rawMsg$plNote'
                        : 'Call audio stays on phone. Mute, Speaker, and End Call work from your laptop.');
                return Tooltip(
                  message: tip,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: pillColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: pillColor.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isReady
                              ? Icons.headset_mic_rounded
                              : Icons.phone_in_talk_rounded,
                          size: 14,
                          color: pillColor,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          pillLabel,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: pillColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
            const SizedBox(width: 8),
            IconButton.filledTonal(
              tooltip: 'Sync Contacts & Call History',
              onPressed: _requestFreshCallsSync,
              icon: const Icon(Icons.sync_rounded, size: 18),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                flex: 6,
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          _buildSubTabButton(
                            cs: cs,
                            label: 'Recent (${_callLog.length})',
                            selected: _callsSubTab == 0,
                            onTap: () => setState(() => _callsSubTab = 0),
                          ),
                          const SizedBox(width: 6),
                          _buildSubTabButton(
                            cs: cs,
                            label: 'Contacts (${_contacts.length})',
                            selected: _callsSubTab == 1,
                            onTap: () => setState(() => _callsSubTab = 1),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _searchController,
                        style: const TextStyle(fontSize: 13),
                        decoration: InputDecoration(
                          hintText: _callsSubTab == 0
                              ? 'Search recent calls...'
                              : 'Search contacts by name or number...',
                          prefixIcon: const Icon(Icons.search_rounded, size: 18),
                          suffixIcon: _searchQuery.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.close_rounded, size: 16),
                                  onPressed: _searchController.clear,
                                )
                              : null,
                          isDense: true,
                          filled: true,
                          fillColor: cs.surfaceContainer,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Expanded(
                        child: _callsSubTab == 0
                            ? _buildRecentCallsList(filteredLogs, cs)
                            : _buildContactsList(filteredContacts, cs),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                flex: 5,
                child: Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.45),
                    ),
                  ),
                  child: _buildDialerPanel(cs, isDark),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSubTabButton({
    required ColorScheme cs,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(vertical: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? cs.primary.withValues(alpha: 0.15)
                : cs.surfaceContainer,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected
                  ? cs.primary.withValues(alpha: 0.5)
                  : Colors.transparent,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
              color: selected ? cs.primary : cs.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRecentCallsList(List<CallLogEntry> logs, ColorScheme cs) {
    if (logs.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.history_rounded, size: 32, color: cs.onSurfaceVariant),
            const SizedBox(height: 8),
            Text(
              _callLog.isEmpty
                  ? 'No call history synced yet'
                  : 'No matching recent calls',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Allow Call Log permission on phone & tap Sync above.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
            ),
          ],
        ),
      );
    }

    return ListView.separated(
      itemCount: logs.length,
      separatorBuilder: (_, _) => const SizedBox(height: 6),
      itemBuilder: (context, index) {
        final item = logs[index];
        final displayName = item.name.isNotEmpty ? item.name : item.number;
        final isMissed = item.type == 'missed' || item.type == 'rejected';
        final isIncoming = item.type == 'incoming';
        final iconColor = isMissed
            ? const Color(0xFFEF4444)
            : (isIncoming ? const Color(0xFF22C55E) : const Color(0xFF3B82F6));
        final callIcon = isMissed
            ? Icons.call_missed_rounded
            : (isIncoming
                ? Icons.call_received_rounded
                : Icons.call_made_rounded);

        return Material(
          color: cs.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              _dialController.text = item.number;
              _dialFocusNode.requestFocus();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: iconColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(callIcon, size: 17, color: iconColor),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: isMissed
                                ? const Color(0xFFEF4444)
                                : cs.onSurface,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          '${item.number}  •  ${_formatCallMeta(item.ts, item.duration)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Call $displayName',
                    onPressed: () => _placeCallTo(
                      item.number,
                      displayName: item.name,
                    ),
                    icon: const Icon(
                      Icons.call_rounded,
                      size: 18,
                      color: Color(0xFF22C55E),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    _draggingMediaSlider = false;
    _draggingRingSlider = false;
  }

  Widget _buildContactsList(List<PhoneContactEntry> contacts, ColorScheme cs) {
    if (contacts.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.contacts_outlined, size: 32, color: cs.onSurfaceVariant),
            const SizedBox(height: 8),
            Text(
              _contacts.isEmpty
                  ? 'No contacts synced yet'
                  : 'No matching contacts',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Allow Contacts permission on phone & tap Sync above.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
            ),
          ],
        ),
      );
    }

    const avatarColors = [
      Color(0xFF00BFA6),
      Color(0xFF3B82F6),
      Color(0xFF8B5CF6),
      Color(0xFFEC4899),
      Color(0xFFF59E0B),
    ];

    return ListView.separated(
      itemCount: contacts.length,
      separatorBuilder: (_, _) => const SizedBox(height: 6),
      itemBuilder: (context, index) {
        final contact = contacts[index];
        final initial = _safeInitial(contact.name, fallback: '#');
        final avatarCol =
            avatarColors[contact.name.hashCode.abs() % avatarColors.length];

        return Material(
          color: cs.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              _dialController.value = TextEditingValue(
                text: contact.number,
                selection: TextSelection.collapsed(offset: contact.number.length),
              );
              _dialFocusNode.requestFocus();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: avatarCol.withValues(alpha: 0.16),
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      initial,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: avatarCol,
                      ),
                    ),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          contact.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                        ),
                        Text(
                          contact.number,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Call ${contact.name}',
                    onPressed: () => _placeCallTo(
                      contact.number,
                      displayName: contact.name,
                    ),
                    icon: const Icon(
                      Icons.call_rounded,
                      size: 18,
                      color: Color(0xFF22C55E),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    _draggingMediaSlider = false;
    _draggingRingSlider = false;
  }

  Widget _buildDialerPanel(ColorScheme cs, bool isDark) {
    const keypad = [
      [('1', ''), ('2', 'ABC'), ('3', 'DEF')],
      [('4', 'GHI'), ('5', 'JKL'), ('6', 'MNO')],
      [('7', 'PQRS'), ('8', 'TUV'), ('9', 'WXYZ')],
      [('*', ''), ('0', '+'), ('#', '')],
    ];

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        TextField(
          controller: _dialController,
          focusNode: _dialFocusNode,
          autofocus: true,
          keyboardType: TextInputType.phone,
          textInputAction: TextInputAction.done,
          textAlign: TextAlign.center,
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9*#+\-\s()]')),
          ],
          onSubmitted: (val) => _placeCallTo(val),
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.6,
            color: cs.onSurface,
          ),
          decoration: InputDecoration(
            hintText: 'Type number & press Enter',
            hintStyle: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              letterSpacing: 0,
              color: cs.onSurfaceVariant,
            ),
            filled: true,
            fillColor: cs.surfaceContainer,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(
                color: cs.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(
                color: cs.outlineVariant.withValues(alpha: 0.4),
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(color: cs.primary, width: 1.5),
            ),
            suffixIcon: IconButton(
              tooltip: 'Backspace',
              icon: const Icon(Icons.backspace_outlined, size: 18),
              onPressed: _backspaceDigit,
            ),
          ),
        ),
        const SizedBox(height: 16),
        ...keypad.map(
          (row) => Padding(
            padding: const EdgeInsets.only(bottom: 9),
            child: Row(
              children: row.map((keyData) {
                return Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4.5),
                    child: Material(
                      color: cs.surfaceContainerLowest,
                      borderRadius: BorderRadius.circular(13),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(13),
                        onTap: () => _insertDigit(keyData.$1),
                        onLongPress: keyData.$1 == '0'
                            ? () => _insertDigit('+')
                            : null,
                        child: Container(
                          height: 50,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(
                              color: cs.outlineVariant
                                  .withValues(alpha: isDark ? 0.5 : 0.7),
                            ),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                keyData.$1,
                                style: TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                  color: cs.onSurface,
                                  height: 1.05,
                                ),
                              ),
                              if (keyData.$2.isNotEmpty)
                                Text(
                                  keyData.$2,
                                  style: TextStyle(
                                    fontSize: 8.5,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 1.0,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          height: 48,
          child: _inCall
              ? FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFEF4444),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  onPressed: _endBluetoothCall,
                  icon: const Icon(Icons.call_end_rounded),
                  label: Text(
                    'End Call (${_activeCallName.isNotEmpty ? _activeCallName : _activeCallNumber})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                )
              : FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF16A34A),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  onPressed: () => _placeCallTo(_dialController.text),
                  icon: const Icon(Icons.call_rounded),
                  label: const Text(
                    'Call',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                ),
        ),
      ],
    );
  }

  String _formatEpoch(int epochSec) {
    final dt = DateTime.fromMillisecondsSinceEpoch(epochSec * 1000);
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  String _formatCallMeta(int epochSec, int durationSec) {
    final time = epochSec > 0 ? _formatEpoch(epochSec) : '';
    if (durationSec <= 0) return time;
    final mins = durationSec ~/ 60;
    final secs = durationSec % 60;
    final durStr = mins > 0 ? '${mins}m ${secs}s' : '${secs}s';
    return time.isNotEmpty ? '$time • $durStr' : durStr;
  }

  // -------------------- TAB 2: LIVE INTERACTIVE PHONE SCREEN --------------------

  Widget _buildPhoneScreenWorkspace(ColorScheme cs, bool isDark) {
    final aspect = (_screenWidth > 0 && _screenHeight > 0)
        ? (_screenWidth / _screenHeight).clamp(0.38, 2.2)
        : (9.0 / 19.5);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'Phone Screen',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                        color: cs.onSurface,
                      ),
                    ),
                    if (_screenCastActive) ...[
                      const SizedBox(width: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF22C55E).withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: const Color(0xFF22C55E).withValues(alpha: 0.4),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.fiber_manual_record_rounded,
                              size: 9,
                              color: Color(0xFF22C55E),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              'LIVE • ${_screenWidth}x$_screenHeight'
                              '${_mirrorLiveFps > 0 ? ' • ${_mirrorLiveFps.round()} FPS' : ''}'
                              '${_mirrorLiveBitrateMbps > 0 ? ' • ${_mirrorLiveBitrateMbps.toStringAsFixed(1)} Mbps' : ''}'
                              ' • ${_mirrorQualityTier.toUpperCase()}',
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF22C55E),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  'Click, drag/swipe, scroll with mouse wheel, or type directly into your phone',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ],
            ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
              ),
              child: DropdownButton<String>(
                value: const {'auto', '4k', '2k', '1080p', '720p'}.contains(_mirrorQualityTier)
                    ? _mirrorQualityTier
                    : 'auto',
                underline: const SizedBox.shrink(),
                isDense: true,
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: cs.onSurface),
                items: const [
                  DropdownMenuItem(value: 'auto', child: Text('Auto AI')),
                  DropdownMenuItem(value: '4k', child: Text('4K Ultra (2160p)')),
                  DropdownMenuItem(value: '2k', child: Text('2K QHD (1440p)')),
                  DropdownMenuItem(value: '1080p', child: Text('1080p Crisp')),
                  DropdownMenuItem(value: '720p', child: Text('720p Eco')),
                ],
                onChanged: (val) async {
                  if (val == null) return;
                  setState(() => _mirrorQualityTier = val);
                  await _sendIpc({'action': 'set_mirror_quality', 'tier': val});
                  if (mounted) {
                    _showBanner('Mirror quality set to ${val.toUpperCase()}');
                  }
                },
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonalIcon(
              onPressed: () async {
                final resp = await _sendIpc({'action': 'open_virtual_phone'});
                if (mounted && resp is Map && resp['message'] != null) {
                  _showBanner(resp['message'].toString());
                }
              },
              icon: const Icon(Icons.smartphone_rounded, size: 16),
              label: const Text(
                'Virtual Phone',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              ),
            ),
            const SizedBox(width: 8),
            Tooltip(
              message: _audioOnLaptop
                  ? 'Audio Route: This PC (Click to switch to Phone)'
                  : 'Audio Route: Phone (Click to route media audio to This PC)',
              child: FilledButton.tonalIcon(
                onPressed: _toggleAudioRoute,
                icon: Icon(
                  _audioOnLaptop
                      ? Icons.volume_up_rounded
                      : Icons.phone_android_rounded,
                  size: 16,
                  color: _audioOnLaptop ? const Color(0xFF10B981) : cs.primary,
                ),
                label: Text(
                  _audioOnLaptop ? 'Audio: PC' : 'Audio: Phone',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            if (_screenCastActive)
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFEF4444),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                ),
                onPressed: _stopScreenMirror,
                icon: const Icon(Icons.stop_screen_share_rounded, size: 18),
                label: const Text(
                  'Stop Mirror',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              )
            else
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                ),
                onPressed: _startScreenMirror,
                icon: const Icon(Icons.cast_connected_rounded, size: 18),
                label: const Text(
                  'Start Screen Mirror',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Interactive Live Display Stage
              Expanded(
                flex: 7,
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.45),
                    ),
                  ),
                  child: _screenCastActive && _screenFrameBytes != null
                      ? Center(
                          child: AspectRatio(
                            aspectRatio: aspect,
                            child: Container(
                              padding: const EdgeInsets.all(3),
                              decoration: BoxDecoration(
                                color: Colors.black,
                                borderRadius: BorderRadius.circular(24),
                                border: Border.all(
                                  color: cs.outlineVariant,
                                  width: 2,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black
                                        .withValues(alpha: isDark ? 0.5 : 0.18),
                                    blurRadius: 24,
                                    offset: const Offset(0, 10),
                                  ),
                                ],
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(21),
                                child: LayoutBuilder(
                                  builder: (context, constraints) {
                                    final stageSize = Size(
                                      constraints.maxWidth,
                                      constraints.maxHeight,
                                    );
                                    return MouseRegion(
                                      cursor: SystemMouseCursors.click,
                                      child: Listener(
                                        behavior: HitTestBehavior.opaque,
                                        onPointerDown: (ev) {
                                          if ((ev.buttons & 1) == 0) return;
                                          _pointerDownPos = ev.localPosition;
                                          _pointerDownTime = DateTime.now();
                                        },
                                        onPointerUp: (ev) {
                                          if (_pointerDownPos == null) return;
                                          _handleScreenPointerUp(
                                            ev.localPosition,
                                            stageSize,
                                          );
                                        },
                                        onPointerCancel: (_) {
                                          _pointerDownPos = null;
                                          _pointerDownTime = null;
                                        },
                                        onPointerSignal: (ev) {
                                          if (ev is PointerScrollEvent) {
                                            _handleScreenWheel(ev);
                                          }
                                        },
                                        child: Image.memory(
                                          _screenFrameBytes!,
                                          fit: BoxFit.contain,
                                          gaplessPlayback: true,
                                          filterQuality: FilterQuality.high,
                                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ),
                          ),
                        )
                      : Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 72,
                                height: 72,
                                decoration: BoxDecoration(
                                  color: cs.primary.withValues(alpha: 0.12),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  Icons.phonelink_rounded,
                                  size: 36,
                                  color: cs.primary,
                                ),
                              ),
                              const SizedBox(height: 14),
                              Text(
                                _screenCastActive
                                    ? 'Waiting for first video frame...'
                                    : 'Phone Screen Mirror Ready',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: cs.onSurface,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                _screenStatusHint.isNotEmpty
                                    ? _screenStatusHint
                                    : (_phoneCapabilities['accessibility_remote_state'] == 'not_working'
                                        ? 'Remote Control Accessibility paused after app update — open Accessibility Settings on your phone and toggle All Connect Remote Control OFF then ON.'
                                        : 'Click "Start Screen Mirror" and tap "Start now" on your phone.\nKeep "All Connect Remote Control" ON in phone Accessibility for touch.'),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: _phoneCapabilities['accessibility_remote_state'] == 'not_working'
                                      ? Colors.amberAccent
                                      : cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                ),
              ),

              const SizedBox(width: 16),

              // Right Side Controls: Navigation + Laptop Keyboard Input
              SizedBox(
                width: 245,
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'NAVIGATION',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.1,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: _buildNavKeyTile(
                              cs: cs,
                              icon: Icons.arrow_back_ios_new_rounded,
                              label: 'Back',
                              enabled: _screenCastActive,
                              onTap: () => _sendNavKey('back'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _buildNavKeyTile(
                              cs: cs,
                              icon: Icons.home_rounded,
                              label: 'Home',
                              enabled: _screenCastActive,
                              onTap: () => _sendNavKey('home'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _buildNavKeyTile(
                              cs: cs,
                              icon: Icons.apps_rounded,
                              label: 'Recents',
                              enabled: _screenCastActive,
                              onTap: () => _sendNavKey('recents'),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: _buildNavKeyTile(
                              cs: cs,
                              icon: Icons.notifications_active_outlined,
                              label: 'Shade',
                              enabled: _screenCastActive,
                              onTap: () => _sendNavKey('notifications'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _buildNavKeyTile(
                              cs: cs,
                              icon: Icons.lock_outline_rounded,
                              label: 'Lock',
                              enabled: _screenCastActive,
                              onTap: () => _sendNavKey('lock'),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      Text(
                        'TYPE ON PHONE',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.1,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _remoteTextController,
                        enabled: _screenCastActive,
                        style: const TextStyle(fontSize: 12.5),
                        onSubmitted: (_) => _sendRemoteText(),
                        decoration: InputDecoration(
                          hintText: 'Tap phone input, type & Enter',
                          hintStyle: TextStyle(
                            fontSize: 11.5,
                            color: cs.onSurfaceVariant,
                          ),
                          filled: true,
                          fillColor: cs.surfaceContainer,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 11,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(11),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.tonalIcon(
                              onPressed:
                                  _screenCastActive ? _sendRemoteText : null,
                              icon: const Icon(Icons.send_rounded, size: 15),
                              label: const Text('Send Text'),
                            ),
                          ),
                          const SizedBox(width: 6),
                          IconButton.filledTonal(
                            tooltip: 'Backspace on Phone',
                            onPressed: _screenCastActive
                                ? () => _sendRemoteText('__BACKSPACE__')
                                : null,
                            icon: const Icon(
                              Icons.backspace_outlined,
                              size: 16,
                            ),
                          ),
                        ],
                      ),
                      const Spacer(),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: cs.surfaceContainer,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Quick Gestures',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: cs.onSurface,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              '• Left Click = Tap\n• Click & Drag = Swipe\n• Mouse Wheel = Scroll',
                              style: TextStyle(
                                fontSize: 11,
                                height: 1.45,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildNavKeyTile({
    required ColorScheme cs,
    required IconData icon,
    required String label,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    return Material(
      color: cs.surfaceContainerLowest,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: enabled ? onTap : null,
        child: Opacity(
          opacity: enabled ? 1.0 : 0.45,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: cs.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
            child: Column(
              children: [
                Icon(icon, size: 17, color: cs.onSurface),
                const SizedBox(height: 4),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // -------------------- TAB 3: PHONE FILES (WIRELESS STORAGE EXPLORER) --------------------

  Future<void> _loadPhoneDirectory([String path = '']) async {
    final gen = ++_phoneFsGen;
    final changingFolder = path.isNotEmpty && path != _phoneFsPath;
    setState(() {
      _phoneFsLoading = true;
      _phoneFsError = '';
      if (changingFolder) {
        _phoneFsSearch = '';
        _phoneFsSearchCtrl.clear();
      }
    });

    final resp = await _sendIpc(
      {'action': 'phone_fs_list', 'path': path},
      timeout: const Duration(seconds: 12),
    );
    if (!mounted || gen != _phoneFsGen) return;

    if (resp is Map && resp['ok'] == true) {
      final rawShortcuts = resp['shortcuts'];
      final shortcuts = <JsonMap>[];
      if (rawShortcuts is List) {
        for (final s in rawShortcuts) {
          if (s is Map) shortcuts.add(Map<String, dynamic>.from(s));
        }
      }
      final rawEntries = resp['entries'];
      final entries = <JsonMap>[];
      if (rawEntries is List) {
        for (final e in rawEntries) {
          if (e is Map) entries.add(Map<String, dynamic>.from(e));
        }
      }
      setState(() {
        _phoneFsShortcuts = shortcuts;
        _phoneFsEntries = entries;
        _phoneFsPath = (resp['current_path'] ?? path).toString();
        _phoneFsParent = (resp['parent_path'] ?? '').toString();
        _phoneFsLoading = false;
      });
      unawaited(_loadThumbnailsForVisibleImages(entries, gen));
    } else {
      final rawShortcuts = resp is Map ? resp['shortcuts'] : null;
      final shortcuts = <JsonMap>[];
      if (rawShortcuts is List) {
        for (final s in rawShortcuts) {
          if (s is Map) shortcuts.add(Map<String, dynamic>.from(s));
        }
      }
      setState(() {
        if (shortcuts.isNotEmpty) _phoneFsShortcuts = shortcuts;
        _phoneFsError = (resp is Map ? resp['message'] : null)?.toString() ??
            'Could not access phone storage';
        _phoneFsLoading = false;
      });
    }
  }

  Future<void> _loadThumbnailsForVisibleImages(
    List<JsonMap> entries,
    int gen,
  ) async {
    final targets = <String>[];
    for (final entry in entries) {
      if (targets.length >= 24) break;
      final isMedia = entry['is_image'] == true || entry['is_video'] == true;
      final path = (entry['path'] ?? '').toString();
      if (!isMedia || path.isEmpty || _phoneFsThumbs.containsKey(path)) {
        continue;
      }
      targets.add(path);
    }
    const batchSize = 4;
    for (var i = 0; i < targets.length; i += batchSize) {
      if (!mounted || gen != _phoneFsGen) return;
      final batch = targets.sublist(
        i,
        (i + batchSize).clamp(0, targets.length),
      );
      await Future.wait(
        batch.map((path) async {
          final resp = await _sendIpc(
            {'action': 'phone_fs_thumb', 'path': path},
            timeout: const Duration(seconds: 8),
          );
          if (!mounted || gen != _phoneFsGen) return;
          if (resp is Map && resp['ok'] == true) {
            final b64 = resp['image_b64']?.toString() ?? '';
            if (b64.isNotEmpty) {
              try {
                final decoded = base64Decode(b64);
                setState(() {
                  if (_phoneFsThumbs.length >= 120) {
                    _phoneFsThumbs.remove(_phoneFsThumbs.keys.first);
                  }
                  _phoneFsThumbs[path] = decoded;
                });
              } catch (_) {}
            }
          }
        }),
      );
    }
  }

  Future<void> _pullPhoneFileToPc(String path, String name) async {
    if (_pullingPhonePaths.contains(path)) return;
    _pullingPhonePaths.add(path);
    try {
      _showBanner('Copying $name to Downloads\\All Connect...');
      final resp = await _sendIpc(
        {
          'action': 'phone_fs_pull',
          'paths': [path],
        },
        timeout: const Duration(seconds: 10),
      );
      if (!mounted) return;
      final msg = (resp is Map ? resp['message'] : null)?.toString() ??
          'Transfer started';
      _showBanner(msg);
    } finally {
      _pullingPhonePaths.remove(path);
    }
  }

  Future<void> _pushPcFilesToPhoneFolder() async {
    if (_phoneFsPath.isEmpty) {
      _showBanner('Open a phone folder first');
      return;
    }
    final resp = await _sendIpc(
      {
        'action': 'phone_fs_push',
        'pick_files': true,
        'target_dir': _phoneFsPath,
      },
      timeout: const Duration(seconds: 185),
    );
    if (!mounted) return;
    final msg = (resp is Map ? resp['message'] : null)?.toString() ??
        'Upload finished';
    _showBanner(msg);
    if (resp is Map && resp['ok'] == true) {
      Future<void>.delayed(
        const Duration(seconds: 2),
        () {
          if (mounted && _selectedTab == 3) {
            unawaited(_loadPhoneDirectory(_phoneFsPath));
          }
        },
      );
    }
  }

  Future<void> _deletePhoneFile(String path, String name) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete File on Phone?'),
        content: Text('Permanently delete "$name" from your phone storage?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final resp = await _sendIpc(
      {
        'action': 'phone_fs_delete',
        'paths': [path],
      },
      timeout: const Duration(seconds: 10),
    );
    if (!mounted) return;
    final msg = (resp is Map ? resp['message'] : null)?.toString() ??
        'Delete completed';
    _showBanner(msg);
    if (resp is Map && resp['ok'] == true) {
      await _loadPhoneDirectory(_phoneFsPath);
    }
  }

  String _formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  Widget _buildPhoneFilesWorkspace(ColorScheme cs, bool isDark) {
    final visible = _phoneFsEntries.where((e) {
      if (_phoneFsSearch.isEmpty) return true;
      return (e['name'] ?? '')
          .toString()
          .toLowerCase()
          .contains(_phoneFsSearch);
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Phone Storage Explorer',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Browse phone folders, preview photos, copy to PC or upload wirelessly',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ],
            ),
            const Spacer(),
            if (_phoneFsParent.isNotEmpty)
              OutlinedButton.icon(
                onPressed: _phoneConnected && !_phoneFsLoading
                    ? () => _loadPhoneDirectory(_phoneFsParent)
                    : null,
                icon: const Icon(Icons.arrow_upward_rounded, size: 16),
                label: const Text('Up'),
              ),
            const SizedBox(width: 8),
            FilledButton.tonalIcon(
              onPressed: _phoneConnected && _phoneFsPath.isNotEmpty
                  ? _pushPcFilesToPhoneFolder
                  : null,
              icon: const Icon(Icons.upload_file_rounded, size: 16),
              label: const Text('Upload Here'),
            ),
            const SizedBox(width: 8),
            IconButton.filledTonal(
              tooltip: 'Refresh',
              onPressed: _phoneConnected && !_phoneFsLoading
                  ? () => _loadPhoneDirectory(_phoneFsPath)
                  : null,
              icon: const Icon(Icons.refresh_rounded, size: 18),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_phoneFsShortcuts.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: _phoneFsShortcuts.map((s) {
                final label = (s['name'] ?? '').toString();
                final sPath = (s['path'] ?? '').toString();
                final active = _phoneFsPath == sPath;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: _phoneConnected
                        ? () => _loadPhoneDirectory(sPath)
                        : null,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: active
                            ? cs.primary.withValues(alpha: isDark ? 0.2 : 0.14)
                            : cs.surfaceContainer,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: active
                              ? cs.primary.withValues(alpha: 0.6)
                              : cs.outlineVariant.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                          color: active ? cs.primary : cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: cs.surfaceContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  _phoneFsPath.isNotEmpty
                      ? _phoneFsPath
                      : 'Tap Refresh or a folder shortcut to browse phone storage',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              width: 240,
              child: TextField(
                controller: _phoneFsSearchCtrl,
                onChanged: (v) =>
                    setState(() => _phoneFsSearch = v.trim().toLowerCase()),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'Search folder...',
                  prefixIcon: const Icon(Icons.search_rounded, size: 17),
                  filled: true,
                  fillColor: cs.surfaceContainer,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Expanded(
          child: !_phoneConnected
              ? Center(
                  child: Text(
                    'Connect your phone to browse wireless storage.',
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                )
              : _phoneFsLoading
                  ? const Center(child: CircularProgressIndicator())
                  : _phoneFsError.isNotEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _phoneFsError,
                                textAlign: TextAlign.center,
                                style: TextStyle(color: cs.onSurfaceVariant),
                              ),
                              const SizedBox(height: 12),
                              FilledButton.tonal(
                                onPressed: () =>
                                    _loadPhoneDirectory(_phoneFsPath),
                                child: const Text('Retry'),
                              ),
                            ],
                          ),
                        )
                      : visible.isEmpty
                          ? Center(
                              child: Text(
                                'Folder is empty',
                                style: TextStyle(color: cs.onSurfaceVariant),
                              ),
                            )
                          : ListView.separated(
                              itemCount: visible.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 8),
                              itemBuilder: (context, idx) {
                                final item = visible[idx];
                                final name = (item['name'] ?? '').toString();
                                final path = (item['path'] ?? '').toString();
                                final isDir = item['is_dir'] == true;
                                final isImg = item['is_image'] == true;
                                final isVid = item['is_video'] == true;
                                final size =
                                    (item['size'] as num?)?.toInt() ?? 0;
                                final thumb = _phoneFsThumbs[path];

                                return Container(
                                  decoration: BoxDecoration(
                                    color: cs.surfaceContainerLow,
                                    borderRadius: BorderRadius.circular(13),
                                    border: Border.all(
                                      color: cs.outlineVariant
                                          .withValues(alpha: 0.4),
                                    ),
                                  ),
                                  child: ListTile(
                                    leading: thumb != null
                                        ? ClipRRect(
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            child: Image.memory(
                                              thumb,
                                              width: 42,
                                              height: 42,
                                              fit: BoxFit.cover,
                                              errorBuilder: (_, _, _) => Icon(
                                                Icons.broken_image_outlined,
                                                color: cs.onSurfaceVariant,
                                              ),
                                            ),
                                          )
                                        : Container(
                                            width: 42,
                                            height: 42,
                                            decoration: BoxDecoration(
                                              color: (isDir
                                                      ? const Color(0xFFF59E0B)
                                                      : cs.primary)
                                                  .withValues(alpha: 0.14),
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                            child: Icon(
                                              isDir
                                                  ? Icons.folder_rounded
                                                  : (isImg
                                                      ? Icons.image_rounded
                                                      : (isVid
                                                          ? Icons.movie_rounded
                                                          : Icons
                                                              .insert_drive_file_rounded)),
                                              color: isDir
                                                  ? const Color(0xFFF59E0B)
                                                  : cs.primary,
                                            ),
                                          ),
                                    title: Text(
                                      name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                        color: cs.onSurface,
                                      ),
                                    ),
                                    subtitle: Text(
                                      isDir
                                          ? 'Folder'
                                          : _formatFileSize(size),
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                    trailing: isDir
                                        ? Icon(
                                            Icons.chevron_right_rounded,
                                            color: cs.onSurfaceVariant,
                                          )
                                        : Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              FilledButton.tonalIcon(
                                                onPressed: () =>
                                                    _pullPhoneFileToPc(
                                                        path, name),
                                                icon: const Icon(
                                                  Icons.download_rounded,
                                                  size: 15,
                                                ),
                                                label: const Text('Copy to PC'),
                                              ),
                                              const SizedBox(width: 6),
                                              IconButton(
                                                tooltip: 'Delete on Phone',
                                                onPressed: () =>
                                                    _deletePhoneFile(
                                                        path, name),
                                                icon: const Icon(
                                                  Icons.delete_outline_rounded,
                                                  size: 18,
                                                  color: Colors.redAccent,
                                                ),
                                              ),
                                            ],
                                          ),
                                    onTap: isDir
                                        ? () => _loadPhoneDirectory(path)
                                        : () => _pullPhoneFileToPc(path, name),
                                  ),
                                );
                              },
                            ),
        ),
      ],
    );
  }

  // -------------------- PHASE 2 & 3 HELPERS + TABS --------------------

  Future<void> _updateVcamControl({
    String? lens,
    bool? torch,
    int? rotation,
  }) async {
    final req = <String, dynamic>{'action': 'set_vcam_control'};
    if (lens != null) req['lens'] = lens;
    if (torch != null) req['torch'] = torch;
    if (rotation != null) req['rotation'] = rotation;
    final resp = await _sendIpc(req);
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      setState(() {
        final nextLens = resp['lens']?.toString();
        if (nextLens == 'front' || nextLens == 'back') _vcamLens = nextLens!;
        if (resp['torch'] is bool) _vcamTorch = resp['torch'] as bool;
        if (resp['rotation'] is num) {
          _vcamRotation = (resp['rotation'] as num).toInt() % 360;
        }
      });
    } else if (resp is Map && resp['message'] != null) {
      _showBanner(resp['message'].toString());
    }
  }

  Future<void> _stopVcam() async {
    await _sendIpc({'action': 'stop_vcam'});
    if (!mounted) return;
    setState(() {
      _vcamStreamActive = false;
      _vcamTorch = false;
    });
  }

  Future<void> _toggleUniversalInput() async {
    if (!_phoneConnected) {
      _showBanner('Connect your phone first');
      return;
    }
    final next = !_universalInputActive;
    final resp = await _sendIpc({
      'action': 'set_universal_input',
      'active': next,
    });
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      setState(() => _universalInputActive = resp['active'] == true);
      _showBanner(
        _universalInputActive
            ? 'Universal Control ACTIVE — PC mouse/keyboard controls Phone (Ctrl+Alt+Esc to exit)'
            : 'Universal Control returned to Windows',
      );
    } else {
      _showBanner(
        (resp is Map ? resp['message']?.toString() : null) ??
            'Failed to toggle Universal Control',
      );
    }
  }

  Future<void> _showDocScanChooser() async {
    if (!_phoneConnected) {
      _showBanner('Connect your phone first');
      return;
    }
    final mode = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Quick Scan & Snap from Phone'),
        content: const Text(
          'Opens camera on your phone and saves directly to All Connect Downloads + Clipboard.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          OutlinedButton.icon(
            onPressed: () => Navigator.of(ctx).pop('snap_photo'),
            icon: const Icon(Icons.photo_camera_rounded, size: 17),
            label: const Text('Snap Photo'),
          ),
          OutlinedButton.icon(
            onPressed: () => Navigator.of(ctx).pop('scan_pdf'),
            icon: const Icon(Icons.picture_as_pdf_rounded, size: 17),
            label: const Text('Scan PDF'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(ctx).pop('scan_image'),
            icon: const Icon(Icons.document_scanner_rounded, size: 17),
            label: const Text('Scan Img'),
          ),
        ],
      ),
    );
    if (mode == null || mode.isEmpty) return;
    final resp = await _sendIpc({'action': 'trigger_doc_scan', 'mode': mode});
    if (!mounted) return;
    _showBanner(
      (resp is Map ? resp['message']?.toString() : null) ??
          'Opening camera on phone...',
    );
  }

  Future<void> _loadSmsThreads({
    String? query,
    bool forceRefresh = false,
  }) async {
    if (!_phoneConnected) {
      setState(() {
        _smsLoading = false;
        _smsError = 'Connect your phone to load SMS messages';
      });
      return;
    }
    final gen = ++_smsListGen;
    final qText = (query ?? _smsSearchCtrl.text).trim();
    setState(() {
      _smsLoading = true;
      _smsError = '';
    });
    final resp = await _sendIpc(
      {
        'action': 'get_sms_threads',
        'query': qText,
        'refresh': forceRefresh,
      },
      timeout: const Duration(seconds: 16),
    );
    if (!mounted || gen != _smsListGen) return;
    if (resp is Map && resp['ok'] == true) {
      final raw = (resp['threads'] as List?) ?? const [];
      final threads = raw
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      setState(() {
        _smsLoading = false;
        _smsThreads = threads;
        _smsError = '';
      });
      if (threads.isNotEmpty) {
        final hasSelected = _selectedSmsThreadId.isNotEmpty &&
            threads.any(
              (t) => (t['thread_id'] ?? '').toString() == _selectedSmsThreadId,
            );
        if (!hasSelected) {
          final first = threads.first;
          unawaited(
            _openSmsThread(
              (first['thread_id'] ?? '').toString(),
              (first['address'] ?? '').toString(),
              (first['name'] ?? first['address'] ?? '').toString(),
            ),
          );
        } else if (forceRefresh && _selectedSmsAddress.isNotEmpty) {
          unawaited(
            _openSmsThread(
              _selectedSmsThreadId,
              _selectedSmsAddress,
              _selectedSmsName,
            ),
          );
        }
      } else {
        setState(() {
          _selectedSmsThreadId = '';
          _selectedSmsAddress = '';
          _selectedSmsName = '';
          _smsMessages = const [];
        });
      }
    } else {
      setState(() {
        _smsLoading = false;
        _smsError = (resp is Map ? resp['message']?.toString() : null) ??
            'Could not load SMS threads';
      });
    }
  }

  Future<void> _openSmsThread(
    String threadId,
    String address,
    String name,
  ) async {
    final gen = ++_smsThreadGen;
    setState(() {
      _selectedSmsThreadId = threadId;
      _selectedSmsAddress = address;
      _selectedSmsName = name;
      _smsThreadLoading = true;
    });
    final resp = await _sendIpc(
      {
        'action': 'get_sms_messages',
        'thread_id': threadId,
        'address': address,
      },
      timeout: const Duration(seconds: 16),
    );
    if (!mounted || gen != _smsThreadGen) return;
    if (resp is Map && resp['ok'] == true) {
      final raw = (resp['messages'] as List?) ?? const [];
      setState(() {
        _smsThreadLoading = false;
        _smsMessages = raw
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_smsThreadScrollCtrl.hasClients) {
          _smsThreadScrollCtrl.animateTo(
            _smsThreadScrollCtrl.position.maxScrollExtent,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
          );
        }
      });
    } else {
      setState(() {
        _smsThreadLoading = false;
        final msg = (resp is Map ? resp['message']?.toString() : null) ?? '';
        if (msg.isNotEmpty) {
          _showBanner(msg);
        }
      });
    }
  }

  Future<void> _pickMmsImage() async {
    final resp = await _sendIpc(
      {'action': 'pick_mms_image'},
      timeout: const Duration(seconds: 185),
    );
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      final b64 = (resp['b64'] ?? '').toString();
      Uint8List? bytes;
      if (b64.isNotEmpty) {
        try {
          bytes = base64Decode(b64);
        } catch (_) {}
      }
      setState(() {
        _mmsImageB64 = b64;
        _mmsImageBytes = bytes;
        _mmsImageMime = (resp['mime'] ?? 'image/jpeg').toString();
        _mmsImageName = (resp['name'] ?? 'image').toString();
      });
    } else if (resp is Map && resp['cancelled'] != true) {
      final msg = (resp['message'] ?? '').toString();
      if (msg.isNotEmpty) _showBanner(msg);
    }
  }

  void _showSmsEmojiPicker() {
    const emojis = [
      '😀', '😂', '🥹', '😍', '🥰', '😎', '🤔', '🙏',
      '👍', '👏', '🔥', '❤️', '💯', '🎉', '✨', '👌',
      '😭', '😅', '🙌', '🤝', '🚀', '🥳', '😴', '🤗',
      '✅', '⭐', '💬', '📸', '🎵', '☕', '🏠', '📱',
    ];
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Insert Emoji', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        content: SizedBox(
          width: 300,
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: emojis.map((e) {
              return InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () {
                  final text = _smsReplyCtrl.text;
                  final sel = _smsReplyCtrl.selection;
                  final start = sel.isValid && sel.start >= 0 ? sel.start : text.length;
                  final end = sel.isValid && sel.end >= start ? sel.end : start;
                  final next = text.replaceRange(start, end, e);
                  _smsReplyCtrl.value = TextEditingValue(
                    text: next,
                    selection: TextSelection.collapsed(offset: start + e.length),
                  );
                  Navigator.of(ctx).pop();
                },
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Text(
                    e,
                    style: const TextStyle(
                      fontSize: 22,
                      fontFamilyFallback: ['Segoe UI Emoji', 'Segoe UI Symbol'],
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }

  Future<void> _sendSmsToActiveThread() async {
    final addr = _selectedSmsAddress.trim();
    final body = _smsReplyCtrl.text.trim();
    final imgB64 = _mmsImageB64;
    final imgMime = _mmsImageMime;
    if (addr.isEmpty || (body.isEmpty && imgB64.isEmpty) || _smsSending) return;
    setState(() => _smsSending = true);
    final resp = await _sendIpc(
      {
        'action': 'send_sms',
        'address': addr,
        'body': body,
        'thread_id': _selectedSmsThreadId,
        if (imgB64.isNotEmpty) 'image_b64': imgB64,
        if (imgB64.isNotEmpty) 'image_mime': imgMime,
      },
      timeout: const Duration(seconds: 20),
    );
    if (!mounted) return;
    setState(() => _smsSending = false);
    if (resp is Map && resp['ok'] == true) {
      _smsReplyCtrl.clear();
      setState(() {
        _mmsImageB64 = '';
        _mmsImageBytes = null;
        _mmsImageName = '';
      });
      _showBanner(imgB64.isNotEmpty
          ? 'MMS queued to $_selectedSmsName'
          : 'SMS sent to $_selectedSmsName');
      setState(() {
        _smsMessages = [
          ..._smsMessages,
          {
            'id': DateTime.now().millisecondsSinceEpoch.toString(),
            'address': addr,
            'body': body,
            'ts': DateTime.now().millisecondsSinceEpoch,
            'dir': 'sent',
            if (imgB64.isNotEmpty) 'media_b64': imgB64,
            if (imgB64.isNotEmpty) 'media_mime': imgMime,
          },
        ];
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_smsThreadScrollCtrl.hasClients) {
          _smsThreadScrollCtrl.animateTo(
            _smsThreadScrollCtrl.position.maxScrollExtent,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
          );
        }
      });
      Future<void>.delayed(const Duration(milliseconds: 700), () {
        if (!mounted) return;
        unawaited(_loadSmsThreads(forceRefresh: true));
      });
    } else {
      _showBanner(
        (resp is Map ? resp['message']?.toString() : null) ??
            'Failed to send SMS',
      );
    }
  }

  Future<void> _showNewSmsDialog() async {
    final result = await showDialog<(String, String)>(
      context: context,
      builder: (_) => const _NewSmsDialog(),
    );
    if (result == null) return;
    final addr = result.$1;
    final body = result.$2;
    if (addr.isEmpty || body.isEmpty) return;

    final resp = await _sendIpc(
      {
        'action': 'send_sms',
        'address': addr,
        'body': body,
        'thread_id': '',
      },
      timeout: const Duration(seconds: 16),
    );
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      _showBanner('SMS sent to $addr');
      Future<void>.delayed(const Duration(milliseconds: 700), () {
        if (mounted) {
          unawaited(_loadSmsThreads(forceRefresh: true));
        }
      });
    } else {
      _showBanner(
        (resp is Map ? resp['message']?.toString() : null) ??
            'Failed to send SMS',
      );
    }
  }

  Future<void> _loadPhoneApps({bool refresh = false}) async {
    if (!_phoneConnected) {
      setState(() => _appsError = 'Connect your phone to view apps');
      return;
    }
    if (_appsLoading) return;
    setState(() {
      _appsLoading = true;
      _appsError = '';
    });
    final favFut = _sendIpc({'action': 'get_favorite_apps'}).catchError((_) => null);
    final resp = await _sendIpc(
      {
        'action': 'get_phone_apps',
        'refresh': refresh,
      },
      timeout: const Duration(seconds: 20),
    );
    final favResp = await favFut;
    if (!mounted) return;
    if (favResp is Map && favResp['ok'] == true && favResp['favorites'] is List) {
      _favoriteAppPackages = (favResp['favorites'] as List)
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toSet();
    }
    if (resp is Map && resp['ok'] == true) {
      final raw = (resp['apps'] as List?) ?? const [];
      final list = raw
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      for (final item in list) {
        final pkg = (item['package'] ?? '').toString();
        final iconB64 = (item['icon_b64'] ?? '').toString();
        if (pkg.isNotEmpty && iconB64.isNotEmpty) {
          try {
            if (_phoneAppIcons.length >= 200) {
              _phoneAppIcons.remove(_phoneAppIcons.keys.first);
            }
            _phoneAppIcons[pkg] = base64Decode(iconB64);
          } catch (_) {}
        }
      }
      setState(() {
        _appsLoading = false;
        _phoneApps = list;
        _appsError = '';
      });
    } else {
      setState(() {
        _appsLoading = false;
        _appsError = (resp is Map ? resp['message']?.toString() : null) ??
            'Could not load installed phone apps';
      });
    }
  }

  Future<void> _toggleFavoriteApp(String pkg, String name) async {
    if (pkg.isEmpty) return;
    final next = Set<String>.from(_favoriteAppPackages);
    final added = !next.contains(pkg);
    if (added) {
      next.add(pkg);
    } else {
      next.remove(pkg);
    }
    setState(() => _favoriteAppPackages = next);
    await _sendIpc({
      'action': 'set_favorite_apps',
      'favorites': next.toList(),
    });
    if (mounted) {
      _showBanner(
        added ? 'Pinned $name to Favorite Apps' : 'Removed $name from Favorites',
      );
    }
  }

  Future<void> _launchPhoneApp(String pkg, String name) async {
    if (!_phoneConnected || pkg.isEmpty) return;
    _showBanner('Opening $name on phone...');
    final resp = await _sendIpc({
      'action': 'launch_phone_app',
      'package': pkg,
      'auto_mirror': false,
    });
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      _showBanner('Opened $name on phone');
    } else {
      _showBanner(
        (resp is Map ? resp['message']?.toString() : null) ??
            'Could not open $name',
      );
    }
  }

  String _formatSmsTime(dynamic rawTs) {
    final ms = rawTs is num ? rawTs.toInt() : 0;
    if (ms <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  // -------------------- TAB 4: FULL SMS INBOX --------------------

  Widget _buildMessagesWorkspace(ColorScheme cs, bool isDark) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              'Messages (SMS Inbox)',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
                color: cs.onSurface,
              ),
            ),
            const Spacer(),
            OutlinedButton.icon(
              onPressed: _phoneConnected ? _showNewSmsDialog : null,
              icon: const Icon(Icons.edit_rounded, size: 16),
              label: const Text('New SMS'),
            ),
            const SizedBox(width: 8),
            IconButton(
              tooltip: 'Refresh SMS',
              onPressed: _smsLoading
                  ? null
                  : () => _loadSmsThreads(forceRefresh: true),
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_smsError.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: const Color(0xFFEF4444).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: const Color(0xFFEF4444).withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.sms_failed_rounded,
                  size: 16,
                  color: Color(0xFFEF4444),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _smsError,
                    style: TextStyle(fontSize: 12, color: cs.onSurface),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: _smsLoading
                      ? null
                      : () => _loadSmsThreads(forceRefresh: true),
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        if (_smsError.isNotEmpty && _smsThreads.isEmpty)
          const Spacer()
        else
          Expanded(
            child: Row(
              children: [
                // Left thread list
                SizedBox(
                  width: 280,
                  child: Column(
                    children: [
                      TextField(
                        controller: _smsSearchCtrl,
                        onChanged: (_) => setState(() {}),
                        onSubmitted: (v) => _loadSmsThreads(query: v),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: 'Search contacts or SMS...',
                          prefixIcon: const Icon(Icons.search_rounded, size: 18),
                          suffixIcon: _smsSearchCtrl.text.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.close_rounded, size: 16),
                                  onPressed: () {
                                    _smsSearchCtrl.clear();
                                    _loadSmsThreads(query: '');
                                  },
                                )
                              : null,
                          filled: true,
                          fillColor: cs.surfaceContainerLow,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Expanded(
                        child: _smsLoading && _smsThreads.isEmpty
                            ? const Center(child: CircularProgressIndicator())
                            : _smsThreads.isEmpty
                                ? Center(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.sms_outlined,
                                          size: 32,
                                          color: cs.onSurfaceVariant,
                                        ),
                                        const SizedBox(height: 8),
                                        Text(
                                          'No SMS conversations found',
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color: cs.onSurfaceVariant,
                                          ),
                                        ),
                                        const SizedBox(height: 8),
                                        OutlinedButton.icon(
                                          onPressed: () =>
                                              _loadSmsThreads(forceRefresh: true),
                                          icon: const Icon(
                                            Icons.refresh_rounded,
                                            size: 16,
                                          ),
                                          label: const Text('Refresh'),
                                        ),
                                      ],
                                    ),
                                  )
                                : Builder(
                                    builder: (context) {
                                      final q = _smsSearchCtrl.text.trim().toLowerCase();
                                      final visibleThreads = q.isEmpty
                                          ? _smsThreads
                                          : _smsThreads.where((t) {
                                              final n = (t['name'] ?? '').toString().toLowerCase();
                                              final a = (t['address'] ?? '').toString().toLowerCase();
                                              final s = (t['snippet'] ?? '').toString().toLowerCase();
                                              return n.contains(q) || a.contains(q) || s.contains(q);
                                            }).toList(growable: false);
                                      return ListView.separated(
                                        itemCount: visibleThreads.length,
                                        separatorBuilder: (_, _) =>
                                            const SizedBox(height: 4),
                                        itemBuilder: (_, i) {
                                          final t = visibleThreads[i];
                                  final tid = (t['thread_id'] ?? '').toString();
                                  final addr = (t['address'] ?? '').toString();
                                  final name = (t['name'] ?? addr).toString();
                                  final snippet = (t['snippet'] ?? '').toString();
                                  final unread = (t['unread'] as num?)?.toInt() ?? 0;
                                  final selected = tid == _selectedSmsThreadId;
                                  return Material(
                                    color: selected
                                        ? cs.primary.withValues(alpha: 0.14)
                                        : cs.surfaceContainerLow,
                                    borderRadius: BorderRadius.circular(12),
                                    child: ListTile(
                                      dense: true,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      onTap: () =>
                                          _openSmsThread(tid, addr, name),
                                      title: Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontWeight: FontWeight.w700,
                                                color: selected
                                                    ? cs.primary
                                                    : cs.onSurface,
                                              ),
                                            ),
                                          ),
                                          if (unread > 0)
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 6,
                                                vertical: 1,
                                              ),
                                              decoration: BoxDecoration(
                                                color: cs.primary,
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                              ),
                                              child: Text(
                                                '$unread',
                                                style: TextStyle(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w800,
                                                  color: cs.onPrimary,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                      subtitle: Text(
                                        snippet,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: cs.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                // Right active conversation
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: cs.outlineVariant.withValues(alpha: 0.4),
                      ),
                    ),
                    child: _selectedSmsAddress.isEmpty
                        ? Center(
                            child: Text(
                              'Select a conversation',
                              style: TextStyle(color: cs.onSurfaceVariant),
                            ),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  CircleAvatar(
                                    radius: 16,
                                    backgroundColor:
                                        cs.primary.withValues(alpha: 0.16),
                                    child: Text(
                                      _safeInitial(_selectedSmsName),
                                      style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        color: cs.primary,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          _selectedSmsName,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w800,
                                            fontSize: 14,
                                          ),
                                        ),
                                        Text(
                                          _selectedSmsAddress,
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: cs.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              const Divider(height: 18),
                              Expanded(
                                child: _smsThreadLoading
                                    ? const Center(
                                        child: CircularProgressIndicator(),
                                      )
                                    : ListView.builder(
                                        controller: _smsThreadScrollCtrl,
                                        itemCount: _smsMessages.length,
                                        itemBuilder: (_, i) {
                                          final m = _smsMessages[i];
                                          final isSent = m['dir'] == 'sent';
                                          final body =
                                              (m['body'] ?? '').toString();
                                          final mediaB64 =
                                              (m['media_b64'] ?? '').toString();
                                          final senderName =
                                              (m['sender_name'] ?? '').toString();
                                          final time = _formatSmsTime(m['ts']);
                                          return Align(
                                            alignment: isSent
                                                ? Alignment.centerRight
                                                : Alignment.centerLeft,
                                            child: Container(
                                              margin: const EdgeInsets.only(
                                                bottom: 8,
                                              ),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 12,
                                                vertical: 8,
                                              ),
                                              constraints: const BoxConstraints(
                                                maxWidth: 420,
                                              ),
                                              decoration: BoxDecoration(
                                                color: isSent
                                                    ? cs.primary.withValues(
                                                        alpha: 0.18,
                                                      )
                                                    : cs.surfaceContainer,
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                              ),
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.end,
                                                children: [
                                                  if (!isSent &&
                                                      senderName.isNotEmpty) ...[
                                                    Align(
                                                      alignment:
                                                          Alignment.centerLeft,
                                                      child: Text(
                                                        senderName,
                                                        style: TextStyle(
                                                          fontSize: 10.5,
                                                          fontWeight:
                                                              FontWeight.w700,
                                                          color: cs.primary,
                                                        ),
                                                      ),
                                                    ),
                                                    const SizedBox(height: 3),
                                                  ],
                                                  if (mediaB64.isNotEmpty) ...[
                                                    Builder(
                                                      builder: (_) {
                                                        final mediaBytes = _decodeMmsMediaCached(mediaB64);
                                                        if (mediaBytes == null) {
                                                          return const Icon(
                                                            Icons.broken_image_outlined,
                                                            size: 32,
                                                          );
                                                        }
                                                        return ClipRRect(
                                                          borderRadius:
                                                              BorderRadius.circular(10),
                                                          child: Image.memory(
                                                            mediaBytes,
                                                            width: 220,
                                                            fit: BoxFit.cover,
                                                            gaplessPlayback: true,
                                                            errorBuilder: (_, _, _) =>
                                                                const Icon(
                                                              Icons.broken_image_outlined,
                                                              size: 32,
                                                            ),
                                                          ),
                                                        );
                                                      },
                                                    ),
                                                    if (body.isNotEmpty)
                                                      const SizedBox(height: 6),
                                                  ],
                                                  if (body.isNotEmpty)
                                                    SelectableText(
                                                      body,
                                                      style: TextStyle(
                                                        fontSize: 13,
                                                        color: cs.onSurface,
                                                        fontFamilyFallback:
                                                            const [
                                                          'Segoe UI',
                                                          'Nirmala UI',
                                                          'Segoe UI Emoji',
                                                          'Segoe UI Symbol',
                                                        ],
                                                      ),
                                                    ),
                                                  if (time.isNotEmpty) ...[
                                                    const SizedBox(height: 3),
                                                    Text(
                                                      time,
                                                      style: TextStyle(
                                                        fontSize: 10,
                                                        color:
                                                            cs.onSurfaceVariant,
                                                      ),
                                                    ),
                                                  ],
                                                ],
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                              ),
                              const SizedBox(height: 8),
                              if (_mmsImageB64.isNotEmpty) ...[
                                Container(
                                  margin: const EdgeInsets.only(bottom: 6),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: cs.surfaceContainer,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(6),
                                        child: Builder(
                                          builder: (_) {
                                            final b = _mmsImageBytes ??
                                                _decodeMmsMediaCached(_mmsImageB64);
                                            if (b == null) {
                                              return const Icon(
                                                Icons.broken_image_outlined,
                                                size: 18,
                                              );
                                            }
                                            return Image.memory(
                                              b,
                                              width: 32,
                                              height: 32,
                                              fit: BoxFit.cover,
                                              gaplessPlayback: true,
                                              errorBuilder: (_, _, _) => const Icon(
                                                Icons.broken_image_outlined,
                                                size: 18,
                                              ),
                                            );
                                          },
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: Text(
                                          _mmsImageName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: cs.onSurface,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      IconButton(
                                        onPressed: () => setState(() {
                                          _mmsImageB64 = '';
                                          _mmsImageBytes = null;
                                          _mmsImageName = '';
                                        }),
                                        icon: const Icon(
                                          Icons.close_rounded,
                                          size: 16,
                                        ),
                                        visualDensity: VisualDensity.compact,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                              Row(
                                children: [
                                  IconButton(
                                    tooltip: 'Emoji Picker',
                                    onPressed: _showSmsEmojiPicker,
                                    icon: const Icon(
                                      Icons.emoji_emotions_outlined,
                                      size: 20,
                                    ),
                                  ),
                                  if (_mmsSupported)
                                    IconButton(
                                      tooltip: 'Attach Image / GIF (MMS)',
                                      onPressed: _pickMmsImage,
                                      icon: const Icon(
                                        Icons.attach_file_rounded,
                                        size: 20,
                                      ),
                                    ),
                                  Expanded(
                                    child: TextField(
                                      controller: _smsReplyCtrl,
                                      style: const TextStyle(
                                        fontFamilyFallback: [
                                          'Segoe UI',
                                          'Nirmala UI',
                                          'Segoe UI Emoji',
                                          'Segoe UI Symbol',
                                        ],
                                      ),
                                      onSubmitted: (_) =>
                                          _sendSmsToActiveThread(),
                                      decoration: InputDecoration(
                                        isDense: true,
                                        hintText: _mmsSupported
                                            ? 'Reply via phone SIM (SMS/MMS)...'
                                            : 'Reply via phone SIM...',
                                        filled: true,
                                        fillColor: cs.surfaceContainer,
                                        border: OutlineInputBorder(
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          borderSide: BorderSide.none,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  FilledButton.icon(
                                    onPressed: _smsSending
                                        ? null
                                        : _sendSmsToActiveThread,
                                    icon: const Icon(
                                      Icons.send_rounded,
                                      size: 16,
                                    ),
                                    label: Text(_smsSending ? 'Sending' : 'Send'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  // -------------------- TAB 5: PHONE APP LAUNCHER --------------------

  Future<void> _openAppInWindow(String pkg, String name) async {
    if (_openingAppWindow) return;
    _openingAppWindow = true;
    try {
      final resp = await _sendIpc(
        {'action': 'open_app_in_window', 'package': pkg, 'name': name},
        timeout: const Duration(seconds: 15),
      );
      if (!mounted) return;
      final msg = (resp is Map ? resp['message'] : null)?.toString() ??
          'Opened $name in window';
      _showBanner(msg);
    } finally {
      _openingAppWindow = false;
    }
  }

  Widget _buildAppsWorkspace(ColorScheme cs, bool isDark) {
    final q = _appsSearch.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _phoneApps
        : _phoneApps.where((a) {
            final n = (a['name'] ?? '').toString().toLowerCase();
            final p = (a['package'] ?? '').toString().toLowerCase();
            return n.contains(q) || p.contains(q);
          }).toList();

    final favApps = _phoneApps.where((a) {
      final pkg = (a['package'] ?? '').toString();
      if (!_favoriteAppPackages.contains(pkg)) return false;
      if (q.isEmpty) return true;
      final n = (a['name'] ?? '').toString().toLowerCase();
      return n.contains(q) || pkg.toLowerCase().contains(q);
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Phone App Launcher',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                    color: cs.onSurface,
                  ),
                ),
                Text(
                  'Star favorite apps to pin at top • Click to launch & stream live',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ],
            ),
            const Spacer(),
            SizedBox(
              width: 220,
              child: TextField(
                controller: _appsSearchCtrl,
                onChanged: (v) => setState(() => _appsSearch = v),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'Search phone apps...',
                  prefixIcon: const Icon(Icons.search_rounded, size: 18),
                  filled: true,
                  fillColor: cs.surfaceContainerLow,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              tooltip: 'Reload Apps',
              onPressed: _appsLoading
                  ? null
                  : () => _loadPhoneApps(refresh: true),
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        if (favApps.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(
              color: cs.primary.withValues(alpha: isDark ? 0.1 : 0.06),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: cs.primary.withValues(alpha: 0.3),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.star_rounded,
                      size: 16,
                      color: Color(0xFFF59E0B),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'FAVORITE APPS',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.0,
                        color: cs.primary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: favApps.map((app) {
                      final name = (app['name'] ?? '').toString();
                      final pkg = (app['package'] ?? '').toString();
                      final iconBytes = _phoneAppIcons[pkg];
                      return Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: Material(
                          color: cs.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(12),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () => _launchPhoneApp(pkg, name),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: cs.outlineVariant.withValues(alpha: 0.4),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(7),
                                    child: iconBytes != null
                                        ? Image.memory(
                                            iconBytes,
                                            width: 26,
                                            height: 26,
                                            fit: BoxFit.contain,
                                            errorBuilder: (_, _, _) => Icon(
                                              Icons.android_rounded,
                                              size: 24,
                                              color: cs.primary,
                                            ),
                                          )
                                        : Icon(
                                            Icons.android_rounded,
                                            size: 24,
                                            color: cs.primary,
                                          ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    name,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: cs.onSurface,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  InkWell(
                                    borderRadius: BorderRadius.circular(10),
                                    onTap: () => _toggleFavoriteApp(pkg, name),
                                    child: const Icon(
                                      Icons.star_rounded,
                                      size: 16,
                                      color: Color(0xFFF59E0B),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        Expanded(
          child: _appsError.isNotEmpty && _phoneApps.isEmpty
              ? Center(
                  child: Text(
                    _appsError,
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                )
              : _appsLoading && _phoneApps.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : filtered.isEmpty
                      ? Center(
                          child: Text(
                            q.isEmpty
                                ? 'No phone apps found'
                                : 'No apps matching "$q"',
                            style: TextStyle(color: cs.onSurfaceVariant),
                          ),
                        )
                      : GridView.builder(
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 144,
                        mainAxisSpacing: 12,
                        crossAxisSpacing: 12,
                        childAspectRatio: 0.92,
                      ),
                      itemCount: filtered.length,
                      itemBuilder: (_, i) {
                        final app = filtered[i];
                        final name = (app['name'] ?? '').toString();
                        final pkg = (app['package'] ?? '').toString();
                        final iconBytes = _phoneAppIcons[pkg];
                        final isFav = _favoriteAppPackages.contains(pkg);
                        return Material(
                          color: cs.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(16),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(16),
                            onTap: () => _launchPhoneApp(pkg, name),
                            child: Stack(
                              children: [
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                      color: isFav
                                          ? const Color(0xFFF59E0B)
                                              .withValues(alpha: 0.55)
                                          : cs.outlineVariant
                                              .withValues(alpha: 0.4),
                                    ),
                                  ),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(12),
                                        child: iconBytes != null
                                            ? Image.memory(
                                                iconBytes,
                                                width: 44,
                                                height: 44,
                                                fit: BoxFit.contain,
                                                errorBuilder: (_, _, _) => Icon(
                                                  Icons.android_rounded,
                                                  size: 40,
                                                  color: cs.primary,
                                                ),
                                              )
                                            : Icon(
                                                Icons.android_rounded,
                                                size: 40,
                                                color: cs.primary,
                                              ),
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        name,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          color: cs.onSurface,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Positioned(
                                  top: 4,
                                  left: 4,
                                  child: IconButton(
                                    tooltip: 'Open in Standalone Window',
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 28,
                                      minHeight: 28,
                                    ),
                                    onPressed: _phoneConnected
                                        ? () => _openAppInWindow(pkg, name)
                                        : null,
                                    icon: Icon(
                                      Icons.open_in_new_rounded,
                                      size: 16,
                                      color: cs.primary,
                                    ),
                                  ),
                                ),
                                Positioned(
                                  top: 4,
                                  right: 4,
                                  child: IconButton(
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 26,
                                      minHeight: 26,
                                    ),
                                    tooltip: isFav
                                        ? 'Remove from Favorites'
                                        : 'Pin to Favorites',
                                    onPressed: () =>
                                        _toggleFavoriteApp(pkg, name),
                                    icon: Icon(
                                      isFav
                                          ? Icons.star_rounded
                                          : Icons.star_outline_rounded,
                                      size: 16,
                                      color: isFav
                                          ? const Color(0xFFF59E0B)
                                          : cs.onSurfaceVariant
                                              .withValues(alpha: 0.55),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  // -------------------- TAB 6: SETTINGS --------------------

  Widget _buildPerformanceCard(ColorScheme cs) {
    final activeSelection = _perfAuto ? _perfEffectiveMode : _perfManualMode;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.speed_rounded, size: 18, color: cs.primary),
              const SizedBox(width: 8),
              Text(
                'Performance',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  _perfAuto
                      ? 'AI Active: ${_perfEffectiveMode.toUpperCase()}'
                      : 'Manual: ${_perfManualMode.toUpperCase()}',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: cs.primary,
                  ),
                ),
              ),
              const Spacer(),
              Text('AI Auto', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              const SizedBox(width: 6),
              Switch.adaptive(
                value: _perfAuto,
                onChanged: (val) => unawaited(_setPerformanceMode(auto: val)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(
                value: 'quiet',
                label: Text('Quiet'),
                icon: Icon(Icons.eco_rounded, size: 16),
              ),
              ButtonSegment(
                value: 'balanced',
                label: Text('Balanced'),
                icon: Icon(Icons.balance_rounded, size: 16),
              ),
              ButtonSegment(
                value: 'performance',
                label: Text('Performance'),
                icon: Icon(Icons.bolt_rounded, size: 16),
              ),
            ],
            selected: {
              const {'quiet', 'balanced', 'performance'}.contains(
                activeSelection.toLowerCase(),
              )
                  ? activeSelection.toLowerCase()
                  : 'balanced',
            },
            onSelectionChanged: (sel) {
              if (sel.isNotEmpty) {
                unawaited(_setPerformanceMode(auto: false, mode: sel.first));
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsWorkspace(ColorScheme cs, bool isDark) {
    return ListView(
      children: [
        Text(
          'Settings',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.3,
            color: cs.onSurface,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          'Personalize appearance and check your linked phone details',
          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 16),
        _buildPerformanceCard(cs),
        const SizedBox(height: 12),
        DynamicSlotHost(
          slot: WindowsMountSlots.settingsSection,
          sendIpc: _sendIpc,
          onBanner: _showBanner,
          axis: Axis.vertical,
        ),
        const SizedBox(height: 16),
        // Clean Themes Button -> Opens Theme Picker Dialog
        Container(
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
          ),
          child: ListTile(
            leading: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: widget.themeController.theme.primary.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(Icons.palette_rounded, color: widget.themeController.theme.primary, size: 20),
            ),
            title: const Text(
              'Themes',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
            ),
            subtitle: Text(
              'Active: ${widget.themeController.theme.name}',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: widget.themeController.theme.primary,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
              ],
            ),
            onTap: () => unawaited(
              showThemesPickerDialog(
                context: context,
                themeController: widget.themeController,
              ),
            ),
          ),
        ),
        const SizedBox(height: 20),
        Text(
          'LINKED DEVICE & ADAPTIVE AI',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.1,
            color: cs.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
                ),
                child: ListTile(
                  leading: Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: cs.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Icon(Icons.devices_rounded, color: cs.primary, size: 20),
                  ),
                  title: const Text(
                    'Linked Device',
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                  ),
                  subtitle: Text(
                    '$_phoneName • ${_phoneConnected ? "Connected" : "Offline"}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                  ),
                  trailing: FilledButton.tonal(
                    onPressed: () {
                      final rows = <(String, String)>[
                        ('Paired Phone', _phoneName),
                        ('OS / Model', '${_phoneCapabilities['manufacturer'] ?? ''} ${_phoneCapabilities['model'] ?? ''} (${_phoneCapabilities['rom_family'] ?? 'Android'})'.trim()),
                        ('Battery / Temp', '${_phoneStateMap['battery_percent'] ?? '--'}%${_phoneStateMap['is_charging'] == true ? ' (Charging)' : ''} • ${(_phoneStateMap['battery_temp_c'] is num && (_phoneStateMap['battery_temp_c'] as num) > 0) ? '${(_phoneStateMap['battery_temp_c'] as num).toStringAsFixed(1)}°C' : '--°C'}'),
                        ('Signal / Network', '${_phoneStateMap['network_type'] ?? '--'} (${_phoneStateMap['network_bars'] ?? '--'} bars)'),
                        ('Unified Gateway & Security', 'v${_gatewayVersion >= 2 ? _gatewayVersion : 1} • $_securityMode${_pcId.isNotEmpty ? " (${_pcId.length > 12 ? _pcId.substring(0, 12) : _pcId})" : ""}'),
                        ('Global Cloud Tunnel', _globalReady ? 'Connected (Self-Healing Watchdog)' : (_globalTunnelHealth == 'reconnecting' ? 'Connecting...' : 'Unavailable')),
                        ('PC Host', '$_pcName ($_localIp)'),
                        ('Bluetooth Call Audio (HFP)', _btCallAudioReady ? 'Connected (Laptop Mic Active)' : 'Not linked'),
                        ('Universal Input', _universalInputToggleEnabled ? (_universalInputActive ? 'Active' : 'Ready (Ctrl+Alt+P)') : 'Disabled'),
                        ('Proximity Auto-Lock', _proximityAutoLockEnabled ? 'Enabled (12s grace)' : 'Off'),
                        ('SMS Inbox Sync', _smsSyncToggleEnabled ? 'Enabled' : 'Disabled'),
                        ('Phone Webcam (VCam)', !_phoneCameraToggleEnabled ? 'Disabled' : (!_vcamDllRegistered ? 'DLL Not Registered' : (_vcamStreamActive ? 'Live ($_vcamLens)' : (_vcamReady ? 'Ready' : 'Standby')))),
                        ('VLC 4K Cinema Stream', !_vlcCinemaToggleEnabled ? 'Disabled' : (_vlcNeedsRestart ? 'Restart VLC once' : (_vlcCinemaActive ? (_vlcCinemaTitle.isNotEmpty ? 'Streaming: $_vlcCinemaTitle' : 'Streaming') : 'Ready'))),
                        ('Biometric Boot/Lock Unlock', !_remoteUnlockToggleEnabled ? 'Disabled' : ((_bootUnlockReady || _remoteUnlockVaultReady) ? 'Boot Unlock Ready' : 'Setup required below')),
                        ('App Version', 'v${WindowsUpdateService.currentVersion}'),
                      ];
                      unawaited(
                        showDeviceDetailsDialog(
                          context: context,
                          theme: widget.themeController.theme,
                          deviceRows: rows,
                          phonePermissions: _phonePermissionsMap,
                        ),
                      );
                    },
                    child: const Text('Device Details'),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
                ),
                child: ListTile(
                  leading: Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: cs.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Icon(Icons.auto_awesome_rounded, color: cs.primary, size: 20),
                  ),
                  title: const Text(
                    'Adaptive AI Auto-Configure',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                  ),
                  subtitle: Text(
                    _perfAuto
                        ? 'AI Auto • ${_perfEffectiveMode.toUpperCase()} • 10 ML Modules'
                        : 'Manual • ${_perfManualMode.toUpperCase()} • 10 ML Modules',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                  ),
                  trailing: Icon(Icons.open_in_new_rounded, size: 18, color: cs.primary),
                  onTap: () => unawaited(
                    showAdaptiveAiDetailsDialog(
                      context: context,
                      theme: widget.themeController.theme,
                      sendIpc: _sendIpc,
                      initialProfile: _adaptiveProfile,
                      connectionMode: _connectionMode,
                      securityMode: _securityMode,
                      phoneState: _phoneStateMap,
                      onProfileUpdated: (p) {
                        if (mounted) setState(() => _adaptiveProfile = p);
                      },
                      onBanner: _showBanner,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 24),
        WindowsSetupAndUnlockCards(
          sendIpc: _sendIpc,
          showBanner: _showBanner,
          phoneConnected: _phoneConnected,
        ),
        const SizedBox(height: 24),
        Text(
          'UPDATES',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.1,
            color: cs.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 10),
        ListenableBuilder(
          listenable: _updateService,
          builder: (context, _) {
            final u = _updateService;
            final rel = u.latestRelease;
            final stage = u.stage;
            final isChecking = stage == WindowsUpdateStage.checking;
            final isDownloading = stage == WindowsUpdateStage.downloading;
            final pct = (u.progress * 100).round();

            return Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: u.hasUpdateAvailable
                      ? cs.primary.withValues(alpha: 0.5)
                      : cs.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        stage == WindowsUpdateStage.upToDate
                            ? Icons.verified_rounded
                            : Icons.system_update_alt_rounded,
                        color: cs.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              rel != null
                                  ? 'Update v${rel.version} Available'
                                  : 'All Connect Windows • v${WindowsUpdateService.currentVersion}',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: cs.onSurface,
                              ),
                            ),
                            Text(
                              u.statusMessage,
                              style: TextStyle(
                                fontSize: 12,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: isChecking || isDownloading
                            ? null
                            : () => u.checkForUpdates(),
                        icon: isChecking
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.refresh_rounded, size: 16),
                        label: Text(
                          isChecking ? 'Checking...' : 'Check for Updates',
                        ),
                      ),
                    ],
                  ),
                  if (rel != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      rel.changelog,
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurfaceVariant,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (isDownloading) ...[
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(
                          value: u.totalBytes > 0 ? u.progress : null,
                          minHeight: 8,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '$pct% • ${WindowsUpdateService.formatMb(u.downloadedBytes)} / ${WindowsUpdateService.formatMb(u.totalBytes)}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurface,
                            ),
                          ),
                          Text(
                            WindowsUpdateService.formatSpeed(u.speedBytesPerSec),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: cs.primary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: u.cancelDownload,
                        icon: const Icon(Icons.close_rounded, size: 16),
                        label: const Text('Cancel Download'),
                      ),
                    ] else if (stage == WindowsUpdateStage.downloaded) ...[
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF22C55E),
                          foregroundColor: const Color(0xFF061311),
                        ),
                        onPressed: () async {
                          final err = await u.installAndRestart();
                          if (err != null && mounted) {
                            _showBanner(err);
                          }
                        },
                        icon: const Icon(Icons.restart_alt_rounded, size: 18),
                        label: const Text(
                          'Install & Restart',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ] else ...[
                      FilledButton.icon(
                        onPressed: u.downloadUpdate,
                        icon: const Icon(Icons.download_rounded, size: 18),
                        label: Text(
                          stage == WindowsUpdateStage.error
                              ? 'Retry Download'
                              : 'Download Update (${rel.assetSizeBytes > 0 ? WindowsUpdateService.formatMb(rel.assetSizeBytes) : ".exe"})',
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            );
          },
        ),
        const SizedBox(height: 24),
        Text(
          'ABOUT',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.1,
            color: cs.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 10),
        Material(
          color: const Color(0xFFEF4444).withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () async {
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (dCtx) => AlertDialog(
                  title: const Text('Unpair Phone?'),
                  content: const Text(
                    'This will disconnect your phone, clear pairing data, and restart All Connect to the setup guide.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(dCtx).pop(false),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFDC2626),
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () => Navigator.of(dCtx).pop(true),
                      child: const Text('Unpair & Restart'),
                    ),
                  ],
                ),
              );
              if (confirmed == true) {
                await _handleUnpairAndRestart();
              }
            },
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: const Color(0xFFEF4444).withValues(alpha: 0.45),
                ),
              ),
              child: Row(
                children: [
                  const Icon(Icons.link_off_rounded, color: Color(0xFFEF4444)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Unpair Phone',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: cs.onSurface,
                          ),
                        ),
                        Text(
                          'Disconnect phone, clear pairing data, and restart setup guide',
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Icon(
                    Icons.chevron_right_rounded,
                    color: Color(0xFFEF4444),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Material(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => showWindowsAboutDialog(
              context,
              onUnpairPhone: _handleUnpairAndRestart,
            ),
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline_rounded, color: cs.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'About All Connect',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                        ),
                        Text(
                          'Features, system services, privacy architecture & developer info',
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 24),
        const Center(child: WindowsSocialLinksRow()),
        const SizedBox(height: 10),
        Center(
          child: Text(
            'All Connect • Version ${WindowsUpdateService.currentVersion}',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: cs.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(height: 18),
      ],
    );
  }

  Future<void> _handleUnpairAndRestart() async {
    try {
      await _sendIpc(
        {'action': 'unpair_phone'},
        timeout: const Duration(seconds: 5),
      );
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 350));
    try {
      await Process.start(
        Platform.resolvedExecutable,
        ['--wait-pid', '$pid'],
        mode: ProcessStartMode.detached,
      );
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 200));
    exit(0);
  }
}

class _NewSmsDialog extends StatefulWidget {
  const _NewSmsDialog();

  @override
  State<_NewSmsDialog> createState() => _NewSmsDialogState();
}

class _NewSmsDialogState extends State<_NewSmsDialog> {
  final TextEditingController _numCtrl = TextEditingController();
  final TextEditingController _msgCtrl = TextEditingController();
  String? _errText;

  @override
  void dispose() {
    _numCtrl.dispose();
    _msgCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New SMS Message'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _numCtrl,
              decoration: const InputDecoration(
                labelText: 'Phone Number',
                hintText: '+91...',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _msgCtrl,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Message',
                hintText: 'Type SMS text...',
              ),
            ),
            if (_errText != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _errText!,
                  style: const TextStyle(color: Colors.redAccent, fontSize: 12),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final addr = _numCtrl.text.trim();
            final body = _msgCtrl.text.trim();
            if (addr.isEmpty || body.isEmpty) {
              setState(() => _errText = 'Enter both a phone number and message.');
              return;
            }
            Navigator.of(context).pop((addr, body));
          },
          child: const Text('Send'),
        ),
      ],
    );
  }
}