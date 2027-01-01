import 'dart:async';

import 'package:flutter/material.dart';

import '../services/mobile_pack_store.dart';
import '../theme/mobile_glass_theme.dart';

export '../services/mobile_pack_store.dart';

class AdditionalFeaturesScreen extends StatefulWidget {
  const AdditionalFeaturesScreen({super.key});

  @override
  State<AdditionalFeaturesScreen> createState() =>
      _AdditionalFeaturesScreenState();
}

class _AdditionalFeaturesScreenState extends State<AdditionalFeaturesScreen> {
  List<MobileFeaturePack> _packs = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load(refreshRemote: true));
  }

  Future<void> _load({bool refreshRemote = false}) async {
    if (refreshRemote && mounted) {
      setState(() => _loading = true);
    }
    try {
      final packs = await MobilePackStore.loadPacks(refreshRemote: refreshRemote);
      if (!mounted) return;
      setState(() {
        _packs = packs;
      });
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _openDetail(MobileFeaturePack pack) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _FeaturePackDetailScreen(initialPack: pack),
      ),
    );
    if (mounted) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    final available = _packs.where((item) => !item.downloaded).toList();
    final downloaded = _packs.where((item) => item.downloaded).toList();

    return LiquidGlassScaffold(
      appBar: LiquidGlassAppBar(
        title: 'Additional Features',
        actions: [
          IconButton(
            tooltip: 'Refresh cloud catalog',
            onPressed: _loading ? null : () => _load(refreshRemote: true),
            icon: Icon(Icons.refresh_rounded, color: p.textPrimary),
          ),
        ],
      ),
      body: _loading
          ? Center(child: CircularProgressIndicator(color: p.primary))
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                _SectionTitle(
                  label: 'Available Features',
                  count: available.length,
                  accent: p.primary,
                ),
                const SizedBox(height: 10),
                if (available.isEmpty)
                  LiquidGlassCard(
                    padding: const EdgeInsets.all(16),
                    borderRadius: 16,
                    child: Text(
                      'All available feature packs are downloaded.',
                      style: TextStyle(fontSize: 12.5, color: p.textSecondary),
                    ),
                  )
                else
                  ...available.map(
                    (pack) => Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _MobilePackTile(
                        pack: pack,
                        onTap: () => _openDetail(pack),
                      ),
                    ),
                  ),
                const SizedBox(height: 20),
                _SectionTitle(
                  label: 'Downloaded Features',
                  count: downloaded.length,
                  accent: p.onlineColor,
                ),
                const SizedBox(height: 10),
                if (downloaded.isEmpty)
                  LiquidGlassCard(
                    padding: const EdgeInsets.all(16),
                    borderRadius: 16,
                    child: Text(
                      'No downloaded feature packs yet. Tap a feature above to inspect and download.',
                      style: TextStyle(fontSize: 12.5, color: p.textSecondary),
                    ),
                  )
                else
                  ...downloaded.map(
                    (pack) => Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _MobilePackTile(
                        pack: pack,
                        onTap: () => _openDetail(pack),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String label;
  final int count;
  final Color accent;

  const _SectionTitle({
    required this.label,
    required this.count,
    required this.accent,
  });

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w800,
            color: p.textPrimary,
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(10),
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

class _MobilePackTile extends StatelessWidget {
  final MobileFeaturePack pack;
  final VoidCallback onTap;

  const _MobilePackTile({
    required this.pack,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    final accent = pack.downloaded ? p.onlineColor : p.primary;
    final badge = pack.updateAvailable
        ? 'Update Available'
        : (pack.downloaded ? 'Active' : 'Available');
    return LiquidGlassCard(
      onTap: onTap,
      padding: const EdgeInsets.all(14),
      borderRadius: 16,
      borderOverride: accent.withValues(alpha: pack.downloaded ? 0.45 : 0.30),
      child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(pack.icon, color: accent, size: 22),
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
                      fontWeight: FontWeight.w700,
                      color: p.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'v${pack.version} • ${pack.sizeLabel} • $badge',
                    style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: p.textSecondary),
          ],
        ),
    );
  }
}

class _FeaturePackDetailScreen extends StatefulWidget {
  final MobileFeaturePack initialPack;
  const _FeaturePackDetailScreen({required this.initialPack});

  @override
  State<_FeaturePackDetailScreen> createState() =>
      _FeaturePackDetailScreenState();
}

class _FeaturePackDetailScreenState extends State<_FeaturePackDetailScreen> {
  late MobileFeaturePack _pack;
  bool _busy = false;
  double _progress = 0.0;
  String? _statusMessage;
  bool _statusSuccess = true;

  @override
  void initState() {
    super.initState();
    _pack = widget.initialPack;
  }

  Future<void> _download() async {
    setState(() {
      _busy = true;
      _progress = 0.05;
      _statusMessage = null;
    });
    try {
      final updated = await MobilePackStore.installPack(
        _pack,
        onProgress: (prog) {
          if (mounted) {
            setState(() => _progress = prog);
          }
        },
      );
      if (!mounted) return;
      setState(() {
        _pack = updated;
        _progress = 1.0;
        _busy = false;
        _statusSuccess = true;
        _statusMessage = 'Download Successful!';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _progress = 0.0;
        _statusSuccess = false;
        _statusMessage = 'Download failed: $e';
      });
    }
  }

  Future<void> _uninstall() async {
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    try {
      final (updated, freed) = await MobilePackStore.uninstallPack(_pack);
      if (!mounted) return;
      final freedLabel = freed < 1024
          ? '$freed B'
          : freed < 1024 * 1024
              ? '${(freed / 1024).toStringAsFixed(1)} KB'
              : '${(freed / (1024 * 1024)).toStringAsFixed(1)} MB';
      setState(() {
        _pack = updated;
        _progress = 0.0;
        _busy = false;
        _statusSuccess = true;
        _statusMessage = '${_pack.name} uninstalled ($freedLabel freed).';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _statusSuccess = false;
        _statusMessage = 'Uninstall failed: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    final pct = (_progress * 100).round();

    return LiquidGlassScaffold(
      appBar: LiquidGlassAppBar(title: _pack.name),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          LiquidGlassCard(
            padding: const EdgeInsets.all(18),
            borderRadius: 18,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: p.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(_pack.icon, color: p.primary, size: 28),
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
                              color: p.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'Version ${_pack.version} • Size ${_pack.sizeLabel}',
                            style: TextStyle(
                              fontSize: 12,
                              color: p.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  _pack.description,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.45,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: p.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: p.primary.withValues(alpha: 0.4)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.place_outlined, size: 16, color: p.primary),
                          const SizedBox(width: 6),
                          Text(
                            'Where to Access',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: p.primary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        _pack.whereToAccessMobile,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_statusMessage != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: (_statusSuccess ? p.onlineColor : p.danger)
                          .withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: (_statusSuccess ? p.onlineColor : p.danger)
                            .withValues(alpha: 0.45),
                      ),
                    ),
                    child: Text(
                      _statusMessage!,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: _statusSuccess ? p.onlineColor : p.danger,
                      ),
                    ),
                  ),
                ],
                if (_busy && !_pack.downloaded) ...[
                  const SizedBox(height: 14),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: _progress,
                      minHeight: 8,
                      color: p.primary,
                      backgroundColor: p.glassBorder,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Downloading... $pct%',
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  ),
                ],
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: _pack.downloaded
                      ? OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: p.danger,
                            side: BorderSide(
                              color: p.danger.withValues(alpha: 0.55),
                            ),
                          ),
                          onPressed: _busy ? null : _uninstall,
                          icon: const Icon(Icons.delete_outline_rounded),
                          label: Text(
                            _busy ? 'Uninstalling...' : 'Uninstall',
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                        )
                      : FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: p.primary,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: _busy ? null : _download,
                          icon: const Icon(Icons.download_rounded),
                          label: Text(
                            _busy
                                ? 'Downloading... $pct%'
                                : (_pack.updateAvailable ? 'Update' : 'Download'),
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
