import 'dart:async';

import 'package:flutter/material.dart';

import 'dynamic_pack_models.dart';
import 'dynamic_pack_store.dart';

typedef NativeMountBuilder = Widget Function(
  BuildContext context,
  DynamicMountEntry entry,
);

/// Universal zero-update UI host that renders installed packs' declarative
/// ui_schema.json entries (or native widget bindings) for a named slot.
class DynamicSlotHost extends StatelessWidget {
  final String slot;
  final DynamicIpcSender sendIpc;
  final void Function(String message)? onBanner;
  final Map<String, NativeMountBuilder> nativeBuilders;
  final Axis axis;
  final double spacing;

  const DynamicSlotHost({
    super.key,
    required this.slot,
    required this.sendIpc,
    this.onBanner,
    this.nativeBuilders = const {},
    this.axis = Axis.horizontal,
    this.spacing = 6,
  });

  @override
  Widget build(BuildContext context) {
    final store = DynamicPackStore.instance;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final entries = store.mountsForSlot(slot);
        if (entries.isEmpty) {
          return const SizedBox.shrink();
        }
        final children = entries
            .map((entry) => _buildEntry(context, entry, store))
            .toList();
        if (axis == Axis.horizontal) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: _intersperse(children, SizedBox(width: spacing)),
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: _intersperse(children, SizedBox(height: spacing)),
        );
      },
    );
  }

  List<Widget> _intersperse(List<Widget> items, Widget gap) {
    if (items.length <= 1) return items;
    final out = <Widget>[];
    for (var i = 0; i < items.length; i++) {
      out.add(items[i]);
      if (i != items.length - 1) out.add(gap);
    }
    return out;
  }

  Widget _buildEntry(
    BuildContext context,
    DynamicMountEntry entry,
    DynamicPackStore store,
  ) {
    if (entry.type == 'native_widget' && entry.nativeWidget.isNotEmpty) {
      final builder = nativeBuilders[entry.nativeWidget];
      if (builder != null) {
        return _AnimatedMountWrapper(
          animation: entry.animation,
          accent: parseDynamicHexColor(entry.accentHex) ??
              Theme.of(context).colorScheme.primary,
          child: builder(context, entry),
        );
      }
      return const SizedBox.shrink();
    }
    return _AnimatedMountWrapper(
      animation: entry.animation,
      accent: parseDynamicHexColor(entry.accentHex) ??
          Theme.of(context).colorScheme.primary,
      child: _buildDeclarativeNode(context, entry.raw, entry.packId, store),
    );
  }

  Widget _buildDeclarativeNode(
    BuildContext context,
    Map<String, dynamic> node,
    String packId,
    DynamicPackStore store,
  ) {
    final cs = Theme.of(context).colorScheme;
    final type = (node['type'] ?? 'button').toString().toLowerCase();
    final label = (node['label'] ?? node['title'] ?? '').toString();
    final subtitle = (node['subtitle'] ?? '').toString();
    final icon = resolveDynamicIcon((node['icon'] ?? 'extension').toString());
    final accent =
        parseDynamicHexColor((node['accent'] ?? node['color'] ?? '').toString()) ??
            cs.primary;
    final stateKey = '$packId:${node['state_key'] ?? node['id'] ?? label}';
    final action = node['action'] is Map
        ? Map<String, dynamic>.from(node['action'] as Map)
        : const <String, dynamic>{};

    switch (type) {
      case 'pill':
      case 'button':
        return InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => unawaited(_executeAction(context, packId, action, null, store)),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: accent.withValues(alpha: 0.45)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 15, color: accent),
                if (label.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
                  ),
                ],
              ],
            ),
          ),
        );

      case 'badge':
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: accent.withValues(alpha: 0.4)),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              color: accent,
            ),
          ),
        );

      case 'text':
        return Text(
          label,
          style: TextStyle(
            fontSize: (node['font_size'] as num?)?.toDouble() ?? 12.5,
            fontWeight: node['bold'] == true ? FontWeight.w700 : FontWeight.w500,
            color: cs.onSurface,
          ),
        );

      case 'switch':
        final val = store.readValue(stateKey, node['value'] == true) == true;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: accent),
            const SizedBox(width: 8),
            if (label.isNotEmpty)
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: cs.onSurface),
                ),
              ),
            Switch.adaptive(
              value: val,
              activeTrackColor: accent.withValues(alpha: 0.65),
              onChanged: (next) {
                store.writeValue(stateKey, next);
                unawaited(_executeAction(context, packId, action, next, store));
              },
            ),
          ],
        );

      case 'slider':
        final min = (node['min'] as num?)?.toDouble() ?? 0.0;
        final max = (node['max'] as num?)?.toDouble() ?? 100.0;
        final initial = (node['value'] as num?)?.toDouble() ?? min;
        final val = ((store.readValue(stateKey, initial) as num?)?.toDouble() ?? initial)
            .clamp(min, max);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (label.isNotEmpty)
              Text(
                '$label (${val.round()})',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: cs.onSurface),
              ),
            Slider(
              value: val,
              min: min,
              max: max,
              activeColor: accent,
              onChanged: (next) => store.writeValue(stateKey, next),
              onChangeEnd: (next) =>
                  unawaited(_executeAction(context, packId, action, next, store)),
            ),
          ],
        );

      case 'dropdown':
        final opts = (node['options'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            const <String>[];
        if (opts.isEmpty) return const SizedBox.shrink();
        final cur = store.readValue(stateKey, node['value']?.toString() ?? opts.first).toString();
        final safeCur = opts.contains(cur) ? cur : opts.first;
        return DropdownButton<String>(
          value: safeCur,
          underline: const SizedBox.shrink(),
          items: opts
              .map((o) => DropdownMenuItem<String>(value: o, child: Text(o)))
              .toList(),
          onChanged: (next) {
            if (next != null) {
              store.writeValue(stateKey, next);
              unawaited(_executeAction(context, packId, action, next, store));
            }
          },
        );

      case 'row':
        final kids = (node['children'] as List?)
                ?.whereType<Map>()
                .map((c) => _buildDeclarativeNode(
                      context,
                      Map<String, dynamic>.from(c),
                      packId,
                      store,
                    ))
                .toList() ??
            const <Widget>[];
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: _intersperse(kids, const SizedBox(width: 8)),
        );

      case 'column':
      case 'section':
      case 'card':
        final kids = (node['children'] as List?)
                ?.whereType<Map>()
                .map((c) => _buildDeclarativeNode(
                      context,
                      Map<String, dynamic>.from(c),
                      packId,
                      store,
                    ))
                .toList() ??
            const <Widget>[];
        return Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: accent.withValues(alpha: 0.35)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (label.isNotEmpty)
                Row(
                  children: [
                    Icon(icon, size: 17, color: accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                ),
              ],
              if (kids.isNotEmpty) ...[
                const SizedBox(height: 10),
                ..._intersperse(kids, const SizedBox(height: 8)),
              ],
            ],
          ),
        );

      default:
        return const SizedBox.shrink();
    }
  }

  Future<void> _executeAction(
    BuildContext context,
    String packId,
    Map<String, dynamic> action,
    dynamic value,
    DynamicPackStore store,
  ) async {
    if (action.isEmpty) return;
    final kind = (action['type'] ?? '').toString().toLowerCase();
    if (kind == 'toast') {
      final msg = (action['message'] ?? '').toString();
      if (msg.isNotEmpty) onBanner?.call(msg);
      return;
    }
    if (kind == 'open_dialog') {
      final body = action['body'];
      if (body is Map && context.mounted) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text((action['title'] ?? packId).toString()),
            content: SingleChildScrollView(
              child: _buildDeclarativeNode(
                ctx,
                Map<String, dynamic>.from(body),
                packId,
                store,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Close'),
              ),
            ],
          ),
        );
      }
      return;
    }
    if (kind == 'pc_ipc' || kind == 'plugin_action') {
      final payload = <String, dynamic>{
        'action': 'plugin_action',
        'pack_id': (action['pack_id'] ?? packId).toString(),
        'op': (action['op'] ?? action['ipc_action'] ?? '').toString(),
        if (action['params'] is Map)
          ...Map<String, dynamic>.from(action['params'] as Map),
        if (value != null) 'value': value,
      };
      final resp = await sendIpc(payload, timeout: const Duration(seconds: 8));
      if (resp is Map) {
        final msg = resp['message']?.toString();
        if (msg != null && msg.isNotEmpty) {
          onBanner?.call(msg);
        }
      }
    }
  }
}

class _AnimatedMountWrapper extends StatefulWidget {
  final String animation;
  final Color accent;
  final Widget child;

  const _AnimatedMountWrapper({
    required this.animation,
    required this.accent,
    required this.child,
  });

  @override
  State<_AnimatedMountWrapper> createState() => _AnimatedMountWrapperState();
}

class _AnimatedMountWrapperState extends State<_AnimatedMountWrapper>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );
    if (widget.animation == 'pulse' || widget.animation == 'glow') {
      _ctrl.repeat(reverse: true);
    } else if (widget.animation == 'slide' || widget.animation == 'scale') {
      _ctrl.forward();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    switch (widget.animation) {
      case 'pulse':
        return ScaleTransition(
          scale: Tween<double>(begin: 0.985, end: 1.015).animate(
            CurvedAnimation(parent: _ctrl, curve: Curves.easeInOut),
          ),
          child: widget.child,
        );
      case 'scale':
        return ScaleTransition(
          scale: CurvedAnimation(parent: _ctrl, curve: Curves.easeOutBack),
          child: widget.child,
        );
      case 'slide':
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.14),
            end: Offset.zero,
          ).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic)),
          child: widget.child,
        );
      case 'glow':
        return AnimatedBuilder(
          animation: _ctrl,
          builder: (_, child) => DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: widget.accent.withValues(alpha: 0.08 + _ctrl.value * 0.12),
                  blurRadius: 6 + _ctrl.value * 8,
                ),
              ],
            ),
            child: child,
          ),
          child: widget.child,
        );
      default:
        return widget.child;
    }
  }
}
