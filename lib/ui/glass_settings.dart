import 'dart:async';

import 'package:glass_ui/glass_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_icons.dart';

const _key = 'multiedy.glass';
Timer? _save;

/// Glass settings (look and motion) of the last run, and saving of new ones.
Future<void> restoreGlassSettings() async {
  final tuning = GlassTuning.instance;
  try {
    final prefs = await SharedPreferences.getInstance();
    final text = prefs.getString(_key);
    if (text != null) tuning.load(text);
    tuning.addListener(() {
      // a slider sends many changes a second
      _save?.cancel();
      _save = Timer(const Duration(milliseconds: 600), () {
        // only what differs: new defaults must reach those who changed nothing
        if (tuning.anyChanged) {
          prefs.setString(_key, tuning.toText(changedOnly: true));
        } else {
          prefs.remove(_key);
        }
      });
    });
  } catch (_) {
    // without the store the settings live until the app is closed
  }
}

void toggleGlassSettings() =>
    GlassTuningHost.open.value = !GlassTuningHost.open.value;

/// Opens the panel with the sliders of the glass.
class GlassTuningButton extends StatelessWidget {
  const GlassTuningButton({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: GlassTuningHost.open,
    builder: (context, open, _) => GlassButton(
      key: const ValueKey('glassSettings'),
      icon: AppIcons.glass,
      tooltip: 'Glass settings',
      active: open,
      onPressed: toggleGlassSettings,
    ),
  );
}
