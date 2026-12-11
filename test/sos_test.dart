import 'dart:async';
import 'dart:convert';

import 'package:anchor/core/models/emergency_contact.dart';
import 'package:anchor/core/security/key_hierarchy_manager.dart';
import 'package:anchor/core/services/activity_service.dart';
import 'package:anchor/core/services/group_service.dart';
import 'package:anchor/core/services/medical_id_service.dart';
import 'package:anchor/core/services/sos_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_session.dart';
import 'helpers/fake_supabase_server.dart';

const _ownerPass = 'owner-master-pass';
const _memberPass = 'member-master-pass';

void main() {
  final keys = KeyHierarchyManager();
  final groups = GroupService();
  final activity = ActivityService();
  final sos = SosService();
  late FakeSupabaseServer server;
  late String groupId;
  late StreamController<SosLocation> gps;
  final shown = <SosAlert>[];

  final here = SosLocation(lat: 19.076090, lng: 72.877426, accuracy: 12, at: DateTime.utc(2026, 12, 11, 21, 41));
  final moved = SosLocation(lat: 19.080000, lng: 72.880000, accuracy: 8, at: DateTime.utc(2026, 12, 11, 21, 43));
  const medical = MedicalId(
    fullName: 'Vanshita Shah',
    bloodGroup: 'O+',
    allergies: 'Penicillin',
    contacts: [(name: 'Papa', relation: 'Father', phone: '+91 98200 11111')],
  );

  Future<void> signInAs(FakeUser user, String masterPassword, {bool newVault = false}) async {
    keys.lockVault();
    groups.reset();
    await activity.reset();
    await sos.reset();
    await switchUserTo(user);
    if (newVault) {
      await keys.setupNewVault(masterPassword);
    } else {
      expect(await keys.unlockVault(masterPassword), isTrue);
    }
    await keys.ensureIdentity();
    await groups.load();
  }

  List<Map<String, dynamic>> sosRows() =>
      server.table('group_activity').where((r) => '${r['action']}'.startsWith('SOS_')).toList();

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    server = await initSupabaseAs(atharva);
    gps = StreamController<SosLocation>.broadcast();
    SosService.locate = () async => here;
    SosService.track = () => gps.stream;
    SosService.updateEvery = Duration.zero;
    SosService.onIncomingAlert = shown.add;
  });

  group('messages and links', () {
    test('the text has the map link, accuracy and key medical facts', () {
      final text = SosService.messageText(name: 'Vanshita Shah', location: here, medical: medical);
      expect(text, startsWith('SOS from Vanshita Shah: I need help.'));
      expect(text, contains('https://maps.google.com/?q=19.076090,72.877426 (±12 m)'));
      expect(text, contains('Blood group: O+.'));
      expect(text, contains('Allergies: Penicillin.'));
      expect(SosService.messageText(name: '', location: null, medical: null), contains('My location is unavailable.'));
    });

    test('phones from the Medical ID and the vault are merged without duplicates', () {
      final phones = SosService.contactPhones(medical, const [
        EmergencyContact(id: '1', name: 'Papa again', relationship: 'Father', phone: '98200 11111'),
        EmergencyContact(id: '2', name: 'Doctor', relationship: 'Doctor', phone: '+91-22-5555-0000'),
        EmergencyContact(id: '3', name: 'Bad', relationship: '', phone: '12'),
      ]);
      expect(phones, ['+919820011111', '+912255550000']);
    });

    test('SMS links use each platform\'s form for several recipients', () {
      final ios = SosService.smsUri(['+911', '+912'], 'Help me & now', ios: true).toString();
      expect(ios, 'sms:/open?addresses=+911,+912&body=Help%20me%20%26%20now');
      final android = SosService.smsUri(['+911', '+912'], 'Help', ios: false).toString();
      expect(android, 'sms:+911;+912?body=Help');
      expect(SosService.callUri('112').toString(), 'tel:112');
    });
  });

  test('setup: a family group where both members hold the key', () async {
    await signInAs(otherUser, _memberPass, newVault: true);
    await MedicalIdService.instance.save(medical);
    await signInAs(atharva, _ownerPass, newVault: true);
    groupId = await groups.createGroup('Shewale Family');
    await groups.invite(groups.groupById(groupId)!, name: 'Vanshita', email: otherUser.email, relation: 'Sister', role: 'Member');
    await signInAs(otherUser, _memberPass);
    await groups.acceptInvite(groups.incomingInvites.single);
    await signInAs(atharva, _ownerPass);
    final g = groups.groupById(groupId)!;
    await groups.grantAccess(g, g.members.firstWhere((m) => m.userId == otherUser.id));
  });

  test('alerting the family needs the vault unlocked', () async {
    await signInAs(otherUser, _memberPass);
    keys.lockVault();
    await sos.start();
    expect(sos.lastLocation, here, reason: 'location works without unlocking');
    await expectLater(sos.alertFamily(), throwsStateError);
    expect(sosRows(), isEmpty);
    await sos.reset();
  });

  test('SOS alerts every group with location and medical details, encrypted with the group key', () async {
    await signInAs(otherUser, _memberPass);
    await sos.start();
    expect(sos.isActive, isTrue);
    expect(await sos.alertFamily(), ['Shewale Family']);

    final row = sosRows().single;
    expect(row['action'], 'SOS_ALERT');
    expect(row['actor_id'], otherUser.id);
    expect(row['detail'], startsWith('enc1:'));
    final stored = jsonEncode(server.table('group_activity'));
    for (final secret in ['19.07', '72.87', 'Penicillin', 'O+']) {
      expect(stored.contains(secret), isFalse, reason: '"$secret" must not reach the server in the clear');
    }
  });

  test('moving sends location updates; "I\'m safe" ends it', () async {
    gps.add(moved);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(sos.lastLocation, moved);
    expect(sosRows().map((r) => r['action']), ['SOS_ALERT', 'SOS_UPDATE']);

    await sos.resolve();
    expect(sos.isActive, isFalse);
    expect(sosRows().last['action'], 'SOS_RESOLVED');
    gps.add(here);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(sosRows(), hasLength(3), reason: 'tracking stopped');
  });

  test('the family\'s phone: full-screen alert, silent location updates, then "safe"', () async {
    await signInAs(atharva, _ownerPass);
    sentNotifications.clear();
    shown.clear();
    final [alertRow, updateRow, resolvedRow] = sosRows();
    // Realtime delivers fresh rows; the fake backend's clock is fixed in the past.
    final now = DateTime.now().toUtc();
    for (final (i, r) in [alertRow, updateRow, resolvedRow].indexed) {
      r['created_at'] = now.subtract(Duration(minutes: 10 - i)).toIso8601String();
    }

    await activity.handleInsert(Map.of(alertRow));
    expect(sentNotifications.single.title, 'SOS: Vanshita needs help');
    expect(sentNotifications.single.body, isNot(contains('19.07')), reason: 'no location on the lock screen');
    expect(shown.single.senderName, 'Vanshita');
    final alert = sos.activeAlerts.single;
    expect(alert.location!.lat, here.lat);
    expect(alert.medical!.bloodGroup, 'O+');
    expect(alert.groupName, 'Shewale Family');

    await activity.handleInsert(Map.of(updateRow));
    expect(sentNotifications, hasLength(1), reason: 'location updates don\'t notify');
    expect(sos.activeAlerts.single.location!.lat, moved.lat);

    await activity.handleInsert(Map.of(resolvedRow));
    expect(sentNotifications.last.title, 'Vanshita is safe');
    expect(sos.activeAlerts, isEmpty);
    expect(sos.alertByKey(alert.key)!.isResolved, isTrue);
  });

  test('after unlocking, alerts from the last day are rebuilt; the feed hides location updates', () async {
    final rows = sosRows();
    server.table('group_activity').remove(rows.last); // pretend they haven't ended it yet

    await sos.reset();
    await sos.loadRecent();
    final alert = sos.activeAlerts.single;
    expect(alert.senderName, 'Vanshita');
    expect(alert.location!.lat, moved.lat, reason: 'latest update wins');

    final feed = await activity.fetchFeed(groupId: groupId, limit: 3);
    expect(feed.first.feedText, 'Vanshita triggered SOS');
    expect(feed.any((e) => e.action == 'SOS_UPDATE'), isFalse);
  });
}
