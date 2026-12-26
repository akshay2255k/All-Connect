import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../screens/control_sheets.dart';
import '../services/connection_service.dart';

/// Executes declarative actions & conditional rules from dynamically downloaded
/// Mobile ui_schema.json packs with zero APK updates required.
class UniversalActionEngine {
  static const MethodChannel _channel = MethodChannel('all_connect/native');

  static bool evaluateCondition(
    Map<String, dynamic> cond,
    Map<String, dynamic> ctx,
  ) {
    final field = (cond['field'] ?? '').toString();
    final op = (cond['op'] ?? 'eq').toString().toLowerCase();
    final expected = cond['value'];
    final actual = ctx[field];
    switch (op) {
      case 'exists':
        return actual != null && actual.toString().isNotEmpty;
      case 'eq':
        return actual?.toString() == expected?.toString();
      case 'neq':
        return actual?.toString() != expected?.toString();
      case 'contains':
        return (actual?.toString() ?? '')
            .toLowerCase()
            .contains((expected?.toString() ?? '').toLowerCase());
      case 'gt':
        return (actual is num ? actual.toDouble() : double.tryParse('$actual') ?? 0) >
            (expected is num ? expected.toDouble() : double.tryParse('$expected') ?? 0);
      case 'gte':
        return (actual is num ? actual.toDouble() : double.tryParse('$actual') ?? 0) >=
            (expected is num ? expected.toDouble() : double.tryParse('$expected') ?? 0);
      case 'lt':
        return (actual is num ? actual.toDouble() : double.tryParse('$actual') ?? 0) <
            (expected is num ? expected.toDouble() : double.tryParse('$expected') ?? 0);
      case 'lte':
        return (actual is num ? actual.toDouble() : double.tryParse('$actual') ?? 0) <=
            (expected is num ? expected.toDouble() : double.tryParse('$expected') ?? 0);
      default:
        return false;
    }
  }

  static Future<void> execute(
    BuildContext context,
    ConnectionService connection,
    String packId,
    Map<String, dynamic> action, {
    dynamic value,
    Map<String, dynamic>? ruleContext,
  }) async {
    if (action.isEmpty) return;

    // Support conditional JSON automation rules: {"if": {...}, "then": [...], "else": [...]}
    if (action['if'] is Map) {
      final ctxMap = <String, dynamic>{
        'online': connection.isOnline,
        'mode': connection.connectionMode,
        'pc_battery': connection.batteryPercent ?? -1,
        'pc_charging': connection.isCharging,
        'value': value,
        if (ruleContext != null) ...ruleContext,
      };
      final passed = evaluateCondition(
        Map<String, dynamic>.from(action['if'] as Map),
        ctxMap,
      );
      final branch = passed ? action['then'] : action['else'];
      if (branch is List) {
        for (final step in branch.whereType<Map>()) {
          if (!context.mounted) return;
          await execute(
            context,
            connection,
            packId,
            Map<String, dynamic>.from(step),
            value: value,
            ruleContext: ctxMap,
          );
        }
      } else if (branch is Map && context.mounted) {
        await execute(
          context,
          connection,
          packId,
          Map<String, dynamic>.from(branch),
          value: value,
          ruleContext: ctxMap,
        );
      }
      return;
    }

    final kind = (action['type'] ?? '').toString().toLowerCase();
    switch (kind) {
      case 'pc_ipc':
      case 'plugin_action':
        final op = (action['op'] ?? action['ipc_action'] ?? '').toString();
        final targetPack = (action['pack_id'] ?? packId).toString();
        final params = action['params'] is Map
            ? Map<String, dynamic>.from(action['params'] as Map)
            : <String, dynamic>{};
        if (value != null) params['value'] = value;
        await connection.sendPluginAction(targetPack, op, params);
        return;

      case 'media_control':
        final cmd = (action['command'] ?? 'play_pause').toString();
        await connection.sendMediaCommand(cmd);
        return;

      case 'volume_set':
        final pct = (value is num ? value.round() : (action['percent'] as num?)?.round() ?? 50)
            .clamp(0, 100);
        await connection.sendMediaCommand(pct <= 0 ? 'mute' : 'vol_set:$pct');
        return;

      case 'clipboard_copy':
        final txt = (action['text'] ?? value ?? '').toString();
        if (txt.isNotEmpty) {
          await Clipboard.setData(ClipboardData(text: txt));
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Copied to clipboard'), duration: Duration(seconds: 2)),
            );
          }
        }
        return;

      case 'toast':
        final msg = (action['message'] ?? '').toString();
        if (msg.isNotEmpty && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
          );
        }
        return;

      case 'vibrate':
        await HapticFeedback.mediumImpact();
        try {
          await _channel.invokeMethod<bool>('vibrateShort', {
            'ms': (action['ms'] as num?)?.toInt() ?? 40,
          });
        } catch (_) {}
        return;

      case 'flashlight_toggle':
        try {
          await _channel.invokeMethod<bool>('toggleFlashlight', {
            if (value is bool) 'enabled': value,
          });
        } catch (_) {}
        return;

      case 'open_settings':
        final target = (action['target'] ?? 'app').toString();
        try {
          await _channel.invokeMethod<bool>('openSettingsTarget', {'target': target});
        } catch (_) {}
        return;

      case 'open_url':
        final url = (action['url'] ?? '').toString().trim();
        if (url.isNotEmpty) {
          try {
            await _channel.invokeMethod<bool>('openExternalUrl', {'url': url});
          } catch (_) {}
        }
        return;

      case 'send_notification':
        final title = (action['title'] ?? 'All Connect').toString();
        final body = (action['body'] ?? action['message'] ?? '').toString();
        try {
          await _channel.invokeMethod<bool>('showBatteryAlert', {
            'title': title,
            'body': body,
          });
        } catch (_) {}
        return;

      case 'native_sheet':
        final sheet = (action['sheet'] ?? '').toString().toLowerCase();
        if (!context.mounted) return;
        if (sheet == 'self_boost' || sheet == 'volume_booster') {
          await showPhoneSelfBoostSheet(context);
        } else if (sheet == 'media') {
          await showMediaSheet(context, connection);
        } else if (sheet == 'power') {
          await showPowerSheet(context, connection);
        } else if (sheet == 'clipboard') {
          await showClipboardSheet(context, connection);
        }
        return;

      default:
        return;
    }
  }
}
