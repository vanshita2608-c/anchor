import 'dart:math';

/// Result of estimating how hard a password is to guess.
class StrengthEstimate {
  /// Effective entropy in bits (log2 of the number of guesses needed).
  final double bits;

  /// Expected time to crack offline at [guessesPerSecond].
  final Duration? crackTime;
  final String crackTimeLabel;
  final String verdict;
  final List<String> warnings;

  const StrengthEstimate({
    required this.bits,
    required this.crackTime,
    required this.crackTimeLabel,
    required this.verdict,
    required this.warnings,
  });

  /// 0..1 for a progress bar (80 bits or more counts as full).
  double get meter => (bits / 80).clamp(0, 1).toDouble();
}

/// Estimates password strength from Shannon entropy, with penalties for the
/// patterns attackers try first (common passwords, repeats, sequences, years,
/// keyboard runs). Crack time assumes an offline attack by a single modern GPU
/// rig at 10 billion guesses per second against a fast hash.
class PasswordStrength {
  PasswordStrength._();

  static const double guessesPerSecond = 1e10;

  static const _common = [
    'password', 'passw0rd', '123456', 'qwerty', 'letmein', 'welcome', 'admin', 'iloveyou', 'monkey',
    'dragon', 'football', 'cricket', 'india', 'abc123', 'login', 'master', 'sunshine', 'princess',
  ];
  static const _keyboardRows = ['qwertyuiop', 'asdfghjkl', 'zxcvbnm', '1234567890'];

  static StrengthEstimate estimate(String password) {
    if (password.isEmpty) {
      return const StrengthEstimate(bits: 0, crackTime: Duration.zero, crackTimeLabel: 'instantly', verdict: 'Empty', warnings: []);
    }
    final warnings = <String>[];

    // Character pool actually used.
    var pool = 0;
    if (RegExp(r'[a-z]').hasMatch(password)) pool += 26;
    if (RegExp(r'[A-Z]').hasMatch(password)) pool += 26;
    if (RegExp(r'[0-9]').hasMatch(password)) pool += 10;
    if (RegExp(r'[^A-Za-z0-9]').hasMatch(password)) pool += 33;
    var bits = password.length * log(pool) / ln2;

    final lower = password.toLowerCase();
    for (final word in _common) {
      if (lower.contains(word)) {
        // A known word costs ~log2(list size) guesses instead of per-letter entropy.
        bits -= word.length * log(pool) / ln2 - 10;
        warnings.add('Contains "$word", one of the most-used passwords');
        break;
      }
    }
    if (RegExp(r'(.)\1{2,}').hasMatch(password)) {
      bits -= 8;
      warnings.add('Repeated characters');
    }
    if (_hasSequence(lower)) {
      bits -= 10;
      warnings.add('Sequence like "abc" or "123" or a keyboard row');
    }
    if (RegExp(r'(19|20)\d\d').hasMatch(password)) {
      bits -= 6;
      warnings.add('Contains a year');
    }
    if (password.length < 8) warnings.add('Shorter than 8 characters');

    bits = max(bits, 1);
    final seconds = pow(2, bits) / 2 / guessesPerSecond; // on average, half the space is searched
    final crack = seconds > 1e15 ? null : Duration(microseconds: (seconds * 1e6).round());

    final verdict = bits < 28
        ? 'Very weak'
        : bits < 40
            ? 'Weak'
            : bits < 60
                ? 'Fair'
                : bits < 80
                    ? 'Strong'
                    : 'Very strong';
    return StrengthEstimate(bits: bits, crackTime: crack, crackTimeLabel: _human(seconds.toDouble()), verdict: verdict, warnings: warnings);
  }

  static bool _hasSequence(String s) {
    for (var i = 0; i + 3 <= s.length; i++) {
      final a = s.codeUnitAt(i), b = s.codeUnitAt(i + 1), c = s.codeUnitAt(i + 2);
      if ((b - a == 1 && c - b == 1) || (a - b == 1 && b - c == 1)) return true;
      final chunk = s.substring(i, i + 3);
      if (_keyboardRows.any((row) => row.contains(chunk))) return true;
    }
    return false;
  }

  static String _human(double seconds) {
    if (seconds < 1) return 'instantly';
    const units = <(String, double)>[
      ('second', 1),
      ('minute', 60),
      ('hour', 3600),
      ('day', 86400),
      ('year', 31557600),
      ('century', 3155760000),
    ];
    if (seconds >= 3155760000 * 1e6) return 'longer than the age of the universe';
    var (name, size) = units.first;
    for (final u in units) {
      if (seconds >= u.$2) (name, size) = u;
    }
    final n = (seconds / size).floor();
    if (name == 'century' && n >= 1000) {
      final millions = n / 10000;
      return millions >= 1 ? '${millions.toStringAsFixed(0)} million years' : '${n ~/ 10} thousand years';
    }
    final plural = name == 'century' ? 'centuries' : '${name}s';
    return '$n ${n == 1 ? name : plural}';
  }
}
