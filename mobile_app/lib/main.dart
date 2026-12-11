import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:media_kit/media_kit.dart';

import 'screens/control_sheets.dart';
import 'screens/file_transfer_screen.dart';
import 'screens/macro_deck_screen.dart';
import 'screens/pc_file_browser_screen.dart';
import 'screens/pc_screen_viewer_screen.dart';
import 'screens/photo_ocr_screen.dart';
import 'screens/presentation_remote_screen.dart';
import 'screens/qr_scanner_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/touchpad_screen.dart';
import 'services/connection_service.dart';
import 'services/security_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await SystemChrome.setPreferredOrientations(const [
    DeviceOrientation.portraitUp,
  ]);
  runApp(const AllConnectApp());
}

class AllConnectApp extends StatelessWidget {
  const AllConnectApp({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF00D2B8),
      brightness: Brightness.dark,
    ).copyWith(
      primary: const Color(0xFF00D2B8),
      surface: const Color(0xFF0B101B),
    );

    return MaterialApp(
      title: 'All Connect',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        scaffoldBackgroundColor: const Color(0xFF0B101B),
      ),
      home: const HomeScreen(),
    );
  }
}

class _QuickActionItem {
  final String toggleKey;
  final String title;
  final String subtitle;
  final IconData icon;
  final String actionId;

  const _QuickActionItem({
    required this.toggleKey,
    required this.title,
    required this.subtitle,
    required this.icon,
    this.actionId = '',
  });
}

const List<_QuickActionItem> _quickActions = [
  _QuickActionItem(
    toggleKey: 'file_sharing',
    title: 'File Transfer',
    subtitle: 'Ultra-fast LAN & Cloud',
    icon: Icons.bolt_rounded,
  ),
  _QuickActionItem(
    toggleKey: 'clipboard_sync',
    title: 'Clipboard Sync',
    subtitle: 'Instant copy & paste',
    icon: Icons.content_paste_rounded,
  ),
  _QuickActionItem(
    toggleKey: 'wireless_mouse_keyboard',
    title: 'Touchpad & Keys',
    subtitle: 'Wireless mouse & typing',
    icon: Icons.mouse_rounded,
  ),
  _QuickActionItem(
    toggleKey: 'media_volume_control',
    title: 'Media & Volume',
    subtitle: 'Playback & audio control',
    icon: Icons.volume_up_rounded,
  ),
  _QuickActionItem(
    toggleKey: 'power_lock_control',
    title: 'Power & Lock',
    subtitle: 'Lock, sleep or shutdown',
    icon: Icons.power_settings_new_rounded,
  ),
  _QuickActionItem(
    toggleKey: 'remote_pc_on_phone',
    title: 'PC Screen on Phone',
    subtitle: 'Live view & remote control',
    icon: Icons.desktop_windows_rounded,
  ),
  _QuickActionItem(
    toggleKey: 'file_sharing',
    title: 'PC File Browser',
    subtitle: 'Browse & pull PC files',
    icon: Icons.folder_shared_rounded,
  ),
  _QuickActionItem(
    toggleKey: 'macro_deck',
    title: 'Macro Deck',
    subtitle: 'Custom PC shortcut deck',
    icon: Icons.grid_view_rounded,
  ),
  _QuickActionItem(
    toggleKey: 'wireless_mouse_keyboard',
    actionId: 'presentation_remote',
    title: 'Presentation + Laser',
    subtitle: 'Slide remote & air pointer',
    icon: Icons.present_to_all_rounded,
  ),
  _QuickActionItem(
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadWallpaperPrefs();
    _connection.init();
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
    if (item.toggleKey == 'file_sharing' && item.title == 'File Transfer') {
      if (_connection.pairedPc == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Pair your laptop first'),
            duration: Duration(seconds: 2),
          ),
        );
        return;
      }
      _openFileTransfer();
      return;
    }

    if (item.toggleKey == 'power_lock_control' && _connection.pairedPc != null) {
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
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PhotoOcrScreen(connection: _connection),
        ),
      );
      return;
    }

    if (item.actionId == 'presentation_remote') {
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
        return const Color(0xFF22C55E);
      case ConnectionStatus.connecting:
        return const Color(0xFFF59E0B);
      case ConnectionStatus.offline:
        return const Color(0xFFEF4444);
    }
  }

  String _statusLabel(ConnectionStatus status) {
    if (!_connection.appServiceEnabled) {
      return 'Paused';
    }
    switch (status) {
      case ConnectionStatus.online:
        return 'Online';
      case ConnectionStatus.connecting:
        return 'Connecting';
      case ConnectionStatus.offline:
        return 'Offline';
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
          final status = _connection.status;
          final statusColor = _statusColor(status);
          final isOnline = _connection.isOnline;
          final transfer = _connection.transferState;

          return Scaffold(
            appBar: AppBar(
              backgroundColor: const Color(0xFF0B101B),
              elevation: 0,
              title: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(7),
                    child: Image.asset(
                      'assets/logo.png',
                      width: 28,
                      height: 28,
                      fit: BoxFit.contain,
                    ),
                  ),
                  const SizedBox(width: 9),
                  const Flexible(
                    child: Text(
                      'All Connect',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 18,
                      ),
                    ),
                  ),
                ],
              ),
              actions: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: statusColor.withValues(alpha: 0.45),
                    ),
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
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Settings',
                  onPressed: _openSettings,
                  icon: const Icon(
                    Icons.settings_rounded,
                    color: Colors.white70,
                  ),
                ),
                const SizedBox(width: 4),
              ],
            ),
            body: ListView(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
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
                    const Text(
                      'Quick Controls',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _openSettings,
                      icon: const Icon(Icons.tune_rounded, size: 16),
                      label: const Text('Manage'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                GridView.count(
                  crossAxisCount: 2,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                  childAspectRatio: 1.45,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  children: _quickActions
                      .map((item) => _buildQuickActionCard(item, isOnline))
                      .toList(),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildLiveTransferBanner(TransferProgressState transfer) {
    final verb = transfer.direction == 'receive' ? 'Receiving' : 'Sending';
    final lowerMode = transfer.mode.toLowerCase();
    final isDual = lowerMode.contains('dual');
    final isGlobal = lowerMode.contains('global');
    final channelColor = isDual
        ? const Color(0xFF00D2B8)
        : isGlobal
            ? const Color(0xFFA78BFA)
            : const Color(0xFF60A5FA);

    return Material(
      color: const Color(0xFF131B2E),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: _openFileTransfer,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: channelColor.withValues(alpha: 0.45),
            ),
          ),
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
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _formatDuration(transfer.elapsedSec),
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold,
                      color: Colors.white70,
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
        ),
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

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF131B2E),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.08),
        ),
      ),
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
                          ),
                        ),
                      ),
                    ] else
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: isOnline
                                ? const [
                                    Color(0xFF0F2B46),
                                    Color(0xFF114B5F),
                                    Color(0xFF0A192F),
                                  ]
                                : const [
                                    Color(0xFF1C2333),
                                    Color(0xFF111622),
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
                                          : Colors.black54,
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (isOnline) ...[
                                          Icon(
                                            isGlobal
                                                ? Icons.public_rounded
                                                : Icons.wifi_rounded,
                                            size: 12,
                                            color: isGlobal
                                                ? const Color(0xFFDDD6FE)
                                                : const Color(0xFF00D2B8),
                                          ),
                                          const SizedBox(width: 4),
                                        ],
                                        Text(
                                          isOnline
                                              ? (isGlobal
                                                  ? 'Global Cloud'
                                                  : 'Local Wi-Fi')
                                              : 'Offline',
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

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 48,
                child: FilledButton.icon(
                  onPressed: !appEnabled
                      ? () => _connection.setAppServiceEnabled(true)
                      : (isOnline
                          ? () => _connection.disconnect()
                          : () => _connection.connectToSavedPc(userInitiated: true)),
                  icon: Icon(
                    !appEnabled
                        ? Icons.power_settings_new_rounded
                        : (isOnline ? Icons.link_off_rounded : Icons.refresh_rounded),
                  ),
                  label: Text(
                    !appEnabled
                        ? 'Turn ON Service'
                        : (isOnline ? 'Disconnect' : 'Connect'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              height: 48,
              child: OutlinedButton.icon(
                onPressed: _scanAndPair,
                icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                label: const Text('Scan QR'),
              ),
            ),
          ],
        ),
        if (_connection.shouldShowHomeUnlockButton) ...[
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF00D2B8),
                foregroundColor: const Color(0xFF0B101B),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              onPressed: () async {
                final (ok, msg) = await _connection.unlockPcWithBiometrics();
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(msg),
                    backgroundColor: ok ? const Color(0xFF0D9488) : null,
                  ),
                );
              },
              icon: const Icon(Icons.fingerprint_rounded, size: 21),
              label: const Text(
                'Unlock Laptop (Fingerprint)',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
          ),
        ],
        if (isOnline &&
            _connection.pcBtMac.isNotEmpty &&
            !_connection.pcBtBonded) ...[
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            height: 42,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFF38BDF8),
                side: BorderSide(
                  color: const Color(0xFF38BDF8).withValues(alpha: 0.45),
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              onPressed: () async {
                final (_, msg) = await _connection.pairPcBluetooth();
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(msg)),
                );
              },
              icon: const Icon(Icons.bluetooth_searching_rounded, size: 18),
              label: Text(
                'Pair PC Bluetooth (${_connection.pcBtName.isNotEmpty ? _connection.pcBtName : 'Audio & Calls'})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildQuickActionCard(_QuickActionItem item, bool isOnline) {
    final enabled = isOnline && (_connection.toggles[item.toggleKey] ?? false);

    return Material(
      color: const Color(0xFF131B2E),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _onQuickActionTap(item),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: enabled
                  ? const Color(0xFF00D2B8).withValues(alpha: 0.35)
                  : Colors.white.withValues(alpha: 0.06),
            ),
          ),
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
                    color: enabled ? const Color(0xFF00D2B8) : Colors.white54,
                  ),
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: enabled ? const Color(0xFF22C55E) : Colors.white24,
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
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    item.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      color: Colors.white54,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
