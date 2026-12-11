import 'package:flutter/material.dart';

import '../services/update_service.dart';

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
      widget.updateService.checkForUpdates();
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

        return Scaffold(
          appBar: AppBar(
            backgroundColor: const Color(0xFF0B101B),
            elevation: 0,
            title: const Text(
              'App Updates',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
            ),
            actions: [
              IconButton(
                tooltip: 'Check for Updates',
                onPressed: isChecking || isDownloading
                    ? null
                    : () => u.checkForUpdates(),
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFF131B2E),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: u.hasUpdateAvailable
                        ? const Color(0xFF00D2B8).withValues(alpha: 0.45)
                        : Colors.white.withValues(alpha: 0.08),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: const Color(0xFF00D2B8)
                              .withValues(alpha: 0.14),
                          child: Icon(
                            stage == UpdateStage.upToDate
                                ? Icons.verified_rounded
                                : Icons.system_update_rounded,
                            color: const Color(0xFF00D2B8),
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
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                u.statusMessage,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Colors.white60,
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
                          color: Colors.white70,
                        ),
                        const SizedBox(width: 10),
                        _VersionPill(
                          label: 'Latest',
                          value: rel != null
                              ? 'v${rel.version}'
                              : 'v${UpdateService.currentVersion}',
                          color: rel != null
                              ? const Color(0xFF00D2B8)
                              : const Color(0xFF22C55E),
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
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Color(0xFF00D2B8),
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
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: const Color(0xFF131B2E),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.07),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        "What's New",
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF00D2B8),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        rel.changelog,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: Colors.white70,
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
                            backgroundColor: Colors.white12,
                            color: const Color(0xFF00D2B8),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              '$pct% • ${UpdateService.formatMb(u.downloadedBytes)} / ${UpdateService.formatMb(u.totalBytes)}',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                            Text(
                              UpdateService.formatSpeed(u.speedBytesPerSec),
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF00D2B8),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.redAccent,
                              side: BorderSide(
                                color: Colors.redAccent.withValues(alpha: 0.5),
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
                              color: const Color(0xFFF59E0B)
                                  .withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: const Color(0xFFF59E0B)
                                    .withValues(alpha: 0.4),
                              ),
                            ),
                            child: const Text(
                              'Allow "Install unknown apps" permission when prompted to install this update directly.',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Colors.white70,
                              ),
                            ),
                          ),
                        SizedBox(
                          width: double.infinity,
                          height: 48,
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF22C55E),
                              foregroundColor: const Color(0xFF061311),
                            ),
                            onPressed: _handleInstall,
                            icon: const Icon(Icons.install_mobile_rounded),
                            label: const Text(
                              'Install Update',
                              style: TextStyle(fontWeight: FontWeight.w800),
                            ),
                          ),
                        ),
                      ] else ...[
                        SizedBox(
                          width: double.infinity,
                          height: 48,
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF00D2B8),
                              foregroundColor: const Color(0xFF0B101B),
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
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 10, color: Colors.white54),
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
