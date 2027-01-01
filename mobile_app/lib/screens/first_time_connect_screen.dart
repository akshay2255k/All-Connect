import 'package:flutter/material.dart';

import '../services/connection_service.dart';
import '../theme/mobile_glass_theme.dart';
import 'background_permissions_screen.dart';
import 'settings_screen.dart';

class FirstTimeConnectScreen extends StatelessWidget {
  final ConnectionService connection;
  final VoidCallback onScanQr;

  const FirstTimeConnectScreen({
    super.key,
    required this.connection,
    required this.onScanQr,
  });

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return ListenableBuilder(
      listenable: connection,
      builder: (context, _) {
        final isConnecting = connection.status == ConnectionStatus.connecting;
        return LiquidGlassScaffold(
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 32),
        children: [
          // 1. Clean Top Header & Logo
          Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.asset(
                  'assets/logo.png',
                  width: 40,
                  height: 40,
                  fit: BoxFit.contain,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'All Connect',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: p.textPrimary,
                      ),
                    ),
                    Text(
                      'Connect your Android phone seamlessly with Windows 11',
                      style: TextStyle(
                        fontSize: 12,
                        color: p.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Settings & About',
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => SettingsScreen(connection: connection),
                    ),
                  );
                },
                icon: Icon(Icons.settings_rounded, color: p.textPrimary),
              ),
            ],
          ),
          const SizedBox(height: 24),

          // 2. Prominent Primary Scan QR Code Card
          LiquidGlassCard(
            padding: const EdgeInsets.all(22),
            borderRadius: 24,
            strong: true,
            borderOverride: p.primary.withValues(alpha: 0.55),
            child: Column(
              children: [
                Container(
                  width: 68,
                  height: 68,
                  decoration: BoxDecoration(
                    color: p.primary.withValues(alpha: 0.16),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: p.primary.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Icon(
                    Icons.qr_code_scanner_rounded,
                    size: 34,
                    color: p.primary,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Pair with Your Windows PC',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Point your camera at the Live 60s QR code shown in the All Connect Windows app.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: p.textSecondary,
                    height: 1.4,
                  ),
                ),
                if (isConnecting || connection.statusMessage.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: (isConnecting ? p.primary : p.glassFill)
                          .withValues(alpha: isConnecting ? 0.14 : 0.7),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: isConnecting
                            ? p.primary.withValues(alpha: 0.45)
                            : p.glassBorder,
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (isConnecting) ...[
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: p.primary,
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        Flexible(
                          child: Text(
                            connection.statusMessage.isNotEmpty
                                ? connection.statusMessage
                                : 'Connecting to laptop...',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: isConnecting ? p.primary : p.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: AnimatedLiquidButton(
                    onTap: isConnecting ? null : onScanQr,
                    borderRadius: 16,
                    tintOverride: p.primary,
                    borderOverride: p.primary,
                    padding: const EdgeInsets.symmetric(vertical: 15),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          isConnecting
                              ? Icons.hourglass_top_rounded
                              : Icons.qr_code_scanner_rounded,
                          size: 22,
                          color: Colors.white,
                        ),
                        const SizedBox(width: 10),
                        Text(
                          isConnecting ? 'Pairing...' : 'Scan QR Code',
                          style: const TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),

          // 3. How to Connect & Quick Guide
          Text(
            'HOW TO CONNECT & QUICK GUIDE',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.1,
              color: p.textSecondary,
            ),
          ),
          const SizedBox(height: 10),
          LiquidGlassCard(
            padding: const EdgeInsets.all(16),
            borderRadius: 20,
            child: Column(
              children: [
                const _GuideStepCard(
                  step: '1',
                  title: 'Open All Connect on Windows',
                  body: 'Launch All Connect on your Windows 11 laptop and make sure both devices are on the same Wi-Fi or Hotspot.',
                ),
                Divider(height: 18, color: p.glassBorder.withValues(alpha: 0.35)),
                const _GuideStepCard(
                  step: '2',
                  title: 'Reach the Live QR Screen',
                  body: 'Walk through the setup slides on Windows until the 60-second Live QR code appears.',
                ),
                Divider(height: 18, color: p.glassBorder.withValues(alpha: 0.35)),
                const _GuideStepCard(
                  step: '3',
                  title: 'Scan QR Code Here',
                  body: 'Tap Scan QR Code above. End-to-end AES-256 encryption keys are exchanged automatically.',
                ),
                Divider(height: 18, color: p.glassBorder.withValues(alpha: 0.35)),
                _GuideStepCard(
                  step: '4',
                  title: 'Grant Permissions When Ready',
                  body: 'Enable Notifications, Phone Calls, Battery Unrestricted & Storage for seamless background sync.',
                  trailing: TextButton.icon(
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => BackgroundSyncPermissionsScreen(
                            connection: connection,
                          ),
                        ),
                      );
                    },
                    icon: const Icon(Icons.checklist_rtl_rounded, size: 16),
                    label: const Text('Background Sync & Permissions'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          LiquidGlassCard(
            padding: const EdgeInsets.all(16),
            borderRadius: 20,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'What You Can Do Once Connected',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: p.primary,
                  ),
                ),
                const SizedBox(height: 10),
                const _CapabilityRow(Icons.fingerprint_rounded, 'Unlock PC at Boot & Lock Screen via Fingerprint'),
                const _CapabilityRow(Icons.bolt_rounded, 'Turbo LAN & USB File Transfer + Clipboard Sync'),
                const _CapabilityRow(Icons.call_rounded, 'Answer Calls on PC with Bluetooth Headset Routing'),
                const _CapabilityRow(Icons.movie_filter_rounded, 'VLC 4K Cinema Stream & Phone Webcam'),
                const _CapabilityRow(Icons.cloud_done_rounded, 'Encrypted Global Cloud Access on 5G'),
              ],
            ),
          ),
        ],
      ),
    );
      },
    );
  }
}

class _GuideStepCard extends StatelessWidget {
  final String step;
  final String title;
  final String body;
  final Widget? trailing;

  const _GuideStepCard({
    required this.step,
    required this.title,
    required this.body,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CircleAvatar(
          radius: 13,
          backgroundColor: p.primary.withValues(alpha: 0.16),
          child: Text(
            step,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: p.primary,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: p.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                body,
                style: TextStyle(
                  fontSize: 12,
                  color: p.textSecondary,
                  height: 1.38,
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(height: 4),
                trailing!,
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _CapabilityRow extends StatelessWidget {
  final IconData icon;
  final String text;

  const _CapabilityRow(this.icon, this.text);

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        children: [
          Icon(icon, size: 16, color: p.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12.5, color: p.textPrimary),
            ),
          ),
        ],
      ),
    );
  }
}
