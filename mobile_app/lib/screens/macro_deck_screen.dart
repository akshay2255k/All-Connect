import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../services/connection_service.dart';

class MacroButtonItem {
  final String id;
  final String title;
  final String macroType; // app, url, shortcut, command, media, power
  final String value;
  final int colorHex;
  final String iconKey;

  const MacroButtonItem({
    required this.id,
    required this.title,
    required this.macroType,
    required this.value,
    required this.colorHex,
    required this.iconKey,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'macro_type': macroType,
        'value': value,
        'color_hex': colorHex,
        'icon_key': iconKey,
      };

  factory MacroButtonItem.fromJson(Map<String, dynamic> map) => MacroButtonItem(
        id: (map['id'] ?? '').toString(),
        title: (map['title'] ?? 'Macro').toString(),
        macroType: (map['macro_type'] ?? 'shortcut').toString(),
        value: (map['value'] ?? '').toString(),
        colorHex: (map['color_hex'] is num)
            ? (map['color_hex'] as num).toInt()
            : 0xFF00D2B8,
        iconKey: (map['icon_key'] ?? 'bolt').toString(),
      );
}

const List<MacroButtonItem> _defaultMacros = [
  MacroButtonItem(
    id: 'm1',
    title: 'VS Code',
    macroType: 'app',
    value: 'vscode',
    colorHex: 0xFF38BDF8,
    iconKey: 'code',
  ),
  MacroButtonItem(
    id: 'm2',
    title: 'Chrome',
    macroType: 'app',
    value: 'chrome',
    colorHex: 0xFF22C55E,
    iconKey: 'web',
  ),
  MacroButtonItem(
    id: 'm3',
    title: 'GitHub',
    macroType: 'url',
    value: 'https://github.com',
    colorHex: 0xFFA78BFA,
    iconKey: 'link',
  ),
  MacroButtonItem(
    id: 'm4',
    title: 'YouTube',
    macroType: 'url',
    value: 'https://youtube.com',
    colorHex: 0xFFEF4444,
    iconKey: 'play',
  ),
  MacroButtonItem(
    id: 'm5',
    title: 'Snip Screen',
    macroType: 'shortcut',
    value: 'win+shift+s',
    colorHex: 0xFFF59E0B,
    iconKey: 'crop',
  ),
  MacroButtonItem(
    id: 'm6',
    title: 'Task Manager',
    macroType: 'shortcut',
    value: 'ctrl+shift+esc',
    colorHex: 0xFF00D2B8,
    iconKey: 'speed',
  ),
  MacroButtonItem(
    id: 'm7',
    title: 'Mute Audio',
    macroType: 'media',
    value: 'mute',
    colorHex: 0xFFEC4899,
    iconKey: 'mute',
  ),
  MacroButtonItem(
    id: 'm8',
    title: 'Terminal',
    macroType: 'app',
    value: 'cmd',
    colorHex: 0xFF60A5FA,
    iconKey: 'terminal',
  ),
];

const Map<String, IconData> _macroIcons = {
  'bolt': Icons.bolt_rounded,
  'code': Icons.code_rounded,
  'web': Icons.public_rounded,
  'link': Icons.open_in_new_rounded,
  'play': Icons.play_circle_fill_rounded,
  'crop': Icons.screenshot_monitor_rounded,
  'speed': Icons.speed_rounded,
  'mute': Icons.volume_off_rounded,
  'terminal': Icons.terminal_rounded,
  'folder': Icons.folder_rounded,
};

const List<int> _macroColors = [
  0xFF00D2B8,
  0xFF38BDF8,
  0xFF22C55E,
  0xFFF59E0B,
  0xFFEF4444,
  0xFFA78BFA,
  0xFFEC4899,
];

class MacroDeckScreen extends StatefulWidget {
  final ConnectionService connection;

  const MacroDeckScreen({super.key, required this.connection});

  @override
  State<MacroDeckScreen> createState() => _MacroDeckScreenState();
}

class _MacroDeckScreenState extends State<MacroDeckScreen> {
  static const String _storageKey = 'custom_macro_deck_v1';
  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  List<MacroButtonItem> _macros = List<MacroButtonItem>.from(_defaultMacros);

  @override
  void initState() {
    super.initState();
    _loadMacros();
  }

  Future<void> _loadMacros() async {
    try {
      final raw = await _storage.read(key: _storageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List && decoded.isNotEmpty) {
          final loaded = decoded
              .whereType<Map>()
              .map((e) => MacroButtonItem.fromJson(Map<String, dynamic>.from(e)))
              .toList();
          if (mounted && loaded.isNotEmpty) {
            setState(() => _macros = loaded);
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _saveMacros() async {
    try {
      await _storage.write(
        key: _storageKey,
        value: jsonEncode(_macros.map((m) => m.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<void> _openEditor({MacroButtonItem? existing}) async {
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final valueCtrl = TextEditingController(text: existing?.value ?? '');
    var macroType = existing?.macroType ?? 'app';
    var colorHex = existing?.colorHex ?? _macroColors.first;
    var iconKey = existing?.iconKey ?? 'bolt';

    final saved = await showDialog<MacroButtonItem>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          backgroundColor: const Color(0xFF131B2E),
          title: Text(existing == null ? 'Add Macro Button' : 'Edit Macro'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: titleCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Button Title',
                    hintText: 'e.g. VS Code / Screenshot',
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: macroType,
                  decoration: const InputDecoration(labelText: 'Action Type'),
                  items: const [
                    DropdownMenuItem(value: 'app', child: Text('Launch App')),
                    DropdownMenuItem(value: 'url', child: Text('Open Website URL')),
                    DropdownMenuItem(value: 'shortcut', child: Text('Keyboard Shortcut')),
                    DropdownMenuItem(value: 'command', child: Text('Terminal Command')),
                    DropdownMenuItem(value: 'media', child: Text('Media Control')),
                  ],
                  onChanged: (v) => setDialog(() => macroType = v ?? 'app'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: valueCtrl,
                  decoration: InputDecoration(
                    labelText: 'Value',
                    hintText: switch (macroType) {
                      'app' => 'vscode, chrome, explorer, or .exe path',
                      'url' => 'https://github.com',
                      'shortcut' => 'ctrl+shift+esc or win+shift+s',
                      'command' => 'e.g. ipconfig or python script.py',
                      _ => 'play_pause, mute, vol_up, vol_down, next',
                    },
                  ),
                ),
                const SizedBox(height: 14),
                const Text('Color', style: TextStyle(fontSize: 12, color: Colors.white70)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: _macroColors.map((hex) {
                    final sel = colorHex == hex;
                    return GestureDetector(
                      onTap: () => setDialog(() => colorHex = hex),
                      child: Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: Color(hex),
                          shape: BoxShape.circle,
                          border: sel
                              ? Border.all(color: Colors.white, width: 2.5)
                              : null,
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                const Text('Icon', style: TextStyle(fontSize: 12, color: Colors.white70)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _macroIcons.entries.map((e) {
                    final sel = iconKey == e.key;
                    return InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => setDialog(() => iconKey = e.key),
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: sel
                              ? Color(colorHex).withValues(alpha: 0.25)
                              : Colors.white10,
                          borderRadius: BorderRadius.circular(8),
                          border: sel
                              ? Border.all(color: Color(colorHex))
                              : null,
                        ),
                        child: Icon(e.value, size: 18, color: Colors.white),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          actions: [
            if (existing != null)
              TextButton(
                onPressed: () {
                  setState(() => _macros.removeWhere((m) => m.id == existing.id));
                  _saveMacros();
                  Navigator.of(ctx).pop();
                },
                child: const Text(
                  'Delete',
                  style: TextStyle(color: Colors.redAccent),
                ),
              ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final t = titleCtrl.text.trim();
                final v = valueCtrl.text.trim();
                if (t.isEmpty || v.isEmpty) return;
                Navigator.of(ctx).pop(
                  MacroButtonItem(
                    id: existing?.id ??
                        'm-${DateTime.now().millisecondsSinceEpoch}',
                    title: t,
                    macroType: macroType,
                    value: v,
                    colorHex: colorHex,
                    iconKey: iconKey,
                  ),
                );
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    titleCtrl.dispose();
    valueCtrl.dispose();

    if (saved == null) return;
    setState(() {
      final idx = _macros.indexWhere((m) => m.id == saved.id);
      if (idx >= 0) {
        _macros[idx] = saved;
      } else {
        _macros.add(saved);
      }
    });
    await _saveMacros();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF0B101B),
        elevation: 0,
        title: const Text(
          'Custom Macro Deck',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
        ),
        actions: [
          IconButton(
            tooltip: 'Add Macro',
            onPressed: () => _openEditor(),
            icon: const Icon(Icons.add_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Text(
              'Tap any tile to execute on your laptop immediately. Long-press any tile to edit or delete.',
              style: TextStyle(fontSize: 12, color: Colors.white60),
            ),
          ),
          Expanded(
            child: GridView.builder(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                childAspectRatio: 1.38,
              ),
              itemCount: _macros.length,
              itemBuilder: (ctx, i) {
                final item = _macros[i];
                final accent = Color(item.colorHex);
                final icon = _macroIcons[item.iconKey] ?? Icons.bolt_rounded;
                return Material(
                  color: const Color(0xFF131B2E),
                  borderRadius: BorderRadius.circular(18),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(18),
                    onTap: () {
                      HapticFeedback.mediumImpact();
                      widget.connection.runMacro(
                        item.macroType,
                        item.value,
                        label: item.title,
                      );
                    },
                    onLongPress: () => _openEditor(existing: item),
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: accent.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(9),
                            decoration: BoxDecoration(
                              color: accent.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(icon, color: accent, size: 22),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                '${item.macroType.toUpperCase()} • ${item.value}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Colors.white54,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
