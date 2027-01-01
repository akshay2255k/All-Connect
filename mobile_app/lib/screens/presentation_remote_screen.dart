import 'dart:async';

import 'package:flutter/material.dart';

import '../services/connection_service.dart';
import '../theme/mobile_glass_theme.dart';

class PresentationRemoteScreen extends StatefulWidget {
  final ConnectionService connection;

  const PresentationRemoteScreen({super.key, required this.connection});

  @override
  State<PresentationRemoteScreen> createState() =>
      _PresentationRemoteScreenState();
}

class _PresentationRemoteScreenState extends State<PresentationRemoteScreen>
    with WidgetsBindingObserver {
  StreamSubscription<String>? _keySub;
  Timer? _clockTimer;
  final Set<int> _laserPointers = <int>{};
  int _elapsedSec = 0;
  bool _timerRunning = false;
  bool _laserHeld = false;
  bool _touchAimMode = false;
  int _slideClicks = 0;
  String _lastActionLabel = 'Ready — Volume Up/Down also controls slides';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncPointerModeFromCapabilities();
    widget.connection.addListener(_syncPointerModeFromCapabilities);
    unawaited(widget.connection.setPresentationMode(active: true, laser: false));
    _keySub = widget.connection.presentationKeyStream.listen((dir) {
      if (!mounted) return;
      setState(() {
        if (widget.connection.isOnline) {
          _slideClicks += dir == 'next' ? 1 : -1;
        }
        _lastActionLabel =
            dir == 'next' ? 'Volume Down -> Next Slide' : 'Volume Up -> Prev Slide';
      });
    });
  }

  void _syncPointerModeFromCapabilities() {
    final caps = widget.connection.deviceCapabilities;
    if (caps.isNotEmpty &&
        caps['has_gyroscope'] == false &&
        caps['has_rotation_vector'] == false &&
        !_touchAimMode) {
      if (mounted) {
        setState(() {
          _touchAimMode = true;
          _lastActionLabel = 'No Gyroscope detected — Touch Pointer Mode active';
        });
      } else {
        _touchAimMode = true;
        _lastActionLabel = 'No Gyroscope detected — Touch Pointer Mode active';
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _laserPointers.clear();
      _setLaserHeld(false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.connection.removeListener(_syncPointerModeFromCapabilities);
    _keySub?.cancel();
    _clockTimer?.cancel();
    _laserPointers.clear();
    unawaited(widget.connection.sendPresentationCmd('laser_hide'));
    unawaited(widget.connection.setPresentationMode(active: false, laser: false));
    super.dispose();
  }

  void _toggleTimer() {
    if (_timerRunning) {
      _clockTimer?.cancel();
      setState(() => _timerRunning = false);
    } else {
      _clockTimer?.cancel();
      _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => _elapsedSec++);
      });
      setState(() => _timerRunning = true);
    }
  }

  void _resetTimer() {
    _clockTimer?.cancel();
    setState(() {
      _timerRunning = false;
      _elapsedSec = 0;
    });
  }

  String _formatDuration(int totalSec) {
    final mins = (totalSec ~/ 60).toString().padLeft(2, '0');
    final secs = (totalSec % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  Future<void> _sendCmd(String cmd, String label) async {
    setState(() {
      if (widget.connection.isOnline) {
        if (cmd == 'next') _slideClicks++;
        if (cmd == 'prev') _slideClicks--;
      }
      _lastActionLabel = label;
    });
    await widget.connection.sendPresentationCmd(cmd);
  }

  void _togglePointerMode() {
    if (_laserHeld) {
      _setLaserHeld(false);
    }
    setState(() {
      _touchAimMode = !_touchAimMode;
      _lastActionLabel = _touchAimMode
          ? 'Touch Aim Mode — hold & slide finger to aim laser'
          : 'Air Remote Mode — hold & wave phone to aim laser';
    });
  }

  void _setLaserHeld(bool held) {
    if (_laserHeld == held) return;
    setState(() {
      _laserHeld = held;
      _lastActionLabel = held
          ? (_touchAimMode
              ? 'Touch Aim LIVE — slide finger to aim'
              : 'Air Remote LIVE — move phone to point')
          : 'Air Pointer hidden';
    });
    if (held) {
      final useSensor = !_touchAimMode;
      unawaited(
        widget.connection
            .setPresentationMode(
              active: true,
              laser: true,
              recenter: true,
              useSensor: useSensor,
            )
            .then((sensorMode) {
          if (!mounted || !_laserHeld) return;
          final label = switch (sensorMode) {
            'touch' => 'Touch Aim LIVE — slide finger on pad to aim',
            'gyro' => 'Air Remote LIVE (3D Gyro) — wave phone to point',
            'rotvec' => 'Air Remote LIVE (Motion) — wave phone to point',
            'accel' => 'Air Remote LIVE (Tilt) — tilt phone to point',
            _ => 'No motion sensor detected — switch to Touch Aim at top',
          };
          setState(() => _lastActionLabel = label);
        }),
      );
    } else {
      unawaited(
        widget.connection.setPresentationMode(
          active: true,
          laser: false,
          useSensor: false,
        ),
      );
      unawaited(widget.connection.sendPresentationCmd('laser_hide'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return LiquidGlassScaffold(
      appBar: LiquidGlassAppBar(
        title: 'Presentation Remote',
        actions: [
          if (widget.connection.isPhoneFeatureVisible('gyro_air_pointer'))
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: _togglePointerMode,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: _touchAimMode
                      ? const Color(0xFF00D2B8).withValues(alpha: 0.16)
                      : const Color(0xFFEF4444).withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: _touchAimMode
                        ? const Color(0xFF00D2B8).withValues(alpha: 0.6)
                        : const Color(0xFFEF4444).withValues(alpha: 0.6),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _touchAimMode
                          ? Icons.touch_app_rounded
                          : Icons.screen_rotation_alt_rounded,
                      size: 15,
                      color: _touchAimMode
                          ? const Color(0xFF00D2B8)
                          : const Color(0xFFFCA5A5),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _touchAimMode ? 'Touch Aim' : 'Air Remote',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: _touchAimMode
                            ? const Color(0xFF00D2B8)
                            : const Color(0xFFFCA5A5),
                      ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Timer & quick deck buttons
              LiquidGlassCard(
                padding: const EdgeInsets.all(14),
                borderRadius: 18,
                child: Column(
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: p.glassFillStrong,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: p.glassBorder),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.timer_rounded,
                                size: 18,
                                color: _timerRunning ? p.primary : p.textSecondary,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                _formatDuration(_elapsedSec),
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w800,
                                  color: p.textPrimary,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        IconButton.filledTonal(
                          onPressed: _toggleTimer,
                          icon: Icon(
                            _timerRunning
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                          ),
                        ),
                        const SizedBox(width: 6),
                        IconButton.outlined(
                          onPressed: _resetTimer,
                          icon: const Icon(Icons.restart_alt_rounded),
                        ),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF00D2B8).withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            'Offset $_slideClicks',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF00D2B8),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => _sendCmd('start', 'Started Slideshow (F5)'),
                            icon: const Icon(Icons.slideshow_rounded, size: 18),
                            label: const Text('Start (F5)'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => _sendCmd('black', 'Toggled Black Screen (B)'),
                            icon: const Icon(Icons.contrast_rounded, size: 18),
                            label: const Text('Black (B)'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => _sendCmd('end', 'Ended Slideshow (Esc)'),
                            icon: const Icon(Icons.stop_circle_outlined, size: 18),
                            label: const Text('Esc'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // Main Next / Previous slide controls
              Expanded(
                flex: 3,
                child: Row(
                  children: [
                    Expanded(
                      child: Material(
                        color: p.glassFill,
                        borderRadius: BorderRadius.circular(24),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(24),
                          onTap: () => _sendCmd('prev', 'Previous Slide'),
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(24),
                              border: Border.all(color: p.glassBorder),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.arrow_back_ios_new_rounded, size: 38, color: p.textPrimary),
                                const SizedBox(height: 10),
                                Text(
                                  'PREVIOUS',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 1.0,
                                    color: p.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Vol Up',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: p.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      flex: 2,
                      child: Material(
                        color: const Color(0xFF00D2B8).withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(24),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(24),
                          onTap: () => _sendCmd('next', 'Next Slide'),
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(24),
                              border: Border.all(
                                color: const Color(0xFF00D2B8).withValues(alpha: 0.5),
                                width: 1.4,
                              ),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(
                                  Icons.arrow_forward_ios_rounded,
                                  size: 46,
                                  color: Color(0xFF00D2B8),
                                ),
                                const SizedBox(height: 12),
                                const Text(
                                  'NEXT SLIDE',
                                  style: TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 1.1,
                                    color: Color(0xFF00D2B8),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Or press Volume Down',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: p.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // Hold-to-point Dual-Mode Laser pad (Air Remote / Touch Aim)
              Expanded(
                flex: 2,
                child: LayoutBuilder(
                  builder: (context, constraints) => Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (e) {
                      _laserPointers.add(e.pointer);
                      _setLaserHeld(true);
                    },
                    onPointerMove: (details) {
                      if (!_laserHeld || !_touchAimMode) return;
                      final w = constraints.maxWidth > 0 ? constraints.maxWidth : 300.0;
                      final h = constraints.maxHeight > 0 ? constraints.maxHeight : 180.0;
                      final dx = details.delta.dx / w * 1.65;
                      final dy = details.delta.dy / h * 1.65;
                      if (dx.abs() > 0.0005 || dy.abs() > 0.0005) {
                        unawaited(widget.connection.nudgePresentationLaser(dx, dy));
                      }
                    },
                    onPointerUp: (e) {
                      _laserPointers.remove(e.pointer);
                      if (_laserPointers.isEmpty) _setLaserHeld(false);
                    },
                    onPointerCancel: (e) {
                      _laserPointers.remove(e.pointer);
                      if (_laserPointers.isEmpty) _setLaserHeld(false);
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      decoration: BoxDecoration(
                        color: _laserHeld
                            ? const Color(0xFFEF4444).withValues(alpha: 0.22)
                            : p.glassFill,
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                          color: _laserHeld
                              ? const Color(0xFFEF4444)
                              : p.glassBorder,
                          width: _laserHeld ? 1.8 : 1.0,
                        ),
                      ),
                      child: Stack(
                        children: [
                          if (_laserHeld)
                            ValueListenableBuilder<Offset>(
                              valueListenable:
                                  widget.connection.presentationLaserNotifier,
                              builder: (_, pos, _) => Align(
                                alignment: Alignment(
                                  (pos.dx * 2.0 - 1.0).clamp(-0.92, 0.92),
                                  (pos.dy * 2.0 - 1.0).clamp(-0.88, 0.88),
                                ),
                                child: Container(
                                  width: 16,
                                  height: 16,
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFEF4444),
                                    shape: BoxShape.circle,
                                    boxShadow: [
                                      BoxShadow(
                                        color: const Color(0xFFEF4444)
                                            .withValues(alpha: 0.75),
                                        blurRadius: 14,
                                        spreadRadius: 4,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  _touchAimMode
                                      ? Icons.touch_app_rounded
                                      : Icons.flare_rounded,
                                  size: 38,
                                  color: _laserHeld
                                      ? const Color(0xFFEF4444)
                                      : const Color(0xFFF87171),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  _laserHeld
                                      ? (_touchAimMode
                                          ? 'TOUCH POINTER ACTIVE'
                                          : 'AIR REMOTE ACTIVE')
                                      : (_touchAimMode
                                          ? 'HOLD & SLIDE TO POINT'
                                          : 'HOLD FOR AIR POINTER'),
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.8,
                                    color: _laserHeld
                                        ? const Color(0xFFEF4444)
                                        : p.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _touchAimMode
                                      ? 'Drag finger anywhere inside pad to aim laser'
                                      : (_laserHeld
                                          ? 'Move phone like a real laser remote'
                                          : 'Hold anywhere and wave phone at your screen'),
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
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                _lastActionLabel,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: p.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
