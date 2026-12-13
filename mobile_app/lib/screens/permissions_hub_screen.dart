import 'package:flutter/material.dart';

import '../services/connection_service.dart';
import '../theme/mobile_glass_theme.dart';

class PermissionsHubScreen extends StatefulWidget {
  final ConnectionService connection;

  const PermissionsHubScreen({super.key, required this.connection});

  @override
  State<PermissionsHubScreen> createState() => _PermissionsHubScreenState();
}

class _PermissionsHubScreenState extends State<PermissionsHubScreen>
    with WidgetsBindingObserver {
  Map<String, dynamic> _perms = const {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
    }
  }

  Future<void> _refresh() async {
    final map = await widget.connection.getPermissionsStatus();
    if (!mounted) return;
    setState(() {
      _perms = map;
      _loading = false;
    });
  }

  Future<void> _openRoute(String method) async {
    await widget.connection.openPermissionSetting(method);
    if (mounted) {
      Future<void>.delayed(const Duration(milliseconds: 700), _refresh);
    }
  }

  @override
  Widget build(BuildContext context) {
    final mfgRaw = (_perms['manufacturer'] ?? '').toString().trim();
    final mfgLabel = mfgRaw.isEmpty
        ? 'Android Device'
        : '${mfgRaw[0].toUpperCase()}${mfgRaw.substring(1)}';

    final items = <_PermEntry>[
      _PermEntry(
        title: 'Notifications',
        subtitle: 'Show live status, file transfers, and camera approvals',
        icon: Icons.notifications_active_rounded,
        granted: _perms['notifications'] == true,
        method: 'requestNotificationPermission',
      ),
      _PermEntry(
        title: 'Battery Unrestricted',
        subtitle: 'Prevent background disconnect when screen is locked',
        icon: Icons.battery_charging_full_rounded,
        granted: _perms['batteryUnrestricted'] == true,
        method: 'requestBatteryExemption',
      ),
      _PermEntry(
        title: 'Auto-Start / Background Launch',
        subtitle: 'Recommended on $mfgLabel for auto-connect after reboot',
        icon: Icons.rocket_launch_rounded,
        granted: _perms['batteryUnrestricted'] == true,
        optional: true,
        customStatus: 'Open Settings',
        method: 'openAutoStartSettings',
      ),
      _PermEntry(
        title: 'Notification & OTP Sync',
        subtitle: 'Forward phone notifications and auto-copy OTPs to PC',
        icon: Icons.mark_chat_read_rounded,
        granted: _perms['notificationAccess'] == true,
        method: 'openNotificationListenerSettings',
      ),
      _PermEntry(
        title: 'Phone, Contacts & Call Logs',
        subtitle: 'Incoming call popup caller ID and dialer sync',
        icon: Icons.call_rounded,
        granted: (_perms['phoneState'] == true) &&
            (_perms['contacts'] == true) &&
            (_perms['callLog'] == true),
        method: 'requestCompanionPermissions',
      ),
      _PermEntry(
        title: 'Bluetooth / Nearby Devices',
        subtitle: 'Auto-pair and route call audio to PC Bluetooth',
        icon: Icons.bluetooth_connected_rounded,
        granted: _perms['bluetooth'] == true,
        method: 'openBluetoothSettings',
      ),
      _PermEntry(
        title: 'All Files Access',
        subtitle: 'Browse phone storage and transfer large files over Wi-Fi/USB',
        icon: Icons.folder_open_rounded,
        granted: _perms['allFilesAccess'] == true,
        method: 'openAllFilesAccessSettings',
      ),
      _PermEntry(
        title: 'Camera & Mic',
        subtitle: 'Use phone as Windows 11 Virtual Camera after approval',
        icon: Icons.videocam_rounded,
        granted: _perms['camera'] == true,
        method: 'requestCompanionPermissions',
      ),
      _PermEntry(
        title: 'Do Not Disturb Control',
        subtitle: 'Toggle phone DND directly from Windows Companion',
        icon: Icons.do_not_disturb_on_rounded,
        granted: _perms['dndAccess'] == true,
        optional: true,
        method: 'openDndSettings',
      ),
      _PermEntry(
        title: 'Accessibility (Remote Touch Only)',
        subtitle: 'Optional: Only needed for Remote Touch; turn OFF for GPay/UPI if blocked',
        icon: Icons.accessibility_new_rounded,
        granted: _perms['screenControl'] == true || _perms['accessibility'] == true,
        optional: true,
        method: 'openAccessibilitySettings',
      ),
      _PermEntry(
        title: 'Display Over Other Apps',
        subtitle: 'Optional: Background clipboard helper on older Android',
        icon: Icons.layers_rounded,
        granted: _perms['overlay'] == true,
        optional: true,
        method: 'openOverlaySettings',
      ),
      _PermEntry(
        title: 'Install Latest Version',
        subtitle: 'Allow direct APK updates received from your PC',
        icon: Icons.system_update_rounded,
        granted: _perms['installUnknownApps'] == true,
        optional: true,
        method: 'openInstallUnknownAppsSettings',
      ),
    ];

    final p = MobileGlassPalette.of(context);
    return LiquidGlassScaffold(
      appBar: LiquidGlassAppBar(
        title: 'Permissions Hub',
        actions: [
          IconButton(
            tooltip: 'Refresh Status',
            onPressed: _refresh,
            icon: Icon(Icons.refresh_rounded, color: p.textPrimary),
          ),
        ],
      ),
      body: _loading
          ? Center(
              child: CircularProgressIndicator(color: p.primary),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              children: [
                LiquidGlassCard(
                  padding: const EdgeInsets.all(14),
                  margin: const EdgeInsets.only(bottom: 14),
                  borderRadius: 16,
                  borderOverride: p.primary.withValues(alpha: 0.35),
                  child: Row(
                    children: [
                      Icon(
                        Icons.verified_user_rounded,
                        color: p.primary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Detected $mfgLabel. Tap any item to jump straight to that system settings page — status updates automatically when you return.',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: p.textPrimary,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                ...items.map((item) {
                  final badgeColor = item.granted
                      ? p.onlineColor
                      : (item.optional ? p.textSecondary : p.warning);
                  final badgeText = item.customStatus ??
                      (item.granted
                          ? 'Granted'
                          : (item.optional ? 'Optional' : 'Needed'));

                  return LiquidGlassCard(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: EdgeInsets.zero,
                    enableBlur: false,
                    borderRadius: 16,
                    onTap: () => _openRoute(item.method),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 4,
                      ),
                      leading: CircleAvatar(
                        backgroundColor: badgeColor.withValues(alpha: 0.14),
                        child: Icon(item.icon, color: badgeColor, size: 20),
                      ),
                      title: Text(
                        item.title,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        ),
                      ),
                      subtitle: Text(
                        item.subtitle,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: p.textSecondary,
                        ),
                      ),
                      trailing: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: badgeColor.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: badgeColor.withValues(alpha: 0.4),
                          ),
                        ),
                        child: Text(
                          badgeText,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: badgeColor,
                          ),
                        ),
                      ),
                    ),
                  );
                }),
              ],
            ),
    );
  }
}

class _PermEntry {
  final String title;
  final String subtitle;
  final IconData icon;
  final bool granted;
  final bool optional;
  final String? customStatus;
  final String method;

  const _PermEntry({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.granted,
    required this.method,
    this.optional = false,
    this.customStatus,
  });
}
