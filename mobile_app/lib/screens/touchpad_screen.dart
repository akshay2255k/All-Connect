import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

import '../services/connection_service.dart';
import '../theme/mobile_glass_theme.dart';

class TouchpadScreen extends StatefulWidget {
  final ConnectionService connection;

  const TouchpadScreen({super.key, required this.connection});

  @override
  State<TouchpadScreen> createState() => _TouchpadScreenState();
}

class _TouchpadScreenState extends State<TouchpadScreen> {
  static const String _sentinel = '\u200B';

  final TextEditingController _keyController =
      TextEditingController(text: _sentinel);
  final FocusNode _keyFocusNode = FocusNode();

  final Map<int, Offset> _activePointers = <int, Offset>{};
  final Set<String> _pressedButtons = <String>{};
  int _maxPointersInGesture = 0;
  DateTime? _gestureStartTime;
  double _totalMovement = 0.0;
  double _pendingDx = 0.0;
  double _pendingDy = 0.0;
  double _scrollAccum = 0.0;
  Timer? _flushTimer;

  double _sensitivity = 1.8;
  bool _dragLocked = false;
  bool _showSensitivity = false;
  bool _showArrows = false;
  bool _updatingInput = false;
  String _lastSyncedText = '';
  Future<void> _sendChain = Future<void>.value();

  @override
  void initState() {
    super.initState();
    _resetInputController();
  }

  void _startFlushTimerIfNeeded() {
    _flushTimer ??= Timer.periodic(
      const Duration(milliseconds: 16),
      (_) => _flushPendingMovement(),
    );
  }

  void _stopFlushTimer() {
    _flushTimer?.cancel();
    _flushTimer = null;
  }

  @override
  void dispose() {
    _stopFlushTimer();
    if (_dragLocked || _pressedButtons.contains('left')) {
      widget.connection.sendMouseButton('left', 'up');
    }
    if (_pressedButtons.contains('right')) {
      widget.connection.sendMouseButton('right', 'up');
    }
    _pressedButtons.clear();
    _keyController.dispose();
    _keyFocusNode.dispose();
    super.dispose();
  }

  void _enqueueKeyAction(Future<void> Function() task) {
    _sendChain = _sendChain.then((_) => task()).catchError((_) {});
  }

  void _resetInputController() {
    _updatingInput = true;
    _keyController.value = const TextEditingValue(
      text: _sentinel,
      selection: TextSelection.collapsed(offset: 1),
    );
    _updatingInput = false;
  }

  void _clearLocalPreview() {
    final hadText = _lastSyncedText.isNotEmpty;
    _lastSyncedText = '';
    _resetInputController();
    if (hadText) {
      setState(() {});
    }
  }

  void _flushPendingMovement() {
    final dx = _pendingDx.round();
    final dy = _pendingDy.round();
    if (dx == 0 && dy == 0) {
      return;
    }
    _pendingDx -= dx;
    _pendingDy -= dy;
    widget.connection.sendMouseMove(dx, dy);
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_activePointers.isEmpty) {
      _gestureStartTime = DateTime.now();
      _totalMovement = 0.0;
      _maxPointersInGesture = 1;
      _scrollAccum = 0.0;
      _startFlushTimerIfNeeded();
    }
    _activePointers[event.pointer] = event.position;
    if (_activePointers.length > _maxPointersInGesture) {
      _maxPointersInGesture = _activePointers.length;
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    final prev = _activePointers[event.pointer];
    _activePointers[event.pointer] = event.position;
    if (prev == null) {
      return;
    }

    final delta = event.position - prev;
    _totalMovement += delta.distance;

    if (_activePointers.length == 1 && _maxPointersInGesture == 1) {
      _pendingDx += delta.dx * _sensitivity;
      _pendingDy += delta.dy * _sensitivity;
    } else if (_activePointers.length >= 2) {
      _scrollAccum += delta.dy / _activePointers.length;
      const threshold = 14.0;
      while (_scrollAccum.abs() >= threshold) {
        final step = _scrollAccum > 0 ? 60 : -60;
        _scrollAccum -= _scrollAccum > 0 ? threshold : -threshold;
        widget.connection.sendMouseScroll(step);
      }
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    _activePointers.remove(event.pointer);
    if (_activePointers.isEmpty) {
      _stopFlushTimer();
      _flushPendingMovement();
      final elapsed = _gestureStartTime == null
          ? 999
          : DateTime.now().difference(_gestureStartTime!).inMilliseconds;

      if (_totalMovement < 14.0 && elapsed < 260) {
        if (_maxPointersInGesture == 1) {
          HapticFeedback.selectionClick();
          if (_dragLocked) {
            _toggleDragLock();
          } else {
            widget.connection.sendMouseClick('left');
          }
        } else if (_maxPointersInGesture >= 2) {
          HapticFeedback.lightImpact();
          widget.connection.sendMouseClick('right');
        }
      }
      _maxPointersInGesture = 0;
      _scrollAccum = 0.0;
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    _activePointers.remove(event.pointer);
    if (_activePointers.isEmpty) {
      _stopFlushTimer();
      _maxPointersInGesture = 0;
      _scrollAccum = 0.0;
    }
  }

  void _toggleDragLock() {
    HapticFeedback.mediumImpact();
    final next = !_dragLocked;
    setState(() {
      _dragLocked = next;
    });
    widget.connection.sendMouseButton('left', next ? 'down' : 'up');
  }

  void _onKeyboardChanged(String value) {
    if (_updatingInput) {
      return;
    }

    // Send Backspace to PC when Backspace is pressed on an empty field
    if (value.isEmpty && _lastSyncedText.isEmpty) {
      _enqueueKeyAction(() => widget.connection.sendKeyboardKey('backspace'));
      _resetInputController();
      return;
    }

    final hadText = _lastSyncedText.isNotEmpty;
    final newText = value.startsWith(_sentinel)
        ? value.substring(1)
        : value.replaceAll(_sentinel, '');

    final oldRunes = _lastSyncedText.runes.toList();
    final newRunes = newText.runes.toList();

    int common = 0;
    final minLen =
        oldRunes.length < newRunes.length ? oldRunes.length : newRunes.length;
    while (common < minLen && oldRunes[common] == newRunes[common]) {
      common++;
    }

    final backspaces = oldRunes.length - common;
    final added = String.fromCharCodes(newRunes.sublist(common));

    _lastSyncedText = newText;

    if (backspaces > 0 || added.isNotEmpty) {
      _enqueueKeyAction(() async {
        for (int i = 0; i < backspaces; i++) {
          await widget.connection.sendKeyboardKey('backspace');
        }
        if (added.isNotEmpty) {
          await widget.connection.sendKeyboardText(added);
        }
      });
    }

    if (!value.startsWith(_sentinel)) {
      _updatingInput = true;
      final restored = '$_sentinel$newText';
      _keyController.value = TextEditingValue(
        text: restored,
        selection: TextSelection.collapsed(offset: restored.length),
      );
      _updatingInput = false;
    }

    if (hadText != _lastSyncedText.isNotEmpty) {
      setState(() {});
    }
  }

  void _pressBackspaceButton() {
    _enqueueKeyAction(() => widget.connection.sendKeyboardKey('backspace'));
    if (_lastSyncedText.isNotEmpty) {
      final runes = _lastSyncedText.runes.toList();
      runes.removeLast();
      final updated = String.fromCharCodes(runes);
      _lastSyncedText = updated;
      _updatingInput = true;
      final full = '$_sentinel$updated';
      _keyController.value = TextEditingValue(
        text: full,
        selection: TextSelection.collapsed(offset: full.length),
      );
      _updatingInput = false;
      if (updated.isEmpty) {
        setState(() {});
      }
    }
  }

  void _pressEnterButton({bool refocus = false}) {
    _enqueueKeyAction(() => widget.connection.sendKeyboardKey('enter'));
    _clearLocalPreview();
    if (refocus) {
      _keyFocusNode.requestFocus();
    }
  }

  void _toggleKeyboard() {
    if (_keyFocusNode.hasFocus) {
      _keyFocusNode.unfocus();
    } else {
      _keyFocusNode.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.connection,
      builder: (context, _) {
        final isOnline = widget.connection.isOnline;

        final p = MobileGlassPalette.of(context);
        return LiquidGlassScaffold(
          appBar: LiquidGlassAppBar(
            title: 'Touchpad & Keyboard',
            actions: [
              IconButton(
                tooltip: 'Arrow Keys',
                onPressed: () {
                  setState(() {
                    _showArrows = !_showArrows;
                  });
                },
                icon: Icon(
                  Icons.gamepad_rounded,
                  color: _showArrows ? p.primary : p.textPrimary,
                ),
              ),
              IconButton(
                tooltip: 'Pointer Speed',
                onPressed: () {
                  setState(() {
                    _showSensitivity = !_showSensitivity;
                  });
                },
                icon: Icon(
                  Icons.speed_rounded,
                  color: _showSensitivity
                      ? const Color(0xFF00D2B8)
                      : Colors.white70,
                ),
              ),
              IconButton(
                tooltip: 'Toggle Keyboard',
                onPressed: _toggleKeyboard,
                icon: const Icon(
                  Icons.keyboard_rounded,
                  color: Color(0xFF00D2B8),
                ),
              ),
            ],
          ),
          body: SafeArea(
            child: Column(
              children: [
                if (!isOnline)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFEF4444).withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: const Color(0xFFEF4444).withValues(alpha: 0.4),
                      ),
                    ),
                    child: const Text(
                      'Laptop offline — reconnecting...',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: Colors.white70),
                    ),
                  ),

                // Optional Pointer Speed Slider
                if (_showSensitivity)
                  Container(
                    margin: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF131B2E),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.08),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Text(
                          'Speed',
                          style: TextStyle(fontSize: 12, color: Colors.white70),
                        ),
                        Expanded(
                          child: Slider(
                            value: _sensitivity,
                            min: 0.8,
                            max: 3.5,
                            divisions: 27,
                            onChanged: (val) {
                              setState(() {
                                _sensitivity = val;
                              });
                            },
                          ),
                        ),
                        Text(
                          '${_sensitivity.toStringAsFixed(1)}x',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF00D2B8),
                          ),
                        ),
                      ],
                    ),
                  ),

                // Quick Shortcut Strip
                SizedBox(
                  height: 38,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    children: [
                      _ShortcutChip(
                        label: 'Esc',
                        onTap: () => _enqueueKeyAction(
                          () => widget.connection.sendKeyboardKey('esc'),
                        ),
                      ),
                      _ShortcutChip(
                        label: 'Tab',
                        onTap: () => _enqueueKeyAction(
                          () => widget.connection.sendKeyboardKey('tab'),
                        ),
                      ),
                      _ShortcutChip(
                        label: 'Win',
                        onTap: () => _enqueueKeyAction(
                          () => widget.connection.sendKeyboardKey('win'),
                        ),
                      ),
                      _ShortcutChip(
                        label: 'Alt+Tab',
                        onTap: () => _enqueueKeyAction(
                          () => widget.connection
                              .sendKeyboardShortcut(['alt', 'tab']),
                        ),
                      ),
                      _ShortcutChip(
                        label: 'Copy',
                        onTap: () => _enqueueKeyAction(
                          () => widget.connection
                              .sendKeyboardShortcut(['ctrl', 'c']),
                        ),
                      ),
                      _ShortcutChip(
                        label: 'Paste',
                        onTap: () => _enqueueKeyAction(
                          () => widget.connection
                              .sendKeyboardShortcut(['ctrl', 'v']),
                        ),
                      ),
                      _ShortcutChip(
                        label: 'Undo',
                        onTap: () => _enqueueKeyAction(
                          () => widget.connection
                              .sendKeyboardShortcut(['ctrl', 'z']),
                        ),
                      ),
                      _ShortcutChip(
                        label: 'Select All',
                        onTap: () => _enqueueKeyAction(
                          () => widget.connection
                              .sendKeyboardShortcut(['ctrl', 'a']),
                        ),
                      ),
                      _ShortcutChip(
                        label: 'Desktop',
                        onTap: () => _enqueueKeyAction(
                          () => widget.connection
                              .sendKeyboardShortcut(['win', 'd']),
                        ),
                      ),
                      _ShortcutChip(
                        label: 'Refresh',
                        onTap: () => _enqueueKeyAction(
                          () => widget.connection.sendKeyboardKey('f5'),
                        ),
                      ),
                      _ShortcutChip(
                        label: 'Close',
                        onTap: () => _enqueueKeyAction(
                          () => widget.connection
                              .sendKeyboardShortcut(['alt', 'f4']),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 10),

                // Main Touchpad Surface
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Listener(
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: _onPointerDown,
                      onPointerMove: _onPointerMove,
                      onPointerUp: _onPointerUp,
                      onPointerCancel: _onPointerCancel,
                      child: Container(
                        width: double.infinity,
                        decoration: BoxDecoration(
                          color: const Color(0xFF131B2E),
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(
                            color: _dragLocked
                                ? const Color(0xFF00D2B8)
                                : Colors.white.withValues(alpha: 0.1),
                            width: _dragLocked ? 2 : 1,
                          ),
                        ),
                        child: Stack(
                          children: [
                            Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.touch_app_rounded,
                                    size: 36,
                                    color: Colors.white.withValues(alpha: 0.12),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    _dragLocked
                                        ? 'DRAG MODE ACTIVE • Slide to drag'
                                        : '1 finger: Move / Tap to Click\n2 fingers: Scroll / Tap for Right Click',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 12,
                                      height: 1.5,
                                      color: _dragLocked
                                          ? const Color(0xFF00D2B8)
                                          : Colors.white24,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Positioned(
                              right: 10,
                              top: 24,
                              bottom: 24,
                              child: Container(
                                width: 3,
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.06),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

                const SizedBox(height: 10),

                // Optional Arrow Keys Row
                if (_showArrows) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Row(
                      children: [
                        Expanded(
                          child: _ArrowKeyButton(
                            icon: Icons.keyboard_arrow_left_rounded,
                            onTap: () => _enqueueKeyAction(
                              () => widget.connection.sendKeyboardKey('left'),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _ArrowKeyButton(
                            icon: Icons.keyboard_arrow_up_rounded,
                            onTap: () => _enqueueKeyAction(
                              () => widget.connection.sendKeyboardKey('up'),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _ArrowKeyButton(
                            icon: Icons.keyboard_arrow_down_rounded,
                            onTap: () => _enqueueKeyAction(
                              () => widget.connection.sendKeyboardKey('down'),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _ArrowKeyButton(
                            icon: Icons.keyboard_arrow_right_rounded,
                            onTap: () => _enqueueKeyAction(
                              () => widget.connection.sendKeyboardKey('right'),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _ArrowKeyButton(
                            icon: Icons.delete_outline_rounded,
                            onTap: () => _enqueueKeyAction(
                              () => widget.connection.sendKeyboardKey('delete'),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                ],

                // Left / Drag Lock / Right Mouse Buttons
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 4,
                        child: GestureDetector(
                          onTapDown: (_) {
                            HapticFeedback.selectionClick();
                            _pressedButtons.add('left');
                            widget.connection.sendMouseButton('left', 'down');
                          },
                          onTapUp: (_) {
                            _pressedButtons.remove('left');
                            widget.connection.sendMouseButton('left', 'up');
                            if (_dragLocked) {
                              setState(() => _dragLocked = false);
                            }
                          },
                          onTapCancel: () {
                            _pressedButtons.remove('left');
                            widget.connection.sendMouseButton('left', 'up');
                            if (_dragLocked) {
                              setState(() => _dragLocked = false);
                            }
                          },
                          child: Container(
                            height: 48,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: p.glassFill,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: p.glassBorder,
                              ),
                            ),
                            child: Text(
                              'Left Click',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: p.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: _toggleDragLock,
                          child: Container(
                            height: 48,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: _dragLocked
                                  ? p.primary.withValues(alpha: 0.2)
                                  : p.glassFill,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: _dragLocked ? p.primary : p.glassBorder,
                              ),
                            ),
                            child: Icon(
                              Icons.pan_tool_alt_rounded,
                              size: 20,
                              color: _dragLocked ? p.primary : p.textSecondary,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 4,
                        child: GestureDetector(
                          onTapDown: (_) {
                            HapticFeedback.selectionClick();
                            _pressedButtons.add('right');
                            widget.connection.sendMouseButton('right', 'down');
                          },
                          onTapUp: (_) {
                            _pressedButtons.remove('right');
                            widget.connection.sendMouseButton('right', 'up');
                          },
                          onTapCancel: () {
                            _pressedButtons.remove('right');
                            widget.connection.sendMouseButton('right', 'up');
                          },
                          child: Container(
                            height: 48,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: p.glassFill,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: p.glassBorder,
                              ),
                            ),
                            child: Text(
                              'Right Click',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: p.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 10),

                // Live Remote Keyboard Input Bar (Visible Text)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Stack(
                          alignment: Alignment.centerLeft,
                          children: [
                            TextField(
                              controller: _keyController,
                              focusNode: _keyFocusNode,
                              autocorrect: false,
                              enableSuggestions: false,
                              textInputAction: TextInputAction.send,
                              onChanged: _onKeyboardChanged,
                              onSubmitted: (_) =>
                                  _pressEnterButton(refocus: true),
                              style: const TextStyle(
                                fontSize: 14,
                                color: Colors.white,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 12,
                                ),
                                prefixIcon: const Icon(
                                  Icons.keyboard_alt_rounded,
                                  size: 18,
                                  color: Color(0xFF00D2B8),
                                ),
                                prefixIconConstraints: const BoxConstraints(
                                  minWidth: 42,
                                  minHeight: 40,
                                ),
                                suffixIcon: _lastSyncedText.isNotEmpty
                                    ? IconButton(
                                        tooltip: 'Clear phone box',
                                        padding: EdgeInsets.zero,
                                        constraints: const BoxConstraints(
                                          minWidth: 36,
                                          minHeight: 36,
                                        ),
                                        onPressed: _clearLocalPreview,
                                        icon: const Icon(
                                          Icons.close_rounded,
                                          size: 18,
                                          color: Colors.white54,
                                        ),
                                      )
                                    : null,
                                filled: true,
                                fillColor: const Color(0xFF131B2E),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: BorderSide(
                                    color: Colors.white.withValues(alpha: 0.1),
                                  ),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: BorderSide(
                                    color: Colors.white.withValues(alpha: 0.1),
                                  ),
                                ),
                              ),
                            ),
                            if (_lastSyncedText.isEmpty)
                              const IgnorePointer(
                                child: Padding(
                                  padding: EdgeInsets.only(left: 42, right: 14),
                                  child: Text(
                                    'Tap here to type live on laptop...',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: Colors.white38,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      _CompactKeyButton(
                        icon: Icons.backspace_outlined,
                        tooltip: 'Backspace',
                        onTap: _pressBackspaceButton,
                      ),
                      const SizedBox(width: 6),
                      _CompactKeyButton(
                        icon: Icons.keyboard_return_rounded,
                        tooltip: 'Enter',
                        accent: true,
                        onTap: () => _pressEnterButton(),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ShortcutChip extends StatelessWidget {
  final String label;
  final VoidCallback onTap;

  const _ShortcutChip({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Material(
        color: p.glassFill,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: p.glassBorder),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: p.textPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ArrowKeyButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;

  const _ArrowKeyButton({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return Material(
      color: p.glassFill,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Container(
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: p.glassBorder),
          ),
          child: Icon(icon, size: 22, color: p.textPrimary),
        ),
      ),
    );
  }
}

class _CompactKeyButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool accent;

  const _CompactKeyButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.accent = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = MobileGlassPalette.of(context);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: accent ? p.primary : p.glassFill,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: SizedBox(
            width: 44,
            height: 44,
            child: Icon(
              icon,
              size: 20,
              color: accent ? const Color(0xFF0B101B) : p.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}