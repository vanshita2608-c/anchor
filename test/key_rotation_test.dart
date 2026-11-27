import 'dart:convert';
import 'dart:typed_data';

import 'package:anchor/core/security/crypto_engine.dart';
import 'package:anchor/core/security/key_hierarchy_manager.dart';
import 'package:anchor/core/services/group_service.dart';
import 'package:anchor/core/services/vault_repository.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_session.dart';
import 'helpers/fake_supabase_server.dart';

const third = FakeUser(id: '33333333-3333-3333-3333-333333333333', email: 'kabir@example.com', fullName: 'Kabir Shewale');

void main() {
  final keys = KeyHierarchyManager();
  final groups = GroupService();
  final repo = VaultRepository();
  late FakeSupabaseServer server;
  late String groupId;
  late SecretKey oldKey;
  final file = Uint8List.fromList(List.generate(500, (i) => (i * 3) % 256));
  final passwords = {atharva: 'owner-pass-1', otherUser: 'vanshita-pass-1', third: 'kabir-pass-1'};

  Future<void> as(FakeUser user, {bool create = false}) async {
    keys.lockVault();
    groups.reset();
    await switchUserTo(user);
    if (create) {
      await keys.setupNewVault(passwords[user]!);
    } else {
      expect(await keys.unlockVault(passwords[user]!), isTrue);
    }
    await keys.ensureIdentity();
    await groups.load();
  }

  Future<void> joinAndGrant(FakeUser user) async {
    await as(atharva);
    await groups.invite(groups.groupById(groupId)!, name: user.fullName, email: user.email, relation: 'Sibling', role: 'Member');
    await as(user);
    await groups.acceptInvite(groups.incomingInvites.single);
    await as(atharva);
    final g = groups.groupById(groupId)!;
    await groups.grantAccess(g, g.members.firstWhere((m) => m.userId == user.id));
  }

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    server = await initSupabaseAs(atharva);
    await as(otherUser, create: true);
    await as(third, create: true);
    await as(atharva, create: true);
    groupId = await groups.createGroup('Shewale Family');
    await repo.addPassword(websiteTitle: 'Home Wi-Fi', username: 'home', password: 'wifi-1', category: 'Wi-Fi', spaceId: groupId, currentSpace: false);
    await repo.addDocument(title: 'Deed', category: 'Household', idNumber: 'D-1', fileBytes: file, mimeType: 'image/png', spaceId: groupId, currentSpace: false);
    await joinAndGrant(otherUser);
    await joinAndGrant(third);
  });

  test('removing a member replaces the group key and re-encrypts every item', () async {
    oldKey = groups.keyForSpace(groupId); // what Kabir also holds
    final g = groups.groupById(groupId)!;
    expect(g.keyVersion, 1);

    await groups.removeMember(g, g.members.firstWhere((m) => m.userId == third.id));

    final rotated = groups.groupById(groupId)!;
    expect(rotated.keyVersion, 2);
    expect(rotated.needsRotation, isFalse);
    expect(server.table('documents').single['key_version'], 2);
    expect(server.table('password_items').single['key_version'], 2);
    expect(server.storage.keys.single, endsWith('.v2'), reason: 'file re-encrypted under a new name');

    final shares = server.table('family_key_shares');
    expect(shares.every((s) => s['key_version'] == 2), isTrue, reason: 'old shares deleted');
    expect(shares.map((s) => s['user_id']).toSet(), {atharva.id, otherUser.id}, reason: 'removed member gets no new key');
  });

  test('the removed member\'s old key no longer opens anything', () async {
    final row = server.table('password_items').single;
    await expectLater(
      CryptoEngine.decryptString(
        ciphertextBase64: row['encrypted_password'] as String,
        nonceBase64: row['password_nonce'] as String,
        macBase64: row['password_mac'] as String,
        secretKey: oldKey,
      ),
      throwsA(anything),
    );
    await expectLater(CryptoEngine.openField(server.table('documents').single['title'] as String, oldKey), throwsA(anything));
    final sealedFile = Uint8List.fromList(server.storage.values.single);
    await expectLater(
      CryptoEngine.decryptBytes(sealedFile, server.table('documents').single['encryption_nonce'] as String, oldKey),
      throwsA(anything),
    );
  });

  test('a remaining member still reads everything with the new key', () async {
    await as(otherUser);
    expect(groups.groupById(groupId)!.keyVersion, 2);
    final pwd = (await repo.fetchPasswords(spaceId: groupId, currentSpace: false)).single;
    expect(await repo.revealPassword(pwd), 'wifi-1');
    final doc = (await repo.fetchDocuments(spaceId: groupId, currentSpace: false)).single;
    expect(doc.idNumber, 'D-1');
    expect(await repo.downloadDocumentFile(doc), file);
  });

  test('a member leaving on their own flags the group; the owner rotates on next unlock', () async {
    await groups.leaveGroup(groups.groupById(groupId)!);
    expect(server.table('families').single['needs_key_rotation'], isTrue);

    await as(atharva);
    expect(groups.groupById(groupId)!.needsRotation, isTrue);
    await groups.rotatePendingKeys(); // what SessionBootstrap runs after unlock
    final g = groups.groupById(groupId)!;
    expect(g.keyVersion, 3);
    expect(g.needsRotation, isFalse);
    expect(server.table('family_key_shares').map((s) => s['user_id']).toSet(), {atharva.id});
    expect(await repo.revealPassword((await repo.fetchPasswords(spaceId: groupId, currentSpace: false)).single), 'wifi-1');
  });

  test('an interrupted rotation leaves items readable and resumes', () async {
    // Simulate a crash after a new key was shared and made current (steps 1-2),
    // before any item was re-encrypted (step 3).
    final g = groups.groupById(groupId)!;
    final v4 = await AesGcm.with256bits().newSecretKey();
    server.table('family_key_shares').add({
      'id': 'manual-v4', 'family_id': groupId, 'user_id': atharva.id, 'key_version': 4,
      'wrapped_group_key': await CryptoEngine.wrapKeyFor(
          key: v4, sender: keys.identity!, recipientPublicKey: keys.identityPublicKey!, context: '$groupId:v4'),
      'sender_public_key': base64Url.encode(keys.identityPublicKey!),
    });
    server.table('families').single
      ..['key_version'] = 4
      ..['min_key_version'] = 4 // someone left while v3 was current
      ..['needs_key_rotation'] = true;
    await groups.load();
    expect(groups.groupById(groupId)!.keyVersion, 4);
    expect(server.table('password_items').single['key_version'], 3, reason: 'not yet re-encrypted');
    expect(await repo.revealPassword((await repo.fetchPasswords(spaceId: groupId, currentSpace: false)).single), 'wifi-1',
        reason: 'mixed versions stay readable mid-rotation');

    await groups.rotateGroupKey(groups.groupById(groupId)!);
    expect(groups.groupById(groupId)!.keyVersion, 4, reason: 'resumed with the already-shared key, no new version');
    expect(server.table('password_items').single['key_version'], 4);
    expect(server.table('documents').single['key_version'], 4);
    expect(await repo.downloadDocumentFile((await repo.fetchDocuments(spaceId: groupId, currentSpace: false)).single), file);
    expect(g.id, groupId);
  });

  test('only owners and admins can rotate', () async {
    await groups.invite(groups.groupById(groupId)!, name: 'K', email: third.email, relation: 'Sibling', role: 'Viewer');
    await as(third);
    await groups.acceptInvite(groups.incomingInvites.single);
    expect(() => groups.rotateGroupKey(groups.groupById(groupId)!), throwsStateError);
  });
}
