import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../about_view.dart';
import '../system_setup_cards.dart';
import '../theme/windows_glass_theme.dart';
import 'glass_widgets.dart';

class OnboardingWizard extends StatefulWidget {
  final IpcSender sendIpc;
  final String pcName;
  final String localIp;
  final bool globalReady;
  final bool bluetoothReady;
  final bool phoneConnected;
  final String connectedPhoneName;
  final bool btConnected;
  final String pcBtMac;
  final String pcBtName;
  final String phoneBtMac;
  final String phoneBtName;
  final bool btOnboardingVerified;
  final VoidCallback onCompleted;

  const OnboardingWizard({
    super.key,
    required this.sendIpc,
    required this.pcName,
    required this.localIp,
    required this.globalReady,
    required this.bluetoothReady,
    required this.phoneConnected,
    required this.connectedPhoneName,
    required this.btConnected,
    required this.pcBtMac,
    required this.pcBtName,
    required this.phoneBtMac,
    required this.phoneBtName,
    required this.btOnboardingVerified,
    required this.onCompleted,
  });

  @override
  State<OnboardingWizard> createState() => _OnboardingWizardState();
}

class _OnboardingWizardState extends State<OnboardingWizard>
    with SingleTickerProviderStateMixin {
  static const int _totalSlides = 8;
  int _page = 0;
  int _lastPage = 0;

  // Slide 5 inline system setup state
  Map<String, dynamic> _sysStatus = const {};
  bool _loadingSys = false;
  bool _runningSetup = false;

  // Slide 7 & 8 live 60s QR + Mandatory Bluetooth state
  Uint8List? _qrBytes;
  int _expiresAt = 0;
  int _secondsLeft = 60;
  bool _loadingQr = false;
  String _qrError = '';
  int _qrRetries = 0;
  Timer? _qrTick;
  Timer? _qrRetryTimer;
  bool _celebratingConnect = false;
  bool _celebratingBtComplete = false;
  bool _retryingBt = false;
  late final AnimationController _ambientCtrl;

  @override
  void initState() {
    super.initState();
    _ambientCtrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    )..repeat(reverse: true);
    _loadSystemStatus();
    _loadQrSession();
    if (widget.phoneConnected && !widget.btOnboardingVerified) {
      _page = 7;
      _triggerBtConnect();
    }
    _qrTick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_page == 6 && _expiresAt > 0 && !_celebratingConnect) {
        final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final rem = (_expiresAt - now).clamp(0, 60);
        setState(() => _secondsLeft = rem);
        if (rem <= 0 && !_loadingQr) {
          _loadQrSession(forceRefresh: true);
        }
      }
    });
  }

  @override
  void didUpdateWidget(covariant OnboardingWizard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Step 7 -> Step 8 automatically once Wi-Fi QR pairing succeeds
    if (_page == 6 &&
        widget.phoneConnected &&
        !_celebratingConnect) {
      setState(() => _celebratingConnect = true);
      _autoAdvanceTimer?.cancel();
      _autoAdvanceTimer = Timer(const Duration(milliseconds: 900), () {
        if (!mounted || _page != 6) return;
        _goTo(7);
        _triggerBtConnect();
      });
    }
    // Step 8 -> Dashboard ONLY when BOTH Wi-Fi AND Bluetooth are connected
    if (_page == 7 &&
        widget.phoneConnected &&
        widget.btConnected &&
        !_celebratingBtComplete) {
      setState(() => _celebratingBtComplete = true);
      widget.sendIpc({'action': 'mark_bt_onboarding_verified'});
      _autoAdvanceTimer?.cancel();
      _autoAdvanceTimer = Timer(const Duration(milliseconds: 1200), () {
        if (mounted && _page == 7) widget.onCompleted();
      });
    }
  }

  Future<void> _triggerBtConnect() async {
    if (_retryingBt) return;
    setState(() => _retryingBt = true);
    try {
      await widget.sendIpc(
        {'action': 'trigger_bt_connect'},
        timeout: const Duration(seconds: 5),
      );
    } finally {
      if (mounted) setState(() => _retryingBt = false);
    }
  }

  Future<void> _openWindowsBluetoothSettings() async {
    try {
      await Process.run(
        'cmd',
        ['/c', 'start', 'ms-settings:bluetooth'],
        runInShell: true,
      );
    } catch (_) {}
  }

  @override
  void dispose() {
    _qrTick?.cancel();
    _qrRetryTimer?.cancel();
    _autoAdvanceTimer?.cancel();
    _ambientCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSystemStatus() async {
    if (_loadingSys) return;
    setState(() => _loadingSys = true);
    final res = await widget.sendIpc(
      {'action': 'get_system_setup_status'},
      timeout: const Duration(seconds: 5),
    );
    if (!mounted) return;
    setState(() {
      _loadingSys = false;
      if (res is Map && res['ok'] == true) {
        _sysStatus = Map<String, dynamic>.from(res);
      }
    });
  }

  Future<void> _runOneClickSetup() async {
    setState(() => _runningSetup = true);
    try {
      await widget.sendIpc(
        {'action': 'run_system_setup'},
        timeout: const Duration(seconds: 6),
      );
      Future<void>.delayed(const Duration(seconds: 4), _loadSystemStatus);
      Future<void>.delayed(const Duration(seconds: 9), _loadSystemStatus);
    } finally {
      if (mounted) setState(() => _runningSetup = false);
    }
  }

  Future<void> _loadQrSession({bool forceRefresh = false}) async {
    if (_loadingQr) return;
    setState(() {
      _loadingQr = true;
      _qrError = '';
    });
    final res = await widget.sendIpc(
      {'action': 'get_pairing_qr_session', 'force_refresh': forceRefresh},
      timeout: const Duration(seconds: 6),
    );
    if (!mounted) return;
    if (res is Map && res['ok'] == true) {
      final b64 = (res['qr_png_b64'] ?? '').toString();
      Uint8List? bytes;
      if (b64.isNotEmpty) {
        try {
          bytes = base64Decode(b64);
        } catch (_) {}
      }
      if (bytes != null && bytes.isNotEmpty) {
        final remSec = (res['remaining_seconds'] is num)
            ? (res['remaining_seconds'] as num).toInt().clamp(1, 60)
            : null;
        final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final exp = remSec != null
            ? (now + remSec)
            : ((res['expires_at'] is num)
                ? (res['expires_at'] as num).toInt()
                : (now + 60));
        setState(() {
          _qrBytes = bytes;
          _expiresAt = exp;
          _secondsLeft = remSec ?? (exp - now).clamp(1, 60);
          _loadingQr = false;
          _qrRetries = 0;
          _qrError = '';
        });
        return;
      }
    }
    final errMsg = (res is Map ? (res['error'] ?? res['message']) : null)
            ?.toString() ??
        'Background engine is initializing...';
    setState(() {
      _loadingQr = false;
      _qrError = errMsg;
    });
    if (_qrBytes == null && _qrRetries < 10) {
      _qrRetries++;
      _qrRetryTimer?.cancel();
      _qrRetryTimer = Timer(const Duration(seconds: 2), _loadQrSession);
    }
  }

  void _goTo(int nextPage) {
    final maxAllowed = widget.phoneConnected ? _totalSlides - 1 : _totalSlides - 2;
    final target = nextPage.clamp(0, maxAllowed);
    setState(() {
      _lastPage = _page;
      _page = target;
    });
    if (target == 4) {
      _loadSystemStatus();
    } else if (target == 6 && _qrBytes == null) {
      _loadQrSession();
    } else if (target == 7) {
      _triggerBtConnect();
    }
    if (nextPage < _page) {
      _autoAdvanceTimer?.cancel();
      _autoAdvanceTimer = null;
      _celebratingConnect = false;
      _celebratingBtComplete = false;
    }
  }

  Timer? _autoAdvanceTimer;

  static final WindowsGlassThemeData _obsidianTheme =
      WindowsGlassThemeData.forPreset(AppThemePreset.obsidianMinimal);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final gt = _obsidianTheme;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: AuroraBackground(
        theme: gt,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 18, 24, 20),
            child: Column(
              children: [
                // Top header + clickable step pills
                GlassContainer(
                  theme: gt,
                  strong: true,
                  borderRadius: 18,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.asset(
                          'assets/logo.png',
                          width: 34,
                          height: 34,
                          fit: BoxFit.contain,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'All Connect Setup',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: gt.textPrimary,
                            ),
                          ),
                          Text(
                            'Step ${_page + 1} of $_totalSlides',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: gt.textSecondary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      const Spacer(),
                      Flexible(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: List.generate(_totalSlides, (i) {
                              final active = i == _page;
                              final done = i < _page;
                              return Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 3),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(20),
                                  onTap: () => _goTo(i),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 180),
                                    width: active ? 28 : 10,
                                    height: 10,
                                    decoration: BoxDecoration(
                                      color: active
                                          ? gt.primary
                                          : (done
                                              ? gt.primary
                                                  .withValues(alpha: 0.45)
                                              : gt.glassBorder),
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                  ),
                                ),
                              );
                            }),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                // Main animated slide content
                Expanded(
                  child: GlassContainer(
                    theme: gt,
                    strong: true,
                    width: double.infinity,
                    borderRadius: 24,
                    padding: const EdgeInsets.all(24),
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 280),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder: (child, anim) {
                        final forward = _page >= _lastPage;
                        final mode = _page % 3;
                        if (mode == 1) {
                          final scale = Tween<double>(
                            begin: 0.96,
                            end: 1.0,
                          ).animate(anim);
                          return FadeTransition(
                            opacity: anim,
                            child: ScaleTransition(scale: scale, child: child),
                          );
                        } else if (mode == 2) {
                          final lift = Tween<Offset>(
                            begin: Offset(0, forward ? 0.04 : -0.04),
                            end: Offset.zero,
                          ).animate(anim);
                          return FadeTransition(
                            opacity: anim,
                            child: SlideTransition(position: lift, child: child),
                          );
                        }
                        final offset = Tween<Offset>(
                          begin: Offset(forward ? 0.05 : -0.05, 0),
                          end: Offset.zero,
                        ).animate(anim);
                        return FadeTransition(
                          opacity: anim,
                          child: SlideTransition(position: offset, child: child),
                        );
                      },
                      child: KeyedSubtree(
                        key: ValueKey(_page),
                        child: _buildSlideContent(cs, isDark),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                // Bottom Navigation Row
                Row(
                  children: [
                    AnimatedGlassButton(
                      theme: gt,
                      onPressed: _page > 0 ? () => _goTo(_page - 1) : null,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.arrow_back_rounded, size: 17),
                          SizedBox(width: 8),
                          Text('Previous'),
                        ],
                      ),
                    ),
                    const Spacer(),
                    if (_page < 6)
                      AnimatedGlassButton(
                        theme: gt,
                        primary: true,
                        onPressed: () => _goTo(_page + 1),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 22,
                          vertical: 13,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _page == 5 ? 'Continue to QR Pairing' : 'Next',
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(width: 8),
                            const Icon(Icons.arrow_forward_rounded, size: 17),
                          ],
                        ),
                      )
                    else
                      GlassContainer(
                        theme: gt,
                        borderRadius: 12,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 11,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: gt.primary,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              _page == 6
                                  ? (widget.phoneConnected
                                      ? 'Wi-Fi Paired! Advancing to Bluetooth...'
                                      : 'Waiting for phone to scan QR...')
                                  : (widget.btConnected
                                      ? 'Wi-Fi & Bluetooth Connected!'
                                      : 'Waiting for Bluetooth connection...'),
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: gt.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSlideContent(ColorScheme cs, bool isDark) {
    switch (_page) {
      case 0:
        return _featureSlideLayout(
          cs: cs,
          badge: 'WELCOME TO ALL CONNECT',
          title: 'Your Phone & Windows 11,\nUnified with Zero Limits',
          subtitle:
              'Bridge your Android phone and Windows laptop over ultra-fast Local Wi-Fi, USB Turbo, or encrypted Global Cloud — built from the ground up for privacy, speed, and everyday convenience.',
          highlights: const [
            (Icons.shield_rounded, 'End-to-End AES-256-GCM Encrypted'),
            (Icons.wifi_rounded, 'Auto-switches Local Wi-Fi ↔ 5G Global Cloud'),
            (Icons.devices_rounded, 'Works across Samsung, Xiaomi, OnePlus, Pixel & any Windows 11 PC'),
          ],
          prepChecklist: const [
            (
              Icons.wifi_rounded,
              'Connect your laptop and Android phone to the same Wi-Fi or Hotspot.',
            ),
            (
              Icons.bluetooth_rounded,
              'Turn ON Bluetooth on both your laptop and your Android phone (required for instant pairing, smart calls, audio routing, and auto-reconnect).',
            ),
          ],
          visual: _visualWelcomeBridge(cs),
        );
      case 1:
        return _featureSlideLayout(
          cs: cs,
          badge: 'UNLOCK & CINEMA',
          title: 'Biometric Boot Unlock &\nVLC Direct 4K Cinema',
          subtitle:
              'Unlock Windows at both the Lock Screen and Cold Boot Login Screen using your phone\'s fingerprint. Plus, stream 4K/HDR movies from VLC on your laptop directly to your phone while locking the laptop screen OFF to save battery.',
          highlights: const [
            (Icons.fingerprint_rounded, 'Hardware-backed ECDSA P-256 Fingerprint Unlock'),
            (Icons.movie_filter_rounded, 'Original 4K video + subtitles over LAN with zero quality loss'),
            (Icons.lock_clock_rounded, 'Lock PC & turn display off without dropping the movie'),
          ],
          visual: _visualUnlockAndCinema(cs),
        );
      case 2:
        return _featureSlideLayout(
          cs: cs,
          badge: 'CALLS, MESSAGES & CLIPBOARD',
          title: 'Smart Call Popups, Auto-OTP &\nBluetooth Headset Routing',
          subtitle:
              'Answer incoming calls directly from Windows with caller ID, mute mic, and route voice audio seamlessly through your laptop\'s Bluetooth earbuds/headset — or transfer back to your phone anytime.',
          highlights: const [
            (Icons.call_rounded, 'Answer, Decline, Ignore & Transfer mid-call cleanly'),
            (Icons.headphones_rounded, 'Automatic Bluetooth Headset / Earbuds WASAPI duplex routing'),
            (Icons.dock_rounded, 'Companion Side Panel (Ctrl+Alt+A), Auto-OTP & 2-Way Clipboard'),
          ],
          visual: _visualCallsAndNotifs(cs),
        );
      case 3:
        return _featureSlideLayout(
          cs: cs,
          badge: 'PRODUCTIVITY & MEDIA',
          title: 'Turbo File Transfer, Webcam,\nScreen Mirroring & Global Cloud',
          subtitle:
              'Send large videos at full LAN + USB Turbo speed, mirror & control your phone screen, use your phone as a native Windows 11 Virtual Camera in Zoom/Meet, and control PC keyboard/mouse across devices.',
          highlights: const [
            (Icons.bolt_rounded, 'Dual-Channel Wi-Fi + USB Turbo File Transfer & Multi-App Streaming'),
            (Icons.mouse_rounded, 'Precision Touchpad Universal Input (Ctrl+Alt+P) & Offline BT Hotspot'),
            (Icons.cloud_done_rounded, 'Encrypted Cloudflare Global Tunnel when away on 5G'),
          ],
          visual: _visualTurboAndWebcam(cs),
        );
      case 4:
        return _buildSlide5SystemSetup(cs);
      case 5:
        return _buildSlide6Developer(cs);
      case 6:
        return _buildSlide7LiveQr(cs);
      case 7:
      default:
        return _buildSlide8Bluetooth(cs);
    }
  }

  Widget _featureSlideLayout({
    required ColorScheme cs,
    required String badge,
    required String title,
    required String subtitle,
    required List<(IconData, String)> highlights,
    List<(IconData, String)> prepChecklist = const [],
    required Widget visual,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 760;
        final textCol = SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFF00D2B8).withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  badge,
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.9,
                    color: Color(0xFF00D2B8),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                title,
                style: TextStyle(
                  fontSize: narrow ? 22 : 28,
                  fontWeight: FontWeight.w800,
                  height: 1.15,
                  letterSpacing: -0.4,
                  color: _obsidianTheme.textPrimary,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 13.5,
                  color: _obsidianTheme.textSecondary,
                  height: 1.48,
                ),
              ),
              const SizedBox(height: 18),
              ...highlights.map(
                (h) => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    children: [
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: const Color(0xFF00D2B8).withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Icon(
                          h.$1,
                          size: 16,
                          color: const Color(0xFF00D2B8),
                        ),
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Text(
                          h.$2,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: _obsidianTheme.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (prepChecklist.isNotEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF38BDF8).withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: const Color(0xFF38BDF8).withValues(alpha: 0.42),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(
                            Icons.checklist_rtl_rounded,
                            size: 16,
                            color: Color(0xFF38BDF8),
                          ),
                          SizedBox(width: 7),
                          Text(
                            'QUICK PREP CHECKLIST (BEFORE YOU BEGIN)',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.8,
                              color: Color(0xFF38BDF8),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ...prepChecklist.asMap().entries.map(
                        (e) => Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                e.value.$1,
                                size: 15,
                                color: const Color(0xFF00D2B8),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '${e.key + 1}. ${e.value.$2}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: _obsidianTheme.textPrimary,
                                    height: 1.35,
                                  ),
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
            ],
          ),
        );

        if (narrow) {
          return Column(
            children: [
              Expanded(child: textCol),
              const SizedBox(height: 14),
              SizedBox(height: 180, child: visual),
            ],
          );
        }

        return Row(
          children: [
            Expanded(flex: 6, child: textCol),
            const SizedBox(width: 28),
            Expanded(flex: 5, child: visual),
          ],
        );
      },
    );
  }

  Widget _visualCardShell(ColorScheme cs, Widget child) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            const Color(0xFF0F172A),
            const Color(0xFF132238),
          ],
        ),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: const Color(0xFF00D2B8).withValues(alpha: 0.35),
        ),
      ),
      child: Center(child: FittedBox(fit: BoxFit.scaleDown, child: child)),
    );
  }

  Widget _visualWelcomeBridge(ColorScheme cs) {
    return _visualCardShell(
      cs,
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _mockupBox(Icons.laptop_windows_rounded, 'Windows 11', const Color(0xFF38BDF8)),
          const SizedBox(width: 16),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.lock_rounded, color: Color(0xFF00D2B8), size: 22),
              const SizedBox(height: 4),
              Container(
                width: 64,
                height: 3,
                decoration: BoxDecoration(
                  color: const Color(0xFF00D2B8),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'AES-256',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF00D2B8),
                ),
              ),
            ],
          ),
          const SizedBox(width: 16),
          _mockupBox(Icons.smartphone_rounded, 'Android', const Color(0xFF22C55E)),
        ],
      ),
    );
  }

  Widget _visualUnlockAndCinema(ColorScheme cs) {
    return _visualCardShell(
      cs,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 250,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFF00D2B8).withValues(alpha: 0.45)),
            ),
            child: const Row(
              children: [
                Icon(Icons.fingerprint_rounded, color: Color(0xFF00D2B8), size: 34),
                SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Biometric Unlock', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13)),
                      Text('Verified • Unlocking PC', style: TextStyle(color: Color(0xFF22C55E), fontSize: 11)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Container(
            width: 250,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white12),
            ),
            child: const Row(
              children: [
                Icon(Icons.movie_rounded, color: Color(0xFFF59E0B), size: 30),
                SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('VLC 4K HDR Cinema', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13)),
                      Text('Laptop Screen OFF • Audio on Phone', style: TextStyle(color: Colors.white70, fontSize: 11)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _visualCallsAndNotifs(ColorScheme cs) {
    return _visualCardShell(
      cs,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 260,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFF22C55E).withValues(alpha: 0.5)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.ring_volume_rounded, color: Color(0xFF22C55E), size: 18),
                    SizedBox(width: 8),
                    Text('Incoming Call • BT Headset', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12.5)),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    _miniTag('Answer', const Color(0xFF16A34A)),
                    const SizedBox(width: 6),
                    _miniTag('Decline', const Color(0xFFDC2626)),
                    const SizedBox(width: 6),
                    _miniTag('Ignore', const Color(0xFF475569)),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Container(
            width: 260,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFFF59E0B).withValues(alpha: 0.45)),
            ),
            child: const Row(
              children: [
                Icon(Icons.key_rounded, color: Color(0xFFF59E0B), size: 22),
                SizedBox(width: 10),
                Text('OTP 482910 • Auto-copied to PC', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _visualTurboAndWebcam(ColorScheme cs) {
    return _visualCardShell(
      cs,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _mockupWide(Icons.bolt_rounded, 'Dual-Channel Turbo Transfer', 'Wi-Fi + USB • Full Speed', const Color(0xFF00D2B8)),
          const SizedBox(height: 10),
          _mockupWide(Icons.videocam_rounded, 'All Connect Phone Camera', 'Windows 11 Virtual Camera', const Color(0xFF38BDF8)),
          const SizedBox(height: 10),
          _mockupWide(Icons.cloud_done_rounded, 'Global Cloud Tunnel', 'Access securely anywhere on 5G', const Color(0xFFA78BFA)),
        ],
      ),
    );
  }

  Widget _mockupBox(IconData icon, String label, Color color) {
    return Container(
      width: 100,
      padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Column(
        children: [
          Icon(icon, color: color, size: 34),
          const SizedBox(height: 8),
          Text(label, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  Widget _mockupWide(IconData icon, String title, String sub, Color color) {
    return Container(
      width: 260,
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700)),
                Text(sub, style: const TextStyle(color: Colors.white60, fontSize: 10.5)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _miniTag(String text, Color bg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(8)),
      child: Text(text, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700)),
    );
  }

  Widget _buildSlide5SystemSetup(ColorScheme cs) {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFF00D2B8).withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Text(
              'OPTIONAL 1-CLICK PREP',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.9,
                color: Color(0xFF00D2B8),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Quick Windows 11 System Readiness',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              color: _obsidianTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Configure Windows Firewall ports, Task Scheduler Auto-Start, Biometric Unlock Service, and Global Cloud in one click — or skip and configure anytime inside Settings.',
            style: TextStyle(fontSize: 13, color: _obsidianTheme.textSecondary),
          ),
          const SizedBox(height: 18),
          if (_loadingSys)
            const LinearProgressIndicator(minHeight: 3)
          else
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                _diagChip('Firewall (8765/8766/8768/8769)', _sysStatus['firewall'] == true),
                _diagChip('Auto-Start Task', _sysStatus['autostart'] == true),
                _diagChip('Biometric Unlock Service', _sysStatus['unlock_service'] == true),
                _diagChip('Credential Provider', _sysStatus['credential_provider'] == true),
                _diagChip('Win11 Sign-In Ready', _sysStatus['windows_hello_ready'] != false),
                _diagChip('Global Cloud (cloudflared)', _sysStatus['cloudflared'] == true),
              ],
            ),
          const SizedBox(height: 20),
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF00D2B8),
                  foregroundColor: const Color(0xFF061311),
                ),
                onPressed: _runningSetup ? null : _runOneClickSetup,
                icon: const Icon(Icons.admin_panel_settings_rounded, size: 18),
                label: Text(
                  _runningSetup ? 'Running Setup...' : 'Run 1-Click Admin Setup',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              OutlinedButton.icon(
                onPressed: _loadSystemStatus,
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: const Text('Refresh Status'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            'Tip: You can also save your Windows login password for Fingerprint Boot/Lock Unlock in Settings → Security & System Setup.',
            style: TextStyle(fontSize: 12, color: _obsidianTheme.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _diagChip(String label, bool ok) {
    final color = ok ? const Color(0xFF22C55E) : const Color(0xFFF59E0B);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            ok ? Icons.check_circle_rounded : Icons.schedule_rounded,
            size: 15,
            color: color,
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSlide6Developer(ColorScheme cs) {
    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Container(
            padding: const EdgeInsets.all(26),
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: const Color(0xFF00D2B8).withValues(alpha: 0.35),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFF00D2B8).withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    'DEVELOPER DETAILS',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.0,
                      color: Color(0xFF00D2B8),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: Image.asset(
                    'assets/logo.png',
                    width: 68,
                    height: 68,
                    fit: BoxFit.contain,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Akshay K',
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    color: _obsidianTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Developer & Creator — Across',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF00D2B8),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'All Connect was crafted to give your Android phone and Windows 11 PC true cross-device freedom — built with end-to-end encryption, local-first speed, and zero cloud lock-in.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    color: _obsidianTheme.textSecondary,
                    height: 1.48,
                  ),
                ),
                const SizedBox(height: 20),
                const WindowsSocialLinksRow(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSlide7LiveQr(ColorScheme cs) {
    if (_celebratingConnect || widget.phoneConnected) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircleAvatar(
              radius: 36,
              backgroundColor: Color(0x2222C55E),
              child: Icon(
                Icons.check_circle_rounded,
                color: Color(0xFF22C55E),
                size: 46,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Wi-Fi Paired!',
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w800,
                color: _obsidianTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '${widget.connectedPhoneName} connected. Advancing to Bluetooth setup...',
              style: TextStyle(fontSize: 13.5, color: _obsidianTheme.textSecondary),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 760;
        final qrCard = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedBuilder(
              animation: _ambientCtrl,
              builder: (context, child) {
                final glowAlpha = 0.20 + (_ambientCtrl.value * 0.18);
                return Container(
                  width: 232,
                  height: 232,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(
                      color: const Color(0xFF00D2B8).withValues(alpha: 0.5),
                      width: 1.5,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF00D2B8)
                            .withValues(alpha: glowAlpha),
                        blurRadius: 28,
                        spreadRadius: 3,
                      ),
                    ],
                  ),
                  child: child,
                );
              },
              child: _qrBytes != null
                  ? Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.memory(_qrBytes!, fit: BoxFit.contain),
                        AnimatedBuilder(
                          animation: _ambientCtrl,
                          builder: (context, _) {
                            return Align(
                              alignment: Alignment(
                                0,
                                (_ambientCtrl.value * 2) - 1,
                              ),
                              child: IgnorePointer(
                                child: Container(
                                  height: 2.5,
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: [
                                        Colors.transparent,
                                        const Color(0xFF00D2B8)
                                            .withValues(alpha: 0.55),
                                        Colors.transparent,
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    )
                  : (_loadingQr
                      ? const Center(child: CircularProgressIndicator())
                      : Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(
                              Icons.qr_code_2_rounded,
                              color: Color(0xFF64748B),
                              size: 36,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _qrError.isNotEmpty
                                  ? _qrError
                                  : 'Waiting for background engine...',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: Color(0xFF334155),
                              ),
                            ),
                            const SizedBox(height: 10),
                            FilledButton.icon(
                              onPressed: _loadQrSession,
                              icon: const Icon(Icons.refresh_rounded, size: 15),
                              label: const Text('Retry QR'),
                            ),
                          ],
                        )),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: 224,
              child: Column(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: (_secondsLeft / 60.0).clamp(0.0, 1.0),
                      minHeight: 5,
                      color: _secondsLeft <= 10
                          ? const Color(0xFFF59E0B)
                          : const Color(0xFF00D2B8),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        'QR code refreshes in ${_secondsLeft}s',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: _secondsLeft <= 10
                              ? const Color(0xFFF59E0B)
                              : cs.primary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton(
                        tooltip: 'Refresh QR',
                        visualDensity: VisualDensity.compact,
                        onPressed: _loadingQr
                            ? null
                            : () => _loadQrSession(forceRefresh: true),
                        icon: const Icon(Icons.refresh_rounded, size: 17),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );

        final detailsPanel = SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Scan QR with All Connect Mobile',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: _obsidianTheme.textPrimary,
                ),
              ),
              const SizedBox(height: 12),
              _stepRow('1', 'Make sure your Android phone and laptop are on the same Wi-Fi / Hotspot.', cs),
              _stepRow('2', 'Open the All Connect app on your Android phone.', cs),
              _stepRow('3', 'Tap Scan QR Code and point your camera at this QR code.', cs),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: cs.outlineVariant.withValues(alpha: 0.45),
                  ),
                ),
                child: Column(
                  children: [
                    _connDetailRow('PC Name', widget.pcName, cs),
                    const Divider(height: 14),
                    _connDetailRow('Local Wi-Fi', 'ws://${widget.localIp}:8765', cs),
                    const Divider(height: 14),
                    _connDetailRow(
                      'Global Cloud Tunnel',
                      widget.globalReady ? 'Ready' : 'Starting / Optional',
                      cs,
                    ),
                    const Divider(height: 14),
                    _connDetailRow(
                      'Bluetooth',
                      widget.bluetoothReady ? 'Adapter Ready' : 'Not Detected / Off',
                      cs,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );

        if (narrow) {
          return SingleChildScrollView(
            child: Column(
              children: [
                qrCard,
                const SizedBox(height: 16),
                detailsPanel,
              ],
            ),
          );
        }

        return Row(
          children: [
            Expanded(flex: 5, child: Center(child: qrCard)),
            const SizedBox(width: 24),
            Expanded(flex: 6, child: detailsPanel),
          ],
        );
      },
    );
  }

  Widget _stepRow(String num, String text, ColorScheme cs) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 11,
            backgroundColor: const Color(0xFF00D2B8).withValues(alpha: 0.16),
            child: Text(
              num,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: Color(0xFF00D2B8),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 13, color: _obsidianTheme.textPrimary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _connDetailRow(String k, String v, ColorScheme cs) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(k, style: TextStyle(fontSize: 12, color: _obsidianTheme.textSecondary)),
        Text(
          v,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: _obsidianTheme.textPrimary,
          ),
        ),
      ],
    );
  }

  Widget _buildSlide8Bluetooth(ColorScheme cs) {
    final gt = _obsidianTheme;
    final bothReady = widget.phoneConnected && widget.btConnected;
    if (_celebratingBtComplete || bothReady) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircleAvatar(
              radius: 38,
              backgroundColor: Color(0x2222C55E),
              child: Icon(
                Icons.bluetooth_connected_rounded,
                color: Color(0xFF22C55E),
                size: 44,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Wi-Fi & Bluetooth Connected!',
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w800,
                color: _obsidianTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '${widget.connectedPhoneName} is fully linked. Opening All Connect Dashboard...',
              style: TextStyle(fontSize: 13.5, color: _obsidianTheme.textSecondary),
            ),
          ],
        ),
      );
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 660),
        child: SingleChildScrollView(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: const Color(0xFF38BDF8).withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: const Color(0xFF38BDF8).withValues(alpha: 0.45),
                  ),
                ),
                child: const Icon(
                  Icons.bluetooth_searching_rounded,
                  size: 36,
                  color: Color(0xFF38BDF8),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Connect Bluetooth (Final Step)',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: _obsidianTheme.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Bluetooth pairing is required for instant calls, headset audio routing, and automatic reconnection whenever both devices are nearby.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: _obsidianTheme.textSecondary,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 20),
              GlassContainer(
                theme: gt,
                borderRadius: 16,
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    _connDetailRow(
                      'Laptop Bluetooth',
                      widget.pcBtName.isNotEmpty
                          ? '${widget.pcBtName} (${widget.pcBtMac.isNotEmpty ? widget.pcBtMac : "Ready"})'
                          : (widget.pcBtMac.isNotEmpty ? widget.pcBtMac : 'Turn ON PC Bluetooth'),
                      cs,
                    ),
                    const Divider(height: 16),
                    _connDetailRow(
                      'Phone Bluetooth',
                      widget.phoneBtName.isNotEmpty
                          ? '${widget.phoneBtName} (${widget.phoneBtMac.isNotEmpty ? widget.phoneBtMac : "Paired"})'
                          : widget.connectedPhoneName,
                      cs,
                    ),
                    const Divider(height: 16),
                    _connDetailRow(
                      'Bluetooth Link Status',
                      widget.btConnected ? 'Connected' : 'Waiting for pairing/connection...',
                      cs,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  AnimatedGlassButton(
                    theme: gt,
                    primary: true,
                    onPressed: _retryingBt ? null : _triggerBtConnect,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.bluetooth_connected_rounded, size: 17),
                        const SizedBox(width: 8),
                        Text(
                          _retryingBt
                              ? 'Connecting Bluetooth...'
                              : 'Retry Bluetooth Connect',
                        ),
                      ],
                    ),
                  ),
                  AnimatedGlassButton(
                    theme: gt,
                    onPressed: _openWindowsBluetoothSettings,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.settings_bluetooth_rounded, size: 17),
                        SizedBox(width: 8),
                        Text('Open Windows Bluetooth Settings'),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                'Confirm any Bluetooth Pair prompt on your phone and Windows notification.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11.5, color: _obsidianTheme.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
