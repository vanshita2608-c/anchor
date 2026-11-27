import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Thrown when shares can't be combined. [message] is safe to show the user.
class ShareException implements Exception {
  final String message;
  const ShareException(this.message);
  @override
  String toString() => message;
}

/// One share of a split secret.
class SecretShare {
  final int threshold;
  final int index; // x coordinate, 1..255
  final List<int> setId; // 3 random bytes shared by every share of one split
  final Uint8List value; // y coordinates, one per secret byte

  const SecretShare({required this.threshold, required this.index, required this.setId, required this.value});
}

/// Shamir's Secret Sharing over GF(2^8) (the AES field, polynomial 0x11B).
///
/// A secret is split into n shares so that any k of them rebuild it exactly,
/// while k-1 shares reveal nothing at all about it (information-theoretic
/// security, not just "hard to break"). Each secret byte is the constant term
/// of a random degree k-1 polynomial; a share is that polynomial evaluated at x.
class Shamir {
  Shamir._();

  static final List<int> _exp = List.filled(512, 0);
  static final List<int> _log = List.filled(256, 0);
  static bool _ready = false;

  static void _init() {
    if (_ready) return;
    var x = 1;
    for (var i = 0; i < 255; i++) {
      _exp[i] = x;
      _log[x] = i;
      // multiply by the generator 3 in GF(2^8)
      x ^= (x << 1) ^ ((x & 0x80) != 0 ? 0x11B : 0);
      x &= 0xFF;
    }
    for (var i = 255; i < 512; i++) {
      _exp[i] = _exp[i - 255];
    }
    _ready = true;
  }

  static int _mul(int a, int b) => (a == 0 || b == 0) ? 0 : _exp[_log[a] + _log[b]];
  static int _div(int a, int b) {
    if (b == 0) throw ArgumentError('division by zero');
    return a == 0 ? 0 : _exp[(_log[a] + 255 - _log[b]) % 255];
  }

  /// Splits [secret] into [shares] shares, any [threshold] of which recover it.
  static List<SecretShare> split(List<int> secret, {required int threshold, required int shares, Random? random}) {
    if (threshold < 2 || threshold > shares || shares > 255) {
      throw ArgumentError('Need 2 <= threshold <= shares <= 255.');
    }
    _init();
    final rnd = random ?? Random.secure();
    final setId = List<int>.generate(3, (_) => rnd.nextInt(256));
    final values = List.generate(shares, (_) => Uint8List(secret.length));
    for (var b = 0; b < secret.length; b++) {
      final coeffs = [secret[b], for (var i = 1; i < threshold; i++) rnd.nextInt(256)];
      for (var s = 0; s < shares; s++) {
        final x = s + 1;
        var y = 0;
        for (var i = coeffs.length - 1; i >= 0; i--) {
          y = _mul(y, x) ^ coeffs[i]; // Horner's rule
        }
        values[s][b] = y;
      }
    }
    return [
      for (var s = 0; s < shares; s++) SecretShare(threshold: threshold, index: s + 1, setId: setId, value: values[s]),
    ];
  }

  /// Rebuilds the secret from at least `threshold` shares of one split.
  static Uint8List combine(List<SecretShare> shares) {
    if (shares.isEmpty) throw const ShareException('Enter at least one share.');
    _init();
    final first = shares.first;
    for (final s in shares) {
      if (s.threshold != first.threshold || !_sameSet(s.setId, first.setId) || s.value.length != first.value.length) {
        throw const ShareException('These shares come from different splits.');
      }
    }
    final distinct = {for (final s in shares) s.index: s}.values.toList();
    if (distinct.length < first.threshold) {
      throw ShareException('${first.threshold} different shares are needed; you entered ${distinct.length}.');
    }
    final used = distinct.take(first.threshold).toList();
    final secret = Uint8List(first.value.length);
    for (var b = 0; b < secret.length; b++) {
      // Lagrange interpolation at x = 0.
      var acc = 0;
      for (var i = 0; i < used.length; i++) {
        var num = 1, den = 1;
        for (var j = 0; j < used.length; j++) {
          if (i == j) continue;
          num = _mul(num, used[j].index);
          den = _mul(den, used[i].index ^ used[j].index);
        }
        acc ^= _mul(used[i].value[b], _div(num, den));
      }
      secret[b] = acc;
    }
    return secret;
  }

  static bool _sameSet(List<int> a, List<int> b) => a.length == b.length && List.generate(a.length, (i) => a[i] == b[i]).every((x) => x);

  // ------------------------------------------------------------ Text format
  // ANCHOR-SHARE-XXXXX-XXXXX-...  (base32 of: version, threshold, index, set id,
  // value, then a 2-byte SHA-256 checksum that catches typos).

  static const String _prefix = 'ANCHOR-SHARE-';
  static const String _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

  static String encode(SecretShare share) {
    final body = [1, share.threshold, share.index, ...share.setId, ...share.value];
    final check = sha256.convert(body).bytes.sublist(0, 2);
    final text = _base32([...body, ...check]);
    final groups = [for (var i = 0; i < text.length; i += 5) text.substring(i, min(i + 5, text.length))];
    return '$_prefix${groups.join('-')}';
  }

  static SecretShare decode(String input) {
    var text = input.toUpperCase().trim();
    if (text.startsWith(_prefix)) text = text.substring(_prefix.length);
    text = text.replaceAll(RegExp(r'[^A-Z2-7]'), '');
    final List<int> bytes;
    try {
      bytes = _unbase32(text);
    } catch (_) {
      throw const ShareException('That share has characters that don\'t belong in it.');
    }
    if (bytes.length < 9) throw const ShareException('That share is too short.');
    final body = bytes.sublist(0, bytes.length - 2);
    final check = sha256.convert(body).bytes.sublist(0, 2);
    if (check[0] != bytes[bytes.length - 2] || check[1] != bytes[bytes.length - 1]) {
      throw const ShareException('A share has a typo (its checksum doesn\'t match).');
    }
    if (body[0] != 1) throw const ShareException('This share is from a newer version of Anchor.');
    return SecretShare(threshold: body[1], index: body[2], setId: body.sublist(3, 6), value: Uint8List.fromList(body.sublist(6)));
  }

  /// Finds every share in a block of pasted text (one per line, or separated by spaces).
  static List<SecretShare> decodeAll(String text) {
    final matches = RegExp(r'ANCHOR-SHARE-[A-Z2-7-]+', caseSensitive: false).allMatches(text).map((m) => m.group(0)!).toList();
    if (matches.isEmpty) throw const ShareException('No shares found. Each one starts with ANCHOR-SHARE-.');
    return matches.map(decode).toList();
  }

  static String _base32(List<int> bytes) {
    final out = StringBuffer();
    var buffer = 0, bits = 0;
    for (final b in bytes) {
      buffer = (buffer << 8) | b;
      bits += 8;
      while (bits >= 5) {
        out.write(_alphabet[(buffer >> (bits - 5)) & 31]);
        bits -= 5;
      }
    }
    if (bits > 0) out.write(_alphabet[(buffer << (5 - bits)) & 31]);
    return out.toString();
  }

  static List<int> _unbase32(String text) {
    final out = <int>[];
    var buffer = 0, bits = 0;
    for (final c in text.split('')) {
      final v = _alphabet.indexOf(c);
      if (v < 0) throw const FormatException('bad base32');
      buffer = (buffer << 5) | v;
      bits += 5;
      if (bits >= 8) {
        out.add((buffer >> (bits - 8)) & 0xFF);
        bits -= 8;
      }
    }
    return out;
  }

  /// The recovery key ("XXXX-XXXX-...", 32 base32 characters) as 20 bytes, and back.
  static Uint8List recoveryKeyToBytes(String key) =>
      Uint8List.fromList(_unbase32(key.toUpperCase().replaceAll(RegExp(r'[^A-Z2-7]'), '')));

  static String bytesToRecoveryKey(List<int> bytes) {
    final text = _base32(bytes);
    return [for (var i = 0; i < text.length; i += 4) text.substring(i, min(i + 4, text.length))].join('-');
  }
}
