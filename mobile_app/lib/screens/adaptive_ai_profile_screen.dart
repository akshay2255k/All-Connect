import 'package:flutter/material.dart';

import '../services/connection_service.dart';
import '../theme/mobile_glass_theme.dart';

/// Full-screen Adaptive AI Profile displaying EVERY synced AI, ML, battery,
/// link, thermal, and performance detail with zero omissions.
class AdaptiveAiProfileScreen extends StatefulWidget {
  final ConnectionService connection;

  const AdaptiveAiProfileScreen({super.key, required this.connection});

  @override
  State<AdaptiveAiProfileScreen> createState() =>
      _AdaptiveAiProfileScreenState();
}

class _AdaptiveAiProfileScreenState extends State<AdaptiveAiProfileScreen> {
  bool _scanning = false;

  @override
  void initState() {
    super.initState();
    widget.connection.refreshPhoneAiState();
  }

  Future<void> _rescan() async {
    if (_scanning) return;
    setState(() => _scanning = true);
    try {
      await widget.connection.refreshDeviceCapabilities();
      await widget.connection.refreshPhoneAiState();
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return ListenableBuilder(
      listenable: widget.connection,
      builder: (context, _) {
        final caps = widget.connection.deviceCapabilities;
        final ai = widget.connection.adaptiveAiSummary;
        final mfg = (caps['manufacturer'] ?? '').toString();
        final model = (caps['model'] ?? '').toString();
        final rom = (caps['rom_family'] ?? '').toString();
        final sdk = (caps['sdk_int'] ?? '--').toString();
        final ramMb = (caps['total_ram_mb'] as num?)?.toInt() ?? 0;
        final thermal = (caps['thermal_status'] ?? 'none').toString();
        final guidance = (caps['oem_guidance'] ?? '').toString();
        final hwTier =
            (caps['phone_optimization_tier'] ?? caps['performance_tier'] ?? 'balanced')
                .toString()
                .toUpperCase();
        final perfAuto = widget.connection.performanceAuto;
        final effMode = widget.connection.effectivePerformanceMode.toUpperCase();
        final manMode = widget.connection.manualPerformanceMode.toUpperCase();

        final gameActive = ai['game_mode_active'] == true;
        final cinemaActive = ai['cinema_mode_active'] == true;
        final meetingActive = ai['meeting_mode_active'] == true;
        final phoneAi = widget.connection.phoneAiState;
        final phoneAiOpts = phoneAi['options'] is Map
            ? Map<String, dynamic>.from(phoneAi['options'] as Map)
            : const <String, dynamic>{};
        final phoneGameActive = phoneAi['phone_game_mode'] == true;
        final heavyActive = phoneAi['heavy_task_active'] == true;
        final thermalLvl = (phoneAi['thermal_level'] ?? 'normal').toString();
        final netGen = (phoneAi['network_gen'] ?? 'wifi').toString().toUpperCase();
        final dataSaver4g = phoneAi['data_saver_4g_active'] == true;
        final pocketOn = phoneAi['pocket_power_saver_active'] == true;
        final smartChargeOn = phoneAi['smart_charging_sync_ready'] == true;
        final callCamShieldOn = phoneAi['call_camera_shield_active'] == true;
        final overnightOn = phoneAi['overnight_deep_sleep'] == true;
        final phoneTempC = (phoneAi['battery_temp_c'] as num?)?.toDouble() ?? 0.0;
        final activeMode = phoneGameActive
            ? 'Phone Game Suspend'
            : (gameActive
                ? 'PC Auto Game Mode'
                : (cinemaActive
                    ? 'Cinema Focus'
                    : (meetingActive ? 'Meeting Focus' : 'Balanced')));
        final dropRiskPct = (((ai['drop_risk_score'] as num?) ?? 0) * 100).round();
        final vis = widget.connection.phoneFeatureVisibility;
        final has5gLabel = vis['five_g_unrestricted_label'] != false;
        final showPocketSaver = vis['pocket_power_saver'] != false;
        final isTablet = caps['is_tablet'] == true;
        final oemAggr = (caps['oem_killer_aggressiveness'] ?? 'normal').toString();
        final hiddenPhoneFeatures = <String>[
          if (vis['calls_and_sms'] == false) 'Calls & SMS (Wi-Fi tablet / no telephony)',
          if (vis['five_g_unrestricted_label'] == false) '5G Unrestricted badge (4G-only radio detected)',
          if (vis['gyro_air_pointer'] == false) 'Gyro Air-Pointer (no gyroscope/rotation sensor)',
          if (vis['biometric_unlock_prompt'] == false) 'Biometric Unlock prompt (no biometric hardware)',
          if (vis['pocket_power_saver'] == false) 'Pocket/Face-Down Saver (no proximity/accel sensor)',
          if (vis['bluetooth_pairing_ui'] == false) 'Bluetooth pairing UI (no Bluetooth hardware)',
          if (vis['camera_tools'] == false) 'Camera / OCR / Webcam tools (no camera hardware)',
          if (vis['heavy_glass_blur'] == false) 'Heavy Glass Blur (disabled on <=4 GB RAM / eco tier)',
          if (vis['mirror_4k_allowed'] == false) '4K Mirroring tier (auto-capped to smooth 720p/1080p)',
        ];
        final phoneAutoApplied = <String>[
          if (vis['heavy_glass_blur'] == false) 'Low-RAM Eco UI: expensive BackdropFilter blur disabled',
          if (vis['mirror_4k_allowed'] == false) 'Low-RAM Stream Guard: capped below 4K to stay lag-free',
          if (oemAggr == 'high') '${mfg.isNotEmpty ? mfg : 'OEM'} high-aggressiveness ROM: tuned KeepAlive guard active',
          if (!has5gLabel) '4G Data Saver label tailored for non-5G radio',
          if (vis['gyro_air_pointer'] == false) 'Presentation Remote defaulted to Touch Aim mode',
          'Zero-Lag BG Executors + onTrimMemory Active',
        ];

        return LiquidGlassScaffold(
          appBar: LiquidGlassAppBar(
            title: 'Adaptive AI Profile',
            actions: [
              IconButton(
                tooltip: 'Re-Scan Device',
                onPressed: _scanning ? null : _rescan,
                icon: _scanning
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: p.primary),
                      )
                    : Icon(Icons.refresh_rounded, color: p.textPrimary),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              _card(
                p,
                title: 'Active AI Mode & Performance',
                rows: [
                  ('AI Mode', activeMode),
                  ('Performance Mode', perfAuto ? 'AI Auto → $effMode' : 'Manual → $manMode'),
                  ('Connection Channel', widget.connection.isOnline ? '${widget.connection.connectionMode.toUpperCase()} • Encrypted' : 'Offline'),
                  ('Network Drop Risk', '$dropRiskPct%'),
                  (
                    'VLC Full-Screen Hibernation',
                    widget.connection.vlcFullscreenHibernate
                        ? 'Active (Peak Power Saved)'
                        : 'Idle',
                  ),
                  (
                    'Laptop Battery Standby (20%/21%)',
                    widget.connection.laptopBatteryStandby
                        ? 'Standby (Resumes at 21%)'
                        : 'Active',
                  ),
                  (
                    'Phone Game Full-Stop',
                    widget.connection.gameModeSuspended
                        ? 'Suspended (${widget.connection.gameModePackage.isNotEmpty ? widget.connection.gameModePackage : 'Game'})'
                        : 'Ready',
                  ),
                ],
              ),
              const SizedBox(height: 12),
              LiquidGlassCard(
                padding: const EdgeInsets.all(14),
                borderRadius: 18,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          'AI Auto Performance',
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: p.textPrimary),
                        ),
                        const Spacer(),
                        Switch.adaptive(
                          value: perfAuto,
                          activeThumbColor: p.primary,
                          onChanged: (v) =>
                              widget.connection.setPerformanceMode(auto: v),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'quiet', label: Text('Quiet')),
                          ButtonSegment(value: 'balanced', label: Text('Balanced')),
                          ButtonSegment(value: 'performance', label: Text('Perf')),
                        ],
                        selected: {
                          const {'quiet', 'balanced', 'performance'}.contains(
                            (perfAuto
                                    ? widget.connection.effectivePerformanceMode
                                    : widget.connection.manualPerformanceMode)
                                .toLowerCase(),
                          )
                              ? (perfAuto
                                      ? widget.connection.effectivePerformanceMode
                                      : widget.connection.manualPerformanceMode)
                                  .toLowerCase()
                              : 'balanced',
                        },
                        onSelectionChanged: (sel) {
                          if (sel.isNotEmpty) {
                            widget.connection.setPerformanceMode(auto: false, mode: sel.first);
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              _card(
                p,
                title: 'Hardware Tier & Device Specs',
                rows: [
                  ('Device', [mfg, model].where((s) => s.isNotEmpty).join(' ').ifEmpty('Android Device')),
                  ('Form Factor', isTablet ? 'Android Tablet' : 'Smartphone'),
                  ('OS / ROM', 'Android SDK $sdk${rom.isNotEmpty ? ' ($rom)' : ''}'),
                  ('RAM', ramMb > 0 ? '${(ramMb / 1024).toStringAsFixed(1)} GB' : 'Detecting...'),
                  ('Radio / OEM Guard', '${has5gLabel ? '5G NR Ready' : '4G / Wi-Fi'} • Killer Guard: ${oemAggr.toUpperCase()}'),
                  ('Hardware Tier', hwTier),
                  ('Thermal Status', thermal),
                  if (guidance.isNotEmpty) ('OEM Guidance', guidance),
                ],
              ),
              const SizedBox(height: 12),
              _card(
                p,
                title: 'Universal Compatibility & Auto-Adaptation',
                rows: [
                  ('Auto-Applied Optimizations', '• ${phoneAutoApplied.join('\n• ')}'),
                  (
                    'Auto-Hidden Features',
                    hiddenPhoneFeatures.isEmpty
                        ? 'None — all supported hardware features unlocked'
                        : '• ${hiddenPhoneFeatures.join('\n• ')}',
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _card(
                p,
                title: 'Battery Health & ML ETA Predictions',
                rows: [
                  ('Laptop Battery', '${widget.connection.batteryPercent ?? '--'}%${widget.connection.isCharging ? ' (Charging)' : ''}'),
                  ('Phone ETA to 80%', '${ai['phone_eta_to_80_min'] ?? '--'} min'),
                  ('Laptop ETA to 80%', '${ai['laptop_eta_to_80_min'] ?? '--'} min'),
                  ('Phone Alerts', '20% low • 75/80/85/90/100% charging'),
                  ('Laptop Alerts', '20% low • 70/80/90/100% charging'),
                ],
              ),
              const SizedBox(height: 12),
              _card(
                p,
                title: 'On-Device Phone AI Live Status',
                rows: [
                  ('Phone Game Mode', phoneGameActive ? 'Active (Suspended • Auto-resumes on exit)' : 'Standby'),
                  ('Thermal Guard', '${thermalLvl.toUpperCase()}${phoneTempC > 0 ? ' (${phoneTempC.toStringAsFixed(1)}°C)' : ''} • ≥40°C cap / ≥43°C pause'),
                  ('Heavy Task / RAM Guard', heavyActive ? 'Active (Ultra-light mode)' : 'Normal'),
                  ('Zero-Lag Guarantee', 'BG Executors + onTrimMemory Active'),
                  ('15% Auto Master-OFF', phoneAiOpts['ai_battery_auto_off_15'] != false ? 'Armed (Saves battery at ≤15%)' : 'Disabled'),
                  ('Network Data Saver', dataSaver4g ? '$netGen Protected (Capped • No 4K)' : '$netGen Unrestricted (Full 4K Allowed)'),
                  ('Pocket / Face-Down Saver', pocketOn ? 'Active (Low-power polling)' : 'Standby'),
                  ('Smart Charging Sync', smartChargeOn ? 'Ready (Charging & <38°C)' : 'Standby'),
                  ('Call & Camera Shield', callCamShieldOn ? 'Active (Streams yielded)' : 'Standby'),
                  ('Overnight Deep-Sleep', overnightOn ? 'Active (23:30–06:30 • <2s wake)' : 'Standby'),
                ],
              ),
              const SizedBox(height: 12),
              LiquidGlassCard(
                padding: const EdgeInsets.all(14),
                borderRadius: 18,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Phone AI Modules & Controls',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: p.textPrimary),
                    ),
                    const SizedBox(height: 6),
                    for (final item in [
                      ('ai_phone_game_mode', 'Auto Game Mode (Suspend & Auto-Resume)', 'Pauses heavy sync & mirroring while gaming; resumes 3s after exit'),
                      ('ai_battery_auto_off_15', '15% Battery Auto Master-OFF', 'Notifies laptop & shuts down All Connect at ≤15% discharging'),
                      ('ai_thermal_guard', 'Thermal Control (40°C / 43°C)', 'Scales down FPS/bitrate at 40°C and pauses mirror at 43°C'),
                      ('ai_heavy_task_guard', 'Heavy Task & Low-RAM Guard', 'Drops to ultra-light mode during 4K camera / video editors'),
                      if (showPocketSaver)
                        ('ai_pocket_saver', 'Pocket & Face-Down Power Saver', 'Reduces polling when phone is in pocket or face-down'),
                      (
                        'ai_data_saver_4g',
                        has5gLabel ? '4G-Only Data Saver (5G Unrestricted)' : '4G Data Saver',
                        has5gLabel
                            ? 'Protects mobile data on 4G/3G/2G only; 5G NR & Wi-Fi stay 4K unrestricted'
                            : 'Protects cellular data on 4G/3G/2G; Wi-Fi stays unrestricted',
                      ),
                      ('ai_smart_charging_sync', 'Smart Charging Fast-Connect', 'Flushes queued syncs when charging below 38°C'),
                      ('ai_call_camera_shield', 'Call & Camera Priority Shield', 'Yields mirror/mic during active calls or phone camera use'),
                      ('ai_overnight_sleep', 'Overnight Deep-Sleep (23:30–06:30)', 'Stops retry loops at night; wakes in <2s on unlock'),
                    ])
                      SwitchListTile.adaptive(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        activeThumbColor: p.primary,
                        title: Text(item.$2, style: TextStyle(fontSize: 12.6, fontWeight: FontWeight.w700, color: p.textPrimary)),
                        subtitle: Text(item.$3, style: TextStyle(fontSize: 11, color: p.textSecondary)),
                        value: phoneAiOpts[item.$1] != false,
                        onChanged: (v) => widget.connection.setPhoneAiOption(item.$1, v),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              _card(
                p,
                title: 'Focus, Privacy & On-Device ML Sync',
                rows: [
                  ('Auto Game Mode', gameActive ? 'Active (Companion Panel blocked)' : 'Standby'),
                  ('Cinema / Meeting Focus', (cinemaActive || meetingActive) ? 'Active' : 'Standby'),
                  ('4K Mirror Bandit', 'Auto-adapts LAN / Hotspot / Cloud clarity'),
                  ('Thermal Slope Guard', 'Monitors °C/min & trims background load'),
                  ('60s OTP Auto-Clear', 'Protects copied OTPs & secrets on PC'),
                  ('Two-Way Smart Digest', 'Queues alerts during Gaming/Cinema/Calls'),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _card(
    MobileGlassPalette p, {
    required String title,
    required List<(String, String)> rows,
  }) {
    return LiquidGlassCard(
      padding: const EdgeInsets.all(14),
      borderRadius: 18,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: p.textPrimary),
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0)
              Divider(height: 14, color: p.glassBorder.withValues(alpha: 0.35)),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 4,
                  child: Text(
                    rows[i].$1,
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 6,
                  child: Text(
                    rows[i].$2,
                    textAlign: TextAlign.right,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.textPrimary),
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

extension _StrEmpty on String {
  String ifEmpty(String fallback) => trim().isEmpty ? fallback : this;
}
