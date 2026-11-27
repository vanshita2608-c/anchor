/// A vault document as shown in the app. Sensitive fields (holder name,
/// ID number) are stored encrypted in `document_metadata.encrypted_metadata_blob`.
class DocumentItem {
  final String id;
  final String title;
  final String category;
  final String holderName;
  final String idNumber;
  final DateTime? expiryDate;
  final DateTime createdAt;

  /// Path of the encrypted original in the `vault-documents` bucket, if one was stored.
  final String? filePath;
  final String? mimeType;
  final String? fileNonce;

  /// The group this document belongs to, or null for the Personal space.
  final String? familyId;
  final String ownerId;

  /// Version of the group key that encrypted this item (1 for Personal).
  final int keyVersion;

  bool get hasFile => filePath != null && fileNonce != null;

  const DocumentItem({
    required this.id,
    required this.title,
    required this.category,
    required this.holderName,
    required this.idNumber,
    this.expiryDate,
    required this.createdAt,
    this.filePath,
    this.mimeType,
    this.fileNonce,
    this.familyId,
    this.ownerId = '',
    this.keyVersion = 1,
  });

  int? get daysUntilExpiry {
    if (expiryDate == null) return null;
    final today = DateTime.now();
    return DateTime(expiryDate!.year, expiryDate!.month, expiryDate!.day)
        .difference(DateTime(today.year, today.month, today.day))
        .inDays;
  }

  bool get isExpiringSoon {
    final days = daysUntilExpiry;
    return days != null && days >= 0 && days <= 30;
  }

  bool get isExpired {
    final days = daysUntilExpiry;
    return days != null && days < 0;
  }
}
