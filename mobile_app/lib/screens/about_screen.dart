import 'package:flutter/material.dart';

import '../services/connection_service.dart';

class SocialLinksRow extends StatelessWidget {
  final ConnectionService connection;

  const SocialLinksRow({super.key, required this.connection});

  static const String _instagramUrl = 'https://www.instagram.com/akshaye_e_/';
  static const String _githubUrl = 'https://github.com/akshay2255k';
  static const String _linkedinUrl = 'https://www.linkedin.com/in/akshay-k-ai/';

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        _SocialLogoButton(
          tooltip: 'Instagram',
          gradient: const [Color(0xFFF58529), Color(0xFFDD2A7B), Color(0xFF8134AF)],
          onTap: () => connection.openExternalUrl(_instagramUrl),
          child: CustomPaint(
            size: const Size(16, 16),
            painter: _InstagramGlyphPainter(),
          ),
        ),
        const SizedBox(width: 14),
        _SocialLogoButton(
          tooltip: 'GitHub',
          color: const Color(0xFF1F2937),
          borderColor: Colors.white24,
          onTap: () => connection.openExternalUrl(_githubUrl),
          child: CustomPaint(
            size: const Size(16, 16),
            painter: _GitHubGlyphPainter(),
          ),
        ),
        const SizedBox(width: 14),
        _SocialLogoButton(
          tooltip: 'LinkedIn',
          color: const Color(0xFF0A66C2),
          onTap: () => connection.openExternalUrl(_linkedinUrl),
          child: const Text(
            'in',
            style: TextStyle(
              color: Colors.white,
              fontSize: 13.5,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.5,
              height: 1.0,
            ),
          ),
        ),
      ],
    );
  }
}

class _SocialLogoButton extends StatelessWidget {
  final String tooltip;
  final List<Color>? gradient;
  final Color? color;
  final Color? borderColor;
  final VoidCallback onTap;
  final Widget child;

  const _SocialLogoButton({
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
        borderRadius: BorderRadius.circular(11),
        onTap: onTap,
        child: Container(
          width: 34,
          height: 34,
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
            borderRadius: BorderRadius.circular(11),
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

class _InstagramGlyphPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    final rect = RRect.fromRectAndRadius(
      Rect.fromLTWH(1.5, 1.5, size.width - 3, size.height - 3),
      const Radius.circular(4),
    );
    canvas.drawRRect(rect, stroke);
    canvas.drawCircle(
      Offset(size.width / 2, size.height / 2),
      size.width * 0.22,
      stroke,
    );
    canvas.drawCircle(
      Offset(size.width * 0.74, size.height * 0.26),
      1.1,
      Paint()..color = Colors.white,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _GitHubGlyphPainter extends CustomPainter {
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

class AboutScreen extends StatelessWidget {
  final ConnectionService connection;

  const AboutScreen({super.key, required this.connection});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF0B101B),
        elevation: 0,
        title: const Text(
          'About All Connect',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 36),
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF132238), Color(0xFF0F172A)],
              ),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: const Color(0xFF00D2B8).withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Image.asset(
                    'assets/logo.png',
                    width: 54,
                    height: 54,
                    fit: BoxFit.contain,
                  ),
                ),
                const SizedBox(width: 14),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'All Connect',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                      SizedBox(height: 3),
                      Text(
                        'Seamless Encrypted Phone ↔ Windows PC Ecosystem',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Color(0xFF00D2B8),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      SizedBox(height: 3),
                      Text(
                        'Version 1.0.0',
                        style: TextStyle(fontSize: 11.5, color: Colors.white54),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _SectionCard(
            title: 'What All Connect Does',
            icon: Icons.hub_rounded,
            children: const [
              _BulletLine(
                'Biometric Boot & Lock Unlock',
                'Unlock your Windows PC at both the Lock Screen and Cold Boot Login Screen using your phone\'s hardware-backed Fingerprint (ECDSA P-256 via AndroidKeyStore + Windows Credential Provider V2).',
              ),
              _BulletLine(
                'Instant File Transfer & USB Turbo',
                'Send and receive photos, videos, APKs, and folders at full LAN Wi-Fi speed or wired USB Turbo speed with zero cloud upload limits.',
              ),
              _BulletLine(
                'Local Wi-Fi & Global Cloud Tunnel',
                'Automatically connects over low-latency Local Wi-Fi at home and falls back to encrypted Cloudflare Global Tunnel when you are away.',
              ),
              _BulletLine(
                'Live Notifications & Auto-OTP',
                'Mirror phone notifications to Windows with instant inline quick replies and automatic OTP detection & clipboard copy.',
              ),
              _BulletLine(
                'Smart Calls & Bluetooth Headset Routing',
                'Answer incoming calls from your PC with caller ID, mute mic, transfer mid-call between phone earpiece and laptop, and route voice audio through your laptop\'s Bluetooth Headset/Earbuds.',
              ),
              _BulletLine(
                'Screen Mirroring & VLC 4K Cinema',
                'Mirror your phone or PC screen interactively, or auto-stream original 4K/HDR videos with subtitles from VLC directly to your phone over LAN.',
              ),
              _BulletLine(
                'Clipboard Sync, Phone Webcam & Universal Input',
                'Sync text and images between PC and phone, turn your phone into a native Windows 11 Virtual Camera (with mandatory Allow/Reject gate), and type or move across devices seamlessly.',
              ),
            ],
          ),
          const SizedBox(height: 14),
          _SectionCard(
            title: 'Permissions & Transparency',
            icon: Icons.admin_panel_settings_rounded,
            children: const [
              _BulletLine(
                'Local Network & Wi-Fi',
                'Discovers and connects directly to your paired PC over LAN.',
              ),
              _BulletLine(
                'Notifications & Notification Access',
                'Mirrors phone alerts, OTPs, and incoming reply actions to your laptop.',
              ),
              _BulletLine(
                'Phone, Contacts, Call Logs & Bluetooth',
                'Displays caller names on incoming calls and manages Bluetooth Hands-Free audio routing.',
              ),
              _BulletLine(
                'Storage / All Files Access',
                'Lets you browse and transfer files wirelessly between phone and PC.',
              ),
              _BulletLine(
                'Camera & Microphone',
                'Used only when you explicitly approve a Virtual Camera request on your phone.',
              ),
              _BulletLine(
                'Accessibility Service (Strictly Optional)',
                'Only needed if you use Remote Touch control from PC. Core features work 100% without Accessibility, so you can keep it OFF for Google Pay / UPI Safe Mode.',
              ),
            ],
          ),
          const SizedBox(height: 14),
          _SectionCard(
            title: 'Privacy & Security Architecture',
            icon: Icons.verified_user_rounded,
            children: const [
              _BulletLine(
                'End-to-End AES-256-GCM Encryption',
                'All messages, files, clipboard data, and commands are encrypted with keys derived via X25519 + HKDF-SHA256 during QR pairing.',
              ),
              _BulletLine(
                'Local-First Design',
                'Your files, notifications, contacts, and clipboard stay strictly between your phone and your PC — zero third-party cloud storage.',
              ),
              _BulletLine(
                'Windows DPAPI Vault',
                'Biometric unlock credentials on PC are sealed with Windows DPAPI (LOCAL_MACHINE) and verified via single-use 15-second challenges.',
              ),
            ],
          ),
          const SizedBox(height: 26),
          const Center(
            child: Text(
              'Developed by Across',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: Colors.white70,
                letterSpacing: 0.4,
              ),
            ),
          ),
          const SizedBox(height: 12),
          SocialLinksRow(connection: connection),
        ],
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final List<Widget> children;

  const _SectionCard({
    required this.title,
    required this.icon,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF131B2E),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: const Color(0xFF00D2B8), size: 19),
              const SizedBox(width: 9),
              Text(
                title,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }
}

class _BulletLine extends StatelessWidget {
  final String heading;
  final String body;

  const _BulletLine(this.heading, this.body);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '• $heading',
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 2),
          Padding(
            padding: const EdgeInsets.only(left: 11),
            child: Text(
              body,
              style: const TextStyle(
                fontSize: 12,
                color: Colors.white60,
                height: 1.38,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
