import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/connection_service.dart';

class PhotoOcrScreen extends StatefulWidget {
  final ConnectionService connection;

  const PhotoOcrScreen({super.key, required this.connection});

  @override
  State<PhotoOcrScreen> createState() => _PhotoOcrScreenState();
}

class _PhotoOcrScreenState extends State<PhotoOcrScreen> {
  final TextEditingController _textController = TextEditingController();
  StreamSubscription<JsonMap>? _sub;
  bool _scanning = false;
  bool _sending = false;
  String? _statusMsg;

  @override
  void initState() {
    super.initState();
    _sub = widget.connection.docCaptureStream.listen((ev) {
      final mode = (ev['mode'] as String?) ?? '';
      if (mode != 'ocr_camera' && mode != 'ocr_gallery') return;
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
    _sub?.cancel();
    _textController.dispose();
    super.dispose();
  }

  Future<void> _startOcr(String mode) async {
    setState(() {
      _scanning = true;
      _statusMsg = mode == 'ocr_camera'
          ? 'Capturing photo & running on-device OCR...'
          : 'Pick an image from gallery...';
    });
    final ok = await widget.connection.startDocCapture(mode);
    if (!ok && mounted) {
      setState(() {
        _scanning = false;
        _statusMsg = 'Could not launch picker/camera';
      });
    }
  }

  Future<void> _sendToPcClipboard() async {
    final txt = _textController.text.trim();
    if (txt.isEmpty) return;
    setState(() => _sending = true);
    await widget.connection.sendOcrResult(txt);
    if (!mounted) return;
    setState(() {
      _sending = false;
      _statusMsg = 'Sent extracted text to PC Clipboard!';
    });
  }

  @override
  Widget build(BuildContext context) {
    final hasText = _textController.text.trim().isNotEmpty;

    return Scaffold(
      backgroundColor: const Color(0xFF0B101B),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0B101B),
        elevation: 0,
        title: const Text(
          'Instant Photo OCR',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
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
                style: const TextStyle(fontSize: 12.5, color: Color(0xFF5EEAD4)),
              ),
            ],
            const SizedBox(height: 12),
            Expanded(
              child: TextField(
                controller: _textController,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: 'Recognized text will appear here (editable)...',
                  filled: true,
                  fillColor: const Color(0xFF131B2E),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide(
                      color: Colors.white.withValues(alpha: 0.1),
                    ),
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
