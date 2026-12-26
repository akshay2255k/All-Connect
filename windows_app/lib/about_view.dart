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
      bool isMalayalam = false;
      return StatefulBuilder(
        builder: (ctx, setDlgState) {
          final features = isMalayalam ? _aboutFeaturesMl : _aboutFeaturesEn;
          final privacy = isMalayalam ? _aboutPrivacyMl : _aboutPrivacyEn;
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
                            isMalayalam ? 'All Connect-നെക്കുറിച്ച്' : 'About All Connect',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: cs.onSurface,
                              fontFamilyFallback: const ['Nirmala UI', 'Segoe UI Emoji'],
                            ),
                          ),
                          const Text(
                            'Seamless Encrypted Phone ↔ Windows PC Ecosystem • v1.3.5',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: Color(0xFF00D2B8),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => setDlgState(() => isMalayalam = !isMalayalam),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                        decoration: BoxDecoration(
                          color: cs.primary.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: cs.primary.withValues(alpha: 0.4)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.translate_rounded, size: 13, color: cs.primary),
                            const SizedBox(width: 4),
                            Text(
                              isMalayalam ? 'EN' : 'മ',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                color: cs.primary,
                                fontFamilyFallback: const ['Nirmala UI'],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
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
                    _aboutNumberedNamesSection(
                      cs,
                      isMalayalam
                          ? 'എല്ലാ ഫീച്ചറുകളും (1–${features.length})'
                          : 'All Features Overview (1–${features.length})',
                      features,
                    ),
                    const SizedBox(height: 14),
                    _aboutDetailedFeaturesSection(
                      cs,
                      isMalayalam
                          ? 'വിശദമായ ഫീച്ചർ വിവരണം (1–${features.length})'
                          : 'Detailed Feature Guide (1–${features.length})',
                      features,
                    ),
                    const SizedBox(height: 14),
                    _aboutSection(
                      cs,
                      isMalayalam ? 'സ്വകാര്യതയും സുരക്ഷയും' : 'Privacy & Security',
                      privacy,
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
    },
  );
}

const List<(String, String)> _aboutFeaturesEn = [
  ('Dual-Mode Connectivity (Local Wi-Fi, Mobile Hotspot & Global Cloud Auto-Switch)', 'Automatically connects over fast local Wi-Fi or mobile hotspot when nearby, and switches seamlessly to the encrypted Global Cloud tunnel on 5G/4G.'),
  ('Instant QR Code Pairing & Trusted Device Management', 'Pair your phone and laptop in seconds by scanning a live rotating QR code and manage trusted devices safely.'),
  ('Ultra-Fast File Sharing (LAN Turbo TCP, USB Dual-Channel & Cloud HTTP)', 'Send photos, videos, and large folders at full speed over local Wi-Fi, USB Turbo, or Global Cloud with resume support.'),
  ('Native Windows 11 Share Sheet & Right-Click Send to Phone', 'Share any file, image, or link straight from Windows 11 Share menu or Explorer right-click directly to your phone.'),
  ('Two-Way Auto Clipboard Sync (Text & Images)', 'Copy text or images on one device and paste immediately on the other without manual steps.'),
  ('Instant Phone Screenshot to Laptop Clipboard Sync', 'Take a screenshot on your phone and it lands directly in your Windows clipboard ready to paste.'),
  ('Smart Notification Mirroring, Malayalam/Hindi/Emoji Rendering & App/OTP Logos', 'See phone notifications on your PC with crisp Malayalam, Hindi, and emoji rendering, real app/OTP logos, and instant UTF-8 sync.'),
  ('Two-Way Notification Dismiss Sync, Direct Reply & Auto-OTP Copy', 'Reply directly from the popup, auto-copy OTP codes, and dismiss notifications in sync across phone and laptop.'),
  ('Laptop/Earphone Phone Call Audio & Mic Routing, Contacts & Call History', 'Answer or switch calls to your laptop speakers/earphones and mic cleanly with automatic phone restoration when transferred back.'),
  ('Messages (SMS Inbox, Emoji Picker, Group Chat & MMS Preview/Send)', 'Read and reply to SMS and group MMS threads from Windows with an emoji picker and image/GIF previews.'),
  ('Phone Screen Mirroring, Quick Audio Route & Remote Touch Control (Phone → PC)', 'View and interact with your phone screen from your laptop with a quick Audio Route button, mouse clicks, swipes, scroll, and keyboard.'),
  ('Multi-App Streaming (Virtual Display & Standalone Pop-Out Windows)', 'Open phone apps in standalone movable PC windows using Virtual Display (ADB) or automatic zero-setup Pop-Out mode.'),
  ('PC Screen Mirroring & Remote Control (PC → Phone)', 'View and control your Windows desktop directly from your phone screen anywhere.'),
  ('Universal Control — Laptop Keyboard & Mouse on Phone (Ctrl + Alt + P)', 'Slide your laptop mouse and type with your PC keyboard directly on your phone.'),
  ('Wireless Trackpad & Remote Keyboard (Phone → PC)', 'Use your phone as a smooth wireless trackpad and keyboard for your Windows PC.'),
  ('Phone App Launcher from Laptop', 'Browse installed phone apps, pin favorites at the top, and launch them with one click.'),
  ('Two-Way Wireless Storage Explorer (Phone ↔ PC)', 'Browse, preview, upload, and download files between phone and PC storage wirelessly.'),
  ('Phone Virtual Webcam (Phone Camera → Windows Apps)', 'Use your phone camera as a high-quality Windows Virtual Webcam in Camera, Zoom, Meet, and WhatsApp.'),
  ('Quick Document Scanner, Snap Photo & OCR (Ctrl + Alt + C)', 'Trigger phone document scan, snap photo, or OCR text extraction directly from your laptop.'),
  ('VLC 4K Cinema Mode (Lossless Streaming & Subtitles)', 'Stream 4K/HDR movies playing in VLC directly to your phone with original audio and subtitles.'),
  ('Presentation Remote & Gyroscope Air-Laser Pointer', 'Control slides with volume keys and point on screen using a gyroscope air-laser or touch pointer.'),
  ('Macro Deck (Custom Shortcuts & PC Commands)', 'Run custom PC shortcuts, media keys, and quick automation buttons from your phone.'),
  ('Two-Way Media & Volume Control', 'Control phone Now Playing media, media/ring volume sliders, mute, and ringer mode from Windows.'),
  ('Clickable Laptop Wi-Fi, Bluetooth & Hotspot Toggles', 'Toggle phone Wi-Fi, Bluetooth, or turn off active Hotspot directly from Windows.'),
  ('Power Control, Screen Lock & Remote Biometric / Cold-Boot Unlock', 'Lock, sleep, or restart your PC, and unlock Windows Lock or Cold-Boot Login screen with your phone fingerprint.'),
  ('Proximity Auto-Lock (Phone-as-Key)', 'Automatically lock your Windows PC when you walk away with your phone.'),
  ('Two-Way Link Handoff (Phone ↔ PC)', 'Send links and active webpages instantly between phone and laptop browsers.'),
  ('Desktop Companion Mini Side Panel (Ctrl + Alt + A) with Live ON/OFF State', 'Open a sleek right-edge quick drawer for toggles, notifications, replies, and drag-and-drop file send with a live Panel ON/OFF indicator.'),
  ('Smart Phone & Laptop Utilities (Find My Phone, DND, Battery Alerts, Live Telemetry, Wallpaper Sync)', 'Ring your phone at max volume, toggle DND, monitor battery alerts, and view live phone status and wallpaper.'),
  ('Additional Features Store (On-Demand Cloud Packs, Zero Bloat)', 'Download optional feature packs separately from the cloud only when you want them.'),
  ('AI Clarity Ultra Pro Volume Booster (900% PC / 500% Phone + OEM Audio Protection)', 'Boost laptop audio up to 900% and phone audio up to 500% with AI Clarity Ultra Pro and automatic Acer TrueHarmony™ / OEM audio restore when OFF.'),
  ('True Multi-App Virtual Display (v1.0.0 Cloud Pack)', 'Run multiple Android apps simultaneously in separate 60 FPS Windows desktop windows via ADB / Wireless Debugging with automatic Pop-Out fallback.'),
  ('Offline Bluetooth Instant Hotspot, Animated Blue Wi-Fi & Live Dual-SIM Signal', 'Trigger phone hotspot over Bluetooth when offline, toggle animated blue Wi-Fi, use the icon-only Companion Panel pill, and view live Dual-SIM signal bars.'),
  ('Universal Control (Ctrl + Alt + P) with Precision Touchpad + Mouse', 'Control your phone seamlessly using your laptop Precision Touchpad and mouse with zero-stuck modifier handling.'),
  ('Adaptive AI v2 Zero-Lag Auto-Optimizer & Overhauled Setup Guide', 'Automatically tunes PC and phone streams to your hardware/GPU/RAM/thermal profile, paired with minimal micro-animations and an overhauled Setup Guide.'),
];

const List<(String, String)> _aboutFeaturesMl = [
  ('ഡ്യുവൽ-മോഡ് കണക്റ്റിവിറ്റി (ലോക്കൽ Wi-Fi, മൊബൈൽ ഹോട്ട്‌സ്‌പോട്ട് & ഗ്ലോബൽ ക്ലൗഡ് ഓട്ടോ-സ്വിച്ച്)', 'അടുത്തുള്ളപ്പോൾ വേഗതയേറിയ ലോക്കൽ Wi-Fi അല്ലെങ്കിൽ ഹോട്ട്‌സ്‌പോട്ടിലും, പുറത്തുപോകുമ്പോൾ സുരക്ഷിതമായ 5G/4G ക്ലൗഡ് ടണലിലേക്കും തനിയെ മാറുന്നു.'),
  ('തത്സമയ QR കോഡ് പെയറിംഗും വിശ്വസനീയ ഉപകരണ നിയന്ത്രണവും', 'ലൈവ് QR കോഡ് സ്കാൻ ചെയ്ത് നിമിഷങ്ങൾക്കുള്ളിൽ ഫോണും ലാപ്‌ടോപ്പും സുരക്ഷിതമായി ബന്ധിപ്പിക്കാം.'),
  ('അതിവേഗ ഫയൽ ഷെയറിംഗ് (LAN Turbo TCP, USB Dual-Channel & Cloud HTTP)', 'ഫോട്ടോകളും വീഡിയോകളും വലിയ ഫയലുകളും Wi-Fi, USB Turbo, അല്ലെങ്കിൽ ക്ലൗഡ് വഴി അതിവേഗം അയയ്ക്കാം.'),
  ('Windows 11 ഷെയർ ഷീറ്റും റൈറ്റ്-ക്ലിക്ക് Send to Phone-ഉം', 'Windows 11 Share മെനുവിലോ Explorer-ലോ നിന്ന് ഫയലുകളും ലിങ്കുകളും നേരിട്ട് ഫോണിലേക്ക് അയയ്ക്കാം.'),
  ('ടു-വേ ഓട്ടോ ക്ലിപ്പ്‌ബോർഡ് സിങ്ക് (ടെക്സ്റ്റും ചിത്രങ്ങളും)', 'ഒരു ഉപകരണത്തിൽ കോപ്പി ചെയ്യുന്ന ടെക്സ്റ്റും ചിത്രങ്ങളും ഉടൻ മറ്റേ ഉപകരണത്തിൽ പേസ്റ്റ് ചെയ്യാം.'),
  ('ഫോൺ സ്ക്രീൻഷോട്ട് ഉടൻ ലാപ്‌ടോപ്പ് ക്ലിപ്പ്‌ബോർഡിലേക്ക്', 'ഫോണിൽ എടുക്കുന്ന സ്ക്രീൻഷോട്ടുകൾ തത്സമയം ലാപ്‌ടോപ്പ് ക്ലിപ്പ്‌ബോർഡിൽ എത്തുന്നു.'),
  ('സ്മാർട്ട് നോട്ടിഫിക്കേഷൻ മിററിംഗ്, മലയാളം/ഹിന്ദി/ഇമോജി റെൻഡറിംഗ് & ആപ്പ്/OTP ലോഗോകൾ', 'മലയാളം, ഹിന്ദി, ഇമോജി എന്നിവ വ്യക്തതയോടെയും യഥാർത്ഥ ആപ്പ്/OTP ലോഗോകളോടെയും ലാപ്‌ടോപ്പിൽ കാണാം.'),
  ('ടു-വേ നോട്ടിഫിക്കേഷൻ ഡിസ്മിസ് സിങ്ക്, ഡയറക്ട് റിപ്ലൈ & ഓട്ടോ-OTP കോപ്പി', 'പോപ്പ്അപ്പിൽ നിന്ന് നേരിട്ട് മറുപടി നൽകാം, OTP തനിയെ കോപ്പി ചെയ്യാം, രണ്ടു ഉപകരണങ്ങളിലും ഒരുമിച്ച് ക്ലിയർ ചെയ്യാം.'),
  ('ലാപ്‌ടോപ്പ്/ഇയർഫോൺ കോൾ ഓഡിയോ & മൈക്ക് റൂട്ടിംഗ്, കോൺടാക്റ്റുകൾ & കോൾ ഹിസ്റ്ററി', 'ലാപ്‌ടോപ്പ് സ്പീക്കറിലോ ഇയർഫോണിലോ മൈക്കിലോ കോളുകൾ സംസാരിക്കാനും ഫോണിലേക്ക് തിരികെ മാറ്റാനും സാധിക്കും.'),
  ('മെസ്സേജുകൾ (SMS ഇൻബോക്സ്, ഇമോജി പിക്കർ, ഗ്രൂപ്പ് ചാറ്റ് & MMS പ്രിവ്യൂ/സെൻഡ്)', 'ഇമോജി പിക്കറും ചിത്ര/GIF പ്രിവ്യൂവും സഹിതം Windows-ൽ നിന്ന് SMS, MMS സന്ദേശങ്ങൾ വായിക്കാനും അയയ്ക്കാനും കഴിയും.'),
  ('ഫോൺ സ്ക്രീൻ മിററിംഗ്, ക്വിക്ക് ഓഡിയോ റൂട്ട് & റിമോട്ട് ടച്ച് കൺട്രോൾ (Phone → PC)', 'ക്വിക്ക് ഓഡിയോ റൂട്ട് ബട്ടൺ, ലാപ്‌ടോപ്പ് മൗസ്, കീബോർഡ് എന്നിവ ഉപയോഗിച്ച് ഫോൺ സ്ക്രീൻ തത്സമയം നിയന്ത്രിക്കാം.'),
  ('മൾട്ടി-ആപ്പ് സ്ട്രീമിംഗ് (വെർച്വൽ ഡിസ്‌പ്ലേ & പോപ്പ്-ഔട്ട് വിൻഡോകൾ)', 'ഫോൺ ആപ്പുകൾ വെർച്വൽ ഡിസ്‌പ്ലേ വഴിയോ ഓട്ടോമാറ്റിക് പോപ്പ്-ഔട്ട് വിൻഡോയിലോ പ്രത്യേകം തുറക്കാം.'),
  ('PC സ്ക്രീൻ മിററിംഗും റിമോട്ട് കൺട്രോളും (PC → Phone)', 'ഫോണിൽ നിന്ന് നിങ്ങളുടെ Windows ഡെസ്ക്ടോപ്പ് എവിടെ നിന്നും കാണാനും നിയന്ത്രിക്കാനും സാധിക്കും.'),
  ('യൂണിവേഴ്സൽ കൺട്രോൾ — ലാപ്‌ടോപ്പ് കീബോർഡും മൗസും ഫോണിൽ (Ctrl + Alt + P)', 'ലാപ്‌ടോപ്പ് മൗസും കീബോർഡും നേരിട്ട് ഫോണിൽ ഉപയോഗിക്കാം.'),
  ('വയർലെസ് ട്രാക്ക്പാഡും റിമോട്ട് കീബോർഡും (Phone → PC)', 'ഫോണിനെ ലാപ്‌ടോപ്പിനുള്ള വയർലെസ് ട്രാക്ക്പാഡും കീബോർഡുമാക്കി മാറ്റാം.'),
  ('ലാപ്‌ടോപ്പിൽ നിന്ന് ഫോൺ ആപ്പ് ലോഞ്ചർ', 'ഇഷ്ടമുള്ള ഫോൺ ആപ്പുകൾ പിൻ ചെയ്ത് ലാപ്‌ടോപ്പിൽ നിന്ന് ഒറ്റ ക്ലിക്കിൽ തുറക്കാം.'),
  ('ടു-വേ വയർലെസ് സ്റ്റോറേജ് എക്സ്പ്ലോറർ (Phone ↔ PC)', 'ഫോണിലെയും PC-യിലെയും ഫയലുകൾ വയർലെസ്സായി ബ്രൗസ് ചെയ്യാനും കൈമാറാനും സാധിക്കും.'),
  ('ഫോൺ വെർച്വൽ വെബ്ക്യാം (Phone Camera → Windows Apps)', 'Zoom, Meet, Camera ആപ്പുകളിൽ ഫോൺ ക്യാമറയെ HD വെബ്ക്യാമായി ഉപയോഗിക്കാം.'),
  ('ക്വിക്ക് ഡോക്യുമെന്റ് സ്കാനർ, സ്നാപ്പ് ഫോട്ടോ & OCR (Ctrl + Alt + C)', 'ലാപ്‌ടോപ്പിൽ നിന്ന് ഫോൺ ഡോക്യുമെന്റ് സ്കാനും ഫോട്ടോയും ടെക്സ്റ്റ് OCR-ഉം തുറക്കാം.'),
  ('VLC 4K സിനിമ മോഡ് (ലോസ്‌ലെസ് സ്ട്രീമിംഗ് & സബ്‌ടൈറ്റിലുകൾ)', 'VLC-യിൽ ഓടുന്ന 4K/HDR സിനിമകൾ യഥാർത്ഥ ശബ്ദത്തോടും സബ്‌ടൈറ്റിലുകളോടും കൂടി ഫോണിൽ കാണാം.'),
  ('പ്രസന്റേഷൻ റിമോട്ടും ഗൈറോസ്കോപ്പ് എയർ-ലേസർ പോയിന്ററും', 'സ്ലൈഡുകൾ നിയന്ത്രിക്കാനും ഫോൺ ചലിപ്പിച്ച് സ്ക്രീനിൽ ലേസർ പോയിന്റർ തെളിക്കാനും സാധിക്കും.'),
  ('മാക്രോ ഡെക്ക് (കസ്റ്റം ഷോർട്ട്‌കട്ടുകളും PC കമാൻഡുകളും)', 'ഫോണിൽ നിന്ന് കസ്റ്റം PC ഷോർട്ട്‌കട്ടുകളും മീഡിയ കമാൻഡുകളും പ്രവർത്തിപ്പിക്കാം.'),
  ('ടു-വേ മീഡിയ & വോളിയം കൺട്രോൾ', 'ലാപ്‌ടോപ്പിൽ നിന്ന് ഫോൺ മീഡിയ പ്ലേബാക്ക്, വോളിയം സ്ലൈഡറുകൾ, മ്യൂട്ട്, റിംഗർ മോഡ് എന്നിവ നിയന്ത്രിക്കാം.'),
  ('ക്ലിക്കബിൾ Wi-Fi, ബ്ലൂടൂത്ത് & ഹോട്ട്‌സ്‌പോട്ട് ടോഗിളുകൾ', 'Windows-ൽ നിന്ന് ഫോൺ Wi-Fi, ബ്ലൂടൂത്ത് മാറ്റാനും ഓണായ ഹോട്ട്‌സ്‌പോട്ട് ഓഫ് ചെയ്യാനും സാധിക്കും.'),
  ('പവർ കൺട്രോൾ, സ്ക്രീൻ ലോക്ക് & റിമോട്ട് ബയോമെട്രിക് / കോൾഡ്-ബൂട്ട് അൺലോക്ക്', 'PC ലോക്ക് ചെയ്യാനും ഫോൺ ഫിംഗർപ്രിന്റ് ഉപയോഗിച്ച് Lock/Boot സ്ക്രീനിൽ അൺലോക്ക് ചെയ്യാനും കഴിയും.'),
  ('പ്രോക്സിമിറ്റി ഓട്ടോ-ലോക്ക് (Phone-as-Key)', 'ഫോണുമായി ലാപ്‌ടോപ്പിൽ നിന്ന് അകന്നുപോകുമ്പോൾ PC തനിയെ ലോക്ക് ആകുന്നു.'),
  ('ടു-വേ ലിങ്ക് ഹാൻഡ്‌ഓഫ് (Phone ↔ PC)', 'വെബ് ലിങ്കുകൾ ഫോണിൽ നിന്നും ലാപ്‌ടോപ്പിലേക്കും തിരിച്ചും തത്സമയം തുറക്കാം.'),
  ('ഡെസ്ക്ടോപ്പ് കമ്പാനിയൻ മിനി സൈഡ് പാനൽ (Ctrl + Alt + A) — ലൈവ് ON/OFF സ്റ്റാറ്റസ്', 'വലതുവശത്ത് തുറക്കുന്ന ഗ്ലാസ് പാനലിൽ ടോഗിളുകൾ, നോട്ടിഫിക്കേഷനുകൾ, ഡ്രാഗ്-ഡ്രോപ്പ് ഫയൽ സെൻഡ് എന്നിവയും Panel ON/OFF സൂചനയും ലഭ്യമാണ്.'),
  ('സ്മാർട്ട് ഫോൺ & ലാപ്‌ടോപ്പ് യൂട്ടിലിറ്റികൾ (Find My Phone, DND, ബാറ്ററി അലേർട്ട്, വാൾപേപ്പർ സിങ്ക്)', 'ഫോൺ റിംഗ് ചെയ്യിക്കാനും DND മാറ്റാനും ബാറ്ററി അലേർട്ടുകളും ലൈവ് സ്റ്റാറ്റസും കാണാനും സാധിക്കും.'),
  ('അഡീഷണൽ ഫീച്ചേഴ്സ് സ്റ്റോർ (ഓൺ-ഡിമാൻഡ് ക്ലൗഡ് പാക്കുകൾ)', 'ആവശ്യമുള്ളപ്പോൾ മാത്രം ക്ലൗഡിൽ നിന്ന് അധിക ഫീച്ചർ പാക്കുകൾ ഡൗൺലോഡ് ചെയ്യാം.'),
  ('AI ക്ലാരിറ്റി അൾട്രാ പ്രോ വോളിയം ബൂസ്റ്റർ (900% PC / 500% ഫോൺ + OEM ഓഡിയോ സംരക്ഷണം)', 'AI ക്ലാരിറ്റി അൾട്രാ പ്രോയോടെ ലാപ്‌ടോപ്പ് 900%-ഉം ഫോൺ 500%-ഉം വരെ ശബ്ദം കൂട്ടാം; OFF ചെയ്യുമ്പോൾ TrueHarmony / OEM ഓഡിയോ പൂർണ്ണമായി തിരികെ ലഭിക്കും.'),
  ('ട്രൂ മൾട്ടി-ആപ്പ് വെർച്വൽ ഡിസ്‌പ്ലേ (v1.0.0 ക്ലൗഡ് പാക്ക്)', 'ADB / വയർലെസ് ഡീബഗ്ഗിംഗ് വഴി ഒന്നിലധികം ആൻഡ്രോയിഡ് ആപ്പുകൾ ഒരേസമയം 60 FPS Windows വിൻഡോകളിൽ ഓട്ടോ പോപ്പ്-ഔട്ട് ഫാൾബാക്കോടെ പ്രവർത്തിപ്പിക്കാം.'),
  ('ഓഫ്‌ലൈൻ ബ്ലൂടൂത്ത് ഇൻസ്റ്റന്റ് ഹോട്ട്‌സ്‌പോട്ട്, ബ്ലൂ Wi-Fi ടോഗിൾ & ഡ്യുവൽ-സിം സിഗ്നൽ', 'ഇന്റർനെറ്റ് ഇല്ലാതെയും ബ്ലൂടൂത്ത് വഴി ഫോൺ ഹോട്ട്‌സ്‌പോട്ട് ഓണാക്കാം, ആനിമേറ്റഡ് ബ്ലൂ Wi-Fi ടോഗിൾ, ഐക്കൺ-ഒൺലി പാനൽ പിൽ, ഡ്യുവൽ-സിം സിഗ്നൽ എന്നിവയും ഉപയോഗിക്കാം.'),
  ('യൂണിവേഴ്സൽ കൺട്രോൾ (Ctrl + Alt + P) — പ്രിസിഷൻ ടച്ച്പാഡ് & മൗസ്', 'ലാപ്‌ടോപ്പ് പ്രിസിഷൻ ടച്ച്പാഡും മൗസും ഉപയോഗിച്ച് ഫോൺ സുഗമമായി നിയന്ത്രിക്കാം.'),
  ('അഡാപ്റ്റീവ് AI v2 സീറോ-ലാഗ് ഓട്ടോ-ഓപ്റ്റിമൈസറും പുതിയ സെറ്റപ്പ് ഗൈഡും', 'നിങ്ങളുടെ PC/ഫോൺ ഹാർഡ്‌വെയറിന് അനുസരിച്ച് തത്സമയം വേഗത ക്രമീകരിക്കുകയും പ്രോ മൈക്രോ-ആനിമേഷനുകളും പുതിയ സെറ്റപ്പ് ഗൈഡും നൽകുകയും ചെയ്യുന്നു.'),
];

const List<(String, String)> _aboutPrivacyEn = [
  ('No Account or Third-Party Cloud Storage', 'No sign-in or email is needed. Your files, photos, messages, and clipboard travel directly between your own paired devices.'),
  ('Private End-to-End Encryption', 'Everything sent between your phone and laptop is encrypted using unique keys created during your QR code pairing.'),
  ('Explicit Approval & Full Control', 'Sensitive actions like camera and screen casting require your Allow/Reject tap on the phone, and every feature has its own ON/OFF switch.'),
  ('Verified Updates & Clean Removal', 'App updates and optional packs are verified before installation, and Unpair or Uninstall cleanly removes stored keys and pack files.'),
];

const List<(String, String)> _aboutPrivacyMl = [
  ('അക്കൗണ്ടോ തേർഡ്-പാർട്ടി സ്റ്റോറേജോ ഇല്ല', 'ലോഗിൻ ആവശ്യമില്ല. നിങ്ങളുടെ ഫയലുകളും സന്ദേശങ്ങളും ക്ലിപ്പ്‌ബോർഡും സ്വന്തം ഉപകരണങ്ങൾക്കിടയിൽ മാത്രമാണ് കൈമാറുന്നത്.'),
  ('സ്വകാര്യ എൻഡ്-ടു-എൻഡ് എൻക്രിപ്ഷൻ', 'QR പെയറിംഗിൽ നിർമ്മിക്കുന്ന പ്രത്യേക കീകൾ ഉപയോഗിച്ച് ഫോണും ലാപ്‌ടോപ്പും തമ്മിലുള്ള എല്ലാ വിവരങ്ങളും എൻക്രിപ്റ്റ് ചെയ്യുന്നു.'),
  ('വ്യക്തമായ അനുമതിയും പൂർണ്ണ നിയന്ത്രണവും', 'ക്യാമറ, സ്ക്രീൻ കാസ്റ്റ് എന്നിവ ഫോണിൽ Allow നൽകിയാൽ മാത്രമേ പ്രവർത്തിക്കൂ; എല്ലാ ഫീച്ചറുകൾക്കും പ്രത്യേകം ON/OFF സ്വിച്ചുണ്ട്.'),
  ('സുരക്ഷിത അപ്‌ഡേറ്റുകളും ക്ലീൻ അൺഇൻസ്റ്റാളും', 'അപ്‌ഡേറ്റുകളും പാക്കുകളും പരിശോധിച്ച ശേഷമേ ഇൻസ്റ്റാൾ ചെയ്യൂ; Unpair അല്ലെങ്കിൽ Uninstall ചെയ്യുമ്പോൾ കീകൾ നീക്കം ചെയ്യപ്പെടും.'),
];

Widget _aboutNumberedNamesSection(
  ColorScheme cs,
  String title,
  List<(String, String)> items,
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
            fontFamilyFallback: const ['Nirmala UI', 'Segoe UI Emoji'],
          ),
        ),
        const SizedBox(height: 10),
        for (int i = 0; i < items.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              '${i + 1}. ${items[i].$1}',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
                height: 1.35,
                fontFamilyFallback: const ['Nirmala UI', 'Segoe UI Emoji'],
              ),
            ),
          ),
      ],
    ),
  );
}

Widget _aboutDetailedFeaturesSection(
  ColorScheme cs,
  String title,
  List<(String, String)> items,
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
            fontFamilyFallback: const ['Nirmala UI', 'Segoe UI Emoji'],
          ),
        ),
        const SizedBox(height: 10),
        for (int i = 0; i < items.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${i + 1}. ${items[i].$1}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                    fontFamilyFallback: const ['Nirmala UI', 'Segoe UI Emoji'],
                  ),
                ),
                const SizedBox(height: 2),
                Padding(
                  padding: const EdgeInsets.only(left: 14),
                  child: Text(
                    items[i].$2,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: cs.onSurfaceVariant,
                      height: 1.38,
                      fontFamilyFallback: const ['Nirmala UI', 'Segoe UI Emoji'],
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    ),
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
            fontFamilyFallback: const ['Nirmala UI', 'Segoe UI Emoji'],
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
                    fontFamilyFallback: const ['Nirmala UI', 'Segoe UI Emoji'],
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
                      fontFamilyFallback: const ['Nirmala UI', 'Segoe UI Emoji'],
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
