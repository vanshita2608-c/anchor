/// A saved password. The password itself stays encrypted until the user asks to copy it.
class PasswordItem {
  final String id;
  final String websiteTitle;
  final String username;
  final String category;
  final String accessLevel;
  final int securityScore;
  final String encryptedPassword;
  final String passwordNonce;
  final String passwordMac;
  final DateTime createdAt;

  /// The group this password belongs to, or null for the Personal space.
  final String? familyId;
  final String ownerId;

  /// Version of the group key that encrypted this item (1 for Personal).
  final int keyVersion;

  const PasswordItem({
    required this.id,
    required this.websiteTitle,
    required this.username,
    required this.category,
    required this.accessLevel,
    required this.securityScore,
    required this.encryptedPassword,
    required this.passwordNonce,
    required this.passwordMac,
    required this.createdAt,
    this.familyId,
    this.ownerId = '',
    this.keyVersion = 1,
  });

  String get strengthLabel {
    if (securityScore >= 80) return 'Strong';
    if (securityScore >= 50) return 'Moderate';
    return 'Weak';
  }
}
