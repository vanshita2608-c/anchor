import 'dart:math';
import 'dart:typed_data';

import 'package:anchor/core/security/shamir.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const recoveryKey = 'AQT7-533Z-IJ3C-XK2F-X3GN-S5FS-ZNNF-BSCC';
  final secret = Shamir.recoveryKeyToBytes(recoveryKey);

  test('a recovery key converts to 20 bytes and back exactly', () {
    expect(secret, hasLength(20));
    expect(Shamir.bytesToRecoveryKey(secret), recoveryKey);
  });

  test('every 3 of 5 shares rebuild the key; the order does not matter', () {
    final shares = Shamir.split(secret, threshold: 3, shares: 5);
    var combos = 0;
    for (var a = 0; a < 5; a++) {
      for (var b = a + 1; b < 5; b++) {
        for (var c = b + 1; c < 5; c++) {
          expect(Shamir.combine([shares[c], shares[a], shares[b]]), secret);
          combos++;
        }
      }
    }
    expect(combos, 10);
    expect(Shamir.combine(shares), secret, reason: 'more than enough also works');
  });

  test('fewer shares than the threshold are refused', () {
    final shares = Shamir.split(secret, threshold: 3, shares: 5);
    expect(() => Shamir.combine(shares.take(2).toList()), throwsA(isA<ShareException>()));
    expect(() => Shamir.combine([shares[0], shares[0], shares[1]]), throwsA(isA<ShareException>()), reason: 'duplicates do not count');
  });

  test('threshold - 1 shares say nothing: they fit every possible secret equally', () {
    // With k = 2, one share's byte is uniformly random whatever the secret is.
    final rnd = Random(42);
    final counts = List.filled(256, 0);
    for (var i = 0; i < 25600; i++) {
      final share = Shamir.split([0x41], threshold: 2, shares: 2, random: rnd).first;
      counts[share.value[0]]++;
    }
    expect(counts.reduce(min), greaterThan(50));
    expect(counts.reduce(max), lessThan(160));
  });

  test('shares survive the text format, including lower case and extra spaces', () {
    final shares = Shamir.split(secret, threshold: 2, shares: 3);
    final text = Shamir.encode(shares[2]);
    expect(text, startsWith('ANCHOR-SHARE-'));
    final pasted = 'Share from Mom:\n  ${Shamir.encode(shares[0]).toLowerCase()}  \nand ${Shamir.encode(shares[2])}';
    expect(Shamir.combine(Shamir.decodeAll(pasted)), secret);
  });

  test('a typo is caught by the checksum', () {
    final text = Shamir.encode(Shamir.split(secret, threshold: 2, shares: 2).first);
    final i = text.length - 3;
    final typo = text.substring(0, i) + (text[i] == 'A' ? 'B' : 'A') + text.substring(i + 1);
    expect(() => Shamir.decode(typo), throwsA(isA<ShareException>()));
  });

  test('shares from two different splits cannot be mixed', () {
    final one = Shamir.split(secret, threshold: 2, shares: 3);
    final two = Shamir.split(secret, threshold: 2, shares: 3);
    expect(() => Shamir.combine([one[0], two[1]]), throwsA(isA<ShareException>()));
  });

  test('works for any secret length and threshold', () {
    final rnd = Random(7);
    for (final (k, n) in [(2, 2), (2, 8), (5, 5), (4, 7)]) {
      final s = Uint8List.fromList(List.generate(32, (_) => rnd.nextInt(256)));
      final shares = Shamir.split(s, threshold: k, shares: n)..shuffle(rnd);
      expect(Shamir.combine(shares.take(k).toList()), s, reason: '$k of $n');
    }
  });
}
