import 'dart:async';

import 'package:flutter/foundation.dart';

import 'dynamic_pack_models.dart';

typedef DynamicIpcSender = Future<dynamic> Function(
  Map<String, dynamic> payload, {
  Duration timeout,
});

/// Live store tracking active PC dynamic UI mounts from installed packs.
class DynamicPackStore extends ChangeNotifier {
  DynamicPackStore._();
  static final DynamicPackStore instance = DynamicPackStore._();

  List<DynamicMountEntry> _mounts = const [];
  final Map<String, dynamic> _widgetValues = {};
  bool _loading = false;

  List<DynamicMountEntry> get allMounts => List.unmodifiable(_mounts);
  bool get loading => _loading;

  List<DynamicMountEntry> mountsForSlot(String slot) {
    final matching = _mounts.where((m) => m.slot == slot).toList();
    matching.sort((a, b) => a.order.compareTo(b.order));
    return matching;
  }

  dynamic readValue(String key, dynamic fallback) =>
      _widgetValues.containsKey(key) ? _widgetValues[key] : fallback;

  void writeValue(String key, dynamic value) {
    _widgetValues[key] = value;
    notifyListeners();
  }

  void applyRawMounts(dynamic rawMounts) {
    if (rawMounts is! List) return;
    final parsed = rawMounts
        .whereType<Map>()
        .map(DynamicMountEntry.fromMap)
        .where((m) => WindowsMountSlots.all.contains(m.slot))
        .toList();
    parsed.sort((a, b) => a.order.compareTo(b.order));
    _mounts = parsed;
    notifyListeners();
  }

  Future<void> refreshFromIpc(
    DynamicIpcSender sendIpc, {
    bool forceCatalog = false,
  }) async {
    if (_loading) return;
    _loading = true;
    try {
      final resp = await sendIpc(
        {
          'action': 'get_dynamic_mounts',
          if (forceCatalog) 'refresh': true,
        },
        timeout: const Duration(seconds: 6),
      );
      if (resp is Map && resp['ok'] == true && resp['mounts'] is List) {
        applyRawMounts(resp['mounts']);
      }
    } catch (_) {
    } finally {
      _loading = false;
    }
  }
}
