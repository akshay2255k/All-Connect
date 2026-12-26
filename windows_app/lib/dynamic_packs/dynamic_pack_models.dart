import 'package:flutter/material.dart';

/// Standardized Dynamic Mount Slots for Windows zero-update feature packs.
class WindowsMountSlots {
  static const String bottomBar = 'bottom_bar';
  static const String topBar = 'top_bar';
  static const String sidebarHeader = 'sidebar_header';
  static const String sidebarFooter = 'sidebar_footer';
  static const String dashboardSection = 'dashboard_section';
  static const String settingsSection = 'settings_section';
  static const String companionPanel = 'companion_panel';
  static const String mediaPopup = 'media_popup';
  static const String floatingOverlay = 'floating_overlay';
  static const String customTab = 'custom_tab';

  static const Set<String> all = {
    bottomBar,
    topBar,
    sidebarHeader,
    sidebarFooter,
    dashboardSection,
    settingsSection,
    companionPanel,
    mediaPopup,
    floatingOverlay,
    customTab,
  };
}

class DynamicMountEntry {
  final String id;
  final String packId;
  final String slot;
  final int order;
  final String type;
  final String nativeWidget;
  final String label;
  final String subtitle;
  final String icon;
  final String accentHex;
  final String animation;
  final Map<String, dynamic> action;
  final Map<String, dynamic> raw;

  const DynamicMountEntry({
    required this.id,
    required this.packId,
    required this.slot,
    required this.order,
    required this.type,
    this.nativeWidget = '',
    this.label = '',
    this.subtitle = '',
    this.icon = 'extension',
    this.accentHex = '',
    this.animation = 'none',
    this.action = const {},
    this.raw = const {},
  });

  factory DynamicMountEntry.fromMap(Map<dynamic, dynamic> map) {
    final normalized = <String, dynamic>{};
    map.forEach((k, v) => normalized[k.toString()] = v);
    final rawAction = normalized['action'];
    return DynamicMountEntry(
      id: (normalized['id'] ?? '').toString(),
      packId: (normalized['pack_id'] ?? '').toString(),
      slot: (normalized['slot'] ?? '').toString(),
      order: (normalized['order'] as num?)?.toInt() ?? 100,
      type: (normalized['type'] ?? 'button').toString(),
      nativeWidget: (normalized['native_widget'] ?? '').toString(),
      label: (normalized['label'] ?? normalized['title'] ?? '').toString(),
      subtitle: (normalized['subtitle'] ?? '').toString(),
      icon: (normalized['icon'] ?? 'extension').toString(),
      accentHex: (normalized['accent'] ?? normalized['color'] ?? '').toString(),
      animation: (normalized['animation'] ?? 'none').toString(),
      action: rawAction is Map
          ? Map<String, dynamic>.from(rawAction)
          : const <String, dynamic>{},
      raw: normalized,
    );
  }
}

Color? parseDynamicHexColor(String hex) {
  final clean = hex.trim().replaceAll('#', '');
  if (clean.isEmpty) return null;
  final normalized = clean.length == 6 ? 'FF$clean' : clean;
  final val = int.tryParse(normalized, radix: 16);
  return val != null ? Color(val) : null;
}

IconData resolveDynamicIcon(String name) {
  switch (name.trim().toLowerCase()) {
    case 'graphic_eq':
    case 'equalizer':
      return Icons.graphic_eq_rounded;
    case 'volume_up':
    case 'speaker':
      return Icons.volume_up_rounded;
    case 'bolt':
    case 'flash':
      return Icons.bolt_rounded;
    case 'auto_awesome':
    case 'sparkle':
      return Icons.auto_awesome_rounded;
    case 'tune':
    case 'sliders':
      return Icons.tune_rounded;
    case 'shield':
      return Icons.shield_rounded;
    case 'speed':
      return Icons.speed_rounded;
    case 'mic':
      return Icons.mic_rounded;
    case 'videocam':
      return Icons.videocam_rounded;
    case 'music_note':
      return Icons.music_note_rounded;
    case 'folder':
      return Icons.folder_rounded;
    case 'settings':
      return Icons.settings_rounded;
    case 'widgets':
    case 'apps':
      return Icons.widgets_rounded;
    case 'star':
      return Icons.star_rounded;
    case 'rocket':
      return Icons.rocket_launch_rounded;
    case 'timer':
      return Icons.timer_rounded;
    case 'notifications':
      return Icons.notifications_rounded;
    default:
      return Icons.extension_rounded;
  }
}
