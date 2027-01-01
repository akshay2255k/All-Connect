import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

/// Six distinct visual & structural presets for All Connect Windows.
enum AppThemePreset {
  nebulaGlass,
  crystalFrost,
  cyberNeon,
  auroraEmerald,
  sunsetVelvet,
  obsidianMinimal,
}

enum WindowsLayoutStructure {
  topNavLeftPhone, // 1. Nebula Glass: Top pill nav + Left phone + Right content
  leftRailRightPhone, // 2. Crystal Frost: Left vertical rail + Center content + Right phone
  topStripBottomDock, // 3. Cyber Neon: Top status/actions + Wide center + Bottom macOS dock
  rightCommandCenter, // 4. Aurora Emerald: Top bar + Left content w/ tabs + Right command deck
  bentoDeck, // 5. Sunset Velvet: Split top Bento bar + Left phone/webcam + Right content
  studioBottomStrip, // 6. Obsidian Minimal: Top nav + Middle workspace + Full-width bottom strip
}

class WindowsGlassThemeData {
  final AppThemePreset preset;
  final WindowsLayoutStructure layout;
  final String name;
  final String subtitle;
  final String layoutLabel;
  final Brightness brightness;

  // Ambient Aurora Backdrop
  final Color baseBg;
  final List<Color> auroraColors;
  final List<Color> glowOrbs;

  // Frosted Glass Surfaces
  final Color glassFill;
  final Color glassFillStrong;
  final Color glassCardFill;
  final Color glassBorder;
  final Color glassHighlight;
  final Color shadowColor;

  // Accents & Status
  final Color primary;
  final Color secondary;
  final Color accentGlow;
  final Color success;
  final Color warning;
  final Color danger;

  // Typography
  final Color textPrimary;
  final Color textSecondary;

  // Navigation & Controls
  final Color navPillFill;
  final Color navPillActiveFill;
  final Color navPillActiveText;
  final double blurSigma;

  const WindowsGlassThemeData({
    required this.preset,
    required this.layout,
    required this.name,
    required this.subtitle,
    required this.layoutLabel,
    required this.brightness,
    required this.baseBg,
    required this.auroraColors,
    required this.glowOrbs,
    required this.glassFill,
    required this.glassFillStrong,
    required this.glassCardFill,
    required this.glassBorder,
    required this.glassHighlight,
    required this.shadowColor,
    required this.primary,
    required this.secondary,
    required this.accentGlow,
    required this.success,
    required this.warning,
    required this.danger,
    required this.textPrimary,
    required this.textSecondary,
    required this.navPillFill,
    required this.navPillActiveFill,
    required this.navPillActiveText,
    this.blurSigma = 18.0,
  });

  bool get isLight => brightness == Brightness.light;

  ColorScheme toColorScheme() {
    return ColorScheme.fromSeed(
      seedColor: primary,
      brightness: brightness,
    ).copyWith(
      primary: primary,
      onPrimary: navPillActiveText,
      secondary: secondary,
      surface: baseBg,
      surfaceContainerLowest: glassFillStrong,
      surfaceContainerLow: glassFill,
      surfaceContainer: glassCardFill,
      surfaceContainerHigh: navPillFill,
      outlineVariant: glassBorder,
      onSurface: textPrimary,
      onSurfaceVariant: textSecondary,
    );
  }

  static WindowsGlassThemeData forPreset(AppThemePreset preset) {
    switch (preset) {
      case AppThemePreset.nebulaGlass:
        return const WindowsGlassThemeData(
          preset: AppThemePreset.nebulaGlass,
          layout: WindowsLayoutStructure.topNavLeftPhone,
          name: 'Nebula Glass',
          subtitle: 'Midnight indigo aurora & floating top pills',
          layoutLabel: 'Top Nav • Left Phone',
          brightness: Brightness.dark,
          baseBg: Color(0xFF070B16),
          auroraColors: [
            Color(0xFF070B16),
            Color(0xFF0D1730),
            Color(0xFF10192E),
          ],
          glowOrbs: [
            Color(0xFF3B82F6),
            Color(0xFF6366F1),
            Color(0xFF00D2B8),
          ],
          glassFill: Color(0x9911192C),
          glassFillStrong: Color(0xCC152038),
          glassCardFill: Color(0x8817223B),
          glassBorder: Color(0x3893C5FD),
          glassHighlight: Color(0x28FFFFFF),
          shadowColor: Color(0x70020617),
          primary: Color(0xFF60A5FA),
          secondary: Color(0xFF818CF8),
          accentGlow: Color(0xFF3B82F6),
          success: Color(0xFF22C55E),
          warning: Color(0xFFF59E0B),
          danger: Color(0xFFEF4444),
          textPrimary: Color(0xFFF8FAFC),
          textSecondary: Color(0xFF94A3B8),
          navPillFill: Color(0x661E293B),
          navPillActiveFill: Color(0xFF3B82F6),
          navPillActiveText: Color(0xFFFFFFFF),
          blurSigma: 20,
        );

      case AppThemePreset.crystalFrost:
        return const WindowsGlassThemeData(
          preset: AppThemePreset.crystalFrost,
          layout: WindowsLayoutStructure.leftRailRightPhone,
          name: 'Crystal Frost',
          subtitle: 'Pearl-white ice glass & left navigation rail',
          layoutLabel: 'Left Rail • Right Phone',
          brightness: Brightness.light,
          baseBg: Color(0xFFEAF2FA),
          auroraColors: [
            Color(0xFFF4F8FD),
            Color(0xFFE4EEF9),
            Color(0xFFEAF4F8),
          ],
          glowOrbs: [
            Color(0xFF38BDF8),
            Color(0xFF818CF8),
            Color(0xFF0EA5E9),
          ],
          glassFill: Color(0xB8FFFFFF),
          glassFillStrong: Color(0xDEFFFFFF),
          glassCardFill: Color(0xA8F8FBFF),
          glassBorder: Color(0xD8FFFFFF),
          glassHighlight: Color(0xFFFFFFFF),
          shadowColor: Color(0x220F172A),
          primary: Color(0xFF0284C7),
          secondary: Color(0xFF4F46E5),
          accentGlow: Color(0xFF0EA5E9),
          success: Color(0xFF16A34A),
          warning: Color(0xFFD97706),
          danger: Color(0xFFDC2626),
          textPrimary: Color(0xFF0F172A),
          textSecondary: Color(0xFF475569),
          navPillFill: Color(0x88E2E8F0),
          navPillActiveFill: Color(0xFF0284C7),
          navPillActiveText: Color(0xFFFFFFFF),
          blurSigma: 18,
        );

      case AppThemePreset.cyberNeon:
        return const WindowsGlassThemeData(
          preset: AppThemePreset.cyberNeon,
          layout: WindowsLayoutStructure.topStripBottomDock,
          name: 'Cyber Neon',
          subtitle: 'OLED black rim-lit glass & bottom macOS Dock',
          layoutLabel: 'Top Strip • Bottom Dock',
          brightness: Brightness.dark,
          baseBg: Color(0xFF030408),
          auroraColors: [
            Color(0xFF030408),
            Color(0xFF090814),
            Color(0xFF040910),
          ],
          glowOrbs: [
            Color(0xFF00F0FF),
            Color(0xFFA855F7),
            Color(0xFFEC4899),
          ],
          glassFill: Color(0xAA0A0D14),
          glassFillStrong: Color(0xD40E121C),
          glassCardFill: Color(0x990D111A),
          glassBorder: Color(0x5000F0FF),
          glassHighlight: Color(0x30A855F7),
          shadowColor: Color(0x99000000),
          primary: Color(0xFF00E5FF),
          secondary: Color(0xFFC084FC),
          accentGlow: Color(0xFF00E5FF),
          success: Color(0xFF10B981),
          warning: Color(0xFFFBBF24),
          danger: Color(0xFFF43F5E),
          textPrimary: Color(0xFFF8FAFC),
          textSecondary: Color(0xFFA1A1AA),
          navPillFill: Color(0x8018181B),
          navPillActiveFill: Color(0xFF00E5FF),
          navPillActiveText: Color(0xFF030408),
          blurSigma: 20,
        );

      case AppThemePreset.auroraEmerald:
        return const WindowsGlassThemeData(
          preset: AppThemePreset.auroraEmerald,
          layout: WindowsLayoutStructure.rightCommandCenter,
          name: 'Aurora Emerald',
          subtitle: 'Forest-teal glass & right-hand command deck',
          layoutLabel: 'Left Content • Right Deck',
          brightness: Brightness.dark,
          baseBg: Color(0xFF041214),
          auroraColors: [
            Color(0xFF041214),
            Color(0xFF071E20),
            Color(0xFF0A2422),
          ],
          glowOrbs: [
            Color(0xFF00D2B8),
            Color(0xFF10B981),
            Color(0xFF06B6D4),
          ],
          glassFill: Color(0x990A1D20),
          glassFillStrong: Color(0xCC0E282C),
          glassCardFill: Color(0x88102A2D),
          glassBorder: Color(0x452DD4BF),
          glassHighlight: Color(0x285EEAD4),
          shadowColor: Color(0x80020D0E),
          primary: Color(0xFF00D2B8),
          secondary: Color(0xFF34D399),
          accentGlow: Color(0xFF14B8A6),
          success: Color(0xFF22C55E),
          warning: Color(0xFFF59E0B),
          danger: Color(0xFFFB7185),
          textPrimary: Color(0xFFECFDF5),
          textSecondary: Color(0xFF99B8B4),
          navPillFill: Color(0x70112F33),
          navPillActiveFill: Color(0xFF00D2B8),
          navPillActiveText: Color(0xFF041214),
          blurSigma: 19,
        );

      case AppThemePreset.sunsetVelvet:
        return const WindowsGlassThemeData(
          preset: AppThemePreset.sunsetVelvet,
          layout: WindowsLayoutStructure.bentoDeck,
          name: 'Sunset Velvet',
          subtitle: 'Warm obsidian-amber glass & split Bento deck',
          layoutLabel: 'Bento Top • Balanced Deck',
          brightness: Brightness.dark,
          baseBg: Color(0xFF13090E),
          auroraColors: [
            Color(0xFF13090E),
            Color(0xFF211018),
            Color(0xFF1B1114),
          ],
          glowOrbs: [
            Color(0xFFF97316),
            Color(0xFFF43F5E),
            Color(0xFFF59E0B),
          ],
          glassFill: Color(0x9E21121A),
          glassFillStrong: Color(0xCF2B1722),
          glassCardFill: Color(0x8A29161F),
          glassBorder: Color(0x48FB923C),
          glassHighlight: Color(0x2AFDA4AF),
          shadowColor: Color(0x850D0408),
          primary: Color(0xFFFB923C),
          secondary: Color(0xFFF472B6),
          accentGlow: Color(0xFFF97316),
          success: Color(0xFF34D399),
          warning: Color(0xFFFBBF24),
          danger: Color(0xFFEF4444),
          textPrimary: Color(0xFFFFF7ED),
          textSecondary: Color(0xFFD6B4BE),
          navPillFill: Color(0x70381C28),
          navPillActiveFill: Color(0xFFFB923C),
          navPillActiveText: Color(0xFF1C0A05),
          blurSigma: 18,
        );

      case AppThemePreset.obsidianMinimal:
        return const WindowsGlassThemeData(
          preset: AppThemePreset.obsidianMinimal,
          layout: WindowsLayoutStructure.studioBottomStrip,
          name: 'Obsidian Minimal',
          subtitle: 'Pro monochrome slate glass & bottom command strip',
          layoutLabel: 'Top Bar • Bottom Strip',
          brightness: Brightness.dark,
          baseBg: Color(0xFF0A0B0E),
          auroraColors: [
            Color(0xFF0A0B0E),
            Color(0xFF13151B),
            Color(0xFF161920),
          ],
          glowOrbs: [
            Color(0xFFE2E8F0),
            Color(0xFF64748B),
            Color(0xFF94A3B8),
          ],
          glassFill: Color(0xA616181F),
          glassFillStrong: Color(0xD91D2029),
          glassCardFill: Color(0x941C1F27),
          glassBorder: Color(0x3AE2E8F0),
          glassHighlight: Color(0x28FFFFFF),
          shadowColor: Color(0x8A000000),
          primary: Color(0xFFF8FAFC),
          secondary: Color(0xFF94A3B8),
          accentGlow: Color(0xFFCBD5E1),
          success: Color(0xFF22C55E),
          warning: Color(0xFFF59E0B),
          danger: Color(0xFFEF4444),
          textPrimary: Color(0xFFF8FAFC),
          textSecondary: Color(0xFF9CA3AF),
          navPillFill: Color(0x75262A34),
          navPillActiveFill: Color(0xFFF8FAFC),
          navPillActiveText: Color(0xFF0A0B0E),
          blurSigma: 16,
        );
    }
  }
}

class WindowsThemeController extends ChangeNotifier {
  AppThemePreset _preset = AppThemePreset.obsidianMinimal;
  bool _loaded = false;

  AppThemePreset get preset => _preset;
  WindowsGlassThemeData get theme => WindowsGlassThemeData.forPreset(_preset);
  bool get loaded => _loaded;

  File _configFile() {
    final localAppData =
        Platform.environment['LOCALAPPDATA'] ??
        Platform.environment['USERPROFILE'] ??
        '.';
    return File('$localAppData\\AllConnect\\ui_theme.json');
  }

  Future<void> load() async {
    try {
      final f = _configFile();
      if (await f.exists()) {
        final raw = await f.readAsString();
        final data = jsonDecode(raw);
        if (data is Map && data['preset'] is String) {
          final name = data['preset'] as String;
          for (final p in AppThemePreset.values) {
            if (p.name == name) {
              _preset = p;
              break;
            }
          }
        }
      }
    } catch (_) {}
    _loaded = true;
    notifyListeners();
  }

  Future<void> setPreset(AppThemePreset preset) async {
    if (_preset == preset) return;
    _preset = preset;
    notifyListeners();
    try {
      final f = _configFile();
      await f.parent.create(recursive: true);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode({'preset': preset.name}), flush: true);
      await tmp.rename(f.path);
    } catch (_) {}
  }
}
