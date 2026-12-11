import 'dart:convert';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/audit_entry.dart';
import '../models/document_item.dart';
import '../models/emergency_contact.dart';
import '../models/password_item.dart';
import '../security/audit_chain.dart';
import '../security/crypto_engine.dart';
import '../security/key_hierarchy_manager.dart';
import 'current_user.dart';
import 'expiry_reminder_service.dart';
import 'group_service.dart';
import 'activity_service.dart';
import 'profile_service.dart';

/// Reads and writes vault data in Supabase.
///
/// Every item lives in one space: Personal (encrypted with the user's vault
/// key) or one group (encrypted with that group's key). Titles, usernames,
/// holder names, ID numbers, passwords, files and contact details are all
/// encrypted on the device; Supabase sees ciphertext plus the category and
/// expiry date (which reminders need).
///
/// Listeners are notified after every change so screens can refresh.
class VaultRepository extends ChangeNotifier {
  static final VaultRepository _instance = VaultRepository._internal();
  factory VaultRepository() => _instance;
  VaultRepository._internal();

  SupabaseClient get _db => Supabase.instance.client;
  GroupService get _groups => GroupService();

  String get _uid {
    final uid = CurrentUser.id;
    if (uid == null) throw StateError('Not signed in.');
    return uid;
  }

  SecretKey get _vek => _groups.keyForSpace(null);

  /// Tells listening screens to reload (e.g. after switching space).
  void refresh() => notifyListeners();

  Future<String> _sealBlob(Map<String, dynamic> data, SecretKey key) async {
    final box = await CryptoEngine.encryptString(plaintext: jsonEncode(data), secretKey: key);
    return jsonEncode(box);
  }

  Future<Map<String, dynamic>?> _openBlob(String? blob, SecretKey key) async {
    if (blob == null || blob.isEmpty) return null;
    try {
      final box = Map<String, dynamic>.from(jsonDecode(blob) as Map);
      final plain = await CryptoEngine.decryptString(
        ciphertextBase64: box['ciphertext'] as String,
        nonceBase64: box['nonce'] as String,
        macBase64: box['mac'] as String,
        secretKey: key,
      );
      return Map<String, dynamic>.from(jsonDecode(plain) as Map);
    } catch (e) {
      debugPrint('Vault decrypt notice: $e');
      return null;
    }
  }

  Future<String> _openText(String? stored, SecretKey key) async {
    try {
      return await CryptoEngine.openField(stored, key);
    } catch (e) {
      debugPrint('Field decrypt notice: $e');
      return 'Unreadable item';
    }
  }

  /// Rows of [table] in [spaceId]: the user's own Personal rows, or every row of the group.
  PostgrestFilterBuilder<List<Map<String, dynamic>>> _inSpace(
    PostgrestFilterBuilder<List<Map<String, dynamic>>> query,
    String? spaceId,
  ) {
    return spaceId == null ? query.eq('owner_id', _uid).isFilter('family_id', null) : query.eq('family_id', spaceId);
  }

  static String _isoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  // ---------------------------------------------------------------- Documents

  static const String _bucket = 'vault-documents';
  static const String _docColumns = 'id, owner_id, family_id, key_version, title, category, created_at, encrypted_file_path, mime_type, '
      'encryption_nonce, document_metadata(expiry_date, encrypted_metadata_blob)';

  /// Documents in the current space (or [spaceId] when given).
  Future<List<DocumentItem>> fetchDocuments({String? spaceId, bool currentSpace = true}) async {
    final space = currentSpace ? _groups.currentSpaceId : spaceId;
    _groups.keyForSpace(space); // fails early if this space is still locked for us
    final rows = await _inSpace(_db.from('documents').select(_docColumns), space).order('created_at', ascending: false);
    return [for (final row in rows) await _documentFromRow(row)];
  }

  /// Each row is decrypted with the key version recorded on it.
  SecretKey _rowKey(Map<String, dynamic> row) =>
      _groups.keyForItem(row['family_id'] as String?, row['key_version'] as int? ?? 1);

  Future<DocumentItem> _documentFromRow(Map<String, dynamic> row) async {
    final key = _rowKey(row);
    final rawMeta = row['document_metadata'];
    final meta = rawMeta is List ? (rawMeta.isEmpty ? null : rawMeta.first) : rawMeta;
    final details = await _openBlob(meta?['encrypted_metadata_blob'] as String?, key);
    final expiry = meta?['expiry_date'] as String?;
    return DocumentItem(
      id: row['id'] as String,
      title: await _openText(row['title'] as String?, key),
      category: row['category'] as String,
      holderName: details?['holder_name'] as String? ?? '',
      idNumber: details?['id_number'] as String? ?? '',
      expiryDate: expiry != null ? DateTime.parse(expiry) : null,
      createdAt: DateTime.parse(row['created_at'] as String),
      filePath: row['encrypted_file_path'] as String?,
      mimeType: row['mime_type'] as String?,
      fileNonce: row['encryption_nonce'] as String?,
      familyId: row['family_id'] as String?,
      ownerId: row['owner_id'] as String? ?? '',
      keyVersion: row['key_version'] as int? ?? 1,
    );
  }

  void _refreshReminders() {
    fetchAllExpiryDates()
        .then(ExpiryReminderService.instance.reschedule)
        .catchError((Object e) {
      debugPrint('Reminder refresh notice: $e');
      return 0;
    });
  }

  /// Expiry dates of every document the user can see, in every space. Dates are
  /// stored unencrypted, so this works even for groups awaiting access.
  Future<List<DateTime>> fetchAllExpiryDates() async {
    final spaces = <String?>[null, ..._groups.groups.map((g) => g.id)];
    final dates = <DateTime>[];
    for (final space in spaces) {
      final rows = await _inSpace(_db.from('documents').select('id, document_metadata(expiry_date)'), space);
      for (final row in rows) {
        final raw = row['document_metadata'];
        final meta = raw is List ? (raw.isEmpty ? null : raw.first) : raw;
        final expiry = meta?['expiry_date'] as String?;
        if (expiry != null) dates.add(DateTime.parse(expiry));
      }
    }
    return dates;
  }

  /// Saves a document in the current space (or [spaceId]). When [fileBytes]
  /// are given, the original file is encrypted on the device and uploaded.
  ///
  /// Returns false if the details were saved but the file upload failed.
  Future<bool> addDocument({
    required String title,
    required String category,
    String holderName = '',
    String idNumber = '',
    DateTime? expiryDate,
    Uint8List? fileBytes,
    String? mimeType,
    String? spaceId,
    bool currentSpace = true,
  }) async {
    final space = currentSpace ? _groups.currentSpaceId : spaceId;
    final key = _groups.keyForSpace(space);
    await ProfileService.ensureProfile();
    final blob = await _sealBlob({'holder_name': holderName, 'id_number': idNumber}, key);

    final inserted = await _db
        .from('documents')
        .insert({
          'owner_id': _uid,
          'family_id': space,
          'key_version': _groups.currentKeyVersion(space),
          'title': await CryptoEngine.sealField(title, key),
          'category': category,
        })
        .select('id');
    final docId = inserted.first['id'] as String;

    try {
      await _db.from('document_metadata').insert({
        'document_id': docId,
        'expiry_date': expiryDate != null ? _isoDate(expiryDate) : null,
        'encrypted_metadata_blob': blob,
      });
    } catch (_) {
      await _db.from('documents').delete().eq('id', docId);
      rethrow;
    }

    var fileSaved = true;
    if (fileBytes != null && fileBytes.isNotEmpty) {
      fileSaved = await _attachFile(docId, space, key, fileBytes, mimeType ?? 'application/octet-stream', _groups.currentKeyVersion(space));
    }

    await _log('DOCUMENT_ADDED', 'DOCUMENT', docId);
    await ActivityService().record(space, 'ITEM_ADDED', itemType: 'DOCUMENT', itemId: docId, title: title);
    _refreshReminders();
    return fileSaved;
  }

  /// Personal files live under `<user id>/`, group files under `family/<group id>/`,
  /// matching the storage policies in migrations 007 and 008.
  /// Files re-encrypted by a key rotation get a new name (`.v2`, ...), so the
  /// old copy stays readable until the row points at the new one.
  String _filePath(String docId, String? space, [int version = 1]) =>
      (space == null ? '$_uid/$docId' : 'family/$space/$docId') + (version > 1 ? '.v$version' : '');

  Future<bool> _attachFile(String docId, String? space, SecretKey key, Uint8List bytes, String mimeType, int version) async {
    final path = _filePath(docId, space, version);
    try {
      final enc = await CryptoEngine.encryptBytes(bytes, key);
      // The bucket only accepts image/PDF content types, so the ciphertext is
      // uploaded under the original type. Storage never sees the plaintext.
      await _db.storage.from(_bucket).uploadBinary(
            path,
            enc.sealed,
            fileOptions: FileOptions(contentType: mimeType, upsert: true),
          );
      await _db.from('documents').update({
        'encrypted_file_path': path,
        'file_size_bytes': bytes.length,
        'mime_type': mimeType,
        'encryption_nonce': enc.nonce,
      }).eq('id', docId);
      return true;
    } catch (e) {
      debugPrint('Document file upload notice: $e');
      return false;
    }
  }

  /// Downloads and decrypts the original file of [doc].
  Future<Uint8List> downloadDocumentFile(DocumentItem doc) async {
    if (!doc.hasFile) throw StateError('This document has no stored file.');
    final sealed = await _db.storage.from(_bucket).download(doc.filePath!);
    final clear = await CryptoEngine.decryptBytes(sealed, doc.fileNonce!, _groups.keyForItem(doc.familyId, doc.keyVersion));
    await _log('DOCUMENT_OPENED', 'DOCUMENT', doc.id);
    return clear;
  }

  /// Saves edits to [doc]. Passing a different [moveToSpace] re-encrypts the
  /// document (and its file) with the new space's key and moves it there.
  Future<void> updateDocument(
    DocumentItem doc, {
    required String title,
    required String category,
    required String holderName,
    required String idNumber,
    DateTime? expiryDate,
    String? moveToSpace,
    bool move = false,
  }) async {
    final target = move ? moveToSpace : doc.familyId;
    final key = _groups.keyForSpace(target);
    final version = _groups.currentKeyVersion(target);
    final changes = <String, dynamic>{
      'title': await CryptoEngine.sealField(title, key),
      'category': category,
      'family_id': target,
      'key_version': version,
    };

    if ((target != doc.familyId || doc.keyVersion != version) && doc.hasFile) {
      final clear = await downloadDocumentFile(doc);
      final enc = await CryptoEngine.encryptBytes(clear, key);
      final newPath = _filePath(doc.id, target, version);
      await _db.storage.from(_bucket).uploadBinary(
            newPath,
            enc.sealed,
            fileOptions: FileOptions(contentType: doc.mimeType ?? 'application/octet-stream', upsert: true),
          );
      changes['encrypted_file_path'] = newPath;
      changes['encryption_nonce'] = enc.nonce;
    }

    await _db.from('documents').update(changes).eq('id', doc.id);
    await _db.from('document_metadata').update({
      'expiry_date': expiryDate != null ? _isoDate(expiryDate) : null,
      'encrypted_metadata_blob': await _sealBlob({'holder_name': holderName, 'id_number': idNumber}, key),
    }).eq('document_id', doc.id);

    if (changes.containsKey('encrypted_file_path') && doc.filePath != changes['encrypted_file_path']) {
      try {
        await _db.storage.from(_bucket).remove([doc.filePath!]);
      } catch (e) {
        debugPrint('Old file cleanup notice: $e');
      }
    }
    await _log(target != doc.familyId ? 'DOCUMENT_MOVED' : 'DOCUMENT_EDITED', 'DOCUMENT', doc.id);
    await _recordChange(doc.familyId, target, 'DOCUMENT', doc.id, title);
    _refreshReminders();
  }

  /// Tells group members about an edit, or a move between spaces.
  Future<void> _recordChange(String? from, String? to, String itemType, String id, String title) async {
    final activity = ActivityService();
    if (from == to) return activity.record(to, 'ITEM_EDITED', itemType: itemType, itemId: id, title: title);
    await activity.record(from, 'ITEM_MOVED_OUT', itemType: itemType, itemId: id, title: title);
    await activity.record(to, 'ITEM_MOVED_IN', itemType: itemType, itemId: id, title: title);
  }

  Future<void> deleteDocument(DocumentItem doc) async {
    if (doc.filePath != null) {
      try {
        await _db.storage.from(_bucket).remove([doc.filePath!]);
      } catch (e) {
        debugPrint('Document file delete notice: $e');
      }
    }
    await _db.from('documents').delete().eq('id', doc.id);
    await _log('DOCUMENT_DELETED', 'DOCUMENT', doc.id);
    await ActivityService().record(doc.familyId, 'ITEM_DELETED', itemType: 'DOCUMENT', itemId: doc.id, title: doc.title);
    _refreshReminders();
  }

  // ---------------------------------------------------------------- Passwords

  Future<List<PasswordItem>> fetchPasswords({String? spaceId, bool currentSpace = true}) async {
    final space = currentSpace ? _groups.currentSpaceId : spaceId;
    _groups.keyForSpace(space); // fails early if this space is still locked for us
    final rows = await _inSpace(
      _db.from('password_items').select('id, owner_id, family_id, key_version, website_title, username, category, access_level, '
          'security_score_rating, encrypted_password, password_nonce, password_mac, created_at'),
      space,
    ).order('created_at', ascending: false);

    return [
      for (final row in rows)
        PasswordItem(
          id: row['id'] as String,
          websiteTitle: await _openText(row['website_title'] as String?, _rowKey(row)),
          username: await _openText(row['username'] as String?, _rowKey(row)),
          category: row['category'] as String? ?? 'General',
          accessLevel: space == null ? 'Only Me' : _groups.groupById(space)?.name ?? 'Group',
          securityScore: row['security_score_rating'] as int? ?? 0,
          encryptedPassword: row['encrypted_password'] as String,
          passwordNonce: row['password_nonce'] as String,
          passwordMac: row['password_mac'] as String? ?? '',
          createdAt: DateTime.parse(row['created_at'] as String),
          familyId: row['family_id'] as String?,
          ownerId: row['owner_id'] as String? ?? '',
          keyVersion: row['key_version'] as int? ?? 1,
        ),
    ];
  }

  Future<Map<String, dynamic>> _passwordColumns({
    required String websiteTitle,
    required String username,
    required String password,
    required String category,
    required String? space,
  }) async {
    final key = _groups.keyForSpace(space);
    final box = await CryptoEngine.encryptString(plaintext: password, secretKey: key);
    return {
      'family_id': space,
      'key_version': _groups.currentKeyVersion(space),
      'website_title': await CryptoEngine.sealField(websiteTitle, key),
      'username': await CryptoEngine.sealField(username, key),
      'encrypted_password': box['ciphertext'],
      'password_nonce': box['nonce'],
      'password_mac': box['mac'],
      'category': category,
      'access_level': space == null ? 'Only Me' : 'Group',
      'security_score_rating': scorePassword(password),
    };
  }

  Future<void> addPassword({
    required String websiteTitle,
    required String username,
    required String password,
    required String category,
    String? spaceId,
    bool currentSpace = true,
  }) async {
    final space = currentSpace ? _groups.currentSpaceId : spaceId;
    await ProfileService.ensureProfile();
    final inserted = await _db.from('password_items').insert({
      'owner_id': _uid,
      ...await _passwordColumns(
        websiteTitle: websiteTitle,
        username: username,
        password: password,
        category: category,
        space: space,
      ),
    }).select('id');
    await _log('PASSWORD_ADDED', 'PASSWORD', inserted.first['id'] as String);
    await ActivityService().record(space, 'ITEM_ADDED', itemType: 'PASSWORD', itemId: inserted.first['id'] as String, title: websiteTitle);
  }

  /// Saves edits. An empty [newPassword] keeps the current one. Moving to
  /// another space re-encrypts everything with that space's key.
  Future<void> updatePassword(
    PasswordItem item, {
    required String websiteTitle,
    required String username,
    String newPassword = '',
    required String category,
    String? moveToSpace,
    bool move = false,
  }) async {
    final target = move ? moveToSpace : item.familyId;
    final password = newPassword.isEmpty ? await revealPassword(item) : newPassword;
    await _db.from('password_items').update(await _passwordColumns(
          websiteTitle: websiteTitle,
          username: username,
          password: password,
          category: category,
          space: target,
        )).eq('id', item.id);
    await _log(target != item.familyId ? 'PASSWORD_MOVED' : 'PASSWORD_EDITED', 'PASSWORD', item.id);
    await _recordChange(item.familyId, target, 'PASSWORD', item.id, websiteTitle);
  }

  Future<String> revealPassword(PasswordItem item) {
    return CryptoEngine.decryptString(
      ciphertextBase64: item.encryptedPassword,
      nonceBase64: item.passwordNonce,
      macBase64: item.passwordMac,
      secretKey: _groups.keyForItem(item.familyId, item.keyVersion),
    );
  }

  // ----------------------------------------------------- "What the server sees"

  /// The raw columns Supabase stores for a password, exactly as fetched.
  Future<Map<String, String>> serverViewOfPassword(PasswordItem item) async {
    final row = (await _db
            .from('password_items')
            .select('website_title, username, encrypted_password, password_nonce, password_mac, category')
            .eq('id', item.id))
        .single;
    return {for (final e in row.entries) e.key: '${e.value ?? ''}'};
  }

  /// The raw columns Supabase stores for a document, plus the first bytes of
  /// the stored file (ciphertext), as hex.
  Future<Map<String, String>> serverViewOfDocument(DocumentItem doc) async {
    final row = (await _db
            .from('documents')
            .select('title, category, encrypted_file_path, document_metadata(expiry_date, encrypted_metadata_blob)')
            .eq('id', doc.id))
        .single;
    final rawMeta = row['document_metadata'];
    final meta = rawMeta is List ? (rawMeta.isEmpty ? null : rawMeta.first) : rawMeta;
    var fileHead = '';
    if (doc.hasFile) {
      try {
        final sealed = await _db.storage.from(_bucket).download(doc.filePath!);
        fileHead = sealed.take(24).map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
      } catch (e) {
        debugPrint('Server view file notice: $e');
      }
    }
    return {
      'title': '${row['title']}',
      'category': '${row['category']}',
      'expiry_date': '${meta?['expiry_date'] ?? ''}',
      'encrypted_metadata_blob': '${meta?['encrypted_metadata_blob'] ?? ''}',
      'file_bytes': fileHead,
    };
  }

  // ------------------------------------------------------------- Key rotation

  /// Re-encrypts every item of a group still on a key older than [version]
  /// (see GroupService.rotateGroupKey). Each item is switched over in one
  /// update, so an interrupted run leaves everything readable and can resume.
  Future<int> reencryptGroupItems(String groupId, int version) async {
    final newKey = _groups.keyForItem(groupId, version);
    var count = 0;

    final docs = await _db.from('documents').select(_docColumns).eq('family_id', groupId);
    for (final row in docs) {
      if ((row['key_version'] as int? ?? 1) >= version) continue;
      final doc = await _documentFromRow(row);
      final changes = <String, dynamic>{
        'title': await CryptoEngine.sealField(doc.title, newKey),
        'key_version': version,
      };
      String? oldPath;
      if (doc.hasFile) {
        final clear = await downloadDocumentFile(doc);
        final enc = await CryptoEngine.encryptBytes(clear, newKey);
        final newPath = _filePath(doc.id, groupId, version);
        await _db.storage.from(_bucket).uploadBinary(newPath, enc.sealed,
            fileOptions: FileOptions(contentType: doc.mimeType ?? 'application/octet-stream', upsert: true));
        changes['encrypted_file_path'] = newPath;
        changes['encryption_nonce'] = enc.nonce;
        oldPath = doc.filePath;
      }
      await _db.from('document_metadata').update({
        'encrypted_metadata_blob': await _sealBlob({'holder_name': doc.holderName, 'id_number': doc.idNumber}, newKey),
      }).eq('document_id', doc.id);
      await _db.from('documents').update(changes).eq('id', doc.id);
      if (oldPath != null && oldPath != changes['encrypted_file_path']) {
        try {
          await _db.storage.from(_bucket).remove([oldPath]);
        } catch (e) {
          debugPrint('Old file cleanup notice: $e');
        }
      }
      count++;
    }

    final pwds = await _db.from('password_items').select('id, family_id, key_version, website_title, username, category, '
        'security_score_rating, encrypted_password, password_nonce, password_mac, created_at').eq('family_id', groupId);
    for (final row in pwds) {
      if ((row['key_version'] as int? ?? 1) >= version) continue;
      final oldKey = _rowKey(row);
      final password = await CryptoEngine.decryptString(
        ciphertextBase64: row['encrypted_password'] as String,
        nonceBase64: row['password_nonce'] as String,
        macBase64: row['password_mac'] as String? ?? '',
        secretKey: oldKey,
      );
      final box = await CryptoEngine.encryptString(plaintext: password, secretKey: newKey);
      await _db.from('password_items').update({
        'website_title': await CryptoEngine.sealField(await _openText(row['website_title'] as String?, oldKey), newKey),
        'username': await CryptoEngine.sealField(await _openText(row['username'] as String?, oldKey), newKey),
        'encrypted_password': box['ciphertext'],
        'password_nonce': box['nonce'],
        'password_mac': box['mac'],
        'key_version': version,
      }).eq('id', row['id']);
      count++;
    }
    if (count > 0) await _log('GROUP_KEY_ROTATED', 'FAMILY', groupId);
    return count;
  }

  Future<void> deletePassword(PasswordItem item) async {
    await _db.from('password_items').delete().eq('id', item.id);
    await _log('PASSWORD_DELETED', 'PASSWORD', item.id);
    await ActivityService().record(item.familyId, 'ITEM_DELETED', itemType: 'PASSWORD', itemId: item.id, title: item.websiteTitle);
  }

  /// Records that a password was revealed or copied.
  Future<void> logPasswordAccess(PasswordItem item, {required bool copied}) =>
      _log(copied ? 'PASSWORD_COPIED' : 'PASSWORD_REVEALED', 'PASSWORD', item.id);

  /// Simple 0-100 strength score from length and character variety.
  static int scorePassword(String password) {
    var score = (password.length * 5).clamp(0, 50);
    if (RegExp(r'[a-z]').hasMatch(password)) score += 10;
    if (RegExp(r'[A-Z]').hasMatch(password)) score += 10;
    if (RegExp(r'[0-9]').hasMatch(password)) score += 15;
    if (RegExp(r'[^A-Za-z0-9]').hasMatch(password)) score += 15;
    return score.clamp(0, 100);
  }

  // ------------------------------------------------------- Emergency contacts
  // Always personal; name, relationship and phone are encrypted with the vault key.

  Future<List<EmergencyContact>> fetchEmergencyContacts() async {
    final rows = await _db
        .from('emergency_contacts')
        .select('id, contact_name, relationship, contact_phone')
        .eq('user_id', _uid)
        .order('created_at');

    return [
      for (final row in rows)
        EmergencyContact(
          id: row['id'] as String,
          name: await _openText(row['contact_name'] as String?, _vek),
          relationship: await _openText(row['relationship'] as String? ?? 'Emergency Contact', _vek),
          phone: await _openText(row['contact_phone'] as String?, _vek),
        ),
    ];
  }

  Future<Map<String, dynamic>> _contactColumns(String name, String relationship, String phone) async => {
        'contact_name': await CryptoEngine.sealField(name, _vek),
        'relationship': await CryptoEngine.sealField(relationship, _vek),
        'contact_phone': await CryptoEngine.sealField(phone, _vek),
      };

  Future<void> addEmergencyContact({
    required String name,
    required String relationship,
    required String phone,
  }) async {
    await ProfileService.ensureProfile();
    final inserted = await _db
        .from('emergency_contacts')
        .insert({'user_id': _uid, ...await _contactColumns(name, relationship, phone)})
        .select('id');
    await _log('EMERGENCY_CONTACT_ADDED', 'EMERGENCY_CONTACT', inserted.first['id'] as String);
  }

  Future<void> updateEmergencyContact(
    EmergencyContact contact, {
    required String name,
    required String relationship,
    required String phone,
  }) async {
    await _db
        .from('emergency_contacts')
        .update(await _contactColumns(name, relationship, phone))
        .eq('id', contact.id)
        .eq('user_id', _uid);
    await _log('EMERGENCY_CONTACT_EDITED', 'EMERGENCY_CONTACT', contact.id);
  }

  Future<void> deleteEmergencyContact(EmergencyContact contact) async {
    await _db.from('emergency_contacts').delete().eq('id', contact.id).eq('user_id', _uid);
    await _log('EMERGENCY_CONTACT_REMOVED', 'EMERGENCY_CONTACT', contact.id);
  }

  // ------------------------------------------------- Encrypting legacy rows

  /// Rows saved before field encryption have plaintext titles, usernames and
  /// contact details. Re-saves the user's own Personal rows encrypted.
  /// Returns how many rows were upgraded.
  Future<int> encryptLegacyFields() async {
    final vek = _vek;
    var upgraded = 0;

    final docs = await _db.from('documents').select('id, title').eq('owner_id', _uid).isFilter('family_id', null);
    for (final d in docs) {
      if (CryptoEngine.isSealedField(d['title'] as String?)) continue;
      await _db.from('documents').update({'title': await CryptoEngine.sealField(d['title'] as String, vek)}).eq('id', d['id']);
      upgraded++;
    }

    final pwds = await _db.from('password_items').select('id, website_title, username').eq('owner_id', _uid).isFilter('family_id', null);
    for (final p in pwds) {
      if (CryptoEngine.isSealedField(p['website_title'] as String?)) continue;
      await _db.from('password_items').update({
        'website_title': await CryptoEngine.sealField(p['website_title'] as String, vek),
        'username': await CryptoEngine.sealField(p['username'] as String? ?? '', vek),
      }).eq('id', p['id']);
      upgraded++;
    }

    final contacts = await _db.from('emergency_contacts').select('id, contact_name, relationship, contact_phone').eq('user_id', _uid);
    for (final c in contacts) {
      if (CryptoEngine.isSealedField(c['contact_name'] as String?)) continue;
      await _db.from('emergency_contacts').update(await _contactColumns(
            c['contact_name'] as String? ?? '',
            c['relationship'] as String? ?? 'Emergency Contact',
            c['contact_phone'] as String? ?? '',
          )).eq('id', c['id']);
      upgraded++;
    }
    if (upgraded > 0) notifyListeners();
    return upgraded;
  }

  // ---------------------------------------------------------------- Activity

  /// Records a security event such as a vault unlock.
  Future<void> logEvent(String action) => _log(action, 'VAULT', null);

  static const _storage = FlutterSecureStorage();
  String get _lastSeqKey => 'anchor_audit_last_seq_$_uid';
  /// Appends to the user's tamper-evident audit chain (see AuditChain).
  /// Concurrent writers (two events at once, or two devices) are serialised by
  /// the database's unique (user_id, seq) index: whoever loses re-reads the
  /// tail and retries, so no write ever waits on another one to finish.
  Future<void> _log(String action, String targetType, String? targetId) async {
    try {
      final uid = _uid;
      final row = <String, dynamic>{
        'user_id': uid,
        'action': action,
        'target_type': targetType,
        if (targetId != null) 'target_id': targetId,
      };
      final vek = KeyHierarchyManager().activeVek;
      if (vek == null) {
        await _db.from('audit_logs').insert(row); // locked: recorded, but outside the chain
      } else {
        final chainKey = await AuditChain.chainKey(vek);
        const attempts = 12;
        for (var attempt = 0; attempt < attempts; attempt++) {
          final tail = await _db
              .from('audit_logs')
              .select('seq, entry_hash')
              .eq('user_id', uid)
              .gt('seq', 0)
              .order('seq', ascending: false)
              .limit(1);
          final seq = tail.isEmpty ? 1 : (tail.first['seq'] as int) + 1;
          final prev = tail.isEmpty ? AuditChain.genesis : tail.first['entry_hash'] as String;
          final occurredAt = DateTime.now().toUtc().toIso8601String();
          try {
            await _db.from('audit_logs').insert({
              ...row,
              'seq': seq,
              'occurred_at': occurredAt,
              'prev_hash': prev,
              'entry_hash': await AuditChain.hash(
                key: chainKey,
                seq: seq,
                occurredAt: occurredAt,
                action: action,
                targetType: targetType,
                targetId: targetId,
                prevHash: prev,
              ),
            });
            await _storage.write(key: _lastSeqKey, value: '$seq');
            break;
          } on PostgrestException catch (e) {
            if (e.code != '23505' || attempt == attempts - 1) rethrow; // someone else took this seq
          }
        }
      }
    } catch (e) {
      debugPrint('Audit log notice: $e');
    }
    // Every logged change refreshes the screens listening (Home, Vault, Security).
    notifyListeners();
  }

  /// Recomputes the whole audit chain with this device's key.
  Future<AuditIntegrity> verifyAuditLog() async {
    final vek = KeyHierarchyManager().activeVek ?? (throw StateError('Vault is locked.'));
    final rows = await _db
        .from('audit_logs')
        .select('seq, action, target_type, target_id, occurred_at, prev_hash, entry_hash')
        .eq('user_id', _uid);
    final lastSeen = int.tryParse(await _storage.read(key: _lastSeqKey) ?? '');
    final result = await AuditChain.verify(
      rows.map(ChainedEntry.fromRow).toList(),
      await AuditChain.chainKey(vek),
      lastSeenSeq: lastSeen,
    );
    if (result.intact && result.verified > (lastSeen ?? 0)) {
      await _storage.write(key: _lastSeqKey, value: '${result.verified}');
    }
    return result;
  }

  Future<List<AuditEntry>> fetchRecentActivity({int limit = 5}) async {
    final rows = await _db
        .from('audit_logs')
        .select('id, action, created_at')
        .eq('user_id', _uid)
        .order('created_at', ascending: false)
        .limit(limit);

    return rows
        .map((row) => AuditEntry(
              id: row['id'] as String,
              action: row['action'] as String,
              createdAt: DateTime.parse(row['created_at'] as String),
            ))
        .toList();
  }

  // ------------------------------------------------------ Export & deletion

  /// Everything needed to restore the Personal vault, still encrypted: item
  /// ciphertext plus the password-wrapped vault key. Useless without the
  /// master password. Group items belong to their groups and aren't included.
  Future<Map<String, dynamic>> exportEncryptedBackup() async {
    final uid = _uid;
    Future<List<dynamic>> rows(String table, String column) => _db.from(table).select().eq(column, uid);
    final documents = await _db.from('documents').select('*, document_metadata(*)').eq('owner_id', uid).isFilter('family_id', null);
    final passwords = await _db.from('password_items').select().eq('owner_id', uid).isFilter('family_id', null);
    final backup = {
      'format': 'anchor-encrypted-backup',
      'version': 2,
      'exported_at': DateTime.now().toUtc().toIso8601String(),
      'cipher': 'AES-256-GCM; key wrapped with PBKDF2-HMAC-SHA256 (100,000 iterations)',
      'user_keys': await rows('user_keys', 'user_id'),
      'wrapped_vault_keys': await rows('wrapped_vault_keys', 'user_id'),
      'documents': documents,
      'password_items': passwords,
      'emergency_contacts': await rows('emergency_contacts', 'user_id'),
    };
    await _log('VAULT_EXPORTED', 'VAULT', null);
    return backup;
  }

  /// Permanently deletes every vault item, file and key of the signed-in user,
  /// deletes the groups they own (with their items), leaves the others, then
  /// asks Supabase to delete the account itself (needs migration 007).
  /// Returns true if the account was deleted too, false if only the data was.
  Future<bool> deleteAllVaultData() async {
    final uid = _uid;
    Future<void> removeFolder(String folder) async {
      try {
        final files = await _db.storage.from(_bucket).list(path: folder);
        if (files.isNotEmpty) {
          await _db.storage.from(_bucket).remove([for (final f in files) '$folder/${f.name}']);
        }
      } catch (e) {
        debugPrint('Storage wipe notice: $e');
      }
    }

    await removeFolder(uid);
    final owned = await _db.from('families').select('id').eq('owner_id', uid);
    for (final f in owned) {
      final fid = f['id'] as String;
      await removeFolder('family/$fid');
      await _db.from('documents').delete().eq('family_id', fid);
      await _db.from('password_items').delete().eq('family_id', fid);
      await _db.from('family_key_shares').delete().eq('family_id', fid);
      await _db.from('family_invitations').delete().eq('family_id', fid);
      await _db.from('family_members').delete().eq('family_id', fid);
    }
    await _db.from('documents').delete().eq('owner_id', uid);
    await _db.from('password_items').delete().eq('owner_id', uid);
    await _db.from('emergency_contacts').delete().eq('user_id', uid);
    await _db.from('family_invitations').delete().eq('inviter_id', uid);
    await _db.from('family_key_shares').delete().eq('user_id', uid);
    await _db.from('family_members').delete().eq('user_id', uid);
    await _db.from('families').delete().eq('owner_id', uid);
    await _db.from('user_public_keys').delete().eq('user_id', uid);
    await _db.from('recovery_metadata').delete().eq('user_id', uid);
    await _db.from('wrapped_vault_keys').delete().eq('user_id', uid);
    await _db.from('user_keys').delete().eq('user_id', uid);
    await _storage.delete(key: _lastSeqKey);

    try {
      await _db.rpc('delete_my_account');
      return true;
    } catch (e) {
      debugPrint('Account delete notice: $e');
      return false;
    }
  }
}
