import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Global glass blur switch auto-tuned from real hardware tier (`heavy_glass_blur`).
class MobileGlassPerf {
  static bool blurEnabled = true;
}

class MobileThemeController extends ChangeNotifier {
  static const _storageKey = 'mobile_theme_mode';
  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  ThemeMode _mode = ThemeMode.dark;
  bool _loaded = false;

  ThemeMode get mode => _mode;
  bool get isDark => _mode == ThemeMode.dark;
  bool get loaded => _loaded;
  MobileGlassPalette get palette =>
      isDark ? MobileGlassPalette.dark : MobileGlassPalette.light;

  Future<void> load() async {
    try {
      final saved = await _storage.read(key: _storageKey);
      if (saved == 'light') {
        _mode = ThemeMode.light;
      } else if (saved == 'dark') {
        _mode = ThemeMode.dark;
      }
    } catch (_) {}
    _loaded = true;
    notifyListeners();
  }

  Future<void> setDarkMode(bool dark) async {
    final next = dark ? ThemeMode.dark : ThemeMode.light;
    if (_mode == next) return;
    _mode = next;
    notifyListeners();
    try {
      await _storage.write(key: _storageKey, value: dark ? 'dark' : 'light');
    } catch (_) {}
  }

  Future<void> toggle() => setDarkMode(!isDark);
}

class MobileThemeScope extends InheritedNotifier<MobileThemeController> {
  const MobileThemeScope({
    super.key,
    required MobileThemeController controller,
    required super.child,
  }) : super(notifier: controller);

  static MobileThemeController of(BuildContext context) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<MobileThemeScope>();
    assert(scope != null, 'MobileThemeScope not found in widget tree');
    return scope!.notifier!;
  }

  static MobileThemeController? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<MobileThemeScope>()
        ?.notifier;
  }
}

class MobileGlassPalette {
  final bool isDark;
  final Color backdropTint;
  final Color glassFill;
  final Color glassFillStrong;
  final Color glassBorder;
  final Color glassHighlight;
  final Color shadowColor;
  final Color textPrimary;
  final Color textSecondary;
  final Color primary;
  final Color onlineColor;
  final Color onlineGlow;
  final Color danger;
  final Color warning;
  final Color inputFill;

  const MobileGlassPalette({
    required this.isDark,
    required this.backdropTint,
    required this.glassFill,
    required this.glassFillStrong,
    required this.glassBorder,
    required this.glassHighlight,
    required this.shadowColor,
    required this.textPrimary,
    required this.textSecondary,
    required this.primary,
    required this.onlineColor,
    required this.onlineGlow,
    required this.danger,
    required this.warning,
    required this.inputFill,
  });

  static const light = MobileGlassPalette(
    isDark: false,
    backdropTint: Color(0x36F4F7FC),
    glassFill: Color(0xA8F6F9FE),
    glassFillStrong: Color(0xD4FFFFFF),
    glassBorder: Color(0xEBFFFFFF),
    glassHighlight: Color(0xFFFFFFFF),
    shadowColor: Color(0x1F0F172A),
    textPrimary: Color(0xFF0F1115),
    textSecondary: Color(0xFF334155),
    primary: Color(0xFF009B8A),
    onlineColor: Color(0xFF16A34A),
    onlineGlow: Color(0xFF22C55E),
    danger: Color(0xFFDC2626),
    warning: Color(0xFFD97706),
    inputFill: Color(0x88FFFFFF),
  );

  static const dark = MobileGlassPalette(
    isDark: true,
    backdropTint: Color(0xB8080A0F),
    glassFill: Color(0xB814161C),
    glassFillStrong: Color(0xD814161C),
    glassBorder: Color(0x42FFFFFF),
    glassHighlight: Color(0x28FFFFFF),
    shadowColor: Color(0x7A000000),
    textPrimary: Color(0xFFFFFFFF),
    textSecondary: Color(0xFFA8B0BC),
    primary: Color(0xFF00D2B8),
    onlineColor: Color(0xFF22C55E),
    onlineGlow: Color(0xFF22C55E),
    danger: Color(0xFFEF4444),
    warning: Color(0xFFF59E0B),
    inputFill: Color(0x991C2029),
  );

  static MobileGlassPalette of(BuildContext context) {
    final controller = MobileThemeScope.maybeOf(context);
    if (controller != null) return controller.palette;
    return Theme.of(context).brightness == Brightness.dark ? dark : light;
  }

  ThemeData toThemeData() {
    final scheme = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: isDark ? Brightness.dark : Brightness.light,
    ).copyWith(
      primary: primary,
      secondary: isDark ? const Color(0xFF60A5FA) : const Color(0xFF2563EB),
      surface: isDark ? const Color(0xFF0D1017) : const Color(0xFFF2F6FC),
      surfaceContainerHighest: glassFillStrong,
      surfaceContainer: glassFill,
      onSurface: textPrimary,
      onSurfaceVariant: textSecondary,
      outlineVariant: glassBorder,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: isDark ? Brightness.dark : Brightness.light,
      colorScheme: scheme,
      scaffoldBackgroundColor: Colors.transparent,
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme: IconThemeData(color: textPrimary),
        titleTextStyle: TextStyle(
          color: textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: glassFillStrong,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          color: textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: TextStyle(
          color: textSecondary,
          fontSize: 14,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: glassBorder, width: 1.2),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: glassFillStrong,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor:
            isDark ? const Color(0xEE141821) : const Color(0xEEFFFFFF),
        contentTextStyle: TextStyle(
          color: textPrimary,
          fontWeight: FontWeight.w600,
        ),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: glassBorder),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: inputFill,
        hintStyle: TextStyle(color: textSecondary),
        labelStyle: TextStyle(color: textSecondary),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: glassBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: glassBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: primary, width: 1.5),
        ),
      ),
      textTheme: TextTheme(
        bodyLarge: TextStyle(color: textPrimary),
        bodyMedium: TextStyle(color: textPrimary),
        bodySmall: TextStyle(color: textSecondary),
        titleLarge: TextStyle(color: textPrimary, fontWeight: FontWeight.w700),
        titleMedium: TextStyle(color: textPrimary, fontWeight: FontWeight.w700),
      ),
    );
  }
}

/// Full-bleed bg-2.jpg wallpaper scaffold with Light/Dark liquid glass overlay.
class LiquidGlassScaffold extends StatelessWidget {
  final Widget body;
  final PreferredSizeWidget? appBar;
  final Widget? floatingActionButton;
  final Widget? bottomNavigationBar;
  final bool safeArea;
  final bool extendBodyBehindAppBar;

  const LiquidGlassScaffold({
    super.key,
    required this.body,
    this.appBar,
    this.floatingActionButton,
    this.bottomNavigationBar,
    this.safeArea = true,
    this.extendBodyBehindAppBar = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.asset(
          'assets/images/bg-2.jpg',
          fit: BoxFit.cover,
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: p.backdropTint,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: p.isDark
                  ? [
                      const Color(0xC407090E),
                      const Color(0xA810141E),
                      const Color(0xCC06080D),
                    ]
                  : [
                      const Color(0x38FFFFFF),
                      const Color(0x26E2ECFA),
                      const Color(0x44F8FAFC),
                    ],
            ),
          ),
        ),
        Scaffold(
          backgroundColor: Colors.transparent,
          extendBodyBehindAppBar: extendBodyBehindAppBar,
          appBar: appBar,
          floatingActionButton: floatingActionButton,
          bottomNavigationBar: bottomNavigationBar,
          body: safeArea ? SafeArea(child: body) : body,
        ),
      ],
    );
  }
}

class LiquidGlassAppBar extends StatelessWidget implements PreferredSizeWidget {
  final String title;
  final String? subtitle;
  final List<Widget>? actions;
  final Widget? leading;

  const LiquidGlassAppBar({
    super.key,
    required this.title,
    this.subtitle,
    this.actions,
    this.leading,
  });

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight + 8);

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return AppBar(
      backgroundColor: Colors.transparent,
      elevation: 0,
      leading: leading,
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
            ),
          ),
          if (subtitle != null && subtitle!.isNotEmpty)
            Text(
              subtitle!,
              style: TextStyle(
                color: p.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
            ),
        ],
      ),
      actions: actions,
    );
  }
}

class LiquidGlassCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double borderRadius;
  final bool enableBlur;
  final bool strong;
  final Color? tintOverride;
  final Color? borderOverride;
  final VoidCallback? onTap;

  const LiquidGlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin,
    this.borderRadius = 22,
    this.enableBlur = true,
    this.strong = false,
    this.tintOverride,
    this.borderOverride,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    final fill = tintOverride ?? (strong ? p.glassFillStrong : p.glassFill);
    final border = borderOverride ?? p.glassBorder;

    Widget card = Container(
      padding: padding,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: tintOverride != null
              ? [
                  fill,
                  fill.withValues(alpha: (fill.a * 0.85).clamp(0.0, 1.0)),
                ]
              : (p.isDark
                  ? [
                      fill,
                      const Color(0xA614161C),
                    ]
                  : [
                      fill,
                      const Color(0x88EDF3FC),
                    ]),
        ),
        border: Border.all(color: border, width: 1.2),
        boxShadow: [
          BoxShadow(
            color: p.shadowColor,
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: child,
    );

    if (onTap != null) {
      card = Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(borderRadius),
          onTap: onTap,
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(borderRadius),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: tintOverride != null
                    ? [
                        fill,
                        fill.withValues(alpha: (fill.a * 0.85).clamp(0.0, 1.0)),
                      ]
                    : (p.isDark
                        ? [
                            fill,
                            const Color(0xA614161C),
                          ]
                        : [
                            fill,
                            const Color(0x88EDF3FC),
                          ]),
              ),
              border: Border.all(color: border, width: 1.2),
              boxShadow: [
                BoxShadow(
                  color: p.shadowColor,
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Padding(
              padding: padding ?? EdgeInsets.zero,
              child: child,
            ),
          ),
        ),
      );
    }

    if (enableBlur && MobileGlassPerf.blurEnabled) {
      card = ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
          child: card,
        ),
      );
    } else {
      card = ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: card,
      );
    }

    if (margin != null) {
      return Padding(padding: margin!, child: card);
    }
    return card;
  }
}

class AnimatedLiquidButton extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double borderRadius;
  final EdgeInsetsGeometry padding;
  final Color? tintOverride;
  final Color? borderOverride;
  final bool enableBlur;

  const AnimatedLiquidButton({
    super.key,
    required this.child,
    required this.onTap,
    this.borderRadius = 999,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    this.tintOverride,
    this.borderOverride,
    this.enableBlur = true,
  });

  @override
  State<AnimatedLiquidButton> createState() => _AnimatedLiquidButtonState();
}

class _AnimatedLiquidButtonState extends State<AnimatedLiquidButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    final enabled = widget.onTap != null;
    final fill = widget.tintOverride ?? p.glassFillStrong;
    final border = widget.borderOverride ?? p.glassBorder;

    Widget pill = AnimatedScale(
      scale: enabled && _pressed ? 0.96 : 1.0,
      duration: const Duration(milliseconds: 110),
      curve: Curves.easeOutCubic,
      child: Container(
        padding: widget.padding,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(widget.borderRadius),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              fill,
              fill.withValues(alpha: (fill.a * 0.85).clamp(0.0, 1.0)),
            ],
          ),
          border: Border.all(color: border, width: 1.2),
          boxShadow: [
            BoxShadow(
              color: p.shadowColor,
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: widget.child,
      ),
    );

    if (widget.enableBlur && MobileGlassPerf.blurEnabled) {
      pill = ClipRRect(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: pill,
        ),
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
      onTap: enabled
          ? () {
              setState(() => _pressed = false);
              widget.onTap?.call();
            }
          : null,
      onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
      onTapCancel: () => setState(() => _pressed = false),
      child: Semantics(
        button: true,
        enabled: enabled,
        child: Opacity(opacity: enabled ? 1.0 : 0.55, child: pill),
      ),
    );
  }
}

class LiquidGlassPill extends StatelessWidget {
  final Widget child;
  final Color? color;
  final Color? borderColor;
  final Color? glowColor;
  final EdgeInsetsGeometry padding;

  const LiquidGlassPill({
    super.key,
    required this.child,
    this.color,
    this.borderColor,
    this.glowColor,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
  });

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? p.glassFillStrong,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: borderColor ?? p.glassBorder, width: 1.1),
        boxShadow: [
          if (glowColor != null)
            BoxShadow(
              color: glowColor!.withValues(alpha: 0.35),
              blurRadius: 12,
              spreadRadius: 0.5,
            ),
        ],
      ),
      child: child,
    );
  }
}

Future<T?> showLiquidGlassBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = true,
}) {
  final p = MobileGlassPalette.of(context);
  return showModalBottomSheet<T>(
    context: context,
    useSafeArea: true,
    isScrollControlled: isScrollControlled,
    backgroundColor: Colors.transparent,
    builder: (ctx) {
      final bottomInset = MediaQuery.viewInsetsOf(ctx).bottom;
      final sheet = Container(
        decoration: BoxDecoration(
          color: p.glassFillStrong,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          border: Border(
            top: BorderSide(color: p.glassBorder, width: 1.2),
          ),
        ),
        child: Padding(
          padding: EdgeInsets.only(bottom: bottomInset),
          child: builder(ctx),
        ),
      );
      return ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        child: MobileGlassPerf.blurEnabled
            ? BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                child: sheet,
              )
            : sheet,
      );
    },
  );
}
