import 'package:flutter/foundation.dart';
import 'package:glass_ui/glass_ui.dart' show WidthClass;
import 'package:shared_preferences/shared_preferences.dart';

/// The tools panel of one width class: open or not, and whether it stays open
/// after a tool is picked.
typedef ToolbarState = ({bool open, bool pinned});

/// Remembers the state of the tools panel, apart for each width class.
class ToolbarPrefs extends ChangeNotifier {
  ToolbarPrefs._();
  static final instance = ToolbarPrefs._();

  final _saved = <WidthClass, ToolbarState>{};

  /// Wide windows start with the panel open and pinned.
  static ToolbarState defaults(WidthClass w) =>
      (open: w == WidthClass.wide, pinned: w == WidthClass.wide);

  ToolbarState of(WidthClass w) => _saved[w] ?? defaults(w);

  void update(WidthClass w, {bool? open, bool? pinned}) {
    final old = of(w);
    final next = (open: open ?? old.open, pinned: pinned ?? old.pinned);
    if (next == old) return;
    _saved[w] = next;
    notifyListeners();
    _save(w, next);
  }

  @visibleForTesting
  void reset() => _saved.clear();

  static String _key(WidthClass w) => 'multiedy.toolbar.${w.name}';

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final w in WidthClass.values) {
        final v = prefs.getStringList(_key(w));
        if (v == null) continue;
        _saved[w] = (open: v.contains('open'), pinned: v.contains('pinned'));
      }
    } catch (_) {
      // defaults
    }
  }

  Future<void> _save(WidthClass w, ToolbarState s) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_key(w), [
        if (s.open) 'open',
        if (s.pinned) 'pinned',
      ]);
    } catch (_) {
      // not critical
    }
  }
}
