import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../security/crypto_engine.dart';
import 'current_user.dart';
import 'expiry_reminder_service.dart';
import 'group_service.dart';
import 'sos_service.dart';
import 'vault_repository.dart';

/// One change in a shared group, as members see it.
class ActivityEvent {
  final String id;
  final String groupId;
  final String groupName;
  final String actorId;
  final String actorName;
  final String action;
  final String? itemType;

  /// The item's title (or the member's name), decrypted with the group key.
  /// Null when there is none, or this device can't read it.
  final String? title;
  final DateTime createdAt;

  const ActivityEvent({
    required this.id,
    required this.groupId,
    required this.groupName,
    required this.actorId,
    required this.actorName,
    required this.action,
    required this.itemType,
    required this.title,
    required this.createdAt,
  });

  bool get isMine => actorId == CurrentUser.id;

  String get _thing => switch (itemType) {
        'DOCUMENT' => 'a document',
        'PASSWORD' => 'a password',
        _ => 'an item',
      };

  String get _namedThing {
    final kind = switch (itemType) {
      'DOCUMENT' => 'the document',
      'PASSWORD' => 'the password',
      _ => 'the item',
    };
    return title == null ? _thing : '$kind “$title”';
  }

  String get _who => isMine ? 'You' : actorName;

  /// For the lock screen: never names the item, since titles are encrypted
  /// in the vault and a notification can be read without unlocking.
  String get lockScreenText => switch (action) {
        'ITEM_ADDED' => '$actorName added $_thing',
        'ITEM_EDITED' => '$actorName edited $_thing',
        'ITEM_DELETED' => '$actorName deleted $_thing',
        'ITEM_MOVED_IN' => '$actorName moved $_thing into the group',
        'ITEM_MOVED_OUT' => '$actorName moved $_thing out of the group',
        'MEMBER_JOINED' => '$actorName joined the group',
        'MEMBER_LEFT' => '$actorName left the group',
        'MEMBER_REMOVED' => '$actorName removed a member',
        'ACCESS_GRANTED' => '$actorName granted a member access',
        'KEY_ROTATED' => '$actorName replaced the group\'s encryption key',
        'SOS_ALERT' => '$actorName needs help. Open Anchor to see their live location.',
        'SOS_UPDATE' => '$actorName shared a new location',
        'SOS_RESOLVED' => '$actorName is safe and ended their SOS',
        _ => '$actorName made a change',
      };

  bool get isSos => action.startsWith('SOS_');

  /// Inside the unlocked app, with the decrypted title.
  String get feedText => switch (action) {
        'ITEM_ADDED' => '$_who added $_namedThing',
        'ITEM_EDITED' => '$_who edited $_namedThing',
        'ITEM_DELETED' => '$_who deleted $_namedThing',
        'ITEM_MOVED_IN' => '$_who moved $_namedThing into $groupName',
        'ITEM_MOVED_OUT' => '$_who moved $_namedThing out of $groupName',
        'MEMBER_JOINED' => '$_who joined $groupName',
        'MEMBER_LEFT' => '$_who left $groupName',
        'MEMBER_REMOVED' => title == null ? '$_who removed a member' : '$_who removed ${title!}',
        'ACCESS_GRANTED' => title == null ? '$_who granted a member access' : '$_who granted ${title!} access',
        'KEY_ROTATED' => '$_who replaced the group\'s encryption key',
        'SOS_ALERT' => '$_who triggered SOS',
        'SOS_UPDATE' => '$_who shared a new SOS location',
        'SOS_RESOLVED' => '$_who marked ${isMine ? 'yourself' : 'themselves'} safe',
        _ => '$_who made a change',
      };
}

/// Live activity for shared groups.
///
/// Every change to a group's items or members is written to `group_activity`
/// (migration 011), with the item title encrypted under the group key. Other
/// members' phones hear about it instantly through Supabase Realtime, which
/// enforces the table's RLS per subscriber, then refresh the vault and show a
/// notification. Changes made while the app was closed are summarised at the
/// next unlock.
class ActivityService extends ChangeNotifier {
  static final ActivityService _instance = ActivityService._internal();
  factory ActivityService() => _instance;
  ActivityService._internal();

  /// Off in unit tests, whose fake backend has no Realtime socket.
  static bool realtimeEnabled = true;

  /// Shows a notification. Replaced in tests.
  static Future<void> Function(String title, String body) notify =
      (title, body) => ExpiryReminderService.instance.showNow(title, body);

  static const _storage = FlutterSecureStorage();

  SupabaseClient get _db => Supabase.instance.client;
  GroupService get _groups => GroupService();

  RealtimeChannel? _channel;
  String? _channelFor;
  int _unread = 0;

  int get unreadCount => _unread;
  bool get isListening => _channel != null;

  void markAllRead() {
    if (_unread == 0) return;
    _unread = 0;
    notifyListeners();
  }

  // ------------------------------------------------------------------ write

  /// Records a change in [groupId]. Does nothing for the Personal space
  /// (null), and never throws: activity is a courtesy, not part of the save.
  Future<void> record(String? groupId, String action, {String? itemType, String? itemId, String? title}) async {
    if (groupId == null) return;
    try {
      String? detail;
      int? version;
      if (title != null && title.isNotEmpty) {
        version = _groups.currentKeyVersion(groupId);
        detail = await CryptoEngine.sealField(title, _groups.keyForItem(groupId, version));
      }
      await _db.from('group_activity').insert({
        'family_id': groupId,
        'actor_id': CurrentUser.id,
        'action': action,
        'item_type': itemType,
        'item_id': itemId,
        'detail': detail,
        'key_version': version,
      });
    } catch (e) {
      debugPrint('Activity record notice: $e');
    }
  }

  // ------------------------------------------------------------------- read

  /// Most recent first. [groupId] null means every group the user is in.
  Future<List<ActivityEvent>> fetchFeed({String? groupId, int limit = 30}) async {
    var query = _db.from('group_activity').select().neq('action', 'SOS_UPDATE');
    if (groupId != null) query = query.eq('family_id', groupId);
    final rows = await query.order('created_at', ascending: false).limit(limit);
    return [for (final row in rows) await toEvent(row)];
  }

  Future<ActivityEvent> toEvent(Map<String, dynamic> row) async {
    final groupId = row['family_id'] as String;
    final actorId = row['actor_id'] as String;
    final group = _groups.groupById(groupId);
    String? title;
    final detail = row['detail'] as String?;
    // SOS details (location, medical) are read by SosService, not shown as a title.
    if (detail != null && !'${row['action']}'.startsWith('SOS_')) {
      try {
        title = await CryptoEngine.openField(detail, _groups.keyForItem(groupId, row['key_version'] as int?));
      } catch (_) {
        title = null; // locked, or encrypted under a key version this device no longer holds
      }
    }
    String? actorName = row['actor_name'] as String?;
    if (actorName == null || actorName.isEmpty) {
      for (final m in group?.members ?? const <GroupMember>[]) {
        if (m.userId == actorId) actorName = m.name;
      }
    }
    return ActivityEvent(
      id: row['id'] as String,
      groupId: groupId,
      groupName: group?.name ?? 'your group',
      actorId: actorId,
      actorName: actorName?.isNotEmpty == true ? actorName! : 'A member',
      action: row['action'] as String,
      itemType: row['item_type'] as String?,
      title: title,
      createdAt: DateTime.parse(row['created_at'] as String),
    );
  }

  // ------------------------------------------------------------------- live

  /// Starts listening for other members' changes. Safe to call repeatedly.
  Future<void> start() async {
    final uid = CurrentUser.id;
    if (!realtimeEnabled || uid == null) return;
    if (_channel != null && _channelFor == uid) return;
    await stop();
    _channelFor = uid;
    _channel = _db
        .channel('group-activity-$uid')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'group_activity',
          callback: (payload) => handleInsert(payload.newRecord),
        )
        .subscribe((status, [error]) {
      if (error != null) debugPrint('Activity channel notice: $status $error');
    });
  }

  Future<void> stop() async {
    final channel = _channel;
    _channel = null;
    _channelFor = null;
    if (channel != null) {
      try {
        await _db.removeChannel(channel);
      } catch (e) {
        debugPrint('Activity channel close notice: $e');
      }
    }
  }

  /// Handles one new activity row from Realtime.
  Future<void> handleInsert(Map<String, dynamic> row) async {
    if (row['actor_id'] == CurrentUser.id) return; // our own change
    try {
      final action = row['action'] as String?;
      if (action != null && action.startsWith('SOS_')) return await _handleSos(row, action);
      final groupId = row['family_id'] as String?;
      // Membership and key changes alter what this device can read: reload
      // groups first (e.g. a grant unlocks the group right away).
      if (_groups.groupById(groupId) == null || const {'MEMBER_JOINED', 'MEMBER_LEFT', 'MEMBER_REMOVED', 'ACCESS_GRANTED', 'KEY_ROTATED'}.contains(action)) {
        await _groups.load();
      }
      final event = await toEvent(row);
      _unread++;
      notifyListeners();
      VaultRepository().refresh();
      await _saveSeen(event.createdAt);
      await notify(event.groupName, event.lockScreenText);
    } catch (e) {
      debugPrint('Activity event notice: $e');
    }
  }

  Future<void> _handleSos(Map<String, dynamic> row, String action) async {
    if (_groups.groupById(row['family_id'] as String?) == null) await _groups.load();
    final alert = await SosService().handleRow(row);
    if (alert == null || action == 'SOS_UPDATE') return; // location updates refresh the open alert silently
    _unread++;
    notifyListeners();
    if (action == 'SOS_ALERT') {
      await notify('SOS: ${alert.senderName} needs help', 'Open Anchor to see their live location and medical details.');
      SosService.onIncomingAlert?.call(alert);
    } else {
      await notify('${alert.senderName} is safe', 'They ended their SOS.');
    }
  }

  // --------------------------------------------------------------- catch up

  String get _seenKey => 'anchor_activity_seen_${CurrentUser.id}';

  Future<void> _saveSeen(DateTime at) async {
    final previous = DateTime.tryParse(await _storage.read(key: _seenKey) ?? '');
    if (previous == null || at.isAfter(previous)) {
      await _storage.write(key: _seenKey, value: at.toUtc().toIso8601String());
    }
  }

  /// Summarises what other members changed since this device last looked.
  /// Returns how many changes there were. The first run only sets the mark.
  Future<int> catchUp() async {
    if (CurrentUser.id == null) return 0;
    final seen = await _storage.read(key: _seenKey);
    if (seen == null) {
      await _storage.write(key: _seenKey, value: DateTime.now().toUtc().toIso8601String());
      return 0;
    }
    final rows = await _db
        .from('group_activity')
        .select()
        .gt('created_at', seen)
        .neq('actor_id', CurrentUser.id!)
        .neq('action', 'SOS_UPDATE')
        .order('created_at', ascending: true)
        .limit(50);
    if (rows.isEmpty) return 0;
    final events = [for (final row in rows) await toEvent(row)];
    _unread += events.length;
    notifyListeners();
    await _saveSeen(events.last.createdAt);
    final sos = events.where((e) => e.action == 'SOS_ALERT').toList();
    if (sos.isNotEmpty) {
      await notify('SOS: ${sos.last.actorName} needed help', 'Open Anchor to see whether they are safe and where they were.');
    }
    if (events.length == 1) {
      if (sos.isNotEmpty) return 1;
      await notify(events.single.groupName, events.single.lockScreenText);
    } else {
      final groupCount = events.map((e) => e.groupId).toSet().length;
      await notify('Anchor',
          '${events.length} changes in ${groupCount == 1 ? events.first.groupName : 'your family groups'} while you were away');
    }
    return events.length;
  }

  /// Clears per-user state, e.g. on sign-out.
  Future<void> reset() async {
    await stop();
    _unread = 0;
    notifyListeners();
  }
}
