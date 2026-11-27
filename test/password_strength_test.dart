import 'package:anchor/core/security/password_strength.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('common and patterned passwords are cracked almost instantly', () {
    for (final p in ['password123', '123456', 'qwerty2024', 'aaaaaa']) {
      final e = PasswordStrength.estimate(p);
      expect(e.bits, lessThan(40), reason: p);
      expect(e.verdict, anyOf('Very weak', 'Weak'), reason: p);
    }
    expect(PasswordStrength.estimate('password123').warnings.first, contains('password'));
  });

  test('a generated 20-character password would take longer than the universe has existed', () {
    final e = PasswordStrength.estimate(r'eislJ@82xGPblobIhGmL');
    expect(e.bits, greaterThan(120));
    expect(e.verdict, 'Very strong');
    expect(e.crackTimeLabel, 'longer than the age of the universe');
  });

  test('longer is stronger, and the time label reads naturally', () {
    final short = PasswordStrength.estimate('Tiger7!');
    final long = PasswordStrength.estimate('Tiger7!Lotus#Moon');
    expect(long.bits, greaterThan(short.bits));
    print('Tiger7! -> ${short.bits.toStringAsFixed(1)} bits, ${short.crackTimeLabel}');
    print('Tiger7!Lotus#Moon -> ${long.bits.toStringAsFixed(1)} bits, ${long.crackTimeLabel}');
    expect(short.crackTimeLabel, isNot('instantly'));
  });
}
