import 'package:flutter/material.dart';

import '../services/connection_service.dart';

class FileTransferScreen extends StatefulWidget {
  final ConnectionService connection;

  const FileTransferScreen({super.key, required this.connection});

  @override
  State<FileTransferScreen> createState() => _FileTransferScreenState();
}

class _FileTransferScreenState extends State<FileTransferScreen> {
  late final TextEditingController _globalUrlController;
  final FocusNode _globalUrlFocus = FocusNode();
  String _lastSyncedUrl = '';

  @override
  void initState() {
    super.initState();
    _lastSyncedUrl = widget.connection.globalWsUrl;
    _globalUrlController = TextEditingController(text: _lastSyncedUrl);
  }

  @override
  void dispose() {
    _globalUrlController.dispose();
    _globalUrlFocus.dispose();
    super.dispose();
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    double val = bytes.toDouble();
    int idx = 0;
    while (val >= 1024.0 && idx < units.length - 1) {
      val /= 1024.0;
      idx++;
    }
    return idx == 0
        ? '${val.toInt()} B'
        : '${val.toStringAsFixed(2)} ${units[idx]}';
  }

  String _formatDuration(int totalSec) {
    final safe = totalSec < 0 ? 0 : totalSec;
    final hrs = safe ~/ 3600;
    final mins = (safe % 3600) ~/ 60;
    final secs = safe % 60;
    final mm = mins.toString().padLeft(2, '0');
    final ss = secs.toString().padLeft(2, '0');
    if (hrs > 0) {
      return '$hrs:$mm:$ss';
    }
    return '$mm:$ss';
  }

  Future<void> _saveGlobalUrl() async {
    final url = _globalUrlController.text.trim();
    _globalUrlFocus.unfocus();
    await widget.connection.setGlobalWsUrl(url);
    _lastSyncedUrl = widget.connection.globalWsUrl;
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          url.isEmpty
              ? 'Global Cloud URL cleared'
              : 'Global Cloud URL saved & synced!',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.connection,
      builder: (context, _) {
        final transfer = widget.connection.transferState;
        final pc = widget.connection.pairedPc;
        final isActive = transfer.active;
        final isReceiving = transfer.direction == 'receive';
        final currentGlobalUrl = widget.connection.globalWsUrl;

        if (!_globalUrlFocus.hasFocus && currentGlobalUrl != _lastSyncedUrl) {
          _lastSyncedUrl = currentGlobalUrl;
          _globalUrlController.text = currentGlobalUrl;
        }

        return Scaffold(
          appBar: AppBar(
            backgroundColor: const Color(0xFF0B101B),
            elevation: 0,
            title: const Text(
              'Turbo File Sharing',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
            ),
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              // Primary Send Button Card
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: const Color(0xFF131B2E),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: const Color(0xFF00D2B8).withValues(alpha: 0.25),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFF00D2B8)
                                .withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: const Icon(
                            Icons.bolt_rounded,
                            color: Color(0xFF00D2B8),
                            size: 26,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'All Connect Turbo Engine',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                pc != null
                                    ? 'Target: ${pc.pcName} • Local / Dual USB / Global'
                                    : 'Pair your laptop first',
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
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      height: 50,
                      child: FilledButton.icon(
                        onPressed: pc != null && !isActive
                            ? widget.connection.pickAndSendFiles
                            : null,
                        icon: const Icon(Icons.upload_file_rounded),
                        label: Text(
                          isActive
                              ? 'Transfer in Progress...'
                              : 'Pick & Send Files to Laptop',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 16),

              // Live Progress Card (Time + Channel + True Mbps + App-Only Peak Speed)
              if (transfer.status != 'idle') ...[
                _buildProgressCard(transfer, isActive, isReceiving),
                const SizedBox(height: 16),
              ],

              // 2-Way Quick Tips Card
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFF131B2E),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.08),
                  ),
                ),
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '2-WAY INSTANT SHARING',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.1,
                        color: Colors.white54,
                      ),
                    ),
                    SizedBox(height: 12),
                    _TipRow(
                      icon: Icons.phone_android_rounded,
                      title: 'Phone -> Laptop (Local, Dual USB, or Global)',
                      body:
                          'Share any file from Gallery, WhatsApp, or Files and tap All Connect. Uses Local/Dual USB when home, and Global Cloud on mobile data.',
                    ),
                    SizedBox(height: 12),
                    _TipRow(
                      icon: Icons.laptop_windows_rounded,
                      title: 'Laptop -> Phone (Background)',
                      body:
                          'Shift + Right-click any files on Windows -> Send to -> All Connect. Auto-saves to Downloads/All Connect.',
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 16),

              // Global Cloud Tunnel Card
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFF131B2E),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: currentGlobalUrl.isNotEmpty
                        ? const Color(0xFFA78BFA).withValues(alpha: 0.4)
                        : Colors.white.withValues(alpha: 0.08),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.public_rounded,
                          size: 18,
                          color: Color(0xFFA78BFA),
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Global Cloud Tunnel (Anywhere)',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: (currentGlobalUrl.isNotEmpty
                                    ? const Color(0xFF22C55E)
                                    : const Color(0xFFF59E0B))
                                .withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            currentGlobalUrl.isNotEmpty
                                ? 'Auto-Synced'
                                : 'Not Set',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: currentGlobalUrl.isNotEmpty
                                  ? const Color(0xFF22C55E)
                                  : const Color(0xFFF59E0B),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Auto-syncs whenever connected on Local Wi-Fi. Works on mobile data or different Wi-Fi with zero extra apps on phone.',
                      style: TextStyle(fontSize: 12, color: Colors.white54),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _globalUrlController,
                      focusNode: _globalUrlFocus,
                      style: const TextStyle(fontSize: 12.5),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'wss://your-tunnel.trycloudflare.com',
                        hintStyle: const TextStyle(
                          fontSize: 12,
                          color: Colors.white38,
                        ),
                        filled: true,
                        fillColor: const Color(0xFF0B101B),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(
                            color: Colors.white.withValues(alpha: 0.1),
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(
                            color: Colors.white.withValues(alpha: 0.1),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: _saveGlobalUrl,
                        icon: const Icon(Icons.cloud_done_rounded, size: 17),
                        label: const Text('Save Global Cloud URL'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildProgressCard(
    TransferProgressState transfer,
    bool isActive,
    bool isReceiving,
  ) {
    final isCompleted = transfer.status == 'completed';
    final isError =
        transfer.status == 'error' || transfer.status == 'cancelled';
    final lowerMode = transfer.mode.toLowerCase();
    final isDual = lowerMode.contains('dual');
    final isGlobal = lowerMode.contains('global');
    final accentColor = isCompleted
        ? const Color(0xFF22C55E)
        : isError
            ? const Color(0xFFF59E0B)
            : isGlobal
                ? const Color(0xFFA78BFA)
                : const Color(0xFF00D2B8);

    final headerLabel = isActive
        ? (isReceiving
            ? 'Receiving File ${transfer.currentIndex}/${transfer.totalFiles}'
            : 'Sending File ${transfer.currentIndex}/${transfer.totalFiles}')
        : isCompleted
            ? (isReceiving ? 'Files Received' : 'Transfer Complete')
            : 'Transfer Stopped';

    final timeLabel = isCompleted
        ? 'Done in ${_formatDuration(transfer.elapsedSec)}'
        : 'Time: ${_formatDuration(transfer.elapsedSec)}';

    final channelColor = isDual
        ? const Color(0xFF00D2B8)
        : isGlobal
            ? const Color(0xFFA78BFA)
            : const Color(0xFF60A5FA);

    final channelIcon = isDual
        ? Icons.merge_type_rounded
        : isGlobal
            ? Icons.public_rounded
            : Icons.wifi_rounded;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF131B2E),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: accentColor.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isCompleted
                    ? Icons.check_circle_rounded
                    : isError
                        ? Icons.warning_amber_rounded
                        : isReceiving
                            ? Icons.download_rounded
                            : Icons.upload_rounded,
                color: accentColor,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  headerLabel,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: accentColor,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.07),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.timer_outlined,
                      size: 13,
                      color: Colors.white70,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      timeLabel,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (transfer.mode.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: channelColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: channelColor.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(channelIcon, size: 13, color: channelColor),
                  const SizedBox(width: 5),
                  Text(
                    transfer.mode,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: channelColor,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          Text(
            isActive && transfer.fileName.isNotEmpty
                ? transfer.fileName
                : transfer.message,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: transfer.status == 'connecting'
                  ? null
                  : (transfer.percent / 100.0).clamp(0.0, 1.0),
              minHeight: 8,
              backgroundColor: const Color(0xFF0B101B),
              valueColor: AlwaysStoppedAnimation<Color>(accentColor),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  '${transfer.percent}% • ${transfer.speedMbps.toStringAsFixed(0)} Mbps (${transfer.speedMBps.toStringAsFixed(1)} MB/s)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
              if (transfer.batchTotalBytes > 0) ...[
                const SizedBox(width: 8),
                Text(
                  '${_formatBytes(transfer.batchBytesSent)} / ${_formatBytes(transfer.batchTotalBytes)}',
                  style: const TextStyle(fontSize: 11, color: Colors.white54),
                ),
              ],
            ],
          ),
          if (transfer.peakSpeedMBps > 0) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFF0B101B),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: const Color(0xFFF59E0B).withValues(alpha: 0.35),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.speed_rounded,
                    size: 16,
                    color: Color(0xFFF59E0B),
                  ),
                  const SizedBox(width: 8),
                  const Text(
                    'Peak Speed',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.white60,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '${transfer.peakSpeedMbps.toStringAsFixed(0)} Mbps (${transfer.peakSpeedMBps.toStringAsFixed(1)} MB/s)',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFFF59E0B),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (isActive) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.redAccent,
                  side: const BorderSide(color: Colors.redAccent),
                ),
                onPressed: widget.connection.cancelTransfer,
                icon: const Icon(Icons.close_rounded, size: 18),
                label: const Text('Cancel Transfer'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _TipRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;

  const _TipRow({
    required this.icon,
    required this.title,
    required this.body,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: const Color(0xFF00D2B8)),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                body,
                style: const TextStyle(
                  fontSize: 12,
                  color: Colors.white60,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}