import 'dart:async';

import 'package:flutter/material.dart';

import '../services/connection_service.dart';
import '../services/mobile_pack_store.dart';
import '../theme/mobile_glass_theme.dart';
import 'universal_action_engine.dart';

typedef MobileNativeMountBuilder = Widget Function(
  BuildContext context,
  MobileMountEntry entry,
);

Color? _parseHex(String hex) {
  final clean = hex.trim().replaceAll('#', '');
  if (clean.isEmpty) return null;
  final full = clean.length == 6 ? 'FF$clean' : clean;
  final val = int.tryParse(full, radix: 16);
  return val != null ? Color(val) : null;
}

IconData _resolveIcon(String name) {
  switch (name.trim().toLowerCase()) {
    case 'graphic_eq':
      return Icons.graphic_eq_rounded;
    case 'volume_up':
      return Icons.volume_up_rounded;
    case 'bolt':
      return Icons.bolt_rounded;
    case 'auto_awesome':
      return Icons.auto_awesome_rounded;
    case 'tune':
      return Icons.tune_rounded;
    case 'shield':
      return Icons.shield_rounded;
    case 'flashlight':
      return Icons.flashlight_on_rounded;
    case 'notifications':
      return Icons.notifications_rounded;
    case 'speed':
      return Icons.speed_rounded;
    default:
      return Icons.extension_rounded;
  }
}

/// Dynamic Mount Slot renderer for Mobile zero-update feature packs.
class MobileDynamicSlotHost extends StatefulWidget {
  final String slot;
  final ConnectionService connection;
  final Map<String, MobileNativeMountBuilder> nativeBuilders;
  final bool asGridTile;
  final double spacing;

  const MobileDynamicSlotHost({
    super.key,
    required this.slot,
    required this.connection,
    this.nativeBuilders = const {},
    this.asGridTile = false,
    this.spacing = 10,
  });

  @override
  State<MobileDynamicSlotHost> createState() => _MobileDynamicSlotHostState();
}

class _MobileDynamicSlotHostState extends State<MobileDynamicSlotHost> {
  List<MobileMountEntry> _entries = const [];
  int _reloadGen = 0;

  void _onWidgetStateChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    MobilePackStore.packStoreTick.addListener(_reload);
    MobilePackStore.widgetStateTick.addListener(_onWidgetStateChanged);
    unawaited(_reload());
  }

  @override
  void didUpdateWidget(covariant MobileDynamicSlotHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.slot != widget.slot) {
      unawaited(_reload());
    }
  }

  @override
  void dispose() {
    MobilePackStore.packStoreTick.removeListener(_reload);
    MobilePackStore.widgetStateTick.removeListener(_onWidgetStateChanged);
    super.dispose();
  }

  Future<void> _reload() async {
    final gen = ++_reloadGen;
    final entries = await MobilePackStore.getActiveMountsForSlot(widget.slot);
    if (mounted && gen == _reloadGen) {
      setState(() => _entries = entries);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_entries.isEmpty) return const SizedBox.shrink();
    final widgets = _entries.map((entry) => _buildEntry(context, entry)).toList();
    if (widgets.length == 1) return widgets.first;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < widgets.length; i++) ...[
          widgets[i],
          if (i != widgets.length - 1) SizedBox(height: widget.spacing),
        ],
      ],
    );
  }

  Widget _buildEntry(BuildContext context, MobileMountEntry entry) {
    final p = MobileGlassPalette.of(context);
    final accent = _parseHex(entry.accentHex) ?? p.primary;
    Widget child;
    if (entry.type == 'native_widget' && entry.nativeWidget.isNotEmpty) {
      final b = widget.nativeBuilders[entry.nativeWidget];
      if (b == null) return const SizedBox.shrink();
      child = b(context, entry);
    } else {
      child = _buildDeclarativeNode(context, entry.raw, entry.packId);
    }
    return _MobileAnimatedMount(
      animation: entry.animation,
      accent: accent,
      child: child,
    );
  }

  Widget _buildDeclarativeNode(
    BuildContext context,
    Map<String, dynamic> node,
    String packId, {
    int depth = 0,
  }) {
    if (depth > 5) {
      return const SizedBox.shrink();
    }
    final p = MobileGlassPalette.of(context);
    final type = (node['type'] ?? 'card').toString().toLowerCase();
    final label = (node['label'] ?? node['title'] ?? '').toString();
    final subtitle = (node['subtitle'] ?? '').toString();
    final icon = _resolveIcon((node['icon'] ?? 'extension').toString());
    final accent = _parseHex((node['accent'] ?? node['color'] ?? '').toString()) ?? p.primary;
    final stateKey = '$packId:${node['state_key'] ?? node['id'] ?? label}';
    final action = node['action'] is Map
        ? Map<String, dynamic>.from(node['action'] as Map)
        : const <String, dynamic>{};

    switch (type) {
      case 'button':
      case 'pill':
        return AnimatedLiquidButton(
          onTap: () => unawaited(
            UniversalActionEngine.execute(context, widget.connection, packId, action),
          ),
          borderRadius: 16,
          borderOverride: accent.withValues(alpha: 0.45),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: accent),
              if (label.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  label,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.textPrimary),
                ),
              ],
            ],
          ),
        );

      case 'badge':
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: accent),
          ),
        );

      case 'switch':
        final val = MobilePackStore.readValue(stateKey, node['value'] == true) == true;
        return LiquidGlassCard(
          padding: EdgeInsets.zero,
          borderRadius: 16,
          child: SwitchListTile(
            value: val,
            activeThumbColor: accent,
            secondary: Icon(icon, color: accent),
            title: Text(label, style: TextStyle(fontWeight: FontWeight.w700, color: p.textPrimary)),
            subtitle: subtitle.isNotEmpty
                ? Text(subtitle, style: TextStyle(fontSize: 12, color: p.textSecondary))
                : null,
            onChanged: (next) {
              MobilePackStore.writeValue(stateKey, next);
              unawaited(
                UniversalActionEngine.execute(
                  context,
                  widget.connection,
                  packId,
                  action,
                  value: next,
                ),
              );
            },
          ),
        );

      case 'slider':
        final min = (node['min'] as num?)?.toDouble() ?? 0.0;
        final max = (node['max'] as num?)?.toDouble() ?? 100.0;
        final val = ((MobilePackStore.readValue(stateKey, (node['value'] as num?)?.toDouble() ?? min) as num?)
                    ?.toDouble() ??
                min)
            .clamp(min, max);
        return LiquidGlassCard(
          padding: const EdgeInsets.all(14),
          borderRadius: 16,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$label (${val.round()})',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: p.textPrimary),
              ),
              Slider(
                value: val,
                min: min,
                max: max,
                activeColor: accent,
                onChanged: (next) => MobilePackStore.writeValue(stateKey, next),
                onChangeEnd: (next) => unawaited(
                  UniversalActionEngine.execute(
                    context,
                    widget.connection,
                    packId,
                    action,
                    value: next,
                  ),
                ),
              ),
            ],
          ),
        );

      case 'card':
      case 'section':
      default:
        final kids = depth >= 5
            ? const <Widget>[]
            : (node['children'] as List?)
                    ?.whereType<Map>()
                    .map(
                      (c) => _buildDeclarativeNode(
                        context,
                        Map<String, dynamic>.from(c),
                        packId,
                        depth: depth + 1,
                      ),
                    )
                    .toList() ??
                const <Widget>[];
        return LiquidGlassCard(
          onTap: action.isNotEmpty
              ? () => unawaited(
                    UniversalActionEngine.execute(context, widget.connection, packId, action),
                  )
              : null,
          padding: const EdgeInsets.all(14),
          borderRadius: 18,
          borderOverride: accent.withValues(alpha: 0.35),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Icon(icon, color: accent, size: 20),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (label.isNotEmpty)
                          Text(
                            label,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: p.textPrimary,
                            ),
                          ),
                        if (subtitle.isNotEmpty)
                          Text(
                            subtitle,
                            style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              if (kids.isNotEmpty) ...[
                const SizedBox(height: 10),
                ...kids,
              ],
            ],
          ),
        );
    }
  }
}

class _MobileAnimatedMount extends StatefulWidget {
  final String animation;
  final Color accent;
  final Widget child;

  const _MobileAnimatedMount({
    required this.animation,
    required this.accent,
    required this.child,
  });

  @override
  State<_MobileAnimatedMount> createState() => _MobileAnimatedMountState();
}

class _MobileAnimatedMountState extends State<_MobileAnimatedMount>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );
    _applyAnimation(widget.animation);
  }

  @override
  void didUpdateWidget(covariant _MobileAnimatedMount oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _applyAnimation(widget.animation);
    }
  }

  void _applyAnimation(String animation) {
    _ctrl.stop();
    if (animation == 'glow' || animation == 'pulse') {
      _ctrl.repeat(reverse: true);
    } else if (animation == 'slide' || animation == 'scale') {
      _ctrl.forward(from: 0);
    } else {
      _ctrl.value = 0;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.animation == 'glow') {
      return AnimatedBuilder(
        animation: _ctrl,
        builder: (_, child) => DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            boxShadow: [
              BoxShadow(
                color: widget.accent.withValues(alpha: 0.08 + _ctrl.value * 0.14),
                blurRadius: 8 + _ctrl.value * 8,
              ),
            ],
          ),
          child: child,
        ),
        child: widget.child,
      );
    }
    if (widget.animation == 'pulse') {
      return ScaleTransition(
        scale: Tween<double>(begin: 0.985, end: 1.015).animate(
          CurvedAnimation(parent: _ctrl, curve: Curves.easeInOut),
        ),
        child: widget.child,
      );
    }
    if (widget.animation == 'scale') {
      return ScaleTransition(
        scale: CurvedAnimation(parent: _ctrl, curve: Curves.easeOutBack),
        child: widget.child,
      );
    }
    if (widget.animation == 'slide') {
      return SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.12),
          end: Offset.zero,
        ).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic)),
        child: widget.child,
      );
    }
    return widget.child;
  }
}
