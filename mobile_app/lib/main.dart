import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:media_kit/media_kit.dart';

import 'dynamic_packs/dynamic_slot_host.dart';
import 'screens/control_sheets.dart';
import 'screens/file_transfer_screen.dart';
import 'screens/first_time_connect_screen.dart';
import 'screens/macro_deck_screen.dart';
import 'screens/pc_file_browser_screen.dart';
import 'screens/pc_screen_viewer_screen.dart';
import 'screens/photo_ocr_screen.dart';
import 'screens/presentation_remote_screen.dart';
import 'screens/qr_scanner_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/touchpad_screen.dart';
import 'services/connection_service.dart';
import 'services/mobile_pack_store.dart';
import 'services/security_service.dart';
import 'theme/mobile_glass_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Headless-first boot: register MethodChannel + reconnect BEFORE runApp() so
  // KeepAliveService / BootReceiver restarts without an Activity stay connected!
  unawaited(ConnectionService.instance.init());
  try {
    MediaKit.ensureInitialized();
  } catch (_) {}
  unawaited(
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
    ]).catchError((_) {}),
  );
  runApp(const AllConnectApp());
}

class AllConnectApp extends StatefulWidget {
  const AllConnectApp({super.key});

  @override
  State<AllConnectApp> createState() => _AllConnectAppState();
}

class _AllConnectAppState extends State<AllConnectApp> {
  final MobileThemeController _themeController = MobileThemeController();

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
        final palette = _themeController.palette;
        final themeData = palette.toThemeData();
        return MobileThemeScope(
          controller: _themeController,
          child: MaterialApp(
            title: 'All Connect',
            debugShowCheckedModeBanner: false,
            themeMode: _themeController.mode,
            theme: themeData,
            darkTheme: themeData,
            home: const HomeScreen(),
          ),
        );
      },
    );
  }
}

class _QuickActionItem {
  final String id;
  final String toggleKey;
  final String title;
  final String subtitle;
  final IconData icon;
  final String actionId;

  const _QuickActionItem({
    required this.id,
    required this.toggleKey,
    required this.title,
    required this.subtitle,
    required this.icon,
    this.actionId = '',
  });
}

const List<_QuickActionItem> _quickActions = [
  _QuickActionItem(
    id: 'touchpad',
    toggleKey: 'wireless_mouse_keyboard',
    title: 'Touchpad & Keys',
    subtitle: 'Wireless mouse & typing',
    icon: Icons.mouse_rounded,
  ),
  _QuickActionItem(
    id: 'media',
    toggleKey: 'media_volume_control',
    title: 'Media & Volume',
    subtitle: 'Playback & audio control',
    icon: Icons.volume_up_rounded,
  ),
  _QuickActionItem(
    id: 'power',
    toggleKey: 'power_lock_control',
    title: 'Power & Lock',
    subtitle: 'Lock, sleep or shutdown',
    icon: Icons.power_settings_new_rounded,
  ),
  _QuickActionItem(
    id: 'pc_screen',
    toggleKey: 'remote_pc_on_phone',
    title: 'PC Screen on Phone',
    subtitle: 'Live view & remote control',
    icon: Icons.desktop_windows_rounded,
  ),
  _QuickActionItem(
    id: 'pc_files',
    toggleKey: 'file_sharing',
    title: 'PC File Browser',
    subtitle: 'Browse & pull PC files',
    icon: Icons.folder_shared_rounded,
  ),
  _QuickActionItem(
    id: 'macro_deck',
    toggleKey: 'macro_deck',
    title: 'Macro Deck',
    subtitle: 'Custom PC shortcut deck',
    icon: Icons.grid_view_rounded,
  ),
  _QuickActionItem(
    id: 'presentation_remote',
    toggleKey: 'wireless_mouse_keyboard',
    actionId: 'presentation_remote',
    title: 'Presentation + Laser',
    subtitle: 'Slide remote & air pointer',
    icon: Icons.present_to_all_rounded,
  ),
  _QuickActionItem(
    id: 'photo_ocr',
    toggleKey: 'clipboard_sync',
    actionId: 'photo_ocr',
    title: 'Instant Photo OCR',
    subtitle: 'Extract text to PC clipboard',
    icon: Icons.text_fields_rounded,
  ),
];


class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final ConnectionService _connection = ConnectionService.instance;
  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  StreamSubscription<String>? _feedbackSub;

  int _wallpaperTurns = 0;
  bool _wallpaperContain = false;
  List<_QuickActionItem> _orderedQuickActions = List.of(_quickActions);
  bool _organizeMode = false;
  String? _draggingId;
  DateTime? _lastMoveAt;
  String? _lastMoveTargetId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadWallpaperPrefs();
    _loadQuickActionsOrder();
    _connection.init();
    unawaited(MobilePackStore.refreshCatalog(force: false));
    _feedbackSub = _connection.feedbackStream.listen((msg) {
      if (!mounted || msg.isEmpty) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(msg),
            duration: const Duration(seconds: 2),
          ),
        );
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _feedbackSub?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _connection.handleAppLifecycleState(state);
  }

  Future<void> _loadWallpaperPrefs() async {
    try {
      final turnsStr = await _storage.read(key: 'wallpaper_turns');
      final containStr = await _storage.read(key: 'wallpaper_contain');
      if (!mounted) return;
      setState(() {
        _wallpaperTurns = int.tryParse(turnsStr ?? '0') ?? 0;
        _wallpaperContain = containStr == 'true';
      });
    } catch (_) {}
  }

  Future<void> _loadQuickActionsOrder() async {
    try {
      final raw = await _storage.read(key: 'quick_controls_order');
      if (raw == null || raw.isEmpty) return;
      final byId = {for (final item in _quickActions) item.id: item};
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final next = <_QuickActionItem>[];
      final seen = <String>{};
      var filteredRemoved = false;
      for (final entry in decoded) {
        final id = entry.toString();
        // Filter out removed tiles (clipboard, file_transfer) or duplicates
        if (id == 'clipboard_sync' ||
            id == 'clipboard' ||
            id == 'file_transfer' ||
            seen.contains(id)) {
          filteredRemoved = true;
          continue;
        }
        final found = byId[id];
        if (found != null) {
          next.add(found);
          seen.add(id);
        }
      }
      for (final item in _quickActions) {
        if (!seen.contains(item.id)) {
          next.add(item);
        }
      }
      if (!mounted) return;
      setState(() => _orderedQuickActions = next);
      if (filteredRemoved) {
        await _saveQuickActionsOrder();
      }
    } catch (_) {}
  }

  Future<void> _saveQuickActionsOrder() async {
    try {
      final ids = _orderedQuickActions.map((e) => e.id).toList();
      await _storage.write(
        key: 'quick_controls_order',
        value: jsonEncode(ids),
      );
    } catch (_) {}
  }

  void _moveQuickAction(String fromId, String toId) {
    if (fromId == toId) return;
    final now = DateTime.now();
    if (_lastMoveTargetId == toId &&
        _lastMoveAt != null &&
        now.difference(_lastMoveAt!).inMilliseconds < 180) {
      return;
    }
    final fromIdx = _orderedQuickActions.indexWhere((e) => e.id == fromId);
    final toIdx = _orderedQuickActions.indexWhere((e) => e.id == toId);
    if (fromIdx < 0 || toIdx < 0) return;
    _lastMoveTargetId = toId;
    _lastMoveAt = now;
    setState(() {
      final item = _orderedQuickActions.removeAt(fromIdx);
      _orderedQuickActions.insert(toIdx, item);
    });
  }

  Future<void> _resetQuickActionsOrder() async {
    setState(() {
      _orderedQuickActions = List.of(_quickActions);
    });
    await _saveQuickActionsOrder();
  }

  String _formatDuration(int totalSec) {
    final mins = totalSec ~/ 60;
    final secs = totalSec % 60;
    if (mins > 0) {
      return '${mins}m ${secs.toString().padLeft(2, '0')}s';
    }
    return '${secs}s';
  }

  Future<void> _rotateWallpaper() async {
    final nextTurns = (_wallpaperTurns + 1) % 4;
    setState(() {
      _wallpaperTurns = nextTurns;
    });
    await _storage.write(key: 'wallpaper_turns', value: nextTurns.toString());
  }

  Future<void> _toggleWallpaperFit() async {
    final nextContain = !_wallpaperContain;
    setState(() {
      _wallpaperContain = nextContain;
    });
    await _storage.write(
      key: 'wallpaper_contain',
      value: nextContain.toString(),
    );
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsScreen(connection: _connection),
      ),
    );
  }

  void _openFileTransfer() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FileTransferScreen(connection: _connection),
      ),
    );
  }

  Future<void> _scanAndPair() async {
    final qrValue = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        builder: (_) => const QrScannerScreen(),
      ),
    );
    if (qrValue == null || qrValue.isEmpty) {
      return;
    }

    final ok = await _connection.pairFromQrJson(qrValue);
    if (!mounted) {
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok ? 'Paired securely with laptop!' : _connection.statusMessage,
        ),
        backgroundColor: ok ? const Color(0xFF0D9488) : const Color(0xFFDC2626),
      ),
    );
  }

  void _onQuickActionTap(_QuickActionItem item) {
    if (item.toggleKey == 'power_lock_control' && _connection.pairedPc != null) {
      if (!_connection.isOnline) {
        if (!_connection.bootUnlockReady) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Connect to your laptop first (Boot Unlock is not ready)'),
              duration: Duration(seconds: 2),
            ),
          );
          return;
        }
        showPowerSheet(context, _connection);
        return;
      }
      if (!_connection.appServiceEnabled ||
          _connection.toggles['power_lock_control'] != true) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Power & Lock Control is turned OFF in Feature Controller'),
            duration: Duration(seconds: 2),
          ),
        );
        return;
      }
      showPowerSheet(context, _connection);
      return;
    }

    if (!_connection.isOnline) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Connect to your laptop first'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }

    if (item.actionId == 'photo_ocr') {
      if (_connection.toggles[item.toggleKey] != true) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Photo OCR is turned OFF in Feature Controller'),
            duration: Duration(seconds: 2),
          ),
        );
        return;
      }
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PhotoOcrScreen(connection: _connection),
        ),
      );
      return;
    }

    if (item.actionId == 'presentation_remote') {
      if (_connection.toggles[item.toggleKey] != true) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Presentation Remote is turned OFF in Feature Controller'),
            duration: Duration(seconds: 2),
          ),
        );
        return;
      }
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PresentationRemoteScreen(connection: _connection),
        ),
      );
      return;
    }

    if (item.toggleKey == 'clipboard_sync') {
      showClipboardSheet(context, _connection);
      return;
    }

    final enabled = _connection.toggles[item.toggleKey] ?? false;
    if (!enabled) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${item.title} is OFF. Enable it in Settings > Feature Controller Settings.',
          ),
        ),
      );
      return;
    }

    switch (item.toggleKey) {
      case 'wireless_mouse_keyboard':
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => TouchpadScreen(connection: _connection),
          ),
        );
        return;
      case 'remote_pc_on_phone':
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => PcScreenViewerScreen(connection: _connection),
          ),
        );
        return;
      case 'file_sharing':
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => PcFileBrowserScreen(connection: _connection),
          ),
        );
        return;
      case 'macro_deck':
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => MacroDeckScreen(connection: _connection),
          ),
        );
        return;
      case 'media_volume_control':
        showMediaSheet(context, _connection);
        return;
      case 'power_lock_control':
        showPowerSheet(context, _connection);
        return;
      default:
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${item.title} is coming in the next step!'),
            duration: const Duration(seconds: 2),
          ),
        );
    }
  }

  Color _statusColor(ConnectionStatus status) {
    if (!_connection.appServiceEnabled) {
      return const Color(0xFF94A3B8);
    }
    switch (status) {
      case ConnectionStatus.online:
        return _connection.connectionMode == 'global'
            ? const Color(0xFFA78BFA)
            : const Color(0xFF22C55E);
      case ConnectionStatus.connecting:
        return const Color(0xFFF59E0B);
      case ConnectionStatus.offline:
        return _connection.bootUnlockReady
            ? const Color(0xFFF59E0B)
            : const Color(0xFFEF4444);
    }
  }

  String _statusLabel(ConnectionStatus status) {
    if (!_connection.appServiceEnabled) {
      return 'Paused';
    }
    switch (status) {
      case ConnectionStatus.online:
        return _connection.connectionMode == 'global'
            ? 'Cloud • Encrypted'
            : 'LAN • Encrypted';
      case ConnectionStatus.connecting:
        return 'Connecting';
      case ConnectionStatus.offline:
        return _connection.bootUnlockReady ? 'Boot Unlock Ready' : 'Offline';
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop) {
          _connection.sendAppToBackground();
        }
      },
      child: ListenableBuilder(
        listenable: _connection,
        builder: (context, _) {
          final pc = _connection.pairedPc;
          if (pc == null) {
            return FirstTimeConnectScreen(
              connection: _connection,
              onScanQr: _scanAndPair,
            );
          }
          final p = MobileGlassPalette.of(context);
          final status = _connection.status;
          final isOnline = _connection.isOnline;
          final statusColor =
              isOnline ? p.onlineColor : _statusColor(status);
          final transfer = _connection.transferState;

          return LiquidGlassScaffold(
            appBar: AppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              title: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.asset(
                      'assets/logo.png',
                      width: 28,
                      height: 28,
                      fit: BoxFit.contain,
                    ),
                  ),
                  const SizedBox(width: 9),
                  Flexible(
                    child: Text(
                      'All Connect',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 18,
                        color: p.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              actions: [
                LiquidGlassPill(
                  color: isOnline
                      ? p.onlineColor.withValues(alpha: p.isDark ? 0.22 : 0.16)
                      : statusColor.withValues(alpha: 0.15),
                  borderColor: statusColor.withValues(alpha: 0.65),
                  glowColor: isOnline ? p.onlineGlow : null,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 5,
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
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _statusLabel(status),
                        style: TextStyle(
                          color: statusColor,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Settings',
                  onPressed: _openSettings,
                  icon: Icon(
                    Icons.settings_rounded,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(width: 4),
              ],
            ),
            body: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                _buildLaptopPreviewCard(pc, isOnline),
                if (transfer.active) ...[
                  const SizedBox(height: 12),
                  _buildLiveTransferBanner(transfer),
                ],
                const SizedBox(height: 16),
                _buildActionButtons(pc, isOnline),
                const SizedBox(height: 22),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _organizeMode ? 'Drag tiles to reorder' : 'Quick Controls',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: p.textPrimary,
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_organizeMode) ...[
                          TextButton(
                            onPressed: _resetQuickActionsOrder,
                            child: Text(
                              'Reset',
                              style: TextStyle(
                                color: p.textSecondary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                        ],
                        AnimatedLiquidButton(
                          onTap: () {
                            setState(() => _organizeMode = !_organizeMode);
                            if (!_organizeMode) {
                              unawaited(_saveQuickActionsOrder());
                            }
                          },
                          borderRadius: 999,
                          tintOverride: _organizeMode
                              ? p.primary.withValues(alpha: 0.25)
                              : p.glassFill,
                          borderOverride: _organizeMode
                              ? p.primary
                              : p.glassBorder,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _organizeMode
                                    ? Icons.check_rounded
                                    : Icons.tune_rounded,
                                size: 15,
                                color: _organizeMode ? p.primary : p.textPrimary,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                _organizeMode ? 'Done' : 'Manage',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: _organizeMode ? p.primary : p.textPrimary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                LayoutBuilder(
                  builder: (context, constraints) {
                    const crossAxisSpacing = 12.0;
                    const aspectRatio = 1.42;
                    final tileWidth = (constraints.maxWidth - crossAxisSpacing) / 2;
                    final tileHeight = tileWidth / aspectRatio;
                    return GridView.count(
                      crossAxisCount: 2,
                      crossAxisSpacing: crossAxisSpacing,
                      mainAxisSpacing: 12,
                      childAspectRatio: aspectRatio,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      children: _orderedQuickActions
                          .where(
                            (item) =>
                                item.actionId != 'photo_ocr' ||
                                _connection.isPhoneFeatureVisible('camera_tools'),
                          )
                          .map(
                            (item) => _buildDraggableQuickActionCard(
                              item,
                              isOnline,
                              tileWidth: tileWidth,
                              tileHeight: tileHeight,
                            ),
                          )
                          .toList(),
                    );
                  },
                ),
                const SizedBox(height: 12),
                MobileDynamicSlotHost(
                  slot: MobileMountSlots.quickControls,
                  connection: _connection,
                  nativeBuilders: {
                    'self_boost_tile': (ctx, entry) => _SelfBoostQuickTile(
                          title: entry.label.isNotEmpty ? entry.label : 'Self Boost',
                          subtitle: entry.subtitle.isNotEmpty
                              ? entry.subtitle
                              : 'Phone audio boost & AI clarity',
                        ),
                  },
                ),
                const SizedBox(height: 10),
                MobileDynamicSlotHost(
                  slot: MobileMountSlots.homeCards,
                  connection: _connection,
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildLiveTransferBanner(TransferProgressState transfer) {
    final p = MobileGlassPalette.of(context);
    final verb = transfer.direction == 'receive' ? 'Receiving' : 'Sending';
    final lowerMode = transfer.mode.toLowerCase();
    final isDual = lowerMode.contains('dual');
    final isGlobal = lowerMode.contains('global');
    final channelColor = isDual
        ? p.primary
        : isGlobal
            ? const Color(0xFFA78BFA)
            : const Color(0xFF60A5FA);

    return LiquidGlassCard(
      onTap: _openFileTransfer,
      borderRadius: 18,
      enableBlur: false,
      borderOverride: channelColor.withValues(alpha: 0.5),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
              Row(
                children: [
                  Icon(
                    transfer.direction == 'receive'
                        ? Icons.download_rounded
                        : Icons.upload_rounded,
                    size: 18,
                    color: channelColor,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '$verb ${transfer.currentIndex}/${transfer.totalFiles} • ${transfer.fileName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: p.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _formatDuration(transfer.elapsedSec),
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold,
                      color: p.textSecondary,
                    ),
                  ),
                ],
              ),
              if (transfer.mode.isNotEmpty) ...[
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: channelColor.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        transfer.mode,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: channelColor,
                        ),
                      ),
                    ),
                    Text(
                      '${transfer.percent}%',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                        color: channelColor,
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: transfer.status == 'connecting'
                      ? null
                      : (transfer.percent / 100.0).clamp(0.0, 1.0),
                  minHeight: 6,
                  backgroundColor: const Color(0xFF0B101B),
                  valueColor: AlwaysStoppedAnimation<Color>(channelColor),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '${transfer.speedMbps.toStringAsFixed(0)} Mbps (${transfer.speedMBps.toStringAsFixed(1)} MB/s)',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                  if (transfer.peakSpeedMBps > 0)
                    Text(
                      'Peak: ${transfer.peakSpeedMbps.toStringAsFixed(0)} Mbps',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFFF59E0B),
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
  }

  Widget _buildMiniIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.all(5),
          decoration: BoxDecoration(
            color: Colors.black54,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, size: 14, color: Colors.white),
        ),
      ),
    );
  }

  Widget _buildLaptopPreviewCard(PairedPcInfo? pc, bool isOnline) {
    final pcName = pc?.pcName ?? 'No Laptop Paired';
    final wallpaperBytes = _connection.laptopWallpaperBytes;
    final battery = _connection.batteryPercent;
    final isGlobal = isOnline && _connection.connectionMode == 'global';
    final isBootReady = !isOnline && _connection.bootUnlockReady;

    return LiquidGlassCard(
      padding: const EdgeInsets.all(14),
      borderRadius: 24,
      strong: true,
      child: Column(
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.2),
                  width: 3,
                ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(11),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (wallpaperBytes != null) ...[
                      if (_wallpaperContain)
                        Opacity(
                          opacity: isOnline ? 0.55 : 0.25,
                          child: ImageFiltered(
                            imageFilter: ImageFilter.blur(
                              sigmaX: 14,
                              sigmaY: 14,
                            ),
                            child: RotatedBox(
                              quarterTurns: _wallpaperTurns,
                              child: Image.memory(
                                wallpaperBytes,
                                fit: BoxFit.cover,
                                gaplessPlayback: true,
                                errorBuilder: (_, _, _) => const SizedBox.shrink(),
                              ),
                            ),
                          ),
                        ),
                      Opacity(
                        opacity: isOnline ? 1.0 : 0.45,
                        child: RotatedBox(
                          quarterTurns: _wallpaperTurns,
                          child: Image.memory(
                            wallpaperBytes,
                            fit: _wallpaperContain
                                ? BoxFit.contain
                                : BoxFit.cover,
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) => Image.asset(
                              'assets/images/bg-2.jpg',
                              fit: BoxFit.cover,
                            ),
                          ),
                        ),
                      ),
                    ] else
                      Opacity(
                        opacity: isOnline ? 0.85 : 0.4,
                        child: Image.asset(
                          'assets/images/bg-2.jpg',
                          fit: BoxFit.cover,
                        ),
                      ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.35),
                            Colors.black.withValues(alpha: 0.12),
                            Colors.black.withValues(alpha: 0.72),
                          ],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              if (isOnline && battery != null)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black54,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        _connection.isCharging
                                            ? Icons.battery_charging_full_rounded
                                            : Icons.battery_std_rounded,
                                        size: 14,
                                        color: battery <= 20
                                            ? Colors.redAccent
                                            : const Color(0xFF22C55E),
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        '$battery%',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              else
                                const SizedBox.shrink(),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 4,
                                    ),
                                      decoration: BoxDecoration(
                                        color: isGlobal
                                            ? const Color(0xFF4C1D95)
                                                .withValues(alpha: 0.85)
                                            : (isBootReady
                                                ? const Color(0xFF78350F)
                                                    .withValues(alpha: 0.88)
                                                : Colors.black54),
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (isOnline || isBootReady) ...[
                                            Icon(
                                              isOnline
                                                  ? (isGlobal
                                                      ? Icons.public_rounded
                                                      : Icons.wifi_rounded)
                                                  : Icons.fingerprint_rounded,
                                              size: 12,
                                              color: isOnline
                                                  ? (isGlobal
                                                      ? const Color(0xFFDDD6FE)
                                                      : const Color(0xFF00D2B8))
                                                  : const Color(0xFFFCD34D),
                                            ),
                                            const SizedBox(width: 4),
                                          ],
                                          Text(
                                            isOnline
                                                ? (isGlobal
                                                    ? 'Cloud • Encrypted'
                                                    : 'LAN • Encrypted')
                                                : (isBootReady
                                                    ? 'Boot Unlock Ready'
                                                    : 'Offline'),
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.white,
                                            ),
                                          ),
                                        ],
                                      ),
                                  ),
                                  if (wallpaperBytes != null) ...[
                                    const SizedBox(width: 6),
                                    _buildMiniIconButton(
                                      icon: Icons.rotate_90_degrees_ccw_rounded,
                                      tooltip: 'Rotate Wallpaper',
                                      onTap: _rotateWallpaper,
                                    ),
                                    const SizedBox(width: 6),
                                    _buildMiniIconButton(
                                      icon: _wallpaperContain
                                          ? Icons.crop_free_rounded
                                          : Icons.fit_screen_rounded,
                                      tooltip: _wallpaperContain
                                          ? 'Fill Screen'
                                          : 'Fit Full Image',
                                      onTap: _toggleWallpaperFit,
                                    ),
                                  ],
                                  if (isOnline) ...[
                                    const SizedBox(width: 6),
                                    _buildMiniIconButton(
                                      icon: Icons.wallpaper_rounded,
                                      tooltip: 'Refresh Wallpaper',
                                      onTap: _connection.refreshWallpaper,
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                          if (wallpaperBytes == null)
                            Icon(
                              Icons.laptop_windows_rounded,
                              size: 40,
                              color: isOnline
                                  ? const Color(0xFF00D2B8)
                                  : Colors.white38,
                            ),
                          Column(
                            children: [
                              Text(
                                pcName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                  shadows: [
                                    Shadow(
                                      blurRadius: 6,
                                      color: Colors.black87,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                _connection.statusMessage,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.white.withValues(alpha: 0.85),
                                  shadows: const [
                                    Shadow(
                                      blurRadius: 6,
                                      color: Colors.black87,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Container(
            height: 7,
            width: 110,
            margin: const EdgeInsets.only(top: 4, bottom: 2),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.2),
              borderRadius: const BorderRadius.vertical(
                bottom: Radius.circular(8),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionButtons(PairedPcInfo? pc, bool isOnline) {
    if (pc == null) {
      return SizedBox(
        width: double.infinity,
        height: 52,
        child: FilledButton.icon(
          onPressed: _scanAndPair,
          icon: const Icon(Icons.qr_code_scanner_rounded),
          label: const Text(
            'Scan QR to Connect',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
          ),
        ),
      );
    }

    final appEnabled = _connection.appServiceEnabled;
    final p = MobileGlassPalette.of(context);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: AnimatedLiquidButton(
                onTap: !appEnabled
                    ? () => _connection.setAppServiceEnabled(true)
                    : (isOnline
                        ? () => _connection.disconnect()
                        : () => _connection.connectToSavedPc(userInitiated: true)),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 13,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      !appEnabled
                          ? Icons.power_settings_new_rounded
                          : (isOnline
                              ? Icons.link_off_rounded
                              : Icons.refresh_rounded),
                      size: 18,
                      color: p.textPrimary,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        !appEnabled
                            ? 'Turn ON Service'
                            : (isOnline ? 'Disconnect' : 'Connect'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: p.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 10),
            AnimatedLiquidButton(
              onTap: _scanAndPair,
              padding: const EdgeInsets.symmetric(
                horizontal: 18,
                vertical: 13,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.qr_code_scanner_rounded,
                    size: 18,
                    color: p.textPrimary,
                  ),
                  const SizedBox(width: 7),
                  Text(
                    'Scan QR',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: p.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (_connection.shouldShowHomeUnlockButton) ...[
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: AnimatedLiquidButton(
              tintOverride: p.primary.withValues(alpha: p.isDark ? 0.28 : 0.20),
              borderOverride: p.primary.withValues(alpha: 0.72),
              onTap: () async {
                final (ok, msg) = await _connection.unlockPcWithBiometrics();
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(msg),
                    backgroundColor: ok ? const Color(0xFF0D9488) : null,
                  ),
                );
              },
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.fingerprint_rounded,
                    size: 21,
                    color: p.textPrimary,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      !_connection.isOnline && _connection.bootUnlockReady
                          ? 'PC at Login Screen — Tap to Boot Unlock'
                          : 'Unlock Laptop (Fingerprint)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: p.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (isOnline &&
            _connection.pcBtMac.isNotEmpty &&
            !_connection.pcBtBonded &&
            _connection.isPhoneFeatureVisible('bluetooth_pairing_ui')) ...[
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: AnimatedLiquidButton(
              onTap: () async {
                final (_, msg) = await _connection.pairPcBluetooth();
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(msg)),
                );
              },
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(
                    Icons.bluetooth_searching_rounded,
                    size: 18,
                    color: Color(0xFF38BDF8),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Pair PC Bluetooth (${_connection.pcBtName.isNotEmpty ? _connection.pcBtName : 'Audio & Calls'})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: p.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildDraggableQuickActionCard(
    _QuickActionItem item,
    bool isOnline, {
    required double tileWidth,
    required double tileHeight,
  }) {
    final p = MobileGlassPalette.of(context);
    final tile = _buildQuickActionCard(item, isOnline);

    return DragTarget<String>(
      onWillAcceptWithDetails: (details) {
        if (details.data != item.id && _draggingId == details.data) {
          HapticFeedback.selectionClick();
          _moveQuickAction(details.data, item.id);
        }
        return true;
      },
      onAcceptWithDetails: (_) {
        unawaited(_saveQuickActionsOrder());
      },
      builder: (context, candidateData, rejectedData) {
        final isHovered = candidateData.isNotEmpty;
        return AnimatedScale(
          scale: isHovered ? 1.03 : 1.0,
          duration: const Duration(milliseconds: 140),
          child: LongPressDraggable<String>(
            data: item.id,
            delay: _organizeMode
                ? const Duration(milliseconds: 140)
                : const Duration(seconds: 2),
            hapticFeedbackOnStart: true,
            onDragStarted: () {
              HapticFeedback.heavyImpact();
              _lastMoveAt = null;
              _lastMoveTargetId = null;
              setState(() => _draggingId = item.id);
            },
            onDragEnd: (_) {
              _lastMoveAt = null;
              _lastMoveTargetId = null;
              setState(() => _draggingId = null);
              unawaited(_saveQuickActionsOrder());
            },
            feedback: Material(
              color: Colors.transparent,
              child: SizedBox(
                width: tileWidth,
                height: tileHeight,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(22),
                    boxShadow: [
                      BoxShadow(
                        color: p.primary.withValues(alpha: 0.38),
                        blurRadius: 22,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                  child: tile,
                ),
              ),
            ),
            childWhenDragging: Opacity(
              opacity: 0.25,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(
                    color: p.primary.withValues(alpha: 0.55),
                    width: 1.4,
                  ),
                ),
                child: tile,
              ),
            ),
            child: tile,
          ),
        );
      },
    );
  }

  Widget _buildQuickActionCard(_QuickActionItem item, bool isOnline) {
    final p = MobileGlassPalette.of(context);
    final enabled = isOnline && (_connection.toggles[item.toggleKey] ?? false);
    final isBeingDragged = _draggingId == item.id;

    return AnimatedLiquidButton(
      onTap: _organizeMode ? () {} : () => _onQuickActionTap(item),
      borderRadius: 22,
      enableBlur: false,
      tintOverride: p.glassFill,
      borderOverride: _organizeMode || isBeingDragged
          ? p.primary.withValues(alpha: 0.65)
          : (enabled ? p.primary.withValues(alpha: 0.48) : p.glassBorder),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Icon(
                item.icon,
                size: 24,
                color: p.textPrimary,
              ),
              if (_organizeMode)
                Icon(
                  Icons.drag_indicator_rounded,
                  size: 18,
                  color: p.primary,
                )
              else
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: enabled
                        ? p.onlineColor
                        : p.textSecondary.withValues(alpha: 0.35),
                    shape: BoxShape.circle,
                  ),
                ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: p.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                item.subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: p.textSecondary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SelfBoostQuickTile extends StatefulWidget {
  final String title;
  final String subtitle;

  const _SelfBoostQuickTile({
    required this.title,
    required this.subtitle,
  });

  @override
  State<_SelfBoostQuickTile> createState() => _SelfBoostQuickTileState();
}

class _SelfBoostQuickTileState extends State<_SelfBoostQuickTile>
    with WidgetsBindingObserver {
  static const MethodChannel _ch = MethodChannel('all_connect/native');
  bool _enabled = true;
  int _boostPct = 100;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    MobilePackStore.widgetStateTick.addListener(_onExternalBoostChanged);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    MobilePackStore.widgetStateTick.removeListener(_onExternalBoostChanged);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refresh());
    }
  }

  void _onExternalBoostChanged() {
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    try {
      final res = await _ch.invokeMethod<dynamic>('getVolumeBoosterState');
      if (res is Map && mounted) {
        setState(() {
          _enabled = res['enabled'] != false;
          _boostPct = ((res['boost_percent'] as num?)?.toInt() ?? 100).clamp(100, 900);
        });
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    final active = _enabled && _boostPct > 100;
    final accent = active ? const Color(0xFF00D2B8) : p.primary;
    return AnimatedLiquidButton(
      onTap: () async {
        await showPhoneSelfBoostSheet(context);
        await _refresh();
      },
      borderRadius: 22,
      enableBlur: false,
      tintOverride: p.glassFill,
      borderOverride: accent.withValues(alpha: active ? 0.65 : 0.35),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(Icons.graphic_eq_rounded, color: accent, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _enabled
                      ? (active
                          ? '$_boostPct% Active • AI Clarity & Bass'
                          : '${widget.subtitle} • 100%')
                      : 'Boost OFF • Tap to adjust',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              _enabled ? '$_boostPct%' : 'OFF',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: accent,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
