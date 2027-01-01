import 'package:flutter/material.dart';

import '../dynamic_packs/dynamic_slot_host.dart';
import '../services/connection_service.dart';
import '../services/update_service.dart';
import '../theme/mobile_glass_theme.dart';
import 'about_screen.dart';
import 'adaptive_ai_profile_screen.dart';
import 'additional_features_screen.dart';
import 'background_permissions_screen.dart';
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
    keyName: 'notifications_sync',
    title: 'Notifications Sync',
    subtitle: 'Mirror phone notifications & direct replies to Windows',
    icon: Icons.notifications_active_rounded,
  ),
  _FeatureItem(
    keyName: 'auto_otp_copy',
    title: 'Auto-OTP Copy',
    subtitle: 'Detect OTP codes & copy them to Windows clipboard',
    icon: Icons.password_rounded,
  ),
  _FeatureItem(
    keyName: 'companion_side_panel',
    title: 'Companion Side Panel',
    subtitle: 'Quick right-edge Windows glass drawer (Ctrl+Alt+A)',
    icon: Icons.dock_rounded,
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
  final UpdateService _updateService = UpdateService.instance;
  Map<String, dynamic> _upiPerms = const {};
  bool _disablingUpiAccess = false;
  bool _reEnrolling = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _updateService.checkForUpdates(silent: true);
    _refreshUpiStatus();
  }

  Future<void> _refreshUpiStatus() async {
    final map = await widget.connection.getPermissionsStatus();
    if (!mounted) return;
    setState(() => _upiPerms = map);
  }

  Widget _upiChip(MobileGlassPalette p, String label, bool isOn) {
    final color = isOn ? p.warning : p.onlineColor;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(
        '$label: ${isOn ? 'ON' : 'OFF'}',
        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: color),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshUpiStatus();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.connection,
      builder: (context, _) {
        final pc = widget.connection.pairedPc;
        final appEnabled = widget.connection.appServiceEnabled;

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
              const SizedBox(height: 16),
              // Top-level UPI Payment Unblock Card (NO second Master OFF button here!)
              LiquidGlassCard(
                padding: const EdgeInsets.all(15),
                borderRadius: 18,
                borderOverride: p.warning.withValues(alpha: 0.5),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.account_balance_wallet_rounded, color: p.warning, size: 21),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Fix UPI Payment Block (GPay / PhonePe / Paytm)',
                            style: TextStyle(
                              fontSize: 13.8,
                              fontWeight: FontWeight.w800,
                              color: p.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _upiChip(p, 'Auto-Copy', _upiPerms['accessibility'] == true),
                        _upiChip(p, 'Remote Control', _upiPerms['screenControl'] == true),
                        _upiChip(p, 'Overlay', _upiPerms['overlay'] == true),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '1. Tap "1-Click OFF: Auto-Copy & Remote Control" below to turn OFF both All Connect Auto-Copy and All Connect Remote Control instantly.\n'
                      '2. Tap "Open Display Over Apps" below and turn OFF Allow display over other apps for All Connect.\n'
                      '3. Turn OFF the Master Switch at the top of Settings to fully stop and close All Connect.\n'
                      '4. Pay normally in GPay / PhonePe / Paytm — no phone restart needed! (Re-open All Connect and turn Master ON after payment.)',
                      style: TextStyle(
                        fontSize: 11.8,
                        fontWeight: FontWeight.w600,
                        color: p.textPrimary,
                        height: 1.42,
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: p.primary,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: _disablingUpiAccess
                            ? null
                            : () async {
                                setState(() => _disablingUpiAccess = true);
                                try {
                                  final res = await widget.connection
                                      .disableAllConnectAccessibility();
                                  await Future<void>.delayed(
                                    const Duration(milliseconds: 350),
                                  );
                                  await _refreshUpiStatus();
                                  if (!context.mounted) return;
                                  final rem = (res['remaining'] as num?)?.toInt() ?? 0;
                                  if (rem > 0) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          'Opening Accessibility Settings to turn off remaining service...',
                                        ),
                                      ),
                                    );
                                    await widget.connection.openPermissionSetting(
                                      'openAccessibilitySettings',
                                    );
                                  } else {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          'Auto-Copy & Remote Control turned OFF instantly!',
                                        ),
                                      ),
                                    );
                                  }
                                } finally {
                                  if (mounted) {
                                    setState(() => _disablingUpiAccess = false);
                                  }
                                }
                              },
                        icon: const Icon(Icons.power_off_rounded, size: 17),
                        label: const Text(
                          '1-Click OFF: Auto-Copy & Remote Control',
                          style: TextStyle(fontSize: 12.2, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.tonalIcon(
                          onPressed: () async {
                            await widget.connection.openPermissionSetting('openOverlaySettings');
                            Future<void>.delayed(const Duration(milliseconds: 700), _refreshUpiStatus);
                          },
                          icon: const Icon(Icons.layers_rounded, size: 16),
                          label: const Text('Open Display Over Apps'),
                        ),
                        TextButton.icon(
                          onPressed: () async {
                            await widget.connection.openPermissionSetting('openAccessibilitySettings');
                            Future<void>.delayed(const Duration(milliseconds: 700), _refreshUpiStatus);
                          },
                          icon: const Icon(Icons.accessibility_new_rounded, size: 16),
                          label: const Text('Open Accessibility Settings'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              Text(
                'PERFORMANCE',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                  color: p.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              LiquidGlassCard(
                padding: const EdgeInsets.all(14),
                borderRadius: 18,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: p.primary.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(11),
                          ),
                          child: Icon(Icons.speed_rounded, color: p.primary, size: 20),
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'AI Auto',
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w700,
                                  color: p.textPrimary,
                                ),
                              ),
                              Text(
                                widget.connection.performanceAuto
                                    ? 'AI Active: ${widget.connection.effectivePerformanceMode.toUpperCase()}'
                                    : 'Manual: ${widget.connection.manualPerformanceMode.toUpperCase()}',
                                style: TextStyle(fontSize: 12, color: p.textSecondary),
                              ),
                            ],
                          ),
                        ),
                        Switch.adaptive(
                          value: widget.connection.performanceAuto,
                          activeThumbColor: p.primary,
                          onChanged: (auto) =>
                              widget.connection.setPerformanceMode(auto: auto),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(
                            value: 'quiet',
                            label: Text('Quiet', style: TextStyle(fontSize: 12)),
                            icon: Icon(Icons.eco_rounded, size: 16),
                          ),
                          ButtonSegment(
                            value: 'balanced',
                            label: Text('Balanced', style: TextStyle(fontSize: 12)),
                            icon: Icon(Icons.balance_rounded, size: 16),
                          ),
                          ButtonSegment(
                            value: 'performance',
                            label: Text('Performance', style: TextStyle(fontSize: 11.5)),
                            icon: Icon(Icons.bolt_rounded, size: 16),
                          ),
                        ],
                        selected: {
                          const {'quiet', 'balanced', 'performance'}.contains(
                            (widget.connection.performanceAuto
                                    ? widget.connection.effectivePerformanceMode
                                    : widget.connection.manualPerformanceMode)
                                .toLowerCase(),
                          )
                              ? (widget.connection.performanceAuto
                                      ? widget.connection.effectivePerformanceMode
                                      : widget.connection.manualPerformanceMode)
                                  .toLowerCase()
                              : 'balanced',
                        },
                        onSelectionChanged: (sel) {
                          if (sel.isNotEmpty) {
                            widget.connection.setPerformanceMode(
                              auto: false,
                              mode: sel.first,
                            );
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              MobileDynamicSlotHost(
                slot: MobileMountSlots.settingsSection,
                connection: widget.connection,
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
              LiquidGlassCard(
                padding: EdgeInsets.zero,
                borderRadius: 18,
                borderOverride: p.primary.withValues(alpha: 0.35),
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
                      Icons.verified_user_rounded,
                      color: p.primary,
                    ),
                  ),
                  title: Text(
                    'Background Sync & Permissions',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 15,
                      color: p.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    'All sync services, OS permissions & Allow Restricted Settings guide',
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    color: p.textSecondary,
                  ),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => BackgroundSyncPermissionsScreen(
                          connection: widget.connection,
                        ),
                      ),
                    );
                  },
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
                    ListTile(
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
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: p.primary.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '${widget.connection.performanceAuto ? "AI Auto" : "Manual"} • ${widget.connection.effectivePerformanceMode.toUpperCase()}',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: p.primary,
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
                            builder: (_) => AdaptiveAiProfileScreen(
                              connection: widget.connection,
                            ),
                          ),
                        );
                      },
                    ),
                    if (pc != null) ...[
                      if (widget.connection.isPhoneFeatureVisible('biometric_unlock_prompt')) ...[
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
                          onTap: _reEnrolling
                              ? null
                              : () async {
                                  setState(() => _reEnrolling = true);
                                  final messenger = ScaffoldMessenger.of(context);
                                  try {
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
                                  } finally {
                                    if (mounted) {
                                      setState(() => _reEnrolling = false);
                                    }
                                  }
                                },
                        ),
                      ],
                      Divider(
                        height: 1,
                        color: Colors.white.withValues(alpha: 0.06),
                      ),
                      if (widget.connection.pcBtMac.isNotEmpty &&
                          widget.connection.isPhoneFeatureVisible('bluetooth_pairing_ui')) ...[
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
                          final confirm = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: const Text('Unpair Laptop?'),
                              content: const Text(
                                'This will remove saved encryption keys and disconnect from your laptop.',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.of(ctx).pop(false),
                                  child: const Text('Cancel'),
                                ),
                                FilledButton(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: Colors.redAccent,
                                  ),
                                  onPressed: () => Navigator.of(ctx).pop(true),
                                  child: const Text('Unpair'),
                                ),
                              ],
                            ),
                          );
                          if (confirm != true) return;
                          await widget.connection.unpair();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Laptop unpaired successfully'),
                              ),
                            );
                            Navigator.of(context).popUntil((route) => route.isFirst);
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
                      'All Connect • Version ${UpdateService.currentVersion}',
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
              ..._allFeatures.where((item) {
                if (item.keyName == 'sms_sync') {
                  return connection.isPhoneFeatureVisible('calls_and_sms');
                }
                if (item.keyName == 'phone_camera') {
                  return connection.isPhoneFeatureVisible('camera_tools');
                }
                if (item.keyName == 'remote_pc_unlock') {
                  return connection.isPhoneFeatureVisible('biometric_unlock_prompt');
                }
                return true;
              }).map((item) {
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
