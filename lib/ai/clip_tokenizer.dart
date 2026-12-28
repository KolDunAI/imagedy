import 'dart:convert';

/// Byte-level BPE tokenizer of CLIP, the text part of Stable Diffusion: turns
/// a prompt into the 77 token ids its text encoder expects. Read from the
/// model's `vocab.json` and `merges.txt`.
class ClipTokenizer {
  ClipTokenizer(this._vocab, List<String> merges)
    : _ranks = {for (final (i, m) in merges.indexed) m: i};

  factory ClipTokenizer.parse(String vocabJson, String mergesText) =>
      ClipTokenizer(
        (jsonDecode(vocabJson) as Map).cast<String, int>(),
        [
          for (final line in const LineSplitter().convert(mergesText))
            if (line.trim().isNotEmpty && !line.startsWith('#version'))
              line.trim(),
          // the original file lists more merges than CLIP has tokens for
        ].take(49152 - 256 - 2).toList(),
      );

  static const length = 77;
  static const start = 49406;
  static const end = 49407;

  final Map<String, int> _vocab;

  /// "left right" → priority of the merge, lower first.
  final Map<String, int> _ranks;

  static final _word = RegExp(
    r"<\|startoftext\|>|<\|endoftext\|>|'s|'t|'re|'ve|'m|'ll|'d"
    r'|\p{L}+|\p{N}|[^\s\p{L}\p{N}]+',
    unicode: true,
    caseSensitive: false,
  );

  /// GPT-2 byte alphabet: printable bytes stand for themselves, the others
  /// for characters from 256 on.
  static final List<String> _bytes = () {
    bool plain(int b) =>
        b >= 33 && b <= 126 || b >= 161 && b <= 172 || b >= 174;
    var next = 256;
    return [
      for (var b = 0; b < 256; b++) String.fromCharCode(plain(b) ? b : next++),
    ];
  }();

  /// [length] ids: start, the words, end, then [pad] (Stable Diffusion 1
  /// pads with [end], 2 with 0). A longer prompt is cut.
  List<int> encode(String text, {int pad = end}) {
    final ids = <int>[];
    for (final m in _word.allMatches(text.toLowerCase())) {
      final chars = [for (final b in utf8.encode(m[0]!)) _bytes[b]];
      for (final part in _merge(chars)) {
        ids.add(_vocab[part] ?? end);
      }
    }
    final used = ids.take(length - 2).toList();
    return [start, ...used, end, ...List.filled(length - 2 - used.length, pad)];
  }

  List<String> _merge(List<String> chars) {
    final parts = [...chars]..last += '</w>';
    while (parts.length > 1) {
      var best = -1, bestRank = 1 << 30;
      for (var i = 0; i < parts.length - 1; i++) {
        final rank = _ranks['${parts[i]} ${parts[i + 1]}'];
        if (rank != null && rank < bestRank) {
          best = i;
          bestRank = rank;
        }
      }
      if (best < 0) break;
      parts[best] += parts.removeAt(best + 1);
    }
    return parts;
  }
}
