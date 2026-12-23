import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/connection_service.dart';
import '../theme/mobile_glass_theme.dart';
import 'additional_features_screen.dart';

Future<void> showClipboardSheet(
  BuildContext context,
  ConnectionService connection,
) {
  return showLiquidGlassBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => _ClipboardSheetContent(connection: connection),
  );
}

class _ClipboardSheetContent extends StatelessWidget {
  final ConnectionService connection;

  const _ClipboardSheetContent({required this.connection});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: connection,
      builder: (context, _) {
        final isEnabled = connection.toggles['clipboard_sync'] == true;
        final syncedText = connection.pcClipboardText;
        final syncedImage = connection.pcClipboardImageBytes;
        final direction = connection.lastSyncDirection;

        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  const Icon(
                    Icons.content_paste_rounded,
                    color: Color(0xFF00D2B8),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Auto Clipboard Sync',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  Switch(
                    value: isEnabled,
                    onChanged: connection.isOnline
                        ? (val) =>
                            connection.setFeatureToggle('clipboard_sync', val)
                        : null,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: (isEnabled
                          ? const Color(0xFF00D2B8)
                          : const Color(0xFFF59E0B))
                      .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: (isEnabled
                            ? const Color(0xFF00D2B8)
                            : const Color(0xFFF59E0B))
                        .withValues(alpha: 0.35),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      isEnabled
                          ? Icons.sync_rounded
                          : Icons.sync_disabled_rounded,
                      color: isEnabled
                          ? const Color(0xFF00D2B8)
                          : const Color(0xFFF59E0B),
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        isEnabled
                            ? 'Live 2-way text & image sync is active. Copy text or screenshots on PC/phone to paste across devices instantly.'
                            : 'Auto Clipboard Sync is currently OFF. Turn it ON above to sync automatically.',
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: Colors.white70,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'LAST SYNCED CLIPBOARD',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.0,
                      color: Colors.white54,
                    ),
                  ),
                  if (direction.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        direction,
                        style: const TextStyle(
                          fontSize: 10.5,
                          color: Color(0xFF00D2B8),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (syncedImage != null && direction.contains('Image')) ...[
                Container(
                  width: double.infinity,
                  height: 150,
                  decoration: BoxDecoration(
                    color: const Color(0xFF0B101B),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.08),
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(13),
                    child: Image.memory(
                      syncedImage,
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
              ] else
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0B101B),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.08),
                    ),
                  ),
                  child: Text(
                    syncedText.isNotEmpty
                        ? syncedText
                        : 'Nothing synced yet. Copy any text or image on your PC or phone.',
                    maxLines: 5,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: syncedText.isNotEmpty
                          ? Colors.white.withValues(alpha: 0.88)
                          : Colors.white38,
                    ),
                  ),
                ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: isEnabled
                          ? () => connection.syncPhoneClipboardNow(force: true)
                          : null,
                      icon: const Icon(Icons.upload_rounded, size: 17),
                      label: const Text('Sync Phone Now'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed:
                          isEnabled ? connection.pullClipboardFromPc : null,
                      icon: const Icon(Icons.download_rounded, size: 17),
                      label: const Text('Pull PC Now'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

Future<void> showMediaSheet(
  BuildContext context,
  ConnectionService connection,
) {
  return showLiquidGlassBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) {
      final p = MobileGlassPalette.of(ctx);
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: p.textSecondary.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Icon(
                  Icons.play_circle_outline_rounded,
                  color: p.primary,
                ),
                const SizedBox(width: 10),
                const Text(
                  'Media & Volume Control',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 22),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _MediaRoundButton(
                  icon: Icons.skip_previous_rounded,
                  label: 'Previous',
                  onTap: () => connection.sendMediaCommand('prev'),
                ),
                _MediaRoundButton(
                  icon: Icons.play_arrow_rounded,
                  label: 'Play / Pause',
                  isPrimary: true,
                  onTap: () => connection.sendMediaCommand('play_pause'),
                ),
                _MediaRoundButton(
                  icon: Icons.skip_next_rounded,
                  label: 'Next',
                  onTap: () => connection.sendMediaCommand('next'),
                ),
              ],
            ),
            const SizedBox(height: 22),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFF0B101B),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.08),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: _VolumeTileButton(
                      icon: Icons.volume_off_rounded,
                      label: 'Mute',
                      onTap: () => connection.sendMediaCommand('mute'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _VolumeTileButton(
                      icon: Icons.volume_down_rounded,
                      label: 'Vol -',
                      onTap: () => connection.sendMediaCommand('vol_down'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _VolumeTileButton(
                      icon: Icons.volume_up_rounded,
                      label: 'Vol +',
                      onTap: () => connection.sendMediaCommand('vol_up'),
                    ),
                  ),
                ],
              ),
            ),
            ValueListenableBuilder<int>(
              valueListenable: MobilePackStore.packStoreTick,
              builder: (_, _, _) => const _PhoneSelfBoostSlot(),
            ),
          ],
        ),
      );
    },
  );
}

class _PhoneSelfBoostSlot extends StatefulWidget {
  const _PhoneSelfBoostSlot();

  @override
  State<_PhoneSelfBoostSlot> createState() => _PhoneSelfBoostSlotState();
}

class _PhoneSelfBoostSlotState extends State<_PhoneSelfBoostSlot> {
  bool _installed = false;

  @override
  void initState() {
    super.initState();
    MobilePackStore.packStoreTick.addListener(_check);
    unawaited(_check());
  }

  @override
  void dispose() {
    MobilePackStore.packStoreTick.removeListener(_check);
    super.dispose();
  }

  Future<void> _check() async {
    final ok = await MobilePackStore.isPackInstalled('volume_booster');
    if (mounted && ok != _installed) {
      setState(() => _installed = ok);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_installed) return const SizedBox.shrink();
    return const Padding(
      padding: EdgeInsets.only(top: 16),
      child: _PhoneSelfBoostCard(),
    );
  }
}

class _PhoneSelfBoostCard extends StatefulWidget {
  const _PhoneSelfBoostCard();

  @override
  State<_PhoneSelfBoostCard> createState() => _PhoneSelfBoostCardState();
}

class _PhoneSelfBoostCardState extends State<_PhoneSelfBoostCard> {
  static const MethodChannel _channel = MethodChannel('all_connect/native');
  double _boostPct = 100.0;
  bool _enabled = true;
  bool _aiClarity = true;
  bool _loading = true;
  String _status = 'Standard (100%)';
  Timer? _dragThrottleTimer;

  @override
  void dispose() {
    _dragThrottleTimer?.cancel();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadState());
  }

  Future<void> _loadState() async {
    try {
      final res = await _channel.invokeMethod<dynamic>('getVolumeBoosterState');
      if (res is Map && mounted) {
        final en = res['enabled'] != false;
        final pct = ((res['boost_percent'] as num?)?.toDouble() ?? 100.0)
            .clamp(100.0, 500.0);
        final clarity = res['ai_clarity'] != false;
        setState(() {
          _enabled = en;
          _boostPct = pct;
          _aiClarity = clarity;
          _loading = false;
          _status = en ? _labelFor(pct, clarity) : 'Boost OFF';
        });
        return;
      }
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  double _dbFor(double pct) {
    if (pct <= 100.0) return 0.0;
    return 20.0 * (math.log(pct / 100.0) / math.ln10);
  }

  String _labelFor(double pct, bool clarity) {
    if (pct <= 100.0) return 'Standard (100%)';
    final db = _dbFor(pct).toStringAsFixed(1);
    return 'Active +$db dB${clarity ? " • AI Clarity Ultra" : ""}';
  }

  Color _accentFor(double pct) {
    if (!_enabled) return const Color(0xFF94A3B8);
    if (pct <= 200.0) return const Color(0xFF00D2B8);
    if (pct <= 360.0) return const Color(0xFFF59E0B);
    return const Color(0xFFFB7185);
  }

  Future<void> _apply(double pct, bool clarity, {bool? enabled}) async {
    final nextEnabled = enabled ?? _enabled;
    final rounded = pct.round().clamp(100, 500);
    setState(() {
      _enabled = nextEnabled;
      _boostPct = rounded.toDouble();
      _aiClarity = clarity;
      _status = nextEnabled ? _labelFor(_boostPct, clarity) : 'Boost OFF';
    });
    try {
      final res = await _channel.invokeMethod<dynamic>('setVolumeBooster', {
        'enabled': nextEnabled,
        'boost_percent': rounded,
        'ai_clarity': clarity,
      });
      if (res is Map && mounted) {
        final msg = res['message']?.toString();
        if (res['ok'] == false) {
          setState(() => _status = msg ?? 'Boost failed on this device');
        } else if (msg != null && msg.isNotEmpty) {
          setState(() => _status = msg);
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'Boost error: $e');
      }
    }
  }

  void _onDragChanged(double v) {
    setState(() {
      _boostPct = v;
      _status = _labelFor(v, _aiClarity);
    });
    if (_dragThrottleTimer?.isActive ?? false) return;
    _dragThrottleTimer = Timer(const Duration(milliseconds: 90), () {
      if (mounted) {
        unawaited(_apply(_boostPct, _aiClarity));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    final accent = _accentFor(_boostPct);
    final dbText = '+${_dbFor(_boostPct).toStringAsFixed(1)} dB';

    return LiquidGlassCard(
      padding: const EdgeInsets.all(14),
      borderRadius: 16,
      borderOverride: accent.withValues(alpha: _boostPct > 100 ? 0.55 : 0.25),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.graphic_eq_rounded, color: accent, size: 19),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Self Boost',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: p.textPrimary,
                      ),
                    ),
                    Text(
                      _loading ? 'Loading audio engine...' : _status,
                      style: TextStyle(fontSize: 11, color: p.textSecondary),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: accent.withValues(alpha: 0.45)),
                ),
                child: Text(
                  _enabled ? '${_boostPct.round()}% • $dbText' : 'Boost OFF',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: accent,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Transform.scale(
                scale: 0.72,
                child: Switch.adaptive(
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  value: _enabled,
                  activeTrackColor: accent.withValues(alpha: 0.65),
                  onChanged: (val) {
                    _dragThrottleTimer?.cancel();
                    unawaited(_apply(_boostPct, _aiClarity, enabled: val));
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Opacity(
            opacity: _enabled ? 1.0 : 0.42,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: accent,
                    thumbColor: accent,
                    overlayColor: accent.withValues(alpha: 0.2),
                    inactiveTrackColor: Colors.white.withValues(alpha: 0.12),
                    trackHeight: 5,
                  ),
                  child: Slider(
                    value: _boostPct,
                    min: 100,
                    max: 500,
                    divisions: 40,
                    onChanged: _enabled ? _onDragChanged : null,
                    onChangeEnd: _enabled
                        ? (v) {
                            _dragThrottleTimer?.cancel();
                            unawaited(_apply(v, _aiClarity));
                          }
                        : null,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: const ['100%', '200%', '350%', '500%']
                        .map(
                          (t) => Text(
                            t,
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: Colors.white54,
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Icon(Icons.auto_awesome_rounded, size: 15, color: accent),
                          const SizedBox(width: 6),
                          Text(
                            'AI Clarity Ultra',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: p.textPrimary,
                            ),
                          ),
                          const Spacer(),
                          Switch.adaptive(
                            value: _aiClarity,
                            activeTrackColor: accent.withValues(alpha: 0.6),
                            onChanged: _enabled ? (v) => _apply(_boostPct, v) : null,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        minimumSize: const Size(0, 32),
                        side: BorderSide(color: Colors.white.withValues(alpha: 0.16)),
                      ),
                      onPressed: (!_enabled || _boostPct <= 100.0)
                          ? null
                          : () => _apply(100, _aiClarity),
                      child: const Text(
                        'Reset (100%)',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MediaRoundButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool isPrimary;

  const _MediaRoundButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.isPrimary = false,
  });

  @override
  Widget build(BuildContext context) {
    final size = isPrimary ? 68.0 : 54.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: isPrimary ? const Color(0xFF00D2B8) : const Color(0xFF0B101B),
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () {
              HapticFeedback.lightImpact();
              onTap();
            },
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(
                icon,
                size: isPrimary ? 34 : 26,
                color: isPrimary ? const Color(0xFF0B101B) : Colors.white,
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: const TextStyle(fontSize: 12, color: Colors.white70),
        ),
      ],
    );
  }
}

class _VolumeTileButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _VolumeTileButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return LiquidGlassCard(
      borderRadius: 14,
      enableBlur: false,
      padding: EdgeInsets.zero,
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: p.primary, size: 22),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: p.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> showPowerSheet(
  BuildContext context,
  ConnectionService connection,
) {
  final rootMessenger = ScaffoldMessenger.maybeOf(context);
  void showPowerSnack(bool ok, String message) {
    final text = message.trim().isNotEmpty
        ? message.trim()
        : (ok ? 'Command sent to laptop' : 'Laptop command failed');
    rootMessenger?.hideCurrentSnackBar();
    rootMessenger?.showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor:
            ok ? const Color(0xFF0D9488) : const Color(0xFFDC2626),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> confirmAndRun({
    required BuildContext sheetCtx,
    required void Function(void Function()) setSheetState,
    required void Function(bool ok, String msg) onFeedback,
    required String title,
    required String message,
    required String command,
  }) async {
    final confirmed = await showDialog<bool>(
      context: sheetCtx,
      builder: (dialogCtx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: const Text('Confirm'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      final (ok, msg) = await connection.sendPowerCommand(command);
      if (sheetCtx.mounted) {
        setSheetState(() => onFeedback(ok, msg));
      }
      showPowerSnack(ok, msg);
    }
  }

  return showLiquidGlassBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) {
      var busyUnlock = false;
      var busyEnroll = false;
      var statusNote = '';
      var statusOk = true;

      return ListenableBuilder(
        listenable: connection,
        builder: (ctx, _) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final isOnline = connection.isOnline;
          final hasPaired = connection.pairedPc != null;

          Future<void> runUnlock() async {
            if (busyUnlock) return;
            setSheetState(() {
              busyUnlock = true;
              statusNote = 'Connecting to Unlock Service (Port 8769)...';
              statusOk = true;
            });
            final (ok, msg) = await connection.unlockPcWithBiometrics();
            if (!ctx.mounted) return;
            setSheetState(() {
              busyUnlock = false;
              statusNote = msg;
              statusOk = ok;
            });
          }

          Future<void> runEnroll() async {
            if (busyEnroll) return;
            setSheetState(() {
              busyEnroll = true;
              statusNote = 'Confirm enrollment prompt on your PC...';
              statusOk = true;
            });
            final res = await connection.enrollBiometricUnlock();
            if (!ctx.mounted) return;
            setSheetState(() {
              busyEnroll = false;
              statusOk = res['ok'] == true;
              statusNote = (res['message'] ?? 'Done').toString();
            });
          }

          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                const SizedBox(height: 16),
                const Row(
                  children: [
                    Icon(Icons.power_settings_new_rounded, color: Color(0xFF00D2B8)),
                    SizedBox(width: 10),
                    Text(
                      'Power & Lock Control',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF00D2B8),
                      foregroundColor: const Color(0xFF0B101B),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    onPressed: hasPaired && !busyUnlock ? runUnlock : null,
                    icon: busyUnlock
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Color(0xFF0B101B),
                            ),
                          )
                        : const Icon(Icons.fingerprint_rounded, size: 22),
                    label: Text(
                      busyUnlock
                          ? 'Authenticating...'
                          : 'Unlock Laptop (Fingerprint)',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
                if (!connection.unlockEnrolled) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: isOnline && !busyEnroll ? runEnroll : null,
                      icon: const Icon(Icons.verified_user_rounded, size: 17),
                      label: Text(
                        busyEnroll
                            ? 'Waiting for PC approval...'
                            : 'Enroll Phone for Boot/Lock Unlock',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ),
                ],
                if (statusNote.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(
                      color: (statusOk
                              ? const Color(0xFF00D2B8)
                              : const Color(0xFFEF4444))
                          .withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: (statusOk
                                ? const Color(0xFF00D2B8)
                                : const Color(0xFFEF4444))
                            .withValues(alpha: 0.4),
                      ),
                    ),
                    child: Text(
                      statusNote,
                      style: TextStyle(
                        fontSize: 12,
                        color: statusOk ? const Color(0xFF00D2B8) : const Color(0xFFFCA5A5),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                Builder(
                  builder: (_) {
                    final canUnlockNow =
                        connection.pcLocked || connection.bootUnlockReady;
                    final canTapLockOrUnlock =
                        isOnline || connection.bootUnlockReady;
                    return GridView.count(
                      crossAxisCount: 2,
                      crossAxisSpacing: 12,
                      mainAxisSpacing: 12,
                      childAspectRatio: 1.9,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      children: [
                        IgnorePointer(
                          ignoring: !canTapLockOrUnlock,
                          child: Opacity(
                            opacity: canTapLockOrUnlock ? 1.0 : 0.42,
                            child: _PowerActionTile(
                              icon: canUnlockNow
                                  ? Icons.lock_open_rounded
                                  : Icons.lock_rounded,
                              label:
                                  canUnlockNow ? 'Unlock Screen' : 'Lock Screen',
                              accent: const Color(0xFF00D2B8),
                              onTap: () async {
                                Navigator.of(ctx).pop();
                                final (ok, msg) = canUnlockNow
                                    ? await connection.unlockPcWithBiometrics()
                                    : await connection.sendPowerCommand('lock');
                                showPowerSnack(ok, msg);
                              },
                            ),
                          ),
                        ),
                        IgnorePointer(
                          ignoring: !isOnline,
                          child: Opacity(
                            opacity: isOnline ? 1.0 : 0.42,
                            child: _PowerActionTile(
                              icon: Icons.bedtime_rounded,
                              label: 'Sleep',
                              accent: const Color(0xFF3B82F6),
                              onTap: () => confirmAndRun(
                                sheetCtx: ctx,
                                setSheetState: setSheetState,
                                onFeedback: (ok, msg) {
                                  statusOk = ok;
                                  statusNote = msg;
                                },
                                title: 'Put Laptop to Sleep?',
                                message:
                                    'Your laptop will enter sleep mode immediately.',
                                command: 'sleep',
                              ),
                            ),
                          ),
                        ),
                        IgnorePointer(
                          ignoring: !isOnline,
                          child: Opacity(
                            opacity: isOnline ? 1.0 : 0.42,
                            child: _PowerActionTile(
                              icon: Icons.restart_alt_rounded,
                              label: 'Restart',
                              accent: const Color(0xFFF59E0B),
                              onTap: () => confirmAndRun(
                                sheetCtx: ctx,
                                setSheetState: setSheetState,
                                onFeedback: (ok, msg) {
                                  statusOk = ok;
                                  statusNote = msg;
                                },
                                title: 'Restart Laptop?',
                                message: 'Your laptop will restart in 5 seconds.',
                                command: 'restart',
                              ),
                            ),
                          ),
                        ),
                        IgnorePointer(
                          ignoring: !isOnline,
                          child: Opacity(
                            opacity: isOnline ? 1.0 : 0.42,
                            child: _PowerActionTile(
                              icon: Icons.power_settings_new_rounded,
                              label: 'Shut Down',
                              accent: const Color(0xFFEF4444),
                              onTap: () => confirmAndRun(
                                sheetCtx: ctx,
                                setSheetState: setSheetState,
                                onFeedback: (ok, msg) {
                                  statusOk = ok;
                                  statusNote = msg;
                                },
                                title: 'Shut Down Laptop?',
                                message:
                                    'Your laptop will shut down in 5 seconds.',
                                command: 'shutdown',
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: isOnline
                        ? () async {
                            final (ok, msg) = await connection.sendPowerCommand(
                              'cancel_shutdown',
                            );
                            if (ctx.mounted) {
                              setSheetState(() {
                                statusOk = ok;
                                statusNote = msg;
                              });
                            }
                            showPowerSnack(ok, msg);
                          }
                        : null,
                    icon: const Icon(Icons.undo_rounded, size: 18),
                    label: const Text('Cancel Scheduled Restart / Shutdown'),
                  ),
                ),
              ],
            ),
          );
        },
        ),
      );
    },
  );
}

class _PowerActionTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color accent;
  final VoidCallback onTap;

  const _PowerActionTile({
    required this.icon,
    required this.label,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF0B101B),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: accent.withValues(alpha: 0.3),
            ),
          ),
          child: Row(
            children: [
              Icon(icon, color: accent, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}