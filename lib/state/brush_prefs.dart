import 'package:shared_preferences/shared_preferences.dart';

/// How finger and pen drive the brush, eraser and clone stamp. Kept between
/// runs of the app.
class BrushPrefs {
  BrushPrefs._();
  static final BrushPrefs instance = BrushPrefs._();

  /// Pen pressure changes the size / the opacity.
  bool pressureSize = true;
  bool pressureOpacity = true;

  /// A tilted pen paints wider.
  bool tiltWidth = false;

  /// Only the pen paints; one finger moves the picture.
  bool penOnly = false;

  /// Clone stamp by finger: the brush floats above the finger, so the sample
  /// in it stays visible. Off by default: the stamp samples and paints exactly
  /// where the screen is touched.
  bool aboveFinger = false;

  Map<String, bool> get _all => {
    'pressureSize': pressureSize,
    'pressureOpacity': pressureOpacity,
    'tiltWidth': tiltWidth,
    'penOnly': penOnly,
    // not 'aboveFinger': 1.0.0+13 saved that as true without being asked
    'stampAboveFinger': aboveFinger,
  };

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      bool read(String key, bool old) =>
          prefs.getBool('multiedy.brush.$key') ?? old;
      pressureSize = read('pressureSize', pressureSize);
      pressureOpacity = read('pressureOpacity', pressureOpacity);
      tiltWidth = read('tiltWidth', tiltWidth);
      penOnly = read('penOnly', penOnly);
      aboveFinger = read('stampAboveFinger', aboveFinger);
    } catch (_) {
      // defaults
    }
  }

  Future<void> save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final MapEntry(:key, :value) in _all.entries) {
        await prefs.setBool('multiedy.brush.$key', value);
      }
    } catch (_) {
      // not critical
    }
  }
}
