// Live check against the REAL Supabase project in .env. It creates two
// throwaway accounts, exercises every backend path the app uses (vault keys,
// recovery, documents + files, passwords, contacts, groups, invites, key
// sharing, row-level security) and deletes both accounts at the end.
//
// Needs "Confirm email" switched off in Supabase Auth while it runs:
//
//   flutter test integration_test/live_backend_test.dart -d <simulator id> \
//     --dart-define=ANCHOR_LIVE_TEST=true
// Each step makes many real network round trips; the 30 s default is too tight on a slow connection.
@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:anchor/core/config/app_config.dart';
import 'package:anchor/core/security/crypto_engine.dart';
import 'package:anchor/core/security/key_hierarchy_manager.dart';
import 'package:anchor/core/services/activity_service.dart';
import 'package:anchor/core/services/group_service.dart';
import 'package:anchor/core/services/sos_service.dart';
import 'package:anchor/core/services/vault_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _enabled = bool.fromEnvironment('ANCHOR_LIVE_TEST');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final run = DateTime.now().millisecondsSinceEpoch.toRadixString(36) + Random().nextInt(9999).toString();
  final ownerEmail = 'anchor-qa-owner-$run@example.com';
  final memberEmail = 'anchor-qa-member-$run@example.com';
  const loginPassword = 'Qa-Login-Pass-2026!';
  const ownerMaster = 'Owner-Master-Pass-1';
  const memberMaster = 'Member-Master-Pass-1';
  final fileBytes = Uint8List.fromList(List.generate(2048, (i) => (i * 7) % 256));

  final keys = KeyHierarchyManager();
  final groups = GroupService();
  final repo = VaultRepository();
  SupabaseClient db() => Supabase.instance.client;
  final created = <String>{};
  late String ownerId;
  late String memberId;
  late String groupId;
  late String ownerRecoveryKey;
  var ownerMasterNow = ownerMaster;

  void log(String msg) => debugPrint('LIVE: $msg');

  Future<void> signInAs(String email, String master) async {
    keys.lockVault();
    groups.reset();
    await db().auth.signInWithPassword(email: email, password: loginPassword);
    expect(await keys.hasExistingVault(), isTrue);
    expect(await keys.unlockVault(master), isTrue, reason: 'unlock $email');
    await keys.ensureIdentity();
    await groups.load();
  }

  setUpAll(() async {
    if (!_enabled) return;
    await dotenv.load(fileName: '.env');
    await Supabase.initialize(url: AppConfig.supabaseUrl, anonKey: AppConfig.supabaseAnonKey);
  });

  tearDownAll(() async {
    if (!_enabled) return;
    // Clean up even if a test failed part-way.
    for (final email in created) {
      try {
        keys.lockVault();
        groups.reset();
        await db().auth.signInWithPassword(email: email, password: loginPassword);
        final master = email == ownerEmail ? ownerMasterNow : memberMaster;
        if (await keys.unlockVault(master)) await groups.load();
        final deleted = await repo.deleteAllVaultData();
        await keys.wipeLocalKeys();
        log('cleanup $email: account deleted = $deleted');
      } catch (e) {
        log('cleanup $email: $e');
      }
    }
    await db().auth.signOut();
  });

  test('sign up two accounts (email confirmation must be off)', () async {
    if (!_enabled) return markTestSkipped('pass --dart-define=ANCHOR_LIVE_TEST=true');
    for (final email in [memberEmail, ownerEmail]) {
      final res = await db().auth.signUp(email: email, password: loginPassword, data: {'full_name': email.split('@').first});
      expect(res.session, isNotNull, reason: 'Confirm email is still on in Supabase');
      created.add(email);
      if (email == memberEmail) {
        memberId = res.user!.id;
        await keys.setupNewVault(memberMaster);
        await keys.ensureIdentity();
      } else {
        ownerId = res.user!.id;
        ownerRecoveryKey = (await keys.setupNewVault(ownerMaster))!;
        await keys.ensureIdentity();
      }
    }
    log('accounts $ownerId / $memberId');
  });

  test('vault keys, recovery key and public key are stored for the owner', () async {
    if (!_enabled) return;
    final userKeys = (await db().from('user_keys').select('user_id, kdf_algorithm')).single;
    expect(userKeys['user_id'], ownerId);
    expect(userKeys['kdf_algorithm'], CryptoEngine.currentKdf, reason: 'new vaults use Argon2id');
    expect((await db().from('wrapped_vault_keys').select('user_id')).single['user_id'], ownerId);
    expect((await db().from('recovery_metadata').select('user_id')).single['user_id'], ownerId);
    final pk = await db().from('user_public_keys').select('user_id, wrapped_private_key');
    expect(pk.map((r) => r['user_id']), containsAll([ownerId, memberId]), reason: 'public keys are readable by signed-in users');
    expect(pk.firstWhere((r) => r['user_id'] == memberId)['wrapped_private_key'], isNotNull);
  });

  test('personal items: encrypted columns, a file in storage, edits and audit log', () async {
    if (!_enabled) return;
    await repo.addPassword(websiteTitle: 'Owner Bank', username: 'owner', password: 'bank-secret-1', category: 'Banking');
    final saved = await repo.addDocument(
      title: 'Owner Passport', category: 'Identity', idNumber: 'P-OWNER-1', expiryDate: DateTime.now().add(const Duration(days: 20)),
      fileBytes: fileBytes, mimeType: 'image/png');
    expect(saved, isTrue, reason: 'file uploaded to the personal folder');
    await repo.addEmergencyContact(name: 'Dr QA', relationship: 'Doctor', phone: '+91 1');

    final raw = await db().from('password_items').select('website_title, username').eq('owner_id', ownerId);
    expect(raw.single['website_title'], startsWith('enc1:'));
    final doc = (await repo.fetchDocuments(spaceId: null, currentSpace: false)).single;
    expect(doc.title, 'Owner Passport');
    expect(doc.filePath, startsWith('$ownerId/'));
    expect(await repo.downloadDocumentFile(doc), fileBytes);

    await repo.updateDocument(doc, title: 'Owner Passport v2', category: 'Identity', holderName: 'O', idNumber: 'P-OWNER-2', expiryDate: doc.expiryDate);
    expect((await repo.fetchDocuments(spaceId: null, currentSpace: false)).single.title, 'Owner Passport v2');
    final contact = (await repo.fetchEmergencyContacts()).single;
    await repo.updateEmergencyContact(contact, name: 'Dr QA 2', relationship: 'Doctor', phone: '+91 2');
    expect((await repo.fetchEmergencyContacts()).single.name, 'Dr QA 2');
    expect((await repo.fetchAllExpiryDates()), hasLength(1));

    final actions = (await repo.fetchRecentActivity(limit: 20)).map((a) => a.action);
    expect(actions, containsAll(['PASSWORD_ADDED', 'DOCUMENT_ADDED', 'DOCUMENT_EDITED', 'EMERGENCY_CONTACT_EDITED']));
    final backup = await repo.exportEncryptedBackup();
    expect(backup['documents'], hasLength(1));
  });

  test('the owner creates a group, adds encrypted items and a file, and invites the member', () async {
    if (!_enabled) return;
    groupId = await groups.createGroup('QA Family $run');
    expect(groups.groupById(groupId)!.hasKey, isTrue);
    await repo.addPassword(websiteTitle: 'Family Wi-Fi', username: 'home', password: 'wifi-secret-9', category: 'Wi-Fi', spaceId: groupId, currentSpace: false);
    expect(await repo.addDocument(title: 'House Deed', category: 'Household', fileBytes: fileBytes, mimeType: 'image/png', spaceId: groupId, currentSpace: false),
        isTrue, reason: 'file uploaded to family/<group>/');
    await groups.invite(groups.groupById(groupId)!, name: 'QA Member', email: memberEmail, relation: 'Sister', role: 'Member');
    expect(groups.groupById(groupId)!.invitedCount, 1);
  });

  test('the member cannot see anything of the owner\'s, then accepts the invitation', () async {
    if (!_enabled) return;
    await signInAs(memberEmail, memberMaster);
    // Row-level security, checked with raw queries.
    expect(await db().from('password_items').select('id'), isEmpty, reason: "owner's personal + group items hidden before joining");
    expect(await db().from('documents').select('id'), isEmpty);
    expect(await db().from('emergency_contacts').select('id'), isEmpty);
    expect(await db().from('user_keys').select('user_id').eq('user_id', ownerId), isEmpty);
    expect(await db().from('recovery_metadata').select('user_id').eq('user_id', ownerId), isEmpty);
    expect(await db().from('audit_logs').select('id').eq('user_id', ownerId), isEmpty);
    expect(await db().from('families').select('id'), isEmpty);
    await expectLater(db().storage.from('vault-documents').download('$ownerId/x'), throwsA(anything));

    expect(groups.incomingInvites.single.groupId, groupId, reason: 'invitee sees their own invitation');
    await groups.acceptInvite(groups.incomingInvites.single);
    final g = groups.groupById(groupId)!;
    expect(g.myRole, 'Member');
    expect(g.hasKey, isFalse);

    // Members can see the group's rows but still can't decrypt them.
    expect(await db().from('password_items').select('id'), hasLength(1), reason: 'only the group item, not the owner\'s personal one');
    expect(() => groups.keyForSpace(groupId), throwsA(isA<GroupKeyUnavailableException>()));

    // A member can't hand themselves the key.
    await expectLater(
      db().from('family_key_shares').insert({'family_id': groupId, 'user_id': memberId, 'wrapped_group_key': 'x', 'sender_public_key': 'x'}),
      throwsA(isA<PostgrestException>()),
    );
    // ...or promote themselves.
    await db().from('family_members').update({'role': 'ADMIN'}).eq('user_id', memberId).eq('family_id', groupId);
    final role = await db().from('family_members').select('role').eq('user_id', memberId).eq('family_id', groupId);
    expect(role.single['role'], 'MEMBER');
  });

  test('the owner sees the member needs access and grants it with matching safety codes', () async {
    if (!_enabled) return;
    final memberCode = await groups.mySafetyCode();
    await signInAs(ownerEmail, ownerMaster);
    final g = groups.groupById(groupId)!;
    final m = g.members.firstWhere((x) => x.userId == memberId);
    expect(m.status, MemberStatus.needsAccess);
    expect(await groups.safetyCodeFor(m), memberCode);
    await groups.grantAccess(g, m);
    expect(groups.groupById(groupId)!.members.firstWhere((x) => x.userId == memberId).status, MemberStatus.active);
  });

  test('the member decrypts the shared password, document and file', () async {
    if (!_enabled) return;
    await signInAs(memberEmail, memberMaster);
    final pwd = (await repo.fetchPasswords(spaceId: groupId, currentSpace: false)).single;
    expect(pwd.websiteTitle, 'Family Wi-Fi');
    expect(await repo.revealPassword(pwd), 'wifi-secret-9');
    final doc = (await repo.fetchDocuments(spaceId: groupId, currentSpace: false)).single;
    expect(doc.title, 'House Deed');
    expect(await repo.downloadDocumentFile(doc), fileBytes);

    // Moves a personal password into the group; the owner must be able to read it.
    await repo.addPassword(websiteTitle: 'Netflix', username: 'fam', password: 'netflix-9', category: 'OTT & Entertainment', spaceId: null, currentSpace: false);
    final mine = (await repo.fetchPasswords(spaceId: null, currentSpace: false)).single;
    await repo.updatePassword(mine, websiteTitle: 'Netflix', username: 'fam', category: 'OTT & Entertainment', moveToSpace: groupId, move: true);
    expect(await repo.fetchPasswords(spaceId: null, currentSpace: false), isEmpty);
  });

  test('live: the owner\'s phone hears the member\'s change instantly, title encrypted (migration 011)', () async {
    if (!_enabled) return;
    // A second client stands in for the owner's phone, listening.
    final ownerPhone = SupabaseClient(AppConfig.supabaseUrl, AppConfig.supabaseAnonKey,
        authOptions: const AuthClientOptions(autoRefreshToken: false));
    await ownerPhone.auth.signInWithPassword(email: ownerEmail, password: loginPassword);
    final subscribed = Completer<void>();
    final heard = Completer<Map<String, dynamic>>();
    final channel = ownerPhone
        .channel('qa-live-$run')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'group_activity',
          callback: (p) {
            if (!heard.isCompleted && p.newRecord['action'] == 'ITEM_ADDED') heard.complete(p.newRecord);
          },
        )
        .subscribe((status, [error]) {
      if (status == RealtimeSubscribeStatus.subscribed && !subscribed.isCompleted) subscribed.complete();
    });
    try {
      await subscribed.future.timeout(const Duration(seconds: 20));
      await Future<void>.delayed(const Duration(seconds: 2)); // let the server attach the RLS filter

      // The member (main client) adds a password to the group.
      final started = DateTime.now();
      await repo.addPassword(websiteTitle: 'Gate Code', username: '-', password: '4321', category: 'Other', spaceId: groupId, currentSpace: false);
      final row = await heard.future.timeout(const Duration(seconds: 20));
      log('realtime event arrived in ${DateTime.now().difference(started).inMilliseconds} ms');

      expect(row['family_id'], groupId);
      expect(row['actor_id'], memberId);
      expect(row['actor_name'], isNotEmpty, reason: 'stamped by the server');
      expect(row['detail'], startsWith('enc1:'));
      expect('$row'.contains('Gate Code'), isFalse, reason: 'the title never travels in the clear');
      final event = await ActivityService().toEvent(Map<String, dynamic>.from(row));
      expect(event.feedText, 'You added the password “Gate Code”');
      expect(event.lockScreenText, isNot(contains('Gate Code')));
    } finally {
      await ownerPhone.removeChannel(channel);
      await ownerPhone.dispose();
    }
  });

  test('live SOS: the owner\'s phone gets the member\'s alert with an encrypted location (migration 012)', () async {
    if (!_enabled) return;
    final ownerPhone = SupabaseClient(AppConfig.supabaseUrl, AppConfig.supabaseAnonKey,
        authOptions: const AuthClientOptions(autoRefreshToken: false));
    await ownerPhone.auth.signInWithPassword(email: ownerEmail, password: loginPassword);
    final subscribed = Completer<void>();
    final heard = Completer<Map<String, dynamic>>();
    final channel = ownerPhone
        .channel('qa-sos-$run')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'group_activity',
          callback: (p) {
            if (!heard.isCompleted && p.newRecord['action'] == 'SOS_ALERT') heard.complete(p.newRecord);
          },
        )
        .subscribe((status, [error]) {
      if (status == RealtimeSubscribeStatus.subscribed && !subscribed.isCompleted) subscribed.complete();
    });
    final sos = SosService();
    SosService.locate = () async => SosLocation(lat: 19.0761, lng: 72.8775, accuracy: 10, at: DateTime.now().toUtc());
    SosService.track = () => const Stream.empty();
    try {
      await subscribed.future.timeout(const Duration(seconds: 20));
      await Future<void>.delayed(const Duration(seconds: 2));
      await sos.start();
      expect(await sos.alertFamily(), contains('QA Family $run'));
      final row = await heard.future.timeout(const Duration(seconds: 20));
      expect(row['actor_id'], memberId);
      expect(row['detail'], startsWith('enc1:'));
      expect('$row'.contains('19.0761'), isFalse, reason: 'the server never sees the location');
      await sos.resolve();
      final resolved = await db().from('group_activity').select('action').eq('family_id', groupId).eq('action', 'SOS_RESOLVED');
      expect(resolved, isNotEmpty);
    } finally {
      await sos.reset();
      await ownerPhone.removeChannel(channel);
      await ownerPhone.dispose();
    }
  });

  test('the owner reads what the member moved in; master password change and recovery work live', () async {
    if (!_enabled) return;
    await signInAs(ownerEmail, ownerMaster);
    final inGroup = await repo.fetchPasswords(spaceId: groupId, currentSpace: false);
    expect(await repo.revealPassword(inGroup.firstWhere((p) => p.websiteTitle == 'Netflix')), 'netflix-9');

    expect(await keys.changeMasterPassword(ownerMaster, 'Owner-Changed-2'), isTrue);
    ownerMasterNow = 'Owner-Changed-2';
    keys.lockVault();
    expect(await keys.unlockVault(ownerMaster), isFalse);
    expect(await keys.recoverWithKey(ownerRecoveryKey, 'Owner-Recovered-3'), isTrue);
    ownerMasterNow = 'Owner-Recovered-3';
    await groups.load();
    expect(groups.groupById(groupId)!.hasKey, isTrue, reason: 'group key still opens after recovery');
    expect((await repo.fetchDocuments(spaceId: null, currentSpace: false)).single.title, 'Owner Passport v2');
  });

  test('a member who leaves loses access to the group rows', () async {
    if (!_enabled) return;
    await signInAs(memberEmail, memberMaster);
    await groups.leaveGroup(groups.groupById(groupId)!);
    expect(await db().from('password_items').select('id'), isEmpty, reason: 'including the item they moved in');
    expect(await db().from('documents').select('id'), isEmpty);
    expect(await db().from('families').select('id'), isEmpty);
  });

  test('the owner rotates the group key after the member left (migration 009)', () async {
    if (!_enabled) return;
    await signInAs(ownerEmail, ownerMasterNow);
    expect(groups.groupById(groupId)!.needsRotation, isTrue, reason: 'database trigger flagged the group');
    await groups.rotatePendingKeys();
    final g = groups.groupById(groupId)!;
    expect(g.keyVersion, 2);
    expect(g.needsRotation, isFalse);
    final rows = await db().from('password_items').select('key_version').eq('family_id', groupId);
    expect(rows.every((r) => r['key_version'] == 2), isTrue, reason: 'every group item re-encrypted');
    final pwds = await repo.fetchPasswords(spaceId: groupId, currentSpace: false);
    expect(await repo.revealPassword(pwds.firstWhere((p) => p.websiteTitle == 'Family Wi-Fi')), 'wifi-secret-9');
    final doc = (await repo.fetchDocuments(spaceId: groupId, currentSpace: false)).single;
    expect(doc.filePath, endsWith('.v2'));
    expect(await repo.downloadDocumentFile(doc), fileBytes);
    final shares = await db().from('family_key_shares').select('key_version').eq('family_id', groupId);
    expect(shares.every((s) => s['key_version'] == 2), isTrue, reason: 'old key copies deleted');
  });

  test('the member rejoins by QR code: hashed, single-use, no key until granted (migration 010)', () async {
    if (!_enabled) return;
    final invite = await groups.createQrInvite(groups.groupById(groupId)!, role: 'Viewer');
    final stored = await db().from('family_invitations').select('invitation_code').eq('id', invite.id);
    expect(stored.single['invitation_code'], QrInvite.hashOf(invite.code), reason: 'only the hash is on the server');

    await signInAs(memberEmail, memberMaster);
    await expectLater(groups.joinWithQrCode('AAAAAAAAAAAAAAAAAAAA'), throwsArgumentError);
    expect(await groups.joinWithQrCode(invite.payload), 'QA Family $run');
    expect(groups.groupById(groupId)!.myRole, 'Viewer');
    expect(groups.groupById(groupId)!.hasKey, isFalse);
    await expectLater(groups.joinWithQrCode(invite.payload), throwsArgumentError, reason: 'single-use');

    await signInAs(ownerEmail, ownerMasterNow);
    expect(await groups.qrInviteJoinedBy(invite), isNotNull);
    expect(groups.groupById(groupId)!.members.firstWhere((m) => m.userId == memberId).status, MemberStatus.needsAccess);
  });

  test('the audit chain verifies, and entries cannot be edited or deleted', () async {
    if (!_enabled) return;
    final result = await repo.verifyAuditLog();
    expect(result.intact, isTrue, reason: result.problem);
    expect(result.verified, greaterThan(5));
    await db().from('audit_logs').update({'action': 'TAMPERED'}).eq('user_id', ownerId).then((_) {}, onError: (_) {});
    await db().from('audit_logs').delete().eq('user_id', ownerId).then((_) {}, onError: (_) {});
    expect((await repo.verifyAuditLog()).intact, isTrue, reason: 'the API refused both changes');
  });

  test('delete account removes everything, including the sign-in', () async {
    if (!_enabled) return;
    for (final (email, master) in [(memberEmail, memberMaster), (ownerEmail, ownerMasterNow)]) {
      await signInAs(email, master);
      expect(await repo.deleteAllVaultData(), isTrue, reason: 'delete_my_account RPC (migration 007/008)');
      await keys.wipeLocalKeys();
      created.remove(email);
      await db().auth.signOut();
      await expectLater(db().auth.signInWithPassword(email: email, password: loginPassword), throwsA(isA<AuthException>()),
          reason: '$email can no longer sign in');
    }
  });
}
