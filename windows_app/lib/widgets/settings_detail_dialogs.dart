import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/windows_glass_theme.dart';
import 'glass_widgets.dart';

typedef SettingsIpcSender = Future<dynamic> Function(
  Map<String, dynamic> payload, {
  Duration timeout,
});

/// Dedicated full-details window for Adaptive AI Auto-Configure (ZERO omitted details).
Future<void> showAdaptiveAiDetailsDialog({
  required BuildContext context,
  required WindowsGlassThemeData theme,
  required SettingsIpcSender sendIpc,
  required Map<String, dynamic> initialProfile,
  required String connectionMode,
  required String securityMode,
  required Map<String, dynamic> phoneState,
  required void Function(Map<String, dynamic> profile) onProfileUpdated,
  required void Function(String message) onBanner,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => _AdaptiveAiDetailsDialog(
      theme: theme,
      sendIpc: sendIpc,
      initialProfile: initialProfile,
      connectionMode: connectionMode,
      securityMode: securityMode,
      phoneState: phoneState,
      onProfileUpdated: onProfileUpdated,
      onBanner: onBanner,
    ),
  );
}

class _AdaptiveAiDetailsDialog extends StatefulWidget {
  final WindowsGlassThemeData theme;
  final SettingsIpcSender sendIpc;
  final Map<String, dynamic> initialProfile;
  final String connectionMode;
  final String securityMode;
  final Map<String, dynamic> phoneState;
  final void Function(Map<String, dynamic> profile) onProfileUpdated;
  final void Function(String message) onBanner;

  const _AdaptiveAiDetailsDialog({
    required this.theme,
    required this.sendIpc,
    required this.initialProfile,
    required this.connectionMode,
    required this.securityMode,
    required this.phoneState,
    required this.onProfileUpdated,
    required this.onBanner,
  });

  @override
  State<_AdaptiveAiDetailsDialog> createState() =>
      _AdaptiveAiDetailsDialogState();
}

class _AdaptiveAiDetailsDialogState extends State<_AdaptiveAiDetailsDialog> {
  late Map<String, dynamic> _profile;
  Map<String, dynamic> _ml = const {};
  Map<String, dynamic> _contextState = const {};
  Map<String, dynamic> _perf = const {};
  Map<String, bool> _options = {};
  List<Map<String, dynamic>> _timeline = const [];
  Map<String, dynamic> _pcFeatureVisibility = const {};
  List<String> _autoAppliedOpts = const [];
  List<Map<String, dynamic>> _hiddenFeatures = const [];
  bool _showHiddenFeatures = false;
  bool _loading = true;
  bool _rescanning = false;
  bool _cleaning = false;
  late Map<String, dynamic> _phoneState;

  @override
  void initState() {
    super.initState();
    _profile = Map<String, dynamic>.from(widget.initialProfile);
    _phoneState = Map<String, dynamic>.from(widget.phoneState);
    unawaited(_loadDetails());
  }

  Future<void> _loadDetails() async {
    final resp = await widget.sendIpc({'action': 'get_adaptive_ai_details'});
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      setState(() {
        if (resp['profile'] is Map) {
          _profile = Map<String, dynamic>.from(resp['profile'] as Map);
          widget.onProfileUpdated(_profile);
        }
        if (resp['ml'] is Map) {
          _ml = Map<String, dynamic>.from(resp['ml'] as Map);
        }
        if (resp['context'] is Map) {
          _contextState = Map<String, dynamic>.from(resp['context'] as Map);
        }
        if (resp['performance'] is Map) {
          _perf = Map<String, dynamic>.from(resp['performance'] as Map);
        }
        if (resp['options'] is Map) {
          final next = <String, bool>{};
          (resp['options'] as Map).forEach((k, v) => next[k.toString()] = v == true);
          _options = next;
        }
        if (resp['pc_feature_visibility'] is Map) {
          _pcFeatureVisibility = Map<String, dynamic>.from(resp['pc_feature_visibility'] as Map);
        } else if (_profile['pc_feature_visibility'] is Map) {
          _pcFeatureVisibility = Map<String, dynamic>.from(_profile['pc_feature_visibility'] as Map);
        }
        final rawAuto = resp['auto_applied_optimizations'] ?? _profile['auto_applied_optimizations'];
        if (rawAuto is List) {
          _autoAppliedOpts = rawAuto.map((e) => e.toString()).toList();
        }
        final rawHidden = resp['hidden_features'] ?? _profile['hidden_features'];
        if (rawHidden is List) {
          _hiddenFeatures = rawHidden
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
        if (resp['timeline'] is List) {
          _timeline = (resp['timeline'] as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
        if (resp['phone_state'] is Map) {
          _phoneState = Map<String, dynamic>.from(resp['phone_state'] as Map);
        }
        _loading = false;
      });
    } else {
      setState(() => _loading = false);
    }
  }

  Future<void> _toggleOption(String key, bool val) async {
    final prev = _options[key] ?? false;
    setState(() => _options[key] = val);
    try {
      final resp = await widget.sendIpc({
        'action': 'set_adaptive_ai_option',
        'option': key,
        'enabled': val,
      });
      if (!mounted) return;
      if (resp is Map && resp['ok'] == true) {
        unawaited(_loadDetails());
      } else {
        setState(() => _options[key] = prev);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _options[key] = prev);
      }
    }
  }

  String _activeModeLabel() {
    if (_contextState['game_mode_active'] == true) {
      return 'Gaming (${_contextState['game_name'] ?? 'Active'})';
    }
    if (_contextState['cinema_mode_active'] == true) return 'Cinema Focus';
    if (_contextState['meeting_mode_active'] == true) return 'Meeting Focus';
    if (_contextState['coding_focus_active'] == true) return 'Coding / Study';
    if (_contextState['deep_idle_active'] == true) return 'Deep Idle';
    if (_contextState['night_profile_active'] == true) return 'Night Profile';
    return 'Balanced';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final pc = _profile['pc'] is Map
        ? Map<String, dynamic>.from(_profile['pc'] as Map)
        : const <String, dynamic>{};
    final optPlan = _profile['optimization_plan'] is Map
        ? Map<String, dynamic>.from(_profile['optimization_plan'] as Map)
        : const <String, dynamic>{};
    final perfAuto = _perf['auto'] != false;
    final effMode = (_perf['effective_mode'] ?? 'balanced').toString().toUpperCase();

    final batEta = _ml['battery_eta'] is Map ? _ml['battery_eta'] as Map : const {};
    final netDrop = _ml['network_drop'] is Map ? _ml['network_drop'] as Map : const {};
    final notifNb = _ml['notif_importance'] is Map ? _ml['notif_importance'] as Map : const {};
    final prewarm = _ml['feature_prewarmer'] is Map ? _ml['feature_prewarmer'] as Map : const {};
    final bandit = _ml['mirror_bandit'] is Map ? _ml['mirror_bandit'] as Map : const {};
    final thermal = _ml['thermal_slope'] is Map ? _ml['thermal_slope'] as Map : const {};
    final intr = _ml['intrusion_scorer'] is Map ? _ml['intrusion_scorer'] as Map : const {};
    final inpFilt = _ml['input_filter'] is Map ? _ml['input_filter'] as Map : const {};

    final phoneBat = _phoneState['battery_percent'];
    final phoneTemp = _phoneState['battery_temp_c'];
    final phoneAi = _contextState['phone_ai'] is Map
        ? Map<String, dynamic>.from(_contextState['phone_ai'] as Map)
        : (_phoneState['phone_ai'] is Map
            ? Map<String, dynamic>.from(_phoneState['phone_ai'] as Map)
            : const <String, dynamic>{});
    final powerProf = _contextState['power_display_profile'] is Map
        ? Map<String, dynamic>.from(_contextState['power_display_profile'] as Map)
        : const <String, dynamic>{};
    final linkSug = _contextState['last_link_suggestion'] is Map
        ? Map<String, dynamic>.from(_contextState['last_link_suggestion'] as Map)
        : const <String, dynamic>{};
    final phoneNetGen = (phoneAi['network_gen'] ?? 'wifi').toString().toUpperCase();
    final phoneDataSaver = phoneAi['data_saver_4g_active'] == true;
    final winSize = MediaQuery.sizeOf(context);

    return Dialog(
      backgroundColor: Colors.transparent,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: (winSize.width * 0.88).clamp(320.0, 720.0),
          maxHeight: (winSize.height * 0.88).clamp(320.0, 660.0),
        ),
        child: GlassContainer(
          theme: widget.theme,
          strong: true,
          borderRadius: 22,
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.auto_awesome_rounded, color: cs.primary, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Adaptive AI Auto-Configure',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: cs.onSurface),
                        ),
                        Text(
                          '${_activeModeLabel()} • ${perfAuto ? "AI Auto ($effMode)" : "Manual ($effMode)"} • Health ${optPlan['health_score'] ?? 100}%',
                          style: TextStyle(fontSize: 11.5, color: cs.primary, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _rescanning
                        ? null
                        : () async {
                            setState(() => _rescanning = true);
                            try {
                              final resp = await widget.sendIpc({'action': 'rescan_adaptive_profile'});
                              if (!mounted) return;
                              if (resp is Map && resp['profile'] is Map) {
                                widget.onProfileUpdated(Map<String, dynamic>.from(resp['profile'] as Map));
                                widget.onBanner('Adaptive AI device scan updated');
                              }
                              final statusResp = await widget.sendIpc({'action': 'get_status'});
                              if (mounted && statusResp is Map && statusResp['phone_state'] is Map) {
                                setState(() {
                                  _phoneState = Map<String, dynamic>.from(statusResp['phone_state'] as Map);
                                });
                              }
                              await _loadDetails();
                            } finally {
                              if (mounted) {
                                setState(() => _rescanning = false);
                              }
                            }
                          },
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: Text(_rescanning ? 'Scanning...' : 'Re-Scan'),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const Divider(height: 18),
              if (_loading)
                const Expanded(child: Center(child: CircularProgressIndicator()))
              else
                Expanded(
                  child: ListView(
                    children: [
                      _sectionBox(
                        cs,
                        title: 'Live AI Status & Connection Route',
                        rows: [
                          ('Active AI Mode', _activeModeLabel()),
                          ('VLC Full-Screen Hibernation', _contextState['vlc_fullscreen_hibernate'] == true ? 'ACTIVE (Peak Low-Power Mode)' : 'Standby'),
                          ('Laptop 20% Battery Standby', _contextState['laptop_battery_standby'] == true ? 'PAUSED (Auto-resumes at 21%)' : 'Normal'),
                          ('Phone Game Full-Stop', _contextState['phone_game_mode_suspended'] == true ? 'Phone Gaming — Paused (${_contextState['phone_game_package'] ?? 'Game'})' : 'Standby'),
                          ('Performance Tier', perfAuto ? 'AI Auto → $effMode' : 'Manual → $effMode'),
                          ('Connection Route', '${widget.connectionMode.toUpperCase()} • ${widget.securityMode}'),
                          ('RTT / Jitter / Drop Risk', '${netDrop['ewma_rtt_ms'] ?? 0} ms / ${netDrop['ewma_jitter_ms'] ?? 0} ms / ${(((netDrop['drop_risk_score'] as num?) ?? 0) * 100).round()}%'),
                          ('Public Wi-Fi Shield', _contextState['public_wifi_active'] == true ? 'Active (Strict Crypto)' : 'Trusted / Private LAN'),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _sectionBox(
                        cs,
                        title: 'Hardware Profile & Live Telemetry',
                        rows: [
                          ('PC', '${pc['manufacturer'] ?? 'Windows PC'} ${pc['model'] ?? ''} • ${pc['os_label'] ?? ''}'),
                          ('CPU / RAM / GPU', '${optPlan['cpu_percent'] ?? 0}% CPU • ${optPlan['ram_percent'] ?? 0}% RAM • ${pc['gpu_name'] ?? 'Integrated'}'),
                          ('OEM Audio Stacks', ((pc['oem_audio_stacks'] as List?)?.join(', ').isNotEmpty == true) ? (pc['oem_audio_stacks'] as List).join(', ') : 'Standard Windows Audio'),
                          ('Phone Battery & Temp', '${phoneBat ?? '--'}%${_phoneState['is_charging'] == true ? ' (Charging)' : ''} • ${phoneTemp is num && phoneTemp > 0 ? '${phoneTemp.toStringAsFixed(1)}°C' : '--°C'}'),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _sectionBox(
                        cs,
                        title: 'Universal Device Compatibility & Auto-Adaptation',
                        rows: [
                          (
                            'PC Form / OEM / Tier',
                            '${pc['oem_brand'] ?? pc['manufacturer'] ?? 'Windows PC'} • ${pc['has_battery'] == false ? 'Desktop PC' : 'Laptop'} • ${(optPlan['tier'] ?? 'balanced').toString().toUpperCase()}',
                          ),
                          (
                            'RAM / GPU / Display',
                            '${pc['total_ram_gb'] ?? ((pc['ram_mb'] is num) ? ((pc['ram_mb'] as num) / 1024).toStringAsFixed(1) : '--')} GB • ${pc['gpu_vendor'] ?? 'auto'} (${pc['gpu_tier'] ?? 'integrated'}) • ${pc['screen_w'] ?? '--'}×${pc['screen_h'] ?? '--'} @ ${pc['dpi_scale_pct'] ?? 100}%',
                          ),
                          (
                            'Radios / Audio Stack',
                            'BT: ${pc['has_pc_bluetooth'] == false ? 'Not Detected' : 'Ready'} • Wi-Fi: ${pc['has_pc_wifi'] == false ? 'Off' : 'Ready'} • ${((pc['oem_audio_stacks'] as List?)?.isNotEmpty == true) ? (pc['oem_audio_stacks'] as List).join(', ') : 'Standard Windows Audio'}',
                          ),
                          (
                            'Connected Phone',
                            _profile['phone'] is Map && (_profile['phone'] as Map).isNotEmpty
                                ? '${(_profile['phone'] as Map)['manufacturer'] ?? 'Android'} ${(_profile['phone'] as Map)['model'] ?? ''} • SDK ${(_profile['phone'] as Map)['sdk_int'] ?? '--'} • ${((_profile['phone'] as Map)['performance_tier'] ?? 'mid').toString().toUpperCase()}'
                                : 'Pending phone capability sync',
                          ),
                          (
                            'AI Auto-Applied',
                            _autoAppliedOpts.isEmpty
                                ? 'Standard balanced profile active'
                                : '• ${_autoAppliedOpts.join('\n• ')}',
                          ),
                          (
                            'Auto-Hidden Features',
                            _hiddenFeatures.isEmpty
                                ? 'None — all supported hardware features unlocked'
                                : _hiddenFeatures
                                    .map((h) => '• ${h['label'] ?? h['key']}: ${h['reason'] ?? ''}')
                                    .join('\n'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      SwitchListTile.adaptive(
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                        title: const Text(
                          'Show Unsupported / Hidden Features',
                          style: TextStyle(fontSize: 12.2, fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          'Diagnostic toggle to inspect controls auto-hidden for this PC/phone',
                          style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                        ),
                        value: _showHiddenFeatures,
                        onChanged: (v) => setState(() => _showHiddenFeatures = v),
                      ),
                      const SizedBox(height: 10),
                      _sectionBox(
                        cs,
                        title: 'All 10 On-Device ML Modules (100% Offline)',
                        rows: [
                          ('1. Battery ETA Regressor', 'Phone→80%: ${batEta['phone_eta_to_80_min'] ?? '--'}m • Phone→20%: ${batEta['phone_eta_to_20_min'] ?? '--'}m • Laptop→80%: ${batEta['laptop_eta_to_80_min'] ?? '--'}m • Laptop→20%: ${batEta['laptop_eta_to_20_min'] ?? '--'}m'),
                          ('2. Network Drop Predictor', 'Risk ${(((netDrop['drop_risk_score'] as num?) ?? 0) * 100).round()}% • Pre-arm backup: ${netDrop['prearm_backup'] == true ? "YES" : "No"} (${netDrop['reason'] ?? "Stable"})'),
                          ('3. Notification Importance NB', '${notifNb['important_samples'] ?? 0} important / ${notifNb['noise_samples'] ?? 0} noise • Vocab ${notifNb['vocab_size'] ?? 0}'),
                          ('4. Clipboard Intent + 60s OTP', _options['otp_auto_clear_60s'] == true ? 'Auto-clears OTP & secrets after 60s' : 'Auto-clear disabled'),
                          ('5. Feature Pre-warmer (Markov)', 'Next predicted: ${prewarm['predicted_feature'] ?? 'mirror'} (${(((prewarm['probability'] as num?) ?? 0) * 100).round()}%)'),
                          ('6. 4K Mirror Quality Bandit', 'LAN: ${bandit['lan'] ?? 'auto'} • Hotspot: ${bandit['hotspot'] ?? 'auto'} • Cloud: ${bandit['cloud'] ?? 'auto'}'),
                          ('7. Thermal Slope Guard', '${thermal['slope_c_per_min'] ?? 0.0} °C/min • Trim: ${thermal['trim_recommended'] == true ? "Recommended" : "Normal"}'),
                          ('8. Smart File Auto-Sorter', _options['smart_file_auto_sort'] == true ? 'Auto-sort ON (7 folders + SHA-256 dup guard)' : 'Ready (off by default; SHA-256 dup guard)'),
                          ('9. Behavioral Intrusion Scorer', 'Risk ${(((intr['risk_score'] as num?) ?? 0) * 100).round()}% • ${intr['flagged'] == true ? "FLAGGED" : "Normal"}'),
                          ('10. False-Trigger Input Filter', 'Suppressed: ${inpFilt['suppressed_count'] ?? 0} • Disconnect debounce: ${inpFilt['debounce_disconnect_sec'] ?? 3.0}s'),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _sectionBox(
                        cs,
                        title: 'Two-Way Smart Battery Health Alerts',
                        rows: [
                          ('Phone → Laptop', 'Discharging: 20% • Charging: 75%, 80%, 85%, 90%, 100% (once/cycle)'),
                          ('Laptop → Phone', 'Discharging: 20% • Charging: 70%, 80%, 90%, 100% (once/cycle)'),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _sectionBox(
                        cs,
                        title: '5 Smart Laptop AI Modules (Live Status)',
                        rows: [
                          ('1. Smart Power & Display', '${powerProf['label'] ?? '4K Ultra (2160p)'} (${powerProf['animations'] ?? 'full'} UI)'),
                          ('2. Screen-Share Privacy Shield', _contextState['screen_share_active'] == true ? 'ACTIVE — Masking popups (${_contextState['screen_share_app'] ?? 'Sharing'})' : 'Monitoring OBS / Game Bar / Zoom / Meet / Teams / Discord'),
                          ('3. Smart Link / File Assistant', linkSug.isNotEmpty ? '${linkSug['label']}: ${linkSug['target']}' : 'Watches YouTube links, URLs & documents'),
                          ('4. Media Auto-Handoff', _contextState['media_paused_by_ai'] == true ? 'Paused media for active call (will auto-resume)' : 'Auto-pauses on call & resumes after'),
                          ('5. Storage & Cache Auto-Cleaner', 'Last freed: ${_contextState['last_cleanup_freed_mb'] ?? 0.0} MB (${_contextState['last_cleanup_files_removed'] ?? 0} stale files)'),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          if (linkSug.isNotEmpty)
                            FilledButton.tonalIcon(
                              onPressed: () => unawaited(widget.sendIpc({
                                'action': 'open_smart_suggestion',
                                'target': linkSug['target'],
                              })),
                              icon: const Icon(Icons.open_in_new_rounded, size: 15),
                              label: Text((linkSug['label'] ?? 'Open').toString()),
                            ),
                          const Spacer(),
                          OutlinedButton.icon(
                            onPressed: _cleaning
                                ? null
                                : () async {
                                    setState(() => _cleaning = true);
                                    try {
                                      final r = await widget.sendIpc({'action': 'run_storage_cleanup'});
                                      if (!mounted) return;
                                      if (r is Map) {
                                        widget.onBanner('Cache cleaned: ${r['freed_mb'] ?? 0} MB (${r['files_removed'] ?? 0} files)');
                                      }
                                      await _loadDetails();
                                    } finally {
                                      if (mounted) {
                                        setState(() => _cleaning = false);
                                      }
                                    }
                                  },
                            icon: const Icon(Icons.cleaning_services_rounded, size: 15),
                            label: Text(_cleaning ? 'Cleaning...' : 'Clean Stale Cache Now'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _sectionBox(
                        cs,
                        title: 'Synced On-Device Phone AI Status',
                        rows: [
                          ('Phone Game Mode', phoneAi['phone_game_mode'] == true ? 'SUSPENDED (${phoneAi['active_game_package'] ?? 'Game'})' : 'Standby'),
                          ('15% Auto Master-OFF', 'Armed (Notifies laptop & stops services at ≤15%)'),
                          ('Thermal & Heavy-Task Guard', '${(phoneAi['thermal_level'] ?? 'normal').toString().toUpperCase()} • Heavy: ${phoneAi['heavy_task_active'] == true ? 'YES' : 'No'}'),
                          ('4G-Only Data Saver', phoneDataSaver ? '$phoneNetGen Protected (No 4K)' : '$phoneNetGen Unrestricted (Full 4K Allowed)'),
                          ('Pocket / Overnight / Call Shield', 'Pocket: ${phoneAi['pocket_power_saver_active'] == true ? 'ON' : 'Off'} • Night: ${phoneAi['overnight_deep_sleep'] == true ? 'Sleep' : 'Awake'} • Call/Cam: ${phoneAi['call_camera_shield_active'] == true ? 'Yield' : 'Clear'}'),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Background AI Guards & Toggles',
                              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: cs.onSurface),
                            ),
                            const SizedBox(height: 6),
                            for (final item in [
                              ('auto_game_mode', 'Auto Game Mode (blocks Companion Panel & lowers CPU priority)'),
                              ('vlc_fullscreen_hibernate', 'VLC Full-Screen Peak Hibernation (keeps only low-power heartbeat)'),
                              if (_showHiddenFeatures || _pcFeatureVisibility['laptop_battery_standby_20'] != false)
                                ('laptop_battery_standby_20', 'Laptop 20% Battery Auto-Standby (auto-resumes at 21%)'),
                              if (_showHiddenFeatures || _pcFeatureVisibility['laptop_battery_alerts'] != false)
                                ('smart_battery_alerts', 'Two-Way Smart Battery Health Alerts'),
                              ('otp_auto_clear_60s', '60-Second OTP & Secret Clipboard Auto-Clear'),
                              ('smart_file_auto_sort', 'Smart File Auto-Sorter (Notes/Screenshots/Photos/Videos/Code)'),
                              ('public_wifi_shield', 'Public Wi-Fi Zero-Trust Shield'),
                              if (_showHiddenFeatures || _pcFeatureVisibility['bluetooth_features'] != false)
                                ('walk_away_privacy', 'Walk-Away Proximity Privacy Guard'),
                              ('digest_mode', 'Missed-While-Away Smart Digest'),
                              if (_showHiddenFeatures || _pcFeatureVisibility['smart_power_display_profile'] != false)
                                ('smart_power_display_profile', 'Smart Power & Display Profile (AC 4K ↔ Battery 1080p Eco)'),
                              ('screen_share_privacy_shield', 'Auto Screen-Share Privacy Shield (Zoom/Meet/OBS/Game Bar)'),
                              ('smart_link_action_assistant', 'Smart Link & File Action Assistant (YouTube / URL / PDF)'),
                              ('media_auto_handoff', 'Media Auto-Handoff (Auto-Pause on Call, Resume After)'),
                              ('storage_cache_auto_cleaner', 'Weekly Storage & Cache Auto-Cleaner (>7 days)'),
                              ('call_ai_clear_voice', 'Call AI Clear Voice DSP (Rumble filter, Noise gate, AGC, Echo duck)'),
                            ])
                              SwitchListTile.adaptive(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                title: Text(item.$2, style: const TextStyle(fontSize: 12.2)),
                                value: _options[item.$1] ?? false,
                                onChanged: (v) => _toggleOption(item.$1, v),
                              ),
                            const SizedBox(height: 4),
                            Text(
                              'Always Active: Cinema/Meeting Focus • Coding Focus • Thermal/Battery Protector • Deep-Idle RAM Trimmer • Self-Healing Watchdog',
                              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      Container(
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
                                Text(
                                  'Live AI Decision Timeline (${_timeline.length})',
                                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: cs.onSurface),
                                ),
                                const Spacer(),
                                TextButton(
                                  onPressed: _timeline.isEmpty
                                      ? null
                                      : () async {
                                          await widget.sendIpc({'action': 'clear_ai_timeline'});
                                          if (mounted) setState(() => _timeline = const []);
                                        },
                                  child: const Text('Clear Timeline'),
                                ),
                              ],
                            ),
                            if (_timeline.isEmpty)
                              Text(
                                'No AI decisions logged yet.',
                                style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                              )
                            else
                              ..._timeline.map(
                                (ev) => Padding(
                                  padding: const EdgeInsets.only(bottom: 5),
                                  child: Text(
                                    '${ev['time_label'] ?? '--:--'} • ${ev['message'] ?? ''}',
                                    style: TextStyle(fontSize: 11.8, color: cs.onSurface),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionBox(
    ColorScheme cs, {
    required String title,
    required List<(String, String)> rows,
  }) {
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
          Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: cs.onSurface)),
          const SizedBox(height: 8),
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const Divider(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 195,
                  child: Text(
                    rows[i].$1,
                    style: TextStyle(fontSize: 11.8, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600),
                  ),
                ),
                Expanded(
                  child: Text(
                    rows[i].$2,
                    style: TextStyle(fontSize: 11.8, color: cs.onSurface, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Dedicated Device Details & Complete Phone Permissions Window.
Future<void> showDeviceDetailsDialog({
  required BuildContext context,
  required WindowsGlassThemeData theme,
  required List<(String, String)> deviceRows,
  required Map<String, dynamic> phonePermissions,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      final permItems = <(String, dynamic)>[
        ('Notification Access (Sync & OTP)', phonePermissions['notificationAccess']),
        ('Accessibility (Remote Touch)', phonePermissions['screenControl']),
        ('Accessibility (Auto-Copy)', phonePermissions['accessibility']),
        ('Display Over Other Apps', phonePermissions['overlay']),
        ('Battery Unrestricted', phonePermissions['batteryUnrestricted']),
        ('All Files / Storage Access', phonePermissions['allFilesAccess']),
        ('Phone State & Calls', phonePermissions['phoneState']),
        ('Contacts Access', phonePermissions['contacts']),
        ('Call Logs Access', phonePermissions['callLog']),
        ('SMS & MMS Access', phonePermissions['sms']),
        ('Camera / Virtual Webcam', phonePermissions['camera']),
        ('Bluetooth / Nearby Devices', phonePermissions['bluetooth']),
        ('Do Not Disturb Control', phonePermissions['dndAccess']),
        ('Install App Updates', phonePermissions['installUnknownApps']),
      ].map((e) {
        final v = e.$2;
        final status = v == true ? 'Granted' : (v == false ? 'Not Granted' : 'Pending Sync');
        return (e.$1, status);
      }).toList();

      final winSize = MediaQuery.sizeOf(ctx);
      return Dialog(
        backgroundColor: Colors.transparent,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: (winSize.width * 0.88).clamp(320.0, 660.0),
            maxHeight: (winSize.height * 0.88).clamp(320.0, 620.0),
          ),
          child: GlassContainer(
            theme: theme,
            strong: true,
            borderRadius: 22,
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.devices_rounded, color: cs.primary, size: 22),
                    const SizedBox(width: 10),
                    Text(
                      'Device Details & Phone Permissions',
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: cs.onSurface),
                    ),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
                const Divider(height: 18),
                Expanded(
                  child: ListView(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Linked Device & Ecosystem Status', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: cs.onSurface)),
                            const SizedBox(height: 8),
                            for (var i = 0; i < deviceRows.length; i++) ...[
                              if (i > 0) const Divider(height: 12),
                              Row(
                                children: [
                                  Expanded(
                                    flex: 4,
                                    child: Text(deviceRows[i].$1, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                                  ),
                                  Expanded(
                                    flex: 6,
                                    child: Text(
                                      deviceRows[i].$2,
                                      textAlign: TextAlign.right,
                                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cs.onSurface),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Phone Permission Status (Live)', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: cs.onSurface)),
                            const SizedBox(height: 4),
                            Text(
                              'Manage permissions in Mobile App → Settings → Background Sync & Permissions.',
                              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                            ),
                            const SizedBox(height: 8),
                            for (var i = 0; i < permItems.length; i++) ...[
                              if (i > 0) const Divider(height: 10),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(permItems[i].$1, style: TextStyle(fontSize: 12, color: cs.onSurface)),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: (permItems[i].$2 == 'Granted'
                                              ? const Color(0xFF22C55E)
                                              : (permItems[i].$2 == 'Not Granted'
                                                  ? const Color(0xFFF59E0B)
                                                  : cs.onSurfaceVariant))
                                          .withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(
                                      permItems[i].$2,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: permItems[i].$2 == 'Granted'
                                            ? const Color(0xFF22C55E)
                                            : (permItems[i].$2 == 'Not Granted'
                                                ? const Color(0xFFF59E0B)
                                                : cs.onSurfaceVariant),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// Clean Themes Picker Window with instant preview & selection.
Future<void> showThemesPickerDialog({
  required BuildContext context,
  required WindowsThemeController themeController,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => ListenableBuilder(
      listenable: themeController,
      builder: (context, _) {
        final currentTheme = themeController.theme;
        final cs = Theme.of(context).colorScheme;
        final winSize = MediaQuery.sizeOf(context);
        return Dialog(
          backgroundColor: Colors.transparent,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: (winSize.width * 0.88).clamp(340.0, 780.0),
              maxHeight: (winSize.height * 0.88).clamp(320.0, 640.0),
            ),
            child: GlassContainer(
              theme: currentTheme,
              strong: true,
              borderRadius: 22,
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(Icons.palette_rounded, color: cs.primary, size: 22),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Themes & Workspace Layouts',
                              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: cs.onSurface),
                            ),
                            Text(
                              'Select your favorite glassmorphism palette & layout instantly.',
                              style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.of(ctx).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: AppThemePreset.values.map((preset) {
                          final presetTheme = WindowsGlassThemeData.forPreset(preset);
                          return SizedBox(
                            width: 228,
                            child: ThemeMiniPreviewCard(
                              presetTheme: presetTheme,
                              currentTheme: currentTheme,
                              selected: currentTheme.preset == preset,
                              onSelect: () => themeController.setPreset(preset),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}
