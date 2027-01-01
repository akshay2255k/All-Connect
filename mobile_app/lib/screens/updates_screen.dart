import 'package:flutter/material.dart';

import '../services/update_service.dart';
import '../theme/mobile_glass_theme.dart';

class UpdatesScreen extends StatefulWidget {
  final UpdateService updateService;

  const UpdatesScreen({super.key, required this.updateService});

  @override
  State<UpdatesScreen> createState() => _UpdatesScreenState();
}

class _UpdatesScreenState extends State<UpdatesScreen>
    with WidgetsBindingObserver {
  bool _canInstallPackages = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkInstallPerm();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final st = widget.updateService.stage;
      if (st != UpdateStage.downloaded &&
          st != UpdateStage.downloading &&
          st != UpdateStage.available) {
        widget.updateService.checkForUpdates();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      widget.updateService.clearStaleInstallingState();
      _checkInstallPerm();
    }
  }

  Future<void> _checkInstallPerm() async {
    final ok = await widget.updateService.canInstallPackages();
    if (mounted) {
      setState(() => _canInstallPackages = ok);
    }
  }

  Future<void> _handleInstall() async {
    final (ok, msg) = await widget.updateService.installDownloadedUpdate();
    await _checkInstallPerm();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: ok ? const Color(0xFF0D9488) : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.updateService,
      builder: (context, _) {
        final u = widget.updateService;
        final rel = u.latestRelease;
        final stage = u.stage;
        final isDownloading = stage == UpdateStage.downloading;
        final isChecking = stage == UpdateStage.checking;
        final pct = (u.progress * 100).round();

        final p = MobileGlassPalette.of(context);
        return LiquidGlassScaffold(
          appBar: LiquidGlassAppBar(
            title: 'App Updates',
            actions: [
              IconButton(
                tooltip: 'Check for Updates',
                onPressed: isChecking || isDownloading
                    ? null
                    : () => u.checkForUpdates(),
                icon: Icon(Icons.refresh_rounded, color: p.textPrimary),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
            children: [
              LiquidGlassCard(
                padding: const EdgeInsets.all(16),
                borderRadius: 18,
                borderOverride: u.hasUpdateAvailable
                    ? p.primary.withValues(alpha: 0.5)
                    : p.glassBorder,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: p.primary.withValues(alpha: 0.14),
                          child: Icon(
                            stage == UpdateStage.upToDate
                                ? Icons.verified_rounded
                                : Icons.system_update_rounded,
                            color: p.primary,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                rel != null
                                    ? 'Update ${rel.version} Available'
                                    : 'Current Version: ${UpdateService.currentVersion}',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: p.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                u.statusMessage,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: p.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        _VersionPill(
                          label: 'Installed',
                          value: 'v${UpdateService.currentVersion}',
                          color: p.textPrimary,
                        ),
                        const SizedBox(width: 10),
                        _VersionPill(
                          label: 'Latest',
                          value: rel != null
                              ? 'v${rel.version}'
                              : 'v${UpdateService.currentVersion}',
                          color: rel != null ? p.primary : p.onlineColor,
                        ),
                        if (rel != null && rel.assetSizeBytes > 0) ...[
                          const SizedBox(width: 10),
                          _VersionPill(
                            label: 'Size',
                            value: '${rel.assetSizeMb.toStringAsFixed(1)} MB',
                            color: const Color(0xFF38BDF8),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: isChecking || isDownloading
                            ? null
                            : () => u.checkForUpdates(),
                        icon: isChecking
                            ? SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: p.primary,
                                ),
                              )
                            : const Icon(Icons.sync_rounded, size: 18),
                        label: Text(
                          isChecking
                              ? 'Checking GitHub Releases...'
                              : 'Check for Updates',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (rel != null) ...[
                const SizedBox(height: 16),
                LiquidGlassCard(
                  padding: const EdgeInsets.all(16),
                  borderRadius: 18,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        "What's New",
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: p.primary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        rel.changelog,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: p.textPrimary,
                          height: 1.42,
                        ),
                      ),
                      const SizedBox(height: 16),
                      if (isDownloading) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            value: u.totalBytes > 0 ? u.progress : null,
                            minHeight: 8,
                            backgroundColor: p.glassBorder,
                            color: p.primary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              u.totalBytes > 0
                                  ? '$pct% • ${UpdateService.formatMb(u.downloadedBytes)} / ${UpdateService.formatMb(u.totalBytes)}'
                                  : UpdateService.formatMb(u.downloadedBytes),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: p.textPrimary,
                              ),
                            ),
                            Text(
                              UpdateService.formatSpeed(u.speedBytesPerSec),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: p.primary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: p.danger,
                              side: BorderSide(
                                color: p.danger.withValues(alpha: 0.5),
                              ),
                            ),
                            onPressed: u.cancelDownload,
                            icon: const Icon(Icons.close_rounded, size: 18),
                            label: const Text('Cancel Download'),
                          ),
                        ),
                      ] else if (stage == UpdateStage.downloaded) ...[
                        if (!_canInstallPackages)
                          Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: p.warning.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: p.warning.withValues(alpha: 0.4),
                              ),
                            ),
                            child: Text(
                              'Allow "Install Latest Version" permission when prompted to install this update directly.',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: p.textPrimary,
                              ),
                            ),
                          ),
                        SizedBox(
                          width: double.infinity,
                          height: 48,
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: p.onlineColor,
                              foregroundColor: Colors.white,
                            ),
                            onPressed: u.isInstalling ? null : _handleInstall,
                            icon: u.isInstalling
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.install_mobile_rounded),
                            label: Text(
                              u.isInstalling ? 'Preparing Installer...' : 'Install Update',
                              style: const TextStyle(fontWeight: FontWeight.w800),
                            ),
                          ),
                        ),
                      ] else ...[
                        SizedBox(
                          width: double.infinity,
                          height: 48,
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: p.primary,
                              foregroundColor: Colors.white,
                            ),
                            onPressed: u.downloadUpdate,
                            icon: const Icon(Icons.download_rounded),
                            label: Text(
                              stage == UpdateStage.error
                                  ? 'Retry Download'
                                  : 'Download Update (${rel.assetSizeBytes > 0 ? UpdateService.formatMb(rel.assetSizeBytes) : "APK"})',
                              style: const TextStyle(fontWeight: FontWeight.w800),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final opened = await u.openDownloadInBrowser();
                              if (!opened && context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Could not open browser for download.'),
                                  ),
                                );
                              }
                            },
                            icon: const Icon(Icons.open_in_browser_rounded, size: 18),
                            label: const Text('Download in Browser'),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _VersionPill extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _VersionPill({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: p.glassFill,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(fontSize: 10, color: p.textSecondary),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
