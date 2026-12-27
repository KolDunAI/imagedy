import 'dart:convert';

/// Minimal CLIP tokenizer for Stable Diffusion 1.5.
///
/// Converts a text prompt to the 77 token ids expected by `text_encoder.onnx`.
/// Implements byte-level BPE (same algorithm as GPT-2 / CLIP).
///
/// The vocab (`vocab.json`) and merges (`merges.txt`) files are small
/// (~1 MB total) and are downloaded together with the SD model components;
/// they are not bundled in the APK.
class ClipTokenizer {
  ClipTokenizer(this._vocab, this._merges) {
    _buildMergeRanks();
  }

  final Map<String, int> _vocab;
  final List<String> _merges;
  final Map<List<int>, int> _mergeRanks = {};

  static const int _sot = 49406; // start of text
  static const int _eot = 49407; // end of text

  // Map every byte to a unicode char (standard GPT-2 byte encoder).
  static final List<int> _byteEncoder = _buildByteEncoder();
  static final Map<int, int> _byteDecoder = _buildByteDecoder();

  static List<int> _buildByteEncoder() {
    final bs = <int>[];
    // printable ASCII 33..126 first, then the remaining byte values
    for (var i = 33; i <= 126; i++) bs.add(i);
    for (var i = 0; i < 256; i++) {
      if (!bs.contains(i)) bs.add(i);
    }
    // map each byte value to a distinct unicode code point >= 256
    return List<int>.generate(256, (i) => 256 + i);
  }

  static Map<int, int> _buildByteDecoder() {
    final m = <int, int>{};
    for (var i = 0; i < 256; i++) {
      m[256 + i] = i;
    }
    return m;
  }

  void _buildMergeRanks() {
    for (var i = 0; i < _merges.length; i++) {
      final parts = _merges[i].split(' ');
      if (parts.length == 2) {
        final a = _vocab[parts[0]] ?? -1;
        final b = _vocab[parts[1]] ?? -1;
        if (a >= 0 && b >= 0) _mergeRanks[[a, b]] = i;
      }
    }
  }

  /// Encode [text] to [maxLength] token ids including SOT/EOT.
  List<int> encode(String text, {int maxLength = 77}) {
    final bpeEncoded = _bpeEncode(text);
    final ids = <int>[_sot];
    ids.addAll(bpeEncoded.take(maxLength - 2));
    ids.add(_eot);
    while (ids.length < maxLength) ids.add(0);
    return ids.sublist(0, maxLength);
  }

  List<int> _bpeEncode(String text) {
    final bytes = utf8.encode(text);
    final words = <List<int>>[];
    var current = <int>[];
    for (final b in bytes) {
      if (b == 0x20) {
        if (current.isNotEmpty) words.add(current);
        current = [];
      } else {
        final ch = String.fromCharCode(_byteEncoder[b]);
        final vid = _vocab[ch];
        current.add(vid ?? b);
      }
    }
    if (current.isNotEmpty) words.add(current);

    final out = <int>[];
    for (final word in words) {
      out.addAll(_bpeWord(word));
    }
    return out;
  }

  List<int> _bpeWord(List<int> word) {
    if (word.length <= 1) return List<int>.from(word);
    var w = List<int>.from(word);
    while (true) {
      int? bestRank;
      int? bestIdx;
      for (var i = 0; i < w.length - 1; i++) {
        final rank = _mergeRanks[[w[i], w[i + 1]]];
        if (rank != null && (bestRank == null || rank < bestRank)) {
          bestRank = rank;
          bestIdx = i;
        }
      }
      if (bestIdx == null) break;
      final a = _byteDecoder[w[bestIdx]] ?? w[bestIdx];
      final b = _byteDecoder[w[bestIdx + 1]] ?? w[bestIdx + 1];
      final merged = _vocab[String.fromCharCodes([a, b])];
      final replacement = merged ?? w[bestIdx];
      w = [...w.sublist(0, bestIdx), replacement, ...w.sublist(bestIdx + 2)];
    }
    return w;
  }

  /// Decode token ids back to text (best effort).
  String decode(List<int> ids) {
    final chars = <String>[];
    for (final id in ids) {
      if (id == _sot || id == _eot || id == 0) continue;
      final ch = _vocab.entries
          .firstWhere(
            (e) => e.value == id,
            orElse: () => const MapEntry('', -1),
          )
          .key;
      if (ch.isNotEmpty) chars.add(ch);
    }
    var s = chars.join();
    final out = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      final cp = s.codeUnitAt(i);
      if (cp >= 256 && cp < 512) {
        out.writeCharCode(_byteDecoder[cp] ?? cp);
      } else {
        out.writeCharCode(cp);
      }
    }
    return out.toString();
  }

  /// Load vocab.json (token -> id map) from a JSON string.
  static Map<String, int> loadVocab(String json) {
    final decoded = jsonDecode(json) as Map;
    return decoded.map((k, v) => MapEntry(k as String, v as int));
  }

  /// Load merges.txt: skip the header version line, each remaining line is
  /// "token1 token2".
  static List<String> loadMerges(String text) {
    final lines = text.split('\n');
    final out = <String>[];
    var started = false;
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed == '#version: 0.2') {
        started = true;
        continue;
      }
      if (!started) continue;
      if (trimmed.isEmpty) continue;
      out.add(trimmed);
    }
    return out;
  }
}
