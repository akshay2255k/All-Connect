import 'dart:ui';

import 'package:flutter/material.dart';

import '../theme/windows_glass_theme.dart';

/// Global Windows glass blur switch auto-tuned from PC hardware tier (`heavy_glass_blur`).
class WindowsGlassPerf {
  static bool blurEnabled = true;
}

/// Multi-layered ambient aurora gradient backdrop with soft radial glows.
class AuroraBackground extends StatelessWidget {
  final WindowsGlassThemeData theme;
  final Widget child;

  const AuroraBackground({
    super.key,
    required this.theme,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final orb1 = theme.glowOrbs[0];
    final orb2 = theme.glowOrbs.length > 1 ? theme.glowOrbs[1] : orb1;
    final orb3 = theme.glowOrbs.length > 2 ? theme.glowOrbs[2] : orb2;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: theme.auroraColors,
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            top: -140,
            left: -100,
            child: IgnorePointer(
              child: Container(
                width: 460,
                height: 460,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      orb1.withValues(alpha: theme.isLight ? 0.22 : 0.20),
                      orb1.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: -160,
            right: -90,
            child: IgnorePointer(
              child: Container(
                width: 520,
                height: 520,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      orb2.withValues(alpha: theme.isLight ? 0.18 : 0.18),
                      orb2.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 120,
            right: 220,
            child: IgnorePointer(
              child: Container(
                width: 340,
                height: 340,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      orb3.withValues(alpha: theme.isLight ? 0.14 : 0.11),
                      orb3.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

/// Real frosted glass surface with razor-thin luminous rim border and subtle depth shadow.
class GlassContainer extends StatelessWidget {
  final WindowsGlassThemeData theme;
  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final bool strong;
  final bool enableBlur;
  final Color? tintOverride;
  final Color? borderOverride;
  final double? width;
  final double? height;

  const GlassContainer({
    super.key,
    required this.theme,
    required this.child,
    this.borderRadius = 18,
    this.padding,
    this.margin,
    this.strong = false,
    this.enableBlur = true,
    this.tintOverride,
    this.borderOverride,
    this.width,
    this.height,
  });

  @override
  Widget build(BuildContext context) {
    final fill =
        tintOverride ?? (strong ? theme.glassFillStrong : theme.glassFill);
    final border = borderOverride ?? theme.glassBorder;

    Widget content = AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(
              theme.glassHighlight.withValues(alpha: theme.isLight ? 0.35 : 0.12),
              fill,
            ),
            fill,
            fill.withValues(alpha: (fill.a * 0.84).clamp(0.0, 1.0)),
          ],
          stops: const [0.0, 0.35, 1.0],
        ),
        border: Border.all(color: border, width: 1.05),
        boxShadow: [
          BoxShadow(
            color: theme.shadowColor,
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
          BoxShadow(
            color: theme.accentGlow.withValues(
              alpha: theme.isLight ? 0.06 : 0.08,
            ),
            blurRadius: 28,
            spreadRadius: -6,
          ),
        ],
      ),
      child: Stack(
        children: [
          // Subtle inner top-edge specular sheen
          Positioned(
            top: 0,
            left: 14,
            right: 14,
            height: 1,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      Colors.transparent,
                      theme.glassHighlight.withValues(
                        alpha: theme.isLight ? 0.85 : 0.45,
                      ),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (padding != null)
            Padding(padding: padding!, child: child)
          else
            child,
        ],
      ),
    );

    if (enableBlur && WindowsGlassPerf.blurEnabled) {
      content = ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: BackdropFilter(
          filter: ImageFilter.blur(
            sigmaX: theme.blurSigma,
            sigmaY: theme.blurSigma,
          ),
          child: content,
        ),
      );
    } else {
      content = ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: content,
      );
    }

    if (margin != null) {
      return Padding(padding: margin!, child: content);
    }
    return content;
  }
}

/// Interactive GlassCard with hover lift/glow and optional tap spring animation.
class GlassCard extends StatefulWidget {
  final WindowsGlassThemeData theme;
  final Widget child;
  final VoidCallback? onTap;
  final double borderRadius;
  final EdgeInsetsGeometry padding;
  final bool enableBlur;
  final bool active;
  final Color? accentColor;

  const GlassCard({
    super.key,
    required this.theme,
    required this.child,
    this.onTap,
    this.borderRadius = 14,
    this.padding = const EdgeInsets.all(14),
    this.enableBlur = false,
    this.active = false,
    this.accentColor,
  });

  @override
  State<GlassCard> createState() => _GlassCardState();
}

class _GlassCardState extends State<GlassCard> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final accent = widget.accentColor ?? widget.theme.primary;
    final interactive = widget.onTap != null;
    final scale = _pressed
        ? 0.965
        : (_hovered && interactive ? 1.015 : 1.0);
    final translateY = _hovered && interactive && !_pressed ? -1.5 : 0.0;

    final baseFill = widget.active
        ? accent.withValues(alpha: widget.theme.isLight ? 0.14 : 0.22)
        : widget.theme.glassCardFill;
    final fill = _hovered && interactive
        ? Color.alphaBlend(
            accent.withValues(alpha: widget.theme.isLight ? 0.06 : 0.10),
            baseFill,
          )
        : baseFill;

    final borderColor = widget.active
        ? accent.withValues(alpha: 0.72)
        : (_hovered && interactive
            ? accent.withValues(alpha: 0.48)
            : widget.theme.glassBorder);

    Widget body = AnimatedContainer(
      duration: Duration(milliseconds: _pressed ? 110 : 180),
      curve: Curves.easeOutCubic,
      transform: Matrix4.identity()
        ..translateByDouble(0.0, translateY, 0.0, 1.0)
        ..scaleByDouble(scale, scale, 1.0, 1.0),
      transformAlignment: Alignment.center,
      padding: widget.padding,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(widget.borderRadius),
        border: Border.all(
          color: borderColor,
          width: widget.active || _hovered ? 1.25 : 1.0,
        ),
        boxShadow: [
          if (widget.active || (_hovered && interactive))
            BoxShadow(
              color: accent.withValues(
                alpha: widget.active ? 0.22 : 0.14,
              ),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
        ],
      ),
      child: widget.child,
    );

    if (widget.enableBlur && WindowsGlassPerf.blurEnabled) {
      body = ClipRRect(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: body,
        ),
      );
    }

    if (!interactive) return body;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTap: () {
          setState(() => _pressed = false);
          widget.onTap?.call();
        },
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        child: Semantics(
          button: true,
          enabled: true,
          child: body,
        ),
      ),
    );
  }
}

/// Animated Glass Button with hover lift, rim glow, and spring press scale.
class AnimatedGlassButton extends StatefulWidget {
  final WindowsGlassThemeData theme;
  final VoidCallback? onPressed;
  final Widget child;
  final bool primary;
  final Color? accentColor;
  final double borderRadius;
  final EdgeInsetsGeometry padding;

  const AnimatedGlassButton({
    super.key,
    required this.theme,
    required this.onPressed,
    required this.child,
    this.primary = false,
    this.accentColor,
    this.borderRadius = 12,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
  });

  @override
  State<AnimatedGlassButton> createState() => _AnimatedGlassButtonState();
}

class _AnimatedGlassButtonState extends State<AnimatedGlassButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final accent = widget.accentColor ?? widget.theme.primary;
    final scale = !enabled
        ? 1.0
        : (_pressed ? 0.965 : (_hovered ? 1.015 : 1.0));
    final dy = enabled && _hovered && !_pressed ? -1.5 : 0.0;

    final fill = !enabled
        ? widget.theme.navPillFill.withValues(alpha: 0.4)
        : (widget.primary
            ? accent.withValues(alpha: _hovered ? 1.0 : 0.90)
            : (_hovered
                ? accent.withValues(alpha: widget.theme.isLight ? 0.14 : 0.22)
                : widget.theme.navPillFill));

    final border = widget.primary
        ? accent.withValues(alpha: 0.9)
        : (_hovered ? accent.withValues(alpha: 0.65) : widget.theme.glassBorder);

    final fgColor = widget.primary
        ? widget.theme.navPillActiveText
        : (enabled
            ? widget.theme.textPrimary
            : widget.theme.textSecondary.withValues(alpha: 0.6));

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onTap: enabled
            ? () {
                setState(() => _pressed = false);
                widget.onPressed?.call();
              }
            : null,
        onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: () => setState(() => _pressed = false),
        child: Semantics(
          button: true,
          enabled: enabled,
          child: AnimatedContainer(
          duration: Duration(milliseconds: _pressed ? 110 : 180),
          curve: Curves.easeOutCubic,
          transform: Matrix4.identity()
            ..translateByDouble(0.0, dy, 0.0, 1.0)
            ..scaleByDouble(scale, scale, 1.0, 1.0),
          transformAlignment: Alignment.center,
          padding: widget.padding,
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(widget.borderRadius),
            border: Border.all(color: border, width: 1.05),
            boxShadow: [
              if (enabled && (widget.primary || _hovered))
                BoxShadow(
                  color: accent.withValues(alpha: widget.primary ? 0.30 : 0.18),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
            ],
          ),
          child: DefaultTextStyle.merge(
            style: TextStyle(
              color: fgColor,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
            child: IconTheme.merge(
              data: IconThemeData(color: fgColor, size: 16),
              child: widget.child,
            ),
          ),
        ),
      ),
    ),
    );
  }
}

/// Interactive Navigation Pill for Top, Rail, or Dock navigation.
class GlassNavPill extends StatefulWidget {
  final WindowsGlassThemeData theme;
  final IconData icon;
  final String label;
  final bool selected;
  final int badgeCount;
  final VoidCallback onTap;
  final bool compact;
  final bool verticalRail;

  const GlassNavPill({
    super.key,
    required this.theme,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badgeCount = 0,
    this.compact = false,
    this.verticalRail = false,
  });

  @override
  State<GlassNavPill> createState() => _GlassNavPillState();
}

class _GlassNavPillState extends State<GlassNavPill> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final t = widget.theme;
    final scale = _pressed ? 0.96 : (_hovered ? 1.02 : 1.0);
    final dy = _hovered && !_pressed ? -1.5 : 0.0;

    final bg = widget.selected
        ? t.navPillActiveFill
        : (_hovered ? t.navPillFill.withValues(alpha: 0.9) : Colors.transparent);

    final fg = widget.selected
        ? t.navPillActiveText
        : (_hovered ? t.textPrimary : t.textSecondary);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTap: () {
          setState(() => _pressed = false);
          widget.onTap();
        },
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        child: Semantics(
          button: true,
          selected: widget.selected,
          child: AnimatedContainer(
          duration: Duration(milliseconds: _pressed ? 110 : 180),
          curve: Curves.easeOutCubic,
          transform: Matrix4.identity()
            ..translateByDouble(0.0, dy, 0.0, 1.0)
            ..scaleByDouble(scale, scale, 1.0, 1.0),
          transformAlignment: Alignment.center,
          padding: EdgeInsets.symmetric(
            horizontal: widget.verticalRail ? 12 : (widget.compact ? 10 : 13),
            vertical: widget.verticalRail ? 10 : 8,
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: widget.selected
                  ? t.navPillActiveFill.withValues(alpha: 0.9)
                  : (_hovered ? t.glassBorder : Colors.transparent),
            ),
            boxShadow: [
              if (widget.selected)
                BoxShadow(
                  color: t.accentGlow.withValues(alpha: 0.34),
                  blurRadius: 14,
                  offset: const Offset(0, 3),
                ),
            ],
          ),
          child: Row(
            mainAxisSize:
                widget.verticalRail ? MainAxisSize.max : MainAxisSize.min,
            children: [
              Icon(widget.icon, size: 16, color: fg),
              if (!widget.compact || widget.verticalRail) ...[
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg,
                      fontSize: 12.5,
                      fontWeight:
                          widget.selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              ],
              if (widget.badgeCount > 0) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: widget.selected
                        ? widget.theme.navPillActiveText.withValues(alpha: 0.22)
                        : t.primary.withValues(alpha: 0.20),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    widget.badgeCount > 99 ? '99+' : '${widget.badgeCount}',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: widget.selected
                          ? widget.theme.navPillActiveText
                          : t.primary,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
    );
  }
}

/// Interactive visual preview card for Windows Settings showing palette + mini wireframe layout.
class ThemeMiniPreviewCard extends StatefulWidget {
  final WindowsGlassThemeData presetTheme;
  final WindowsGlassThemeData currentTheme;
  final bool selected;
  final VoidCallback onSelect;

  const ThemeMiniPreviewCard({
    super.key,
    required this.presetTheme,
    required this.currentTheme,
    required this.selected,
    required this.onSelect,
  });

  @override
  State<ThemeMiniPreviewCard> createState() => _ThemeMiniPreviewCardState();
}

class _ThemeMiniPreviewCardState extends State<ThemeMiniPreviewCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.presetTheme;
    final c = widget.currentTheme;
    final borderColor = widget.selected
        ? c.primary
        : (_hovered ? c.primary.withValues(alpha: 0.55) : c.glassBorder);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onSelect,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          transform: Matrix4.identity()
            ..translateByDouble(0.0, _hovered ? -2.0 : 0.0, 0.0, 1.0),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: widget.selected
                ? c.primary.withValues(alpha: 0.14)
                : c.glassCardFill,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: borderColor,
              width: widget.selected ? 1.6 : 1.0,
            ),
            boxShadow: [
              if (widget.selected || _hovered)
                BoxShadow(
                  color: c.primary.withValues(alpha: widget.selected ? 0.22 : 0.1),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Mini wireframe preview of this preset's distinct layout
              Container(
                height: 76,
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: p.auroraColors,
                  ),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: p.glassBorder),
                ),
                child: _buildMiniWireframe(p),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                  if (widget.selected)
                    Icon(Icons.check_circle_rounded, size: 17, color: c.primary),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                p.layoutLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: c.primary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                p.subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: c.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _box(Color color, {double? width, double? height, double radius = 4}) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }

  Widget _buildMiniWireframe(WindowsGlassThemeData p) {
    final panel = p.glassFillStrong;
    final accent = p.primary;
    switch (p.layout) {
      case WindowsLayoutStructure.topNavLeftPhone:
        return Column(
          children: [
            _box(accent.withValues(alpha: 0.75), height: 10, radius: 5),
            const SizedBox(height: 4),
            Expanded(
              child: Row(
                children: [
                  Expanded(flex: 3, child: _box(panel)),
                  const SizedBox(width: 4),
                  Expanded(flex: 7, child: _box(panel)),
                ],
              ),
            ),
          ],
        );
      case WindowsLayoutStructure.leftRailRightPhone:
        return Row(
          children: [
            _box(accent.withValues(alpha: 0.75), width: 16, radius: 4),
            const SizedBox(width: 4),
            Expanded(flex: 6, child: _box(panel)),
            const SizedBox(width: 4),
            Expanded(flex: 3, child: _box(panel)),
          ],
        );
      case WindowsLayoutStructure.topStripBottomDock:
        return Column(
          children: [
            _box(panel, height: 12),
            const SizedBox(height: 4),
            Expanded(child: _box(panel)),
            const SizedBox(height: 4),
            _box(accent.withValues(alpha: 0.8), width: 92, height: 10, radius: 5),
          ],
        );
      case WindowsLayoutStructure.rightCommandCenter:
        return Column(
          children: [
            _box(panel, height: 9),
            const SizedBox(height: 4),
            Expanded(
              child: Row(
                children: [
                  Expanded(
                    flex: 7,
                    child: Column(
                      children: [
                        _box(accent.withValues(alpha: 0.75), height: 9),
                        const SizedBox(height: 3),
                        Expanded(child: _box(panel)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(flex: 3, child: _box(panel)),
                ],
              ),
            ),
          ],
        );
      case WindowsLayoutStructure.bentoDeck:
        return Column(
          children: [
            Row(
              children: [
                Expanded(child: _box(accent.withValues(alpha: 0.75), height: 12)),
                const SizedBox(width: 4),
                Expanded(child: _box(panel, height: 12)),
              ],
            ),
            const SizedBox(height: 4),
            Expanded(
              child: Row(
                children: [
                  Expanded(flex: 3, child: _box(panel)),
                  const SizedBox(width: 4),
                  Expanded(flex: 7, child: _box(panel)),
                ],
              ),
            ),
          ],
        );
      case WindowsLayoutStructure.studioBottomStrip:
        return Column(
          children: [
            _box(accent.withValues(alpha: 0.75), height: 10),
            const SizedBox(height: 4),
            Expanded(
              child: Row(
                children: [
                  Expanded(flex: 3, child: _box(panel)),
                  const SizedBox(width: 4),
                  Expanded(flex: 7, child: _box(panel)),
                ],
              ),
            ),
            const SizedBox(height: 4),
            _box(panel, height: 10),
          ],
        );
    }
  }
}

class TactileHoverScale extends StatefulWidget {
  const TactileHoverScale({
    super.key,
    required this.child,
    this.hoverScale = 1.025,
    this.pressScale = 0.975,
    this.duration = const Duration(milliseconds: 160),
    this.enabled = true,
  });

  final Widget child;
  final double hoverScale;
  final double pressScale;
  final Duration duration;
  final bool enabled;

  @override
  State<TactileHoverScale> createState() => _TactileHoverScaleState();
}

class _TactileHoverScaleState extends State<TactileHoverScale> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    final scale = _pressed
        ? widget.pressScale
        : (_hovered ? widget.hoverScale : 1.0);
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: Listener(
        onPointerDown: (_) => setState(() => _pressed = true),
        onPointerUp: (_) => setState(() => _pressed = false),
        onPointerCancel: (_) => setState(() => _pressed = false),
        child: AnimatedScale(
          scale: scale,
          duration: widget.duration,
          curve: Curves.easeOutCubic,
          child: widget.child,
        ),
      ),
    );
  }
}

class AnimatedStatusPill extends StatelessWidget {
  const AnimatedStatusPill({
    super.key,
    required this.label,
    required this.active,
    required this.activeColor,
    required this.inactiveColor,
    this.icon,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    this.fontSize = 11.5,
  });

  final String label;
  final bool active;
  final Color activeColor;
  final Color inactiveColor;
  final IconData? icon;
  final EdgeInsetsGeometry padding;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final fg = active ? activeColor : inactiveColor;
    return AnimatedScale(
      scale: active ? 1.02 : 1.0,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutBack,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        padding: padding,
        decoration: BoxDecoration(
          color: active
              ? activeColor.withValues(alpha: 0.16)
              : inactiveColor.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: active
                ? activeColor.withValues(alpha: 0.5)
                : inactiveColor.withValues(alpha: 0.25),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: fontSize + 2, color: fg),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: FontWeight.w700,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
