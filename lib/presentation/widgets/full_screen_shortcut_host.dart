import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/utils/window_full_screen.dart';

/// Listens for F11 globally and toggles borderless full screen.
///
/// Uses [HardwareKeyboard] so the shortcut works even when focus is inside
/// text fields, dialogs, or the login screen.
class FullScreenShortcutHost extends StatefulWidget {
  const FullScreenShortcutHost({super.key, required this.child});

  final Widget child;

  @override
  State<FullScreenShortcutHost> createState() => _FullScreenShortcutHostState();
}

class _FullScreenShortcutHostState extends State<FullScreenShortcutHost> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    WindowFullScreen.sync();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    if (event.logicalKey != LogicalKeyboardKey.f11) return false;
    if (!WindowFullScreen.isSupported) return false;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return false;
    }
    WindowFullScreen.toggle();
    return true;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
