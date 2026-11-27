import 'dart:convert';
import 'dart:typed_data';

import 'package:anchor/core/security/crypto_engine.dart';
import 'package:anchor/core/security/key_hierarchy_manager.dart';
import 'package:anchor/core/services/expiry_reminder_service.dart';
import 'package:anchor/core/services/group_service.dart';
import 'package:anchor/core/services/vault_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_session.dart';
import 'helpers/fake_supabase_server.dart';

const _ownerPass = 'owner-master-pass';
const _memberPass = 'member-master-pass';
const _wifiPassword = 'Wifi-Secret-2026!';

void main() {
  final keys = KeyHierarchyManager();
  final groups = GroupService();
  final repo = VaultRepository();
  late FakeSupabaseServer server;
  late String groupId;

  Future<void> signInAs(FakeUser user, String masterPassword, {bool newVault = false}) async {
    keys.lockVault();
    groups.reset();
    await switchUserTo(user);
    if (newVault) {
      await keys.setupNewVault(masterPassword);
    } else {
      expect(await keys.unlockVault(masterPassword), isTrue);
    }
    await keys.ensureIdentity();
    await groups.load();
  }

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    server = await initSupabaseAs(atharva);
  });

  // Tests run in order and share one fake server, like two phones on one backend.
  test('the owner creates a group; its key is wrapped to the owner\'s public key', () async {
    await signInAs(otherUser, _memberPass, newVault: true); // the future member has opened Anchor once
    await signInAs(atharva, _ownerPass, newVault: true);

    groupId = await groups.createGroup('Shewale Family');
    final group = groups.groupById(groupId)!;
    expect(group.isOwner, isTrue);
    expect(group.hasKey, isTrue);
    expect(server.table('family_key_shares').single['user_id'], atharva.id);
    expect(server.table('user_public_keys'), hasLength(2));
    // The private key is stored encrypted, never in the clear.
    for (final row in server.table('user_public_keys')) {
      expect(row['wrapped_private_key'], startsWith('enc1:'));
    }
  });

  test('items saved to the group are encrypted with the group key, not the vault key', () async {
    groups.selectSpace(groupId);
    await repo.addPassword(websiteTitle: 'Home Wi-Fi', username: 'ShewaleHome', password: _wifiPassword, category: 'Wi-Fi');
    await repo.addDocument(
      title: 'House Deed',
      category: 'Financial & Legal',
      idNumber: 'DEED-42',
      fileBytes: Uint8List.fromList(List.generate(300, (i) => i % 256)),
      mimeType: 'image/png',
    );
    groups.selectSpace(null);
    await repo.addPassword(websiteTitle: 'Private Bank', username: 'me', password: 'personal-only', category: 'Banking');

    final row = server.table('password_items').firstWhere((r) => r['family_id'] == groupId);
    expect(row['website_title'], startsWith('enc1:'));
    expect(jsonEncode(server.table('password_items')).contains('Home Wi-Fi'), isFalse);
    expect(server.storage.keys.single, 'vault-documents/family/$groupId/${server.table('documents').single['id']}');

    expect((await repo.fetchPasswords()).map((p) => p.websiteTitle), ['Private Bank'], reason: 'Personal shows only personal items');
    groups.selectSpace(groupId);
    expect((await repo.fetchPasswords()).map((p) => p.websiteTitle), ['Home Wi-Fi']);
  });

  test('the owner invites someone; they see the invitation and accept', () async {
    await groups.invite(groups.groupById(groupId)!, name: 'Vanshita', email: 'VANSHITA@example.com', relation: 'Sister', role: 'Member');
    expect(groups.groupById(groupId)!.invitedCount, 1);
    expect(() => groups.invite(groups.groupById(groupId)!, name: 'x', email: 'vanshita@example.com', relation: 'Sister', role: 'Member'),
        throwsArgumentError, reason: 'no duplicate invitations');

    await signInAs(otherUser, _memberPass);
    expect(groups.incomingInvites.single.groupName, 'Shewale Family');
    expect(groups.incomingInvites.single.inviterName, atharva.fullName);
    await groups.acceptInvite(groups.incomingInvites.single);

    final joined = groups.groupById(groupId)!;
    expect(joined.myRole, 'Member');
    expect(joined.hasKey, isFalse, reason: 'joining alone does not reveal the key');
    expect(groups.incomingInvites, isEmpty);
    expect(() => groups.keyForSpace(groupId), throwsA(isA<GroupKeyUnavailableException>()));
    expect(() => repo.fetchPasswords(spaceId: groupId, currentSpace: false), throwsA(isA<GroupKeyUnavailableException>()));
  });

  test('the owner sees the member needs access, compares safety codes and grants it', () async {
    final memberCode = await groups.mySafetyCode();

    await signInAs(atharva, _ownerPass);
    final group = groups.groupById(groupId)!;
    final member = group.members.firstWhere((m) => m.userId == otherUser.id);
    expect(member.status, MemberStatus.needsAccess);
    expect(await groups.safetyCodeFor(member), memberCode, reason: 'both phones show the same code');

    await groups.grantAccess(group, member);
    expect(groups.groupById(groupId)!.members.firstWhere((m) => m.userId == otherUser.id).status, MemberStatus.active);
  });

  test('the member can now decrypt the group\'s password, document and file, but not the owner\'s personal items', () async {
    await signInAs(otherUser, _memberPass);
    expect(groups.groupById(groupId)!.hasKey, isTrue);

    final pwds = await repo.fetchPasswords(spaceId: groupId, currentSpace: false);
    expect(pwds.single.websiteTitle, 'Home Wi-Fi');
    expect(await repo.revealPassword(pwds.single), _wifiPassword);

    final doc = (await repo.fetchDocuments(spaceId: groupId, currentSpace: false)).single;
    expect(doc.title, 'House Deed');
    expect(doc.idNumber, 'DEED-42');
    expect(await repo.downloadDocumentFile(doc), List.generate(300, (i) => i % 256));

    expect(await repo.fetchPasswords(spaceId: null, currentSpace: false), isEmpty, reason: "the owner's Personal space stays private");
  });

  test('a member can move a personal item into the group, re-encrypted with the group key', () async {
    groups.selectSpace(null);
    await repo.addPassword(websiteTitle: 'Netflix', username: 'family', password: 'netflix-pass', category: 'OTT & Entertainment');
    final mine = (await repo.fetchPasswords()).single;
    await repo.updatePassword(mine, websiteTitle: 'Netflix', username: 'family', category: 'OTT & Entertainment', moveToSpace: groupId, move: true);

    expect(await repo.fetchPasswords(spaceId: null, currentSpace: false), isEmpty);
    final inGroup = await repo.fetchPasswords(spaceId: groupId, currentSpace: false);
    expect(inGroup.map((p) => p.websiteTitle), containsAll(['Home Wi-Fi', 'Netflix']));
    final moved = inGroup.firstWhere((p) => p.websiteTitle == 'Netflix');
    expect(await repo.revealPassword(moved), 'netflix-pass');

    // The owner can read what the member moved in.
    await signInAs(atharva, _ownerPass);
    final ownerView = await repo.fetchPasswords(spaceId: groupId, currentSpace: false);
    expect(await repo.revealPassword(ownerView.firstWhere((p) => p.websiteTitle == 'Netflix')), 'netflix-pass');
  });

  test('moving a document with a file re-encrypts the file into the new space', () async {
    final doc = (await repo.fetchDocuments(spaceId: groupId, currentSpace: false)).single;
    final before = server.storage.keys.single;
    await repo.updateDocument(doc, title: doc.title, category: doc.category, holderName: '', idNumber: doc.idNumber, moveToSpace: null, move: true);

    expect(server.storage.keys.single, isNot(before));
    expect(server.storage.keys.single, startsWith('vault-documents/${atharva.id}/'));
    final personal = (await repo.fetchDocuments(spaceId: null, currentSpace: false)).single;
    expect(await repo.downloadDocumentFile(personal), List.generate(300, (i) => i % 256));
    expect(personal.familyId, isNull);
  });

  test('locking the vault also drops group keys from memory', () async {
    expect(groups.hasKeyFor(groupId), isTrue);
    keys.lockVault();
    expect(groups.hasKeyFor(groupId), isFalse);
    expect(await keys.unlockVault(_ownerPass), isTrue);
    await groups.load();
    expect(groups.hasKeyFor(groupId), isTrue, reason: 'unwrapped again after unlock');
  });

  test('a member who leaves loses the group and its key', () async {
    await signInAs(otherUser, _memberPass);
    await groups.leaveGroup(groups.groupById(groupId)!);
    expect(groups.groupById(groupId), isNull);
    expect(groups.hasKeyFor(groupId), isFalse);
    expect(server.table('family_key_shares').where((s) => s['user_id'] == otherUser.id), isEmpty);
  });

  test('a declined invitation disappears', () async {
    await signInAs(atharva, _ownerPass);
    await groups.invite(groups.groupById(groupId)!, name: 'V', email: 'vanshita@example.com', relation: 'Sister', role: 'Viewer');
    await signInAs(otherUser, _memberPass);
    await groups.declineInvite(groups.incomingInvites.single);
    expect(groups.incomingInvites, isEmpty);
    expect(groups.groupById(groupId), isNull);
  });

  test('a wrapped group key is bound to its group and recipient', () async {
    final owner = await CryptoEngine.newIdentityKeyPair();
    final member = await CryptoEngine.newIdentityKeyPair();
    final outsider = await CryptoEngine.newIdentityKeyPair();
    final key = await CryptoEngine.generateVaultEncryptionKey();
    final wrapped = await CryptoEngine.wrapKeyFor(
      key: key, sender: owner, recipientPublicKey: await CryptoEngine.publicKeyBytes(member), context: 'group-1');

    final ownerPub = await CryptoEngine.publicKeyBytes(owner);
    final opened = await CryptoEngine.unwrapKeyFrom(wrapped: wrapped, recipient: member, senderPublicKey: ownerPub, context: 'group-1');
    expect(await opened.extractBytes(), await key.extractBytes());
    await expectLater(CryptoEngine.unwrapKeyFrom(wrapped: wrapped, recipient: outsider, senderPublicKey: ownerPub, context: 'group-1'),
        throwsA(anything), reason: 'someone else cannot open it');
    await expectLater(CryptoEngine.unwrapKeyFrom(wrapped: wrapped, recipient: member, senderPublicKey: ownerPub, context: 'group-2'),
        throwsA(anything), reason: 'it cannot be replayed into another group');
  });

  test('expiry reminders: 30, 7, 1 days before and on the day, at 9:00, never in the past', () {
    final now = DateTime(2026, 11, 27, 12);
    final plan = ExpiryReminderService.plan([DateTime(2026, 12, 10), DateTime(2026, 11, 27)], now);
    expect(plan.map((r) => r.when), [
      DateTime(2026, 12, 3, 9),  // 7 days before Dec 10
      DateTime(2026, 12, 9, 9),  // 1 day before
      DateTime(2026, 12, 10, 9), // on the day
    ]);
    expect(plan.first.body, isNot(contains('Passport')), reason: 'never names the document');
    expect(ExpiryReminderService.plan(List.generate(40, (i) => DateTime(2027, 6, 1 + i % 28, i)), now).length,
        lessThanOrEqualTo(ExpiryReminderService.maxPending));
  });
}
