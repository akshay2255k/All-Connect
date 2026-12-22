import 'dart:io';

import 'package:flutter/material.dart';

Future<void> launchExternalBrowserUrl(String url) async {
  try {
    await Process.run('cmd', ['/c', 'start', '', url], runInShell: true);
  } catch (_) {}
}

class WindowsSocialLinksRow extends StatelessWidget {
  const WindowsSocialLinksRow({super.key});

  static const String _instagramUrl = 'https://www.instagram.com/akshaye_e_/';
  static const String _githubUrl = 'https://github.com/akshay2255k';
  static const String _linkedinUrl = 'https://www.linkedin.com/in/akshay-k-ai/';

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _WinSocialButton(
          tooltip: 'Instagram',
          gradient: const [Color(0xFFF58529), Color(0xFFDD2A7B), Color(0xFF8134AF)],
          onTap: () => launchExternalBrowserUrl(_instagramUrl),
          child: CustomPaint(
            size: const Size(15, 15),
            painter: _WinInstagramPainter(),
          ),
        ),
        const SizedBox(width: 12),
        _WinSocialButton(
          tooltip: 'GitHub',
          color: const Color(0xFF1F2937),
          borderColor: Colors.white24,
          onTap: () => launchExternalBrowserUrl(_githubUrl),
          child: CustomPaint(
            size: const Size(15, 15),
            painter: _WinGitHubPainter(),
          ),
        ),
        const SizedBox(width: 12),
        _WinSocialButton(
          tooltip: 'LinkedIn',
          color: const Color(0xFF0A66C2),
          onTap: () => launchExternalBrowserUrl(_linkedinUrl),
          child: const Text(
            'in',
            style: TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.4,
              height: 1.0,
            ),
          ),
        ),
      ],
    );
  }
}

class _WinSocialButton extends StatelessWidget {
  final String tooltip;
  final List<Color>? gradient;
  final Color? color;
  final Color? borderColor;
  final VoidCallback onTap;
  final Widget child;

  const _WinSocialButton({
    required this.tooltip,
    required this.onTap,
    required this.child,
    this.gradient,
    this.color,
    this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          width: 32,
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: gradient == null ? color : null,
            gradient: gradient != null
                ? LinearGradient(
                    begin: Alignment.bottomLeft,
                    end: Alignment.topRight,
                    colors: gradient!,
                  )
                : null,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: borderColor ?? Colors.white.withValues(alpha: 0.14),
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

class _WinInstagramPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(1.5, 1.5, size.width - 3, size.height - 3),
        const Radius.circular(3.8),
      ),
      stroke,
    );
    canvas.drawCircle(
      Offset(size.width / 2, size.height / 2),
      size.width * 0.22,
      stroke,
    );
    canvas.drawCircle(
      Offset(size.width * 0.74, size.height * 0.26),
      1.0,
      Paint()..color = Colors.white,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _WinGitHubPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;
    final w = size.width;
    final h = size.height;
    final path = Path()
      ..moveTo(w * 0.5, h * 0.12)
      ..cubicTo(w * 0.25, h * 0.12, w * 0.12, h * 0.30, w * 0.12, h * 0.52)
      ..cubicTo(w * 0.12, h * 0.70, w * 0.24, h * 0.85, w * 0.38, h * 0.89)
      ..lineTo(w * 0.40, h * 0.78)
      ..cubicTo(w * 0.31, h * 0.79, w * 0.29, h * 0.72, w * 0.26, h * 0.70)
      ..cubicTo(w * 0.24, h * 0.68, w * 0.31, h * 0.67, w * 0.33, h * 0.71)
      ..cubicTo(w * 0.36, h * 0.75, w * 0.39, h * 0.74, w * 0.41, h * 0.73)
      ..lineTo(w * 0.41, h * 0.66)
      ..cubicTo(w * 0.29, h * 0.64, w * 0.23, h * 0.56, w * 0.23, h * 0.44)
      ..cubicTo(w * 0.23, h * 0.39, w * 0.25, h * 0.34, w * 0.28, h * 0.31)
      ..lineTo(w * 0.27, h * 0.22)
      ..lineTo(w * 0.36, h * 0.26)
      ..cubicTo(w * 0.44, h * 0.24, w * 0.56, h * 0.24, w * 0.64, h * 0.26)
      ..lineTo(w * 0.73, h * 0.22)
      ..lineTo(w * 0.72, h * 0.31)
      ..cubicTo(w * 0.75, h * 0.34, w * 0.77, h * 0.39, w * 0.77, h * 0.44)
      ..cubicTo(w * 0.77, h * 0.56, w * 0.71, h * 0.64, w * 0.59, h * 0.66)
      ..lineTo(w * 0.59, h * 0.76)
      ..lineTo(w * 0.62, h * 0.89)
      ..cubicTo(w * 0.76, h * 0.85, w * 0.88, h * 0.70, w * 0.88, h * 0.52)
      ..cubicTo(w * 0.88, h * 0.30, w * 0.75, h * 0.12, w * 0.5, h * 0.12)
      ..close();
    canvas.drawPath(path, fill);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

Future<void> showWindowsAboutDialog(
  BuildContext context, {
  Future<void> Function()? onUnpairPhone,
}) async {
  final cs = Theme.of(context).colorScheme;
  await showDialog<void>(
    context: context,
    builder: (ctx) {
      return Dialog(
        backgroundColor: cs.surfaceContainerLowest,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640, maxHeight: 680),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 18, 14, 12),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.asset(
                        'assets/logo.png',
                        width: 38,
                        height: 38,
                        fit: BoxFit.contain,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'About All Connect',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: cs.onSurface,
                            ),
                          ),
                          const Text(
                            'Seamless Encrypted Phone ↔ Windows PC Ecosystem • v1.2.5',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: Color(0xFF00D2B8),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(22, 16, 22, 22),
                  children: [
                    _aboutSection(
                      cs,
                      'Core Ecosystem Features',
                      const [
                        (
                          'Unified Gateway v2 & Instant LAN ↔ Cloud Switch',
                          'Strict HMAC-protected Local Wi-Fi (port 8765) and self-healing Cloudflare TLS Global 5G Tunnel switching cleanly within ~1.5 seconds as your phone moves across networks.'
                        ),
                        (
                          'Biometric Boot & Lock Unlock',
                          'Unlock your Windows 11 PC at both the Lock Screen and Cold Boot Login Screen using phone Fingerprint (ECDSA P-256 + Windows Credential Provider V2) with 1-click Admin Key Sync.'
                        ),
                        (
                          'VLC Direct 4K Cinema & Single Lock ↔ Unlock Toggle',
                          'Stream original 4K/HDR videos with audio and subtitles directly from VLC over LAN (port 8768) or Global HTTP 206, plus lock/unlock the PC display effortlessly while streaming.'
                        ),
                        (
                          'Background Turbo Files, Windows 11 Share Sheet & PC Browser',
                          'Share files, photos, videos, links, and text directly to your phone from the native Windows 11 Share menu or browse/transfer storage remotely over LAN, USB Turbo, and Global 5G.'
                        ),
                        (
                          'Verified In-App Updater',
                          'Check GitHub Releases, verify exact SHA-256 checksums, and install Windows and Android updates directly inside the app.'
                        ),
                        (
                          'Additional Features Store & Volume Booster',
                          'Browse Available and Downloaded packs on demand with zero install bloat. Download Volume Booster (v1.0.0) to self-boost laptop audio up to 400% and phone audio up to 300% with AI Clarity anti-clipping protection.'
                        ),
                        (
                          'Screen Mirroring & Windows Virtual Webcam (AllConnectVCam)',
                          'Adaptive RTT-scaled screen mirroring and native Windows 11 Virtual Camera powered by your phone camera with mandatory phone Allow/Reject confirmation.'
                        ),
                        (
                          'Smart Calls & Bluetooth Headset Routing',
                          'Answer or place calls from your PC with caller ID, mute mic, switch mid-call between phone earpiece and laptop, and automatically route call audio through your laptop Bluetooth headset or earbuds with live audio device switching.'
                        ),
                        (
                          'Phone Media & Volume Control from Laptop',
                          'View live Now Playing media metadata and control Play/Pause, Previous, Next, Media and Ring volume sliders, Quick Mute, and Normal/Vibrate/Silent ringer modes directly from Windows over both LAN and Global Cloud.'
                        ),
                        (
                          'Notifications, Auto-OTP, Clipboard, Macro Deck & Presentation Laser',
                          'Mirror notifications with inline replies and Auto-OTP copy, sync clipboards both ways, share keyboard & mouse (Universal Input), trigger Macro Deck actions, and use Gyro Presentation Air Laser.'
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _aboutSection(
                      cs,
                      'System Services & Permissions Transparency',
                      const [
                        (
                          'Windows Credential Provider & Session 0 Service',
                          'AllConnectUnlock.dll and AllConnectUnlockService run strictly on local LAN (port 8769) for Boot/Lock Screen biometric unlock.'
                        ),
                        (
                          'Firewall LAN Ports',
                          'Local WebSocket (8765), File Transfer (8766), Biometric Unlock (8769), and VLC 4K Cinema (8768) operate on your local Wi-Fi network.'
                        ),
                        (
                          'Bluetooth Audio Bridge',
                          'Routes active call audio via Windows WASAPI between your paired phone HFP and your laptop Bluetooth headset or speakers.'
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _aboutSection(
                      cs,
                      'Privacy & Security Architecture',
                      const [
                        (
                          'End-to-End AES-256-GCM Encryption',
                          'All traffic between phone and PC is encrypted using keys derived via X25519 + HKDF-SHA256 during QR pairing.'
                        ),
                        (
                          'Local-First & Zero Cloud Storage',
                          'Personal files, messages, contacts, and clipboard stay strictly between your own paired devices.'
                        ),
                        (
                          'Windows DPAPI Vault',
                          'Windows credentials used for biometric unlock are encrypted with DPAPI (LOCAL_MACHINE) and verified using single-use 15-second challenges.'
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    if (onUnpairPhone != null) ...[
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: const Color(0xFFEF4444).withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color:
                                const Color(0xFFEF4444).withValues(alpha: 0.45),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.link_off_rounded,
                              color: Color(0xFFEF4444),
                              size: 20,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Unpair Phone',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w800,
                                      color: cs.onSurface,
                                    ),
                                  ),
                                  Text(
                                    'Disconnect your phone, clear pairing data, and restart to the setup guide',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: const Color(0xFFEF4444),
                                side: BorderSide(
                                  color: const Color(0xFFEF4444)
                                      .withValues(alpha: 0.6),
                                ),
                              ),
                              onPressed: () async {
                                final confirmed = await showDialog<bool>(
                                  context: ctx,
                                  builder: (dCtx) => AlertDialog(
                                    title: const Text('Unpair Phone?'),
                                    content: const Text(
                                      'This will disconnect your phone, clear pairing data, and restart All Connect to the setup guide.',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.of(dCtx).pop(false),
                                        child: const Text('Cancel'),
                                      ),
                                      FilledButton(
                                        style: FilledButton.styleFrom(
                                          backgroundColor:
                                              const Color(0xFFDC2626),
                                          foregroundColor: Colors.white,
                                        ),
                                        onPressed: () =>
                                            Navigator.of(dCtx).pop(true),
                                        child: const Text('Unpair & Restart'),
                                      ),
                                    ],
                                  ),
                                );
                                if (confirmed == true) {
                                  if (ctx.mounted) {
                                    Navigator.of(ctx).pop();
                                  }
                                  await onUnpairPhone();
                                }
                              },
                              icon: const Icon(Icons.link_off_rounded, size: 16),
                              label: const Text('Unpair Phone'),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 18),
                    ],
                    Center(
                      child: Text(
                        'Created by Akshay K • Developed by Across',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Center(child: WindowsSocialLinksRow()),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

Widget _aboutSection(
  ColorScheme cs,
  String title,
  List<(String, String)> bullets,
) {
  return Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: cs.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w800,
            color: cs.primary,
          ),
        ),
        const SizedBox(height: 10),
        ...bullets.map(
          (b) => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '• ${b.$1}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Padding(
                  padding: const EdgeInsets.only(left: 11),
                  child: Text(
                    b.$2,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: cs.onSurfaceVariant,
                      height: 1.38,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
