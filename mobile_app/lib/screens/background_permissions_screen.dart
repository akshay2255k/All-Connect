import 'package:flutter/material.dart';

import '../services/connection_service.dart';
import '../theme/mobile_glass_theme.dart';

/// Unified single screen consolidating ALL Background Sync toggles, ALL Android
/// permissions with direct 1-tap OS Settings navigation, and the Android 13-16
/// "Allow Restricted Settings" unblock guide + direct App Info launcher.
class BackgroundSyncPermissionsScreen extends StatefulWidget {
  final ConnectionService connection;

  const BackgroundSyncPermissionsScreen({super.key, required this.connection});

  @override
  State<BackgroundSyncPermissionsScreen> createState() =>
      _BackgroundSyncPermissionsScreenState();
}

class _BackgroundSyncPermissionsScreenState
    extends State<BackgroundSyncPermissionsScreen> with WidgetsBindingObserver {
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

  Widget _bgToggle({
    required MobileGlassPalette p,
    required IconData icon,
    required String title,
    required String subtitleActive,
    required String subtitleInactive,
    required String prefKey,
    required bool osGranted,
    required bool appEnabled,
    required Future<void> Function() onOpenSettings,
  }) {
    final prefOn = widget.connection.getBgPref(prefKey);
    final effectiveOn = prefOn && osGranted;
    return SwitchListTile(
      value: effectiveOn,
      activeThumbColor: p.primary,
      onChanged: appEnabled
          ? (val) async {
              await widget.connection.setBgPref(prefKey, val);
              if (val && !osGranted) {
                await onOpenSettings();
                await _refresh();
              }
            }
          : null,
      secondary: Icon(
        icon,
        color: appEnabled && effectiveOn ? p.onlineColor : p.primary,
      ),
      title: Text(
        title,
        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.textPrimary),
      ),
      subtitle: Text(
        effectiveOn ? subtitleActive : subtitleInactive,
        style: TextStyle(fontSize: 11.5, color: p.textSecondary),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    final appEnabled = widget.connection.appServiceEnabled;
    final mfgRaw = (_perms['manufacturer'] ?? '').toString().trim();
    final mfgLabel = mfgRaw.isEmpty
        ? 'Android Device'
        : '${mfgRaw[0].toUpperCase()}${mfgRaw.substring(1)}';

    final notifOk = _perms['notifications'] == true;
    final batteryOk = _perms['batteryUnrestricted'] == true;
    final overlayOk = _perms['overlay'] == true;
    final accessOk = _perms['accessibility'] == true;
    final screenCtrlOk = _perms['screenControl'] == true;
    final notifAccessOk = _perms['notificationAccess'] == true;
    final dndOk = _perms['dndAccess'] == true;
    final allFilesOk = _perms['allFilesAccess'] == true;

    final permItems = <_PermEntry>[
      _PermEntry('Notifications', 'Live connection status, transfers & camera approvals', Icons.notifications_active_rounded, notifOk, 'requestNotificationPermission'),
      _PermEntry('Notification & OTP Access', 'Sync phone notifications & auto-copy OTP codes to PC', Icons.mark_chat_read_rounded, notifAccessOk, 'openNotificationListenerSettings'),
      _PermEntry('Accessibility (Remote Touch)', 'Control phone screen directly from Windows mouse/keyboard', Icons.touch_app_rounded, screenCtrlOk, 'openAccessibilitySettings', optional: true),
      _PermEntry('Accessibility (Auto-Copy)', 'Auto-copy text from WhatsApp & other apps', Icons.accessibility_new_rounded, accessOk, 'openAccessibilitySettings', optional: true),
      _PermEntry('Display Over Other Apps', 'Background clipboard helper overlay', Icons.layers_rounded, overlayOk, 'openOverlaySettings', optional: true),
      _PermEntry('Battery Unrestricted', 'Prevents OS from killing background sync when locked', Icons.battery_charging_full_rounded, batteryOk, 'requestBatteryExemption'),
      _PermEntry('Auto-Start / Background Launch', 'Recommended on $mfgLabel for auto-connect after reboot', Icons.rocket_launch_rounded, batteryOk, 'openAutoStartSettings', optional: true, customStatus: 'Open Settings'),
      _PermEntry('All Files / Storage / Media', 'Browse phone storage & send large files over Wi-Fi/USB', Icons.folder_open_rounded, allFilesOk, 'openAllFilesAccessSettings'),
      _PermEntry('Phone, Calls & Call Logs', 'Incoming call popup caller ID & dialer sync', Icons.call_rounded, (_perms['phoneState'] == true) && (_perms['callLog'] == true), 'requestCompanionPermissions'),
      _PermEntry('Contacts', 'Resolve caller names on laptop incoming call popup', Icons.contacts_rounded, _perms['contacts'] == true, 'requestCompanionPermissions'),
      _PermEntry('SMS & MMS Messages', 'Read & reply to SMS/MMS threads from laptop', Icons.sms_rounded, _perms['sms'] == true || _perms['readSms'] == true, 'requestCompanionPermissions'),
      _PermEntry('Camera & Microphone', 'Use phone as Windows Virtual Camera after approval', Icons.videocam_rounded, _perms['camera'] == true, 'requestCompanionPermissions'),
      _PermEntry('Bluetooth / Nearby Devices', 'Auto-pair, Instant BT Hotspot & laptop call audio', Icons.bluetooth_connected_rounded, _perms['bluetooth'] == true, 'requestCompanionPermissions'),
      _PermEntry('Do Not Disturb Control', 'Toggle phone DND from laptop quick bar', Icons.do_not_disturb_on_rounded, dndOk, 'openDndSettings', optional: true),
      _PermEntry('Install Unknown Apps', 'Install in-app APK updates seamlessly', Icons.system_update_rounded, _perms['installUnknownApps'] == true, 'openInstallUnknownAppsSettings', optional: true),
    ];

    return LiquidGlassScaffold(
      appBar: LiquidGlassAppBar(
        title: 'Background Sync & Permissions',
        actions: [
          IconButton(
            tooltip: 'Refresh Status',
            onPressed: _refresh,
            icon: Icon(Icons.refresh_rounded, color: p.textPrimary),
          ),
        ],
      ),
      body: _loading
          ? Center(child: CircularProgressIndicator(color: p.primary))
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
              children: [
                // NEW: Android 13-16 Allow Restricted Settings unblock guide
                LiquidGlassCard(
                  padding: const EdgeInsets.all(15),
                  borderRadius: 18,
                  borderOverride: p.warning.withValues(alpha: 0.55),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.lock_open_rounded, color: p.warning, size: 21),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Allow Restricted Settings (Unblock Android Permissions)',
                              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: p.textPrimary),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Android 13–16 blocks Accessibility & Notification Access for sideloaded apps ("Restricted setting — For your security, this setting is currently unavailable"). Follow these steps to unblock:',
                        style: TextStyle(fontSize: 11.8, color: p.textSecondary, height: 1.35),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '1. Tap "Open All Connect App Info" below\n'
                        '2. Tap the 3 dots (⋮) in the top-right corner\n'
                        '3. Tap "Allow restricted settings"\n'
                        '4. Return here and enable the blocked permission!',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.textPrimary, height: 1.45),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: p.primary,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: () => _openRoute('openAppPermissionsSettings'),
                          icon: const Icon(Icons.app_settings_alt_rounded, size: 18),
                          label: const Text(
                            'Open All Connect App Info',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                // Restored & upgraded UPI Payment Unblock card (from v1.2.9 Permissions Hub)
                LiquidGlassCard(
                  padding: const EdgeInsets.all(15),
                  borderRadius: 18,
                  borderOverride: p.primary.withValues(alpha: 0.5),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.account_balance_wallet_rounded, color: p.primary, size: 21),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'UPI Payment Unblock (Fix GPay / PhonePe / Paytm Block)',
                              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: p.textPrimary),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'GPay, PhonePe, Paytm, BHIM, CRED & banking apps may block payments if Accessibility (Remote Touch / Auto-Copy), Display Over Other Apps, or Screen Sharing is active.',
                        style: TextStyle(fontSize: 11.8, color: p.textSecondary, height: 1.35),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '1. Tap a direct settings button below for the active blocker\n'
                        '2. Locate "All Connect" in that Android settings page\n'
                        '3. Turn OFF Accessibility (Remote Touch) or Display Over Other Apps\n'
                        '4. Return to GPay / PhonePe / Paytm and complete your payment safely!',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.textPrimary, height: 1.45),
                      ),
                      const SizedBox(height: 10),
                      SwitchListTile.adaptive(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: widget.connection.getBgPref('bg_upi_auto_pause'),
                        activeThumbColor: p.primary,
                        onChanged: appEnabled
                            ? (v) => widget.connection.setBgPref('bg_upi_auto_pause', v)
                            : null,
                        title: Text(
                          'Auto-Pause Mirror on UPI & Banking Apps',
                          style: TextStyle(fontSize: 12.8, fontWeight: FontWeight.w700, color: p.textPrimary),
                        ),
                        subtitle: Text(
                          'Automatically stops screen mirroring when opening GPay, PhonePe, Paytm, BHIM, Amazon Pay, CRED or bank apps',
                          style: TextStyle(fontSize: 11, color: p.textSecondary),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: () => _openRoute('openAccessibilitySettings'),
                            icon: const Icon(Icons.accessibility_new_rounded, size: 16),
                            label: const Text('Accessibility Settings'),
                          ),
                          FilledButton.tonalIcon(
                            onPressed: () => _openRoute('openOverlaySettings'),
                            icon: const Icon(Icons.layers_rounded, size: 16),
                            label: const Text('Display Over Apps'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _openRoute('openAppPermissionsSettings'),
                            icon: const Icon(Icons.settings_applications_rounded, size: 16),
                            label: const Text('App Info'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'BACKGROUND SYNC & SERVICES',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, letterSpacing: 1.0, color: p.textSecondary),
                ),
                const SizedBox(height: 8),
                LiquidGlassCard(
                  padding: EdgeInsets.zero,
                  borderRadius: 18,
                  child: Column(
                    children: [
                      _bgToggle(
                        p: p,
                        icon: Icons.wallpaper_rounded,
                        title: 'Live Wallpaper Sync',
                        subtitleActive: 'Active • Syncing phone wallpaper to Windows PC',
                        subtitleInactive: 'Requires All Files Access',
                        prefKey: 'bg_wallpaper_sync',
                        osGranted: allFilesOk,
                        appEnabled: appEnabled,
                        onOpenSettings: widget.connection.openAllFilesAccessSettings,
                      ),
                      Divider(height: 1, color: p.glassBorder.withValues(alpha: 0.3)),
                      _bgToggle(
                        p: p,
                        icon: Icons.notifications_none_rounded,
                        title: 'Persistent KeepAlive Service',
                        subtitleActive: 'Active • Keeps connection alive 24/7',
                        subtitleInactive: 'Tap to grant notification permission',
                        prefKey: 'bg_persistent_notif',
                        osGranted: notifOk,
                        appEnabled: appEnabled,
                        onOpenSettings: notifOk
                            ? widget.connection.openNotificationSettings
                            : widget.connection.requestNotificationPermission,
                      ),
                      Divider(height: 1, color: p.glassBorder.withValues(alpha: 0.3)),
                      _bgToggle(
                        p: p,
                        icon: Icons.battery_saver_rounded,
                        title: 'Unrestricted Battery',
                        subtitleActive: 'Active • OS will not kill background sync',
                        subtitleInactive: 'Tap to exempt All Connect',
                        prefKey: 'bg_battery_unrestricted',
                        osGranted: batteryOk,
                        appEnabled: appEnabled,
                        onOpenSettings: batteryOk
                            ? widget.connection.openBatterySettings
                            : widget.connection.requestBatteryExemption,
                      ),
                      Divider(height: 1, color: p.glassBorder.withValues(alpha: 0.3)),
                      _bgToggle(
                        p: p,
                        icon: Icons.mark_chat_unread_rounded,
                        title: 'Notification & OTP Listener',
                        subtitleActive: 'Active • Syncing alerts & auto-copying OTPs',
                        subtitleInactive: 'Tap to enable Notification Access',
                        prefKey: 'bg_notif_otp',
                        osGranted: notifAccessOk,
                        appEnabled: appEnabled,
                        onOpenSettings: widget.connection.openNotificationListenerSettings,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  'ALL ANDROID PERMISSIONS ($mfgLabel)',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, letterSpacing: 1.0, color: p.textSecondary),
                ),
                const SizedBox(height: 8),
                ...permItems.map((item) {
                  final color = item.granted
                      ? p.onlineColor
                      : (item.optional ? p.textSecondary : p.warning);
                  final badge = item.customStatus ??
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
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                      leading: CircleAvatar(
                        backgroundColor: color.withValues(alpha: 0.14),
                        child: Icon(item.icon, color: color, size: 20),
                      ),
                      title: Text(
                        item.title,
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.textPrimary),
                      ),
                      subtitle: Text(
                        item.subtitle,
                        style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                      ),
                      trailing: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: color.withValues(alpha: 0.4)),
                        ),
                        child: Text(
                          badge,
                          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: color),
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

  const _PermEntry(
    this.title,
    this.subtitle,
    this.icon,
    this.granted,
    this.method, {
    this.optional = false,
    this.customStatus,
  });
}
