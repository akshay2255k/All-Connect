import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/connection_service.dart';
import '../theme/mobile_glass_theme.dart';

class PhotoOcrScreen extends StatefulWidget {
  final ConnectionService connection;

  const PhotoOcrScreen({super.key, required this.connection});

  @override
  State<PhotoOcrScreen> createState() => _PhotoOcrScreenState();
}

class _PhotoOcrScreenState extends State<PhotoOcrScreen> {
  final TextEditingController _textController = TextEditingController();
  StreamSubscription<JsonMap>? _sub;
  Timer? _scanTimeoutTimer;
  bool _scanning = false;
  bool _sending = false;
  String? _statusMsg;

  @override
  void initState() {
    super.initState();
    _sub = widget.connection.docCaptureStream.listen((ev) {
      final mode = (ev['mode'] as String?) ?? '';
      if (mode != 'ocr_camera' && mode != 'ocr_gallery') return;
      _scanTimeoutTimer?.cancel();
      if (!mounted) return;
      if (ev['ok'] != true) {
        setState(() {
          _scanning = false;
          _statusMsg = (ev['message'] as String?) ?? 'Cancelled';
        });
        return;
      }
      final text = (ev['text'] as String?) ?? '';
      setState(() {
        _scanning = false;
        _textController.text = text;
        _statusMsg = text.isEmpty
            ? 'No readable text detected in image'
            : 'Extracted ${text.length} characters on-device';
      });
    });
  }

  @override
  void dispose() {
    _scanTimeoutTimer?.cancel();
    _sub?.cancel();
    _textController.dispose();
    super.dispose();
  }

  Future<void> _startOcr(String mode) async {
    if (_scanning) return;
    _scanTimeoutTimer?.cancel();
    setState(() {
      _scanning = true;
      _statusMsg = mode == 'ocr_camera'
          ? 'Capturing photo & running on-device OCR...'
          : 'Pick an image from gallery...';
    });
    _scanTimeoutTimer = Timer(const Duration(seconds: 60), () {
      if (mounted && _scanning) {
        setState(() {
          _scanning = false;
          _statusMsg = 'OCR timed out — tap Snap & OCR or From Gallery to retry.';
        });
      }
    });
    try {
      final ok = await widget.connection.startDocCapture(mode);
      if (!ok && mounted) {
        _scanTimeoutTimer?.cancel();
        setState(() {
          _scanning = false;
          _statusMsg = 'Could not launch picker/camera';
        });
      }
    } catch (e) {
      _scanTimeoutTimer?.cancel();
      if (mounted) {
        setState(() {
          _scanning = false;
          _statusMsg = 'OCR error: $e';
        });
      }
    }
  }

  Future<void> _sendToPcClipboard() async {
    final txt = _textController.text.trim();
    if (txt.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      final ok = await widget.connection.sendOcrResult(txt);
      if (!mounted) return;
      setState(() {
        _statusMsg = ok
            ? 'Sent extracted text to PC Clipboard!'
            : 'Could not send — laptop is offline';
      });
    } catch (e) {
      if (mounted) {
        setState(() => _statusMsg = 'Send failed: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    final hasText = _textController.text.trim().isNotEmpty;

    return LiquidGlassScaffold(
      appBar: const LiquidGlassAppBar(title: 'Instant Photo OCR'),
      body: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _scanning ? null : () => _startOcr('ocr_camera'),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF00D2B8),
                      foregroundColor: const Color(0xFF07111A),
                      padding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                    icon: const Icon(Icons.camera_alt_rounded, size: 19),
                    label: const Text('Snap & OCR'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _scanning ? null : () => _startOcr('ocr_gallery'),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                    icon: const Icon(Icons.photo_library_rounded, size: 19),
                    label: const Text('From Gallery'),
                  ),
                ),
              ],
            ),
            if (_statusMsg != null) ...[
              const SizedBox(height: 10),
              Text(
                _statusMsg!,
                style: TextStyle(fontSize: 12.5, color: p.primary, fontWeight: FontWeight.w600),
              ),
            ],
            const SizedBox(height: 12),
            Expanded(
              child: TextField(
                controller: _textController,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                style: TextStyle(color: p.textPrimary),
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: 'Recognized text will appear here (editable)...',
                  hintStyle: TextStyle(color: p.textSecondary),
                  filled: true,
                  fillColor: p.glassFill,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide(color: p.glassBorder),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide(color: p.glassBorder),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: !hasText
                        ? null
                        : () {
                            Clipboard.setData(
                              ClipboardData(text: _textController.text.trim()),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Copied locally!')),
                            );
                          },
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: const Text('Copy Phone'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: FilledButton.icon(
                    onPressed: (!hasText || _sending) ? null : _sendToPcClipboard,
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF00D2B8),
                      foregroundColor: const Color(0xFF07111A),
                      padding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                    icon: Icon(
                      _sending ? Icons.hourglass_top_rounded : Icons.laptop_windows_rounded,
                      size: 18,
                    ),
                    label: Text(_sending ? 'Copying...' : 'Copy to PC Clipboard'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
