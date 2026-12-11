import 'dart:convert';

import 'package:anchor/core/security/key_hierarchy_manager.dart';
import 'package:anchor/core/services/group_service.dart';
import 'package:anchor/core/services/vault_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_session.dart';
import 'helpers/fake_supabase_server.dart';

const _ownerPass = 'owner-master-pass';
const _memberPass = 'member-master-pass';

void main() {
  final keys = KeyHierarchyManager();
  final groups = GroupService();
  final repo = VaultRepository();
  late FakeSupabaseServer server;
  late String groupId;
  late QrInvite invite;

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

  group('code format', () {
    test('parses a scanned payload or a typed code in any case, with dashes or spaces', () {
      const code = 'ABCDEFGHJKMNPQRSTUVW';
      expect(QrInvite.parse('ANCHOR-JOIN:$code'), code);
      expect(QrInvite.parse('anchor-join:${code.toLowerCase()}'), code);
      expect(QrInvite.parse('abcd-efgh-jkmn-pqrs-tuvw'), code);
      expect(QrInvite.parse(' ABCD EFGH JKMN PQRS TUVW '), code);
      expect(QrInvite.formatCode(code), 'ABCD-EFGH-JKMN-PQRS-TUVW');
    });

    test('rejects anything that is not a 20-character base32 code', () {
      expect(QrInvite.parse(''), isNull);
      expect(QrInvite.parse('https://example.com'), isNull);
      expect(QrInvite.parse('ABCD-EFGH'), isNull, reason: 'too short');
      expect(QrInvite.parse('ABCDEFGHJKMNPQRSTUV0'), isNull, reason: '0 is not in the alphabet');
      expect(QrInvite.parse('ABCDEFGHJKMNPQRSTUVWX'), isNull, reason: 'too long');
    });
  });

  // Tests below run in order and share one fake server, like two phones on one backend.
  test('an admin creates a QR invite; the server stores only a hash of the code', () async {
    await signInAs(otherUser, _memberPass, newVault: true);
    await signInAs(atharva, _ownerPass, newVault: true);
    groupId = await groups.createGroup('Shah Family');
    groups.selectSpace(groupId);
    await repo.addPassword(websiteTitle: 'Home Wi-Fi', username: 'shah', password: 'wifi-secret', category: 'Wi-Fi');

    invite = await groups.createQrInvite(groups.groupById(groupId)!, role: 'Viewer');
    expect(invite.code, matches(RegExp(r'^[A-Z2-7]{20}$')));
    expect(invite.payload, 'ANCHOR-JOIN:${invite.code}');
    expect(invite.expiresAt.difference(DateTime.now().toUtc()).inMinutes, inInclusiveRange(14, 15));

    final row = server.table('family_invitations').single;
    expect(row['invitee_email'], isNull);
    expect(row['invitation_code'], startsWith('sha256:'));
    expect(jsonEncode(server.tables).contains(invite.code), isFalse, reason: 'the code itself never reaches the server');

    await groups.load();
    expect(groups.groupById(groupId)!.invitedCount, 0, reason: 'an unused QR code is not listed as a member');
    expect(await groups.qrInviteJoinedBy(invite), isNull);
  });

  test('a wrong code is rejected and joins nothing', () async {
    await signInAs(otherUser, _memberPass);
    await expectLater(groups.joinWithQrCode('ANCHOR-JOIN:AAAAAAAAAAAAAAAAAAAA'), throwsArgumentError);
    await expectLater(groups.joinWithQrCode('not a code'), throwsArgumentError);
    expect(groups.groupById(groupId), isNull);
  });

  test('scanning joins with the role the admin chose, but the group stays locked', () async {
    final name = await groups.joinWithQrCode(invite.payload.toLowerCase());
    expect(name, 'Shah Family');
    final joined = groups.groupById(groupId)!;
    expect(joined.myRole, 'Viewer');
    expect(joined.hasKey, isFalse, reason: 'membership alone does not reveal the group key');
    expect(() => repo.fetchPasswords(spaceId: groupId, currentSpace: false), throwsA(isA<GroupKeyUnavailableException>()));
  });

  test('the code is single-use', () async {
    // A used code is gone for everyone, including the person who used it.
    await expectLater(groups.joinWithQrCode(invite.code), throwsArgumentError);
    expect(server.table('family_invitations').single['status'], 'ACCEPTED');
    expect(server.table('family_members').where((m) => m['family_id'] == groupId), hasLength(2));
  });

  test('the admin sees who joined, compares safety codes and grants access', () async {
    final memberCode = await groups.mySafetyCode();
    await signInAs(atharva, _ownerPass);
    expect(await groups.qrInviteJoinedBy(invite), otherUser.email);

    final group = groups.groupById(groupId)!;
    final member = group.members.firstWhere((m) => m.userId == otherUser.id);
    expect(member.status, MemberStatus.needsAccess);
    expect(await groups.safetyCodeFor(member), memberCode);
    await groups.grantAccess(group, member);

    await signInAs(otherUser, _memberPass);
    final pwds = await repo.fetchPasswords(spaceId: groupId, currentSpace: false);
    expect(await repo.revealPassword(pwds.single), 'wifi-secret');
  });

  test('a cancelled or expired code cannot be used', () async {
    await signInAs(atharva, _ownerPass);
    final otherGroup = await groups.createGroup('Second Group');
    final cancelled = await groups.createQrInvite(groups.groupById(otherGroup)!, role: 'Member');
    await groups.cancelQrInvite(cancelled);
    final expired = await groups.createQrInvite(groups.groupById(otherGroup)!, role: 'Member');
    server.table('family_invitations').firstWhere((i) => i['id'] == expired.id)['expires_at'] =
        DateTime.now().toUtc().subtract(const Duration(minutes: 1)).toIso8601String();
    final live = await groups.createQrInvite(groups.groupById(otherGroup)!, role: 'Member');

    await signInAs(otherUser, _memberPass);
    final invalid = isA<ArgumentError>().having((e) => '${e.message}', 'message', contains('invalid, already used or expired'));
    await expectLater(groups.joinWithQrCode(cancelled.code), throwsA(invalid));
    await expectLater(groups.joinWithQrCode(expired.code), throwsA(invalid));
    expect(groups.groupById(otherGroup), isNull);
    expect(await groups.joinWithQrCode(live.code), 'Second Group', reason: 'a live code still works');
  });

  test('only owners and admins can create QR invites', () async {
    final viewerGroup = groups.groupById(groupId)!;
    expect(viewerGroup.myRole, 'Viewer');
    await expectLater(groups.createQrInvite(viewerGroup, role: 'Admin'), throwsArgumentError);
  });
}
