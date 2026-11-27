class AuditEntry {
  final String id;
  final String action;
  final DateTime createdAt;

  const AuditEntry({
    required this.id,
    required this.action,
    required this.createdAt,
  });

  static const Map<String, String> _labels = {
    'DOCUMENT_ADDED': 'Document Added',
    'DOCUMENT_OPENED': 'Document File Decrypted',
    'DOCUMENT_DELETED': 'Document Deleted',
    'PASSWORD_ADDED': 'Password Saved',
    'PASSWORD_COPIED': 'Password Copied',
    'PASSWORD_REVEALED': 'Password Revealed',
    'PASSWORD_DELETED': 'Password Deleted',
    'EMERGENCY_CONTACT_ADDED': 'Emergency Contact Added',
    'EMERGENCY_CONTACT_REMOVED': 'Emergency Contact Removed',
    'FAMILY_MEMBER_INVITED': 'Family Member Invited',
    'VAULT_UNLOCKED': 'Vault Unlocked',
    'VAULT_UNLOCKED_BIOMETRIC': 'Vault Unlocked with Face ID',
    'VAULT_RECOVERED': 'Vault Recovered with Recovery Key',
    'MASTER_PASSWORD_CHANGED': 'Master Password Changed',
    'RECOVERY_KEY_CREATED': 'New Recovery Key Created',
    'VAULT_EXPORTED': 'Encrypted Backup Exported',
    'DOCUMENT_EDITED': 'Document Edited',
    'DOCUMENT_MOVED': 'Document Moved to Another Space',
    'PASSWORD_EDITED': 'Password Edited',
    'PASSWORD_MOVED': 'Password Moved to Another Space',
    'EMERGENCY_CONTACT_EDITED': 'Emergency Contact Edited',
    'GROUP_ACCESS_GRANTED': 'Group Access Granted',
    'GROUP_KEY_ROTATED': 'Group Key Rotated',
    'RECOVERY_KEY_SPLIT': 'Recovery Key Split Among Family',
    'BREACH_SCAN': 'Passwords Checked for Breaches',
    'SCREENSHOT_TAKEN': 'Screenshot Taken While Vault Open',
  };

  String get label => _labels[action] ?? action;

  static String timeAgo(DateTime time) {
    final diff = DateTime.now().difference(time.toLocal());
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inHours < 1) return '${diff.inMinutes} min ago';
    if (diff.inDays < 1) return '${diff.inHours} h ago';
    if (diff.inDays == 1) return 'Yesterday';
    return '${diff.inDays} days ago';
  }
}
