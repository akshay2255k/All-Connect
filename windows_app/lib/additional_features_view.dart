import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'dynamic_packs/dynamic_pack_models.dart';
import 'dynamic_packs/dynamic_pack_store.dart';

typedef PackIpcSender = Future<dynamic> Function(
  Map<String, dynamic> payload, {
  Duration timeout,
});

class AdditionalFeaturePack {
  final String id;
  final String name;
  final String version;
  final String description;
  final String whereToAccessPc;
  final String whereToAccessMobile;
  final String iconName;
  final String sizeLabel;
  final int sizeBytes;
  final int installedSizeBytes;
  final bool downloaded;
  final bool updateAvailable;
  final bool active;

  const AdditionalFeaturePack({
    required this.id,
    required this.name,
    required this.version,
    required this.description,
    required this.whereToAccessPc,
    required this.whereToAccessMobile,
    required this.iconName,
    required this.sizeLabel,
    required this.sizeBytes,
    required this.installedSizeBytes,
    required this.downloaded,
    this.updateAvailable = false,
    required this.active,
  });

  factory AdditionalFeaturePack.fromMap(Map<dynamic, dynamic> map) {
    return AdditionalFeaturePack(
      id: (map['id'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
      version: (map['version'] ?? '1.0.0').toString(),
      description: (map['description'] ?? '').toString(),
      whereToAccessPc: (map['where_to_access_pc'] ?? '').toString(),
      whereToAccessMobile: (map['where_to_access_mobile'] ?? '').toString(),
      iconName: (map['icon'] ?? 'extension').toString(),
      sizeLabel: (map['size_label'] ?? '0 KB').toString(),
      sizeBytes: (map['size_bytes'] as num?)?.toInt() ?? 0,
      installedSizeBytes: (map['installed_size_bytes'] as num?)?.toInt() ?? 0,
      downloaded: map['downloaded'] == true,
      updateAvailable: map['update_available'] == true,
      active: map['active'] == true,
    );
  }

  IconData get iconData => resolveDynamicIcon(iconName);
}

class AdditionalFeaturesView extends StatefulWidget {
  final PackIpcSender sendIpc;
  final void Function(String message)? onBanner;
  final VoidCallback? onPacksChanged;

  const AdditionalFeaturesView({
    super.key,
    required this.sendIpc,
    this.onBanner,
    this.onPacksChanged,
  });

  @override
  State<AdditionalFeaturesView> createState() => _AdditionalFeaturesViewState();
}

class _AdditionalFeaturesViewState extends State<AdditionalFeaturesView> {
  List<AdditionalFeaturePack> _packs = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshPacks());
  }

  Future<void> _refreshPacks({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final resp = await widget.sendIpc({
      'action': 'get_additional_packs',
      if (!silent) 'refresh': true,
    });
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true && resp['packs'] is List) {
      if (resp['mounts'] is List) {
        DynamicPackStore.instance.applyRawMounts(resp['mounts']);
      }
      final parsed = (resp['packs'] as List)
          .whereType<Map>()
          .map(AdditionalFeaturePack.fromMap)
          .toList();
      setState(() {
        _packs = parsed;
        _loading = false;
        _error = null;
      });
    } else if (!silent) {
      setState(() {
        _loading = false;
        _error = (resp is Map ? resp['message']?.toString() : null) ??
            'Could not load additional features from PC Engine.';
      });
    }
  }

  void _applyPacksFromResp(dynamic resp) {
    if (resp is Map && resp['mounts'] is List) {
      DynamicPackStore.instance.applyRawMounts(resp['mounts']);
    }
    if (resp is Map && resp['packs'] is List) {
      final parsed = (resp['packs'] as List)
          .whereType<Map>()
          .map(AdditionalFeaturePack.fromMap)
          .toList();
      if (mounted) {
        setState(() => _packs = parsed);
      }
      widget.onPacksChanged?.call();
    } else {
      unawaited(_refreshPacks());
      widget.onPacksChanged?.call();
    }
  }

  Future<void> _openPackDetail(AdditionalFeaturePack pack) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _FeatureDetailDialog(
        initialPack: pack,
        sendIpc: widget.sendIpc,
        onUpdated: (resp, msg) {
          _applyPacksFromResp(resp);
          widget.onBanner?.call(msg);
        },
      ),
    );
    if (mounted) {
      await _refreshPacks(silent: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final available = _packs.where((p) => !p.downloaded).toList();
    final downloaded = _packs.where((p) => p.downloaded).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Additional Features',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                      color: cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Download optional feature packs on demand and uninstall anytime to free disk space',
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            IconButton.outlined(
              tooltip: 'Refresh packs',
              onPressed: _loading ? null : _refreshPacks,
              icon: const Icon(Icons.refresh_rounded, size: 18),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (_loading)
          const Expanded(
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_error != null)
          Expanded(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.cloud_off_rounded, size: 40, color: cs.error),
                  const SizedBox(height: 8),
                  Text(_error!, style: TextStyle(color: cs.onSurfaceVariant)),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _refreshPacks,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Retry'),
                  ),
                ],
              ),
            ),
          )
        else
          Expanded(
            child: ListView(
              children: [
                _SectionHeader(
                  title: 'Available Features',
                  count: available.length,
                  icon: Icons.explore_rounded,
                  accent: cs.primary,
                ),
                const SizedBox(height: 10),
                if (available.isEmpty)
                  _EmptySectionCard(
                    text: 'All available feature packs are already downloaded.',
                  )
                else
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: available
                        .map(
                          (pack) => _PackBlockCard(
                            pack: pack,
                            onTap: () => _openPackDetail(pack),
                          ),
                        )
                        .toList(),
                  ),
                const SizedBox(height: 22),
                _SectionHeader(
                  title: 'Downloaded Features',
                  count: downloaded.length,
                  icon: Icons.check_circle_outline_rounded,
                  accent: const Color(0xFF22C55E),
                ),
                const SizedBox(height: 10),
                if (downloaded.isEmpty)
                  const _EmptySectionCard(
                    text: 'No additional packs downloaded yet. Select a feature above to view details and download.',
                  )
                else
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: downloaded
                        .map(
                          (pack) => _PackBlockCard(
                            pack: pack,
                            onTap: () => _openPackDetail(pack),
                          ),
                        )
                        .toList(),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  final int count;
  final IconData icon;
  final Color accent;

  const _SectionHeader({
    required this.title,
    required this.count,
    required this.icon,
    required this.accent,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 17, color: accent),
        const SizedBox(width: 8),
        Text(
          title,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w800,
            color: cs.onSurface,
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            '$count',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: accent,
            ),
          ),
        ),
      ],
    );
  }
}

class _EmptySectionCard extends StatelessWidget {
  final String text;
  const _EmptySectionCard({required this.text});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
      ),
    );
  }
}

class _PackBlockCard extends StatelessWidget {
  final AdditionalFeaturePack pack;
  final VoidCallback onTap;

  const _PackBlockCard({
    required this.pack,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = pack.downloaded ? const Color(0xFF22C55E) : cs.primary;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Container(
        width: 268,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: cs.surfaceContainer,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: accent.withValues(alpha: pack.downloaded ? 0.45 : 0.30),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(pack.iconData, color: accent, size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        pack.name,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                          color: cs.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'v${pack.version} • ${pack.sizeLabel}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    pack.updateAvailable
                        ? 'Update Available (v${pack.version})'
                        : (pack.downloaded ? 'Active' : 'Available'),
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: accent,
                    ),
                  ),
                ),
                const Spacer(),
                Text(
                  pack.downloaded ? 'Tap to manage' : 'Tap to view details',
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _FeatureDetailDialog extends StatefulWidget {
  final AdditionalFeaturePack initialPack;
  final PackIpcSender sendIpc;
  final void Function(dynamic resp, String message) onUpdated;

  const _FeatureDetailDialog({
    required this.initialPack,
    required this.sendIpc,
    required this.onUpdated,
  });

  @override
  State<_FeatureDetailDialog> createState() => _FeatureDetailDialogState();
}

class _FeatureDetailDialogState extends State<_FeatureDetailDialog> {
  late AdditionalFeaturePack _pack;
  bool _busy = false;
  String? _statusBanner;
  bool _bannerSuccess = true;

  @override
  void initState() {
    super.initState();
    _pack = widget.initialPack;
  }

  Future<void> _downloadPack() async {
    setState(() {
      _busy = true;
      _statusBanner = null;
    });
    final resp = await widget.sendIpc(
      {
        'action': 'install_additional_pack',
        'pack_id': _pack.id,
      },
      timeout: const Duration(seconds: 45),
    );
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      final list = (resp['packs'] as List?) ?? const [];
      final updated = list
          .whereType<Map>()
          .map(AdditionalFeaturePack.fromMap)
          .firstWhere((p) => p.id == _pack.id, orElse: () => _pack);
      setState(() {
        _busy = false;
        _pack = updated;
        _bannerSuccess = true;
        _statusBanner = 'Download Successful!';
      });
      widget.onUpdated(resp, 'Download Successful! ${_pack.name} is ready.');
    } else {
      final msg = (resp is Map ? resp['message']?.toString() : null) ??
          'Failed to download feature pack.';
      setState(() {
        _busy = false;
        _bannerSuccess = false;
        _statusBanner = msg;
      });
    }
  }

  Future<void> _uninstallPack() async {
    setState(() {
      _busy = true;
      _statusBanner = null;
    });
    final resp = await widget.sendIpc(
      {
        'action': 'uninstall_additional_pack',
        'pack_id': _pack.id,
      },
      timeout: const Duration(seconds: 45),
    );
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      final list = (resp['packs'] as List?) ?? const [];
      final updated = list
          .whereType<Map>()
          .map(AdditionalFeaturePack.fromMap)
          .firstWhere((p) => p.id == _pack.id, orElse: () => _pack);
      final msg = (resp['message'] ?? '${_pack.name} uninstalled.').toString();
      setState(() {
        _busy = false;
        _pack = updated;
        _bannerSuccess = true;
        _statusBanner = msg;
      });
      widget.onUpdated(resp, msg);
    } else {
      final msg = (resp is Map ? resp['message']?.toString() : null) ??
          'Failed to uninstall feature pack.';
      setState(() {
        _busy = false;
        _bannerSuccess = false;
        _statusBanner = msg;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Dialog(
      backgroundColor: cs.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: cs.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(_pack.iconData, color: cs.primary, size: 26),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _pack.name,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: cs.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Version ${_pack.version} • Size ${_pack.sizeLabel}',
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: _busy ? null : () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                _pack.description,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: cs.primary.withValues(alpha: 0.35),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.place_outlined, size: 16, color: cs.primary),
                        const SizedBox(width: 6),
                        Text(
                          'Where to Access',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: cs.primary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      _pack.whereToAccessPc,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: cs.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              if (_statusBanner != null) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: (_bannerSuccess ? const Color(0xFF22C55E) : cs.error)
                        .withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: (_bannerSuccess ? const Color(0xFF22C55E) : cs.error)
                          .withValues(alpha: 0.45),
                    ),
                  ),
                  child: Text(
                    _statusBanner!,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: _bannerSuccess ? const Color(0xFF22C55E) : cs.error,
                    ),
                  ),
                ),
              ],
              if (_busy && !_pack.downloaded) ...[
                const SizedBox(height: 14),
                const LinearProgressIndicator(),
                const SizedBox(height: 6),
                Text(
                  'Downloading from cloud & verifying SHA-256...',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ],
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                height: 44,
                child: _pack.downloaded
                    ? OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: cs.error,
                          side: BorderSide(color: cs.error.withValues(alpha: 0.55)),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: _busy ? null : _uninstallPack,
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        label: Text(
                          _busy ? 'Uninstalling...' : 'Uninstall',
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                      )
                    : FilledButton.icon(
                        style: FilledButton.styleFrom(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: _busy ? null : _downloadPack,
                        icon: const Icon(Icons.download_rounded, size: 18),
                        label: Text(
                          _busy ? 'Downloading...' : 'Download',
                          style: const TextStyle(fontWeight: FontWeight.w800),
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

class WindowsSelfVolumeBoostCard extends StatefulWidget {
  final PackIpcSender sendIpc;
  final void Function(String message)? onBanner;
  final ValueNotifier<int>? packsTick;

  const WindowsSelfVolumeBoostCard({
    super.key,
    required this.sendIpc,
    this.onBanner,
    this.packsTick,
  });

  @override
  State<WindowsSelfVolumeBoostCard> createState() =>
      _WindowsSelfVolumeBoostCardState();
}

class _WindowsSelfVolumeBoostCardState
    extends State<WindowsSelfVolumeBoostCard> {
  bool _loading = true;
  bool _installed = false;
  bool _enabled = true;
  bool _apoReady = false;
  bool _settingUp = false;
  Timer? _setupPollTimer;
  int _setupPollCount = 0;
  double _boostPct = 100.0;
  bool _aiClarity = true;
  String _statusLabel = 'Checking audio engine...';

  @override
  void initState() {
    super.initState();
    widget.packsTick?.addListener(_onPacksChanged);
    unawaited(_loadState());
  }

  @override
  void dispose() {
    widget.packsTick?.removeListener(_onPacksChanged);
    _setupPollTimer?.cancel();
    super.dispose();
  }

  void _onPacksChanged() {
    unawaited(_loadState());
  }

  Future<void> _loadState() async {
    final resp = await widget.sendIpc({'action': 'get_volume_booster_state'});
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      final ready = resp['engine_ready'] == true ||
          resp['apo_ready'] == true ||
          resp['engine_setup_done'] == true ||
          (resp['apo_installed'] == true && resp['apo_writable'] == true);
      setState(() {
        _installed = resp['installed'] == true;
        _enabled = resp['enabled'] != false;
        _apoReady = ready;
        if (ready && _settingUp) {
          _settingUp = false;
          _setupPollTimer?.cancel();
          widget.onBanner?.call('System Audio Engine is ready!');
        }
        _boostPct = ((resp['boost_percent'] as num?)?.toDouble() ?? 100.0)
            .clamp(100.0, 900.0);
        _aiClarity = resp['ai_clarity'] != false;
        _statusLabel = (resp['status_label'] ?? '').toString();
        _loading = false;
      });
    } else if (_loading) {
      setState(() {
        _installed = false;
        _loading = false;
      });
    }
  }

  double _dbFor(double pct) {
    if (pct <= 100.0) return 0.0;
    return 20.0 * (math.log(pct / 100.0) / math.ln10);
  }

  Color _accentFor(double pct) {
    if (!_enabled) return const Color(0xFF94A3B8);
    if (pct <= 250.0) return const Color(0xFF00D2B8);
    if (pct <= 550.0) return const Color(0xFFF59E0B);
    return const Color(0xFFFB7185);
  }

  Future<void> _apply(double pct, bool clarity, {bool? enabled}) async {
    final prevEnabled = _enabled;
    final prevPct = _boostPct;
    final prevClarity = _aiClarity;
    final nextEnabled = enabled ?? _enabled;
    final rounded = pct.round().clamp(100, 900);
    setState(() {
      _enabled = nextEnabled;
      _boostPct = rounded.toDouble();
      _aiClarity = clarity;
    });
    final resp = await widget.sendIpc({
      'action': 'set_volume_booster',
      'enabled': nextEnabled,
      'boost_percent': rounded,
      'ai_clarity': clarity,
    });
    if (!mounted) return;
    if (resp is Map && resp['ok'] == true) {
      final ready = resp['engine_ready'] == true ||
          resp['apo_ready'] == true ||
          resp['engine_setup_done'] == true ||
          (resp['apo_installed'] == true && resp['apo_writable'] == true);
      setState(() {
        _enabled = resp['enabled'] != false;
        _apoReady = ready;
        _statusLabel = (resp['status_label'] ?? resp['message'] ?? '').toString();
      });
    } else {
      final msg = (resp is Map ? resp['message']?.toString() : null) ??
          'Failed to apply volume boost.';
      setState(() {
        _enabled = prevEnabled;
        _boostPct = prevPct;
        _aiClarity = prevClarity;
        _statusLabel = msg;
      });
      widget.onBanner?.call(msg);
    }
  }

  Future<void> _setupEngine() async {
    setState(() {
      _settingUp = true;
      _setupPollCount = 0;
      _statusLabel = 'Setting up audio engine...';
    });
    final resp = await widget.sendIpc({'action': 'setup_volume_booster_engine'});
    if (!mounted) return;
    final msg = (resp is Map ? resp['message']?.toString() : null) ??
        'Launched System Audio Engine setup.';
    widget.onBanner?.call(msg);
    _setupPollTimer?.cancel();
    _setupPollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      _setupPollCount++;
      await _loadState();
      if (_apoReady || _setupPollCount >= 23) {
        _setupPollTimer?.cancel();
        if (mounted && _settingUp) {
          setState(() => _settingUp = false);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading || !_installed) {
      return const SizedBox.shrink();
    }
    final cs = Theme.of(context).colorScheme;
    final accent = _accentFor(_boostPct);
    final dbLabel = '+${_dbFor(_boostPct).toStringAsFixed(1)} dB';

    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: accent.withValues(alpha: _boostPct > 100 ? 0.55 : 0.28),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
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
                      'Self Volume Boost',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: cs.onSurface,
                      ),
                    ),
                    Text(
                      _statusLabel,
                      style: TextStyle(
                        fontSize: 11,
                        color: cs.onSurfaceVariant,
                      ),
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
                  _enabled ? '${_boostPct.round()}% • $dbLabel' : 'Boost OFF',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: accent,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Transform.scale(
                scale: 0.72,
                child: Switch.adaptive(
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  value: _enabled,
                  activeTrackColor: accent.withValues(alpha: 0.65),
                  onChanged: (val) => _apply(_boostPct, _aiClarity, enabled: val),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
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
                    trackHeight: 5,
                  ),
                  child: Slider(
                    value: _boostPct,
                    min: 100,
                    max: 900,
                    divisions: 80,
                    onChanged: _enabled ? (v) => setState(() => _boostPct = v) : null,
                    onChangeEnd: _enabled ? (v) => _apply(v, _aiClarity) : null,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: const ['100%', '300%', '600%', '900%']
                        .map(
                          (t) => Text(
                            t,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(Icons.auto_awesome_rounded, size: 15, color: accent),
                    const SizedBox(width: 6),
                    Text(
                      'AI Clarity Ultra',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Switch.adaptive(
                      value: _aiClarity,
                      activeTrackColor: accent.withValues(alpha: 0.6),
                      onChanged: _enabled ? (v) => _apply(_boostPct, v) : null,
                    ),
                    const Spacer(),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        minimumSize: const Size(0, 30),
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
          if (!_apoReady) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: _settingUp ? null : _setupEngine,
                icon: _settingUp
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.admin_panel_settings_rounded, size: 16),
                label: Text(
                  _settingUp
                      ? 'Setting up audio engine...'
                      : 'Enable System Audio Engine (Admin)',
                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
