import 'package:anchor/core/security/key_hierarchy_manager.dart';
import 'package:anchor/core/services/vault_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_session.dart';
import 'helpers/fake_supabase_server.dart';

const _secretPassword = 'Netfl!x-S3cret-2026';
const _passportNumber = 'Z1234567';

void main() {
  final repo = VaultRepository();
  late FakeSupabaseServer server;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    server = await initSupabaseAs(atharva);
    await KeyHierarchyManager().setupNewVault('atharva-master-123');
  });

  // Tests run in order and share one fake server.
  test('documents are saved, and the holder and ID number are encrypted', () async {
    await repo.addDocument(
      title: 'Passport',
      category: 'Identity',
      holderName: 'Atharva Shewale',
      idNumber: _passportNumber,
      expiryDate: DateTime(2027, 2, 14),
    );

    final row = server.table('documents').single;
    expect(row['owner_id'], atharva.id);
    expect(row['title'], startsWith('enc1:'), reason: 'titles are encrypted too');
    expect(row['title'], isNot(contains('Passport')));
    final meta = server.table('document_metadata').single;
    expect(meta['expiry_date'], '2027-02-14');
    expect(meta['encrypted_metadata_blob'], isNot(contains(_passportNumber)));
    expect(meta['encrypted_metadata_blob'], isNot(contains('Atharva Shewale')));

    final docs = await repo.fetchDocuments();
    expect(docs.single.title, 'Passport');
    expect(docs.single.idNumber, _passportNumber);
    expect(docs.single.holderName, 'Atharva Shewale');
    expect(docs.single.expiryDate, DateTime(2027, 2, 14));
  });

  test('passwords are encrypted before upload and can be revealed', () async {
    await repo.addPassword(
      websiteTitle: 'Netflix',
      username: 'atharva@example.com',
      password: _secretPassword,
      category: 'OTT & Entertainment',
    );

    final row = server.table('password_items').single;
    expect(row['encrypted_password'], isNot(_secretPassword));
    expect(row['password_mac'], isNotNull);
    expect(row['access_level'], 'Only Me');
    expect(row['website_title'], startsWith('enc1:'));
    expect(row['username'], isNot(contains('atharva@example.com')));
    for (final request in server.requests) {
      expect(request.body.contains(_secretPassword), isFalse, reason: 'Plaintext password sent to ${request.url}');
    }

    final items = await repo.fetchPasswords();
    expect(items.single.websiteTitle, 'Netflix');
    expect(items.single.strengthLabel, 'Strong');
    expect(await repo.revealPassword(items.single), _secretPassword);
  });

  test('passwords can be edited, keeping the old password when none is given', () async {
    final item = (await repo.fetchPasswords()).single;
    await repo.updatePassword(item, websiteTitle: 'Netflix Family', username: 'family@example.com', category: 'OTT & Entertainment');
    final edited = (await repo.fetchPasswords()).single;
    expect(edited.websiteTitle, 'Netflix Family');
    expect(edited.username, 'family@example.com');
    expect(await repo.revealPassword(edited), _secretPassword);

    await repo.updatePassword(edited, websiteTitle: 'Netflix Family', username: 'family@example.com', newPassword: 'n3w-P@ss', category: 'OTT & Entertainment');
    expect(await repo.revealPassword((await repo.fetchPasswords()).single), 'n3w-P@ss');
  });

  test('documents can be edited, including clearing the expiry date', () async {
    final doc = (await repo.fetchDocuments()).single;
    await repo.updateDocument(doc, title: 'Passport (renewed)', category: 'Identity', holderName: 'Atharva S', idNumber: 'Z7654321', expiryDate: null);
    final edited = (await repo.fetchDocuments()).single;
    expect(edited.title, 'Passport (renewed)');
    expect(edited.idNumber, 'Z7654321');
    expect(edited.expiryDate, isNull);
  });

  test('emergency contacts are saved and loaded', () async {
    await repo.addEmergencyContact(name: 'Dr. Mehta', relationship: 'Family Doctor', phone: '+91 90000 22222');

    final row = server.table('emergency_contacts').single;
    expect(row['user_id'], atharva.id);
    expect(row.toString(), isNot(contains('Dr. Mehta')), reason: 'contact name encrypted');
    expect(row.toString(), isNot(contains('90000')), reason: 'phone encrypted');
    final contacts = await repo.fetchEmergencyContacts();
    expect(contacts.single.name, 'Dr. Mehta');
    expect(contacts.single.phone, '+91 90000 22222');

    await repo.updateEmergencyContact(contacts.single, name: 'Dr. Kavita Mehta', relationship: 'Doctor', phone: '+91 1');
    expect((await repo.fetchEmergencyContacts()).single.name, 'Dr. Kavita Mehta');
  });

  test('rows saved before field encryption are upgraded in place', () async {
    server.table('password_items').add({
      'id': 'legacy-1', 'owner_id': atharva.id, 'family_id': null, 'website_title': 'Old Wi-Fi', 'username': 'router',
      'encrypted_password': 'x', 'password_nonce': 'x', 'password_mac': 'x', 'category': 'Wi-Fi',
      'created_at': '2025-01-01T00:00:00Z',
    });
    expect((await repo.fetchPasswords()).map((p) => p.websiteTitle), contains('Old Wi-Fi'), reason: 'legacy plaintext still readable');
    expect(await repo.encryptLegacyFields(), 1);
    final row = server.table('password_items').firstWhere((r) => r['id'] == 'legacy-1');
    expect(row['website_title'], startsWith('enc1:'));
    expect((await repo.fetchPasswords()).map((p) => p.websiteTitle), contains('Old Wi-Fi'));
    expect(await repo.encryptLegacyFields(), 0, reason: 'runs once');
    server.table('password_items').removeWhere((r) => r['id'] == 'legacy-1');
  });

  test('each save is recorded in the activity log, newest first', () async {
    final activity = await repo.fetchRecentActivity();
    final actions = (await repo.fetchRecentActivity(limit: 20)).map((a) => a.action).toList();
    expect(actions.first, 'EMERGENCY_CONTACT_EDITED');
    expect(actions, containsAll(['EMERGENCY_CONTACT_ADDED', 'PASSWORD_ADDED', 'PASSWORD_EDITED', 'DOCUMENT_ADDED', 'DOCUMENT_EDITED']));
    expect(activity, hasLength(5));
  });

  test('saving is refused while the vault is locked', () async {
    KeyHierarchyManager().lockVault();
    addTearDown(() => KeyHierarchyManager().unlockVault('atharva-master-123'));

    await expectLater(repo.addPassword(
      websiteTitle: 'Bank',
      username: 'me',
      password: 'x',
      category: 'Accounts',
    ), throwsStateError);
    expect(server.table('password_items'), hasLength(1));
  });

  test("another account sees none of Atharva's data", () async {
    await switchUserTo(otherUser);
    addTearDown(() => switchUserTo(atharva));

    // Atharva's key stays in memory but is never handed to another account.
    expect(KeyHierarchyManager().isVaultUnlocked, isFalse);
    await expectLater(repo.fetchDocuments(), throwsStateError);
    await KeyHierarchyManager().setupNewVault('vanshita-master-1');
    expect(await repo.fetchDocuments(), isEmpty);
    expect(await repo.fetchPasswords(), isEmpty);
    expect(await repo.fetchEmergencyContacts(), isEmpty);
    expect(await repo.fetchRecentActivity(), isEmpty);
  });

  test('password strength scoring', () {
    expect(VaultRepository.scorePassword('abc'), lessThan(50));
    expect(VaultRepository.scorePassword('abcdefgh1'), inInclusiveRange(50, 79));
    expect(VaultRepository.scorePassword(_secretPassword), greaterThanOrEqualTo(80));
  });
}
