import 'dart:convert';
import 'dart:typed_data';

import 'package:anchor/core/security/key_hierarchy_manager.dart';
import 'package:anchor/core/services/activity_service.dart';
import 'package:anchor/core/services/group_service.dart';
import 'package:anchor/core/services/vault_repository.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_session.dart';
import 'helpers/fake_supabase_server.dart';

const _ownerPass = 'owner-master-pass';
const _memberPass = 'member-master-pass';

void main() {
  final keys = KeyHierarchyManager();
  final groups = GroupService();
  final repo = VaultRepository();
  final activity = ActivityService();
  late FakeSupabaseServer server;
  late String groupId;

  Future<void> signInAs(FakeUser user, String masterPassword, {bool newVault = false}) async {
    keys.lockVault();
    groups.reset();
    await activity.reset();
    await switchUserTo(user);
    if (newVault) {
      await keys.setupNewVault(masterPassword);
    } else {
      expect(await keys.unlockVault(masterPassword), isTrue);
    }
    await keys.ensureIdentity();
    await groups.load();
  }

  List<Map<String, dynamic>> rows() => server.table('group_activity');
  List<String> actions() => rows().map((r) => r['action'] as String).toList();

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    server = await initSupabaseAs(atharva);
  });

  // In order, on one fake backend, like two phones.
  test('joining and being granted access are announced to the group', () async {
    await signInAs(otherUser, _memberPass, newVault: true);
    await signInAs(atharva, _ownerPass, newVault: true);
    groupId = await groups.createGroup('Shewale Family');
    await groups.invite(groups.groupById(groupId)!, name: 'Vanshita', email: otherUser.email, relation: 'Sister', role: 'Member');

    await signInAs(otherUser, _memberPass);
    await groups.acceptInvite(groups.incomingInvites.single);
    expect(actions(), ['MEMBER_JOINED']);
    expect(rows().single['actor_id'], otherUser.id);
    expect(rows().single['detail'], isNull, reason: 'a new member has no key to encrypt with yet');

    await signInAs(atharva, _ownerPass);
    final group = groups.groupById(groupId)!;
    await groups.grantAccess(group, group.members.firstWhere((m) => m.userId == otherUser.id));
    expect(actions().last, 'ACCESS_GRANTED');
  });

  test('group items are announced with the title encrypted; Personal items are not announced', () async {
    final before = rows().length;
    groups.selectSpace(groupId);
    await repo.addPassword(websiteTitle: 'Home Wi-Fi', username: 'shewale', password: 'wifi-secret', category: 'Wi-Fi');
    await repo.addDocument(
      title: 'House Deed',
      category: 'Financial & Legal',
      fileBytes: Uint8List.fromList(List.generate(64, (i) => i)),
      mimeType: 'image/png',
    );
    groups.selectSpace(null);
    await repo.addPassword(websiteTitle: 'My Private Bank', username: 'me', password: 'x', category: 'Banking');

    expect(rows().length, before + 2, reason: 'nothing for the Personal space');
    final added = rows().skip(before).toList();
    expect(added.map((r) => r['action']), ['ITEM_ADDED', 'ITEM_ADDED']);
    expect(added.map((r) => r['item_type']), ['PASSWORD', 'DOCUMENT']);
    for (final r in added) {
      expect(r['detail'], startsWith('enc1:'));
    }
    final everything = jsonEncode(rows());
    for (final secret in ['Home Wi-Fi', 'House Deed', 'My Private Bank']) {
      expect(everything.contains(secret), isFalse, reason: '"$secret" must never reach the activity table in the clear');
    }
  });

  test('another member decrypts the feed; the lock screen never shows the title', () async {
    await signInAs(otherUser, _memberPass);
    final feed = await activity.fetchFeed(groupId: groupId);
    expect(feed.first.feedText, 'Atharva Shewale added the document “House Deed”');
    expect(feed[1].feedText, 'Atharva Shewale added the password “Home Wi-Fi”');
    expect(feed.first.lockScreenText, 'Atharva Shewale added a document');
    expect(feed.first.groupName, 'Shewale Family');
    expect(feed.last.feedText, 'You joined Shewale Family');
  });

  test('a live event notifies others, refreshes, and counts as unread; my own events are ignored', () async {
    sentNotifications.clear();
    final ownerRow = rows().lastWhere((r) => r['actor_id'] == atharva.id && r['action'] == 'ITEM_ADDED');
    await activity.handleInsert(Map.of(ownerRow));
    expect(sentNotifications.single.title, 'Shewale Family');
    expect(sentNotifications.single.body, 'Atharva Shewale added a document');
    expect(activity.unreadCount, 1);

    final mine = rows().firstWhere((r) => r['actor_id'] == otherUser.id);
    await activity.handleInsert(Map.of(mine));
    expect(sentNotifications, hasLength(1), reason: 'no notification for my own change');
    activity.markAllRead();
    expect(activity.unreadCount, 0);
  });

  test('edits, moves and deletes by any member are announced', () async {
    groups.selectSpace(groupId);
    final wifi = (await repo.fetchPasswords()).single;
    await repo.updatePassword(wifi, websiteTitle: 'Home Wi-Fi 5G', username: 'shewale', category: 'Wi-Fi');
    groups.selectSpace(null);
    await repo.addPassword(websiteTitle: 'Netflix', username: 'family', password: 'n', category: 'Other');
    final netflix = (await repo.fetchPasswords()).single;
    await repo.updatePassword(netflix, websiteTitle: 'Netflix', username: 'family', category: 'Other', move: true, moveToSpace: groupId);
    groups.selectSpace(groupId);
    final doc = (await repo.fetchDocuments()).single;
    await repo.deleteDocument(doc);

    expect(actions().reversed.take(3).toList().reversed, ['ITEM_EDITED', 'ITEM_MOVED_IN', 'ITEM_DELETED']);
    expect(rows().reversed.take(3).every((r) => r['actor_id'] == otherUser.id), isTrue);

    await signInAs(atharva, _ownerPass);
    final feed = await activity.fetchFeed(groupId: groupId, limit: 3);
    expect(feed.map((e) => e.feedText), [
      'Vanshita deleted the document “House Deed”',
      'Vanshita moved the password “Netflix” into Shewale Family',
      'Vanshita edited the password “Home Wi-Fi 5G”',
    ]);
  });

  test('catch-up at unlock summarises what others changed while away, once', () async {
    sentNotifications.clear();
    // This phone last looked before any of the activity above.
    await const FlutterSecureStorage().write(key: 'anchor_activity_seen_${atharva.id}', value: '2000-01-01T00:00:00Z');
    final count = await activity.catchUp();
    final fromOthers = rows().where((r) => r['actor_id'] != atharva.id).length;
    expect(count, fromOthers);
    expect(sentNotifications.single.body, '$fromOthers changes in Shewale Family while you were away');
    expect(activity.unreadCount, fromOthers);

    sentNotifications.clear();
    expect(await activity.catchUp(), 0, reason: 'already seen');
    expect(sentNotifications, isEmpty);
  });

  test('the very first catch-up on a device only sets the mark', () async {
    await const FlutterSecureStorage().delete(key: 'anchor_activity_seen_${atharva.id}');
    sentNotifications.clear();
    expect(await activity.catchUp(), 0);
    expect(sentNotifications, isEmpty);
  });

  test('leaving is announced while still a member', () async {
    await signInAs(otherUser, _memberPass);
    await groups.leaveGroup(groups.groupById(groupId)!);
    expect(actions().last, 'MEMBER_LEFT');
    expect(rows().last['actor_id'], otherUser.id);
  });
}
