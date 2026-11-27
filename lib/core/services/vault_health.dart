/// Vault health shown on Home and in the Security tab, from the user's real data:
/// the average password strength, minus 10 points per expired document.
class VaultHealth {
  VaultHealth._();

  /// Returns 0-100, or null when the vault has nothing to score yet.
  static int? score({required List<int> passwordScores, required int documentCount, required int expiredDocuments}) {
    if (passwordScores.isEmpty && documentCount == 0) return null;
    final base = passwordScores.isEmpty
        ? 100
        : passwordScores.reduce((a, b) => a + b) ~/ passwordScores.length;
    return (base - expiredDocuments * 10).clamp(0, 100);
  }

  static String label(int score) {
    if (score >= 80) return 'Excellent';
    if (score >= 60) return 'Good';
    return 'Needs Attention';
  }
}
