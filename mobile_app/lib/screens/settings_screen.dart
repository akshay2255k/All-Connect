import 'package:flutter/material.dart';

import '../services/connection_service.dart';
import '../services/update_service.dart';
import '../theme/mobile_glass_theme.dart';
import 'about_screen.dart';
import 'additional_features_screen.dart';
import 'permissions_hub_screen.dart';
import 'updates_screen.dart';

class _FeatureItem {
  final String keyName;
  final String title;
  final String subtitle;
  final IconData icon;

  const _FeatureItem({
    required this.keyName,
    required this.title,
    required this.subtitle,
    required this.icon,
  });
}

const List<_FeatureItem> _allFeatures = [
  _FeatureItem(
    keyName: 'clipboard_sync',
    title: 'Clipboard Sync',
    subtitle: 'Sync copied text & images between phone and PC',
    icon: Icons.content_paste_rounded,
  ),
  _FeatureItem(
    keyName: 'link_handoff',
    title: 'Link Handoff',
    subtitle: 'Open shared phone links instantly in PC browser',
    icon: Icons.open_in_browser_rounded,
  ),
  _FeatureItem(
    keyName: 'file_sharing',
    title: 'Ultra-Fast File Sharing',
    subtitle: 'High-speed wireless file transfers',
    icon: Icons.bolt_rounded,
  ),
  _FeatureItem(
    keyName: 'wireless_mouse_keyboard',
    title: 'Wireless Mouse & Keyboard',
    subtitle: 'Use phone as touchpad and remote keyboard',
    icon: Icons.mouse_rounded,
  ),
  _FeatureItem(
    keyName: 'media_volume_control',
    title: 'Media & Volume Control',
    subtitle: 'Control playback, volume, and brightness',
    icon: Icons.volume_up_rounded,
  ),
  _FeatureItem(
    keyName: 'power_lock_control',
    title: 'Power & Lock Control',
    subtitle: 'Lock, sleep, restart, or shut down laptop',
    icon: Icons.power_settings_new_rounded,
  ),
  _FeatureItem(
    keyName: 'find_my_phone',
    title: 'Find My Phone',
    subtitle: 'Ring phone at full volume from laptop',
    icon: Icons.phonelink_ring_rounded,
  ),
  _FeatureItem(
    keyName: 'battery_alerts',
    title: 'Smart Battery Alerts',
    subtitle: 'Notify when phone or laptop is full or low',
    icon: Icons.battery_alert_rounded,
  ),
  _FeatureItem(
    keyName: 'macro_deck',
    title: 'Custom Macro Deck',
    subtitle: 'Execute custom shortcuts & app launchers on PC',
    icon: Icons.grid_view_rounded,
  ),
  _FeatureItem(
    keyName: 'remote_pc_on_phone',
    title: 'PC Screen on Phone',
    subtitle: 'View and control laptop screen from phone',
    icon: Icons.desktop_windows_rounded,
  ),
  _FeatureItem(
    keyName: 'remote_phone_on_pc',
    title: 'Phone Screen on PC',
    subtitle: 'View and control phone screen from laptop',
    icon: Icons.smartphone_rounded,
  ),
  _FeatureItem(
    keyName: 'sms_sync',
    title: 'SMS & Messages Inbox',
    subtitle: 'Browse & reply to phone SMS threads from laptop',
    icon: Icons.sms_rounded,
  ),
  _FeatureItem(
    keyName: 'universal_input',
    title: 'Universal Keyboard & Mouse',
    subtitle: 'Press Ctrl+Alt+P on laptop to control phone seamlessly',
    icon: Icons.keyboard_alt_rounded,
  ),
  _FeatureItem(
    keyName: 'proximity_auto_lock',
    title: 'Proximity Auto-Lock (Phone-as-Key)',
    subtitle: 'Auto-lock Windows when paired phone disconnects or walks away',
    icon: Icons.phonelink_lock_rounded,
  ),
  _FeatureItem(
    keyName: 'phone_camera',
    title: 'Phone Webcam (Windows Virtual Camera)',
    subtitle: 'Auto-stream phone camera when apps select All Connect Phone Camera on PC',
    icon: Icons.videocam_rounded,
  ),
  _FeatureItem(
    keyName: 'vlc_cinema_mode',
    title: 'VLC 4K Cinema Stream',
    subtitle: 'Auto-stream original 4K video & audio when VLC plays on PC (Local Wi-Fi & Global 5G Cloud)',
    icon: Icons.movie_filter_rounded,
  ),
  _FeatureItem(
    keyName: 'remote_pc_unlock',
    title: 'Biometric Boot & Lock Unlock',
    subtitle: 'Unlock Windows at Lock Screen or Cold Boot via phone fingerprint (LAN only)',
    icon: Icons.fingerprint_rounded,
  ),
];

class SettingsScreen extends StatefulWidget {
  final ConnectionService connection;

  const SettingsScreen({super.key, required this.connection});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  Map<String, dynamic> _perms = {};
  final UpdateService _updateService = UpdateService();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshPermissions();
    _updateService.checkForUpdates(silent: true);
  }

  @override
  void dispose() {
    _updateService.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshPermissions();
      if (widget.connection.appServiceEnabled) {
        widget.connection.syncPhoneWallpaperNow(force: true);
      }
    }
  }

  Future<void> _refreshPermissions() async {
    final data = await widget.connection.getBackgroundPermissionsStatus();
    if (!mounted) {
      return;
    }
    setState(() {
      _perms = data;
    });
  }

  Widget _buildPermissionToggleTile({
    required IconData icon,
    required String title,
    required String subtitleActive,
    required String subtitleInactive,
    required String prefKey,
    required bool osGranted,
    required bool appEnabled,
    required Future<void> Function() onOpenSystemSettings,
  }) {
    final prefOn = widget.connection.getBgPref(prefKey);
    final effectiveOn = prefOn && osGranted;
    final p = MobileGlassPalette.of(context);

    return SwitchListTile(
      value: effectiveOn,
      activeThumbColor: p.primary,
      onChanged: appEnabled
          ? (val) async {
              await widget.connection.setBgPref(prefKey, val);
              if (val && !osGranted) {
                await onOpenSystemSettings();
                await _refreshPermissions();
              } else if (!val) {
                if (mounted) {
                  ScaffoldMessenger.of(context)
                    ..hideCurrentSnackBar()
                    ..showSnackBar(
                      SnackBar(
                        content: Text('$title turned OFF'),
                        action: SnackBarAction(
                          label: 'OS Settings',
                          onPressed: () {
                            onOpenSystemSettings();
                          },
                        ),
                        duration: const Duration(seconds: 3),
                      ),
                    );
                }
              }
            }
          : null,
      secondary: IconButton(
        tooltip: 'Open Android Settings',
        onPressed: appEnabled
            ? () async {
                await onOpenSystemSettings();
                await _refreshPermissions();
              }
            : null,
        icon: Icon(
          icon,
          color: appEnabled && effectiveOn
              ? const Color(0xFF22C55E)
              : const Color(0xFF00D2B8),
        ),
      ),
      title: Text(
        title,
        style: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: Text(
        !appEnabled
            ? '${effectiveOn ? "Saved ON" : "Saved OFF"} • Paused while service is OFF'
            : (effectiveOn ? subtitleActive : subtitleInactive),
        style: TextStyle(
          fontSize: 12,
          color: p.textSecondary,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.connection,
      builder: (context, _) {
        final pc = widget.connection.pairedPc;
        final appEnabled = widget.connection.appServiceEnabled;
        final notifOk = _perms['notifications'] == true;
        final batteryOk = _perms['batteryUnrestricted'] == true;
        final overlayOk = _perms['overlay'] == true;
        final accessOk = _perms['accessibility'] == true;
        final screenCtrlOk = _perms['screenControl'] == true;
        final notifAccessOk = _perms['notificationAccess'] == true;
        final dndOk = _perms['dndAccess'] == true;
        final allFilesOk = _perms['allFilesAccess'] == true;

        final p = MobileGlassPalette.of(context);
        final themeCtrl = MobileThemeScope.of(context);
        final powerAccent = appEnabled ? p.primary : p.danger;

        return LiquidGlassScaffold(
          appBar: const LiquidGlassAppBar(title: 'Settings'),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              Text(
                'APPEARANCE',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                  color: p.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              LiquidGlassCard(
                padding: EdgeInsets.zero,
                borderRadius: 18,
                child: SwitchListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  value: themeCtrl.isDark,
                  activeThumbColor: p.primary,
                  onChanged: (dark) => themeCtrl.setDarkMode(dark),
                  secondary: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    transitionBuilder: (child, anim) =>
                        RotationTransition(turns: anim, child: child),
                    child: Container(
                      key: ValueKey(themeCtrl.isDark),
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: p.primary.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        themeCtrl.isDark
                            ? Icons.dark_mode_rounded
                            : Icons.light_mode_rounded,
                        color: p.primary,
                        size: 22,
                      ),
                    ),
                  ),
                  title: Text(
                    themeCtrl.isDark
                        ? 'Dark Liquid Glass'
                        : 'Light Liquid Glass',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                      color: p.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    themeCtrl.isDark
                        ? 'Smoked obsidian glass over custom wallpaper'
                        : 'Frosted silver-white glass over custom wallpaper',
                    style: TextStyle(
                      fontSize: 12,
                      color: p.textSecondary,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 22),
              Text(
                'MASTER POWER CONTROL',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                  color: p.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              LiquidGlassCard(
                padding: EdgeInsets.zero,
                borderRadius: 18,
                borderOverride: powerAccent.withValues(alpha: 0.45),
                child: SwitchListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  value: appEnabled,
                  activeThumbColor: p.primary,
                  onChanged: (val) async {
                    await widget.connection.setAppServiceEnabled(val);
                  },
                  secondary: Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: powerAccent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.power_settings_new_rounded,
                      color: powerAccent,
                      size: 22,
                    ),
                  ),
                  title: Row(
                    children: [
                      Flexible(
                        child: Text(
                          'All Connect Service',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                            color: p.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: (appEnabled ? p.onlineColor : p.danger)
                              .withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          appEnabled ? 'ON' : 'OFF',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: appEnabled ? p.onlineColor : p.danger,
                          ),
                        ),
                      ),
                    ],
                  ),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      appEnabled
                          ? 'Active • Turn OFF to stop every service & shut down app'
                          : 'Shut down • Turn ON to restart sync & background services',
                      style: TextStyle(
                        fontSize: 12,
                        color: p.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 24),
              Text(
                'ADDITIONAL',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                  color: p.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              LiquidGlassCard(
                padding: EdgeInsets.zero,
                borderRadius: 18,
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 6,
                  ),
                  leading: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: p.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.extension_rounded,
                      color: p.primary,
                    ),
                  ),
                  title: Text(
                    'Additional Features',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 15,
                      color: p.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    'Download optional feature packs & manage storage',
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    color: p.textSecondary,
                  ),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const AdditionalFeaturesScreen(),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 24),
              Text(
                'CONTROLS',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                  color: p.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              LiquidGlassCard(
                padding: EdgeInsets.zero,
                borderRadius: 18,
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 6,
                  ),
                  leading: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: p.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.tune_rounded,
                      color: p.primary,
                    ),
                  ),
                  title: Text(
                    'Feature Controller Settings',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 15,
                      color: p.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    'Turn individual features ON or OFF',
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    color: p.textSecondary,
                  ),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => FeatureControllerScreen(
                          connection: widget.connection,
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 24),
              Text(
                'BACKGROUND SYNC & PERMISSIONS',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                  color: p.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              if (widget.connection.deviceCapabilities['accessibility_remote_state'] == 'not_working' ||
                  widget.connection.deviceCapabilities['accessibility_autocopy_state'] == 'not_working') ...[
                LiquidGlassCard(
                  padding: const EdgeInsets.all(14),
                  borderRadius: 18,
                  borderOverride: p.warning.withValues(alpha: 0.55),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.warning_amber_rounded, color: p.warning, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Accessibility Recovery Needed',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: p.textPrimary,
                              ),
                            ),
                          ),
                          FilledButton.tonal(
                            onPressed: widget.connection.openAccessibilitySettings,
                            child: const Text('Fix Now', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Remote Control Accessibility paused after app update — open Accessibility Settings and toggle All Connect Remote Control OFF then ON. (For Android 13–15 sideloaded APKs, also check App Info → ⋮ → Allow restricted settings.)',
                        style: TextStyle(fontSize: 11.5, color: p.textSecondary, height: 1.35),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
              ],
              Opacity(
                opacity: appEnabled ? 1.0 : 0.55,
                child: LiquidGlassCard(
                  padding: EdgeInsets.zero,
                  borderRadius: 18,
                  child: Column(
                    children: [
                      _buildPermissionToggleTile(
                        icon: Icons.wallpaper_rounded,
                        title: 'Live Wallpaper (All Files Access)',
                        subtitleActive:
                            'Active • Syncing phone wallpaper to Windows PC',
                        subtitleInactive:
                            'OFF • Turn ON to sync phone wallpaper (requires All Files Access)',
                        prefKey: 'bg_wallpaper_sync',
                        osGranted: allFilesOk,
                        appEnabled: appEnabled,
                        onOpenSystemSettings:
                            widget.connection.openAllFilesAccessSettings,
                      ),
                      Divider(
                        height: 1,
                        color: Colors.white.withValues(alpha: 0.06),
                      ),
                      _buildPermissionToggleTile(
                        icon: Icons.notifications_none_rounded,
                        title: 'Persistent Notification',
                        subtitleActive: 'Active • Keeps connection alive',
                        subtitleInactive:
                            'OFF • Tap switch or icon to manage notification permission',
                        prefKey: 'bg_persistent_notif',
                        osGranted: notifOk,
                        appEnabled: appEnabled,
                        onOpenSystemSettings: () async {
                          if (notifOk) {
                            await widget.connection.openNotificationSettings();
                          } else {
                            await widget.connection
                                .requestNotificationPermission();
                          }
                        },
                      ),
                      Divider(
                        height: 1,
                        color: Colors.white.withValues(alpha: 0.06),
                      ),
                      _buildPermissionToggleTile(
                        icon: Icons.battery_saver_rounded,
                        title: 'Unrestricted Battery',
                        subtitleActive:
                            'Active • Prevents OS from killing background sync',
                        subtitleInactive:
                            'OFF • Tap switch or icon to change battery optimization',
                        prefKey: 'bg_battery_unrestricted',
                        osGranted: batteryOk,
                        appEnabled: appEnabled,
                        onOpenSystemSettings: () async {
                          if (batteryOk) {
                            await widget.connection.openBatterySettings();
                          } else {
                            await widget.connection.requestBatteryExemption();
                          }
                        },
                      ),
                      Divider(
                        height: 1,
                        color: Colors.white.withValues(alpha: 0.06),
                      ),
                      _buildPermissionToggleTile(
                        icon: Icons.layers_rounded,
                        title: 'Display Over Other Apps',
                        subtitleActive:
                            'Active • Supports background Phone -> PC copy',
                        subtitleInactive:
                            'OFF • Turn ON for background clipboard overlay',
                        prefKey: 'bg_overlay_copy',
                        osGranted: overlayOk,
                        appEnabled: appEnabled,
                        onOpenSystemSettings:
                            widget.connection.openOverlaySettings,
                      ),
                      Divider(
                        height: 1,
                        color: Colors.white.withValues(alpha: 0.06),
                      ),
                      _buildPermissionToggleTile(
                        icon: Icons.accessibility_new_rounded,
                        title: 'Auto-Copy Helper (Accessibility)',
                        subtitleActive:
                            'Active • Copies from WhatsApp & other apps automatically',
                        subtitleInactive:
                            'OFF • Enable All Connect Auto-Copy in Accessibility',
                        prefKey: 'bg_auto_copy',
                        osGranted: accessOk,
                        appEnabled: appEnabled,
                        onOpenSystemSettings:
                            widget.connection.openAccessibilitySettings,
                      ),
                      Divider(
                        height: 1,
                        color: Colors.white.withValues(alpha: 0.06),
                      ),
                      _buildPermissionToggleTile(
                        icon: Icons.touch_app_rounded,
                        title: 'Remote Screen Touch Control',
                        subtitleActive:
                            'Active • Control phone screen from Windows mouse',
                        subtitleInactive:
                            'OFF • Enable "All Connect Remote Control" in Accessibility',
                        prefKey: 'bg_remote_touch',
                        osGranted: screenCtrlOk,
                        appEnabled: appEnabled,
                        onOpenSystemSettings:
                            widget.connection.openAccessibilitySettings,
                      ),
                      Divider(
                        height: 1,
                        color: Colors.white.withValues(alpha: 0.06),
                      ),
                      _buildPermissionToggleTile(
                        icon: Icons.mark_chat_unread_rounded,
                        title: 'Notification & OTP Access',
                        subtitleActive:
                            'Active • Forwards notifications & auto-copies OTP to PC',
                        subtitleInactive:
                            'OFF • Enable Notification Listener to sync alerts & OTP',
                        prefKey: 'bg_notif_otp',
                        osGranted: notifAccessOk,
                        appEnabled: appEnabled,
                        onOpenSystemSettings:
                            widget.connection.openNotificationListenerSettings,
                      ),
                      Divider(
                        height: 1,
                        color: Colors.white.withValues(alpha: 0.06),
                      ),
                      _buildPermissionToggleTile(
                        icon: Icons.do_not_disturb_on_rounded,
                        title: 'Do Not Disturb Control Access',
                        subtitleActive:
                            'Active • Allows laptop to toggle DND on phone',
                        subtitleInactive:
                            'OFF • Turn ON to allow DND control from laptop',
                        prefKey: 'bg_dnd_control',
                        osGranted: dndOk,
                        appEnabled: appEnabled,
                        onOpenSystemSettings: widget.connection.openDndSettings,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              LiquidGlassCard(
                padding: EdgeInsets.zero,
                borderRadius: 18,
                borderOverride: p.primary.withValues(alpha: 0.35),
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: p.primary.withValues(alpha: 0.16),
                    child: Icon(
                      Icons.checklist_rtl_rounded,
                      color: p.primary,
                    ),
                  ),
                  title: Text(
                    'Permissions Hub (All Devices)',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    'Direct shortcuts to Battery, Auto-Start, Bluetooth, Files & more',
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    color: p.textSecondary,
                  ),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            PermissionsHubScreen(connection: widget.connection),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 12),
              LiquidGlassCard(
                padding: const EdgeInsets.all(14),
                borderRadius: 18,
                borderOverride: const Color(0xFF38BDF8).withValues(alpha: 0.35),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.account_balance_wallet_rounded,
                          color: Color(0xFF38BDF8),
                          size: 19,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'UPI / Google Pay Safe Mode',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: p.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Banking & UPI apps (GPay, PhonePe, Paytm) may block transactions if Accessibility Service is active on sideloaded apps. Core All Connect features work 100% without Accessibility — only Remote Touch uses it.',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: p.textSecondary,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerRight,
                      child: OutlinedButton.icon(
                        onPressed: () => widget.connection
                            .openPermissionSetting('openAccessibilitySettings'),
                        icon: const Icon(
                          Icons.accessibility_new_rounded,
                          size: 16,
                        ),
                        label: const Text(
                          'Accessibility Settings',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              Text(
                'SECURITY & DEVICE',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                  color: p.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              LiquidGlassCard(
                padding: EdgeInsets.zero,
                borderRadius: 18,
                child: Column(
                  children: [
                    ListTile(
                      leading: Icon(
                        Icons.shield_rounded,
                        color: p.primary,
                      ),
                      title: Text(
                        'Encryption',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        ),
                      ),
                      subtitle: Text(
                        'X25519 Key Exchange • AES-256-GCM',
                        style: TextStyle(fontSize: 12, color: p.textSecondary),
                      ),
                    ),
                    Divider(
                      height: 1,
                      color: Colors.white.withValues(alpha: 0.06),
                    ),
                    ListTile(
                      leading: Icon(
                        Icons.laptop_windows_rounded,
                        color: p.textSecondary,
                      ),
                      title: Text(
                        'Paired Laptop',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        ),
                      ),
                      subtitle: Text(
                        pc != null
                            ? '${pc.pcName} (${pc.ip}:${pc.port})'
                            : 'No device paired',
                        style: TextStyle(
                          fontSize: 12,
                          color: p.textSecondary,
                        ),
                      ),
                    ),
                    Divider(
                      height: 1,
                      color: p.glassBorder.withValues(alpha: 0.4),
                    ),
                    Builder(
                      builder: (context) {
                        final caps = widget.connection.deviceCapabilities;
                        final mfg = (caps['manufacturer'] ?? '').toString();
                        final model = (caps['model'] ?? '').toString();
                        final rom = (caps['rom_family'] ?? '').toString();
                        final ramMb = (caps['total_ram_mb'] as num?)?.toInt() ?? 0;
                        final tier = (caps['performance_tier'] ?? 'mid').toString();
                        final guidance = (caps['oem_guidance'] ?? '').toString();
                        final deviceTitle = [mfg, model].where((s) => s.isNotEmpty).join(' ');
                        final sub = [
                          if (deviceTitle.isNotEmpty) deviceTitle,
                          if (rom.isNotEmpty) rom,
                          if (ramMb > 0) '${(ramMb / 1024).toStringAsFixed(1)} GB RAM ($tier)',
                        ].join(' • ');
                        return ListTile(
                          leading: Icon(
                            Icons.auto_awesome_rounded,
                            color: p.primary,
                          ),
                          title: Text(
                            'Adaptive AI Profile',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: p.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            sub.isNotEmpty
                                ? (guidance.isNotEmpty ? '$sub\n$guidance' : sub)
                                : 'Tap Re-Scan to auto-configure this device',
                            style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                          ),
                          isThreeLine: guidance.isNotEmpty && sub.isNotEmpty,
                          trailing: TextButton.icon(
                            onPressed: () async {
                              await widget.connection.refreshDeviceCapabilities();
                              if (mounted) setState(() {});
                            },
                            icon: const Icon(Icons.refresh_rounded, size: 16),
                            label: const Text('Re-Scan'),
                          ),
                        );
                      },
                    ),
                    if (pc != null) ...[
                      Divider(
                        height: 1,
                        color: p.glassBorder.withValues(alpha: 0.4),
                      ),
                      ListTile(
                        leading: Icon(
                          Icons.fingerprint_rounded,
                          color: p.primary,
                        ),
                        title: Text(
                          'Re-enroll Biometric Unlock',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: p.textPrimary,
                          ),
                        ),
                        subtitle: Text(
                          widget.connection.unlockEnrolled
                              ? 'Reset hardware unlock key and re-approve on PC'
                              : 'Enroll this phone for Boot / Lock Screen unlock',
                          style: TextStyle(fontSize: 12, color: p.textSecondary),
                        ),
                        onTap: () async {
                          final messenger = ScaffoldMessenger.of(context);
                          messenger.showSnackBar(
                            const SnackBar(
                              content: Text('Confirm enrollment prompt on your PC...'),
                              duration: Duration(seconds: 2),
                            ),
                          );
                          final res = await widget.connection
                              .enrollBiometricUnlock(reset: true);
                          if (!context.mounted) return;
                          final msg = (res['message'] ??
                                  (res['ok'] == true
                                      ? 'Biometric unlock re-enrolled!'
                                      : 'Re-enrollment failed'))
                              .toString();
                          messenger.showSnackBar(
                            SnackBar(content: Text(msg)),
                          );
                        },
                      ),
                      Divider(
                        height: 1,
                        color: Colors.white.withValues(alpha: 0.06),
                      ),
                      if (widget.connection.pcBtMac.isNotEmpty) ...[
                        ListTile(
                          leading: Icon(
                            Icons.bluetooth_connected_rounded,
                            color: widget.connection.pcBtBonded
                                ? const Color(0xFF22C55E)
                                : const Color(0xFF38BDF8),
                          ),
                          title: Text(
                            'PC Bluetooth Auto-Pair',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: p.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            widget.connection.pcBtBonded
                                ? 'Bonded with ${widget.connection.pcBtName.isNotEmpty ? widget.connection.pcBtName : widget.connection.pcBtMac}'
                                : 'Tap to pair PC Bluetooth for Calls & Audio',
                            style: TextStyle(
                              fontSize: 12,
                              color: p.textSecondary,
                            ),
                          ),
                          trailing: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: (widget.connection.pcBtBonded
                                      ? const Color(0xFF22C55E)
                                      : const Color(0xFF38BDF8))
                                  .withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              widget.connection.pcBtBonded ? 'Bonded' : 'Pair',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: widget.connection.pcBtBonded
                                    ? const Color(0xFF22C55E)
                                    : const Color(0xFF38BDF8),
                              ),
                            ),
                          ),
                          onTap: () async {
                            final (_, msg) =
                                await widget.connection.pairPcBluetooth();
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text(msg)),
                              );
                            }
                          },
                        ),
                        Divider(
                          height: 1,
                          color: Colors.white.withValues(alpha: 0.06),
                        ),
                      ],
                      ListTile(
                        leading: const Icon(
                          Icons.delete_outline_rounded,
                          color: Colors.redAccent,
                        ),
                        title: const Text(
                          'Unpair Laptop',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: Colors.redAccent,
                          ),
                        ),
                        subtitle: Text(
                          'Remove saved keys and disconnect',
                          style: TextStyle(fontSize: 12, color: p.textSecondary),
                        ),
                        onTap: () async {
                          await widget.connection.unpair();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Laptop unpaired successfully'),
                              ),
                            );
                          }
                        },
                      ),
                    ],
                    Divider(
                      height: 1,
                      color: Colors.white.withValues(alpha: 0.06),
                    ),
                    ListenableBuilder(
                      listenable: _updateService,
                      builder: (context, _) {
                        final hasUpd = _updateService.hasUpdateAvailable;
                        return ListTile(
                          leading: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              const Icon(
                                Icons.system_update_rounded,
                                color: Color(0xFF00D2B8),
                              ),
                              if (hasUpd)
                                Positioned(
                                  right: -2,
                                  top: -2,
                                  child: Container(
                                    width: 9,
                                    height: 9,
                                    decoration: const BoxDecoration(
                                      color: Color(0xFF22C55E),
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          title: Text(
                            'Updates',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: p.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            hasUpd && _updateService.latestRelease != null
                                ? 'Update v${_updateService.latestRelease!.version} available'
                                : 'Check GitHub Releases for app updates',
                            style: TextStyle(
                              fontSize: 12,
                              color: hasUpd ? p.onlineColor : p.textSecondary,
                            ),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: p.textPrimary.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  'v${UpdateService.currentVersion}',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: p.textSecondary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.chevron_right_rounded,
                                color: p.textSecondary,
                              ),
                            ],
                          ),
                          onTap: () {
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => UpdatesScreen(
                                  updateService: _updateService,
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                    Divider(
                      height: 1,
                      color: Colors.white.withValues(alpha: 0.06),
                    ),
                    ListTile(
                      leading: Icon(
                        Icons.info_outline_rounded,
                        color: p.primary,
                      ),
                      title: Text(
                        'About All Connect',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        ),
                      ),
                      subtitle: Text(
                        'Features, permissions, privacy & developer info',
                        style: TextStyle(fontSize: 12, color: p.textSecondary),
                      ),
                      trailing: Icon(
                        Icons.chevron_right_rounded,
                        color: p.textSecondary,
                      ),
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                AboutScreen(connection: widget.connection),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Center(child: SocialLinksRow(connection: widget.connection)),
              const SizedBox(height: 14),
              LiquidGlassCard(
                padding: const EdgeInsets.all(14),
                borderRadius: 16,
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      color: p.textSecondary,
                      size: 20,
                    ),
                    const SizedBox(width: 12),
                    Text(
                      'All Connect • Version 1.2.7',
                      style: TextStyle(fontSize: 13, color: p.textPrimary),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class FeatureControllerScreen extends StatelessWidget {
  final ConnectionService connection;

  const FeatureControllerScreen({super.key, required this.connection});

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return ListenableBuilder(
      listenable: connection,
      builder: (context, _) {
        final isOnline = connection.isOnline;
        final appEnabled = connection.appServiceEnabled;

        return LiquidGlassScaffold(
          appBar: LiquidGlassAppBar(
            title: 'Feature Controller Settings',
            actions: [
              if (isOnline && appEnabled)
                IconButton(
                  tooltip: 'Sync Settings',
                  onPressed: connection.refreshSettings,
                  icon: Icon(Icons.refresh_rounded, color: p.textPrimary),
                ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
            children: [
              if (!appEnabled)
                LiquidGlassCard(
                  margin: const EdgeInsets.only(bottom: 14),
                  padding: const EdgeInsets.all(12),
                  borderRadius: 14,
                  borderOverride: p.danger.withValues(alpha: 0.45),
                  child: Row(
                    children: [
                      Icon(
                        Icons.power_off_rounded,
                        color: p.danger,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'All Connect is Powered OFF. All features and background services are stopped.',
                          style: TextStyle(fontSize: 13, color: p.textPrimary),
                        ),
                      ),
                    ],
                  ),
                )
              else if (!isOnline)
                LiquidGlassCard(
                  margin: const EdgeInsets.only(bottom: 14),
                  padding: const EdgeInsets.all(12),
                  borderRadius: 14,
                  borderOverride: p.warning.withValues(alpha: 0.45),
                  child: Row(
                    children: [
                      Icon(
                        Icons.wifi_off_rounded,
                        color: p.warning,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Connect to your laptop to toggle features ON or OFF.',
                          style: TextStyle(fontSize: 13, color: p.textPrimary),
                        ),
                      ),
                    ],
                  ),
                ),
              ..._allFeatures.map((item) {
                final enabled =
                    appEnabled && (connection.toggles[item.keyName] ?? false);

                return LiquidGlassCard(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: EdgeInsets.zero,
                  enableBlur: false,
                  borderRadius: 16,
                  child: SwitchListTile(
                    value: enabled,
                    activeThumbColor: p.primary,
                    onChanged: isOnline && appEnabled
                        ? (val) => connection.setFeatureToggle(item.keyName, val)
                        : null,
                    secondary: Icon(
                      item.icon,
                      color: isOnline && appEnabled && enabled
                          ? p.primary
                          : p.textSecondary,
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
                        fontSize: 12,
                        color: p.textSecondary,
                      ),
                    ),
                  ),
                );
              }),
            ],
          ),
        );
      },
    );
  }
}
