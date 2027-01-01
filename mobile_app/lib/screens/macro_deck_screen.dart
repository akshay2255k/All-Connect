import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../services/connection_service.dart';
import '../theme/mobile_glass_theme.dart';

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
        if (decoded is List) {
          final loaded = decoded
              .whereType<Map>()
              .map((e) => MacroButtonItem.fromJson(Map<String, dynamic>.from(e)))
              .toList();
          if (mounted) {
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
    final saved = await showDialog<MacroButtonItem>(
      context: context,
      builder: (ctx) => _MacroEditorDialog(
        existing: existing,
        onDelete: existing == null
            ? null
            : () {
                setState(() => _macros.removeWhere((m) => m.id == existing.id));
                _saveMacros();
              },
      ),
    );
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

  Future<void> _restoreDefaults() async {
    setState(() => _macros = List<MacroButtonItem>.from(_defaultMacros));
    await _saveMacros();
  }

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return LiquidGlassScaffold(
      appBar: LiquidGlassAppBar(
        title: 'Custom Macro Deck',
        actions: [
          IconButton(
            tooltip: 'Add Macro',
            onPressed: () => _openEditor(),
            icon: Icon(Icons.add_rounded, color: p.textPrimary),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Text(
              'Tap any tile to execute on your laptop immediately. Long-press any tile to edit or delete.',
              style: TextStyle(fontSize: 12, color: p.textSecondary),
            ),
          ),
          Expanded(
            child: _macros.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.grid_view_rounded, size: 42, color: p.textSecondary),
                          const SizedBox(height: 10),
                          Text(
                            'No macro buttons yet',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: p.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 12),
                          FilledButton.icon(
                            onPressed: _restoreDefaults,
                            icon: const Icon(Icons.restore_rounded, size: 18),
                            label: const Text('Restore Defaults'),
                          ),
                        ],
                      ),
                    ),
                  )
                : GridView.builder(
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
                      return LiquidGlassCard(
                        borderRadius: 18,
                        padding: EdgeInsets.zero,
                        borderOverride: accent.withValues(alpha: 0.4),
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
                          child: Padding(
                            padding: const EdgeInsets.all(14),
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
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.bold,
                                        color: p.textPrimary,
                                      ),
                                    ),
                                    Text(
                                      '${item.macroType.toUpperCase()} • ${item.value}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: p.textSecondary,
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

class _MacroEditorDialog extends StatefulWidget {
  final MacroButtonItem? existing;
  final VoidCallback? onDelete;

  const _MacroEditorDialog({this.existing, this.onDelete});

  @override
  State<_MacroEditorDialog> createState() => _MacroEditorDialogState();
}

class _MacroEditorDialogState extends State<_MacroEditorDialog> {
  static const _validTypes = ['app', 'url', 'shortcut', 'command', 'media', 'power'];
  late final TextEditingController _titleCtrl;
  late final TextEditingController _valueCtrl;
  late String _macroType;
  late int _colorHex;
  late String _iconKey;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: widget.existing?.title ?? '');
    _valueCtrl = TextEditingController(text: widget.existing?.value ?? '');
    final rawType = widget.existing?.macroType ?? 'app';
    _macroType = _validTypes.contains(rawType) ? rawType : 'app';
    _colorHex = widget.existing?.colorHex ?? _macroColors.first;
    _iconKey = widget.existing?.iconKey ?? 'bolt';
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _valueCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return AlertDialog(
      backgroundColor: p.glassFillStrong,
      title: Text(
        widget.existing == null ? 'Add Macro Button' : 'Edit Macro',
        style: TextStyle(color: p.textPrimary),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _titleCtrl,
              style: TextStyle(color: p.textPrimary),
              decoration: const InputDecoration(
                labelText: 'Button Title',
                hintText: 'e.g. VS Code / Screenshot',
              ),
              onChanged: (_) {
                if (_validationError != null) {
                  setState(() => _validationError = null);
                }
              },
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: _macroType,
              decoration: const InputDecoration(labelText: 'Action Type'),
              items: const [
                DropdownMenuItem(value: 'app', child: Text('Launch App')),
                DropdownMenuItem(value: 'url', child: Text('Open Website URL')),
                DropdownMenuItem(value: 'shortcut', child: Text('Keyboard Shortcut')),
                DropdownMenuItem(value: 'command', child: Text('Terminal Command')),
                DropdownMenuItem(value: 'media', child: Text('Media Control')),
                DropdownMenuItem(value: 'power', child: Text('Power Command')),
              ],
              onChanged: (v) => setState(() => _macroType = v ?? 'app'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _valueCtrl,
              style: TextStyle(color: p.textPrimary),
              decoration: InputDecoration(
                labelText: 'Value',
                hintText: switch (_macroType) {
                  'app' => 'vscode, chrome, explorer, or .exe path',
                  'url' => 'https://github.com',
                  'shortcut' => 'ctrl+shift+esc or win+shift+s',
                  'command' => 'e.g. ipconfig or python script.py',
                  'power' => 'lock, sleep, restart, shutdown',
                  _ => 'play_pause, mute, vol_up, vol_down, next',
                },
              ),
              onChanged: (_) {
                if (_validationError != null) {
                  setState(() => _validationError = null);
                }
              },
            ),
            if (_validationError != null) ...[
              const SizedBox(height: 8),
              Text(
                _validationError!,
                style: TextStyle(fontSize: 12, color: p.danger, fontWeight: FontWeight.w600),
              ),
            ],
            const SizedBox(height: 14),
            Text('Color', style: TextStyle(fontSize: 12, color: p.textSecondary)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: _macroColors.map((hex) {
                final sel = _colorHex == hex;
                return GestureDetector(
                  onTap: () => setState(() => _colorHex = hex),
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: Color(hex),
                      shape: BoxShape.circle,
                      border: sel ? Border.all(color: p.textPrimary, width: 2.5) : null,
                    ),
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 12),
            Text('Icon', style: TextStyle(fontSize: 12, color: p.textSecondary)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _macroIcons.entries.map((e) {
                final sel = _iconKey == e.key;
                return InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => setState(() => _iconKey = e.key),
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: sel
                          ? Color(_colorHex).withValues(alpha: 0.25)
                          : p.glassFill,
                      borderRadius: BorderRadius.circular(8),
                      border: sel ? Border.all(color: Color(_colorHex)) : null,
                    ),
                    child: Icon(e.value, size: 18, color: p.textPrimary),
                  ),
                );
              }).toList(),
            ),
          ],
        ),
      ),
      actions: [
        if (widget.onDelete != null)
          TextButton(
            onPressed: () {
              widget.onDelete?.call();
              Navigator.of(context).pop();
            },
            child: Text('Delete', style: TextStyle(color: p.danger)),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final t = _titleCtrl.text.trim();
            final v = _valueCtrl.text.trim();
            if (t.isEmpty || v.isEmpty) {
              setState(() => _validationError = 'Please enter both title and value.');
              return;
            }
            Navigator.of(context).pop(
              MacroButtonItem(
                id: widget.existing?.id ??
                    'm-${DateTime.now().millisecondsSinceEpoch}',
                title: t,
                macroType: _macroType,
                value: v,
                colorHex: _colorHex,
                iconKey: _iconKey,
              ),
            );
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
